# Experiment templates and items types

# =============================================================================
# Experiment templates
# =============================================================================

"""
    list_experiment_templates(; limit=20, offset=0) -> Vector{Dict}

List experiment templates.

# Example
```julia
templates = list_experiment_templates()
for t in templates
    println(t["id"], ": ", t["title"])
end
```
"""
function list_experiment_templates(; limit::Int=20, offset::Int=0)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/experiments_templates?limit=$limit&offset=$offset"
    response = _elabftw_request(url)
    return _json(response)
end

"""
    create_experiment_template(; title, body) -> Int

Create a new experiment template. Returns the template ID.

# Example
```julia
id = create_experiment_template(title="FTIR analysis template", body="## Protocol\\n...")
```
"""
function create_experiment_template(; title::String, body::String="", content_type::Union{Int, Nothing}=isempty(body) ? nothing : 2)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/experiments_templates"
    payload = Dict{String, Any}("title" => title)
    isempty(body) || (payload["body"] = body)
    isnothing(content_type) || (payload["content_type"] = content_type)
    response = _elabftw_post(url, payload)
    return _parse_id_from_response(response)
end

"""
    get_experiment_template(id::Int) -> Dict

Retrieve an experiment template by ID.
"""
function get_experiment_template(id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/experiments_templates/$id"
    response = _elabftw_request(url)
    return _json(response)
end

"""
    update_experiment_template(id::Int; title, body)

Update an experiment template.
"""
function update_experiment_template(id::Int;
    title::Union{String, Nothing}=nothing,
    body::Union{String, Nothing}=nothing,
    content_type::Union{Int, Nothing}=isnothing(body) ? nothing : 2
)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/experiments_templates/$id"
    payload = Dict{String, Any}()
    !isnothing(title) && (payload["title"] = title)
    !isnothing(body) && (payload["body"] = body)
    !isnothing(content_type) && (payload["content_type"] = content_type)
    isempty(payload) && return nothing
    _elabftw_patch(url, payload)
    return nothing
end

"""
    delete_experiment_template(id::Int)

Delete an experiment template.
"""
function delete_experiment_template(id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/experiments_templates/$id"
    _elabftw_delete(url)
    return nothing
end

"""
    duplicate_experiment_template(id::Int) -> Int

Duplicate an experiment template. Returns the new template ID.
"""
function duplicate_experiment_template(id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/experiments_templates/$id"
    response = _elabftw_post(url, Dict("action" => "duplicate"))
    return _parse_id_from_response(response)
end

# =============================================================================
# Items types (resource templates)
# =============================================================================

"""
    list_items_types(; limit=20, offset=0) -> Vector{Dict}

List item types (resource category definitions).

# Example
```julia
types = list_items_types()
for t in types
    println(t["id"], ": ", t["title"])
end
```
"""
function list_items_types(; limit::Int=20, offset::Int=0)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/items_types?limit=$limit&offset=$offset"
    response = _elabftw_request(url)
    return _json(response)
end

"""
    create_items_type(; title, body, metadata) -> Int

Create a new items type. Returns the type ID.

# Arguments
- `title::String` — Type name (e.g., "Sample", "Instrument")
- `body::String` — Default body template for new items of this type
- `metadata::Union{AbstractDict, AbstractString, Nothing}` — Extra fields schema (Dict is JSON-encoded; a String is sent as-is)

# Example
```julia
id = create_items_type(title="Sample", body="Template for lab samples")
```
"""
function create_items_type(; title::String, body::String="", content_type::Union{Int, Nothing}=isempty(body) ? nothing : 2, metadata::Union{AbstractDict, AbstractString, Nothing}=nothing)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/items_types"
    payload = Dict{String, Any}("title" => title)
    isempty(body) || (payload["body"] = body)
    isnothing(content_type) || (payload["content_type"] = content_type)
    !isnothing(metadata) && (payload["metadata"] = _encode_metadata(metadata))
    response = _elabftw_post(url, payload)
    return _parse_id_from_response(response)
end

"""
    get_items_type(id::Int) -> Dict

Retrieve an items type by ID.
"""
function get_items_type(id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/items_types/$id"
    response = _elabftw_request(url)
    return _json(response)
end

"""
    update_items_type(id::Int; title, body, metadata)

Update an items type.
"""
function update_items_type(id::Int;
    title::Union{String, Nothing}=nothing,
    body::Union{String, Nothing}=nothing,
    content_type::Union{Int, Nothing}=isnothing(body) ? nothing : 2,
    metadata::Union{AbstractDict, AbstractString, Nothing}=nothing
)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/items_types/$id"
    payload = Dict{String, Any}()
    !isnothing(title) && (payload["title"] = title)
    !isnothing(body) && (payload["body"] = body)
    !isnothing(content_type) && (payload["content_type"] = content_type)
    !isnothing(metadata) && (payload["metadata"] = _encode_metadata(metadata))
    isempty(payload) && return nothing
    _elabftw_patch(url, payload)
    return nothing
end

"""
    delete_items_type(id::Int)

Delete an items type.
"""
function delete_items_type(id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/items_types/$id"
    _elabftw_delete(url)
    return nothing
end

# =============================================================================
# Propagating template changes
# =============================================================================

"""
    update_entries_from_template(entity_type::Symbol, id::Int) -> Dict

Push a template's tags, links and custom fields to the entries created from it
(eLabFTW 6.1.0 `updateentries` action, `PATCH /{entity_type}/{id}`).
`entity_type` is `:experiments_templates` (experiment templates) or
`:items_types` (resource templates).

Missing tags, links and custom fields are added to every writable entry made
from the template; existing field definitions and values are kept. Locked,
archived and deleted entries are left alone. Returns the parsed server
response. The spec's prose says it "returns updated and skipped counts"
(e.g. `Dict("updated" => 4, "skipped" => 1)`) but gives no response schema,
so check the keys against your server.

# Example
```julia
update_items_type(12; metadata=new_schema)
res = update_entries_from_template(:items_types, 12)
println(res["updated"], " entries updated, ", res["skipped"], " skipped")
```

# Throws
- `ArgumentError` — `entity_type` is not `:experiments_templates` or `:items_types`.
"""
function update_entries_from_template(entity_type::Symbol, id::Int)
    _check_enabled()
    entity_type === :experiments_templates || entity_type === :items_types ||
        throw(ArgumentError("update_entries_from_template: entity_type must be :experiments_templates or :items_types; got :$entity_type"))
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id"
    response = _elabftw_patch(url, Dict{String, Any}("action" => "updateentries"))
    return _json(response)
end
