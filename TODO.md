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
