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
    parsed = try
        JSON.parse(body)
    catch e
        e isa InterruptException && rethrow()
        nothing
    end
    # The API only ever answers with an object or a list.
    parsed isa Union{AbstractDict, AbstractVector} || throw(ParseError(
        "expected a JSON object or list, got " *
        (isempty(body) ? "an empty body" : repr(first(_redact(body), 80)))))
    return parsed
end

_is_id(x) = x isa Int && x > 0

# Check a listing before acting on it: every row must be a record with an
# ID under each of `keys`. (In Julia `true` is an Integer, and would be ID 1.)
function _records(rows, keys::String...=("id",)...)
    rows isa AbstractVector && all(rows) do r
        r isa AbstractDict && all(k -> _is_id(get(r, k, nothing)), keys)
    end || throw(ParseError("expected a list of records with an ID in $(join(keys, ", "))"))
    return rows
end

function _parse_id_from_response(response)::Int
    location = HTTP.header(response, "Location", "")
    # The number in an address outside the API, such as a proxy's "/jobs/42", is no ID
    isempty(location) || occursin(r"^[^?#]*/api/v2/", location) ||
        throw(ParseError("the Location of the answer is not in the eLabFTW API: $(_redact(location))"))
    if isempty(location)
        body = _json(response)
        id = body isa AbstractDict ? get(body, "id", nothing) : nothing
        parsed = _is_id(id) ? id : id isa AbstractString ? tryparse(Int, id) : nothing
        isnothing(parsed) &&
            throw(ParseError("no ID in response (no Location header or body id)"))
        return parsed
    end
    m = match(r"/(\d+)/?(?:[?#].*)?$", location)
    isnothing(m) && throw(ParseError("could not parse ID from Location: $location"))
    id = tryparse(Int, m.captures[1])
    isnothing(id) && throw(ParseError("could not parse ID from Location: $location"))
    return id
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
function _run_with_retry(do_request, method::String, url::String; retry::Bool=true)
    _check_writable(method, url)
    max_retries = retry ? _elabftw_config.max_retries : 0
    base = _elabftw_config.retry_base_delay
    attempt = 0

    while true
        attempt += 1
        response = try
            do_request()
        catch e
            if e isa HTTP.StatusError
                e.response
            elseif e isa HTTP.HTTPError || e isa Base.IOError || e isa EOFError ||
                   (e isa SystemError && !startswith(e.prefix, "opening file"))
                # A connection reset can arrive as a SystemError. The same type
                # also reports an upload file that cannot be read; that one is
                # no network error and is passed on.
                throw(_network_error(e, method))
            else
                rethrow()
            end
        end
        status = Int(response.status)
        if status < 300
            # 202 (accepted): something in between has put the request aside for later
            status == 202 && throw(ParseError(
                "the $method to $url was only queued (status 202); there is no result yet"))
            # A login or maintenance page with status 200 would otherwise pass
            # for a write that went through.
            # The server answers a POST with 201 (created), a Location or a record;
            # nothing at all comes from something in between.
            method == "POST" && status != 201 && isempty(strip(_safe_body(response))) &&
                isempty(HTTP.header(response, "Location", "")) && throw(ParseError(
                "the POST to $url got an empty answer; it may not have been applied"))
            method == "GET" || _is_json_or_empty(response) || throw(ParseError(
                "the $method to $url was answered with something else than JSON, such as a web page; " *
                "it may not have been applied"))
            return response
        end
        # Redirects are never followed (that could send the API key to another
        # host), and HTTP.jl does not always throw for them. Without this, a
        # redirected write would look like a success.
        if status < 400
            throw(ClientError(status, url, "unexpected redirect to " *
                "$(_redact(HTTP.header(response, "Location", "(no Location)"))); check the configured URL"))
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
        throw(_http_error(status, url, _redact(_safe_body(response))))
    end
end

# Servers and proxies may repeat the request, API key included, in a message.
function _redact(text::AbstractString)
    key = _elabftw_config.api_key
    return isnothing(key) || isempty(key) ? String(text) : replace(String(text), key => "***")
end

# An empty answer is normal for some writes. Parsed in full, because an error text
# such as "503 Service Unavailable" starts like a number.
function _is_json_or_empty(response)
    body = _safe_body(response)
    isempty(strip(body)) && return true
    try
        return !(JSON.parse(body) isa Number)
    catch
        return false
    end
end

# A login or maintenance page with status 200, or a part of a file (206), must not
# be saved as the file that was asked for. An attachment may well be a web page
# itself: the server names it in Content-Disposition, and a login page does not.
function _check_download(response)
    Int(response.status) == 200 || throw(ParseError(
        "expected a file, got an answer with status $(response.status); nothing was saved"))
    isempty(HTTP.header(response, "Content-Disposition", "")) || return nothing
    start = first(_safe_body(response), 1000)
    (occursin(r"^\s*text/html"i, HTTP.header(response, "Content-Type", "")) ||
     occursin(r"^\ufeff?\s*<", start) && occursin(r"<(!doctype html|html|head|body|meta|h1)\b"i, start)) &&
        throw(ParseError("expected a file, got a web page; nothing was saved"))
    return nothing
end

# The server names every attachment and every CSV export in Content-Disposition. The
# contents cannot tell them from a plain-text message of a proxy, so this has to.
function _check_named(response)
    _check_download(response)
    occursin("filename", HTTP.header(response, "Content-Disposition", "")) ||
        throw(ParseError("expected a file, got an answer without a file name; nothing was saved"))
    return nothing
end

# First bytes of the formats the server makes. CSV has none.
const _FILE_START = Dict("pdf" => "%PDF", "pdfa" => "%PDF", "qrpdf" => "%PDF", "png" => "\x89PNG",
    "qrpng" => "\x89PNG", "eln" => "PK", "zip" => "PK", "zipa" => "PK", "qrsvg" => "<")

# Whether a file is complete, judged by how its format ends
function _is_whole(format::AbstractString, bytes::AbstractVector{UInt8})
    text = String(copy(bytes[max(1, end - 1023):end]))
    start = get(_FILE_START, format, "")
    start == "%PDF" && return occursin("%%EOF", text)
    start == "\x89PNG" && return endswith(text, "IEND\xaeB`\x82")
    format == "qrsvg" && return endswith(rstrip(text), "</svg>")
    start == "PK" || return true
    # The last record of a zip file has 22 bytes and a comment, whose length it gives
    at = findlast(b"PK\x05\x06", bytes)
    isnothing(at) && return false
    left = length(bytes) - first(at) + 1
    return left >= 22 && left == 22 + bytes[first(at)+20] + 256 * bytes[first(at)+21]
end

# A file the server makes itself is never empty, and only JSON if asked for.
function _check_made_file(response, format::AbstractString)
    if format == "elnhtml"
        # This one is a web page, sent without a file name. A login page lacks the record.
        page = _safe_body(response)
        Int(response.status) == 200 && occursin("application/ld+json", page) && endswith(rstrip(page), r"</html>"i) ||
            throw(ParseError("the answer is not a complete elnhtml file; nothing was saved"))
        return nothing
    end
    format == "csv" ? _check_named(response) : _check_download(response)
    isempty(response.body) && throw(ParseError("expected a $format file, got an empty answer; nothing was saved"))
    format == "json" || !startswith(HTTP.header(response, "Content-Type", ""), "application/json") ||
        throw(ParseError("expected a $format file, got a JSON record; nothing was saved"))
    format == "json" && _json(response)
    start = codeunits(get(_FILE_START, format, ""))
    response.body[1:min(end, length(start))] == start ||
        throw(ParseError("the answer is not a $format file; nothing was saved"))
    _is_whole(format, response.body) ||
        throw(ParseError("the $format file is cut off; nothing was saved"))
    return nothing
end

function _network_error(e, method::String)
    # HTTP 1.x wraps the cause in a RequestError whose text dumps the request.
    inner = hasproperty(e, :error) && e.error isa Exception ? e.error : e
    msg = _redact(sprint(showerror, inner))
    method == "GET" || e isa HTTP.ConnectError ||
        (msg *= " (the $method may still have been applied; check eLabFTW before repeating it)")
    # Printing the error also prints its cause, which may hold the request headers
    shown = sprint(show, inner)
    return NetworkError(msg, _redact(shown) == shown ? inner : ErrorException(_redact(shown)))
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

function _elabftw_post(url::String, body_dict::AbstractDict; retry::Bool=true)
    headers = _auth_headers(; content_type="application/json")
    body = JSON.json(body_dict)
    _run_with_retry("POST", url; retry=retry) do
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
    isnothing(query) || isempty(query) ||
        (url *= (occursin('?', url) ? "&" : "?") * _encode_query(query))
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
function _atomic_write(path::AbstractString, bytes; overwrite::Bool=true)
    isdir(path) && throw(ArgumentError("$path is a folder; give the name of the file to write"))
    isfile(path) && filemode(path) & 0o222 == 0 &&
        throw(ArgumentError("$path is write-protected; not overwritten"))
    dir = dirname(abspath(path))
    mkpath(dir)
    tmp = tempname(dir; cleanup=false)
    try
        write(tmp, bytes) == sizeof(bytes) || error("could not write all of $path; is the disk full?")
        # A file that only its owner may read stays that way
        old = stat(path)
        isfile(old) && chmod(tmp, filemode(old) & 0o777)
        overwrite || return _place_new(tmp, path)
        # Not `mv(...; force=true)`: that first deletes whatever is at `path`,
        # even a whole folder.
        Base.Filesystem.rename(tmp, path)
    catch
        rm(tmp; force=true)
        rethrow()
    end
    return path
end

# Give `tmp` its final name unless that name is taken. A hard link does this in one
# step, so that of two programs writing the same file one gets the error.
function _place_new(tmp::AbstractString, path::AbstractString; link=Base.Filesystem.hardlink)
    taken() = throw(ChecksumError("$path was created during the download; not overwritten"))
    try
        link(tmp, path)
        rm(tmp)
        return path
    catch e
        e isa Base.IOError || rethrow()
        e.code == Base.UV_EEXIST && taken()
    end
    # Some drives (FAT, some network folders) have no hard links. There, an empty
    # file takes the name first, which fails as well if it is taken.
    flags = Base.Filesystem.JL_O_CREAT | Base.Filesystem.JL_O_EXCL | Base.Filesystem.JL_O_WRONLY
    try
        close(Base.Filesystem.open(path, flags, 0o644))
    catch e
        e isa Base.IOError && e.code == Base.UV_EEXIST || rethrow()
        taken()
    end
    try
        Base.Filesystem.rename(tmp, path)
    catch
        rm(path; force=true)
        rethrow()
    end
    return path
end

# A server-side file name as a single safe path component: a name holding
# "/" or ".." must not be able to point outside the folder it is saved to.
# On Windows a name must not hold ":" either ("D:run.csv" is a file on drive D).
function _safe_filename(name::AbstractString; windows::Bool=Sys.iswindows())
    s = replace(String(name), (windows ? r"[/\\\x00-\x1f<>:\"|?*]" : r"[/\\\x00-\x1f]") => "_")
    if windows
        # Windows drops dots and spaces at the end, and "aux.csv" is a device
        s = replace(s, r"[. ]+$" => "")
        occursin(r"^(con|prn|aux|nul|com\d|lpt\d)(\.|$)"i, s) && (s = "_" * s)
    end
    # An attachment must not become the marker that tells log_to_elab where to write
    lowercase(s) == ".elab_id" && return "_elab_id"
    return s in ("", ".", "..") ? "_" : s
end
