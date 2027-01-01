# Generic sub-resource helpers for eLabFTW API v2
#
# Tags, uploads, steps, and links follow the same REST patterns
# across experiments and items. These helpers accept entity_type.

# =============================================================================
# Tags
# =============================================================================

function _tag_entity(entity_type::String, id::Int, tag::String)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/tags"
    _elabftw_post(url, Dict("tag" => tag))
    return nothing
end

function _tag_entity(entity_type::String, id::Int, tags::Vector{String})
    for tag in tags
        _tag_entity(entity_type, id, tag)
    end
    return nothing
end

function _untag_entity(entity_type::String, id::Int, tag_id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/tags/$tag_id"
    _elabftw_patch(url, Dict("action" => "unreference"))
    return nothing
end

function _list_entity_tags(entity_type::String, id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/tags"
    response = _elabftw_request(url)
    return _json(response)
end

function _clear_entity_tags(entity_type::String, id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/tags"
    _elabftw_delete(url)
    return nothing
end

# =============================================================================
# Uploads
# =============================================================================

function _upload_to_entity(entity_type::String, id::Int, filepath::String;
    comment::String="",
    group_id::Union{Int, Nothing}=nothing,
)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/uploads"
    response = isnothing(group_id) ?
        _elabftw_upload(url, filepath; comment=comment) :
        _elabftw_upload_grouped(url, filepath, comment, group_id)
    return _parse_id_from_response(response)
end

# Like `_elabftw_upload`, plus the 6.1.0 `group_id` form field (an attachment
# group of the entity). Kept separate so uploads without a group send exactly
# the same form as before.
function _elabftw_upload_grouped(url::String, filepath::String, comment::String, group_id::Int)
    isfile(filepath) || throw(ParseError("File not found: $filepath"))
    headers = _auth_headers()
    _run_with_retry("POST", url) do
        io = open(filepath)
        try
            form = HTTP.Form(Dict("file" => io, "comment" => comment,
                                  "group_id" => string(group_id)))
            HTTP.post(url, headers, form; _http_opts()...)
        finally
            close(io)
        end
    end
end

# POST /{entity_type}/{id}/uploads with JSON action=createfromstring.
const _UPLOAD_ENTITY_TYPES = (:experiments, :items, :experiments_templates, :items_types)
const _UPLOAD_STRING_FILE_TYPES = ("chemjson", "json", "mol", "png", "rxn", "xlsx")

function _create_upload_from_string(entity_type::Symbol, id::Int;
    real_name::AbstractString,
    file_type::Union{AbstractString, Symbol},
    content::AbstractString,
    group_id::Union{Int, Nothing}=nothing,
)
    _check_enabled()
    entity_type in _UPLOAD_ENTITY_TYPES ||
        throw(ArgumentError("create_upload_from_string: entity_type must be one of $(join(_UPLOAD_ENTITY_TYPES, ", ")); got :$entity_type"))
    ft = String(file_type)
    ft in _UPLOAD_STRING_FILE_TYPES ||
        throw(ArgumentError("create_upload_from_string: file_type must be one of $(join(_UPLOAD_STRING_FILE_TYPES, ", ")); got \"$ft\""))
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/uploads"
    payload = Dict{String, Any}(
        "action" => "createfromstring",
        "real_name" => String(real_name),
        "file_type" => ft,
        "content" => String(content),
    )
    isnothing(group_id) || (payload["group_id"] = group_id)
    response = _elabftw_post(url, payload)
    return _parse_id_from_response(response)
end

function _list_entity_uploads(entity_type::String, id::Int;
    state::Union{Int, Vector{Int}, Nothing}=nothing,
)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/uploads"
    if !isnothing(state)
        url *= "?state=" * (state isa Int ? string(state) : join(state, ","))
    end
    response = _elabftw_request(url)
    return _json(response)
end

function _get_entity_upload(entity_type::String, id::Int, upload_id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/uploads/$upload_id"
    response = _elabftw_request(url)
    return _json(response)
end

function _update_entity_upload(entity_type::String, id::Int, upload_id::Int;
    real_name::Union{String, Nothing}=nothing,
    comment::Union{String, Nothing}=nothing,
    state::Union{Int, Nothing}=nothing,
)
    _check_enabled()
    all(isnothing, (real_name, comment, state)) &&
        throw(ArgumentError("update_*_upload: specify at least one of real_name, comment, state"))
    isnothing(state) || state in (1, 2, 3) ||
        throw(ArgumentError("update_*_upload: state must be 1 (Normal), 2 (Archived), or 3 (Deleted)"))
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/uploads/$upload_id"
    payload = Dict{String, Any}("action" => "update")
    isnothing(real_name) || (payload["real_name"] = real_name)
    isnothing(comment) || (payload["comment"] = comment)
    isnothing(state) || (payload["state"] = state)
    response = _elabftw_patch(url, payload)
    return _json(response)
end

function _replace_entity_upload(entity_type::String, id::Int, upload_id::Int,
    filepath::String; comment::String="",
)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/uploads/$upload_id"
    response = _elabftw_upload(url, filepath; comment=comment)
    return _parse_id_from_response(response)
end

function _delete_entity_upload(entity_type::String, id::Int, upload_id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/uploads/$upload_id"
    _elabftw_delete(url)
    return nothing
end

# =============================================================================
# Steps
# =============================================================================

# A 0/1 column as a Bool. A missing or odd value is an error, never a guess.
function _flag(record::AbstractDict, key::String)
    v = get(record, key, nothing)
    v in (0, 1, "0", "1") || throw(ParseError("expected 0 or 1 in \"$key\", got $(repr(v))"))
    return v in (1, "1")
end

function _add_entity_step(entity_type::String, id::Int, body::String;
    group_id::Union{Int, Nothing}=nothing,
)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/steps"
    payload = Dict{String, Any}("body" => body)
    isnothing(group_id) || (payload["group_id"] = group_id)
    response = _elabftw_post(url, payload)
    return _parse_id_from_response(response)
end

function _list_entity_steps(entity_type::String, id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/steps"
    response = _elabftw_request(url)
    return _json(response)
end

function _finish_entity_step(entity_type::String, id::Int, step_id::Int;
    finished::Union{Bool, Nothing}=nothing,
)
    _check_enabled()
    if !isnothing(finished)
        steps = _list_entity_steps(entity_type, id)
        i = findfirst(s -> s["id"] == step_id, steps)
        isnothing(i) && throw(ArgumentError("finish_step: $entity_type $id has no step $step_id"))
        _flag(steps[i], "finished") == finished && return nothing
    end
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/steps/$step_id"
    _elabftw_patch(url, Dict{String, Any}("action" => "finish"))
    return nothing
end

function _delete_entity_step(entity_type::String, id::Int, step_id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/steps/$step_id"
    _elabftw_delete(url)
    return nothing
end

function _update_entity_step(entity_type::String, id::Int, step_id::Int;
    body::Union{String, Nothing}=nothing,
    deadline::Union{AbstractString, DateTime, Nothing}=nothing,
    is_immutable::Union{Int, Nothing}=nothing,
    group_id::Union{Int, Symbol, Nothing}=nothing,
)
    _check_enabled()
    all(isnothing, (body, deadline, is_immutable, group_id)) &&
        throw(ArgumentError("update_*_step: specify at least one of body, deadline, is_immutable, group_id"))
    isnothing(is_immutable) || is_immutable in (0, 1) ||
        throw(ArgumentError("update_*_step: is_immutable must be 0 or 1"))
    group_id isa Symbol && group_id !== :default &&
        throw(ArgumentError("update_*_step: group_id must be a step group ID or :default; got :$group_id"))
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/steps/$step_id"
    payload = Dict{String, Any}()
    isnothing(body) || (payload["body"] = body)
    isnothing(deadline) || (payload["deadline"] = _elab_datetime(deadline))
    isnothing(is_immutable) || (payload["is_immutable"] = is_immutable)
    # 6.1.0: move to a group (JSON null = Default group). No `action` key.
    isnothing(group_id) || (payload["group_id"] = group_id === :default ? nothing : group_id)
    _elabftw_patch(url, payload)
    return nothing
end

function _notif_entity_step(entity_type::String, id::Int, step_id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/steps/$step_id"
    _elabftw_patch(url, Dict{String, Any}("action" => "notif"))
    return nothing
end

# =============================================================================
# Links
# =============================================================================

function _link_entity(entity_type::String, id::Int, target_type::String, target_id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/$(target_type)_links/$target_id"
    _elabftw_post(url, Dict{String, Any}())
    return nothing
end

function _list_entity_links(entity_type::String, id::Int, target_type::String)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/$(target_type)_links"
    response = _elabftw_request(url)
    return _json(response)
end

function _unlink_entity(entity_type::String, id::Int, target_type::String, target_id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/$(target_type)_links/$target_id"
    _elabftw_delete(url)
    return nothing
end
