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
