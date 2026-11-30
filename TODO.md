# TODO

Checklist derived from a gap analysis against the official eLabFTW v2
OpenAPI spec (`elabftw/apidoc/v2/openapi.yaml`) and the reference Python
client (`elabftw/elabapi-python`).

## Existing backlog

- [ ] Review codecov report and fill test coverage gaps
- [ ] Register package in Julia General registry
- [ ] Proxy project docs through garrek.org Worker (optional)

## Smaller feature gaps (worth picking up opportunistically)

- [ ] `create_export`: keywords for the QR parameters `withTitle`, `size`
      and `titleFontSize` (6.1.0); only the `qrsvg` format is wired up

## Admin surface (defer until needed)

- [ ] **Users** — `/users`, `/users/{id}` (PATCH actions: `archive`, `validate`,
      `add`/`unreference` to team, `disable2fa`, `updatepassword`, `patchuser2team`)
- [ ] **Teams** — `/teams`, `/teams/{id}` (sysadmin-only create; PATCH with
      `action=sendonboardingemails`)
- [ ] **Teamgroups** — `/teams/{id}/teamgroups` with membership PATCH
- [ ] **API keys** — `/apikeys` list/create/delete (create returns cleartext key
      in `Location` header)
- [ ] **Notifications** — `/users/{id}/notifications` with `is_ack` toggle
- [ ] **Todolist** — `/todolist` personal task CRUD
- [ ] **Unfinished steps** — `GET /unfinished_steps?scope=user|team` dashboard
- [ ] **Config** — `GET/PATCH/DELETE /config` (sysadmin instance config)
- [ ] **IdPs + IdPs sources** — `/idps`, `/idps_sources` SAML management
- [ ] **Reports** — `GET /reports?format=csv|json&scope=...`
- [ ] **DSpace** — `/dspace` submission integration
- [ ] **RORs** — `/instance/rors`, `/teams/{id}/rors`, `/users/{id}/rors`
      (new in eLabFTW 6.0; list/associate/remove Research Organization Registry
      IDs; sysadmin/admin-level, so deferred with the other admin surface)
- [ ] **User uploads** — `GET /users/{id}/uploads` per-user attachment listing
- [ ] **Audit logs** — `GET /audit_logs` (new in 6.1.0; sysadmin only)
- [ ] **Webhooks** — `/instance/webhooks` (sysadmin), `/teams/{id}/webhooks`
      (admin), `/users/{id}/webhooks` (personal); new in 6.1.0, need an
      external HTTPS receiver

## Bugs & known issues

- [ ] Check `link_compound` / `list_compound_links` against a live server:
      they call `/{entity_type}/{id}/compounds`, but the 6.0.5 and 6.1.0
      specs name the path `/compounds_links`. The mock mirrors the client.

## Docs & infra

_All items shipped. See the "When each error fires" table in `docs/src/reference/errors.md` for the consolidated throws reference._
