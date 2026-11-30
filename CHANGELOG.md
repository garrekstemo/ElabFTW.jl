# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- The monthly upstream API check now compares against the highest eLabFTW
  release by version number. It used `releases/latest`, which returned the
  5.6.15 backport published after 6.0.5 and filed a false "spec changed"
  issue (#47).

### Changed

- CI: cancel superseded runs on a PR, and time out test jobs after 30 min.
- Catch network errors as `HTTP.ConnectError` / `HTTP.TimeoutError`
  instead of the `HTTP.Exceptions.*` names that HTTP.jl 2 deprecates (both
  forms work on HTTP.jl 1).
- Docs environment pins `Documenter = "1"`.

## [0.3.3] - 2026-10-05

### Added

- `template` keyword on `log_to_elab`, for teams that only allow creating
  experiments from a template. The first run copies the template, then sets
  `body` and `category` (which the server ignores when copying). `metadata`
  values under `extra_fields` fill in the template's fields; other top-level
  keys, which the server drops when copying, are added with a follow-up
  update.

## [0.3.2] - 2026-10-05

### Fixed

- `finish_step` / `finish_item_step` sent `{"finished": true}`, which the
  server rejects with a 400 ("Incorrect parameter for steps"). They now send
  `action: finish`. The server action is a toggle: calling it on a finished
  step reopens it.
- `download_experiment_upload` / `download_item_upload` saved the upload's
  JSON metadata instead of the file. The server ignores the `Accept` header;
  they now request `?format=binary`.
- The mock server now matches the real server for both behaviors, and step
  `finished` values are `0`/`1` integers as the server returns them.
- `test/test_live.jl` checks links by `entityid`, and reads an optional
  `ELABFTW_TEMPLATE_ID` for teams that require templates to create experiments.

## [0.3.1] - 2026-10-02

Syncs the client to eLabFTW API v2 6.0.5 (from 5.6.11).

### Added

- `capacity` keyword on `create_storage_unit` and `update_storage_unit`.
  Storage units now also report `capacity` and `occupancy`.
- `destroy_container` wrapping `PATCH .../containers/{id}` with
  `action: destroy` and a `deletion_reason` / `deletion_comment`. Required
  instead of `delete_container` when a team enables
  `capture_container_deletion_reason`.
- `transfer_experiment_owner` and `transfer_item_owner` wrapping the new
  `updateowner` PATCH action (`userid` and `team`). They return `nothing`, as
  the server sends no record back.

### Changed

- **Breaking (server-side):** eLabFTW 6.0 only transfers ownership of an
  existing entity through the `updateowner` action, which requires an admin
  of the entity's team or a sysadmin. Passing `userid`/`team` to
  `update_experiment`/`update_item` is now rejected with a 400
  (`ClientError`). Use the new `transfer_*_owner` functions.
- Creating a container in a full storage unit (`create_container`) or moving
  one there (`update_container` with `storage_id`) is rejected by the server
  with a 400 (`ClientError`).
- Upstream API snapshot bumped to 6.0.5.

### Fixed

- Unresolved merge-conflict markers that 0.3.0 shipped in the
  `update_container` docstring.

## [0.3.0] - 2026-09-03

Syncs the client to eLabFTW API v2 5.6.11 (from 5.5.12).

### Removed

- **Breaking:** the `default` keyword of `create_category`, `create_status`,
  `update_category`, and `update_status`. eLabFTW 5.6 dropped the `default`
  field from category/status create bodies and `is_default` from the update
  body and response schema. Callers that passed `default` must drop it.

### Added

- `full` keyword (`0`/`1`) on `list_experiments`, `search_experiments`,
  `list_items`, and `search_items`; pass `full=1` to return every column.
- `update_storage_unit(id; name, parent_id)` for renaming and/or reparenting a
  storage unit in place. `rename_storage_unit` gains an optional `parent_id`
  keyword.
- `storage_id` keyword on `update_container` to move a container to a
  different storage unit.
- `post_instance_action(action; kwargs...)` wrapping the new sysadmin
  `POST /instance` endpoint (`allowuntrusted`, `clearlockedoutdevices`, `test`,
  `email`, `emailbookers`, `emailteam`).
- The new entity PATCH fields `bodyappend` and `metadatamerge`, and the
  `booking_hourly_rate_*` item fields, pass through the existing `kwargs...` of
  `update_experiment` and `update_item`; no dedicated wrappers.

### Changed

- The `cat` keyword on list/search calls now sends `category=` on the wire
  (renamed upstream); the Julia keyword name is unchanged.
- Upstream API snapshot bumped to 5.6.11.
- README installation section no longer claims the package is unregistered.

## [0.2.1] - 2026-07-13

### Changed

- Widened HTTP.jl compat to `1, 2`, so the client now works with HTTP.jl v2 in
  addition to v1. The retry handler catches the top-level `HTTP.StatusError`
  (the identical type in both majors) rather than the v1-only
  `HTTP.ExceptionRequest.StatusError` submodule path that v2 removed. No public
  API changes.

## [0.2.0] - 2026-06-22

### Removed

- **Breaking:** the unused `category_ids` field on `ElabFTWConfig` and the
  corresponding `category_ids` keyword of `configure_elabftw`. The value was
  stored but never read by any code path; callers that passed `category_ids`
  must drop it.

### Added

- `content_type` keyword on entity creation and update (`2` = Markdown,
  `1` = HTML; default `2`), so experiment and item bodies can be submitted as
  HTML. The default preserves the previous Markdown-only behavior, so existing
  callers are unaffected.

### Fixed

- `import_file` now runs through the shared `_run_with_retry` path like every
  other API call: uploads retry on transient 5xx/429 failures and raise the
  same typed `ElabFTWError`s as the rest of the client. The file handle is
  opened inside each retry attempt so a retry re-reads from the start of the
  file.
- Downloaded attachments that arrive without a server-provided filename are now
  cached with a neutral `.bin` extension instead of a misleading `.csv`.

## [0.1.0] - 2026-06-10

First release.

### Added

- Hand-written Julia client for the [eLabFTW](https://www.elabftw.net/) API
  v2: experiments, items (resources), templates, tags, uploads, steps,
  comments, links, compounds, scheduler events, storage units and containers,
  revisions, team categories/statuses, favorite tags, import/export, and
  instance info.
- Typed error hierarchy (`ElabFTWError` with `AuthError`, `PermissionError`,
  `NotFoundError`, `RateLimitError`, `ClientError`, `ServerError`,
  `NetworkError`, `ParseError`, `NotConfiguredError`) plus centralized retry
  with exponential backoff that honors `Retry-After` on 429.
- Provenance logging: `log_to_elab` idempotently creates or updates an
  experiment from an analysis script, tracking the entry via a `.elab_id`
  marker written next to the running script; `tags_from_sample` extracts tags
  from sample metadata.
- Batch operations with dry-run safety: `delete_experiments`,
  `tag_experiments`, `update_experiments`, and their items counterparts.
- Local file cache for downloaded attachments (`download_item_upload`,
  `download_experiment_upload`, `clear_elabftw_cache`, `elabftw_cache_info`).
- Per-entity export in all spec formats (`create_export`, `download_export`).
- Pretty-printers for terminal browsing: `print_experiments`, `print_items`,
  `print_tags`.
- Configuration via `configure_elabftw` or the `ELABFTW_URL` /
  `ELABFTW_API_KEY` environment variables.
- Offline stateful mock-server test suite covering every implemented endpoint
  group, with controlled failure injection for the retry/backoff and
  error-mapping paths, plus an opt-in live-instance test
  (`test/test_live.jl`).
- Documenter docs site (tutorials, how-to guides, full reference), Aqua QA in
  CI, and a monthly CI drift check against the vendored upstream OpenAPI spec
  (`upstream/openapi.yaml`, eLabFTW 5.5.12).

[Unreleased]: https://github.com/garrekstemo/ElabFTW.jl/compare/v0.3.3...HEAD
[0.3.3]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.3.3
[0.3.2]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.3.2
[0.3.1]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.3.1
[0.3.0]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.3.0
[0.2.1]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.2.1
[0.2.0]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.2.0
[0.1.0]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.1.0
