# Provenance helpers: log_to_elab, tags_from_sample

# =============================================================================
# .elab_id helpers (idempotent logging)
# =============================================================================

"""Return path for .elab_id file next to the running script, or nothing."""
function _elab_id_path()
    prog = Base.PROGRAM_FILE
    (isempty(prog) || !isfile(prog)) && return nothing
    return joinpath(dirname(abspath(prog)), ".elab_id")
end

# The marker file holds one entry per title, so several scripts (or several
# titles in one script) can share a folder. The top-level `id` and `title` repeat
# the last entry written: that is the whole format of versions up to 0.4, which
# can therefore still read the file, and whose files are still read here.
function _read_elab_entries(path::String)
    isfile(path) || return Dict{String, Any}[]
    try
        data = JSON.parsefile(path)
        rows = haskey(data, "entries") ? data["entries"] : [data]
        return [Dict{String, Any}("id" => Int(r["id"]), "title" => String(r["title"]),
                                  "url" => get(r, "url", nothing)) for r in rows]
    catch e
        e isa InterruptException && rethrow()
        # Carrying on would create a duplicate experiment.
        throw(ParseError("cannot read $path, which links this script to its experiment. " *
                         "Repair it, or delete it to start a new experiment."))
    end
end

"""Experiment ID recorded for `title` on the configured server, or nothing."""
function _read_elab_id(title::String)
    path = _elab_id_path()
    isnothing(path) && return nothing
    for e in _read_elab_entries(path)
        # IDs only mean something on the server that issued them.
        e["title"] == title && e["url"] in (nothing, _elabftw_config.url) && return e["id"]::Int
    end
    return nothing
end

"""Record the experiment ID for `title` in the .elab_id file."""
function _write_elab_id(id::Int, title::String)
    path = _elab_id_path()
    isnothing(path) && return
    url = _elabftw_config.url
    entries = filter(e -> !(e["title"] == title && e["url"] in (nothing, url)), _read_elab_entries(path))
    push!(entries, Dict{String, Any}("id" => id, "title" => title, "url" => url))
    _atomic_write(path, JSON.json(Dict("id" => id, "title" => title, "entries" => entries)))
    return
end

# =============================================================================
# Bringing an existing experiment to the wanted state
# =============================================================================

# Checked before anything is sent, so a wrong path cannot leave a half-written entry.
function _check_attachments(filepaths::Vector{String})
    for f in filepaths
        isfile(f) || throw(ArgumentError("log_to_elab: attachment not found: $f"))
    end
    allunique(basename.(filepaths)) ||
        throw(ArgumentError("log_to_elab: two attachments have the same file name; " *
                            "attachments are matched by name, so names must differ"))
    return nothing
end

"""
Replace attachments by filename. A file the entry already holds unchanged is
left alone. Otherwise the new file is uploaded before the old one is deleted, so
a failed upload cannot lose the old file.
"""
function _replace_attachments(experiment_id::Int, filepaths::Vector{String})
    isempty(filepaths) && return
    existing = filter(u -> get(u, "state", 1) == 1, _list_entity_uploads("experiments", experiment_id))
    for filepath in filepaths
        fname = basename(filepath)
        olds = filter(u -> get(u, "real_name", "") == fname, existing)
        hash = bytes2hex(open(SHA.sha256, filepath))
        same = findfirst(u -> _server_sha256(u) == hash, olds)
        isnothing(same) ? upload_to_experiment(experiment_id, filepath; comment=fname) :
                          deleteat!(olds, same)
        for u in olds
            _delete_entity_upload("experiments", experiment_id, Int(u["id"]))
        end
    end
end

"""SHA-256 the server recorded for an upload, in lowercase, or nothing."""
function _server_sha256(upload::AbstractDict)
    hash = get(upload, "hash", nothing)
    return get(upload, "hash_algorithm", nothing) == "sha256" && hash isa AbstractString &&
        !isempty(hash) ? lowercase(hash) : nothing
end

# Only the differences are sent, so a failure part-way never strips the entry of
# tags it should keep.
function _sync_tags(experiment_id::Int, tags::Vector{String})
    current = list_experiment_tags(experiment_id)
    for t in current
        t["tag"] in tags || untag_experiment(experiment_id, Int(t["tag_id"]))
    end
    have = Set(t["tag"] for t in current)
    for tag in unique(tags)
        tag in have || tag_experiment(experiment_id, tag)
    end
end

_metadata_dict(::Nothing) = Dict{String, Any}()
function _metadata_dict(m::AbstractString)
    isempty(strip(m)) && return Dict{String, Any}()
    parsed = try
        JSON.parse(m)
    catch
        nothing
    end
    parsed isa AbstractDict || throw(ParseError("entry metadata is not a JSON object"))
    return _metadata_dict(parsed)
end
_metadata_dict(m::AbstractDict) = Dict{String, Any}(String(k) => v for (k, v) in m)

# Merge `new` into an entry's `current` metadata the way the server does when it
# creates an entry from a template: known extra fields keep their definition and
# take the new value, other fields and other top-level keys are added.
function _merge_metadata(current, new)
    merged = _metadata_dict(current)
    for (k, v) in _metadata_dict(new)
        if k == "extra_fields" && v isa AbstractDict
            fields = _metadata_dict(get(merged, k, nothing))
            for (name, f) in _metadata_dict(v)
                old = get(fields, name, nothing)
                if old isa AbstractDict && f isa AbstractDict
                    f = _metadata_dict(f)
                    haskey(f, "value") &&
                        (fields[name] = merge(_metadata_dict(old), Dict{String, Any}("value" => f["value"])))
                else
                    fields[name] = f
                end
            end
            merged[k] = fields
        else
            merged[k] = v
        end
    end
    return merged
end

# =============================================================================
# Idempotent log_to_elab
# =============================================================================

"""
    log_to_elab(; title, body, content_type, attachments, tags, category, metadata, template) -> Int

Log analysis results to eLabFTW. Idempotent: if a `.elab_id` file exists next
to the running script with a matching title, updates the existing experiment
instead of creating a new one.

`body` is sent with `content_type` — `2` = Markdown (default), `1` = HTML.

Pass `template` (an experiment template ID) when the team only allows
creating experiments from a template. The new experiment copies the template,
and a non-empty `body` or a `category` replaces the template's. `metadata` is
merged into the template's: values under `extra_fields` fill the template's
fields (the template keeps their definitions), and other top-level keys are
added. Keep passing `template` on later runs: no new copy is made, and it tells
the function to merge `metadata` again instead of replacing the template's fields.

Returns the experiment ID.

# Idempotency mechanism

The first run creates the experiment and records its ID under `title` in a
`.elab_id` marker file in the directory of the running script
(`Base.PROGRAM_FILE`). Re-runs with the same `title` update that experiment:

- `body` and `category` are replaced if given; an empty `body` leaves the
  existing text alone.
- `metadata` is replaced if given, or merged when `template` is passed.
- Tags are reset to the ones passed.
- Attachments with matching file names are replaced; unchanged files are not
  uploaded again.

Several titles can share one marker file. The ID is recorded as soon as the
experiment exists, so a run that fails later is continued by the next one
instead of starting a duplicate. An unreadable marker file is an error for the
same reason.

!!! warning
    In the REPL or a notebook `Base.PROGRAM_FILE` is empty, so no `.elab_id`
    marker can be written and every call creates a new experiment. Run your
    analysis as a script (`julia analyze.jl`) for idempotent updates.

# Examples
```julia
# First run: creates experiment, writes .elab_id next to the script
log_to_elab(title="FTIR: CN stretch fit", body="Results here")

# Re-run: updates the existing experiment
log_to_elab(title="FTIR: CN stretch fit", body="Updated results",
            attachments=["fit_results.csv"], tags=["ftir"])

# Team requires templates: create from template 603
log_to_elab(title="FTIR: CN stretch fit", body="Results here", template=603)
```
"""
function log_to_elab(;
    title::String,
    body::String = "",
    content_type::Int = 2,
    attachments::Vector{String} = String[],
    tags::Vector{String} = String[],
    category::Union{Int, Nothing} = nothing,
    metadata::Union{AbstractDict, AbstractString, Nothing} = nothing,
    template::Union{Int, Nothing} = nothing
)
    _check_enabled()
    _check_attachments(attachments)
    id = _read_elab_id(title)
    created = isnothing(id)

    if created
        if isnothing(template)
            id = create_experiment(; title=title, body=body, content_type=content_type, category=category, metadata=metadata)
            _write_elab_id(id, title)
        else
            # When copying a template the server ignores `body` and
            # `category`, and merges only `extra_fields` from `metadata`.
            # Set the rest with a follow-up update.
            id = _create_entity("experiments"; template=template, title=title, metadata=metadata)
            _write_elab_id(id, title)
            others = filter(p -> p.first != "extra_fields", _metadata_dict(metadata))
            _log_update(id; body=body, content_type=content_type, category=category,
                        metadata=isempty(others) ? nothing : others, merge_metadata=true)
        end
        for filepath in attachments
            upload_to_experiment(id, filepath; comment=basename(filepath))
        end
        isempty(tags) || tag_experiment(id, unique(tags))
    else
        # Re-runs must be idempotent: if the caller trims `tags`, the
        # experiment's tag set must shrink accordingly rather than accumulate
        # previous runs' labels.
        _log_update(id; title=title, body=body, content_type=content_type, category=category,
                    metadata=metadata, merge_metadata=!isnothing(template))
        _replace_attachments(id, attachments)
        _sync_tags(id, tags)
    end

    exp_url = "$(_elabftw_config.url)/experiments.php?mode=view&id=$id"
    @info "eLabFTW: $(created ? "created" : "updated") experiment" id url=exp_url
    return id
end

# PATCH only the fields that were given.
function _log_update(id::Int; title=nothing, body::String, content_type::Int, category,
                     metadata, merge_metadata::Bool)
    fields = Dict{Symbol, Any}()
    isnothing(title) || (fields[:title] = title)
    isempty(body) || (fields[:body] = body; fields[:content_type] = content_type)
    isnothing(category) || (fields[:category] = category)
    if !isnothing(metadata)
        fields[:metadata] = merge_metadata ?
            _merge_metadata(get(get_experiment(id), "metadata", nothing), metadata) : metadata
    end
    isempty(fields) || update_experiment(id; fields...)
    return nothing
end

"""
    tags_from_sample(sample::AbstractDict; include=nothing, exclude=["_id", "path", "date"]) -> Vector{String}

Extract tags from sample metadata dictionary.

By default, extracts values from common fields (solute, solvent, material, etc.)
and excludes internal fields (_id, path, date). Tags come in the alphabetical
order of their field names, so the same sample always gives the same list.

# Arguments
- `sample::Dict` — Sample metadata (e.g., from `spec.sample`)
- `include::Vector{Symbol}` — Only include these fields (default: all except excluded)
- `exclude::Vector{String}` — Fields to skip (default: ["_id", "path", "date"])

# Example
```julia
sample = Dict("solute" => "NH4SCN", "solvent" => "DMF", "concentration" => "1.0M")
tags = tags_from_sample(sample)
# => ["1.0M", "NH4SCN", "DMF"]
```
"""
function tags_from_sample(sample::AbstractDict;
    include::Union{Nothing, Vector{Symbol}} = nothing,
    exclude::Vector{String} = ["_id", "path", "date", "pathlength"]
)
    tags = String[]

    for k in sort!(collect(keys(sample)); by=string)
        v = sample[k]
        string(k) in exclude && continue
        if !isnothing(include) && Symbol(k) ∉ include
            continue
        end
        v isa AbstractString || continue
        isempty(v) && continue
        push!(tags, v)
    end

    return unique(tags)
end
