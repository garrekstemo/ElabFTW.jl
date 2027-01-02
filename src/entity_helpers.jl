# Generic entity CRUD helpers for eLabFTW API v2
#
# These private helpers accept an `entity_type` string ("experiments" or "items")
# and implement the common REST patterns shared across entity types.

# eLabFTW stores `metadata` as a JSON string column; sending a nested object is
# rejected (error 3140). Dicts are serialized; pre-encoded strings pass through.
_encode_metadata(m::AbstractString) = m
_encode_metadata(m) = JSON.json(m)

"""
    _create_entity(entity_type; title, body, content_type, category, metadata, template) -> Int

Create a new entity. Returns the entity ID. `content_type` is the eLabFTW body
type: `2` = Markdown (default), `1` = HTML.
"""
function _create_entity(entity_type::String;
    title::Union{String, Nothing} = nothing,
    body::Union{String, Nothing} = nothing,
    content_type::Union{Int, Nothing} = nothing,
    category::Union{Int, Nothing} = nothing,
    metadata::Union{AbstractDict, AbstractString, Nothing} = nothing,
    template::Union{Int, Nothing} = nothing
)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type"

    payload = Dict{String, Any}()
    if !isnothing(template)
        payload["template"] = template
    end
    if !isnothing(title)
        payload["title"] = title
    end
    if !isnothing(body) && !isempty(body)
        payload["body"] = body
    end
    isnothing(content_type) || (payload["content_type"] = content_type)
    if !isnothing(category)
        payload["category"] = category
    end
    if !isnothing(metadata)
        payload["metadata"] = _encode_metadata(metadata)
    end

    response = _elabftw_post(url, payload)
    return _parse_id_from_response(response)
end

"""
    _get_entity(entity_type, id) -> Dict

Retrieve an entity by ID.
"""
function _get_entity(entity_type::String, id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id"
    response = _elabftw_request(url)
    return _json(response)
end

"""
    _update_entity(entity_type, id; title, body, content_type, metadata, kwargs...)

Update an existing entity. `title`, `body`, and `metadata` have special
handling (a non-nothing `body` sets `content_type`, default `2` = Markdown;
pass `content_type=1` for HTML, `nothing` to leave the type alone); every other kwarg is forwarded verbatim into
the PATCH body. This reaches fields like `rating`, `status`, `date`, `canread`,
`canwrite`, `custom_id` on experiments and `is_bookable`, `canbook_base`,
`book_max_minutes`, `is_procurable` on items without enumerating them all.
"""
function _update_entity(entity_type::String, id::Int;
    title::Union{String, Nothing} = nothing,
    body::Union{String, Nothing} = nothing,
    content_type::Union{Int, Nothing} = isnothing(body) ? nothing : 2,
    metadata::Union{AbstractDict, AbstractString, Nothing} = nothing,
    kwargs...
)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id"

    payload = Dict{String, Any}()
    if !isnothing(title)
        payload["title"] = title
    end
    if !isnothing(body)
        payload["body"] = body
    end
    isnothing(content_type) || (payload["content_type"] = content_type)
    if !isnothing(metadata)
        payload["metadata"] = _encode_metadata(metadata)
    end
    for (k, v) in kwargs
        payload[String(k)] = v
    end

    if isempty(payload)
        @warn "_update_entity called with no fields to update" entity_type id
        return
    end

    _elabftw_patch(url, payload)
    return nothing
end

"""
    _delete_entity(entity_type, id)

Delete an entity.
"""
function _delete_entity(entity_type::String, id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id"
    _elabftw_delete(url)
    return nothing
end

# eLabFTW 6.1.0 search parameters (spec components/parameters ExtraFields and
# Reaction*). Validated client-side so a typo fails before the round trip.
const _MAX_EXTRA_FIELDS = 20
const _REACTION_ROLES = ("reactant", "reagent", "catalyst", "solvent", "product")
const _REACTION_STRUCTURE_TYPES = ("smarts",)

function _check_search_610(extra_fields, reaction_structure_type, reaction_role, reaction_key)
    length(extra_fields) <= _MAX_EXTRA_FIELDS ||
        throw(ArgumentError("extra_fields: at most $_MAX_EXTRA_FIELDS names; got $(length(extra_fields))"))
    for name in extra_fields
        length(name) <= 255 ||
            throw(ArgumentError("extra_fields: each name must be at most 255 characters"))
    end
    isnothing(reaction_structure_type) ||
        String(reaction_structure_type) in _REACTION_STRUCTURE_TYPES ||
        throw(ArgumentError("reaction_structure_type must be one of $(join(_REACTION_STRUCTURE_TYPES, ", ")); got \"$reaction_structure_type\""))
    isnothing(reaction_role) || String(reaction_role) in _REACTION_ROLES ||
        throw(ArgumentError("reaction_role must be one of $(join(_REACTION_ROLES, ", ")); got \"$reaction_role\""))
    isnothing(reaction_key) || occursin(r"^[0-9a-f]{64}\z", reaction_key) ||
        throw(ArgumentError("reaction_key must be 64 lowercase hex characters"))
    return nothing
end

"""
    _list_entities(entity_type; limit, offset, order, sort, query, tags,
                   cat, owner, state, status, scope, extended,
                   related, related_origin, full, compound, extra_fields,
                   reaction_q, reaction_structure, reaction_structure_type,
                   reaction_exact, reaction_role, reaction_compound,
                   reaction_item, reaction_key) -> Vector{Dict}

List entities with pagination, sorting, and optional filtering. The 6.1.0
parameters are appended after the older ones and only when set, so a call
without them builds the same URL as before.
"""
function _list_entities(entity_type::String;
    limit::Int = 20,
    offset::Int = 0,
    order::Symbol = :date,
    sort::Symbol = :desc,
    query::Union{String, Nothing} = nothing,
    tags::Vector{String} = String[],
    cat::Union{Int, Vector{Int}, Nothing} = nothing,
    owner::Union{Int, Vector{Int}, Nothing} = nothing,
    state::Union{Int, Nothing} = nothing,
    status::Union{Int, Nothing} = nothing,
    scope::Union{Int, Nothing} = nothing,
    extended::Union{String, Nothing} = nothing,
    related::Union{Int, Nothing} = nothing,
    related_origin::Union{Symbol, Nothing} = nothing,
    full::Union{Int, Nothing} = nothing,
    compound::Union{Int, Nothing} = nothing,
    extra_fields::AbstractVector{<:AbstractString} = String[],
    reaction_q::Union{AbstractString, Nothing} = nothing,
    reaction_structure::Union{AbstractString, Nothing} = nothing,
    reaction_structure_type::Union{Symbol, String, Nothing} = nothing,
    reaction_exact::Bool = false,
    reaction_role::Union{Symbol, String, Nothing} = nothing,
    reaction_compound::Union{Int, Nothing} = nothing,
    reaction_item::Union{Int, Nothing} = nothing,
    reaction_key::Union{AbstractString, Nothing} = nothing,
)
    _check_enabled()
    _check_search_610(extra_fields, reaction_structure_type, reaction_role, reaction_key)

    params = [
        "limit=$limit",
        "offset=$offset",
        "order=$(order)",
        "sort=$(sort)"
    ]

    if !isnothing(query) && !isempty(query)
        push!(params, "q=$(HTTP.escapeuri(query))")
    end
    for tag in tags
        push!(params, "tags[]=$(HTTP.escapeuri(tag))")
    end
    if !isnothing(cat)
        push!(params, "category=" * _csv_ints(cat))
    end
    if !isnothing(owner)
        push!(params, "owner=" * _csv_ints(owner))
    end
    if !isnothing(state)
        push!(params, "state=$state")
    end
    if !isnothing(status)
        push!(params, "status=$status")
    end
    if !isnothing(scope)
        push!(params, "scope=$scope")
    end
    if !isnothing(extended) && !isempty(extended)
        push!(params, "extended=$(HTTP.escapeuri(extended))")
    end
    if !isnothing(related)
        push!(params, "related=$related")
    end
    if !isnothing(related_origin)
        push!(params, "related_origin=$(String(related_origin))")
    end
    if !isnothing(full)
        push!(params, "full=$full")
    end
    isnothing(compound) || push!(params, "compound=$compound")
    for name in extra_fields
        push!(params, "extra_fields[]=$(HTTP.escapeuri(name))")
    end
    isnothing(reaction_q) || push!(params, "reaction_q=$(HTTP.escapeuri(reaction_q))")
    isnothing(reaction_structure) ||
        push!(params, "reaction_structure=$(HTTP.escapeuri(reaction_structure))")
    isnothing(reaction_structure_type) ||
        push!(params, "reaction_structure_type=$(String(reaction_structure_type))")
    reaction_exact && !isnothing(reaction_structure_type) &&
        throw(ArgumentError("reaction_exact has no effect on a SMARTS pattern; leave one of the two out"))
    reaction_exact && push!(params, "reaction_exact=1")
    isnothing(reaction_role) || push!(params, "reaction_role=$(String(reaction_role))")
    isnothing(reaction_compound) || push!(params, "reaction_compound=$reaction_compound")
    isnothing(reaction_item) || push!(params, "reaction_item=$reaction_item")
    isnothing(reaction_key) || push!(params, "reaction_key=$reaction_key")

    url = "$(_elabftw_config.url)/api/v2/$entity_type?" * join(params, "&")
    response = _elabftw_request(url)
    return _json(response)
end

_csv_ints(v::Integer) = string(v)
# The server reads an empty filter as no filter, and would answer with everything.
_csv_ints(v::AbstractVector{<:Integer}) = isempty(v) ?
    throw(ArgumentError("a filter with no values matches nothing; leave it out to get everything")) : join(v, ",")

"""
    _duplicate_entity(entity_type, id) -> Int

Duplicate an entity. Returns the new entity ID.
"""
function _duplicate_entity(entity_type::String, id::Int;
    copy_files::Bool=false,
    link_to_original::Bool=true,
)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id"
    payload = Dict{String, Any}(
        "action" => "duplicate",
        "copyFiles" => copy_files,
        "linkToOriginal" => link_to_original,
    )
    response = _elabftw_post(url, payload)
    return _parse_id_from_response(response)
end

"""
    _collect_pages(fetch_page) -> Vector

Call `fetch_page(offset)` until it returns a page with nothing new, and return
every row once. The offset advances by the number of rows received, not the
number asked for, so a server that caps the page size does not end the listing
early. Each page starts with the last row of the one before. If it does not,
entries were added or removed in the meantime, and the listing starts again:
going on could skip some entries and keep others that no longer match.
"""
function _collect_pages(fetch_page)
    for _ in 1:5
        rows = _collect_pages_once(fetch_page)
        isnothing(rows) || return rows
    end
    throw(ParseError("the listing changed each time it was read, or the server sends the same " *
                     "page again and again; nothing was done with it"))
end

function _collect_pages_once(fetch_page)
    rows = Any[]
    seen = Set{Int}()
    offset = 0
    overlap = nothing
    while true
        page = _records(fetch_page(offset))
        isnothing(overlap) || (!isempty(page) && page[1]["id"] == overlap) || return nothing
        before = length(rows)
        for r in page
            r["id"] in seen && continue
            push!(seen, r["id"])
            push!(rows, r)
        end
        length(rows) == before && return rows
        overlap = length(page) > 1 ? page[end]["id"] : nothing
        offset += max(1, length(page) - 1)
    end
end

"""
    _find_all_entities(entity_type; query, tags, scope) -> Vector

All matching entities, each once, by ascending ID. Used by batch operations.
Paging by ID keeps the pages consistent: many entries share a date, and with the
default date order the server may return ties in a different order per page.
"""
_find_all_entities(entity_type::String;
    query::Union{String, Nothing} = nothing,
    tags::Vector{String} = String[],
    scope::Union{Int, Nothing} = nothing,
) = _collect_pages(offset -> _list_entities(entity_type; query=query, tags=tags,
        scope=scope, order=:id, sort=:asc, limit=100, offset=offset))
