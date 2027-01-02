# Utility endpoints: instance info, favorites, import/export

"""
    instance_info() -> Dict

Get information about the eLabFTW instance (version, etc.).

# Example
```julia
info = instance_info()
println("eLabFTW version: ", info["elabftw_version"])
```
"""
function instance_info()
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/info"
    response = _elabftw_request(url)
    return _json(response)
end

const _EXTRA_FIELDS_KEYS_TYPES = ("experiments", "items", "experiments_templates", "items_types")

"""
    search_extra_fields_keys(; q="", limit=0, type=nothing) -> Vector{Dict}

Autocomplete for custom fields metadata keys in use across the team.
Results are sorted by frequency (most-used first) — useful for building
form UIs or checking if a key name is already conventional.

- `q::String` — substring match on key names (default `""` returns all)
- `limit::Int` — `-1` = no limit, `0` = user default setting, otherwise cap
- `type` — only look in one entity type: `:experiments`, `:items`,
  `:experiments_templates`, or `:items_types` (eLabFTW 6.1.0). Omitted, the
  server searches experiments and items.

Each row has `extra_fields_key` (the name) and `frequency` (count of uses).

# Example
```julia
for k in search_extra_fields_keys(q="concentration")
    println(k["extra_fields_key"], "  (used ", k["frequency"], " times)")
end
search_extra_fields_keys(type=:items_types)   # keys defined in resource templates
```

# Throws
- `ArgumentError` — `type` is not one of the four entity types.
"""
function search_extra_fields_keys(; q::AbstractString="", limit::Integer=0,
                                  type::Union{Symbol, AbstractString, Nothing}=nothing)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/extra_fields_keys?q=$(HTTP.escapeuri(String(q)))&limit=$limit"
    if !isnothing(type)
        t = String(type)
        t in _EXTRA_FIELDS_KEYS_TYPES ||
            throw(ArgumentError("search_extra_fields_keys: type must be one of $(join(_EXTRA_FIELDS_KEYS_TYPES, ", ")); got \"$t\""))
        url *= "&type=$t"
    end
    response = _elabftw_request(url)
    return _json(response)
end

"""
    list_favorite_tags() -> Vector{Dict}

List the current user's favorite tags.

Each entry has `users_id`, `tags_id`, and `tag` (the tag string). Pass
`tags_id` to [`remove_favorite_tag`](@ref).
"""
function list_favorite_tags()
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/favtags"
    response = _elabftw_request(url)
    return _json(response)
end

"""
    add_favorite_tag(tag::AbstractString)

Add a tag to the current user's favorites by tag name.

The tag must already exist in the current team (see [`list_team_tags`](@ref)).

# Example
```julia
add_favorite_tag("broken")
```
"""
function add_favorite_tag(tag::AbstractString)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/favtags"
    _elabftw_post(url, Dict{String, Any}("tag" => tag))
    return nothing
end

"""
    remove_favorite_tag(tags_id::Int)

Remove a tag from the current user's favorites.

`tags_id` is the team-level tag ID (the `tags_id` field returned by
[`list_favorite_tags`](@ref), not the favorite entry itself).
"""
function remove_favorite_tag(tags_id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/favtags/$tags_id"
    _elabftw_delete(url)
    return nothing
end

"""
    import_file(filepath::String; entity_type=:experiments, category=nothing) -> Int

Import a file (.eln, .csv, etc.) into eLabFTW. Returns the **number** of entries
that were imported. The server does not say which IDs they got.

# Arguments
- `filepath::String` — Path to file to import
- `entity_type::Symbol` — Target type: `:experiments` or `:items` (default: `:experiments`)
- `category::Union{Int, Nothing}` — Category ID for the imported entity
"""
function import_file(filepath::String;
    entity_type::Symbol=:experiments,
    category::Union{Int, Nothing}=nothing
)
    _check_enabled()
    isfile(filepath) || throw(ArgumentError("File not found: $filepath"))
    etype = _etype(entity_type)
    url = "$(_elabftw_config.url)/api/v2/import"
    headers = _auth_headers()
    # Route through _run_with_retry so import_file gets the same typed errors,
    # read-only check, and redirect=false handling as every other
    # call (the "every failure is an ElabFTWError" contract). The file IO is
    # opened inside the closure so each retry attempt reads from the start.
    response = _run_with_retry("POST", url) do
        io = open(filepath)
        try
            form_data = Dict{String, Any}(
                "file" => io,
                "entity_type" => etype,
            )
            isnothing(category) || (form_data["category"] = string(category))
            HTTP.post(url, headers, HTTP.Form(form_data); _http_opts()...)
        finally
            close(io)
        end
    end
    return _parse_id_from_response(response)
end

# Export formats accepted by GET /{entity_type}/{id}?format=... per the spec
# ("json" is the default API representation, not a file export).
const _EXPORT_FORMATS = ("csv", "eln", "elnhtml", "json", "qrpdf", "qrpng",
                         "qrsvg", "pdf", "pdfa", "zip", "zipa")

"""
    create_export(entity_type::Symbol, id::Int; format="eln") -> Vector{UInt8}

Export an entity in the requested format and return the raw bytes
(the whole export is buffered in memory). Use [`download_export`](@ref) to
save directly to a file.

The API serves exports from the entity endpoint itself:
`GET /api/v2/{entity_type}/{id}?format=...`.

# Arguments
- `entity_type::Symbol` — `:experiments` or `:items`
- `id::Int` — Entity ID
- `format::String` — One of `"csv"`, `"eln"`, `"elnhtml"`, `"json"`,
  `"qrpdf"`, `"qrpng"`, `"qrsvg"` (eLabFTW 6.1.0), `"pdf"`, `"pdfa"`
  (archive PDF/A), `"zip"`,
  `"zipa"` (archive zip). Default: `"eln"`.
"""
function create_export(entity_type::Symbol, id::Int; format::String="eln")
    _check_enabled()
    format in _EXPORT_FORMATS ||
        throw(ArgumentError("create_export: format must be one of $(join(_EXPORT_FORMATS, ", ")); got \"$format\""))
    etype = _etype(entity_type)
    url = "$(_elabftw_config.url)/api/v2/$etype/$id?format=$format"
    response = _elabftw_request(url; accept="application/octet-stream")
    _check_made_file(response, format)
    # Return the raw binary content — caller should write to file
    return response.body
end

"""
    download_export(entity_type::Symbol, id::Int, filepath::String; format="eln")

Export an entity and save to a local file.

# Arguments
- `entity_type::Symbol` — `:experiments` or `:items`
- `id::Int` — Entity ID
- `filepath::String` — Local path to save the export
- `format::String` — Export format (see [`create_export`](@ref)); default `"eln"`

# Example
```julia
download_export(:experiments, 42, "experiment_42.eln")
```
"""
function download_export(entity_type::Symbol, id::Int, filepath::String; format::String="eln")
    data = create_export(entity_type, id; format=format)
    _atomic_write(filepath, data)
    @info "Exported" entity_type id filepath
    return filepath
end

"""
    create_upload_from_string(entity_type::Symbol, id::Int; real_name, file_type, content, group_id=nothing) -> Int

Create an attachment from a string instead of a local file
(`POST /{entity_type}/{id}/uploads` with `action=createfromstring`, eLabFTW
6.1.0). Returns the new upload ID. The 6.1.0 OpenAPI spec spells the action
`create_from_string`, but the server only accepts `createfromstring`
(checked against makimono, 2026-11-30).

# Arguments
- `entity_type::Symbol` — `:experiments`, `:items`, `:experiments_templates`, or `:items_types`
- `id::Int` — Entity ID
- `real_name` — Name of the new attachment, e.g. `"spectrum.json"`
- `file_type` — One of `"chemjson"`, `"json"`, `"mol"`, `"png"`, `"rxn"`, `"xlsx"`
  (a String or Symbol)
- `content` — File contents. For PNG, a base64 data URL (`"data:image/png;base64,..."`).
- `group_id::Int` — Attachment group of the entity; omitted means the Default group

# Example
```julia
create_upload_from_string(:experiments, 42;
    real_name="fit.json", file_type="json", content=JSON.json(fit_params))
```

# Throws
- `ArgumentError` — unknown `entity_type` or `file_type`.
"""
create_upload_from_string(entity_type::Symbol, id::Int;
    real_name::AbstractString,
    file_type::Union{AbstractString, Symbol},
    content::AbstractString,
    group_id::Union{Int, Nothing}=nothing,
) = _create_upload_from_string(entity_type, id;
        real_name=real_name, file_type=file_type, content=content, group_id=group_id)

"""
    post_instance_action(action::String; kwargs...) -> Union{Int, Nothing}

Run a sysadmin-level instance action via `POST /instance`. Returns the integer
from the `Location` header on success, or `nothing` when the server returns no
location (e.g. `clearlockedoutdevices`).

Supported `action` values and required extra keyword arguments:

| action                | extra kwargs                             |
|:----------------------|:-----------------------------------------|
| `"allowuntrusted"`    | —                                        |
| `"clearlockedoutdevices"` | —                                    |
| `"test"`              | `email::String`                          |
| `"email"`             | `target::String`, `subject::String`, `body::String` |
| `"emailbookers"`      | `entity_id::Int`, `subject::String`, `body::String` |
| `"emailteam"`         | `target::String`, `subject::String`, `body::String` |

Requires Sysadmin permissions for most actions.

# Example
```julia
post_instance_action("test"; email="sysadmin@example.org")
post_instance_action("email";
    target="active_users",
    subject="Planned maintenance",
    body="The instance will be unavailable tonight.")
```
"""
function post_instance_action(action::String; kwargs...)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/instance"
    payload = Dict{String, Any}("action" => action)
    for (k, v) in kwargs
        k === :action && throw(ArgumentError("post_instance_action: the action is given twice"))
        payload[String(k)] = v
    end
    response = _elabftw_post(url, payload)
    loc = HTTP.header(response, "Location", "")
    isempty(loc) && return nothing
    m = match(r"/(\d+)$", loc)
    isnothing(m) && return nothing
    return tryparse(Int, m.captures[1])
end
