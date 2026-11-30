# Step groups and upload (attachment) groups (eLabFTW 6.1.0)
#
# Experiments, resources and their templates can organise steps and
# attachments into named groups. The "Default" group is implicit: it is never
# returned, created, renamed or deleted, and members of it have a null
# `group_id`.

const _GROUP_ENTITY_TYPES = (:experiments, :items, :experiments_templates, :items_types)

function _group_etype(entity_type::Symbol)
    entity_type in _GROUP_ENTITY_TYPES || throw(ArgumentError(
        "entity_type must be one of $(join(repr.(_GROUP_ENTITY_TYPES), ", ")); got $(repr(entity_type))"))
    return String(entity_type)
end

_group_url(kind::String, entity_type::Symbol, id::Int) =
    "$(_elabftw_config.url)/api/v2/$(_group_etype(entity_type))/$id/$(kind)_groups"

function _group_list(kind::String, entity_type::Symbol, id::Int)
    _check_enabled()
    response = _elabftw_request(_group_url(kind, entity_type, id))
    return JSON.parse(String(response.body))
end

function _group_get(kind::String, entity_type::Symbol, id::Int, group_id::Int)
    _check_enabled()
    response = _elabftw_request("$(_group_url(kind, entity_type, id))/$group_id")
    return JSON.parse(String(response.body))
end

function _group_create(kind::String, entity_type::Symbol, id::Int, title::AbstractString)
    _check_enabled()
    response = _elabftw_post(_group_url(kind, entity_type, id), Dict("title" => String(title)))
    return _parse_id_from_response(response)
end

function _group_rename(kind::String, entity_type::Symbol, id::Int, group_id::Int, title::AbstractString)
    _check_enabled()
    response = _elabftw_patch("$(_group_url(kind, entity_type, id))/$group_id",
        Dict("title" => String(title)))
    return JSON.parse(String(response.body))
end

function _group_delete(kind::String, entity_type::Symbol, id::Int, group_id::Int)
    _check_enabled()
    _elabftw_delete("$(_group_url(kind, entity_type, id))/$group_id")
    return nothing
end

function _group_reorder(kind::String, entity_type::Symbol, id::Int, ordering::Vector{Int})
    _check_enabled()
    response = _elabftw_patch(_group_url(kind, entity_type, id), Dict("ordering" => ordering))
    return JSON.parse(String(response.body))
end

# `grouped` is a vector of `group_id => ids` pairs; `nothing` is the Default group.
function _group_move(kind::String, entity_type::Symbol, id::Int, grouped)
    _check_enabled()
    etype = _group_etype(entity_type)
    key = kind * "_ids"
    body = Dict("grouped_ordering" => Any[
        Dict{String, Any}("group_id" => gid, key => collect(Int, ids)) for (gid, ids) in grouped
    ])
    response = _elabftw_patch("$(_elabftw_config.url)/api/v2/$etype/$id/$(kind)s", body)
    return JSON.parse(String(response.body))
end

# =============================================================================
# Step groups
# =============================================================================

"""
    list_step_groups(entity_type::Symbol, id::Int) -> Vector{Dict}

List the named step groups of an entity, ordered by their `ordering` value.
The implicit Default group is not included.

`entity_type` is one of `:experiments`, `:items`, `:experiments_templates` or
`:items_types`; anything else throws `ArgumentError`.

# Example
```julia
groups = list_step_groups(:experiments, 42)
```
"""
list_step_groups(entity_type::Symbol, id::Int) = _group_list("step", entity_type, id)

"""
    get_step_group(entity_type::Symbol, id::Int, group_id::Int) -> Dict

Get a single step group (`id`, `entity_id`, `title`, `ordering`).
"""
get_step_group(entity_type::Symbol, id::Int, group_id::Int) =
    _group_get("step", entity_type, id, group_id)

"""
    create_step_group(entity_type::Symbol, id::Int, title::AbstractString) -> Int

Create a named step group, appended after the existing groups. Returns the group ID.

# Example
```julia
gid = create_step_group(:experiments, 42, "Sample preparation")
```
"""
create_step_group(entity_type::Symbol, id::Int, title::AbstractString) =
    _group_create("step", entity_type, id, title)

"""
    rename_step_group(entity_type::Symbol, id::Int, group_id::Int, title::AbstractString) -> Dict

Rename a step group. Returns the updated group.
"""
rename_step_group(entity_type::Symbol, id::Int, group_id::Int, title::AbstractString) =
    _group_rename("step", entity_type, id, group_id, title)

"""
    delete_step_group(entity_type::Symbol, id::Int, group_id::Int)

Delete a step group. Its steps are preserved and move to the Default group
(`group_id` becomes `null`).
"""
delete_step_group(entity_type::Symbol, id::Int, group_id::Int) =
    _group_delete("step", entity_type, id, group_id)

"""
    reorder_step_groups(entity_type::Symbol, id::Int, ordering::Vector{Int}) -> Vector{Dict}

Set the display order of the named step groups. `ordering` lists group IDs in
the desired order; all must belong to the entity. Omitted groups keep their
existing ordering value. Returns the updated list of groups.
"""
reorder_step_groups(entity_type::Symbol, id::Int, ordering::Vector{Int}) =
    _group_reorder("step", entity_type, id, ordering)

"""
    reorder_steps(entity_type::Symbol, id::Int, grouped) -> Vector{Dict}

Move and reorder steps within groups. `grouped` is a vector of
`group_id => step_ids` pairs, using `nothing` as the `group_id` for the Default
group. Each step may appear once; omitted steps are unchanged. Immutable steps
cannot be moved. Group order itself is set with [`reorder_step_groups`](@ref).
Returns the updated step list.

# Example
```julia
reorder_steps(:experiments, 42, [nothing => [1], gid => [4, 3]])
```
"""
reorder_steps(entity_type::Symbol, id::Int, grouped) =
    _group_move("step", entity_type, id, grouped)

# =============================================================================
# Upload groups
# =============================================================================

"""
    list_upload_groups(entity_type::Symbol, id::Int) -> Vector{Dict}

List the named attachment groups of an entity, ordered by their `ordering`
value. The implicit Default group is not included.

`entity_type` is one of `:experiments`, `:items`, `:experiments_templates` or
`:items_types`; anything else throws `ArgumentError`.
"""
list_upload_groups(entity_type::Symbol, id::Int) = _group_list("upload", entity_type, id)

"""
    get_upload_group(entity_type::Symbol, id::Int, group_id::Int) -> Dict

Get a single attachment group (`id`, `entity_id`, `entity_type`, `title`, `ordering`).
"""
get_upload_group(entity_type::Symbol, id::Int, group_id::Int) =
    _group_get("upload", entity_type, id, group_id)

"""
    create_upload_group(entity_type::Symbol, id::Int, title::AbstractString) -> Int

Create a named attachment group, appended after the existing groups. Returns the group ID.
"""
create_upload_group(entity_type::Symbol, id::Int, title::AbstractString) =
    _group_create("upload", entity_type, id, title)

"""
    rename_upload_group(entity_type::Symbol, id::Int, group_id::Int, title::AbstractString) -> Dict

Rename an attachment group. Returns the updated group.
"""
rename_upload_group(entity_type::Symbol, id::Int, group_id::Int, title::AbstractString) =
    _group_rename("upload", entity_type, id, group_id, title)

"""
    delete_upload_group(entity_type::Symbol, id::Int, group_id::Int)

Delete an attachment group. Its attachments are preserved and move to the
Default group (`group_id` becomes `null`).
"""
delete_upload_group(entity_type::Symbol, id::Int, group_id::Int) =
    _group_delete("upload", entity_type, id, group_id)

"""
    reorder_upload_groups(entity_type::Symbol, id::Int, ordering::Vector{Int}) -> Vector{Dict}

Set the display order of the named attachment groups. `ordering` lists group
IDs in the desired order; all must belong to the entity. Returns the updated
list of groups.
"""
reorder_upload_groups(entity_type::Symbol, id::Int, ordering::Vector{Int}) =
    _group_reorder("upload", entity_type, id, ordering)

"""
    reorder_uploads(entity_type::Symbol, id::Int, grouped) -> Vector{Dict}

Move and reorder attachments within groups. `grouped` is a vector of
`group_id => upload_ids` pairs, using `nothing` as the `group_id` for the
Default group. This is the only way to change an attachment's group. Returns
the updated upload list.

# Example
```julia
reorder_uploads(:items, 7, [nothing => [1], gid => [4, 3]])
```
"""
reorder_uploads(entity_type::Symbol, id::Int, grouped) =
    _group_move("upload", entity_type, id, grouped)
