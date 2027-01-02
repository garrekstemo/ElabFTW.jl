# eLabFTW configuration

"""
    ElabFTWConfig

Global configuration state for the eLabFTW connection.

# Fields
- `url::Union{String, Nothing}` — eLabFTW instance URL (e.g., `"https://lab.elabftw.net"`)
- `api_key::Union{String, Nothing}` — API key for authentication
- `enabled::Bool` — whether the integration is active
- `cache_dir::String` — local directory for caching downloaded files
- `readonly::Bool` — whether every request that could change eLabFTW is refused

The API key is hidden when the configuration is printed.

Typically not constructed directly. Use [`configure_elabftw`](@ref) to set up the connection.
"""
mutable struct ElabFTWConfig
    url::Union{String, Nothing}
    api_key::Union{String, Nothing}
    enabled::Bool
    cache_dir::String
    max_retries::Int
    retry_base_delay::Float64
    readonly::Bool
    connect_timeout::Float64
    timeout::Float64
end

const _elabftw_config = ElabFTWConfig(nothing, nothing, false, "", 3, 0.5, false, 30.0, 300.0)

Base.show(io::IO, c::ElabFTWConfig) =
    print(io, "ElabFTWConfig(url=", repr(c.url), ", api_key=",
          isnothing(c.api_key) ? "nothing" : "***", ", enabled=", c.enabled,
          ", readonly=", c.readonly, ", cache_dir=", repr(c.cache_dir), ")")

_default_cache_dir() = joinpath(homedir(), ".cache", "elabftw")

# ELABFTW_READONLY: any value other than an explicit "no" turns read-only mode
# on, so a typo errs on the safe side.
function _env_readonly()
    v = lowercase(strip(get(ENV, "ELABFTW_READONLY", "")))
    return !(v in ("", "0", "false", "no", "off"))
end

# The API key travels in a header, so plain http is only accepted for this
# machine unless the caller says otherwise.
function _check_url(url::AbstractString, allow_http::Bool)
    u = String(rstrip(strip(url), '/'))
    m = match(r"^(https?)://(\[[^\]]*\]|[^/:?#]+)"i, u)
    isnothing(m) && throw(ArgumentError("configure_elabftw: url must start with https://"))
    # In "http://localhost:80@example.com" the host is example.com
    occursin('@', first(split(u[length(m.captures[1])+4:end], r"[/?#]"))) && throw(ArgumentError(
        "configure_elabftw: url must not contain a user name or password"))
    # Everything after "?" or "#" is no longer part of the path a request goes to
    occursin(r"[?#\s]", u) && throw(ArgumentError(
        "configure_elabftw: url must not contain a query, a fragment or spaces"))
    host = lowercase(m.captures[2])
    isloopback = host == "localhost" || host == "[::1]" || occursin(r"^127(\.\d{1,3}){3}$", host)
    lowercase(m.captures[1]) == "https" || isloopback || allow_http || throw(ArgumentError(
        "configure_elabftw: http:// would send the API key unencrypted. Use https://, or pass " *
        "allow_http=true if you trust the network."))
    return _plain_url(u)
end

# One way to write each address: a marker file made with "https://Lab.example:443" is
# also the one of "https://lab.example". The path keeps its case.
function _plain_url(u::AbstractString)
    u = replace(String(rstrip(u, '/')), r"^https?://[^/]+"i => lowercase)
    return replace(u, r"^(https://[^/]+):443(?=/|$)" => s"\1", r"^(http://[^/]+):80(?=/|$)" => s"\1")
end

"""
    configure_elabftw(; url, api_key, cache_dir, max_retries, retry_base_delay,
                      readonly, connect_timeout, timeout, allow_http)

Configure eLabFTW connection.

# Arguments
- `url::String` — eLabFTW instance URL (e.g., "https://lab.elabftw.net")
- `api_key::String` — API key (get from User Panel → API Keys in eLabFTW)
- `cache_dir::String` — Local cache directory (default: "~/.cache/elabftw")
- `max_retries::Int` — Retries for transient HTTP failures: 429 for every
  request, 5xx for reads only (default: 3)
- `retry_base_delay::Real` — Base delay in seconds for exponential backoff (default: 0.5)
- `readonly::Bool` — Refuse every request that is not a `GET` with a
  [`ReadOnlyError`](@ref), before it is sent. The default comes from the
  `ELABFTW_READONLY` environment variable (off when unset). Use it for scripts
  that only analyze data. [`calculate_reaction`](@ref) is refused too, because
  the API serves it as a `PATCH`.
- `connect_timeout::Real` — Seconds to wait for a connection (default: 30)
- `timeout::Real` — Seconds without an answer before a request fails with a
  [`NetworkError`](@ref) (default: 300). With HTTP.jl 1.x this limits the whole
  request, so raise it for very large files.
- `allow_http::Bool` — Accept an `http://` URL of another machine, which sends
  the API key unencrypted (default: `false`)

# Example
```julia
configure_elabftw(
    url = "https://lab.elabftw.net",
    api_key = ENV["ELABFTW_API_KEY"],
)
```
"""
function configure_elabftw(;
    url::AbstractString,
    api_key::AbstractString,
    cache_dir::AbstractString = _default_cache_dir(),
    max_retries::Int = 3,
    retry_base_delay::Real = 0.5,
    readonly::Bool = _env_readonly(),
    connect_timeout::Real = 30,
    timeout::Real = 300,
    allow_http::Bool = false,
)
    checked_url = _check_url(url, allow_http)
    key = String(strip(api_key))
    isempty(key) && throw(ArgumentError("configure_elabftw: api_key is empty"))
    occursin(key, checked_url) && throw(ArgumentError("configure_elabftw: the url contains the API key"))
    (0 < connect_timeout < Inf && 0 < timeout < Inf) ||
        throw(ArgumentError("configure_elabftw: connect_timeout and timeout must be positive and finite"))
    (0 <= retry_base_delay < Inf && max_retries >= 0) ||
        throw(ArgumentError("configure_elabftw: retry_base_delay and max_retries must not be negative"))

    isempty(cache_dir) && throw(ArgumentError("configure_elabftw: cache_dir is empty"))
    # Absolute, so that a later `cd` cannot point it at another folder. Created
    # before anything is stored: a call that fails must change nothing.
    dir = abspath(cache_dir)
    mkpath(dir)

    _elabftw_config.url = checked_url
    _elabftw_config.api_key = key
    _elabftw_config.cache_dir = dir
    _elabftw_config.max_retries = max_retries
    _elabftw_config.retry_base_delay = Float64(retry_base_delay)
    _elabftw_config.readonly = readonly
    _elabftw_config.connect_timeout = Float64(connect_timeout)
    _elabftw_config.timeout = Float64(timeout)
    _elabftw_config.enabled = true

    @info "eLabFTW configured" url=checked_url cache_dir=dir readonly=readonly
end

"""
    elabftw_enabled() -> Bool

Check if eLabFTW is configured and enabled.
"""
elabftw_enabled() = _elabftw_config.enabled

"""
    disable_elabftw()

Disable eLabFTW integration.
"""
function disable_elabftw()
    _elabftw_config.enabled = false
    @info "eLabFTW disabled"
end

"""
    enable_elabftw()

Re-enable eLabFTW queries after disabling.
"""
function enable_elabftw()
    isnothing(_elabftw_config.url) && throw(NotConfiguredError())
    _elabftw_config.enabled = true
    @info "eLabFTW enabled"
end

"""
    test_connection()

Verify the eLabFTW connection by fetching the current user's profile.
Prints the user's name and email on success.

# Example
```julia
configure_elabftw(url="https://lab.elabftw.net", api_key=ENV["ELABFTW_API_KEY"])
test_connection()
# => "Connected to eLabFTW as Jane Doe (jane@lab.edu)"
```
"""
function test_connection()
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/users/me"
    response = _elabftw_request(url)
    user = _json(response)
    user isa AbstractDict || throw(ParseError("expected a user profile"))
    fullname = get(user, "fullname", "Unknown")
    email = get(user, "email", "")
    println("Connected to eLabFTW as $fullname ($email)")
end
