# Wiki.js MCP Enablement and SCIM Decision — Design Spec

**Date:** 2026-12-29
**Status:** Approved choices from user: SCIM **A (skip)**, MCP **public OAuth**, **all users**, **default tool groups**.

## Intent

Enable Wiki.js 3.13.0's built-in MCP server at `https://wiki.altmann.it/_mcp` for
all wiki users through OAuth 2.1 and personal access tokens, without enabling SCIM
provisioning from Pocket ID.

## Decisions

- **SCIM: skip (Option A).** Leave Wiki.js SCIM disabled and configure no Pocket ID
  SCIM provider. Pocket ID v3.5.0 only acts as a SCIM client (it has no SCIM server
  endpoint); its SCIM feature is already enabled in Pocket ID but the `wiki` client
  has no provider. Wiring it would require a `manage:system` system API key, manual
  `externalId` seeding for `mark@altmann.it`, `skipGroups: true` and `emailSource:
  emails`, because Pocket ID full-reconciles/deletes unmatched resources, matches
  only by `externalId`, sends usernames while Wiki.js uses emails as `userName`, and
  Wiki.js refuses SCIM writes to `manage:system` users/groups and built-in groups.
  OIDC already provisions users on first login and maps groups (`mapGroups: true`,
  `unassignMissingGroups: true`). SCIM remains off and blocked at Caddy externally.
- **MCP exposure: public OAuth 2.1.** Remove `/_mcp*` and `/_api/oauth*` from Caddy's
  trusted-network-only admin matcher. `/_admin`, admin API prefixes, `/_terminal*`,
  `/_scim*` stay restricted. Since enabling the Wiki.js API makes system API keys
  usable, add a new external block for `/_api/system*` except public
  `GET /_api/system/flags`.
- **MCP access: all wiki users.** Grant `wiki-users` the global `use:mcp` permission
  (existing page rules preserved). `wiki-admins` already passes via `manage:system`.
- **MCP settings: defaults.** `mcp.isEnabled: true`, `allowAnonymous: false`; default
  tool groups unchanged: `discover`, `pages`, `history`, `glossary`, `navigation`,
  `comments`, `suggest`, `edit` on; `assets`, `dataRooms`, `destructive` off.
  `api.isEnabled: true` (required for personal access tokens and MCP/OAuth). Renderer
  is already available and personal tokens are already allowed.

## Runtime state changes (host Wiki.js, not Git)

Applied through the signed-in admin API against Wiki.js:

- `PUT /_api/system/api` `{"isEnabled": true}`
- `PUT /_api/system/mcp` `{"isEnabled": true}`
- `PUT /_api/groups/<wiki-users-id>` `{"permissions": ["use:mcp"]}`

No new secrets, Pocket ID changes, containers or images. No SCIM endpoint or key is
created.

## Repository changes

- `Caddy/sites/wiki.conf`: remove `/_api/oauth`, `/_api/oauth/*`, `/_mcp`, `/_mcp/*`
  from `@admin-outside`; keep `/_scim*` blocked; add `@system-admin-outside`:
  `/_api/system` and `/_api/system/*` outside the trusted allowlist, except
  `GET /_api/system/flags` (public SPA flag read), answered with `403`.
- `README.md`, `AGENTS.md`, `TODO.md`: document MCP enabled with public OAuth,
  `use:mcp` for `wiki-users`, SCIM intentionally disabled and why, updated Caddy
  restrictions and verification probes.

## Verification

- External IPv4 and IPv6: `/`, `/login`, `GET /_api/system/flags` → 200;
  `/_admin`, `/_api/groups`, `/_api/system/mcp`, `/_api/system/scim`,
  `/_api/system/info`, `/_terminal`, `/_scim`, `PUT /_api/system/flags` → 403.
- External unauthenticated `/_mcp` → 401 with `WWW-Authenticate` naming
  `/.well-known/oauth-protected-resource/_mcp`; OAuth discovery/metadata → 200;
  `/_api/oauth/authorize` without session → 401 (not 403).
- OAuth 2.1 end-to-end (registration, PKCE authorize, consent, token exchange,
  `POST /_mcp` initialize/tools/list/read tool call); OAuth token refused by `/_api`.
- Personal access token end-to-end on `/_mcp`; admin and a temporary `wiki-users`
  user both hold `use:mcp`; anonymous tool calls refused; enabled tool list excludes
  `assets`, `dataRooms` and `destructive`; `allowAnonymous` false.
- SCIM still disabled (`GET /_api/system/scim` `isEnabled: false`; loopback
  `/_scim/v2/ServiceProviderConfig` 404; no Pocket ID SCIM provider).
- Clean up test OAuth clients/grants/tokens and temporary user; all services healthy;
  `deployed-rev` matches `main`; updater timer active.
