# POST /compounds with a unique identifier that already exists: like the real
# server (Compounds::create catching the duplicate key), return the existing
# compound and overwrite its fields with the non-empty values sent.
push!(MOCK_ROUTE_HOOKS, function (state, method, rest, req)
    (method == "POST" && rest == ["compounds"]) || return nothing
    data = parse_json_body(req)
    data isa AbstractDict || return nothing
    haskey(data, "action") && return nothing
    cas = get(data, "cas_number", nothing)
    isnothing(cas) && return nothing
    existing = nothing
    for c in values(state.collections["compounds"])
        get(c, "cas_number", nothing) == cas && (existing = c; break)
    end
    isnothing(existing) && return nothing
    for (k, v) in data
        (isnothing(v) || v == "") || (existing[k] = v)
    end
    get!(existing, "created_at", "2025-09-10 13:39:59")
    existing["modified_at"] = Dates.format(Dates.now(), "yyyy-mm-dd HH:MM:SS")
    return created_response("/api/v2/compounds/$(existing["id"])")
end)

# PATCH /compounds/{id}: like CompoundParams in eLabFTW 6.1, `is_*` flags go
# through Filter::onToBinary, so only the string "on" sets a flag.
push!(MOCK_ROUTE_HOOKS, function (state, method, rest, req)
    (method == "PATCH" && length(rest) == 2 && rest[1] == "compounds") || return nothing
    id = tryparse(Int, rest[2]); isnothing(id) && return nothing
    c = get(state.collections["compounds"], id, nothing); isnothing(c) && return nothing
    data = parse_json_body(req)
    (data isa AbstractDict && !haskey(data, "action")) || return nothing
    for (k, v) in data
        c[k] = startswith(k, "is_") ? (v == "on" ? 1 : 0) : v
    end
    get!(c, "created_at", "2025-09-10 13:39:59")
    c["modified_at"] = Dates.format(Dates.now(), "yyyy-mm-dd HH:MM:SS")
    return json_response(entity_view(c))
end)
