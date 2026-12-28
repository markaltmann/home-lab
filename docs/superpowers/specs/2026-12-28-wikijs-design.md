# Wiki.js 3.13.0 Self-Hosted Wiki (`wiki.altmann.it`) — Design Spec

**Date:** 2026-12-28
**Status:** Updated with confirmed decisions — awaiting approval
**Decision:** Deploy **Wiki.js 3.13.0**; keep Outline 1.14.1 as a documented fallback.

## Intent and context

Deploy a self-hosted, multi-user wiki at `https://wiki.altmann.it` as a long-term
Confluence replacement candidate. The wiki runs on the existing arm64 Hetzner host
(`fedora-8gb-fsn1-1`: 4 cores, 7.5 GiB RAM, no swap, ~5.5 GiB free, 57 GiB free disk)
alongside Caddy, Pocket ID, SearXNG, Invidious, Comet, and wg-portal. It must follow
the repository's production patterns: Podman quadlets on `caddynet`, no published
upstream ports, Caddy as the only public edge, digest-pinned images tracked through
`Caddy/quadlets/Containerfile`, host deployment through `deploy/homelab-update.sh`,
Pocket ID OIDC, and off-host backups.

Wiki.js was chosen over Outline for AGPLv3 licensing, a PostgreSQL-only stack (no
Redis), free Pocket ID OIDC with group mapping, a free Confluence importer, and
safer-by-default MCP controls. Its risks are accepted explicitly: young and
fast-moving 3.x codebase, Puppeteer/Chromium memory overhead, and irreversible
startup schema migrations.

## Goals

- Provide multi-user wiki pages with nested hierarchy, Markdown/Visual/AsciiDoc
  editors, real-time collaboration, comments, approvals, version history, search,
  attachments, tags, templates, backlinks, and an API/webhooks.
- Authenticate users through Pocket ID OIDC and map Pocket ID groups to Wiki.js
  groups/permissions.
- Support an opt-in, permission-scoped MCP connection that is disabled initially.
- Fit the host without swap pressure or unguarded upgrades.
- Integrate cleanly with Caddy, CrowdSec, GitOps deployment, and existing backup
  practice.
- Preserve a realistic fallback path to Outline if collaboration/editor maturity
  becomes a blocker.

## Non-goals

- Deploying Outline now or building an automatic Wiki.js-to-Outline migration tool.
- Automatic, unattended Wiki.js version upgrades that bypass a pre-upgrade backup.
- Enabling MCP in the first deployment; it is planned as a later follow-up for all
  `wiki-users` and `wiki-admins` (OAuth 2.1 preferred, PAT fallback).
- Confluence migration, SMTP email notifications, Data Rooms, or external guests in
  the first version; these are deferred to the second version or later.
- Deploying BookStack, AppFlowy, Docmost, AFFiNE, or TiddlyWiki.

## Constraints

- Keep secrets out of Git; runtime secrets live in Podman secrets and host-only
  files. Never commit a filled `.env`.
- Only Caddy publishes host ports (80/443 TCP, 443 UDP) on IPv4 and IPv6. Wiki.js
  and PostgreSQL stay on `caddynet` with no `PublishPort`.
- Caddy/INWX DNS-01 TLS, CrowdSec middleware, security headers, and existing
  trusted-network/home-admin allowlist conventions apply.
- New static addresses must not collide with existing reservations through `.10`
  or the planned Vikunja reservation `.11`/`.12`.
- Images are pinned by tag and digest through `Caddy/quadlets/Containerfile` and
  `scripts/quadlet-images.py`; never use `latest` (Wiki.js `latest` is 2.x).
- Upstream markup/YAML/JSON validation and quadlet sync checks from `AGENTS.md`
  apply. The updater script is installed manually and is not self-updating.
- Host resources remain bounded; memory/process limits are set and measured.

## Approaches considered

| Approach | Verdict |
| --- | --- |
| **Wiki.js 3.13.0** | **Chosen.** AGPLv3, PostgreSQL 17–19 only, free OIDC group mapping, free Confluence importer, built-in real-time collaboration, granular opt-in MCP, arm64 image. |
| **Outline 1.14.1** | **Fallback.** More polished editor/collaboration UX and maturity, but BSL 1.1, requires Redis, paid Confluence importer/guests/audit/group sync, no OIDC group claim sync, MCP default-on with broad write tools. |
| **BookStack 26.12.1** | Not selected. Simpler MIT/MySQL stack with OIDC group sync, but no real-time co-editing and no official Confluence importer; community container image. |
| **Docmost / AFFiNE / AppFlowy / TiddlyWiki** | Excluded. Docmost OIDC is paid; AFFiNE is heavier and less Confluence-structured; AppFlowy self-host code is closed-source commercial with paid OIDC and 16 GiB+ sizing; TiddlyWiki is single-user/0.x. |

## Architecture

### Components and network topology

| Component | Image / address | Storage / health | Notes |
| --- | --- | --- | --- |
| Wiki.js app (`wiki.container`) | `docker.io/requarks/wiki:3.13.0@sha256:<pinned>`; `172.19.0.13` / `fd19:7e57:0:1::13`; MAC `02:19:00:00:00:13`; container port 3000 | Named volume `wiki_data` mounted at `/wiki/data`; health via `/_live` and `/_ready` | Joins `caddynet.network`; no `PublishPort`. Runs with `ReadOnly=true`, writable `/wiki/data`, and writable tmpfs for `/tmp` and `/home/node` as needed by Chromium/Puppeteer. Verify actual image UID/GID during rollout checks before setting `User`/`Group`. |
| PostgreSQL 18 (`wiki-db.container`) | `docker.io/library/postgres:18-alpine@sha256:<pinned>`; `172.19.0.14` / `fd19:7e57:0:1::14`; MAC `02:19:00:00:00:14` | Named volume `wiki_db_data` at `/var/lib/postgresql` (PostgreSQL 18 path); health `pg_isready -U wiki -d wiki` | Joins `caddynet.network`; no `PublishPort`. `User=999`, `Group=999`, read-only rootfs, `Tmpfs=/run/postgresql:rw,mode=0777`, password via Podman secret. |
| Caddy (`Caddy/sites/wiki.conf`) | `wiki.altmann.it` | TLS via existing `inwx_tls`; health checks through public HTTPS via loopback resolution | `import access_log`, `import security_headers`, `route { crowdsec; ...; reverse_proxy wiki:3000; }`. WebSocket upgrades for `/_collab` work through Caddy by default. Preserve `X-Forwarded-*`; configure Wiki.js to trust the proxy. |

No Redis container is required. Wiki.js uses PostgreSQL for data, full-text
search, jobs, and pub/sub.

### Version, image, and license policy

- Pin Wiki.js **3.13.0** by tag+digest and PostgreSQL 18 Alpine by digest. Add both
  entries to `Caddy/quadlets/Containerfile` (`# quadlet: wiki.container`,
  `# quadlet: wiki-db.container`) and run `python3 scripts/quadlet-images.py`.
- Image is multi-arch (`linux/amd64`, `linux/arm64`); host is arm64.
- Wiki.js is AGPLv3. Keep the image unmodified and deploy configuration through
  supported env/config/UI settings; if modifying the application later, review
  AGPL source-offer obligations.
- Review release notes before every upgrade; recent 3.x releases are frequent and
  include security fixes.

### Repository and deployment integration

Artifacts to add or update when implementation is approved:

- `Caddy/quadlets/wiki.container` and `Caddy/quadlets/wiki-db.container`.
- `Caddy/quadlets/wiki.env.tmpl` (non-secret runtime env), copied/filled on the host
  outside Git (e.g. `/etc/wiki/wiki.env`) using the existing env-template pattern.
- `Caddy/quadlets/Containerfile` entries for both images.
- `Caddy/sites/wiki.conf`.
- `deploy/homelab-update.sh`: add `wiki.conf` to `SITES`, `wiki-db.container` and
  `wiki.container` to `CONTAINER_QUADLETS` in DB-before-app order, and health
  checks for `https://wiki.altmann.it/_live` and `/_ready` (verify expected HTTP
  codes in rollout checks). Reinstall the updated script on the host after editing.
- `README.md`, `AGENTS.md`, and `TODO.md` updates covering deployment, verification,
  backups, upgrade gate, secrets, and manual host steps.

Quadlet dependencies: `wiki.container` must order `After=network-online.target
wiki-db.service` and `Wants=network-online.target wiki-db.service`; `wiki-db`
needs `network-online.target`. Both use `Restart=always`, `NoNewPrivileges=true`,
`DropCapability=ALL`, bounded `PidsLimit`/`Memory`, and a `HealthCmd` appropriate
to the image.

### Identity, Pocket ID OIDC, and permissions

- Create a Pocket ID OIDC client named `wiki` with redirect URI matching the
  strategy callback shown by Wiki.js after clicking **Apply**:
  `https://wiki.altmann.it/_api/auth/<strategy-uuid>/callback`. Register that exact
  URL in Pocket ID; it is strategy-specific.
- Issuer: `https://auth.altmann.it`. Use OIDC discovery and PKCE; scopes:
  `openid profile email groups`. Ensure `X-Forwarded-Proto/Host/For` and Wiki.js's
  **Trust Proxy** setting are correct before generating the callback.
- OIDC strategy registration is **off by default**; enable **Allow Registration**
  for the strategy so Pocket ID users can be created. New users land in the
  default Users group plus any configured auto-enroll groups.
- **Confirmed access policy:** access is group-based, not open to every Pocket ID
  user. Create Pocket ID/Wiki.js groups with the confirmed names `wiki-users`
  (read/write on wiki content, comments, uploads) and `wiki-admins` (Administrators,
  `manage:system`). Ensure users outside those groups cannot read or write: either
  restrict the Pocket ID OIDC client to those groups if the deployed version
  supports it, or remove effective permissions from Wiki.js's default Users group
  so only mapped group rules grant access. Verify the mechanism during rollout
  checks.
- Enable OIDC group mapping and `unassignMissingGroups` so Pocket ID is
  authoritative while preserving auto-enrolled defaults. Group mapping only matches
  pre-existing Wiki.js groups and does not create them.
- After initial OIDC admin access is verified, disable local password login; use
  the Wiki.js CLI (`grant-admin`, `reset-password`) for break-glass recovery and
  document that procedure.
- **Flag:** deployed Pocket ID is v3.3.0 while online docs target v3.5.0; verify
  the `groups` scope/claim in the deployed version during rollout checks. If
  missing, either upgrade Pocket ID separately or fall back to manual Wiki.js group
  assignment. Recovery remains possible through Wiki.js CLI (`grant-admin`,
  `reset-password`).
- Do not grant new users global write or admin access implicitly.

### Access model and Caddy restrictions

**Confirmed:** `wiki.altmann.it` is publicly reachable with Pocket ID login so
users can access it from anywhere, but wiki content remains private to authorized
group members. Restrict Wiki.js admin UI/API routes (verify exact paths during
rollout checks, likely `/_admin` and admin API routes) with a Caddy `remote_ip`
allowlist matching existing sites: `private_ranges`, WireGuard subnets
`10.8.0.0/24` / `fd10:8::/64`, and home-admin IPs `92.209.236.202/32` /
`2a02:8070:188:ebc0:acd0:399e:a74:31a8/128`; return `403` outside. Keep OIDC
callback/sign-in and normal page/API routes reachable. Do not blanket-block `/_api`
without verifying Wiki.js SPA behavior.

No direct app/DB ports are published and no host firewall ports are added.

### MCP design (initially disabled)

- Wiki.js provides an official built-in MCP server at
  `https://wiki.altmann.it/_mcp`; it is **off by default**.
- Enabling requires API enabled, personal access tokens allowed, Puppeteer
  extension available (bundled in the image), and a group permission `use:mcp`.
  Tokens need the `mcp` scope plus category scopes; OAuth 2.1 can be used for
  external connectors. No admin tools are exposed; assets and move/delete tool
  groups remain off unless explicitly turned on.
- Initial scope: deploy with MCP **disabled** and verify it is unavailable. MCP is
  deferred to a later second-version follow-up.
- Confirmed later rollout: enable MCP for **all `wiki-users` and `wiki-admins`**;
  grant `use:mcp` to those groups and only the required read/write tool groups.
  Prefer **OAuth 2.1** access (one secret less to administer); PAT with the `mcp`
  scope is an acceptable fallback if OAuth is not workable. Expose `/_mcp` and the
  needed OAuth routes publicly for remote/cloud connectors, verify CORS/limitations
  in the pinned 3.13.0 release, and ensure CrowdSec does not block connector
  traffic.
- Rely on Wiki.js safeguards: permissions mirror the connecting user, writes
  require a reason and optimistic version checks, edits are refused while a page is
  open in a collaborative editor, AI edits are marked in history, rate limits and
  site guidelines apply. Write operations should be treated as untrusted until
  reviewed; no semantic search exists.

### Data, secrets, and backup

- PostgreSQL is the source of truth (pages, history, users, groups, settings, OIDC
  configuration, PATs, and assets while using default database asset storage).
  Back up logical PostgreSQL dumps plus the `/wiki/data` volume and runtime
  secrets/config. Do not back up ephemeral cache/temp data.
- Podman secrets: `wiki-db-password` (mounted via the image's supported secret/file
  mechanism, e.g. `DB_PASS_FILE`; confirm exact env in prototype). OIDC client
  secret stays in Wiki.js admin configuration (DB), not in Git. Back up secrets
  separately off-host.
- **Confirmed simple v1 scope:** current repo practice is validated Hetzner server
  backups covering state volumes and secrets; a separate Synology backup job is
  still in planning, and there is no repo-managed backup script. Add `wiki_db_data`,
  `wiki_data`, the `wiki-db-password` secret, and any runtime/OIDC secrets to the
  documented backup list, confirm they are covered by the Hetzner server backup,
  and document a manual restore procedure and temporary restore drill. A larger
  scheduled/off-site backup solution (Synology, scheduled dumps, object storage) is
  deferred to a later phase.
- The pre-upgrade logical dump required by the upgrade guard below may optionally
  be uploaded to Hetzner Object Storage when credentials are configured, but the
  required v1 behavior is a verified host-local dump plus the Hetzner server
  backup.

### Upgrade and rollback safety

- Wiki.js runs schema migrations automatically at startup; migrations are
  irreversible and there is no downgrade path.
- `homelab-update.sh`'s rollback restores previously deployed files and restarts
  services, but **cannot undo a database schema migration**.
- **Confirmed approach — updater backup guard:** keep the existing Dependabot
  auto-merge and `sync-quadlet-images` flow (no image exclusions required). The
  existing sync path may also be used to trigger a manual update, but every path
  reaches the same guard. Before `homelab-update.sh` restarts a changed
  `wiki.service` or `wiki-db.service` (including image changes), run a backup guard:
  take a `pg_dump` of the Wiki.js database into a timestamped host backup location,
  verify the dump command succeeds and the dump is non-empty, and abort deployment
  before changing/restarting units if the backup fails. Optionally upload the dump
  to Hetzner Object Storage when configured and credentials are available. The
  guard must not silently skip because the DB is temporarily unavailable.
- Proposed guarded process: Dependabot/quadlet sync or manual update → updater
  detects changed Wiki.js/PostgreSQL unit → backup guard dumps/verifies (and
  optionally uploads) → deploy/restart changed units → verify `/_live`, `/_ready`,
  login, content, attachments, logs. If a problem requires schema rollback, restore
  the pre-upgrade dump and start the previous image; retain previous image digests
  and the dump under the backup state directory.
- Verify `/_live` and `/_ready` response codes and startup timing during rollout;
  Puppeteer/Chromium startup may need a longer updater health wait than defaults.

### Deferred content migration and Outline fallback

- Confluence import and SMTP email notifications are **deferred to the second
  version**. First version seeds initial pages and leaves SMTP unconfigured; no
  Confluence import test is part of initial acceptance.
- The free Wiki.js Confluence importer (Cloud CSV and Server/Data Center XML
  archives, including page history/comments/attachments where present) remains
  available for the later migration; test with a small sample export before any
  full import and record macros/plugins/layout or permission gaps.
- Keep wiki content Markdown-first and exports/backups current so an Outline
  migration remains feasible. Outline can import Markdown/HTML/JSON, but users,
  groups, permissions, OIDC config, and MCP settings would be recreated; there is no
  automatic bidirectional bridge.

### Rollout validation checks (no separate demo)

- No temporary demo environment; validation checks are part of the production
  rollout before wider user onboarding.
- Rollout checklist: digest-pinned multi-arch images start on arm64; migrations
  complete; read-only rootfs works with required tmpfs/volume; health endpoints
  respond; Pocket ID discovery/PKCE login works; group claim sync works; WebSocket
  `/_collab` works; render/import workload stays within bounded memory; uploads
  persist and restore; MCP disabled baseline verified.

## Confirmed decisions

Confirmed by the user on 2026-12-28:

1. **Access model:** public `wiki.altmann.it` with Pocket ID login; admin UI/API
   routes restricted to trusted networks/VPN/home-admin allowlist.
2. **Pocket ID groups:** group names confirmed; `wiki-users` read/write and
   `wiki-admins` administrator; only those groups have access.
3. **Upgrade gate:** use an updater-side backup guard before restarting changed
   Wiki.js/PostgreSQL units; keep the existing Dependabot auto-merge and quadlet
   sync pipeline. Existing sync path can also trigger a manual update. Hetzner
   Object Storage may optionally be used for the dump/later backups.
4. **Backup scope:** simple v1 solution — Hetzner server backups + pre-upgrade dump
   guard + manual restore drill; larger scheduled/off-site backup work later.
5. **MCP:** later for all users and admins; prefer OAuth 2.1, PAT fallback
   acceptable; one less secret to administer. Disabled in the first deployment.
6. **Confluence migration and SMTP:** deferred to the second version.
7. **Demo:** no demo; run validation checks as part of the production rollout.

## Implementation calls (no user decision needed)

- Local password login disabled after OIDC admin access is verified; Wiki.js CLI
  `grant-admin`/`reset-password` is the break-glass recovery path.
- Validation items resolved during rollout checks: exact image UID/GID, actual
  health HTTP codes and startup duration, admin route paths, Pocket ID v3.3.0
  `groups` claim support, memory/PIDs limits, and read-only rootfs volume/tmpfs
  requirements.
- MCP later enables for `wiki-users` and `wiki-admins` through the same permissions
  model; assets and move/delete tool groups remain off unless later needed.

## Acceptance criteria

- `https://wiki.altmann.it` resolves via INWX A/AAAA to stable server addresses and
  serves valid TLS through Caddy; CrowdSec and security headers are active; app/DB
  publish no ports.
- Wiki.js starts healthy with pinned images and bounded resources; `/_live` and
  `/_ready` pass; logs show no crash loop.
- Pocket ID OIDC login succeeds for `wiki-users` and `wiki-admins`; users outside
  those groups cannot access content; group mapping grants admin only to mapped
  admins; ordinary users cannot access admin routes/functions; admin routes return
  `403` to non-trusted clients.
- Multiple users can create/edit/comment/review/history/search/upload, real-time
  `/_collab` collaboration works, and content persists across restart.
- MCP is disabled and verified unavailable in the first deployment; the later
  OAuth-preferred enablement for all users/admins is documented as a follow-up.
- Backup/restore: pre-upgrade guard produces a verified dump before a simulated
  Wiki.js image update, aborts before restart if the dump fails, and a temporary
  restore drill from the dump succeeds; quadlet sync and YAML validation pass.
- First version seeds initial pages only; Confluence import and SMTP are not
  configured.
- README/AGENTS/TODO and Superlist tasks are updated; no secrets are committed.

## Risks and mitigations

- **Young 3.x release cadence / security fixes:** pin exact digest, review release
  notes, test upgrades, keep backups.
- **Puppeteer/Chromium memory + no swap:** bounded memory/PIDs, rollout load
  checks, monitor, and set limits from measured usage.
- **Irreversible migrations:** updater backup guard must succeed before any
  Wiki.js/PostgreSQL restart; abort on failure; retain previous image digests and
  pre-upgrade dumps; restore procedure tested.
- **MCP write exposure / CORS gaps:** off in v1; later enable for all users/admins
  with OAuth 2.1 preferred (PAT fallback), least tool exposure, and verify CORS
  behavior before public OAuth.
- **Pocket ID v3.3.0 group claim uncertainty:** verify during rollout checks;
  fallback manual groups or separate Pocket ID upgrade.
- **Import fidelity:** deferred to second version; sample test and document
  Confluence gaps before full import.
- **Fallback lock-in:** keep Markdown exports/backups so Outline remains viable.
