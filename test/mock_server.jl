# Mock HTTP server for ElabFTW.jl tests
# Provides a stateful in-memory server that mimics the eLabFTW API v2.

mutable struct MockState
    next_id::Int
    collections::Dict{String, Dict{Int, Dict{String, Any}}}
    team_tags::Dict{Int, Dict{String, Any}}
    favorite_tags::Vector{Dict{String, Any}}
    storage_units::Dict{Int, Dict{String, Any}}
    containers::Dict{Int, Dict{String, Any}}
    # Statuslike collections keyed by path segment name: experiments_categories,
    # resources_categories, experiments_status, items_status. Each maps id → entry.
    statuslike::Dict{String, Dict{Int, Dict{String, Any}}}
    extra_fields_keys::Vector{Dict{String, Any}}
    # Captures the Authorization header from the most recent request, for the
    # test_connection regression test. `nothing` until the first call.
    last_auth_header::Union{String, Nothing}
    # Controlled failure injection for retry tests: each entry is a queue of
    # statuses to return on the next N requests to that path. Depleting the
    # queue drops through to normal routing. "Retry-After" is attached to 429s.
    inject_failures::Vector{@NamedTuple{path::String, status::Int, retry_after::Union{Int, Nothing}}}
end

function MockState()
    MockState(
        1,
        Dict(
            "experiments" => Dict{Int, Dict{String, Any}}(),
            "items" => Dict{Int, Dict{String, Any}}(),
            "experiments_templates" => Dict{Int, Dict{String, Any}}(),
            "items_types" => Dict{Int, Dict{String, Any}}(),
            "events" => Dict{Int, Dict{String, Any}}(),
            "compounds" => Dict{Int, Dict{String, Any}}(),
        ),
        Dict{Int, Dict{String, Any}}(),
        Dict{String, Any}[],
        Dict{Int, Dict{String, Any}}(),
        Dict{Int, Dict{String, Any}}(),
        Dict{String, Dict{Int, Dict{String, Any}}}(
            "experiments_categories" => Dict(1 => Dict{String, Any}(
                "id" => 1, "title" => "Default", "color" => "3498db")),
            "resources_categories" => Dict(1 => Dict{String, Any}(
                "id" => 1, "title" => "General", "color" => "2ecc71")),
            "experiments_status" => Dict{Int, Dict{String, Any}}(),
            "items_status" => Dict{Int, Dict{String, Any}}(),
        ),
        Dict{String, Any}[],
        nothing,
        @NamedTuple{path::String, status::Int, retry_after::Union{Int, Nothing}}[]
    )
end

function queue_failure!(state::MockState, path::String, status::Int;
                       retry_after::Union{Int, Nothing}=nothing)
    push!(state.inject_failures, (path=path, status=status, retry_after=retry_after))
    return nothing
end

function storage_unit_full_path(state::MockState, unit::Dict)
    parts = String[String(unit["name"])]
    pid = unit["parent_id"]
    while !isnothing(pid)
        parent = get(state.storage_units, pid, nothing)
        isnothing(parent) && break
        pushfirst!(parts, String(parent["name"]))
        pid = parent["parent_id"]
    end
    return join(parts, " > ")
end

function storage_unit_depth(state::MockState, unit::Dict)
    depth = 0
    pid = unit["parent_id"]
    while !isnothing(pid)
        parent = get(state.storage_units, pid, nothing)
        isnothing(parent) && break
        depth += 1
        pid = parent["parent_id"]
    end
    return depth
end

function storage_unit_view(state::MockState, unit::Dict; include_children::Bool=false)
    view = Dict{String, Any}(
        "id" => unit["id"],
        "name" => unit["name"],
        "parent_id" => unit["parent_id"],
        "full_path" => storage_unit_full_path(state, unit),
        "capacity" => get(unit, "capacity", nothing),
        "occupancy" => count(c -> c["storage_id"] == unit["id"], values(state.containers)),
        "level_depth" => storage_unit_depth(state, unit),
    )
    if include_children
        view["children_count"] =
            count(u -> u["parent_id"] == unit["id"], values(state.storage_units))
    end
    return view
end

function new_id!(state::MockState)
    id = state.next_id
    state.next_id += 1
    return id
end

function json_response(data; status=200)
    body = JSON.json(data)
    resp = HTTP.Response(status, body)
    push!(resp.headers, "Content-Type" => "application/json")
    return resp
end

function created_response(location::String)
    resp = HTTP.Response(201, "")
    push!(resp.headers, "Location" => location)
    return resp
end

ok_response() = HTTP.Response(200, "")
not_found() = HTTP.Response(404, "Not Found")

function parse_query(target::String)
    parts = split(target, "?"; limit=2)
    length(parts) < 2 && return Dict{String, String}()
    params = Dict{String, String}()
    for param in split(parts[2], "&")
        kv = split(param, "="; limit=2)
        length(kv) == 2 && (params[String(kv[1])] = HTTP.unescapeuri(String(kv[2])))
    end
    return params
end

function parse_json_body(req::HTTP.Request)
    isempty(req.body) && return Dict{String, Any}()
    ct = HTTP.header(req, "Content-Type", "")
    startswith(ct, "multipart/") && return Dict{String, Any}()
    try
        parsed = JSON.parse(String(copy(req.body)))
        return Dict{String, Any}(parsed)
    catch
        return Dict{String, Any}()
    end
end

# Parse the multipart body of an upload request to pull the file part out.
# Returns (real_name, bytes). Good enough for tests — not a full parser.
function extract_uploaded_file(req::HTTP.Request)
    body = copy(req.body)
    ct = HTTP.header(req, "Content-Type", "")
    m = match(r"boundary=(.+?)(?:$|;)", ct)
    isnothing(m) && return ("test_file.txt", UInt8[])
    boundary = Vector{UInt8}("--" * String(m.captures[1]))
    # Split the raw bytes on the boundary.
    parts = split_bytes(body, boundary)
    for part in parts
        header_end = findfirst(==(Vector{UInt8}("\r\n\r\n")), [part[i:min(i+3,end)] for i in 1:length(part)-3])
        # Simpler: find "\r\n\r\n" via a manual scan
        idx = _find_double_crlf(part)
        idx === nothing && continue
        headers_bytes = part[1:idx-1]
        headers = String(headers_bytes)
        occursin("name=\"file\"", headers) || continue
        fname_m = match(r"filename=\"([^\"]*)\"", headers)
        filename = isnothing(fname_m) ? "test_file.txt" : String(fname_m.captures[1])
        # Payload runs from after the header separator to the trailing CRLF
        # that precedes the next boundary marker.
        payload = part[idx+4:end]
        # Trim trailing \r\n that separates payload from next boundary.
        length(payload) >= 2 && payload[end-1:end] == UInt8[0x0d, 0x0a] &&
            (payload = payload[1:end-2])
        return (filename, Vector{UInt8}(payload))
    end
    return ("test_file.txt", UInt8[])
end

function _find_double_crlf(bs::AbstractVector{UInt8})
    for i in 1:length(bs)-3
        bs[i] == 0x0d && bs[i+1] == 0x0a && bs[i+2] == 0x0d && bs[i+3] == 0x0a && return i
    end
    return nothing
end

function split_bytes(bs::AbstractVector{UInt8}, sep::AbstractVector{UInt8})
    parts = Vector{UInt8}[]
    i = 1
    while i <= length(bs) - length(sep) + 1
        if view(bs, i:i+length(sep)-1) == sep
            # Skip sep, plus trailing CRLF if present
            next = i + length(sep)
            if next <= length(bs) - 1 && bs[next] == 0x0d && bs[next+1] == 0x0a
                next += 2
            end
            start = next
            j = next
            while j <= length(bs) - length(sep) + 1
                if view(bs, j:j+length(sep)-1) == sep
                    # End boundary preceded by "\r\n"
                    stop = j - 1
                    stop >= 2 && bs[stop-1] == 0x0d && bs[stop] == 0x0a && (stop -= 2)
                    push!(parts, bs[start:stop])
                    i = j
                    @goto outer_continue
                end
                j += 1
            end
            break
        end
        i += 1
        @label outer_continue
    end
    return parts
end

function handle_compound_duplicate!(state::MockState, data::Dict)
    # cid takes precedence when both are provided — matches real server.
    cid = haskey(data, "cid") ? Int(data["cid"]) : nothing
    cas = haskey(data, "cas") ? String(data["cas"]) : nothing
    existing = nothing
    for c in values(state.collections["compounds"])
        if !isnothing(cid) && get(c, "pubchem_cid", nothing) == cid
            existing = c; break
        elseif !isnothing(cas) && get(c, "cas_number", nothing) == cas
            existing = c; break
        end
    end
    if !isnothing(existing)
        return created_response("/api/v2/compounds/$(existing["id"])")
    end
    seed = Dict{String, Any}(
        "name" => something(cas, "CID-$cid"),
    )
    isnothing(cas) || (seed["cas_number"] = cas)
    isnothing(cid) || (seed["pubchem_cid"] = cid)
    id = create_entity!(state, "compounds", seed)
    # Copy the seed fields into the entity for assertions.
    state.collections["compounds"][id]["pubchem_cid"] = cid
    state.collections["compounds"][id]["cas_number"] = cas
    return created_response("/api/v2/compounds/$id")
end

function apply_action!(entity::Dict, data::Dict)
    action = get(data, "action", "")
    if action == "lock"
        # Toggle locked state (matches real server behavior).
        entity["locked"] = get(entity, "locked", 0) == 1 ? 0 : 1
        return json_response(entity_view(entity))
    elseif action == "pin"
        entity["is_pinned"] = get(entity, "is_pinned", 0) == 1 ? 0 : 1
        return json_response(entity_view(entity))
    elseif action == "timestamp"
        entity["timestamped"] = 1
        entity["timestamped_at"] = "2026-01-01 00:00:00"
        return json_response(entity_view(entity))
    elseif action == "sign"
        # Real server returns 500 when signing keys are not configured.
        # Mock the success path only when both passphrase and meaning are
        # present; otherwise mirror the server's 500.
        haskey(data, "passphrase") && haskey(data, "meaning") || return HTTP.Response(500, "signing keys not configured")
        entity["signed"] = 1
        entity["meaning"] = data["meaning"]
        return json_response(entity_view(entity))
    elseif action == "updateowner"
        (haskey(data, "userid") && haskey(data, "team")) ||
            return HTTP.Response(400, "userid and team are required")
        entity["userid"] = data["userid"]
        entity["team"] = data["team"]
        # Real server skips the read-back (the caller may lose read access
        # after the transfer) and returns an empty array.
        return json_response(Any[])
    end
    return HTTP.Response(400, "unknown action: $action")
end

# Per the spec (upstream/openapi.yaml entity schema), the entity `tags` field
# is a nullable pipe-joined STRING ("vsc|ftir") and `body` is nullable — fresh
# entities have both as JSON null. The tag OBJECTS live at the /tags
# subresource; the mock keeps them in the internal `_tag_objects` field
# (hidden from JSON views) and syncs the pipe-joined string from them.
function sync_entity_tags!(entity::Dict)
    objs = get!(entity, "_tag_objects", Any[])::Vector{Any}
    entity["tags"] = isempty(objs) ? nothing : join([String(t["tag"]) for t in objs], "|")
    return entity
end

# JSON view of an entity: hide internal underscore-prefixed fields.
entity_view(entity::Dict) =
    Dict{String, Any}(k => v for (k, v) in entity if !startswith(k, "_"))

function create_entity!(state::MockState, collection::String, data::Dict)
    id = new_id!(state)
    entity = Dict{String, Any}(
        "id" => id,
        "title" => get(data, "title", "Untitled"),
        "body" => get(data, "body", nothing),
        "date" => "2026-01-01T00:00:00",
        "tags" => nothing,
        "_tag_objects" => Any[],
        "steps" => Any[],
        "uploads" => Any[],
        "comments" => Any[],
        "experiments_links" => Any[],
        "items_links" => Any[],
        "compounds" => Any[],
        "category" => get(data, "category", nothing),
        "category_title" => get(data, "category_title", ""),
        "metadata" => get(data, "metadata", nothing),
        "locked" => 0,
        "is_pinned" => 0,
        "timestamped" => 0,
    )
    for key in ("start", "end", "name", "cas_number", "smiles", "molecular_formula",
                "inchi", "inchi_key", "iupac_name", "pubchem_cid",
                "is_corrosive", "is_explosive", "is_flammable", "is_gas_under_pressure",
                "is_hazardous2env", "is_hazardous2health", "is_oxidising",
                "is_radioactive", "is_serious_health_hazard", "is_toxic",
                "content_type", "items_id", "state", "userid")
        haskey(data, key) && (entity[key] = data[key])
    end
    state.collections[collection][id] = entity
    return id
end

# eLabFTW stores `metadata` as a JSON string column; the real server rejects
# requests where `metadata` arrives as a nested JSON object/array (error 3140).
# Mirror that so client-side serialization bugs fail in the mock too.
function reject_nonstring_metadata(data::Dict)
    haskey(data, "metadata") || return nothing
    m = data["metadata"]
    (isnothing(m) || m isa AbstractString) && return nothing
    return HTTP.Response(400, JSON.json(Dict(
        "code" => 400,
        "message" => "Error encoding JSON (3140): metadata must be a JSON-encoded string",
    )))
end

function mock_handler(state::MockState)
    return function(req::HTTP.Request)
        method = req.method
        path = String(split(req.target, "?")[1])
        segments = filter(!isempty, split(path, "/"))

        # Record the Authorization header for the test_connection regression
        # test. Captured before any routing so we see it even on 404s.
        state.last_auth_header = HTTP.header(req, "Authorization", "")

        if length(segments) < 3 || segments[1] != "api" || segments[2] != "v2"
            return not_found()
        end

        rest = String.(segments[3:end])

        injected = maybe_inject(state, path)
        isnothing(injected) || return injected

        try
            return route(state, method, rest, req)
        catch e
            @error "Mock server error" exception=(e, catch_backtrace())
            return HTTP.Response(500, "Internal Server Error")
        end
    end
end

function maybe_inject(state::MockState, path::String)
    isempty(state.inject_failures) && return nothing
    idx = findfirst(f -> f.path == path, state.inject_failures)
    isnothing(idx) && return nothing
    f = state.inject_failures[idx]
    deleteat!(state.inject_failures, idx)
    resp = HTTP.Response(f.status, "injected")
    isnothing(f.retry_after) || push!(resp.headers, "Retry-After" => string(f.retry_after))
    return resp
end

# Extension hooks for feature-specific mock files (test/mock_*.jl, auto-included
# at the end of this file). Each hook returns an HTTP.Response to handle the
# request, or `nothing` to fall through to the built-in routes.
#   route hook:       (state, method, rest, req) -> Response | nothing
#   subresource hook: (state, method, entity, collection, entity_id, subresource, rest, req) -> Response | nothing
#   list hook:        (collection, req, entities) -> entities   (entity list GET, before sort/paging)
const MOCK_ROUTE_HOOKS = Function[]
const MOCK_SUBRESOURCE_HOOKS = Function[]
const MOCK_LIST_HOOKS = Function[]

function route(state::MockState, method::String, rest::Vector{String}, req::HTTP.Request)
    for h in MOCK_ROUTE_HOOKS
        # invokelatest: tests add hooks while the server is running
        r = Base.invokelatest(h, state, method, rest, req)
        isnothing(r) || return r
    end
    n = length(rest)

    # /api/v2/info
    if n == 1 && rest[1] == "info" && method == "GET"
        return json_response(Dict("elabftw_version" => "5.0.0-mock"))
    end

    # /api/v2/import
    if n == 1 && rest[1] == "import" && method == "POST"
        id = new_id!(state)
        state.collections["experiments"][id] = Dict{String, Any}(
            "id" => id, "title" => "Imported", "body" => nothing, "date" => "2026-01-01T00:00:00",
            "tags" => nothing, "_tag_objects" => Any[],
            "steps" => Any[], "uploads" => Any[], "comments" => Any[],
            "experiments_links" => Any[], "items_links" => Any[], "compounds" => Any[],
            "category" => nothing, "category_title" => "", "metadata" => nothing,
        )
        return created_response("/api/v2/experiments/$id")
    end

    # /api/v2/instance
    if n == 1 && rest[1] == "instance" && method == "POST"
        data = parse_json_body(req)
        action = get(data, "action", "")
        isempty(action) && return HTTP.Response(400, "action required")
        id = new_id!(state)
        return created_response("/api/v2/instance/$id")
    end

    # /api/v2/favtags[/{id}]
    if n >= 1 && rest[1] == "favtags"
        return route_favtags(state, method, rest[2:end], req)
    end

    # /api/v2/extra_fields_keys?q=...
    if n == 1 && rest[1] == "extra_fields_keys" && method == "GET"
        params = parse_query(req.target)
        q = lowercase(get(params, "q", ""))
        entries = state.extra_fields_keys
        if !isempty(q)
            entries = [e for e in entries if occursin(q, lowercase(String(e["extra_fields_key"])))]
        end
        return json_response(entries)
    end

    # /api/v2/event/{id} — singular, per spec
    if n == 2 && rest[1] == "event"
        return route_event_single(state, method, rest[2], req)
    end

    # /api/v2/events/{item_id} — POST books an item; other verbs on this path 404
    # (single-event ops live at /event/{id}, handled above)
    if n == 2 && rest[1] == "events"
        if method == "POST"
            item_id = tryparse(Int, rest[2])
            isnothing(item_id) && return not_found()
            data = parse_json_body(req)
            data["items_id"] = item_id
            id = create_entity!(state, "events", data)
            return created_response("/api/v2/event/$id")
        end
        return not_found()
    end

    # /api/v2/users/me[/...]
    if n >= 2 && rest[1] == "users" && rest[2] == "me"
        return route_users_me(state, method, rest[3:end], req)
    end

    # /api/v2/teams/current/...
    if n >= 3 && rest[1] == "teams" && rest[2] == "current"
        return route_teams(state, method, rest[3:end], req)
    end

    # /api/v2/storage_units[/{id}]
    if n >= 1 && rest[1] == "storage_units"
        return route_storage_units(state, method, rest[2:end], req)
    end

    # Entity collections
    collection = rest[1]
    col = get(state.collections, collection, nothing)
    isnothing(col) && return not_found()

    if n == 1
        if method == "GET"
            params = parse_query(req.target)
            limit = parse(Int, get(params, "limit", "20"))
            offset = parse(Int, get(params, "offset", "0"))
            query = get(params, "q", nothing)
            entities = collect(values(col))
            state_filter = parse(Int, get(params, "state", "1"))
            entities = filter(e -> get(e, "state", 1) == state_filter, entities)
            if haskey(params, "category")
                cats = Set(parse.(Int, split(params["category"], ",")))
                entities = filter(e -> get(e, "category", nothing) in cats, entities)
            end
            if haskey(params, "owner")
                owners = Set(parse.(Int, split(params["owner"], ",")))
                entities = filter(e -> get(e, "userid", nothing) in owners, entities)
            end
            if !isnothing(query) && !isempty(query)
                q_lower = lowercase(query)
                entities = filter(e -> occursin(q_lower, lowercase(get(e, "title", ""))), entities)
            end
            for h in MOCK_LIST_HOOKS
                entities = h(collection, req, entities)
            end
            sort!(entities; by=e -> e["id"], rev=get(params, "sort", "desc") != "asc")
            start_idx = offset + 1
            end_idx = min(offset + limit, length(entities))
            result = start_idx <= length(entities) ? entities[start_idx:end_idx] : Dict{String, Any}[]
            return json_response([entity_view(e) for e in result])
        elseif method == "POST"
            data = parse_json_body(req)
            if collection == "compounds" && get(data, "action", "") == "duplicate"
                return handle_compound_duplicate!(state, data)
            end
            rejected = reject_nonstring_metadata(data)
            isnothing(rejected) || return rejected
            if collection == "experiments" && haskey(data, "template")
                # Real server copies the template and takes only `title` and
                # `metadata` from the request; `body` and `category` are
                # ignored. Like MetadataHelpers::mergeMetadata, only
                # `extra_fields` merge (template keeps existing field
                # definitions, takes their values); other keys are dropped.
                tmpl = get(state.collections["experiments_templates"], Int(data["template"]), nothing)
                isnothing(tmpl) && return not_found()
                md = tmpl["metadata"]
                if haskey(data, "metadata")
                    base = Dict{String, Any}(isnothing(md) ? Dict() : JSON.parse(md))
                    fields = Dict{String, Any}(get(base, "extra_fields", Dict()))
                    for (name, f) in get(JSON.parse(data["metadata"]), "extra_fields", Dict())
                        if haskey(fields, name)
                            haskey(f, "value") && (fields[name] = merge(Dict{String, Any}(fields[name]), Dict("value" => f["value"])))
                        else
                            fields[name] = f
                        end
                    end
                    base["extra_fields"] = fields
                    md = JSON.json(base)
                end
                data = Dict{String, Any}("title" => get(data, "title", tmpl["title"]),
                    "body" => tmpl["body"], "category" => tmpl["category"], "metadata" => md)
            end
            id = create_entity!(state, collection, data)
            return created_response("/api/v2/$collection/$id")
        end
    elseif n == 2
        id = tryparse(Int, rest[2])
        isnothing(id) && return not_found()

        if method == "GET"
            entity = get(col, id, nothing)
            isnothing(entity) && return not_found()
            # Per spec, entity export is GET /{entity_type}/{id}?format=...
            # (there is no /exports subresource). Non-json formats return the
            # exported document as binary.
            params = parse_query(req.target)
            format = get(params, "format", "json")
            if format != "json"
                format in ("csv", "eln", "elnhtml", "qrpdf", "qrpng", "pdf", "pdfa", "zip", "zipa") ||
                    return HTTP.Response(400, "invalid format: $format")
                resp = HTTP.Response(200, Vector{UInt8}("mock export data"))
                push!(resp.headers, "Content-Type" => "application/octet-stream")
                return resp
            end
            return json_response(entity_view(entity))
        elseif method == "PATCH"
            entity = get(col, id, nothing)
            isnothing(entity) && return not_found()
            data = parse_json_body(req)
            rejected = reject_nonstring_metadata(data)
            isnothing(rejected) || return rejected
            if haskey(data, "action")
                return apply_action!(entity, data)
            end
            # eLabFTW 6.0+ moves ownership only through action=updateowner and
            # rejects ownership fields on a plain update.
            (haskey(data, "userid") || haskey(data, "team")) &&
                return HTTP.Response(400, "Use the 'action:updateowner' to transfer ownership.")
            # Snapshot a revision whenever `body` is being replaced with a
            # different value — matches the real server's "on meaningful edit"
            # behavior without trying to emulate min_days/min_delta config.
            # `body` is nullable per the spec; coalesce for the snapshot.
            old_body = something(get(entity, "body", nothing), "")
            if haskey(data, "body") && old_body != data["body"]
                revs = get!(entity, "revisions", Dict{Int, Dict{String, Any}}())
                rev_id = new_id!(state)
                revs[rev_id] = Dict{String, Any}(
                    "id" => rev_id,
                    "body" => old_body,
                    "body_html" => old_body,
                    "content_type" => 1,
                    "created_at" => "2026-01-01 00:00:00",
                    "fullname" => "Test User",
                    "userid" => 1,
                )
            end
            for (k, v) in data
                entity[k] = v
            end
            return json_response(entity_view(entity))
        elseif method == "DELETE"
            haskey(col, id) || return not_found()
            delete!(col, id)
            return ok_response()
        elseif method == "POST"
            data = parse_json_body(req)
            if get(data, "action", "") == "duplicate"
                entity = get(col, id, nothing)
                isnothing(entity) && return not_found()
                new_id = create_entity!(state, collection, copy(entity))
                return created_response("/api/v2/$collection/$new_id")
            end
            return HTTP.Response(400, "Bad Request")
        end
    elseif n >= 3
        id = tryparse(Int, rest[2])
        isnothing(id) && return not_found()
        entity = get(col, id, nothing)
        isnothing(entity) && return not_found()
        return route_subresource(state, method, entity, collection, id, rest[3], rest[4:end], req)
    end

    return not_found()
end

function route_users_me(state::MockState, method::String, rest::Vector{String}, req::HTTP.Request)
    n = length(rest)

    if n == 0 && method == "GET"
        return json_response(Dict("fullname" => "Test User", "email" => "test@example.com"))
    end

    return not_found()
end

function route_favtags(state::MockState, method::String, rest::Vector{String}, req::HTTP.Request)
    n = length(rest)

    if n == 0
        if method == "GET"
            return json_response(state.favorite_tags)
        elseif method == "POST"
            data = parse_json_body(req)
            tag = get(data, "tag", "")
            isempty(tag) && return HTTP.Response(400, "tag required")
            tags_id = new_id!(state)
            push!(state.favorite_tags, Dict{String, Any}(
                "users_id" => 1, "tags_id" => tags_id, "tag" => tag
            ))
            return created_response("/api/v2/favtags/$tags_id")
        end
    elseif n == 1
        tags_id = tryparse(Int, rest[1])
        isnothing(tags_id) && return not_found()
        if method == "DELETE"
            filter!(t -> t["tags_id"] != tags_id, state.favorite_tags)
            return ok_response()
        end
    end

    return not_found()
end

function route_event_single(state::MockState, method::String, id_str::String, req::HTTP.Request)
    id = tryparse(Int, id_str)
    isnothing(id) && return not_found()
    col = state.collections["events"]
    entity = get(col, id, nothing)
    isnothing(entity) && return not_found()

    if method == "GET"
        return json_response(entity)
    elseif method == "PATCH"
        data = parse_json_body(req)
        target = get(data, "target", nothing)
        isnothing(target) && return HTTP.Response(400, "Incorrect target parameter.")
        if target == "title"
            entity["title"] = get(data, "content", "")
        elseif target == "datetime"
            (haskey(data, "start") && haskey(data, "end")) ||
                return HTTP.Response(400, "Missing required parameter(s): start, end.")
            entity["start"] = data["start"]
            entity["end"] = data["end"]
        elseif target == "experiment"
            entity["experiment"] = get(data, "id", nothing)
        elseif target == "item_link"
            entity["item_link"] = get(data, "id", nothing)
        else
            return HTTP.Response(400, "Incorrect target parameter.")
        end
        return ok_response()
    elseif method == "DELETE"
        delete!(col, id)
        return ok_response()
    end

    return not_found()
end

const STATUSLIKE_RESOURCES = Set([
    "experiments_categories", "resources_categories",
    "experiments_status", "items_status",
])

function route_teams(state::MockState, method::String, rest::Vector{String}, req::HTTP.Request)
    n = length(rest)

    if n == 1
        resource = rest[1]
        if method == "GET"
            if resource == "tags"
                tags = [Dict{String, Any}("id" => id, "tag" => t["tag"],
                    "item_count" => get(t, "item_count", 0), "is_favorite" => 0, "team" => 1)
                    for (id, t) in state.team_tags]
                return json_response(tags)
            elseif resource in STATUSLIKE_RESOURCES
                col = state.statuslike[resource]
                entries = sort!(collect(values(col)); by=e -> e["id"])
                return json_response(entries)
            end
        elseif method == "POST" && resource in STATUSLIKE_RESOURCES
            data = parse_json_body(req)
            name = String(get(data, "name", ""))
            isempty(name) && return HTTP.Response(400, "name required")
            id = new_id!(state)
            entry = Dict{String, Any}(
                "id" => id,
                "title" => name,
                "color" => String(get(data, "color", "000000")),
            )
            state.statuslike[resource][id] = entry
            return created_response("/api/v2/teams/current/$resource/$id")
        end
    elseif n == 2
        resource = rest[1]
        sub_id = tryparse(Int, rest[2])
        isnothing(sub_id) && return not_found()

        if resource == "tags"
            if method == "PATCH"
                tag = get(state.team_tags, sub_id, nothing)
                isnothing(tag) && return not_found()
                data = parse_json_body(req)
                haskey(data, "tag") && (tag["tag"] = data["tag"])
                return ok_response()
            elseif method == "DELETE"
                haskey(state.team_tags, sub_id) || return not_found()
                delete!(state.team_tags, sub_id)
                return ok_response()
            end
        elseif resource in STATUSLIKE_RESOURCES
            col = state.statuslike[resource]
            entry = get(col, sub_id, nothing)
            if method == "GET"
                isnothing(entry) && return not_found()
                return json_response(entry)
            elseif method == "PATCH"
                isnothing(entry) && return not_found()
                data = parse_json_body(req)
                haskey(data, "title") && (entry["title"] = data["title"])
                haskey(data, "color") && (entry["color"] = data["color"])
                return json_response(entry)
            elseif method == "DELETE"
                isnothing(entry) && return not_found()
                # Real server soft-deletes — entry persists with state=3.
                entry["state"] = 3
                return HTTP.Response(204, "")
            end
        end
    end

    return not_found()
end

function container_single_view(row::Dict)
    return Dict{String, Any}(
        "id" => row["id"],
        "qty_stored" => row["qty_stored"],
        "qty_unit" => row["qty_unit"],
        "storage_id" => row["storage_id"],
        "item_id" => row["entity_id"],
    )
end

function container_list_view(state::MockState, row::Dict)
    unit = get(state.storage_units, row["storage_id"], nothing)
    view = container_single_view(row)
    view["storage_name"] = isnothing(unit) ? "" : unit["name"]
    view["full_path"] = isnothing(unit) ? "" : storage_unit_full_path(state, unit)
    return view
end

function container_assignment_view(state::MockState, row::Dict)
    etype = row["entity_type"]
    entity_id = row["entity_id"]
    entity = get(get(state.collections, etype, Dict{Int, Dict{String, Any}}()), entity_id, nothing)
    unit = get(state.storage_units, row["storage_id"], nothing)
    return Dict{String, Any}(
        "entity_id" => entity_id,
        "entity_title" => isnothing(entity) ? "" : get(entity, "title", ""),
        "page" => etype == "experiments" ? "experiments" : "database",
        "container2item_id" => row["id"],
        "qty_stored" => row["qty_stored"],
        "qty_unit" => row["qty_unit"],
        "storage_id" => row["storage_id"],
        "storage_name" => isnothing(unit) ? "" : unit["name"],
        "full_path" => isnothing(unit) ? "" : storage_unit_full_path(state, unit),
    )
end

function route_storage_units(state::MockState, method::String, rest::Vector{String}, req::HTTP.Request)
    n = length(rest)

    if n == 0
        if method == "GET"
            params = parse_query(req.target)
            if get(params, "hierarchy", "") == "true"
                units = [storage_unit_view(state, u; include_children=true)
                         for u in values(state.storage_units)]
                sort!(units; by=u -> u["id"])
                return json_response(units)
            end
            rows = [container_assignment_view(state, c) for c in values(state.containers)]
            sort!(rows; by=r -> r["container2item_id"])
            return json_response(rows)
        elseif method == "POST"
            data = parse_json_body(req)
            name = String(get(data, "name", ""))
            isempty(name) && return HTTP.Response(400, "Name must not be empty!")
            id = new_id!(state)
            state.storage_units[id] = Dict{String, Any}(
                "id" => id, "name" => name,
                "parent_id" => get(data, "parent_id", nothing),
                "capacity" => get(data, "capacity", nothing),
            )
            return created_response("/api/v2/storage_units/$id")
        end
    elseif n == 1
        id = tryparse(Int, rest[1])
        isnothing(id) && return not_found()
        unit = get(state.storage_units, id, nothing)
        if method == "GET"
            isnothing(unit) && return not_found()
            return json_response(storage_unit_view(state, unit))
        elseif method == "PATCH"
            isnothing(unit) && return not_found()
            data = parse_json_body(req)
            isempty(data) && return HTTP.Response(400, "At least one field required")
            if haskey(data, "name")
                name = String(data["name"])
                isempty(name) && return HTTP.Response(400, "Name must not be empty!")
                unit["name"] = name
            end
            if haskey(data, "parent_id")
                unit["parent_id"] = data["parent_id"]
            end
            haskey(data, "capacity") && (unit["capacity"] = data["capacity"])
            return json_response(storage_unit_view(state, unit))
        elseif method == "DELETE"
            isnothing(unit) && return not_found()
            any(u -> u["parent_id"] == id, values(state.storage_units)) &&
                return HTTP.Response(422, "has children")
            any(c -> c["storage_id"] == id, values(state.containers)) &&
                return HTTP.Response(422, "has containers")
            delete!(state.storage_units, id)
            return HTTP.Response(204, "")
        end
    end

    return not_found()
end

function route_subresource(state::MockState, method::String, entity::Dict, collection::String,
    entity_id::Int, subresource::String, rest::Vector{String}, req::HTTP.Request)
    for h in MOCK_SUBRESOURCE_HOOKS
        r = h(state, method, entity, collection, entity_id, subresource, rest, req)
        isnothing(r) || return r
    end
    n = length(rest)

    # Tags subresource: returns an array of tag OBJECTS (the entity's own
    # `tags` field stays a nullable pipe-joined string — see sync_entity_tags!).
    # NOTE: the spec's tag schema says the key is `id`, but the real server
    # returns `tag_id` for entity tags (verified in test_live.jl) — the mock
    # mirrors the server, not the spec, on that one key.
    if subresource == "tags"
        tags = get!(entity, "_tag_objects", Any[])::Vector{Any}
        if n == 0
            method == "GET" && return json_response(tags)
            if method == "POST"
                data = parse_json_body(req)
                tag_name = get(data, "tag", "")
                tag_id = new_id!(state)
                push!(tags, Dict{String, Any}("tag_id" => tag_id, "tag" => tag_name))
                sync_entity_tags!(entity)
                if !haskey(state.team_tags, tag_id)
                    state.team_tags[tag_id] = Dict{String, Any}("tag" => tag_name, "item_count" => 1)
                end
                return created_response("/api/v2/$collection/$entity_id/tags/$tag_id")
            end
            if method == "DELETE"
                empty!(tags)
                sync_entity_tags!(entity)
                return ok_response()
            end
        elseif n == 1
            tag_id = tryparse(Int, rest[1])
            isnothing(tag_id) && return not_found()
            if method == "PATCH"
                filter!(t -> get(t, "tag_id", -1) != tag_id, tags)
                sync_entity_tags!(entity)
                return ok_response()
            end
        end
        return not_found()
    end

    # Steps
    if subresource == "steps"
        steps = entity["steps"]::Vector{Any}
        if n == 0
            method == "GET" && return json_response(steps)
            if method == "POST"
                data = parse_json_body(req)
                step_id = new_id!(state)
                push!(steps, Dict{String, Any}("id" => step_id, "body" => get(data, "body", ""), "finished" => 0))
                return created_response("/api/v2/$collection/$entity_id/steps/$step_id")
            end
        elseif n == 1
            step_id = tryparse(Int, rest[1])
            isnothing(step_id) && return not_found()
            if method == "PATCH"
                data = parse_json_body(req)
                step = nothing
                for s in steps
                    s["id"] == step_id && (step = s; break)
                end
                isnothing(step) && return not_found()
                action = get(data, "action", "")
                if action == "notif"
                    # Matches real server: requires a deadline to be set first.
                    isnothing(get(step, "deadline", nothing)) &&
                        return HTTP.Response(500, "deadline not set")
                    step["deadline_notif"] = get(step, "deadline_notif", 0) == 1 ? 0 : 1
                    return json_response(step)
                end
                if action == "finish"
                    # Real server toggles `finished` (an int, 0/1) and clears the deadline.
                    step["finished"] = get(step, "finished", 0) == 1 ? 0 : 1
                    step["deadline"] = nothing
                    return json_response(step)
                end
                # No action key = `update`. Like the real server's StepParams,
                # any field other than these is rejected (e.g. `finished`).
                fields = filter(k -> k != "action", collect(keys(data)))
                all(in(("body", "deadline", "is_immutable", "finished_time")), fields) ||
                    return HTTP.Response(400, "Incorrect parameter for steps.")
                haskey(data, "body") && (step["body"] = data["body"])
                haskey(data, "deadline") && (step["deadline"] = data["deadline"])
                haskey(data, "is_immutable") && (step["is_immutable"] = data["is_immutable"])
                return json_response(step)
            elseif method == "DELETE"
                before = length(steps)
                filter!(s -> s["id"] != step_id, steps)
                length(steps) == before && return not_found()
                return HTTP.Response(204, "")
            end
        end
        return not_found()
    end

    # Uploads
    if subresource == "uploads"
        uploads = entity["uploads"]::Vector{Any}
        if n == 0
            if method == "GET"
                params = parse_query(req.target)
                if haskey(params, "state")
                    wanted = Set(parse.(Int, split(params["state"], ",")))
                    filtered = [u for u in uploads if get(u, "state", 1) in wanted]
                    return json_response(filtered)
                end
                # Default = state 1 (Normal) only, matching real server
                filtered = [u for u in uploads if get(u, "state", 1) == 1]
                return json_response(filtered)
            end
            if method == "POST"
                upload_id = new_id!(state)
                filename, payload = extract_uploaded_file(req)
                push!(uploads, Dict{String, Any}(
                    "id" => upload_id,
                    "real_name" => filename,
                    "comment" => "",
                    "state" => 1,
                    "_bytes" => payload,
                    "hash" => bytes2hex(ElabFTW.SHA.sha256(payload)), "hash_algorithm" => "sha256",
                ))
                return created_response("/api/v2/$collection/$entity_id/uploads/$upload_id")
            end
        elseif n == 1
            upload_id = tryparse(Int, rest[1])
            isnothing(upload_id) && return not_found()
            if method == "GET"
                params = parse_query(req.target)
                for upload in uploads
                    upload["id"] == upload_id || continue
                    # `?format=binary` serves the uploaded bytes; the real
                    # server ignores the Accept header and returns JSON otherwise.
                    if get(params, "format", "json") == "binary"
                        resp = HTTP.Response(200, get(upload, "_bytes", UInt8[]))
                        push!(resp.headers, "Content-Type" => "application/octet-stream")
                        return resp
                    end
                    # JSON view: hide the internal _bytes field
                    return json_response(Dict(k => v for (k, v) in upload if k != "_bytes"))
                end
                return not_found()
            elseif method == "PATCH"
                data = parse_json_body(req)
                get(data, "action", "") == "update" ||
                    return HTTP.Response(400, "action=update required")
                for upload in uploads
                    upload["id"] == upload_id || continue
                    haskey(data, "real_name") && (upload["real_name"] = data["real_name"])
                    haskey(data, "comment") && (upload["comment"] = data["comment"])
                    haskey(data, "state") && (upload["state"] = data["state"])
                    return json_response(upload)
                end
                return not_found()
            elseif method == "POST"
                # Replace: archive existing (state=2), create new (state=1)
                existing_idx = findfirst(u -> u["id"] == upload_id, uploads)
                isnothing(existing_idx) && return not_found()
                uploads[existing_idx]["state"] = 2
                new_id = new_id!(state)
                filename, payload = extract_uploaded_file(req)
                push!(uploads, Dict{String, Any}(
                    "id" => new_id,
                    "real_name" => filename,
                    "comment" => "",
                    "state" => 1,
                    "_bytes" => payload,
                    "hash" => bytes2hex(ElabFTW.SHA.sha256(payload)), "hash_algorithm" => "sha256",
                ))
                return created_response("/api/v2/$collection/$entity_id/uploads/$new_id")
            elseif method == "DELETE"
                filter!(u -> u["id"] != upload_id, uploads)
                return ok_response()
            end
        end
        return not_found()
    end

    # Comments
    if subresource == "comments"
        comments = entity["comments"]::Vector{Any}
        if n == 0
            method == "GET" && return json_response(comments)
            if method == "POST"
                data = parse_json_body(req)
                comment_id = new_id!(state)
                push!(comments, Dict{String, Any}("id" => comment_id, "comment" => get(data, "comment", "")))
                return created_response("/api/v2/$collection/$entity_id/comments/$comment_id")
            end
        elseif n == 1
            comment_id = tryparse(Int, rest[1])
            isnothing(comment_id) && return not_found()
            if method == "GET"
                for c in comments
                    c["id"] == comment_id && return json_response(c)
                end
                return not_found()
            elseif method == "PATCH"
                data = parse_json_body(req)
                for c in comments
                    if c["id"] == comment_id
                        haskey(data, "comment") && (c["comment"] = data["comment"])
                        break
                    end
                end
                return ok_response()
            elseif method == "DELETE"
                filter!(c -> c["id"] != comment_id, comments)
                return ok_response()
            end
        end
        return not_found()
    end

    # Revisions (body history)
    if subresource == "revisions"
        revs = get!(entity, "revisions", Dict{Int, Dict{String, Any}}())
        if n == 0 && method == "GET"
            summary = [Dict{String, Any}(
                "id" => r["id"],
                "content_type" => r["content_type"],
                "created_at" => r["created_at"],
                "fullname" => r["fullname"],
            ) for r in values(revs)]
            sort!(summary; by=r -> r["id"], rev=true)
            return json_response(summary)
        elseif n == 1
            rev_id = tryparse(Int, rest[1])
            isnothing(rev_id) && return not_found()
            rev = get(revs, rev_id, nothing)
            isnothing(rev) && return not_found()
            if method == "GET"
                return json_response(rev)
            elseif method == "PATCH"
                data = parse_json_body(req)
                get(data, "action", "") == "replace" ||
                    return HTTP.Response(400, "only action=replace is supported")
                entity["body"] = rev["body"]
                return json_response(rev)
            end
        end
        return not_found()
    end

    # Compounds (as subresource on experiments/items)
    if subresource == "compounds_links"
        compounds = entity["compounds"]::Vector{Any}
        if n == 0 && method == "GET"
            return json_response(compounds)
        elseif n == 1
            compound_id = tryparse(Int, rest[1])
            isnothing(compound_id) && return not_found()
            if method == "POST"
                push!(compounds, Dict{String, Any}("id" => compound_id))
                return created_response("/api/v2/$collection/$entity_id/compounds_links/$compound_id")
            end
        end
        return not_found()
    end

    # Containers (storage assignments)
    if subresource == "containers"
        etype = collection
        if n == 0 && method == "GET"
            rows = [container_list_view(state, c) for c in values(state.containers)
                    if c["entity_type"] == etype && c["entity_id"] == entity_id]
            sort!(rows; by=r -> r["id"])
            return json_response(rows)
        elseif n == 1
            subid = tryparse(Int, rest[1])
            isnothing(subid) && return not_found()
            if method == "POST"
                data = parse_json_body(req)
                storage_id = subid
                haskey(state.storage_units, storage_id) ||
                    return HTTP.Response(400, "storage unit not found")
                cap = get(state.storage_units[storage_id], "capacity", nothing)
                if !isnothing(cap) &&
                   count(c -> c["storage_id"] == storage_id, values(state.containers)) >= cap
                    return HTTP.Response(400, "storage unit is full")
                end
                qty_stored = get(data, "qty_stored", nothing)
                isnothing(qty_stored) && return HTTP.Response(400, "qty_stored required")
                qty_unit = String(get(data, "qty_unit", ""))
                length(qty_unit) > 10 && (qty_unit = qty_unit[1:10])
                row_id = new_id!(state)
                state.containers[row_id] = Dict{String, Any}(
                    "id" => row_id,
                    "entity_type" => etype,
                    "entity_id" => entity_id,
                    "storage_id" => storage_id,
                    "qty_stored" => string(qty_stored),
                    "qty_unit" => qty_unit,
                )
                return created_response("/api/v2/$etype/$entity_id/containers2items/$storage_id")
            elseif method == "GET"
                row = get(state.containers, subid, nothing)
                isnothing(row) && return not_found()
                return json_response(container_single_view(row))
            elseif method == "PATCH"
                row = get(state.containers, subid, nothing)
                isnothing(row) && return not_found()
                data = parse_json_body(req)
                if get(data, "action", "update") == "destroy"
                    view = container_single_view(row)
                    delete!(state.containers, subid)
                    return json_response(view)
                end
                haskey(data, "qty_stored") && (row["qty_stored"] = string(data["qty_stored"]))
                if haskey(data, "qty_unit")
                    u = String(data["qty_unit"])
                    length(u) > 10 && (u = u[1:10])
                    row["qty_unit"] = u
                end
                if haskey(data, "storage_id")
                    new_sid = Int(data["storage_id"])
                    haskey(state.storage_units, new_sid) ||
                        return HTTP.Response(400, "storage unit not found")
                    cap = get(state.storage_units[new_sid], "capacity", nothing)
                    if !isnothing(cap) && new_sid != row["storage_id"] &&
                       count(c -> c["storage_id"] == new_sid, values(state.containers)) >= cap
                        return HTTP.Response(400, "storage unit is full")
                    end
                    row["storage_id"] = new_sid
                end
                return json_response(container_single_view(row))
            elseif method == "DELETE"
                haskey(state.containers, subid) || return not_found()
                delete!(state.containers, subid)
                return HTTP.Response(204, "")
            end
        end
        return not_found()
    end

    # Links (experiments_links, items_links)
    if endswith(subresource, "_links")
        link_key = subresource
        links = get!(entity, link_key, Any[])::Vector{Any}

        if n == 0 && method == "GET"
            return json_response(links)
        elseif n == 1
            target_id = tryparse(Int, rest[1])
            isnothing(target_id) && return not_found()
            if method == "POST"
                push!(links, Dict{String, Any}("entityid" => target_id, "id" => target_id))
                return created_response("/api/v2/$collection/$entity_id/$subresource/$target_id")
            elseif method == "DELETE"
                filter!(l -> get(l, "entityid", get(l, "id", -1)) != target_id, links)
                return ok_response()
            end
        end
        return not_found()
    end

    return not_found()
end

function find_free_port()
    s = Sockets.listen(Sockets.IPv4("127.0.0.1"), 0)
    port = Int(Sockets.getsockname(s)[2])
    close(s)
    return port
end

function start_mock_server()
    port = find_free_port()
    state = MockState()
    handler = mock_handler(state)
    server = HTTP.serve!(handler, "127.0.0.1", port)
    sleep(0.3)
    return (server=server, port=port, state=state)
end

function stop_mock_server(server)
    close(server)
end

# Feature-specific mock routes register hooks from their own files.
for f in sort(filter(f -> startswith(f, "mock_") && f != "mock_server.jl" && endswith(f, ".jl"),
                     readdir(@__DIR__)))
    include(joinpath(@__DIR__, f))
end
