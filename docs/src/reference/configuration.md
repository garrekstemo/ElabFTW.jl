# Configuration

Connection setup, credential management, and connection testing.

```@docs
ElabFTW.ElabFTWConfig
configure_elabftw
elabftw_enabled
disable_elabftw
enable_elabftw
test_connection
```

## Read-only mode

A script that only reads eLabFTW should say so:

```julia
configure_elabftw(
    url = ENV["ELABFTW_URL"],
    api_key = ENV["ELABFTW_API_KEY"],
    readonly = true,
)
```

Every `POST`, `PATCH` and `DELETE` then throws a [`ReadOnlyError`](@ref) before
anything is sent, including calls through [`elabftw_http`](@ref). Setting
`ELABFTW_READONLY=1` in the environment does the same for a whole machine or
job. A read-only API key made in eLabFTW protects against mistakes outside this
package too, so use both where you can.

## Environment variables

| Variable | Meaning |
|---|---|
| `ELABFTW_URL`, `ELABFTW_API_KEY` | Configure the connection when the package loads |
| `ELABFTW_READONLY` | Turn read-only mode on. Any value except `0`, `false`, `no` or `off` counts as on |
