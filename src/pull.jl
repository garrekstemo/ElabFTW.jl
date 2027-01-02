# Pull the raw data files of an entry without keeping the entry
#
# For projects that keep measurement data outside eLabFTW: download the
# instrument files of an experiment or item, verify them against the server's
# SHA-256, and return the few facts needed to index them. The entry body,
# comments, links and personal fields are never written to disk, and nothing
# goes through the download cache.

"""File extensions treated as generated (plots, photos, documents, scripts, archives)."""
const GENERATED_EXTENSIONS = Set([
    ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tif", ".tiff", ".svg", ".pdf",
    ".jl", ".py", ".ipynb", ".m", ".r", ".html", ".htm",
    ".pptx", ".ppt", ".docx", ".doc", ".md", ".zip",
])

"""File-name stems treated as generated: processed exports, fits and plots."""
const GENERATED_STEM = r"_(spectrum|fit|plot)$"i

"""
    is_generated_file(name) -> Bool

`true` for a file name that looks generated rather than written by an
instrument: plots, photos, documents, scripts and archives by extension
(see `ElabFTW.GENERATED_EXTENSIONS`), and processed exports whose stem ends in
`_spectrum`, `_fit` or `_plot`. Used as the default filter of
[`pull_experiment_files`](@ref).

```julia
is_generated_file("bim100_c-02-1-1.csv")           # false
is_generated_file("bim100_c-02-1-1_spectrum.csv")  # true
is_generated_file("decay.png")                     # true
```
"""
function is_generated_file(name::AbstractString)
    stem, ext = splitext(basename(name))
    return lowercase(ext) in GENERATED_EXTENSIONS || occursin(GENERATED_STEM, stem)
end

"""Extra-field names that look like measurement settings."""
const MEASUREMENT_FIELD = Regex(
    "temp|atmos|pretreat|shape|size|wavelength|excitation|laser|power|fluence|energy|" *
    "exposure|integration|grating|filter|slit|mount|mass|weight|concentration|solvent|" *
    "scan|range|step|speed|rate|frequency|repetition|spot|objective|accumulat|" *
    "composition|measurementdate", "i")

"""Extra-field names that may hold personal or administrative information."""
const PERSONAL_FIELD = Regex(
    "owner|manager|user|operator|person|name|mail|phone|tel|contact|anonym|" *
    "application|registration|remark|note|description|id\$|template|category|tags|service", "i")

"""
    measurement_fields(entry; include=MEASUREMENT_FIELD, exclude=PERSONAL_FIELD, keys=String[])
        -> Vector{NamedTuple{(:name, :value, :unit)}}

Extra fields of an entry (as returned by [`get_experiment`](@ref) or
[`get_item`](@ref)) whose name is in `keys`, or matches `include` and does not
match `exclude`. By default these are measurement settings such as temperature,
excitation wavelength, laser power, atmosphere or sample mass; fields that may
name a person (owner, manager, user, email, phone ...) or are administrative are
left out. List field names your templates use in `keys` to always include them,
or pass your own `Regex` values to change the selection.
"""
function measurement_fields(entry::AbstractDict; include::Regex=MEASUREMENT_FIELD,
                            exclude::Regex=PERSONAL_FIELD, keys=String[])
    m = get(entry, "metadata", nothing)
    if m isa AbstractString
        m = _metadata_dict(m)
    end
    out = @NamedTuple{name::String, value::Any, unit::Any}[]
    m isa AbstractDict || return out
    fields = get(m, "extra_fields", nothing)
    fields isa AbstractDict || return out
    for (k, f) in fields
        f isa AbstractDict || continue
        (k in keys || (occursin(include, k) && !occursin(exclude, k))) || continue
        push!(out, (name=String(k), value=get(f, "value", nothing), unit=get(f, "unit", nothing)))
    end
    return sort!(out; by=x -> x.name)
end

_cell_text(html) = strip(replace(replace(replace(html, r"<[^>]*>" => " "),
    "&nbsp;" => " ", "&amp;" => "&", "&lt;" => "<", "&gt;" => ">", "&#39;" => "'", "&quot;" => "\""),
    r"\s+" => " "))

# A cell that spans several rows is repeated in each of them. With `merged=true`, one
# that spans several columns is repeated for each as well, so that cells of different
# rows with the same index are in the same column.
function _table_rows(body::AbstractString; merged::Bool=false)
    span(cell, what) = parse(Int, something(match(Regex("^<[^>]*\\b$(what)span\\s*=\\s*[\"']?(\\d{1,3})", "i"), cell), ["1"])[1])
    tables = Vector{Vector{String}}[]
    for t in eachmatch(r"<table\b.*?</table>"si, body)
        rows = Vector{String}[]
        # Column => cell and number of rows still to fill. A cell is its text and whether
        # it only continues the one to its left.
        above = Dict{Int, Tuple{Tuple{String, Bool}, Int}}()
        for r in eachmatch(r"<tr\b.*?</tr>"si, t.match)
            row = Tuple{String, Bool}[]
            below = empty(above)
            place!(cell, n) = (push!(row, cell); n > 1 && (below[length(row)] = (cell, n - 1)))
            fill_from_above!() = while haskey(above, length(row) + 1)
                place!(pop!(above, length(row) + 1)...)
            end
            for c in eachmatch(r"<t[dh]\b[^>]*>(.*?)</t[dh]>"si, r.match)
                text = String(_cell_text(c.captures[1]))
                down = span(c.match, "row")
                for k in 1:max(1, span(c.match, "col"))
                    fill_from_above!()
                    place!((text, k > 1), down == 0 ? typemax(Int) : down)      # 0: to the end of the table
                end
            end
            fill_from_above!()
            # Cells further right than this row goes still count for the next one
            for (j, (cell, n)) in above
                n > 1 && (below[j] = (cell, n - 1))
            end
            above = below
            push!(rows, [text for (text, continued) in row if merged || !continued])
        end
        push!(tables, rows)
    end
    return tables
end

"""
    form_fields(body, keys) -> Vector{NamedTuple{(:name, :value, :unit)}}

Values of the form rows named in `keys`, read from the HTML `body` of an entry
that holds a request form as tables with a data-extraction key per setting.
Two layouts are read:

- one setting per row, `label | key | value | notes`: the value of a row whose
  second cell is in `keys`;
- sideways tables with a row starting `metadata_key` (keys) and a row starting
  with an entry label such as `記入欄/Entry field` (values); rows starting
  `Example` are template text and ignored.

Only the listed keys are returned, and only when they have a value; nothing
else of the body is returned. Pass the keys of measurement settings only, never
of personal or administrative rows. `unit` is always `nothing`.
"""
function form_fields(body::AbstractString, keys)
    out = @NamedTuple{name::String, value::Any, unit::Any}[]
    want = Set(String.(keys))
    isempty(want) && return out
    seen = Set{String}()
    add!(k, v) = (k in want && !(k in seen) && !isempty(v)) && (push!(seen, k); push!(out, (name=k, value=v, unit=nothing)))
    for (rows, wide) in zip(_table_rows(body), _table_rows(body; merged=true))
        keyrow = findfirst(r -> !isempty(r) && r[1] == "metadata_key", rows)
        if keyrow !== nothing
            valrow = findfirst(r -> !isempty(r) && occursin(r"記入欄|entry field"i, r[1]) &&
                               !occursin(r"^\s*example"i, r[1]), rows)
            valrow === nothing && continue
            ks, vs = wide[keyrow], wide[valrow]
            # With cells missing or merged downwards, a value could end up under the wrong key
            length(ks) == length(vs) || continue
            for j in 2:length(ks)
                add!(ks[j], vs[j])
            end
        else
            for r in rows
                length(r) >= 3 && add!(r[2], r[3])
            end
        end
    end
    return sort!(out; by=x -> x.name)
end
form_fields(::Nothing, keys) = @NamedTuple{name::String, value::Any, unit::Any}[]

"""
    pull_experiment_files(id, dest; keep=!is_generated_file, fields=true,
                          include=MEASUREMENT_FIELD, exclude=PERSONAL_FIELD,
                          keys=String[], form_keys=String[]) -> NamedTuple

Download the raw data files of experiment `id` into the folder `dest`, under
their eLabFTW file names, and return what is needed to index them.

- Only active uploads whose name passes `keep` are downloaded (by default,
  everything that [`is_generated_file`](@ref) does not flag). The others are
  listed in `skipped`.
- Each file is checked against the server's SHA-256 when the server gives
  one (`verified` says whether it did). A file already in `dest` with the right
  hash is not downloaded again. Without a server hash the file is downloaded and
  compared. A file with different content raises a [`ChecksumError`](@ref) and is
  never overwritten.
- Uploads are handled in the order of their ids. When several have the same name
  (ignoring case), the first keeps it and the others get their upload id as a
  prefix. `/` and `\\` in a name become `_`, so files always land in `dest`.
- Files are written straight to `dest`; the download cache is not used.
- With `fields=true` the entry is fetched to read its measurement extra
  fields ([`measurement_fields`](@ref)) and its title, category and linked
  item titles (`keys` as in [`measurement_fields`](@ref)), and the request-form
  rows named in `form_keys` ([`form_fields`](@ref)). The entry is held in memory
  only. With `fields=false` only the upload list is requested and those values
  are empty.

Nothing else from the entry (body, comments, steps, links, uploader names) is
returned or written.

Returns `(id, title, category, item_titles, files, skipped, fields, form)` where
each element of `files` is `(path, name, upload_id, filesize, sha256, verified)`.

```julia
r = pull_experiment_files(16552, "data/elab/16552")
r.files        # raw files on disk
r.fields       # measurement extra fields, e.g. (name="operating_temperature", value="25", unit="°C")
```
"""
function pull_experiment_files(id::Int, dest::AbstractString; kwargs...)
    return _pull_entity_files("experiments", id, dest; kwargs...)
end

"""
    pull_item_files(id, dest; keep=!is_generated_file, fields=true, ...) -> NamedTuple

Same as [`pull_experiment_files`](@ref), for a resource (item).
"""
function pull_item_files(id::Int, dest::AbstractString; kwargs...)
    return _pull_entity_files("items", id, dest; kwargs...)
end

function _pull_entity_files(entity_type::String, id::Int, dest::AbstractString;
                            keep=!is_generated_file, fields::Bool=true,
                            include::Regex=MEASUREMENT_FIELD, exclude::Regex=PERSONAL_FIELD,
                            keys=String[], form_keys=String[])
    _check_enabled()
    title = nothing; category = nothing; item_titles = String[]
    found = @NamedTuple{name::String, value::Any, unit::Any}[]
    form = @NamedTuple{name::String, value::Any, unit::Any}[]
    if fields
        url = "$(_elabftw_config.url)/api/v2/$entity_type/$id"
        entry = _json(_elabftw_request(url))
        entry isa AbstractDict || throw(ParseError("expected an entry, got a list"))
        title = get(entry, "title", nothing)
        category = get(entry, "category_title", nothing)
        for l in something(get(entry, "items_links", nothing), Any[])
            t = get(l, "title", nothing)
            t isa AbstractString && push!(item_titles, t)
        end
        found = measurement_fields(entry; include=include, exclude=exclude, keys=keys)
        body = get(entry, "body", nothing)
        form = form_fields(body isa AbstractString ? body : nothing, form_keys)
        uploads = get(entry, "uploads", nothing)
        isnothing(uploads) && (uploads = _list_entity_uploads(entity_type, id))
        entry = nothing
    else
        uploads = _list_entity_uploads(entity_type, id)
    end

    files = @NamedTuple{path::String, name::String, upload_id::Int, filesize::Union{Int, Nothing},
                        sha256::String, verified::Bool}[]
    skipped = String[]
    seen = Set{String}()
    # By id, so that which of two same-named files gets the prefix does not
    # depend on the order the server lists them in.
    for u in sort(collect(_records(uploads)); by=u -> Int(u["id"]))
        get(u, "state", 1) == 1 || continue
        name = get(u, "real_name", nothing)
        name isa AbstractString || throw(ParseError("upload $(u["id"]) has no file name"))
        if !keep(name)
            push!(skipped, name)
            continue
        end
        upload_id = Int(u["id"])
        name = _safe_filename(name)
        # Case is ignored because macOS and Windows file systems ignore it.
        while lowercase(name) in seen
            name = "$(upload_id)_$name"
        end
        push!(seen, lowercase(name))
        path = joinpath(dest, name)
        want = _server_sha256(u)
        size = get(u, "filesize", nothing)
        have = isfile(path) ? bytes2hex(open(SHA.sha256, path)) : nothing
        if isnothing(have) || isnothing(want)
            url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/uploads/$upload_id?format=binary"
            response = _elabftw_request(url; accept="application/octet-stream")
            isnothing(want) && _check_named(response)
            bytes = response.body
            # The local file may have changed during the download
            isnothing(have) || (have = isfile(path) ? bytes2hex(open(SHA.sha256, path)) : "")
            got = bytes2hex(SHA.sha256(bytes))
            isnothing(want) || got == want ||
                throw(ChecksumError("upload $upload_id ($name): downloaded SHA-256 differs from the server's"))
            # Without a hash, the size still catches a cut-off download
            isnothing(want) && size isa Integer && size != length(bytes) &&
                throw(ChecksumError("upload $upload_id ($name): got $(length(bytes)) bytes, the server lists $size"))
            isnothing(have) && _atomic_write(path, bytes; overwrite=false)
            want_local = got
        else
            want_local = want
        end
        isnothing(have) || have == want_local ||
            throw(ChecksumError("$path exists with different content than upload $upload_id; not overwritten"))
        push!(files, (path=path, name=name, upload_id=upload_id,
                      filesize=size isa Integer ? Int(size) : nothing,
                      sha256=want_local, verified=!isnothing(want)))
    end
    return (id=id, title=title, category=category, item_titles=item_titles,
            files=files, skipped=skipped, fields=found, form=form)
end
