# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.5.0] - 2027-01-02

Fixes downloads that could delete a folder, and follows a pass over the whole
package for bugs, unintended writes and results that depend on server order or
user preferences. Minor version bump because of the changes listed first.

### Changed (may need action)

- Batch functions (`delete_experiments`, `tag_items`, ...) search your own
  entries by default. They used to follow the scope set in your eLabFTW
  preferences, so the same call could reach a whole team for one user and not
  for another. Pass `scope=2` for the team or `scope=3` for everything.
- `import_compound` returns the ID of a compound that is already there without
  changing it. It used to overwrite it with PubChem data. Pass
  `overwrite_existing=true` for the old behavior.
- `POST`, `PATCH` and `DELETE` are no longer repeated after a 5xx, because the
  server may already have applied them.
- `configure_elabftw` rejects `http://` URLs of other machines unless
  `allow_http=true`, and rejects an empty API key.
- `update_experiments` and `update_items` reject `new_body` together with
  `append_body`; `append_body` used to be ignored without a word.
- A download that does not match its checksum raises `ChecksumError` (was a
  plain `ErrorException`). Each file returned by `pull_*_files` has a new last
  field, `verified`.

### Added

- Read-only mode: `configure_elabftw(readonly=true)` or `ELABFTW_READONLY=1`
  makes every write throw `ReadOnlyError` before it is sent.
- `lock_experiment` and `lock_item` take `locked=true/false`, and `finish_step`
  and `finish_item_step` take `finished=true/false`, to ask for a state instead
  of a toggle.
- `connect_timeout` and `timeout` settings. A stalled connection used to hang
  forever.

### Fixed

- Saving to a path that is an existing folder deleted the folder with everything
  in it. It is now an `ArgumentError`. In 0.4.0 this happened in
  `pull_experiment_files` and `pull_item_files`, when the destination had a
  folder with the name of a file to download. The development version also had it
  in `download_export`, `download_reaction_preview` and
  `download_storage_unit_hazards`.
- A batch call with a blank `query` or tag (`delete_experiments(query="",
  dry_run=false)`) passed the filter check and matched every entry.
- `download_*_upload` could return the wrong file: the cache told files apart
  only by entry number and file name, so an experiment and an item with the same
  number, or two uploads with the same name, shared one cached file. An
  interrupted download also stayed in the cache as if complete.
- `clear_elabftw_cache` deleted everything in `cache_dir`, including files it
  had not put there.
- `append_body` marked HTML entries as Markdown.
- Batch functions could skip or repeat entries when a search spanned pages.
- `create_compound` could miss an existing compound among more than 100 partial
  matches, and then overwrite it.
- `log_to_elab`: an unreadable `.elab_id` led to a duplicate experiment; two
  scripts in one folder overwrote each other's marker; a failure after creation
  led to a duplicate on the next run; old attachments were deleted before the
  new ones were uploaded; re-runs erased the body when none was passed and the
  template's extra fields when `metadata` was passed; `category` was ignored on
  re-runs.
- `pull_*_files`: an upload name containing `../` could be written outside the
  folder, and which of two same-named files got the prefix depended on the
  server's order.
- Redirected writes were reported as successful.
- A non-JSON answer, such as a login page, raises `ParseError`.
- The API key no longer shows when the configuration is printed.
- A `Retry-After` longer than 60 seconds is reported instead of waited out.

## [0.4.0] - 2026-12-14

Syncs the client to eLabFTW API v2 6.1.1 (from 6.0.5) and adds raw-data
retrieval.

Minor version bump because `create_compound` now throws when a compound with
the same CAS, InChIKey or other unique identifier exists, where it used to
overwrite it. Pass `overwrite_existing=true` to keep the old behavior.

### Added

- `pull_experiment_files` and `pull_item_files`: download an entry's raw data
  files into a project folder, verified against the server's SHA-256, written
  straight to the folder without the download cache, and return the file list,
  the skipped generated files and the measurement extra fields. Nothing else
  from the entry (body, comments, links, personal fields) is returned or saved.
- `is_generated_file` (plots, photos, documents, scripts, `*_spectrum`/`*_fit`/
  `*_plot` exports) and `measurement_fields` (extra fields that look like
  measurement settings, leaving out personal and administrative ones; a `keys`
  list always includes named fields).
- `form_fields(body, keys)`: the values of named rows of a request form held as
  tables in an entry body (row layout `label | key | value | notes`, or
  sideways tables with `metadata_key` and entry rows); `pull_experiment_files`
  takes `form_keys` and returns them as `form`.
- New dependency: the `SHA` standard library.
- The 6.1.1 spec only changes `GET /instance/rors` (new `scope=all` query
  parameter, `team_ror` response items, 403 response). The client does not wrap
  the RORs endpoints, so no code changes; the endpoint is noted in `TODO.md`.
- Reactions: `list_reactions`, `get_reaction`, `create_reaction`,
  `update_reaction`, `delete_reaction`, `calculate_reaction` and
  `download_reaction_preview` for experiments, items and their templates.
  `update_reaction` sends the `version` the server requires for an update,
  reading it first when you don't pass one. `list_reactions(...; history_of=id)`
  reads revision snapshots. `reaction_component` builds a component and checks
  its role against `REACTION_ROLES`. New how-to: "Reactions and
  Stoichiometry".
- Reaction and compound search: `list_*` / `search_*` for experiments and
  items accept `compound`, `reaction_q`, `reaction_structure`,
  `reaction_structure_type`, `reaction_exact`, `reaction_role`,
  `reaction_compound`, `reaction_item` and `reaction_key`, plus
  `extra_fields` (up to 20 custom-field names, returned as
  `extra_fields_values`).
- Step and upload groups: `list_/get_/create_/rename_/delete_step_group`,
  `reorder_step_groups`, `reorder_steps`, and the `upload` equivalents
  ending in `reorder_uploads`. `reorder_steps` / `reorder_uploads` move
  entries between the Default group and named groups.
- `group_id` keyword on `add_step` / `add_item_step`, `update_step` /
  `update_item_step` (`group_id=:default` moves a step back to the Default
  group) and `upload_to_experiment` / `upload_to_item`.
- GHS hazard statements on compounds: `list_ghs_statements`,
  `list_compound_ghs_statements`, `get_compound_ghs_statement`,
  `add_compound_ghs_statement`, `remove_compound_ghs_statement`. The
  `create_compound` / `update_compound` docs cover `ghs_signal_word`,
  `ghs_statements` and the new permission fields.
- Recurring bookings: `create_event(...; recurrence)`,
  `list_event_recurrences`, `update_event_recurrences`,
  `delete_event_recurrences`.
- Booking approvals and filters: `decide_event_approval`,
  `list_item_events`, `update_event(...; item)` (detaches an occurrence
  from its series), and `approval_status`, `userid`, `approver`, `start`,
  `end_` filters on `list_events`.
- `create_upload_from_string`, `download_storage_unit_hazards` (hazards
  sheet PDF), `update_entries_from_template` (pushes a template's changes to
  entries made from it), `color_fg` on `create_category` /
  `update_category`, a `type` filter on `search_extra_fields_keys`, and the
  `"qrsvg"` export format.
- `create_compound` refuses to overwrite an existing compound. Compounds
  are shared across the instance, and when a unique identifier (CAS number,
  InChIKey, PubChem CID, ...) matches an existing compound you can edit,
  eLabFTW 6.1 does not create a new one. It returns the existing compound
  and overwrites it: the name, molecular weight reset to 0, and hazard
  flags cleared. `create_compound` now searches for each identifier first
  and throws an `ArgumentError` naming the match. `overwrite_existing=true`
  opts out of the check, and a warning is logged if the server still
  reports an existing compound.
- `list_compounds(; q)` text search over names and identifiers.
- Reaction components get `planned_basis` / `actual_basis` filled in from
  their unit when left out. The server assumes `mass` otherwise and rejects
  e.g. a solvent given in `mL`.

### Fixed

- `update_compound` sent hazard flags (`is_toxic=1`, ...) as numbers. The
  server only treats the string `"on"` as set on PATCH, so every flag sent
  this way was silently stored as 0, which cleared any flag you meant to
  set. Flags are now sent as `"on"` / `"off"`, and `true` / `false` work
  too. Found on a live eLabFTW 6.1.0 server.
- `link_compound` / `list_compound_links` used `/{entity_type}/{id}/compounds`,
  which the server rejects; they now use `/compounds_links` as the spec says.
  Found by a live test on eLabFTW 6.1.0.
- The monthly upstream API check now compares against the highest eLabFTW
  release by version number. It used `releases/latest`, which returned the
  5.6.15 backport published after 6.0.5 and filed a false "spec changed"
  issue (#47).

### Changed

- Upstream API snapshot bumped to 6.1.0. Where the snapshot and the server
  disagree, the client follows the server: `create_upload_from_string` sends
  `action=createfromstring` (the spec says `create_from_string`).
- The test mock server takes per-feature route hooks from `test/mock_*.jl`
  files, and `Pkg.test(test_args=["reactions"])` runs only the named
  6.1.0 test files.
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

[0.5.0]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.5.0
[0.4.0]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.4.0
[0.3.3]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.3.3
[0.3.2]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.3.2
[0.3.1]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.3.1
[0.3.0]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.3.0
[0.2.1]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.2.1
[0.2.0]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.2.0
[0.1.0]: https://github.com/garrekstemo/ElabFTW.jl/releases/tag/v0.1.0
