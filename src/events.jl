# Booking/scheduler events

_elab_date(s::AbstractString) = String(s)
_elab_date(d::Union{Date, DateTime}) = Dates.format(d, dateformat"yyyy-mm-dd")

"""
    list_events(; limit=20, offset=0, approval_status, userid, approver, start, end_) -> Vector{Dict}

List scheduler events (bookings) of the team.

# Keyword arguments
- `approval_status` — Restrict to these approval statuses: an `Int`, a vector of
  `Int`, or a comma-separated string (`0` no approval required, `1` pending,
  `2` approved, `3` rejected). The server defaults to `0,1,2`, so pass
  `[1, 2, 3]` or similar to see rejected bookings.
- `userid::Int` — Only bookings owned by this user.
- `approver::Int` — Only bookings whose designated approver is this user (this
  does not grant approval rights to the caller).
- `start`, `end_` — Date range (`"YYYY-MM-DD"`, `Date` or `DateTime`; the
  query parameter is named `end` in the API). Without a range, the booking
  filters cover all dates.

# Example
```julia
events = list_events()
for e in events
    println(e["id"], ": ", e["title"], " (", e["start"], ")")
end

pending = list_events(approval_status=1, approver=3)
```
"""
function list_events(; limit::Int=20, offset::Int=0,
    approval_status::Union{Int, AbstractVector{<:Integer}, AbstractString, Nothing}=nothing,
    userid::Union{Int, Nothing}=nothing,
    approver::Union{Int, Nothing}=nothing,
    start::Union{AbstractString, Date, DateTime, Nothing}=nothing,
    end_::Union{AbstractString, Date, DateTime, Nothing}=nothing,
)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/events?limit=$limit&offset=$offset"
    if !isnothing(approval_status)
        st = approval_status isa Union{Int, AbstractString} ? string(approval_status) :
             join(approval_status, ",")
        url *= "&approval_status=" * HTTP.escapeuri(st)
    end
    isnothing(userid) || (url *= "&userid=$userid")
    isnothing(approver) || (url *= "&approver=$approver")
    isnothing(start) || (url *= "&start=" * HTTP.escapeuri(_elab_date(start)))
    isnothing(end_) || (url *= "&end=" * HTTP.escapeuri(_elab_date(end_)))
    response = _elabftw_request(url)
    return JSON.parse(String(response.body))
end

"""
    list_item_events(item_id::Int) -> Vector{Dict}

List all scheduler events booked against the item (resource) `item_id`
(`GET /events/{item_id}`). The ID is an *item* ID, not an event ID.

# Example
```julia
for e in list_item_events(7)
    println(e["title"], " ", e["start"])
end
```
"""
function list_item_events(item_id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/events/$item_id"
    response = _elabftw_request(url)
    return JSON.parse(String(response.body))
end

"""
    create_event(; item, title, start, end_) -> Int

Book a scheduler event against a bookable item. Returns the new event ID.

# Arguments
- `item::Int` — ID of the bookable item being reserved (required)
- `title::String` — Event title
- `start::String` — Start datetime (`"YYYY-MM-DD HH:MM:SS"`, ISO 8601 also accepted)
- `end_::String` — End datetime (same format)
- `recurrence` — Optional `Dict` or `NamedTuple` that makes the booking repeat.
  Keys: `frequency` (`"daily"`, `"weekly"` or `"monthly"`), `interval`
  (repeat every N units, 1–365), optional `weekdays` (ISO weekdays, Monday = 1,
  weekly only), and exactly one of `count` (1–100 occurrences) or `until`
  (last possible date, inclusive). At most 100 occurrences over 10 years.
  The returned ID is that of the **first** occurrence; list the rest with
  [`list_event_recurrences`](@ref).

# Example
```julia
id = create_event(item=7, title="FTIR session", start="2026-03-01 09:00:00", end_="2026-03-01 12:00:00")

# Every Monday and Wednesday, ten times
id = create_event(item=7, title="Cryostat", start="2026-03-02 09:00:00", end_="2026-03-02 10:00:00",
                  recurrence=(frequency="weekly", interval=1, weekdays=[1, 3], count=10))
```
"""
function create_event(;
    item::Int,
    title::String,
    start::Union{AbstractString, DateTime},
    end_::Union{AbstractString, DateTime},
    recurrence::Union{AbstractDict, NamedTuple, Nothing}=nothing,
)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/events/$item"
    payload = Dict{String, Any}(
        "title" => title,
        "start" => _elab_datetime(start),
        "end" => _elab_datetime(end_),
    )
    if !isnothing(recurrence)
        rec = Dict{String, Any}()
        for (k, v) in pairs(recurrence)
            rec[String(k)] = v isa Union{Date, DateTime} ? _elab_date(v) : v
        end
        payload["recurrence"] = rec
    end
    response = _elabftw_post(url, payload)
    return _parse_id_from_response(response)
end

"""
    get_event(id::Int) -> Dict

Retrieve a scheduler event by ID.
"""
function get_event(id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/event/$id"
    response = _elabftw_request(url)
    return JSON.parse(String(response.body))
end

"""
    update_event(id; title, start, end_, experiment, item_link, item)

Update a scheduler event. The eLabFTW PATCH contract is target-based, so one
API call is issued per provided field.

# Keyword arguments
- `title::String` — New event title. Sent as a `target = "title"` PATCH; this
  target is accepted by the server but is **not listed in the published OpenAPI
  spec**, so it may change in a future eLabFTW release.
- `start::String`, `end_::String` — Reschedule the slot. Both must be provided
  together (the API requires it); format `"YYYY-MM-DD HH:MM:SS"`.
- `experiment::Int` — Bind the booking to an experiment ID.
- `item_link::Int` — Bind the booking to an item (linked resource) ID.
- `item::Int` — Move this booking to another bookable resource (`target = "item"`).
  Affects only this occurrence: a recurring occurrence is **detached from its
  recurrence** when its resource changes.

To change every occurrence of a recurring booking at once, use
[`update_event_recurrences`](@ref). To approve or reject a pending booking, use
[`decide_event_approval`](@ref).

# Example
```julia
update_event(42; title="Rescheduled session")
update_event(42; start="2026-03-02 09:00:00", end_="2026-03-02 11:00:00")
update_event(42; experiment=17)
```

# Throws
- `ArgumentError` — only one of `start` / `end_` was provided (they must be paired).
"""
function update_event(id::Int;
    title::Union{String, Nothing}=nothing,
    start::Union{AbstractString, DateTime, Nothing}=nothing,
    end_::Union{AbstractString, DateTime, Nothing}=nothing,
    experiment::Union{Int, Nothing}=nothing,
    item_link::Union{Int, Nothing}=nothing,
    item::Union{Int, Nothing}=nothing,
)
    _check_enabled()
    if isnothing(start) != isnothing(end_)
        throw(ArgumentError("update_event: start and end_ must be provided together"))
    end
    url = "$(_elabftw_config.url)/api/v2/event/$id"
    if !isnothing(title)
        _elabftw_patch(url, Dict{String, Any}("target" => "title", "content" => title))
    end
    if !isnothing(start)
        _elabftw_patch(url, Dict{String, Any}(
            "target" => "datetime",
            "start" => _elab_datetime(start),
            "end" => _elab_datetime(end_)))
    end
    if !isnothing(experiment)
        _elabftw_patch(url, Dict{String, Any}("target" => "experiment", "id" => experiment))
    end
    if !isnothing(item_link)
        _elabftw_patch(url, Dict{String, Any}("target" => "item_link", "id" => item_link))
    end
    if !isnothing(item)
        _elabftw_patch(url, Dict{String, Any}("target" => "item", "id" => item))
    end
    return nothing
end

"""
    delete_event(id::Int)

Delete a scheduler event.
"""
function delete_event(id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/event/$id"
    _elabftw_delete(url)
    return nothing
end

"""
    list_event_recurrences(id::Int) -> Vector{Dict}

List every occurrence of the recurring booking that contains event `id`,
ordered by `recurrence_index`. `id` may be any occurrence (an event ID, not the
recurrence UUID).
"""
function list_event_recurrences(id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/event/$id/recurrences"
    response = _elabftw_request(url)
    return JSON.parse(String(response.body))
end

"""
    update_event_recurrences(id::Int; title, start, end_, future=false) -> Dict

Modify several occurrences of a recurring booking with one `PATCH
/event/{id}/recurrences`. With `future=false` (default) the whole recurrence is
updated; with `future=true` only occurrence `id` and the later ones.

If `start` and `end_` are given, the request uses `target = "datetime"` (a
`title` may accompany it); otherwise it uses `target = "title"`. Returns the
patched event.

# Example
```julia
update_event_recurrences(42; title="Cryostat (renamed)")
update_event_recurrences(42; start="2026-03-02 10:00:00", end_="2026-03-02 11:00:00", future=true)
```

# Throws
- `ArgumentError` — only one of `start` / `end_` was given, or nothing to change.
"""
function update_event_recurrences(id::Int;
    title::Union{AbstractString, Nothing}=nothing,
    start::Union{AbstractString, DateTime, Nothing}=nothing,
    end_::Union{AbstractString, DateTime, Nothing}=nothing,
    future::Bool=false,
)
    _check_enabled()
    if isnothing(start) != isnothing(end_)
        throw(ArgumentError("update_event_recurrences: start and end_ must be provided together"))
    end
    if isnothing(start) && isnothing(title)
        throw(ArgumentError("update_event_recurrences: provide a title or start and end_"))
    end
    payload = Dict{String, Any}()
    if isnothing(start)
        payload["target"] = "title"
        payload["title"] = String(title)
    else
        payload["target"] = "datetime"
        payload["start"] = _elab_datetime(start)
        payload["end"] = _elab_datetime(end_)
        isnothing(title) || (payload["title"] = String(title))
    end
    url = "$(_elabftw_config.url)/api/v2/event/$id/recurrences"
    future && (url *= "?future=true")
    response = _elabftw_patch(url, payload)
    return JSON.parse(String(response.body))
end

"""
    delete_event_recurrences(id::Int; following=false)

Delete occurrences of a recurring booking (`DELETE /event/{id}/recurrences`).
By default the complete recurrence is deleted; with `following=true` only
occurrence `id` and all later ones (sent as the API's `recursive=true`).
"""
function delete_event_recurrences(id::Int; following::Bool=false)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/event/$id/recurrences"
    following && (url *= "?recursive=true")
    _elabftw_delete(url)
    return nothing
end

"""
    decide_event_approval(id::Int, decision::Symbol; comment=nothing)

Approve or reject a pending booking. `decision` is `:approved` or `:rejected`;
`comment` is an optional reason. Only the designated approvers of the booking
may decide (the server answers with a permission error otherwise). See the
`canapprove` and `approval_status` fields of [`get_event`](@ref).

# Example
```julia
decide_event_approval(42, :approved)
decide_event_approval(43, :rejected; comment="Instrument under maintenance")
```

# Throws
- `ArgumentError` — `decision` is not `:approved` or `:rejected`.
"""
function decide_event_approval(id::Int, decision::Symbol;
    comment::Union{AbstractString, Nothing}=nothing,
)
    decision in (:approved, :rejected) ||
        throw(ArgumentError("decide_event_approval: decision must be :approved or :rejected, got :$decision"))
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/event/$id"
    payload = Dict{String, Any}(
        "action" => "update", "target" => "approval", "decision" => String(decision))
    isnothing(comment) || (payload["comment"] = String(comment))
    _elabftw_patch(url, payload)
    return nothing
end
