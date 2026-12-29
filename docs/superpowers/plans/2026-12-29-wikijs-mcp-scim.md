# Wiki.js MCP Enablement Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Enable Wiki.js MCP publicly with OAuth for all wiki users using default tool groups, while leaving SCIM disabled.

**Architecture:** Three Wiki.js runtime settings changes via the signed-in admin API (API on, MCP on, `use:mcp` on `wiki-users`), a Caddy matcher update deployed through the GitOps updater, and external end-to-end verification.

**Tech Stack:** Wiki.js 3.13.0 admin REST API, PostgreSQL 18 runtime settings, Caddy 2.11.9, Pocket ID OIDC (for test login), Podman quadlets/systemd updater.

**Spec:** `docs/superpowers/specs/2026-12-29-wikijs-mcp-scim-design.md`

## Global Constraints

- Trusted allowlist verbatim: `private_ranges 10.8.0.0/24 fd10:8::/64 92.209.236.202/32 2a02:8070:188:ebc0:acd0:399e:a74:31a8/128`.
- Never touch `/etc/wiki/`, `/etc/pocket-id/`, secrets, images, or quadlets; no SCIM provider/key; no Caddy changes outside `Caddy/sites/wiki.conf`.
- MCP settings: `allowAnonymous: false`; `assets`, `dataRooms`, `destructive` remain off; other default groups remain on.
- No secrets in Git; runtime API changes are host state, not committed files.
- Updater script is not self-updating; only its managed `wiki.conf` changes.
- Clean up any test OAuth clients/grants/tokens and temporary users before finishing.

## Review Focus

1. **Public browser login breaks because Caddy accidentally blocks a public SPA route** — `/api/system/flags` GET must stay reachable externally while admin `/api/system/*` is blocked. Pinned by external GET 200 / admin endpoint 403 probes.
2. **API enablement exposes admin system endpoints externally** — `/_api/system/*` external requests must be 403 except GET `/flags`; `/_mcp*` and `/_api/oauth*` must be reachable and `/api/oauth/authorize` must return 401 unauthenticated, not 403. Pinned by external probes.
3. **MCP remains unusable despite enabled flags** — OAuth flow and PAT flow must both complete against `/_mcp` and list default tools without `assets`/`dataRooms`/`destructive`. Pinned by MCP e2e.
4. **Normal wiki users still lack MCP access** — `wiki-users` must hold `use:mcp` with its page rules preserved; a real `wiki-users` OIDC login must see it and call MCP. Pinned by temp-user e2e.
5. **SCIM accidentally enabled or exposed** — Wiki.js SCIM config stays `isEnabled: false`, `/_scim*` remains 403 externally, no Pocket ID provider created. Pinned by SCIM probes.

---

### Task 1: Apply Wiki.js runtime MCP settings and `wiki-users` permission

**Files:**
- Host runtime state only (Wiki.js DB); no repo files.

**Interfaces:**
- Consumes: admin OIDC login helper `/tmp/opencode/wikijs_mcp_check.py` (`login_oidc`, `jreq`), Wiki.js admin API on loopback.
- Produces: `api.isEnabled=true`, `mcp.isEnabled=true` (defaults), `wiki-users.permissions=["use:mcp"]`; baseline snapshot for rollback.

- [ ] **Step 1: Snapshot current state**

Save `GET /_api/system/api`, `GET /_api/system/mcp`, `GET /_api/system/scim`, and `GET /_api/groups` (find `wiki-users` + rules) to `/tmp/opencode/mcp-enable-baseline.json`; assert `api.isEnabled=false`, `mcp.isEnabled=false`, `allowAnonymous=false`, `scim.isEnabled=false`, `wiki-users.permissions=[]`.

- [ ] **Step 2: Enable API and MCP**

Using the admin session:
- `PUT /_api/system/api` body `{"isEnabled": true}` → 200 `isEnabled: true`.
- `PUT /_api/system/mcp` body `{"isEnabled": true}` → 200.
- Assert `GET /_api/system/mcp` → `isEnabled: true`, `allowAnonymous: false`, tools `discover/pages/history/glossary/navigation/comments/suggest/edit=true`, `assets/dataRooms/destructive=false`.
- Assert `GET /_api/system/mcp/status` → `isApiEnabled: true`, `arePersonalTokensAllowed: true`, `isRendererAvailable: true`.
- Assert `GET /_api/system/scim` still `isEnabled: false`.

- [ ] **Step 3: Grant `use:mcp` to `wiki-users`**

`PUT /_api/groups/<wiki-users-id>` body `{"permissions": ["use:mcp"]}` → 200. Assert group response has `permissions: ["use:mcp"]` and identical `rules` to the baseline; `wiki-admins` remains `["manage:system"]`. Do not modify other groups or SCIM settings.

---

### Task 2: Update Caddy matcher and docs, deploy via GitOps

**Files:**
- Modify: `Caddy/sites/wiki.conf`
- Modify: `README.md`, `AGENTS.md`, `TODO.md`

**Interfaces:**
- Consumes: existing `respond @... 403`, trusted allowlist, Caddyfile snippets.
- Produces: public `/_mcp*`, `/_api/oauth*`, `GET /_api/system/flags`; external 403 for admin paths and `/_api/system*` otherwise.

- [ ] **Step 1: Edit `Caddy/sites/wiki.conf`**

Remove `/_api/oauth`, `/_api/oauth/*`, `/_mcp`, `/_mcp/*` from `@admin-outside`. Keep `/_scim`, `/_scim/*` and all other admin entries. Add:

```caddyfile
    # The API is enabled for MCP; keep system admin endpoints private while
    # leaving the public SPA flag read (GET /_api/system/flags) reachable.
    @system-admin-outside {
        path /_api/system /_api/system/*
        not remote_ip private_ranges 10.8.0.0/24 fd10:8::/64 92.209.236.202/32 2a02:8070:188:ebc0:acd0:399e:a74:31a8/128
        not {
            path /_api/system/flags
            method GET
        }
    }
```

Add `respond @system-admin-outside 403` after `respond @admin-outside 403`. Update comments: MCP/OAuth public, SCIM still private and disabled.

- [ ] **Step 2: Validate Caddy syntax before deployment**

Run `podman exec -i caddy caddy adapt --config /dev/stdin --adapter caddyfile` with a temp Caddyfile containing the standard snippets stubbed plus the new `wiki.altmann.it` block; expect valid JSON exit 0. (Or validate the full config inside a temp container path after copying repo Caddyfile/sites with env stubs.)

- [ ] **Step 3: Update docs**

`README.md`: service table row 59, summary row 70, Wiki.js section intro/steps 8 (MCP enabled publicly with OAuth, default tools, `use:mcp` on `wiki-users`; SCIM intentionally off with short rationale), verification command line ~675 (external `/ _mcp` now 401 unauthenticated with WWW-Authenticate, admin routes still 403, system admin 403, flags 200), security bullet ~825.
`AGENTS.md`: `Caddy/sites/` wiki.conf description; Wiki.js admin restrictions bullet (remove oauth/mcp from blocked list, add system block/SCIM off note).
`TODO.md`: update the MCP/SCIM rollout note to reflect MCP enabled + SCIM skipped (keep history concise).

- [ ] **Step 4: Commit, push, deploy through updater**

`git add Caddy/sites/wiki.conf README.md AGENTS.md TODO.md docs/superpowers/specs/2026-12-29-wikijs-mcp-scim-design.md docs/superpowers/plans/2026-12-29-wikijs-mcp-scim.md && git commit -m "feat(wiki): enable public MCP with OAuth and keep SCIM off" && git push origin main`.
Trigger/wait for `homelab-update.service` to reconcile; verify `/etc/caddy/sites/wiki.conf` (or deployed location) matches repo, `caddy.service` active, `deployed-rev` equals commit, no wiki backup/restart needed.

---

### Task 3: End-to-end verification and cleanup

**Files:**
- Temp scripts under `/tmp/opencode/` only; no repo changes unless fixing a failure.

**Interfaces:**
- Consumes: deployed Caddy config, enabled Wiki.js API/MCP, admin + temporary `wiki-users` OIDC users.
- Produces: verified external OAuth/PAT MCP flows and clean state.

- [ ] **Step 1: External IPv4/IPv6 probes**

From source addresses `91.98.42.83` and `2a01:4f8:c014:c23b::1` (existing adapter pattern) assert:
`/` 200, `/login` 200, `GET /_api/system/flags` 200; `POST /_mcp` no token 401 with `WWW-Authenticate` containing `resource_metadata="https://wiki.altmann.it/.well-known/oauth-protected-resource/_mcp"`; `/_admin`, `/_api/groups`, `/_api/system/mcp`, `/_api/system/scim`, `/_api/system/info`, `/_terminal`, `/_scim`, `PUT /_api/system/flags` 403; `/.well-known/oauth-authorization-server` and `/.well-known/oauth-protected-resource/_mcp` 200; `/_api/oauth/authorize` unauthenticated 401.

- [ ] **Step 2: OAuth 2.1 e2e + PAT e2e**

As admin: POST `/_oauth/register` (redirect URI e.g. `https://example.invalid/callback`), create PKCE verifier/challenge, `GET /_oauth/authorize`, approve via `POST /_api/oauth/authorize` with session, exchange code at `/_oauth/token`; assert access token works on `POST /_mcp` (`initialize`, `tools/list`, `tools/call` a read tool), lists default tools without `assets`/`dataRooms`/`destructive`, and is refused (403) on `/_api/users/whoami`. Create an admin PAT with `mcp:read` + `pages:read` via profile API; assert `/_mcp` works and `allowAnonymous` refusal holds. Delete test PAT; delete test OAuth client via `DELETE /_api/system/mcp/clients/<id>`.

- [ ] **Step 3: `wiki-users` e2e**

Create temp Pocket ID user in `wiki-users` (using existing admin-API pattern/helper), OIDC login to wiki, assert `whoami.permissions` includes `use:mcp` and group rules preserved; create a temp PAT and call `/_mcp` `tools/list` successfully. Clean up test PAT and temp user in Wiki.js and Pocket ID; verify only `mark@altmann.it` + guest remain in Wiki.js and no test provider/grants remain.

- [ ] **Step 4: SCIM still off + health**

Assert `GET /_api/system/scim` `isEnabled: false`; loopback `/_scim/v2/ServiceProviderConfig` 404; external `/_scim` 403; Pocket ID `GET /api/admin/clients/<wiki-id>/scim-service-provider` 404; no SCIM provider created. Verify `wiki`, `wiki-db`, `caddy`, `pocket-id` active, wiki `/_live`/`/_ready` 200, timer active, `git status` clean, `deployed-rev` matches `main`.
