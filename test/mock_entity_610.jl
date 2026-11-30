# Mock routes for the eLabFTW 6.1.0 additions to the existing entity surface
# (search parameters, step/upload groups, create_from_string uploads, qrsvg
# export, storage unit hazards PDF, category color_fg, extra_fields_keys type,
# updateentries on templates). Used by test_search_610.jl and test_entity_610.jl.
#
# Every hook returns `nothing` unless the request uses a 6.1.0 feature, so the
# built-in routes keep serving the requests that the older tests make.

# The last request the server saw, for asserting on the exact wire format.
const E610_LAST = Ref{Any}(nothing)
# Every request since the last `empty!`, oldest first.
const E610_LOG = Any[]

function e610_record!(req::HTTP.Request)
    rec = (method = String(req.method), target = String(req.target),
           body = String(copy(req.body)),
           content_type = String(HTTP.header(req, "Content-Type", "")))
    E610_LAST[] = rec
    push!(E610_LOG, rec)
    return rec
end

# All values of a repeated `key[]=` query parameter (parse_query collapses them).
function e610_query_array(target::AbstractString, key::AbstractString)
    parts = split(target, "?"; limit=2)
    length(parts) < 2 && return String[]
    out = String[]
    for param in split(parts[2], "&")
        kv = split(param, "="; limit=2)
        length(kv) == 2 || continue
        k = HTTP.unescapeuri(String(kv[1]))
        k == "$key[]" && push!(out, HTTP.unescapeuri(String(kv[2])))
    end
    return out
end

# Value of a plain (non-file) multipart form field, or `nothing`.
function e610_form_field(req::HTTP.Request, name::AbstractString)
    m = match(r"boundary=(.+?)(?:$|;)", HTTP.header(req, "Content-Type", ""))
    isnothing(m) && return nothing
    for part in split(String(copy(req.body)), "--" * m.captures[1])
        idx = findfirst("\r\n\r\n", part)
        isnothing(idx) && continue
        occursin("name=\"$name\"", part[1:first(idx)]) || continue
        occursin("filename=", part[1:first(idx)]) && continue
        return String(chomp(part[last(idx)+1:end]))
    end
    return nothing
end

e610_metadata(entity::Dict) = begin
    md = get(entity, "metadata", nothing)
    md isa AbstractString ? (try JSON.parse(md) catch; nothing end) : md
end

# ---------------------------------------------------------------------------
# Recording hook: always first, never answers.
# ---------------------------------------------------------------------------
pushfirst!(MOCK_ROUTE_HOOKS, function (state, method, rest, req)
    e610_record!(req)
    return nothing
end)

# ---------------------------------------------------------------------------
# List hook: compound, reaction_*, extra_fields[]
# ---------------------------------------------------------------------------
# Reactions are read from `entity["_reactions"]` when present, as stored by
# test/mock_reactions.jl: a Dict id => record (soft-deleted ones flagged
# "_deleted"), using the spec's field names ("title", "conditions_notes",
# "atmosphere", "reaction_key", "components" with "role", "name",
# "molecular_formula", "smiles", "inchi_key", "compound_id", "item_id").
# A plain vector of records is accepted too. No key means no reactions.
function e610_current_reactions(e)
    rx = get(e, "_reactions", nothing)
    isnothing(rx) && return Any[]
    recs = rx isa AbstractDict ? collect(values(rx)) : collect(rx)
    return filter(r -> !get(r, "_deleted", false), recs)
end
function e610_component_matches(c, params)
    role = get(params, "reaction_role", nothing)
    isnothing(role) || get(c, "role", nothing) == role || return false
    if haskey(params, "reaction_structure")
        s = params["reaction_structure"]
        exact = get(params, "reaction_exact", "0") == "1"
        smiles = String(something(get(c, "smiles", nothing), ""))
        key = String(something(get(c, "inchi_key", nothing), ""))
        if occursin(r"^[A-Z]{14}-[A-Z]{10}-[A-Z]$", s)
            ok = exact ? key == s : (!isempty(key) && split(key, "-")[1] == split(s, "-")[1])
        else
            ok = exact ? smiles == s : occursin(s, smiles)
        end
        ok || return false
    end
    if haskey(params, "reaction_compound")
        string(get(c, "compound_id", "")) == params["reaction_compound"] || return false
    end
    if haskey(params, "reaction_item")
        string(get(c, "item_id", "")) == params["reaction_item"] || return false
    end
    return true
end

function e610_reaction_matches(r, params)
    if haskey(params, "reaction_key")
        get(r, "reaction_key", nothing) == params["reaction_key"] || return false
    end
    comps = get(r, "components", Any[])
    if haskey(params, "reaction_q")
        q = lowercase(params["reaction_q"])
        texts = [string(something(get(r, k, nothing), "")) for k in ("title", "conditions_notes", "atmosphere")]
        for c in comps, k in ("name", "molecular_formula")
            push!(texts, string(something(get(c, k, nothing), "")))
        end
        any(t -> occursin(q, lowercase(t)), texts) || return false
    end
    if any(k -> haskey(params, k), ("reaction_structure", "reaction_compound", "reaction_item"))
        any(c -> e610_component_matches(c, params), comps) || return false
    end
    return true
end

const E610_REACTION_FILTERS = ("reaction_q", "reaction_structure", "reaction_compound",
                               "reaction_item", "reaction_key")

push!(MOCK_LIST_HOOKS, function (collection, req, entities)
    collection in ("experiments", "items") || return entities
    params = parse_query(req.target)
    if haskey(params, "compound")
        cid = parse(Int, params["compound"])
        entities = filter(e -> any(c -> get(c, "id", nothing) == cid, get(e, "compounds", Any[])), entities)
    end
    if any(k -> haskey(params, k), E610_REACTION_FILTERS)
        entities = filter(e -> any(r -> e610_reaction_matches(r, params),
                                   e610_current_reactions(e)), entities)
    end
    names = e610_query_array(req.target, "extra_fields")
    isempty(names) && return entities
    return map(entities) do e
        fields = get(something(e610_metadata(e), Dict()), "extra_fields", Dict())
        vals = Dict{String, Any}()
        for n in names
            haskey(fields, n) || continue
            f = fields[n]
            v = get(f, "value", "")
            vs = v isa AbstractVector ? Any[string(x) for x in v] : Any[string(v)]
            vals[n] = Dict{String, Any}("value" => join(vs, ","), "values" => vs,
                                        "unit" => get(f, "unit", nothing),
                                        "type" => get(f, "type", "text"))
        end
        isempty(vals) && return e
        c = copy(e)
        c["extra_fields_values"] = vals
        c
    end
end)

# ---------------------------------------------------------------------------
# Subresource hooks: step groups, upload groups, create_from_string
# ---------------------------------------------------------------------------
const E610_FILE_TYPES = ("chemjson", "json", "mol", "png", "rxn", "xlsx")

push!(MOCK_SUBRESOURCE_HOOKS, function (state, method, entity, collection, entity_id,
                                        subresource, rest, req)
    n = length(rest)
    if subresource == "steps"
        data = parse_json_body(req)
        haskey(data, "group_id") || return nothing
        steps = entity["steps"]::Vector{Any}
        if n == 0 && method == "POST"
            step_id = new_id!(state)
            push!(steps, Dict{String, Any}("id" => step_id, "body" => get(data, "body", ""),
                                           "finished" => 0, "group_id" => data["group_id"]))
            return created_response("/api/v2/$collection/$entity_id/steps/$step_id")
        elseif n == 1 && method == "PATCH"
            # Spec: "Omit action when updating this field."
            haskey(data, "action") && return HTTP.Response(400, "group_id is an update without action")
            step_id = tryparse(Int, rest[1])
            idx = findfirst(s -> s["id"] == step_id, steps)
            isnothing(idx) && return not_found()
            step = steps[idx]
            get(step, "is_immutable", 0) == 1 && collection in ("experiments", "items") &&
                return HTTP.Response(400, "Immutable steps cannot be moved.")
            for k in ("body", "deadline", "is_immutable", "group_id")
                haskey(data, k) && (step[k] = data[k])
            end
            return json_response(step)
        end
        return nothing
    elseif subresource == "uploads" && n == 0 && method == "POST"
        uploads = entity["uploads"]::Vector{Any}
        ct = HTTP.header(req, "Content-Type", "")
        if startswith(ct, "application/json")
            data = parse_json_body(req)
            get(data, "action", "") == "create_from_string" || return nothing
            all(k -> haskey(data, k), ("real_name", "file_type", "content")) ||
                return HTTP.Response(400, "real_name, file_type and content are required")
            data["file_type"] in E610_FILE_TYPES ||
                return HTTP.Response(400, "invalid file_type")
            upload_id = new_id!(state)
            push!(uploads, Dict{String, Any}(
                "id" => upload_id, "real_name" => data["real_name"], "comment" => "",
                "state" => 1, "group_id" => get(data, "group_id", nothing),
                "_bytes" => Vector{UInt8}(String(data["content"])),
            ))
            return created_response("/api/v2/$collection/$entity_id/uploads/$upload_id")
        elseif startswith(ct, "multipart/")
            gid = e610_form_field(req, "group_id")
            isnothing(gid) && return nothing
            upload_id = new_id!(state)
            filename, payload = extract_uploaded_file(req)
            push!(uploads, Dict{String, Any}(
                "id" => upload_id, "real_name" => filename,
                "comment" => something(e610_form_field(req, "comment"), ""),
                "state" => 1, "group_id" => isempty(gid) ? nothing : parse(Int, gid),
                "_bytes" => payload,
            ))
            return created_response("/api/v2/$collection/$entity_id/uploads/$upload_id")
        end
    end
    return nothing
end)

# ---------------------------------------------------------------------------
# Route hooks
# ---------------------------------------------------------------------------
const E610_EFK_TYPES = ("experiments", "items", "experiments_templates", "items_types")
const E610_CATEGORIES = ("experiments_categories", "resources_categories")

function e610_update_entries!(state, collection::String, tmpl::Dict)
    tfields = get(something(e610_metadata(tmpl), Dict()), "extra_fields", Dict())
    targets = collection == "experiments_templates" ?
        [e for e in values(state.collections["experiments"]) if get(e, "_template", nothing) == tmpl["id"]] :
        [e for e in values(state.collections["items"]) if get(e, "category", nothing) == tmpl["id"]]
    updated = skipped = 0
    for e in targets
        if get(e, "locked", 0) == 1 || get(e, "state", 1) in (2, 3)
            skipped += 1
            continue
        end
        md = Dict{String, Any}(something(e610_metadata(e), Dict()))
        fields = Dict{String, Any}(get(md, "extra_fields", Dict()))
        for (k, v) in tfields
            haskey(fields, k) || (fields[k] = v)
        end
        md["extra_fields"] = fields
        e["metadata"] = JSON.json(md)
        updated += 1
    end
    return json_response(Dict("updated" => updated, "skipped" => skipped))
end

push!(MOCK_ROUTE_HOOKS, function (state, method, rest, req)
    n = length(rest)
    params = parse_query(req.target)

    # GET /{experiments,items}/{id}?format=qrsvg
    if n == 2 && method == "GET" && rest[1] in ("experiments", "items") &&
       get(params, "format", "") == "qrsvg"
        id = tryparse(Int, rest[2])
        haskey(state.collections[rest[1]], something(id, -1)) || return not_found()
        resp = HTTP.Response(200, Vector{UInt8}("<svg xmlns=\"http://www.w3.org/2000/svg\"/>"))
        push!(resp.headers, "Content-Type" => "image/svg+xml")
        return resp
    end

    # GET /storage_units/{id}?format=pdf
    if n == 2 && method == "GET" && rest[1] == "storage_units" && haskey(params, "format")
        params["format"] == "pdf" || return HTTP.Response(400, "invalid format")
        id = tryparse(Int, rest[2])
        haskey(state.storage_units, something(id, -1)) || return not_found()
        resp = HTTP.Response(200, Vector{UInt8}("%PDF-1.4 mock hazards sheet $id"))
        push!(resp.headers, "Content-Type" => "application/pdf")
        return resp
    end

    # GET /extra_fields_keys?type=...
    if n == 1 && rest[1] == "extra_fields_keys" && method == "GET" && haskey(params, "type")
        t = params["type"]
        t in E610_EFK_TYPES || return HTTP.Response(400, "unknown type")
        q = lowercase(get(params, "q", ""))
        entries = [entity_view(e) for e in state.extra_fields_keys
                   if get(e, "_type", "experiments") == t &&
                      occursin(q, lowercase(String(e["extra_fields_key"])))]
        return json_response(entries)
    end

    # color_fg on /teams/current/{experiments,resources}_categories[/{id}]
    if n >= 3 && rest[1] == "teams" && rest[2] == "current" && rest[3] in E610_CATEGORIES
        data = parse_json_body(req)
        haskey(data, "color_fg") || return nothing
        col = state.statuslike[rest[3]]
        if n == 3 && method == "POST"
            name = String(get(data, "name", ""))
            isempty(name) && return HTTP.Response(400, "name required")
            id = new_id!(state)
            col[id] = Dict{String, Any}("id" => id, "title" => name,
                "color" => String(get(data, "color", "000000")), "color_fg" => data["color_fg"])
            return created_response("/api/v2/teams/current/$(rest[3])/$id")
        elseif n == 4 && method == "PATCH"
            entry = get(col, something(tryparse(Int, rest[4]), -1), nothing)
            isnothing(entry) && return not_found()
            for k in ("title", "color", "color_fg")
                haskey(data, k) && (entry[k] = data[k])
            end
            return json_response(entry)
        end
        return nothing
    end

    # PATCH /{entity_type}/{id} action=updateentries
    if n == 2 && method == "PATCH" && haskey(state.collections, rest[1])
        data = parse_json_body(req)
        get(data, "action", "") == "updateentries" || return nothing
        rest[1] in ("experiments_templates", "items_types") ||
            return HTTP.Response(400, "updateentries is only available on templates")
        tmpl = get(state.collections[rest[1]], something(tryparse(Int, rest[2]), -1), nothing)
        isnothing(tmpl) && return not_found()
        return e610_update_entries!(state, rest[1], tmpl)
    end

    return nothing
end)
