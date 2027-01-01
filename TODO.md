# TODO — Manual Admin Tasks

Open tasks that require host/external administration outside the GitOps updater.

## WireGuard / wg-portal

- [x] Create the INWX A (`91.98.42.83`) and AAAA (`2a01:4f8:c014:c23b::1`) records for `vpn.altmann.it`; never point AAAA at the rotating IPv6 address.
- [x] Install the host-managed `/etc/wg-portal/config.yml`, WireGuard NAT/sysctl files, and `wg-portal.container`; reinstall the updated `/usr/local/bin/homelab-update.sh` (the updater does not self-update).
- [x] Create the `vpn-users` and `vpn-admins` Pocket ID groups and the `wg-portal` OIDC client (callback `https://vpn.altmann.it/api/v0/auth/login/pocket-id/callback`, custom client ID `wg-portal`, secret in the `wg-portal-oidc-client-secret` Podman secret).
- [x] In the portal, create `wg0` (`10.8.0.1/24`, `fd10:8::1/64`, port `51820`) and configure full-tunnel peer defaults (`0.0.0.0/0`, `::/0`, endpoint `vpn.altmann.it:51820`); verify a peer handshake and IPv4/IPv6 internet egress.
- [x] After verifying Pocket ID OIDC login grants admin access to a `vpn-admins` user, set `core.disable_admin_user: true` and `auth.hide_login_form: true` in `/etc/wg-portal/config.yml`, restart `wg-portal.service`, and delete the temporary local `admin@wgportal.local` user.
- [x] Back up the `wg_portal_data` volume and the five `wg-portal-*` Podman secrets off-host. Covered by the validated Hetzner server backups; a separate Synology backup job is in planning. The encryption passphrase is immutable once keys are stored; losing it makes stored WireGuard keys unrecoverable.
- [x] Confirm the Hetzner Cloud Firewall allows inbound UDP `51820` on both IPv4 and IPv6, and re-check after any firewall or network changes.

## Caddy / Inbound IPv6

- [x] Admin access over IPv6 from the home network verified after deploying the home-admin IPv6 allowlist entry; update both allowlists if the home IPv4 or IPv6 address changes.

## Coraza WAF (detection-only)

Repository work (pinned `coraza-caddy` module + embedded CRS 4.31.0, updater Caddy-config preflight, detection-only activation for the six production sites, contract tests) is merged and deployed in two stages (image pin `dcfacce`, activation `d643efb`). Observation and enforcement decisions remain open:

- [x] Deploy the image/module stage first (2026-12-31): merged `refs.txt`/Dockerfile/workflow changes, CI built the image and committed digest pin `dcfacce`, updater reconciled, and `podman exec caddy caddy list-modules | grep http.handlers.waf` plus Caddy health verified before activation.
- [x] Reinstall `/usr/local/bin/homelab-update.sh` (the updater does not self-update) so both the PostgreSQL major-version guard and Caddy config preflight guard are active.
- [x] Install the host-managed journald override: `deploy/caddy-journald-rate-limit.conf` → `/etc/systemd/system/caddy.service.d/30-coraza-log-rate.conf`; verified `LogRateLimitIntervalUSec=0` and `cscli metrics show acquisition` still receives Caddy access logs (the updater does not manage this file).
- [x] Activate detection-only (2026-12-31): updater validated the staged config with the pinned image, applied the `waf_detection` snippet + site imports, and restarted `caddy.service`; all health checks and normal traffic on all six production sites passed, and a suspicious request returned 200 while logging CRS rule 942100. Current Caddy footprint ~63 MB RSS, no OOM/restarts (no pre-activation baseline was captured).
- [ ] Observe for at least seven days of normal use starting 2026-12-31; review matched rule IDs (`journalctl -u caddy.service -o cat --since -24h | grep -E '\[id "[0-9]+"\]'`), recording rule ID, hostname, path, HTTP method, and why each request was legitimate before adding any exclusion; review login/admin paths first.
- [ ] Decide on enforcement (`SecRuleEngine On`) separately after the observation window; only then unfreeze the `caddy-coraza-waf*` refs (restore upstream resolution in `trigger-image-build.yml`).

## SearXNG

- [x] Back up the `searxng_config` volume off-host (contains `settings.yml`, including the generated `secret_key`, `contact_url`, and DuckDuckGo engine workaround). Covered by the validated Hetzner server backups; a separate Synology backup job is in planning.

## Invidious

- [x] Back up the Podman secrets `invidious-db-password`, `invidious-config`, and `invidious-companion-key`, plus the `invidious_db_data` volume, off-host. Covered by the validated Hetzner server backups; a separate Synology backup job is in planning.
- [ ] Re-test video playback after the upstream Companion PO-token fix lands. IPv6 rotation is working (Invidious/Companion reach Google over IPv6 via the rotated source address), but PO-token validation still fails (`all validation attempts returned non-200 status codes`) and adaptive/format streams remain empty; see `iv-org/invidious-companion#413` (PRs #416/#417 open).

## Comet

- [ ] Configure and verify the Torznab integration in external clients (e.g. Sonarr, Radarr, Prowlarr) using `https://comet.altmann.it/s/<token>/torznab/api`. The API search endpoint itself is verified working; client-side verification remains manual.
- [ ] Review Comet memory/CPU usage and decide whether to enable any currently disabled optional subsystems or private indexers (`BACKGROUND_SCRAPER_ENABLED`, `DMM_INGEST_ENABLED`, `COMETNET_ENABLED`, `ANIME_MAPPING_ENABLED`, `PROXY_DEBRID_STREAM`, or private scrapers) in `/etc/comet/comet.env`.
- [x] Back up the Podman secrets `comet-db-password`, `comet-db-url`, `comet-admin-password`, `comet-configure-password`, and `comet-public-api-token`, plus the `comet_db_data` and `comet_data` volumes, off-host. Covered by the validated Hetzner server backups; a separate Synology backup job is in planning.

## Wiki.js

- [x] Create the INWX A (`91.98.42.83`) and AAAA (`2a01:4f8:c014:c23b::1`) records for `wiki.altmann.it`.
- [x] Install `/etc/wiki/wiki.env`, create the `wiki-db-password` secret, install `wiki-db.container`/`wiki.container`/`wiki.conf`, reinstall `/usr/local/bin/homelab-update.sh`, then `daemon-reload` and start `wiki-db.service wiki.service`.
- [x] Verify `/_live` and `/_ready` return 200 through Caddy; startup is well within the updater's 120s health wait (guard-simulation restart passed all health checks).
- [x] Complete the Wiki.js first-run setup per README "Wiki.js (wiki.altmann.it)": hostname, Trust Proxy, groups (`wiki-users`/`wiki-admins`), OIDC strategy + Pocket ID client with the exact strategy callback, group mapping verified with a real `wiki-admins` and a real `wiki-users` login.
- [x] Verify users outside the groups cannot read/write: Pocket ID client is group-restricted to `wiki-users`/`wiki-admins`, the default `Users` group rules are empty, and an outsider login is rejected by Pocket ID (403); anonymous page create/upload/icon-search are refused (401/403).
- [x] From an external (non-trusted) IP: `/_admin`, `/_api/groups`, `/_terminal`, `/_scim` → 403; `/` and `/login` → 200 (verified from both the public IPv4 and IPv6). From a trusted IP (loopback): the admin API is reachable.
- [x] Exercised a normal wiki-user session end-to-end from outside the trusted networks (OIDC login, read, create/edit, comment, asset upload/download, icon picker, collab websocket 101) and confirmed pages, history, comments, and uploads persist across a `wiki.service` restart.
- [x] Enable MCP publicly (2026-12-29): Wiki.js API/MCP on, default tool groups, `wiki-users` holds `use:mcp`, `/_mcp*` and `/_api/oauth*` public in Caddy, `/_api/system*` externally blocked except public `GET /_api/system/flags`. SCIM intentionally remains disabled (Pocket ID SCIM would delete/mismatch existing users and built-ins); `/_scim*` stays blocked.
- [x] Measure wiki container memory/PIDs: wiki ~250 MB of the 1536 MB limit with 15 PIDs of the 512 limit, wiki-db ~60 MB of 512 MB with 21 PIDs of 256 — no limit changes needed.
- [x] After OIDC verification: removed `ADMIN_EMAIL`/`ADMIN_PASS` from `/etc/wiki/wiki.env`, set `restrictLogin: true` on the seeded admin's local auth, and hid the local login form (`authStrategies` local `isVisible: false`). The seeded account itself is kept — it is the same `mark@altmann.it` now linked to Pocket ID as the OIDC admin. Local password login is refused (`ERR_LOGIN_RESTRICTED`) even with the correct password; break-glass remains the Wiki.js CLI (`reset-password`/`grant-admin`).
- [x] Triggered a simulated image update (changed deployed `wiki.container` + rewound `deployed-rev`) and confirmed the guard wrote a 392 KB dump under `/etc/homelab/wiki-dumps/` (mode 600) before restarting, then restored the unit and re-ran healthy; ran a restore drill into scratch DB `wiki_restore_test` (`pg_restore` recovered the page, 3 history versions, 2 comments, asset, users, and site config), then dropped it.
- [x] Back up `wiki_db_data`, `wiki_data`, and the `wiki-db-password` secret off-host. Covered by the validated Hetzner server backups; a separate Synology backup job is in planning.

## Vikunja

- [x] Create the INWX A (`91.98.42.83`) and AAAA (`2a01:4f8:c014:c23b::1`) records for `todo.altmann.it` (explicit records now override the `*.altmann.it` wildcard A for this name); never point AAAA at the rotating IPv6 address.
- [x] Create the Pocket ID group `vikunja-users` (both existing household users added) and the confidential OIDC client `vikunja` (callback `https://todo.altmann.it/auth/openid/pocketid`, PKCE off); create the Podman secrets `vikunja-db-password`, `vikunja-service-secret`, and `vikunja-oidc-client-secret` (no trailing newlines) and install `/etc/vikunja/vikunja.env` from `Caddy/quadlets/vikunja.env.tmpl`. A pre-change backup of the Pocket ID database is at `/root/pocket-id-backups/vikunja-20261231T221716Z/`.
- [x] Install `vikunja-db.container`/`vikunja.container`/`todo.conf`, reinstall the updated `/usr/local/bin/homelab-update.sh` (the updater does not self-update), then deploy through the updater (commit `22cb01c`): restart order `vikunja-db → vikunja → caddy`, all health checks passed including `https://todo.altmann.it/health`.
- [x] Verified without a browser session: `/health` returns 200 through Caddy; local registration/password login are disabled (`/api/v1/register` → 404, `/api/v1/info` shows local auth off and the Pocket ID provider discovered as client `vikunja` with scope `openid profile email`); from an external (non-trusted) IP `/api/v1/admin/overview` returns 403 while `/` and `/health` return 200 (loopback returns 401, i.e. Caddy allows it and Vikunja auth applies); `vikunja-db`/`vikunja` publish no host ports and are healthy on `172.19.0.11`/`.12`.
- [x] Verified a real Pocket ID login works in the browser and in the Android app (user-confirmed 2026-12-31; the OIDC-provisioned user and a default project exist in the database). There is no non-member Pocket ID user to test rejection with — both Pocket ID users are in `vikunja-users`, and the client is group-restricted to that group by configuration. Restart persistence verified 2026-12-31: after `systemctl restart vikunja.service` the container returned to healthy, `/health` stayed 200, and the database rows and the files volume were intact.
- [ ] Upload a task attachment in the UI and confirm it still opens after a `vikunja.service` restart (no task attachments exist yet; the one file in `vikunja_files` is not a task attachment).
- [x] Exercised the backup guard with a simulated image update (changed deployed `vikunja.container` + rewound deployed-rev): a 126 KB dump landed under `/etc/homelab/vikunja-dumps/` (mode 600) before the restart, and a restore drill into a scratch database recovered all 44 tables; scratch database dropped.
- [ ] Back up `vikunja_db_data`, `vikunja_files`, and the three `vikunja-*` secrets off-host. The guard covers the database only — restore DB + files + previous image pin together after a bad upgrade (Vikunja migrations are irreversible; updater rollback restores files only).

## GitOps / PostgreSQL upgrades

- [x] Prevent automatic PostgreSQL major upgrades (2026-12-31 incident): restored `comet-db`/`wiki-db` PostgreSQL 18 and `invidious-db` PostgreSQL 17 pins, made Dependabot ignore semver-major `library/postgres` updates, added an updater preflight refusal for DB major changes before pulling or touching files, and documented the manual dump/restore procedure in README "PostgreSQL major upgrades".
- [x] Verified 2026-12-31 after the fix reached `main` and the updated `/usr/local/bin/homelab-update.sh` was installed: `homelab-update.timer` is active and updater runs recorded revisions without changing the DB images.
- [ ] Perform the manual PostgreSQL major upgrades (`comet-db`/`wiki-db`/`vikunja-db` 18 → 19, `invidious-db` 17 → 19) when desired, using a fresh volume per the README procedure and keeping the old volume until verified.

## Superlist migration

- [x] Migrate open Superlist tasks to Vikunja (2027-01-01): 125 open tasks imported across 12 projects, 7 labels, 27 subtask relations, 5 comments; overwrote Vikunja task id 1 with the open football task; completed tasks remain Superlist-only; verification passed 84/0 checks; migration token revoked. Artifacts archived at `/root/superlist-migration/archive/` with rollback dump `/root/superlist-migration/vikunja-pre-migration.dump`.
- [ ] Keep Superlist read-only until the 30-day grace period ends (2027-01-31); then confirm whether to export/delete Superlist lists. Any Superlist edits after cutover require manual migration or an import re-run.
