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

- [ ] Create the INWX A (`91.98.42.83`) and AAAA (`2a01:4f8:c014:c23b::1`) records for `wiki.altmann.it`.
- [ ] Install `/etc/wiki/wiki.env` (with temporary `ADMIN_EMAIL`/`ADMIN_PASS`), create the `wiki-db-password` secret, install `wiki-db.container`/`wiki.container`/`wiki.conf`, reinstall `/usr/local/bin/homelab-update.sh`, then `daemon-reload` and start `wiki-db.service wiki.service`.
- [ ] Verify `/_live` and `/_ready` return 200 through Caddy; record startup duration and confirm the updater's default 120s health wait suffices (extend if migrations are slower).
- [ ] Complete the Wiki.js first-run setup per README "Wiki.js (wiki.altmann.it)": hostname, Trust Proxy, groups (`wiki-users`/`wiki-admins`), OIDC strategy + Pocket ID client with the exact strategy callback, group mapping verified with a real `wiki-admins` and a real `wiki-users` login.
- [ ] Verify users outside the groups cannot read/write (Pocket ID client group restriction and/or emptied default Users group rules).
- [ ] From an external (non-trusted) IP: `curl -I https://wiki.altmann.it/_admin` → 403; `/_api/groups` → 403; `/_terminal` → 403; `/_mcp` → 403; `/` and `/login` → 200. From a trusted IP: the admin UI loads.
- [ ] Exercise a normal wiki-user session end-to-end from outside the trusted networks (login, read, edit, comment, upload, icon picker, collab websocket) — confirms the matcher didn't over-block. Then restart `wiki.service` and confirm pages, history, and uploads persist (content lives in PostgreSQL, uploads in `wiki_data`).
- [ ] Confirm MCP is unavailable (admin area shows MCP disabled; `/_mcp` blocked). Enabling MCP later requires reviewing/removing the `/_api/oauth*` Caddy block (and the `shortcut:` on `/_api/system*`) so OAuth 2.1 connectors work; v1 keeps them blocked.
- [ ] Measure wiki container memory/PIDs under render + edit load; adjust `Memory=`/`PidsLimit=` from measured usage.
- [ ] After OIDC verification: remove `ADMIN_EMAIL`/`ADMIN_PASS` from `/etc/wiki/wiki.env`, disable local password login, delete the seeded admin, restart.
- [ ] Trigger a simulated image update (manual updater run with a changed `wiki.container`) and confirm the guard writes a dump under `/etc/homelab/wiki-dumps/` before restarting; then run a one-off restore drill: create scratch DB `wiki_restore_test` in the wiki-db container, `pg_restore` the dump into it, verify page rows, drop the scratch DB.
- [ ] Back up `wiki_db_data`, `wiki_data`, and the `wiki-db-password` secret off-host (Hetzner server backups; Synology job still in planning).
