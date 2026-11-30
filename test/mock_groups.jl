# Mock support for step groups / upload groups (eLabFTW 6.1.0).
# Groups live on the entity under `_step_groups` / `_upload_groups`; members
# carry a `group_id` (null = Default) and an `ordering`.

const _MOCK_ENTITY_TYPE_IDS = Dict("experiments" => 1, "items" => 2,
    "experiments_templates" => 3, "items_types" => 4)

function _mock_sorted_groups(groups)
    return sort(collect(groups); by = g -> (g["ordering"], g["id"]))
end

function _mock_group_hook(state, method, entity, collection, entity_id, subresource, rest, req)
    kind = subresource == "step_groups" ? "step" :
           subresource == "upload_groups" ? "upload" : nothing
    isnothing(kind) && return nothing
    groups = get!(entity, "_$(kind)_groups", Any[])::Vector{Any}
    members = entity[kind == "step" ? "steps" : "uploads"]::Vector{Any}
    n = length(rest)
    if n == 0
        method == "GET" && return json_response(_mock_sorted_groups(groups))
        if method == "POST"
            data = parse_json_body(req)
            title = get(data, "title", nothing)
            (title isa AbstractString && !isempty(title)) || return HTTP.Response(400, "title required")
            gid = new_id!(state)
            g = Dict{String, Any}("id" => gid, "entity_id" => entity_id, "title" => String(title),
                "ordering" => isempty(groups) ? 1 : maximum(x["ordering"] for x in groups) + 1)
            kind == "upload" && (g["entity_type"] = _MOCK_ENTITY_TYPE_IDS[collection])
            push!(groups, g)
            return created_response("/api/v2/$collection/$entity_id/$(subresource)/$gid")
        elseif method == "PATCH"
            data = parse_json_body(req)
            ordering = get(data, "ordering", nothing)
            ordering isa AbstractVector || return HTTP.Response(400, "ordering required")
            ids = Set(g["id"] for g in groups)
            all(x -> x isa Integer && x in ids, ordering) ||
                return HTTP.Response(400, "unknown group id in ordering")
            for (i, gid) in enumerate(ordering)
                for g in groups
                    g["id"] == gid && (g["ordering"] = i)
                end
            end
            return json_response(_mock_sorted_groups(groups))
        end
    elseif n == 1
        gid = tryparse(Int, rest[1])
        isnothing(gid) && return not_found()
        idx = findfirst(g -> g["id"] == gid, groups)
        isnothing(idx) && return not_found()
        if method == "GET"
            return json_response(groups[idx])
        elseif method == "PATCH"
            data = parse_json_body(req)
            title = get(data, "title", nothing)
            (title isa AbstractString && !isempty(title)) || return HTTP.Response(400, "title required")
            groups[idx]["title"] = String(title)
            return json_response(groups[idx])
        elseif method == "DELETE"
            deleteat!(groups, idx)
            for m in members
                get(m, "group_id", nothing) == gid && (m["group_id"] = nothing)
            end
            return HTTP.Response(204, "")
        end
    end
    return nothing
end

# Collection-level PATCH on steps/uploads: move + reorder within groups.
function _mock_grouped_ordering_hook(state, method, entity, collection, entity_id, subresource, rest, req)
    (method == "PATCH" && isempty(rest) && subresource in ("steps", "uploads")) || return nothing
    kind = subresource == "steps" ? "step" : "upload"
    members = entity[subresource]::Vector{Any}
    groups = get!(entity, "_$(kind)_groups", Any[])::Vector{Any}
    data = parse_json_body(req)
    grouped = get(data, "grouped_ordering", nothing)
    grouped isa AbstractVector || return HTTP.Response(400, "grouped_ordering required")
    group_ids = Set(g["id"] for g in groups)
    member_ids = Set(m["id"] for m in members)
    seen = Set{Int}()
    for entry in grouped
        entry isa AbstractDict || return HTTP.Response(400, "bad entry")
        gid = get(entry, "group_id", nothing)
        (isnothing(gid) || gid in group_ids) || return HTTP.Response(400, "unknown group id")
        ids = get(entry, "$(kind)_ids", nothing)
        ids isa AbstractVector || return HTTP.Response(400, "$(kind)_ids required")
        for i in ids
            (i in member_ids && !(i in seen)) || return HTTP.Response(400, "unknown or repeated $kind id")
            push!(seen, i)
        end
    end
    for entry in grouped
        gid = get(entry, "group_id", nothing)
        for (pos, i) in enumerate(entry["$(kind)_ids"])
            m = members[findfirst(x -> x["id"] == i, members)]
            m["group_id"] = gid
            m["ordering"] = pos
        end
    end
    # Default group first, then named groups by group order; stable within group.
    rank = Dict{Any, Int}(nothing => 0)
    for (i, g) in enumerate(_mock_sorted_groups(groups))
        rank[g["id"]] = i
    end
    sort!(members; by = m -> (rank[get(m, "group_id", nothing)], get(m, "ordering", 0)))
    return json_response(members)
end

push!(MOCK_SUBRESOURCE_HOOKS, _mock_group_hook)
push!(MOCK_SUBRESOURCE_HOOKS, _mock_grouped_ordering_hook)
