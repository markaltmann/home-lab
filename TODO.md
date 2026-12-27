# TODO — Manual Admin Tasks

Open tasks that require host/external administration outside the GitOps updater.

## Caddy / Inbound IPv6

- [ ] Verify IPv6 ingress for `auth.altmann.it`, `searx.altmann.it`, `yt.altmann.it`, and `comet.altmann.it` from an external IPv6-capable client (DNS AAAA propagation, TLS, CrowdSec, and admin `403` behavior for public IPv6).
- [ ] Review whether the home-admin IPv6 address/prefix should be added to `Caddy/sites/auth.conf` and `Caddy/sites/comet.conf`; their explicit allowlist entries are currently IPv4-only (`92.209.236.202/32`), so public IPv6 admin access is blocked unless on LAN/VPN.

## SearXNG

- [ ] Back up the `searxng_config` volume off-host (contains `settings.yml`, including the generated `secret_key`, `contact_url`, and DuckDuckGo engine workaround). No backup target/job is currently configured.

## Invidious

- [ ] Back up the Podman secrets `invidious-db-password`, `invidious-config`, and `invidious-companion-key`, plus the `invidious_db_data` volume, off-host. No backup target/job is currently configured.
- [ ] Re-test video playback after the upstream Companion PO-token fix lands. IPv6 rotation is working (Invidious/Companion reach Google over IPv6 via the rotated source address), but PO-token validation still fails (`all validation attempts returned non-200 status codes`) and adaptive/format streams remain empty; see `iv-org/invidious-companion#413` (PRs #416/#417 open).

## Comet

- [ ] Configure and verify the Torznab integration in external clients (e.g. Sonarr, Radarr, Prowlarr) using `https://comet.altmann.it/s/<token>/torznab/api`. The API search endpoint itself is verified working; client-side verification remains manual.
- [ ] Review Comet memory/CPU usage and decide whether to enable any currently disabled optional subsystems or private indexers (`BACKGROUND_SCRAPER_ENABLED`, `DMM_INGEST_ENABLED`, `COMETNET_ENABLED`, `ANIME_MAPPING_ENABLED`, `PROXY_DEBRID_STREAM`, or private scrapers) in `/etc/comet/comet.env`.
- [ ] Back up the Podman secrets `comet-db-password`, `comet-db-url`, `comet-admin-password`, `comet-configure-password`, and `comet-public-api-token`, plus the `comet_db_data` and `comet_data` volumes, off-host. No backup target/job is currently configured.
