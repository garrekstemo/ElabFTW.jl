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
    measurement_fields(entry; include=MEASUREMENT_FIELD, exclude=PERSONAL_FIELD)
        -> Vector{NamedTuple{(:name, :value, :unit)}}

Extra fields of an entry (as returned by [`get_experiment`](@ref) or
[`get_item`](@ref)) whose name matches `include` and does not match `exclude`.
By default these are measurement settings such as temperature, excitation
wavelength, laser power, atmosphere or sample mass; fields that may name a
person (owner, manager, user, email, phone ...) or are administrative are left
out. Pass your own `Regex` values to change the selection.
"""
function measurement_fields(entry::AbstractDict; include::Regex=MEASUREMENT_FIELD,
                            exclude::Regex=PERSONAL_FIELD)
    m = get(entry, "metadata", nothing)
    if m isa AbstractString
        m = isempty(m) ? nothing : JSON.parse(m)
    end
    out = @NamedTuple{name::String, value::Any, unit::Any}[]
    m isa AbstractDict || return out
    fields = get(m, "extra_fields", nothing)
    fields isa AbstractDict || return out
    for (k, f) in fields
        f isa AbstractDict || continue
        occursin(include, k) && !occursin(exclude, k) || continue
        push!(out, (name=String(k), value=get(f, "value", nothing), unit=get(f, "unit", nothing)))
    end
    return sort!(out; by=x -> x.name)
end

"""
    pull_experiment_files(id, dest; keep=!is_generated_file, fields=true,
                          include=MEASUREMENT_FIELD, exclude=PERSONAL_FIELD) -> NamedTuple

Download the raw data files of experiment `id` into the folder `dest`, under
their eLabFTW file names, and return what is needed to index them.

- Only active uploads whose name passes `keep` are downloaded (by default,
  everything that [`is_generated_file`](@ref) does not flag). The others are
  listed in `skipped`.
- Each file is checked against the server's SHA-256 when the server gives
  one. A file already in `dest` with the right hash is not downloaded again;
  one with a different hash raises an error rather than being overwritten.
  Two uploads with the same name get the upload id as a prefix.
- Files are written straight to `dest`; the download cache is not used.
- With `fields=true` the entry is fetched to read its measurement extra
  fields ([`measurement_fields`](@ref)) and its title, category and linked
  item titles. The entry is held in memory only. With `fields=false` only the
  upload list is requested and those values are empty.

Nothing else from the entry (body, comments, steps, links, uploader names) is
returned or written.

Returns `(id, title, category, item_titles, files, skipped, fields)` where
each element of `files` is `(path, name, upload_id, filesize, sha256)`.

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
                            include::Regex=MEASUREMENT_FIELD, exclude::Regex=PERSONAL_FIELD)
    _check_enabled()
    title = nothing; category = nothing; item_titles = String[]
    found = @NamedTuple{name::String, value::Any, unit::Any}[]
    if fields
        url = "$(_elabftw_config.url)/api/v2/$entity_type/$id"
        entry = JSON.parse(String(_elabftw_request(url).body))
        title = get(entry, "title", nothing)
        category = get(entry, "category_title", nothing)
        for l in something(get(entry, "items_links", nothing), Any[])
            t = get(l, "title", nothing)
            t isa AbstractString && push!(item_titles, t)
        end
        found = measurement_fields(entry; include=include, exclude=exclude)
        uploads = something(get(entry, "uploads", nothing), Any[])
        entry = nothing
    else
        uploads = _list_entity_uploads(entity_type, id)
    end

    files = @NamedTuple{path::String, name::String, upload_id::Int, filesize::Union{Int, Nothing}, sha256::String}[]
    skipped = String[]
    seen = Set{String}()
    for u in uploads
        get(u, "state", 1) == 1 || continue
        name = String(u["real_name"])
        if !keep(name)
            push!(skipped, name)
            continue
        end
        upload_id = Int(u["id"])
        name in seen && (name = "$(upload_id)_$name")
        push!(seen, name)
        mkpath(dest)
        path = joinpath(dest, name)
        want = get(u, "hash_algorithm", "") == "sha256" ? get(u, "hash", nothing) : nothing
        if isfile(path)
            have = bytes2hex(open(SHA.sha256, path))
            if want !== nothing && have != want
                error("$path exists with a different SHA-256 than upload $upload_id; not overwritten")
            end
        else
            url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/uploads/$upload_id?format=binary"
            bytes = _elabftw_request(url; accept="application/octet-stream").body
            have = bytes2hex(SHA.sha256(bytes))
            if want !== nothing && have != want
                error("upload $upload_id ($name): downloaded SHA-256 differs from the server's")
            end
            tmp = path * ".part"
            write(tmp, bytes)
            mv(tmp, path; force=true)
        end
        size = get(u, "filesize", nothing)
        push!(files, (path=path, name=name, upload_id=upload_id,
                      filesize=size isa Integer ? Int(size) : nothing, sha256=have))
    end
    return (id=id, title=title, category=category, item_titles=item_titles,
            files=files, skipped=skipped, fields=found)
end
