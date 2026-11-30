# Mock routes for GHS statements and event recurrences/approvals (eLabFTW 6.1.0).
# Registered through the hook mechanism in mock_server.jl; every hook returns
# `nothing` for requests the built-in routes already handle.

using Dates

const MOCK_GHS_STATEMENTS = [
    Dict{String, Any}("id" => 1, "code" => "H225", "kind" => "H",
        "statement" => "Highly flammable liquid and vapour.", "is_deprecated" => 0),
    Dict{String, Any}("id" => 2, "code" => "H319", "kind" => "H",
        "statement" => "Causes serious eye irritation.", "is_deprecated" => 0),
    Dict{String, Any}("id" => 3, "code" => "H360FD", "kind" => "H",
        "statement" => "May damage fertility. May damage the unborn child.", "is_deprecated" => 0),
    Dict{String, Any}("id" => 4, "code" => "H360Fd", "kind" => "H",
        "statement" => "May damage fertility. Suspected of damaging the unborn child.", "is_deprecated" => 0),
    Dict{String, Any}("id" => 5, "code" => "EUH001", "kind" => "EUH",
        "statement" => "Explosive when dry.", "is_deprecated" => 0),
    Dict{String, Any}("id" => 6, "code" => "P210", "kind" => "P",
        "statement" => "Keep away from heat, hot surfaces, sparks, open flames and other ignition sources.",
        "is_deprecated" => 0),
    Dict{String, Any}("id" => 7, "code" => "P301+P316", "kind" => "P",
        "statement" => "IF SWALLOWED: Get emergency medical help immediately.", "is_deprecated" => 0),
    Dict{String, Any}("id" => 8, "code" => "H320", "kind" => "H",
        "statement" => "Causes eye irritation.", "is_deprecated" => 1),
]

const _GHS_KIND_ORDER = Dict("H" => 1, "EUH" => 2, "P" => 3)

_mock_ghs_by_id(id::Int) = findfirst(s -> s["id"] == id, MOCK_GHS_STATEMENTS)

function _mock_compound_ghs_list(compound::Dict)
    ids = get!(compound, "_ghs", Int[])::Vector{Int}
    stmts = [MOCK_GHS_STATEMENTS[_mock_ghs_by_id(i)] for i in ids]
    sort!(stmts; by=s -> (_GHS_KIND_ORDER[s["kind"]], s["id"]))
    return stmts
end

function mock_ghs_route(state::MockState, method::String, rest::Vector{String}, req::HTTP.Request)
    n = length(rest)
    if n == 1 && rest[1] == "ghs_statements"
        method == "GET" && return json_response(MOCK_GHS_STATEMENTS)
        return nothing
    end
    (n >= 3 && rest[1] == "compounds" && rest[3] == "ghs_statements") || return nothing
    cid = tryparse(Int, rest[2])
    isnothing(cid) && return not_found()
    compound = get(state.collections["compounds"], cid, nothing)
    isnothing(compound) && return not_found()
    ids = get!(compound, "_ghs", Int[])::Vector{Int}

    if n == 3
        if method == "GET"
            return json_response(_mock_compound_ghs_list(compound))
        elseif method == "POST"
            data = parse_json_body(req)
            code = get(data, "code", nothing)
            code isa AbstractString || return HTTP.Response(400, "code required")
            idx = findfirst(s -> s["code"] == code, MOCK_GHS_STATEMENTS)
            isnothing(idx) && return HTTP.Response(400, "Unknown GHS statement code.")
            stmt = MOCK_GHS_STATEMENTS[idx]
            stmt["is_deprecated"] == 1 && return HTTP.Response(400, "Withdrawn GHS statement.")
            stmt["id"] in ids || push!(ids, stmt["id"])
            return created_response("/api/v2/compounds/$cid/ghs_statements/$(stmt["id"])")
        end
    elseif n == 4
        sid = tryparse(Int, rest[4])
        isnothing(sid) && return not_found()
        if method == "GET"
            sid in ids || return not_found()
            return json_response(MOCK_GHS_STATEMENTS[_mock_ghs_by_id(sid)])
        elseif method == "DELETE"
            filter!(i -> i != sid, ids)
            return HTTP.Response(204, "")
        end
    end
    return nothing
end

# ---- events: recurrences and approvals -------------------------------------

const _MOCK_DT_FMT = dateformat"yyyy-mm-dd HH:MM:SS"

_mock_parse_dt(s::AbstractString) = DateTime(replace(first(String(s), 19), "T" => " "), _MOCK_DT_FMT)
_mock_fmt_dt(dt::DateTime) = Dates.format(dt, _MOCK_DT_FMT)

# Expand a recurrence spec into occurrence start times. Returns a Vector{DateTime},
# or a String describing why the request is invalid (-> 400).
function mock_recurrence_starts(start::DateTime, rec::AbstractDict)
    freq = get(rec, "frequency", nothing)
    freq in ("daily", "weekly", "monthly") || return "invalid frequency"
    interval = get(rec, "interval", nothing)
    (interval isa Integer && 1 <= interval <= 365) || return "invalid interval"
    has_count = haskey(rec, "count")
    has_until = haskey(rec, "until")
    has_count == has_until && return "exactly one of count or until is required"
    count = nothing
    until = nothing
    if has_count
        c = rec["count"]
        (c isa Integer && 1 <= c <= 100) || return "invalid count"
        count = Int(c)
    else
        until = tryparse(Date, String(rec["until"]))
        isnothing(until) && return "invalid until"
        until < Date(start) && return "until before start"
    end
    weekdays = get(rec, "weekdays", nothing)
    if !isnothing(weekdays)
        freq == "weekly" || return "weekdays only apply to weekly recurrences"
        (weekdays isa AbstractVector && !isempty(weekdays) &&
            all(w -> w isa Integer && 1 <= w <= 7, weekdays) &&
            length(unique(weekdays)) == length(weekdays)) || return "invalid weekdays"
        dayofweek(start) in weekdays || return "first booking weekday must be included"
    end

    limit = start + Year(10)
    out = DateTime[]
    done() = !isnothing(count) && length(out) >= count
    function push_checked!(dt)
        dt > limit && return "recurrence longer than 10 years"
        !isnothing(until) && Date(dt) > until && return :stop
        push!(out, dt)
        length(out) > 100 && return "more than 100 occurrences"
        return nothing
    end

    if freq == "weekly" && !isnothing(weekdays)
        week0 = Date(start) - Day(dayofweek(start) - 1)
        w = 0
        while !done()
            for wd in sort(weekdays)
                d = week0 + Week(w * interval) + Day(wd - 1)
                d < Date(start) && continue
                done() && break
                r = push_checked!(DateTime(d, Time(start)))
                r === :stop && return out
                r isa String && return r
            end
            w += 1
            w > 10_000 && return "too many iterations"
        end
        return out
    end

    i = 0
    while !done()
        dt = if freq == "daily"
            start + Day(i * interval)
        elseif freq == "weekly"
            start + Week(i * interval)
        else
            m = start + Month(i * interval)
            day(m) == day(start) || return "day of month does not exist in a requested month"
            m
        end
        r = push_checked!(dt)
        r === :stop && return out
        r isa String && return r
        i += 1
    end
    return out
end

function _mock_create_recurring!(state::MockState, item_id::Int, data::Dict)
    rec = data["recurrence"]
    rec isa AbstractDict || return HTTP.Response(400, "invalid recurrence")
    (haskey(data, "start") && haskey(data, "end")) ||
        return HTTP.Response(400, "Missing required parameter(s): start, end.")
    start_dt = _mock_parse_dt(data["start"])
    end_dt = _mock_parse_dt(data["end"])
    starts = mock_recurrence_starts(start_dt, rec)
    starts isa String && return HTTP.Response(400, starts)
    duration = end_dt - start_dt
    rid = "rec-$(new_id!(state))"
    first_id = nothing
    for (k, s) in enumerate(starts)
        occ = Dict{String, Any}(k2 => v for (k2, v) in data if k2 != "recurrence")
        occ["items_id"] = item_id
        occ["start"] = _mock_fmt_dt(s)
        occ["end"] = _mock_fmt_dt(s + duration)
        id = create_entity!(state, "events", occ)
        ev = state.collections["events"][id]
        ev["recurrence_id"] = rid
        ev["recurrence_index"] = k - 1
        ev["approval_status"] = 0
        isnothing(first_id) && (first_id = id)
    end
    return created_response("/api/v2/event/$first_id")
end

# Occurrences of the recurrence that contains `ev`, ordered by recurrence_index.
function _mock_recurrence_members(state::MockState, ev::Dict)
    rid = get(ev, "recurrence_id", nothing)
    isnothing(rid) && return nothing
    members = [e for e in values(state.collections["events"]) if get(e, "recurrence_id", nothing) == rid]
    sort!(members; by=e -> e["recurrence_index"])
    return members
end

function mock_event_recurrences(state::MockState, method::String, id::Int, req::HTTP.Request)
    col = state.collections["events"]
    ev = get(col, id, nothing)
    isnothing(ev) && return not_found()
    members = _mock_recurrence_members(state, ev)
    isnothing(members) && return HTTP.Response(400, "Event is not part of a recurrence.")
    params = parse_query(req.target)
    sel_index = ev["recurrence_index"]

    if method == "GET"
        return json_response([entity_view(e) for e in members])
    elseif method == "PATCH"
        data = parse_json_body(req)
        target = get(data, "target", nothing)
        affected = get(params, "future", "false") == "true" ?
            [e for e in members if e["recurrence_index"] >= sel_index] : members
        if target == "title"
            haskey(data, "title") || return HTTP.Response(400, "title required")
            for e in affected
                e["title"] = data["title"]
            end
        elseif target == "datetime"
            (haskey(data, "start") && haskey(data, "end")) ||
                return HTTP.Response(400, "Missing required parameter(s): start, end.")
            new_start = _mock_parse_dt(data["start"])
            new_end = _mock_parse_dt(data["end"])
            ds = new_start - _mock_parse_dt(ev["start"])
            de = new_end - _mock_parse_dt(ev["end"])
            for e in affected
                e["start"] = _mock_fmt_dt(_mock_parse_dt(e["start"]) + ds)
                e["end"] = _mock_fmt_dt(_mock_parse_dt(e["end"]) + de)
                haskey(data, "title") && (e["title"] = data["title"])
            end
        else
            return HTTP.Response(400, "Incorrect target parameter.")
        end
        return json_response(entity_view(ev))
    elseif method == "DELETE"
        doomed = get(params, "recursive", "false") == "true" ?
            [e for e in members if e["recurrence_index"] >= sel_index] : members
        for e in doomed
            delete!(col, e["id"])
        end
        return HTTP.Response(204, "")
    end
    return nothing
end

function mock_event_patch(state::MockState, id::Int, req::HTTP.Request)
    data = parse_json_body(req)
    target = get(data, "target", nothing)
    target in ("approval", "item") || return nothing
    ev = get(state.collections["events"], id, nothing)
    isnothing(ev) && return not_found()
    if target == "item"
        item = get(data, "id", nothing)
        item isa Integer || return HTTP.Response(400, "id required")
        haskey(state.collections["items"], Int(item)) || return not_found()
        ev["items_id"] = Int(item)
        # A recurring occurrence is detached when its resource changes.
        ev["recurrence_id"] = nothing
        ev["recurrence_index"] = nothing
        return ok_response()
    end
    decision = get(data, "decision", nothing)
    decision in ("approved", "rejected") || return HTTP.Response(400, "invalid decision")
    get(ev, "approval_status", 0) == 1 ||
        return HTTP.Response(400, "Event is not pending approval.")
    ev["approval_status"] = decision == "approved" ? 2 : 3
    ev["approved_by"] = 1
    ev["approval_comment"] = get(data, "comment", nothing)
    return ok_response()
end

function mock_events_route(state::MockState, method::String, rest::Vector{String}, req::HTTP.Request)
    n = length(rest)
    if n == 2 && rest[1] == "events"
        item_id = tryparse(Int, rest[2])
        isnothing(item_id) && return nothing
        if method == "GET"
            evs = [e for e in values(state.collections["events"]) if get(e, "items_id", nothing) == item_id]
            sort!(evs; by=e -> e["id"])
            return json_response([entity_view(e) for e in evs])
        elseif method == "POST"
            data = parse_json_body(req)
            haskey(data, "recurrence") || return nothing
            return _mock_create_recurring!(state, item_id, data)
        end
    elseif n == 3 && rest[1] == "event" && rest[3] == "recurrences"
        id = tryparse(Int, rest[2])
        isnothing(id) && return not_found()
        return mock_event_recurrences(state, method, id, req)
    elseif n == 2 && rest[1] == "event" && method == "PATCH"
        id = tryparse(Int, rest[2])
        isnothing(id) && return nothing
        return mock_event_patch(state, id, req)
    end
    return nothing
end

push!(MOCK_ROUTE_HOOKS, mock_ghs_route)
push!(MOCK_ROUTE_HOOKS, mock_events_route)

function mock_events_list_filter(collection::String, req::HTTP.Request, entities)
    collection == "events" || return entities
    params = parse_query(req.target)
    statuses = Set(parse.(Int, split(get(params, "approval_status", "0,1,2"), ",")))
    entities = filter(e -> get(e, "approval_status", 0) in statuses, entities)
    if haskey(params, "userid")
        uid = parse(Int, params["userid"])
        entities = filter(e -> get(e, "userid", nothing) == uid, entities)
    end
    if haskey(params, "approver")
        aid = parse(Int, params["approver"])
        entities = filter(e -> aid in get(e, "_approvers", Int[]), entities)
    end
    if haskey(params, "start")
        entities = filter(e -> first(String(get(e, "start", "")), 10) >= params["start"], entities)
    end
    if haskey(params, "end")
        entities = filter(e -> first(String(get(e, "start", "")), 10) <= params["end"], entities)
    end
    return entities
end

push!(MOCK_LIST_HOOKS, mock_events_list_filter)
