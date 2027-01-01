# Errors and HTTP

All exceptions thrown by ElabFTW.jl inherit from `ElabFTWError`. HTTP-backed
errors further share the `HTTPError` supertype, so callers can pattern-match
at whatever granularity they want:

```julia
try
    get_experiment(id)
catch e
    if e isa NotFoundError
        # create a fresh one
    elseif e isa HTTPError
        # any other HTTP failure
    else
        rethrow()
    end
end
```

## Exception hierarchy

```@docs
ElabFTWError
HTTPError
NotConfiguredError
AuthError
PermissionError
NotFoundError
RateLimitError
ServerError
ClientError
NetworkError
ParseError
ReadOnlyError
ChecksumError
```

## When each error fires

| Situation | Exception |
|---|---|
| `configure_elabftw` never called, or `disable_elabftw()` is active | `NotConfiguredError` |
| API key missing / invalid | `AuthError` |
| API key valid but action not permitted | `PermissionError` |
| Entity doesn't exist or isn't visible | `NotFoundError` |
| Rate limit exceeded (after retries exhausted) | `RateLimitError` (carries `retry_after`) |
| Server 5xx (after retries, for reads) | `ServerError` |
| Other 4xx (e.g. 422 validation error, 400 bad body), or a redirect | `ClientError` |
| Network / DNS / TLS / socket failure, or a timeout | `NetworkError` |
| Malformed response body, unparseable `Location`, unreadable `.elab_id` file | `ParseError` |
| A write while read-only mode is on | `ReadOnlyError` |
| A pulled file differs from the server's copy | `ChecksumError` |
| Bad argument (bad enum, missing required kwarg, wrong Symbol) | `ArgumentError` *(stdlib)* |

Notable non-obvious cases:

- **`sign_experiment` / `sign_item`** with missing or misconfigured signing keys — the server returns HTTP **500**, not 422. Surfaces as `ServerError`.
- **`notif_step` / `notif_item_step`** on a step with no `deadline` — server returns HTTP **500**. Use [`update_step`](@ref) to set a deadline first.
- **`delete_storage_unit`** on a unit with children or containers — `ClientError` (status 422). Empty children/containers first.
- **`create_container`** internally fetches the listing after POST to find the new row ID (the server's `Location` header is unusable for this endpoint). If the listing has no matching row, raises `ParseError`.
- **`create_container` / `update_container`** into a storage unit whose `capacity` is reached — `ClientError` (status 400).
- **`delete_container`** when the owning team has `capture_container_deletion_reason` enabled — `ClientError` (status 400). Use [`destroy_container`](@ref) with a `deletion_reason`.
- **`update_experiment` / `update_item`** with `userid` or `team` — `ClientError` (status 400) on eLabFTW 6.0+. Use [`transfer_experiment_owner`](@ref) / [`transfer_item_owner`](@ref).
- **`transfer_experiment_owner` / `transfer_item_owner`** by anyone other than an admin of the entity's team or a sysadmin — `PermissionError`. A new owner who is not a member of `team` — `ClientError` (status 422).

See per-function `# Throws` sections for argument-validation specifics.

## Retry behavior

What is retried depends on the request:

| Response | `GET` | `POST`, `PATCH`, `DELETE` |
|---|---|---|
| 429 | retried | retried |
| 5xx | retried | not retried |
| Network failure or timeout | not retried | not retried |

After a 5xx the server may already have applied a write. Repeating it could
create a second entry, attach a file twice, or flip a toggle (lock, finish step)
back, so the error is passed on and you decide. A 429 means the request was
turned away, so any request can be repeated.

Retries use exponential backoff. Tune via `configure_elabftw`:

- `max_retries` (default `3`) — maximum retry attempts after the first try.
- `retry_base_delay` (default `0.5` seconds) — base delay; each retry waits
  `base * 2^(attempt-1)` seconds.

For 429 responses with a `Retry-After` header, the server's hint is used
instead of the exponential schedule. If it asks for more than 60 seconds, the
`RateLimitError` is thrown at once instead of waiting. When all retries are exhausted, the
final error is thrown as a typed `ServerError` or `RateLimitError` — the
latter carries the parsed `retry_after` value.

4xx responses other than 429 are **not** retried; they surface as
`AuthError` (401), `PermissionError` (403), `NotFoundError` (404), or
`ClientError` (any other 4xx).

## Low-level HTTP escape hatch

When you need something the typed helpers don't expose — response headers,
pagination metadata — drop down one layer with
`elabftw_http`. It applies the same authentication, retries, read-only mode and
typed errors as the higher-level functions, but returns the raw
`HTTP.Response`.

```@docs
elabftw_http
```
