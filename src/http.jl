# Internal HTTP helpers for eLabFTW API v2.
#
# Handles authentication headers, typed errors, read-only mode, and
# retry-with-backoff for transient failures (429, and 5xx on reads). Each public
# module (experiments.jl, items.jl, etc.) calls into the `_elabftw_*` helpers,
# never HTTP.jl directly.

function _check_enabled()
    elabftw_enabled() || throw(NotConfiguredError())
end

# Canonical datetime format the eLabFTW API accepts on booking events, step
# deadlines, etc. Accept either a pre-formatted string or a `DateTime` and
# return the wire format.
_elab_datetime(s::AbstractString) = String(s)
_elab_datetime(dt::DateTime) = Dates.format(dt, dateformat"yyyy-mm-dd HH:MM:SS")

# Entity types whose subresources the API serves. Checked client-side so that a
# typo such as `:experiment` fails before any request is sent.
const _ENTITY_TYPES = (:experiments, :items, :experiments_templates, :items_types)

function _etype(entity_type::Symbol)
    entity_type in _ENTITY_TYPES || throw(ArgumentError(
        "entity_type must be one of $(join(repr.(_ENTITY_TYPES), ", ")); got $(repr(entity_type))"))
    return String(entity_type)
end

# Parse a JSON response body. Anything else (an HTML login or proxy page, an
# empty body) is a ParseError, so callers only ever see ElabFTWError types.
function _json(response)
    body = _body_text(response)
    try
        return JSON.parse(body)
    catch e
        e isa InterruptException && rethrow()
        throw(ParseError("expected JSON, got " *
            (isempty(body) ? "an empty body" : repr(first(body, 80)))))
    end
end

function _parse_id_from_response(response)::Int
    location = HTTP.header(response, "Location", "")
    if isempty(location)
        body = _json(response)
        id = body isa AbstractDict ? get(body, "id", nothing) : nothing
        parsed = id isa Integer ? Int(id) : id isa AbstractString ? tryparse(Int, id) : nothing
        isnothing(parsed) &&
            throw(ParseError("no ID in response (no Location header or body id)"))
        return parsed
    end
    m = match(r"/(\d+)/?(?:[?#].*)?$", location)
    isnothing(m) && throw(ParseError("could not parse ID from Location: $location"))
    return parse(Int, m.captures[1])
end

function _parse_retry_after(response)
    raw = HTTP.header(response, "Retry-After", "")
    isempty(raw) && return nothing
    return tryparse(Int, String(raw))
end

function _auth_headers(; content_type::Union{String, Nothing}=nothing,
                        accept::String="application/json")
    headers = Pair{String, String}[
        "Authorization" => _elabftw_config.api_key,
        "Accept" => accept,
    ]
    isnothing(content_type) || push!(headers, "Content-Type" => content_type)
    return headers
end

# Longest `Retry-After` we wait out. A server asking for more gets a
# RateLimitError instead of a script that sleeps for hours.
const _MAX_RETRY_AFTER = 60

# Read-only mode is enforced here, in the one function every request goes
# through, so no wrapper (or `elabftw_http`) can bypass it.
function _check_writable(method::String, url::String)
    method == "GET" || !_elabftw_config.readonly || throw(ReadOnlyError(method, url))
    return nothing
end

# Core request runner. `do_request` is a zero-arg closure that performs the
# HTTP call and returns the response (or throws an HTTP.StatusError).
#
# What is retried depends on the method. After a 5xx the server may already
# have applied the request, so repeating a write can create a second entry,
# attach a file twice or flip a toggle (lock, finish step) back. Only GETs are
# repeated after a 5xx. A 429 means the request was turned away, so any method
# can be repeated.
function _run_with_retry(do_request, method::String, url::String)
    _check_writable(method, url)
    max_retries = _elabftw_config.max_retries
    base = _elabftw_config.retry_base_delay
    attempt = 0

    while true
        attempt += 1
        response = try
            do_request()
        catch e
            if e isa HTTP.StatusError
                e.response
            elseif e isa HTTP.HTTPError || e isa Base.IOError || e isa EOFError
                throw(_network_error(e, method))
            else
                rethrow()
            end
        end
        status = Int(response.status)
        status < 300 && return response
        # Redirects are never followed (that could send the API key to another
        # host), and HTTP.jl does not always throw for them. Without this, a
        # redirected write would look like a success.
        if status < 400
            throw(ClientError(status, url, "unexpected redirect to " *
                "$(HTTP.header(response, "Location", "(no Location)")); check the configured URL"))
        end
        retryable = status == 429 || (status >= 500 && method == "GET")
        if retryable && attempt <= max_retries
            delay = _retry_delay(base, attempt, response, status)
            if delay <= max(_MAX_RETRY_AFTER, base * 2.0^(attempt - 1))
                sleep(delay)
                continue
            end
        end
        status == 429 && throw(RateLimitError(url, _parse_retry_after(response)))
        throw(_http_error(status, url, _safe_body(response)))
    end
end

function _network_error(e, method::String)
    # HTTP 1.x wraps the cause in a RequestError whose text dumps the request.
    inner = hasproperty(e, :error) && e.error isa Exception ? e.error : e
    msg = sprint(showerror, inner)
    key = _elabftw_config.api_key
    isnothing(key) || isempty(key) || (msg = replace(msg, key => "***"))
    method == "GET" || e isa HTTP.ConnectError ||
        (msg *= " (the $method may still have been applied; check eLabFTW before repeating it)")
    return NetworkError(msg, inner)
end

function _retry_delay(base::Real, attempt::Integer, response, status::Integer)
    if Int(status) == 429
        ra = _parse_retry_after(response)
        isnothing(ra) || return max(0.0, Float64(ra))
    end
    return base * 2.0^(Int(attempt) - 1)
end

# Copies, because `String(bytes)` would empty the response's own buffer.
_body_text(response) =
    response.body isa AbstractString ? String(response.body) : String(copy(response.body))

function _safe_body(response)
    try
        return _body_text(response)
    catch
        return ""
    end
end

# We disable HTTP.jl's built-in retry (`retry=false`) so our own
# `_run_with_retry` is the only thing in control. Same for redirect
# handling (`redirect=false`) to avoid silent host changes.
#
# Without timeouts a stalled connection would hang a script forever. HTTP 2
# times out on inactivity; HTTP 1 only has `readtimeout`.
function _http_opts()
    c, t = _elabftw_config.connect_timeout, _elabftw_config.timeout
    timeouts = @static if pkgversion(HTTP) >= v"2"
        (connect_timeout=c, response_header_timeout=t, read_idle_timeout=t)
    else
        (connect_timeout=ceil(Int, c), readtimeout=ceil(Int, t))
    end
    return (; retry=false, redirect=false, timeouts...)
end

function _elabftw_request(url::String; accept::String="application/json")
    headers = _auth_headers(; accept=accept)
    _run_with_retry("GET", url) do
        HTTP.get(url, headers; _http_opts()...)
    end
end

function _elabftw_post(url::String, body_dict::AbstractDict)
    headers = _auth_headers(; content_type="application/json")
    body = JSON.json(body_dict)
    _run_with_retry("POST", url) do
        HTTP.post(url, headers, body; _http_opts()...)
    end
end

function _elabftw_patch(url::String, body_dict::AbstractDict)
    headers = _auth_headers(; content_type="application/json")
    body = JSON.json(body_dict)
    _run_with_retry("PATCH", url) do
        HTTP.patch(url, headers, body; _http_opts()...)
    end
end

function _elabftw_delete(url::String)
    headers = _auth_headers()
    _run_with_retry("DELETE", url) do
        HTTP.delete(url, headers; _http_opts()...)
    end
end

function _elabftw_upload(url::String, filepath::String; comment::String="")
    isfile(filepath) || throw(ParseError("File not found: $filepath"))
    headers = _auth_headers()
    _run_with_retry("POST", url) do
        io = open(filepath)
        try
            form = HTTP.Form(Dict("file" => io, "comment" => comment))
            HTTP.post(url, headers, form; _http_opts()...)
        finally
            close(io)
        end
    end
end

"""
    elabftw_http(method, path; body=nothing, query=nothing) -> HTTP.Response

Escape hatch for callers who need access to response headers (e.g. the
`Location` header on a POST, or pagination metadata). Returns the raw
`HTTP.Response` — callers can read `.headers`, `.status`, and `.body`
themselves.

- `method` is `"GET"`, `"POST"`, `"PATCH"`, or `"DELETE"`.
- `path` is the API path without the base URL — e.g. `"/api/v2/experiments"`.
- `body` is a `Dict` serialized as JSON (POST/PATCH only).
- `query` is a `Dict` or `Vector{Pair}` appended as the query string.

Retries, typed errors and read-only mode apply as in the built-in helpers.

# Example
```julia
resp = elabftw_http("POST", "/api/v2/experiments"; body=Dict("title" => "New"))
new_id = parse(Int, last(split(HTTP.header(resp, "Location"), "/")))
```
"""
function elabftw_http(
    method::AbstractString,
    path::AbstractString;
    body::Union{AbstractDict, Nothing}=nothing,
    query::Union{AbstractDict, Vector, Nothing}=nothing,
)
    _check_enabled()
    url = _elabftw_config.url * _ensure_leading_slash(path)
    isnothing(query) || (url *= "?" * _encode_query(query))
    m = uppercase(String(method))
    if m == "GET"
        return _elabftw_request(url)
    elseif m == "POST"
        return _elabftw_post(url, isnothing(body) ? Dict{String, Any}() : body)
    elseif m == "PATCH"
        return _elabftw_patch(url, isnothing(body) ? Dict{String, Any}() : body)
    elseif m == "DELETE"
        return _elabftw_delete(url)
    else
        throw(ArgumentError("elabftw_http: unsupported method $method"))
    end
end

_ensure_leading_slash(p::AbstractString) = startswith(p, "/") ? String(p) : "/" * String(p)

function _encode_query(q)
    # A Dict has no fixed order; sort it so the same query gives the same URL.
    pairs = q isa AbstractDict ? sort!(collect(q); by=p -> String(first(p))) : q
    return join([HTTP.escapeuri(String(k)) * "=" * HTTP.escapeuri(string(v))
                 for (k, v) in pairs], "&")
end

# Write through a temporary file in the same folder, so an interrupted
# download never leaves a truncated file under the final name.
function _atomic_write(path::AbstractString, bytes)
    isdir(path) && throw(ArgumentError("$path is a folder; give the name of the file to write"))
    dir = dirname(abspath(path))
    mkpath(dir)
    tmp, io = mktemp(dir; cleanup=false)
    try
        write(io, bytes)
        close(io)
        chmod(tmp, 0o644)
        # Not `mv(...; force=true)`: that first deletes whatever is at `path`,
        # even a whole folder.
        Base.Filesystem.rename(tmp, path)
    catch
        close(io)
        rm(tmp; force=true)
        rethrow()
    end
    return path
end

# A server-side file name as a single safe path component: a name holding
# "/" or ".." must not be able to point outside the folder it is saved to.
function _safe_filename(name::AbstractString)
    s = replace(String(name), r"[/\\\x00-\x1f]" => "_")
    return s in ("", ".", "..") ? "_" : s
end
