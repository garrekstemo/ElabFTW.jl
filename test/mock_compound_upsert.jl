# POST /compounds with a unique identifier that already exists: like the real
# server (Compounds::create catching the duplicate key, then upsertCompound),
# return the existing compound and overwrite it: the non-empty values sent,
# molecular_weight reset to 0, and every hazard flag not sent cleared.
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
    existing["molecular_weight"] = 0.0
    for k in collect(keys(existing))
        startswith(k, "is_") && !haskey(data, k) && (existing[k] = 0)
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

# GET /compounds?q=...: text search over name and identifiers (TEXT_SEARCH_SQL).
push!(MOCK_ROUTE_HOOKS, function (state, method, rest, req)
    (method == "GET" && rest == ["compounds"]) || return nothing
    params = parse_query(req.target)
    q = get(params, "q", nothing)
    isnothing(q) && return nothing
    ql = lowercase(q)
    hits = [entity_view(c) for c in values(state.collections["compounds"])
            if get(c, "state", 1) == 1 &&
               any(k -> occursin(ql, lowercase(string(something(get(c, k, nothing), "")))),
                   ("name", "cas_number", "inchi_key", "pubchem_cid", "smiles", "molecular_formula"))]
    sort!(hits; by=c -> c["id"])
    offset = parse(Int, get(params, "offset", "0"))
    limit = parse(Int, get(params, "limit", "20"))
    return json_response(hits[offset+1:min(end, offset + limit)])
end)
