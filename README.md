# HomeLab

Personal homelab infrastructure, services configuration, and custom Caddy container image bundling INWX DNS, CrowdSec bouncer, and Coraza WAF modules.

[![Scorecard supply-chain security](https://github.com/markaltmann/home-lab/actions/workflows/scorecard.yml/badge.svg)](https://github.com/markaltmann/home-lab/actions/workflows/scorecard.yml) [![Build Multi-Arch Caddy Image](https://github.com/markaltmann/home-lab/actions/workflows/docker-image.yml/badge.svg)](https://github.com/markaltmann/home-lab/actions/workflows/docker-image.yml)

Quick links:

- Repository image: `ghcr.io/markaltmann/home-lab/caddy:latest` (quadlets pin it by digest; CI updates the pin after each build)
- Build CI: `.github/workflows/docker-image.yml`
- Version source: `refs.txt`
- Open manual admin tasks: `TODO.md`

## Table of contents

- [Overview](#overview)
- [Services behind Caddy](#services-behind-caddy)
- [Repository layout](#repository-layout)
- [Local development](#local-development)
  - [Quickstart (podman-compose)](#quickstart-podman-compose)
  - [Manual build & run (podman)](#manual-build--run-podman)
- [Configuration](#configuration)
  - [Caddyfile layout](#caddyfile-layout)
  - [Environment & secrets](#environment--secrets)
- [Build & CI](#build--ci)
- [Production deployment (systemd quadlets)](#production-deployment-systemd-quadlets)
  - [Network topology (caddynet)](#network-topology-caddynet)
  - [Quadlet inventory](#quadlet-inventory)
  - [First-time deployment](#first-time-deployment)
  - [Post-deployment notes](#post-deployment-notes)
  - [WireGuard VPN (wg-portal)](#wireguard-vpn-wg-portal)
  - [Wiki.js (wiki.altmann.it)](#wikijs-wikialtmannit)
  - [Vikunja (todo.altmann.it)](#vikunja-todoaltmannit)
  - [CrowdSec integration](#crowdsec-integration)
  - [Coraza WAF (OWASP CRS, detection-only)](#coraza-waf-owasp-crs-detection-only)
  - [Kernel settings for HTTP/3 (QUIC)](#kernel-settings-for-http3-quic)
- [Verification checklist (fresh server, first bring-up)](#verification-checklist-fresh-server-first-bring-up)
- [Automated image updates & host deployment (GitOps)](#automated-image-updates--host-deployment-gitops)
- [Inbound IPv6 (client access)](#inbound-ipv6-client-access)
- [IPv6 rotation for YouTube](#ipv6-rotation-for-youtube)
- [Security notes](#security-notes)
- [Troubleshooting](#troubleshooting)
- [Contributing](#contributing)
- [Useful links](#useful-links)

## Overview

This repository produces a custom `caddy` binary (via `xcaddy`) and packages it into a container image. It is intended as the reverse-proxy / TLS edge for a homelab of self-hosted services. There is no application source code here — the product is the container build, configuration, and CI that builds and publishes the image.

Architecture in one paragraph: Caddy is the only container with published ports (80/443/tcp, 443/udp, on both IPv4 and IPv6). Every web upstream service publishes no ports and joins the private dual-stack `caddynet` bridge network, so it is reachable only through Caddy — with automatic TLS via INWX DNS-01, CrowdSec bouncer at the edge, and admin/config endpoints restricted to trusted networks as defense in depth. The WireGuard VPN portal (`wg-portal`) is the host-networking exception: it manages `wg0` directly and listens on UDP `51820` (allowed by the Hetzner Cloud Firewall on IPv4 and IPv6), while its web UI binds only to the `caddynet` gateway and is proxied through Caddy at `vpn.altmann.it` with trusted-network restrictions. Everything is digest-pinned and reconciled onto the server by a GitOps updater; secrets, firewall/NAT rules, and sysctl stay host-managed.

## Services behind Caddy

| Hostname | Service | Upstream | Site fragment | Public access |
|---|---|---|---|---|
| `auth.altmann.it` | Pocket ID (OIDC SSO) | `pocket-id:1411` | `auth.conf` | Sign-in and OIDC endpoints; `/api/admin/*` and `/api/signup/setup` restricted to private ranges, WireGuard peer ranges, + home-admin IP allowlist |
| `searx.altmann.it` | SearXNG metasearch | `searxng:8080` | `searxng.conf` | Public (CrowdSec) |
| `yt.altmann.it` | Invidious + Invidious Companion | `invidious:3000`; `/companion/*` → `invidious-companion:8282` | `invidious.conf` | Public (CrowdSec) |
| `comet.altmann.it` | Comet (Stremio add-on, Torznab) | `comet:8000` | `comet.conf` | `/health`, Stremio manifests, `/s/<token>/*`; `/admin*`, `/configure*`, `/<configure-link>/configure` restricted to private ranges, WireGuard peer ranges, + home-admin IP allowlist |
| `vpn.altmann.it` | WireGuard Portal (`wg-portal`) | `172.19.0.1:8888` (host gateway) | `vpn.conf` | Entire portal restricted to private ranges, WireGuard peer ranges (`10.8.0.0/24`, `fd10:8::/64`), + home-admin IP allowlist |
| `wiki.altmann.it` | Wiki.js 3.13.0 | `wiki:3000` | `wiki.conf` | Wiki content behind Pocket ID login (`wiki-users`/`wiki-admins` only); `/_admin`, admin-only API prefixes except public `GET /_api/system/flags`, `/_terminal`, and `/_scim` restricted to private ranges, WireGuard peer ranges, + home-admin IP allowlist; MCP and OAuth 2.1 routes public |
| `todo.altmann.it` | Vikunja 2.9.1 | `vikunja:3456` | `todo.conf` | Public app behind Pocket ID login (`vikunja-users` only, local auth/registration disabled); `/admin` and `/api/v1/admin/*` + `/api/v2/admin/*` restricted to private ranges, WireGuard peer ranges, + home-admin IP allowlist |

`hello.conf` and `whoami.conf` are optional local smoke-test examples and are not deployed to production.

Per-service details:

- **Pocket ID** (`Caddy/sites/auth.conf` → `pocket-id:1411`): `/api/admin/*` and the initial admin setup API (`/api/signup/setup`) are restricted to private network ranges (LAN/VPN), WireGuard peer subnets (`10.8.0.0/24`, `fd10:8::/64`), plus an explicit home-admin IP allowlist, while sign-in and OIDC endpoints remain public. The admin UI and initial setup must therefore be completed from the LAN/VPN or an allowlisted IP. Caddy sends the real client IP in `X-Forwarded-For` and overwrites `X-Real-IP`, matching Pocket ID's `TRUST_PROXY=172.19.0.2,fd19:7e57:0:1::2` setting for the Caddy container.
- **SearXNG** (`Caddy/sites/searxng.conf` → `searxng:8080`): runs the upstream SearXNG image (not a Chainguard/Docker hardened image; Docker Hardened Images only publishes a `searxng` package, not a container image), pinned by tag and digest and hardened at runtime via its quadlet.
- **Invidious** (`Caddy/sites/invidious.conf` → `invidious:3000`, `/companion/*` → `invidious-companion:8282`): the app uses PostgreSQL (`invidious-db`), persists complementary data in named volumes, and reads its full runtime configuration (including secrets) from the Podman secret `invidious-config` mounted at `/run/secrets/config.yml`. `force_resolve: ipv6` is enabled so upstream YouTube requests use IPv6 and benefit from host-side IPv6 rotation. Administrator settings (`admins`, site toggles, default home/feed menu) are configured durably in `/etc/invidious/config.yml`; after editing, refresh the secret (`podman secret create --replace invidious-config /etc/invidious/config.yml`) and restart `invidious.service`, because the read-only container cannot persist admin-page writes to `config/config.yml`.
- **Comet** (`Caddy/sites/comet.conf` → `comet:8000`): exposes the Stremio add-on and Torznab indexer API. Its admin and configuration routes (`/admin*`, `/configure*`, and `/<configure-link>/configure`) are restricted at Caddy to private network ranges (LAN/VPN), WireGuard peer subnets (`10.8.0.0/24`, `fd10:8::/64`), plus the explicit home-admin IP allowlist, in addition to their Comet passwords; `/health`, Stremio manifests, and `/s/<token>/*` API routes remain public. It uses PostgreSQL (`comet-db`), persists application data and database state in named volumes, and reads non-secret runtime settings from `/etc/comet/comet.env` plus secrets from the Podman secrets `comet-db-password`, `comet-db-url`, `comet-admin-password`, `comet-configure-password`, and `comet-public-api-token`.
- **WireGuard VPN** (`Caddy/sites/vpn.conf` → `172.19.0.1:8888`): `wg-portal` runs with host networking to manage the host's `wg0` interface directly (`10.8.0.1/24`, `fd10:8::1/64`) and serve WireGuard on UDP `51820`. Its UI binds only to the `caddynet` gateway `172.19.0.1:8888`, and the entire `vpn.altmann.it` site is restricted at Caddy to private ranges, WireGuard peer ranges (`10.8.0.0/24`, `fd10:8::/64`), and the home-admin IP allowlist. Authentication uses Pocket ID OIDC (`vpn-users`/`vpn-admins` groups); peers use full-tunnel `AllowedIPs = 0.0.0.0/0, ::/0` with host-side NAT masquerading for both peer subnets out `eth0`. Secrets live in Podman secrets and non-secret config in `/etc/wg-portal/config.yml` (template `Caddy/quadlets/wg-portal-config.yml.tmpl`). See [WireGuard VPN (wg-portal)](#wireguard-vpn-wg-portal).
- **Wiki.js** (`Caddy/sites/wiki.conf` → `wiki:3000`): PostgreSQL-backed (`wiki-db`, no Redis) with digest-pinned images and a read-only rootfs plus writable `wiki_data`/`wiki_db_data` volumes and tmpfs. The database password lives in the Podman secret `wiki-db-password`, mounted at `/run/secrets/db_password` and read via `DB_PASS_FILE`. Admin routes (`/_admin`, admin-only API prefixes except public `GET /_api/system/flags`, `/_terminal`, `/_scim`) are restricted at Caddy to private ranges, WireGuard peer ranges, plus the home-admin IP allowlist, with Wiki.js permissions as the second layer. MCP and its OAuth 2.1 routes are public for signed-in wiki users; SCIM stays disabled and blocked. See [Wiki.js (wiki.altmann.it)](#wikijs-wikialtmannit).
- **Vikunja** (`Caddy/sites/todo.conf` → `vikunja:3456`): household to-do app, PostgreSQL-backed (`vikunja-db`, no Redis) with digest-pinned images, a read-only rootfs, and the `vikunja_files` volume for attachments. Login is Pocket ID OIDC only (`vikunja-users` group gates who may sign in; no groups→teams sync, sharing is managed in Vikunja teams/projects); local auth and registration are disabled and the mailer is off. The admin UI and admin APIs (`/api/v1/admin/*`, `/api/v2/admin/*`) are restricted at Caddy to private ranges, WireGuard peer ranges, plus the home-admin IP allowlist. Non-secret config lives in `/etc/vikunja/vikunja.env`; the database password (`vikunja-db-password`), service secret (`vikunja-service-secret`), and OIDC client secret (`vikunja-oidc-client-secret`) live in Podman secrets injected as env. See [Vikunja (todo.altmann.it)](#vikunja-todoaltmannit).

## Repository layout

| Path | Purpose |
|---|---|
| `Caddy/Dockerfile.caddy` | Multi-stage build using `xcaddy` to compile Caddy with the selected modules. |
| `Caddy/Caddyfile` | Global Caddy settings (ACME via INWX, CrowdSec provider) and `import sites/*`. |
| `Caddy/sites/` | Per-site Caddyfile fragments (production: `auth.conf`, `searxng.conf`, `invidious.conf`, `comet.conf`, `vpn.conf`, `wiki.conf`, `todo.conf`; examples: `whoami.conf`, `hello.conf`). |
| `Caddy/quadlets/` | Systemd quadlet units and templates for production (Caddy, network, Pocket ID, SearXNG, Invidious with PostgreSQL and Invidious Companion, Comet with PostgreSQL, WireGuard Portal, Wiki.js with PostgreSQL 18, Vikunja with PostgreSQL 18) plus the optional `whoami` smoke-test example. |
| `Caddy/quadlets/Containerfile` | Dependabot-tracked manifest mirroring the quadlet image references (Dependabot's Docker ecosystem cannot parse Podman `*.container` files). |
| `Caddy/podman-compose.yml` | Local dev compose definition for quick testing. |
| `Caddy/.env.tmpl` | Template for required environment variables (copy to `Caddy/.env` for local testing). |
| `refs.txt` | Version references used by CI to label and build the image. |
| `scripts/quadlet-images.py` | Keeps `Caddy/quadlets/Containerfile` and the `*.container` quadlets in sync. |
| `deploy/` | Host-side GitOps updater (`homelab-update.sh` + systemd service/timer) that pulls pinned images and restarts changed services, host-side `smart-ipv6-rotator` service/timer for rotating Google/YouTube IPv6 egress, host-managed WireGuard NAT/sysctl templates (`wireguard-nftables.nft`, `wireguard-nftables.service`, `wireguard-sysctl.conf`), and the host-managed Caddy journald rate-limit override template (`caddy-journald-rate-limit.conf`). |
| `tests/` | Bash integration tests: `test-homelab-update-wiki-guard.sh` and `test-homelab-update-vikunja-guard.sh` (updater wiki/vikunja backup guards and restart ordering), `test-homelab-update-caddy-validate.sh` (updater Caddy config preflight), and `test-caddy-coraza-build.sh`/`test-caddy-coraza-config.sh` (pinned Coraza module and detection-only activation contracts). |

## Local development

### Quickstart (podman-compose)

1. Copy the env template and fill secrets locally (do not commit them):

```sh
cp Caddy/.env.tmpl Caddy/.env
# edit Caddy/.env and set CROWDSEC_* and INWX_* values as needed
```

2. From the `Caddy/` directory, start the compose stack (builds the image):

```sh
cd Caddy
podman-compose up --build -d
```

3. (Optional) For local smoke testing add host entries on your workstation:

```sh
sudo -- sh -c 'printf "127.0.0.1 whoami.altmann.it\n" >> /etc/hosts'
```

4. Verify the smoke tests:

```sh
curl -I https://whoami.altmann.it
```

### Manual build & run (podman)

Build the image locally:

```sh
podman build -f Caddy/Dockerfile.caddy -t caddy-custom:local Caddy
```

Run the container for quick local testing (bind mounts mirror `podman-compose`):

```sh
podman run --rm \
  -p 80:80 -p 443:443 -p 443:443/udp \
  --env-file Caddy/.env \
  -v "$PWD/Caddy/Caddyfile":/etc/caddy/Caddyfile:ro \
  -v "$PWD/Caddy/data":/data \
  -v "$PWD/Caddy/config":/config \
  caddy-custom:local run --config /etc/caddy/Caddyfile --adapter caddyfile
```

## Configuration

### Caddyfile layout

- The root `Caddy/Caddyfile` contains global settings (ACME via `acme_dns inwx`, and the `crowdsec` provider) and imports `Caddy/sites/*`.
- Add one site fragment per host under `Caddy/sites/`.
- CrowdSec is enabled by default (global provider + per-site `crowdsec` middleware lines in the examples). If you need to exclude a site from CrowdSec for testing you can remove the `crowdsec` line from that site's fragment.
- TLS issuance is configured globally using the INWX DNS provider. Leave TLS implicit unless you require site-specific overrides.

### Environment & secrets

- Use `Caddy/.env.tmpl` as the template. Copy to `Caddy/.env` and fill values locally. Do NOT commit `.env`.
- In production, secrets live only in Podman secrets:

| Podman secret | Consumed by | Contents / notes |
|---|---|---|
| `pocket-id-encryption-key` | `pocket-id.container` | Encryption key; back it up — without it, encrypted Pocket ID data cannot be recovered |
| `invidious-db-password` | `invidious-db.container` | PostgreSQL password (`POSTGRES_PASSWORD_FILE`) |
| `invidious-config` | `invidious.container` | Full YAML config (database password, `hmac_key`, companion key); template `Caddy/quadlets/invidious-config.yml.tmpl` — never commit the filled-in copy |
| `invidious-companion-key` | `invidious-companion.container` | `SERVER_SECRET_KEY`; exactly 16 alphanumeric characters, matching `invidious_companion_key` in the config |
| `comet-db-password` | `comet-db.container` | PostgreSQL password (`POSTGRES_PASSWORD_FILE`) |
| `comet-db-url` | `comet.container` | `comet:<password>@comet-db:5432/comet` |
| `comet-admin-password` | `comet.container` | `/admin` login |
| `comet-configure-password` | `comet.container` | `/configure` login |
| `comet-public-api-token` | `comet.container` | `/s/<token>/...` API prefix |
| `wg-portal-encryption-passphrase` | `wg-portal.container` | SQLite encryption passphrase; immutable once data is encrypted — back it up |
| `wg-portal-session-secret` | `wg-portal.container` | Web session signing secret |
| `wg-portal-csrf-secret` | `wg-portal.container` | CSRF signing secret |
| `wg-portal-admin-password` | `wg-portal.container` | Temporary initial local admin password (`admin@wgportal.local`); disable local admin after OIDC verification |
| `wg-portal-oidc-client-secret` | `wg-portal.container` | Pocket ID OIDC client secret for the `wg-portal` client |
| `wiki-db-password` | `wiki-db.container`, `wiki.container` | PostgreSQL password via `DB_PASS_FILE` (mounted at `/run/secrets/db_password`) |

- Create secret files without a trailing newline. Non-secret runtime settings live in host-managed files: `/etc/caddy/.env` (from `Caddy/quadlets/.env.tmpl`), `/etc/pocket-id/pocket-id.env` (from `Caddy/quadlets/pocket-id.env.tmpl`), `/etc/comet/comet.env` (from `Caddy/quadlets/comet.env.tmpl`), `/etc/wg-portal/config.yml` (from `Caddy/quadlets/wg-portal-config.yml.tmpl`; contains no secret values), and `/etc/wiki/wiki.env` (from `Caddy/quadlets/wiki.env.tmpl`; contains a temporary first-boot admin seed only until OIDC setup is verified).
- For local testing without real DNS/TLS you can temporarily add `tls internal` to a site fragment to use Caddy's internal CA.

## Build & CI

- `refs.txt` is the source of truth for module/image versions used by the CI workflow.
- `.github/workflows/docker-image.yml` parses `refs.txt`, builds the multi-arch image with Buildah (`linux/amd64` + `linux/arm64`), and — on `main` — pushes it to GHCR via `redhat-actions/push-to-registry`. It then commits the pinned reference `ghcr.io/markaltmann/home-lab/caddy:latest@sha256:<digest>` into `Caddy/quadlets/Containerfile` and `caddy.container`, so the deployed quadlet always runs an immutable, reviewable image.
- `.github/workflows/trigger-image-build.yml` checks upstream versions daily (07:00 UTC), commits `refs.txt` when something changed, and explicitly dispatches the image build (pushes made with `GITHUB_TOKEN` do not trigger other workflows).
- Dependabot tracks GitHub Actions and the container images used by the quadlets. Because its Docker ecosystem cannot read Podman `*.container` files, it watches `Caddy/quadlets/Containerfile` instead; after a merge, `.github/workflows/sync-quadlet-images.yml` copies the new references into the real quadlets via `scripts/quadlet-images.py` (it also runs hourly, because merges made with `GITHUB_TOKEN` do not trigger push events). The custom Caddy image is excluded from Dependabot — the build workflow owns its digest pin.
- The `Dockerfile.caddy` adds informative labels for provenance and included module versions.

## Production deployment (systemd quadlets)

For production, the recommended approach is to run containers as systemd-managed units (Podman quadlets) instead of `podman-compose`.

### Network topology (caddynet)

`caddynet.network` is the dual-stack bridge network that Caddy and all upstream services join. The bridge interface is named `caddynet0` so UFW rules can target it deterministically.

- IPv4 `172.19.0.0/16`: dynamic addresses from `172.19.0.128/25`, leaving `172.19.0.2-127` for static service IPs.
- IPv6 private ULA `fd19:7e57:0:1::/64` with gateway `fd19:7e57:0:1::1`: container egress via NAT66; dynamic addresses from `fd19:7e57:0:1:8000::/65`, leaving low addresses for static assignments `::2`–`::14`.

Static IP assignments (set in the `.container` files):

| Service | IPv4 | IPv6 (ULA) |
|---|---|---|
| `caddy` | `172.19.0.2` | `fd19:7e57:0:1::2` |
| `pocket-id` | `172.19.0.3` | `fd19:7e57:0:1::3` |
| `whoami` (optional smoke test) | `172.19.0.4` | `fd19:7e57:0:1::4` |
| `searxng` | `172.19.0.5` | `fd19:7e57:0:1::5` |
| `invidious-db` | `172.19.0.6` | `fd19:7e57:0:1::6` |
| `invidious-companion` | `172.19.0.7` | `fd19:7e57:0:1::7` |
| `invidious` | `172.19.0.8` | `fd19:7e57:0:1::8` |
| `comet-db` | `172.19.0.9` | `fd19:7e57:0:1::9` |
| `comet` | `172.19.0.10` | `fd19:7e57:0:1::10` |
| `wiki` | `172.19.0.13` | `fd19:7e57:0:1::13` |
| `wiki-db` | `172.19.0.14` | `fd19:7e57:0:1::14` |

The IPAM ranges above exclude these reserved addresses, so dynamically addressed containers cannot collide with them. Matching static MAC addresses (`PodmanArgs=--mac-address=...`) keep the bridge ARP table stable across container restarts (avoiding a brief 502 after Pocket ID restarts).

`wg-portal` is the deliberate exception: it uses `Network=host` (no `caddynet` container IP) to manage the host's `wg0` interface directly, binds its UI only to the bridge gateway `172.19.0.1:8888`, and serves WireGuard on host UDP `51820`.

### Quadlet inventory

- **`caddy.container`** — the Caddy edge container:
  - Uses the published GHCR image, mounts config from `/etc/caddy/`, persists `/data` and `/config` in named volumes `caddy_data`/`caddy_config`.
  - Publishes `80/tcp`, `443/tcp`, and `443/udp` on both IPv4 (`0.0.0.0`) and IPv6 (`[::]`); every upstream container still publishes no ports.
  - Its `Image=` line is digest-pinned and updated automatically by the build workflow — do not hand-edit it; override via `Caddy/quadlets/Containerfile` and `scripts/quadlet-images.py`.
- **`whoami.container`** — optional smoke-test upstream example (not deployed in production). Joins `caddynet`, publishes no ports, and listens on container port 80 with only `CAP_NET_BIND_SERVICE` added; it is only reachable through the Caddy reverse proxy, so there is no way around TLS.
- **`pocket-id.container`** — Pocket ID v3.3.0 (pinned multi-arch digest):
  - Runs as UID/GID `65532` with a read-only rootfs and all capabilities dropped; persists `/app/data` and `/app/cache` in named volumes `pocket_id_data`/`pocket_id_cache`.
  - Reads its encryption key from the Podman secret `pocket-id-encryption-key`.
  - The image is distroless (no `/bin/sh`), so the healthcheck uses Podman's exec-form `HealthCmd=CMD /app/pocket-id healthcheck` (`CMD-SHELL` would fail).
- **`searxng.container`** — SearXNG, upstream image pinned by version tag and digest:
  - Runs as UID/GID `977` with a read-only rootfs and all capabilities dropped; persists `/etc/searxng` and `/var/cache/searxng` in named volumes `searxng_config`/`searxng_cache`; checks `/healthz` with `wget`.
  - On first start the image generates `/etc/searxng/settings.yml` with a random `secret_key` in `searxng_config`; back up that volume if you need to preserve the key.
- **`invidious-db.container`** — PostgreSQL 17 (pinned multi-arch digest):
  - Runs as UID/GID `999` with a read-only rootfs, all capabilities dropped, and a writable tmpfs at `/run/postgresql` for the Unix socket; persists `/var/lib/postgresql/data` in named volume `invidious_db_data` (`:U` chowns a fresh volume).
  - Reads the database password from the Podman secret `invidious-db-password` via `POSTGRES_PASSWORD_FILE`; healthcheck is `pg_isready`.
- **`invidious-companion.container`** — Invidious Companion (upstream image pinned by version tag and multi-arch digest):
  - Handles direct YouTube stream fetching under `/companion/*`.
  - Runs as UID/GID `10001:65533` with a read-only rootfs and all capabilities dropped; persists `/var/tmp/youtubei.js` in named volume `invidious_companion_cache` (`:U`).
  - Gets the Podman secret `invidious-companion-key` injected as `SERVER_SECRET_KEY`; distroless image, so exec-form `HealthCmd=CMD /thc` checks `/healthz`.
- **`invidious.container`** — Invidious, upstream arm64 image pinned by version tag and digest:
  - Runs as UID/GID `1000` with a read-only rootfs and all capabilities dropped.
  - Mounts the Podman secret `invidious-config` at `/run/secrets/config.yml` (`INVIDIOUS_CONFIG_FILE`) containing the DB password, HMAC key, and companion key.
  - Checks `/api/v1/stats` with `wget`. `check_tables: true` creates the schema on first start. `RuntimeMaxSec=1h` restarts it hourly as recommended upstream.
- **`invidious-config.yml.tmpl`** — template for the Invidious YAML config (`/etc/invidious/config.yml`), which is then stored in the Podman secret `invidious-config` (DB host `invidious-db`, domain `yt.altmann.it`, `https_only: true`, `external_port: 443`, `force_resolve: ipv6`, companion private/public URLs, `hmac_key`, and `invidious_companion_key`).
- **`comet-db.container`** — PostgreSQL 18 Alpine (pinned multi-arch digest):
  - Runs as UID/GID `70` (the Alpine `postgres` user) with a read-only rootfs, all capabilities dropped, a writable tmpfs at `/run/postgresql` for the Unix socket, and bounded PostgreSQL memory settings.
  - `comet_db_data:/var/lib/postgresql:U` for PostgreSQL 18's versioned data directory.
  - Reads the database password from the Podman secret `comet-db-password` via `POSTGRES_PASSWORD_FILE`; healthcheck is `pg_isready`.
- **`comet.container`** — Comet torrent/Torznab indexer (image pinned by tag and digest):
  - Runs as UID/GID `65532` with a read-only rootfs and all capabilities dropped; persists `/app/data` in `comet_data` (`:U`); mounts a 64 MB writable tmpfs at `/tmp`; `Memory=1g`.
  - Reads non-secret config from `/etc/comet/comet.env` and injects all Comet credentials from Podman secrets as environment variables.
  - Runs a single API/executor worker with optional heavy subsystems disabled initially; healthcheck is `python -m comet.healthcheck`.
- **`comet.env.tmpl`** — template for the non-secret Comet runtime env file (`/etc/comet/comet.env`): public base URL, PostgreSQL mode, single-worker limits, optional subsystems disabled, and the initial public torrent indexers.
- **`wg-portal.container`** — WireGuard Portal v2.4.0 (pinned multi-arch digest), using host networking:
  - Runs with `Network=host` and only `CAP_NET_ADMIN` to create/manage the host's `wg0` interface; no `PublishPort`. UDP `51820` is allowed by the Hetzner Cloud Firewall on IPv4 and IPv6, while the web UI binds only to `172.19.0.1:8888` and is proxied by Caddy at `vpn.altmann.it`.
  - Persists SQLite state in named volume `wg_portal_data`; reads host-managed `/etc/wg-portal/config.yml` (from `Caddy/quadlets/wg-portal-config.yml.tmpl`, no secrets); injects all secrets as environment variables from Podman secrets.
  - Read-only rootfs with tmpfs, no ping checks (so `CAP_NET_RAW` is not needed), Prometheus metrics listener bound to `127.0.0.1:8787`, and an HTTP healthcheck against the gateway UI.
- **`wg-portal-config.yml.tmpl`** — non-secret template for `/etc/wg-portal/config.yml`: Pocket ID OIDC (`pocket-id`, callback `https://vpn.altmann.it/api/v0/auth/login/pocket-id/callback`, `vpn-users`/`vpn-admins` allowlist with `^vpn-admins$` admin mapping), gateway-bound UI, default interface CIDRs `10.8.0.0/24` and `fd10:8::/64`, loopback-bound metrics. Configure interface defaults/peers in the portal UI after first start.
- **`wiki-db.container`** — PostgreSQL 18 Alpine (pinned multi-arch digest) for Wiki.js:
  - Static IP `172.19.0.14` / `fd19:7e57:0:1::14` on `caddynet`, no published ports; runs as UID/GID `70:70` with a read-only rootfs, all capabilities dropped, tmpfs at `/run/postgresql`, and bounded resources (`Memory=512m`, `PidsLimit=256`).
  - Persists `/var/lib/postgresql` in named volume `wiki_db_data` (`:U`); reads the password from the Podman secret `wiki-db-password` via `POSTGRES_PASSWORD_FILE`; healthcheck is `pg_isready -U wiki -d wiki`.
- **`wiki.container`** — Wiki.js 3.13.0 (pinned multi-arch digest):
  - Static IP `172.19.0.13` / `fd19:7e57:0:1::13` on `caddynet`, no published ports; depends on `wiki-db.service`; runs as UID/GID `1000:1000` with a read-only rootfs, all capabilities dropped, tmpfs for `/tmp` (512m, Chromium/Puppeteer scratch space), and `Memory=1536m`/`PidsLimit=512`. `/wiki/.cache` is not masked so the image's baked-in Chromium (`PUPPETEER_CACHE_DIR=/wiki/.cache/puppeteer`) stays visible for server-side rendering.
  - Persists `/wiki/data` in named volume `wiki_data` (`:U`); reads non-secret config from `/etc/wiki/wiki.env` (including `DB_PASS_FILE=/run/secrets/db_password`) and mounts the `wiki-db-password` secret at `/run/secrets/db_password`; healthcheck hits `/usr/bin/curl ... http://127.0.0.1:3000/_ready` (120s start period, 300s unit start timeout for schema migrations).
- **`wiki.env.tmpl`** — non-secret template for `/etc/wiki/wiki.env`: PostgreSQL connection (`DB_HOST=wiki-db`, `DB_PORT=5432`, `DB_USER=wiki`, `DB_NAME=wiki`, `DB_SCHEMA=wiki`, `DB_SSL=false`) and `DB_PASS_FILE=/run/secrets/db_password`, plus commented `ADMIN_EMAIL`/`ADMIN_PASS` for the first start only.
- **`vikunja-db.container`** — PostgreSQL 18 Alpine (pinned multi-arch digest, same pin as `comet-db`/`wiki-db`) for Vikunja:
  - Static IP `172.19.0.11` / `fd19:7e57:0:1::11` on `caddynet`, no published ports; runs as UID/GID `70:70` with a read-only rootfs, all capabilities dropped, tmpfs at `/run/postgresql`, and bounded resources (`Memory=512m`, `PidsLimit=256`).
  - Persists `/var/lib/postgresql` in named volume `vikunja_db_data` (`:U`); reads the password from the Podman secret `vikunja-db-password` via `POSTGRES_PASSWORD_FILE`; healthcheck is `pg_isready -U vikunja -d vikunja`.
- **`vikunja.container`** — Vikunja 2.9.1 (pinned multi-arch digest):
  - Static IP `172.19.0.12` / `fd19:7e57:0:1::12` on `caddynet`, no published ports; depends on `vikunja-db.service`; runs as UID/GID `1000:1000` with a read-only rootfs, all capabilities dropped, tmpfs for `/tmp`, and `Memory=1g`/`PidsLimit=512`.
  - Persists attachments in named volume `vikunja_files:/app/vikunja/files` (`:U` chowns a fresh volume to UID 1000; Vikunja will not create/chown the files directory itself); reads non-secret config from `/etc/vikunja/vikunja.env` and injects the database password, service secret, and Pocket ID OIDC client secret from Podman secrets as env; healthcheck is the image's built-in `vikunja healthcheck` subcommand (60s start period, 300s unit start timeout for first-start migrations). On the very first start the app may restart-loop until PostgreSQL finishes initializing — it does not retry the DB connection, and `Restart=always` covers the race.
- **`vikunja.env.tmpl`** — non-secret template for `/etc/vikunja/vikunja.env`: public URL `https://todo.altmann.it/`, local auth and registration disabled, Caddy-only trusted proxies, mailer disabled, PostgreSQL connection (`VIKUNJA_DATABASE_HOST=vikunja-db`), and the Pocket ID OIDC provider (`pocketid`, issuer `https://auth.altmann.it`, client ID `vikunja`; default scope `openid profile email` with no `groups` scope, so Pocket ID groups do not sync to Vikunja teams). Secrets are never in this file.
- **`.env.tmpl`** — template for the Caddy secrets env file (`/etc/caddy/.env`).
- **`pocket-id.env.tmpl`** — template for the non-secret Pocket ID runtime env file (`/etc/pocket-id/pocket-id.env`): `APP_URL=https://auth.altmann.it`, `TRUST_PROXY=172.19.0.2,fd19:7e57:0:1::2` (only the Caddy proxy's static IPv4/IPv6 addresses), `ENCRYPTION_KEY_FILE=/run/secrets/encryption_key`, and outbound analytics/version/icon/MDS calls disabled.

### First-time deployment

Rootful Podman reads quadlet files from `/etc/containers/systemd/` (not `/etc/quadlet.d/`). Deployment on the server (as root):

```sh
# 1. Install config and quadlets
install -d -m 755 /etc/caddy /etc/caddy/sites /etc/pocket-id /etc/invidious /etc/comet /etc/wiki /etc/containers/systemd
install -d -m 700 /etc/wg-portal /etc/wireguard
install -m 644 Caddy/Caddyfile /etc/caddy/Caddyfile
install -m 644 Caddy/sites/auth.conf Caddy/sites/searxng.conf Caddy/sites/invidious.conf Caddy/sites/comet.conf Caddy/sites/vpn.conf Caddy/sites/wiki.conf /etc/caddy/sites/   # production sites only; skip smoke-test examples
install -m 600 Caddy/quadlets/.env.tmpl /etc/caddy/.env   # then fill in INWX_* and CROWDSEC_* values
install -m 644 Caddy/quadlets/pocket-id.env.tmpl /etc/pocket-id/pocket-id.env
install -m 600 Caddy/quadlets/comet.env.tmpl /etc/comet/comet.env
install -m 600 Caddy/quadlets/wg-portal-config.yml.tmpl /etc/wg-portal/config.yml
install -m 600 Caddy/quadlets/wiki.env.tmpl /etc/wiki/wiki.env   # then fill temporary ADMIN_EMAIL/ADMIN_PASS for first start
install -m 644 Caddy/quadlets/caddynet.network Caddy/quadlets/caddy.container \
  Caddy/quadlets/pocket-id.container Caddy/quadlets/searxng.container \
  Caddy/quadlets/invidious-db.container Caddy/quadlets/invidious-companion.container \
  Caddy/quadlets/invidious.container Caddy/quadlets/comet-db.container \
  Caddy/quadlets/comet.container Caddy/quadlets/wiki-db.container \
  Caddy/quadlets/wiki.container Caddy/quadlets/wg-portal.container \
  /etc/containers/systemd/

# 2. Store the Pocket ID encryption key as a Podman secret (never in .env or Git)
umask 077
openssl rand -base64 32 | tr -d '\n' > /tmp/pocket-id-encryption-key
podman secret create --replace pocket-id-encryption-key /tmp/pocket-id-encryption-key
shred -u /tmp/pocket-id-encryption-key

# 2b. Generate and store Invidious secrets as Podman secrets (never in Git)
umask 077
DB_PW=$(openssl rand -hex 16)
COMPANION_KEY=$(openssl rand -hex 8)   # exactly 16 alphanumeric characters
HMAC_KEY=$(openssl rand -hex 24)
printf '%s' "$DB_PW" > /tmp/invidious-db-password
printf '%s' "$COMPANION_KEY" > /tmp/invidious-companion-key
install -m 600 Caddy/quadlets/invidious-config.yml.tmpl /etc/invidious/config.yml
sed -i "s/CHANGE_ME_DB_PASSWORD/$DB_PW/; s/CHANGE_ME_KEY16/$COMPANION_KEY/; s/CHANGE_ME_HMAC_KEY/$HMAC_KEY/" /etc/invidious/config.yml
podman secret create --replace invidious-db-password /tmp/invidious-db-password
podman secret create --replace invidious-companion-key /tmp/invidious-companion-key
podman secret create --replace invidious-config /etc/invidious/config.yml
shred -u /tmp/invidious-db-password /tmp/invidious-companion-key
unset DB_PW COMPANION_KEY HMAC_KEY

# 2c. Generate and store Comet secrets as Podman secrets (never in Git)
umask 077
COMET_DB_PW=$(openssl rand -hex 24)
COMET_ADMIN_PW=$(openssl rand -hex 24)
COMET_CONFIGURE_PW=$(openssl rand -hex 24)
COMET_API_TOKEN=$(openssl rand -hex 24)
printf '%s' "$COMET_DB_PW" > /tmp/comet-db-password
printf '%s' "comet:${COMET_DB_PW}@comet-db:5432/comet" > /tmp/comet-db-url
printf '%s' "$COMET_ADMIN_PW" > /tmp/comet-admin-password
printf '%s' "$COMET_CONFIGURE_PW" > /tmp/comet-configure-password
printf '%s' "$COMET_API_TOKEN" > /tmp/comet-public-api-token
podman secret create --replace comet-db-password /tmp/comet-db-password
podman secret create --replace comet-db-url /tmp/comet-db-url
podman secret create --replace comet-admin-password /tmp/comet-admin-password
podman secret create --replace comet-configure-password /tmp/comet-configure-password
podman secret create --replace comet-public-api-token /tmp/comet-public-api-token
shred -u /tmp/comet-db-password /tmp/comet-db-url /tmp/comet-admin-password /tmp/comet-configure-password /tmp/comet-public-api-token
unset COMET_DB_PW COMET_ADMIN_PW COMET_CONFIGURE_PW COMET_API_TOKEN

# 2d. Generate and store wg-portal secrets as Podman secrets (never in Git)
umask 077
WG_ENC_PASSPHRASE=$(openssl rand -hex 32)
WG_SESSION_SECRET=$(openssl rand -hex 32)
WG_CSRF_SECRET=$(openssl rand -hex 32)
WG_ADMIN_PW=$(openssl rand -hex 16)
WG_OIDC_SECRET=$(openssl rand -hex 32)   # replace after creating the Pocket ID client
printf '%s' "$WG_ENC_PASSPHRASE" > /tmp/wg-portal-encryption-passphrase
printf '%s' "$WG_SESSION_SECRET" > /tmp/wg-portal-session-secret
printf '%s' "$WG_CSRF_SECRET" > /tmp/wg-portal-csrf-secret
printf '%s' "$WG_ADMIN_PW" > /tmp/wg-portal-admin-password
printf '%s' "$WG_OIDC_SECRET" > /tmp/wg-portal-oidc-client-secret
podman secret create --replace wg-portal-encryption-passphrase /tmp/wg-portal-encryption-passphrase
podman secret create --replace wg-portal-session-secret /tmp/wg-portal-session-secret
podman secret create --replace wg-portal-csrf-secret /tmp/wg-portal-csrf-secret
podman secret create --replace wg-portal-admin-password /tmp/wg-portal-admin-password
podman secret create --replace wg-portal-oidc-client-secret /tmp/wg-portal-oidc-client-secret
shred -u /tmp/wg-portal-encryption-passphrase /tmp/wg-portal-session-secret /tmp/wg-portal-csrf-secret /tmp/wg-portal-admin-password /tmp/wg-portal-oidc-client-secret
unset WG_ENC_PASSPHRASE WG_SESSION_SECRET WG_CSRF_SECRET WG_ADMIN_PW WG_OIDC_SECRET

# 2e. Host-managed WireGuard forwarding/NAT (not applied by homelab-update.sh)
install -m 644 deploy/wireguard-nftables.nft /etc/wireguard/nftables.nft
install -m 644 deploy/wireguard-nftables.service /etc/systemd/system/wireguard-nftables.service
install -m 644 deploy/wireguard-sysctl.conf /etc/sysctl.d/90-wireguard.conf
sysctl --system

# 2f. Generate and store the Wiki.js database password as a Podman secret (never in Git)
umask 077
WIKI_DB_PW=$(openssl rand -hex 24)
printf '%s' "$WIKI_DB_PW" > /tmp/wiki-db-password
podman secret create --replace wiki-db-password /tmp/wiki-db-password
shred -u /tmp/wiki-db-password
unset WIKI_DB_PW

# 2g. Generate and store the Vikunja secrets as Podman secrets (never in Git).
# The OIDC client secret comes from the Pocket ID client created for Vikunja
# (see "Vikunja (todo.altmann.it)" below); create that client first or fill
# this step in once its secret is known, before starting vikunja.service.
VIK_DB_PW=$(openssl rand -hex 24)
VIK_SVC_SECRET=$(openssl rand -hex 32)
printf '%s' "$VIK_DB_PW" > /tmp/vikunja-db-password
printf '%s' "$VIK_SVC_SECRET" > /tmp/vikunja-service-secret
printf '%s' '<pocket-id-client-secret>' > /tmp/vikunja-oidc-client-secret
podman secret create --replace vikunja-db-password /tmp/vikunja-db-password
podman secret create --replace vikunja-service-secret /tmp/vikunja-service-secret
podman secret create --replace vikunja-oidc-client-secret /tmp/vikunja-oidc-client-secret
shred -u /tmp/vikunja-db-password /tmp/vikunja-service-secret /tmp/vikunja-oidc-client-secret
unset VIK_DB_PW VIK_SVC_SECRET
install -d -m 755 /etc/vikunja
install -m 644 Caddy/quadlets/vikunja.env.tmpl /etc/vikunja/vikunja.env

# 3. Generate units and start (network -> upstreams/Caddy -> wg-portal; wg-portal
#    starts after Caddy because it fetches Pocket ID OIDC discovery at startup)
systemctl daemon-reload
systemctl enable --now wireguard-nftables.service
systemctl start caddynet-network.service pocket-id.service searxng.service \
  invidious-db.service invidious-companion.service invidious.service \
  comet-db.service comet.service wiki-db.service wiki.service \
  vikunja-db.service vikunja.service
systemctl start caddy.service
systemctl start wg-portal.service
```

### Post-deployment notes

Quadlet behavior:

- Quadlet-generated services are transient units: `systemctl enable` is not supported for them. To start on boot, the `.container` files include `[Install] WantedBy=multi-user.target default.target`; the Podman generator applies this during `systemctl daemon-reload` and at boot. The generated network unit from `caddynet.network` is named `caddynet-network.service`, while `.container` files still reference it by filename as `Network=caddynet.network` (this must match `Network=<filename>` exactly, not the service name).
- Every upstream service that a site fragment reverse-proxies (e.g. `pocket-id:1411`, or the optional `whoami:80` smoke test) must join the same network (`Network=caddynet.network` in its own `.container` file) for DNS name resolution to work.
- `Restart=always` in `[Service]` sets the systemd restart policy for quadlets (do not use `Restart=` inside `[Container]`; the generator rejects unsupported keys there).
- The Caddyfile reads variables (`{$INWX_USERNAME}` etc.) from the container environment, which comes from `EnvironmentFile=/etc/caddy/.env`. The `:Z` mount option on `/etc/caddy` bind mounts labels them for SELinux on startup.
- `TRUST_PROXY=172.19.0.2,fd19:7e57:0:1::2` in `/etc/pocket-id/pocket-id.env` must match Caddy's static `IP=`/`IP6=` in `caddy.container` so Pocket ID trusts only Caddy and still sees real client IPs for rate limiting and audit logs. If you change Caddy's IP, update both files.

Backups:

- Back up the Podman secrets (`podman secret inspect --showsecret <name>`) and their state volumes somewhere safe: the Pocket ID encryption key (without it the encrypted Pocket ID data cannot be recovered), the `searxng_config` volume (generated `settings.yml` / `secret_key`), the Invidious secrets (`invidious-db-password`, `invidious-config`, `invidious-companion-key`) plus the `invidious_db_data` volume, the Comet secrets (`comet-db-password`, `comet-db-url`, `comet-admin-password`, `comet-configure-password`, `comet-public-api-token`) plus the `comet_db_data` and `comet_data` volumes, the wg-portal secrets (`wg-portal-encryption-passphrase`, `wg-portal-session-secret`, `wg-portal-csrf-secret`, `wg-portal-admin-password`, `wg-portal-oidc-client-secret`) plus the `wg_portal_data` volume, the Wiki.js secret (`wiki-db-password`) plus the `wiki_db_data` and `wiki_data` volumes, and the Vikunja secrets (`vikunja-db-password`, `vikunja-service-secret`, `vikunja-oidc-client-secret`) plus the `vikunja_db_data` and `vikunja_files` volumes. The wg-portal encryption passphrase is immutable once keys are stored in SQLite; losing it makes the stored WireGuard keys unrecoverable. Do not put secrets in `.env`, Git, or shell history.

Changing configuration / rotating secrets:

- To change Invidious config or rotate its secrets, edit the host-managed files/secrets, run `podman secret create --replace <name> <file>` for the changed secret(s), then `systemctl restart invidious.service` (or `invidious-companion.service`/`invidious-db.service` as applicable). `invidious_companion_key` must remain exactly 16 alphanumeric characters and match `SERVER_SECRET_KEY` from `invidious-companion-key`. Changing `invidious-db-password` on an existing database also requires updating the role inside PostgreSQL.
- To change Comet settings, edit `/etc/comet/comet.env` (non-secret) or replace the relevant Podman secret with `podman secret create --replace <name> <file>`, then `systemctl restart comet.service` (and `comet-db.service` if the database password changed). Changing `comet-db-password` on an existing database also requires updating the PostgreSQL role and recreating `comet-db-url` with the same password. Keep `FASTAPI_WORKERS=1` and `EXECUTOR_MAX_WORKERS=1` on this host; only enable the background scraper, DMM ingestion, CometNet, anime mapping, or debrid proxy after reviewing memory/CPU impact. Comet's read-only container cannot write config changes back to `/etc/comet/comet.env` or the secrets.
- To change wg-portal settings, edit `/etc/wg-portal/config.yml` (non-secret) or replace a Podman secret with `podman secret create --replace <name> <file>`, then `systemctl restart wg-portal.service`. Never rotate `wg-portal-encryption-passphrase` after keys have been created in the database; it decrypts stored WireGuard keys. The WireGuard interfaces/peers themselves are managed in the portal UI and persisted in the `wg_portal_data` volume, not in `/etc/wireguard` (the host directory only holds the NAT rules).

Image tags:

- Invidious upstream publishes the arm64 build under a separate `-arm64` tag on Quay (`2026.12.14-1ee5530-arm64`); that is why `invidious.container` pins that tag/digest. Invidious Companion and PostgreSQL use multi-arch digest pins. After any manual tag update in `Caddy/quadlets/Containerfile`, run `python3 scripts/quadlet-images.py` (or update the quadlet directly through the script) before committing.

First admin setup:

- Complete the Pocket ID initial admin setup at `https://auth.altmann.it/signup/setup` from the LAN/VPN or an allowlisted home-admin IP (the current home IP is in `Caddy/sites/auth.conf`). Its API (`/api/signup/setup`) and the admin API (`/api/admin/*`) are intentionally blocked for non-allowlisted public client IPs; public users can still sign in and use OIDC apps. Update the allowlisted IP if your ISP changes it.

Migrating from the old compose stack:

- Stop/remove the compose containers and `caddy_caddynet` network first (it uses the same `172.19.0.0/16` subnet), then seed the `caddy_data`/`caddy_config` volumes from `Caddy/data`/`Caddy/config` to keep existing certificates.

### WireGuard VPN (wg-portal)

`wg-portal` manages a host WireGuard server interface (`wg0`) for full-tunnel peers. It runs rootful with `Network=host` and only `CAP_NET_ADMIN`, serving WireGuard on UDP `51820` and binding its UI only to the `caddynet` gateway `172.19.0.1:8888`. Caddy exposes that UI at `https://vpn.altmann.it` and rejects every client outside private ranges, the peer subnets (`10.8.0.0/24`, `fd10:8::/64`), or the home-admin IP allowlist. Authentication is Pocket ID OIDC; the temporary local admin exists only for initial setup.

Host-side NAT and forwarding are host-managed (not applied by `homelab-update.sh`):
- `deploy/wireguard-sysctl.conf` (installed as `/etc/sysctl.d/90-wireguard.conf`) enables IPv4 and IPv6 forwarding.
- `deploy/wireguard-nftables.nft` + `deploy/wireguard-nftables.service` masquerade `10.8.0.0/24` and `fd10:8::/64` out `eth0`. Verify with `sysctl net.ipv4.ip_forward net.ipv6.conf.all.forwarding` and `nft list table inet wireguard`.
- The Hetzner Cloud Firewall already allows UDP `51820` on IPv4 and IPv6; no local firewall rule is needed for it. If a local firewall is ever added, keep inbound UDP `51820` open on both families and forward `wg0` → `eth0`.

Initial portal setup (after starting `wg-portal.service` with the secrets from [First-time deployment](#first-time-deployment)):
1. Open `https://vpn.altmann.it/app/` from the LAN, a trusted VPN, or the allowlisted home-admin IP and sign in as `admin@wgportal.local` with the password from `wg-portal-admin-password`.
2. Create the server interface `wg0`: Mode `Server`, Backend `local`, Addresses `10.8.0.1/24` and `fd10:8::1/64`, Listen Port `51820` (the addresses and port are pre-filled by the `advanced.start_*` settings).
3. On the interface's Peer Defaults tab set Endpoint `vpn.altmann.it:51820`, Networks `10.8.0.0/24` and `fd10:8::/64`, and Allowed IPs `0.0.0.0/0` plus `::/0` so generated client configs are full-tunnel. Optionally set DNS servers and Persistent Keepalive `25`. Save, then use “Apply Peer Defaults” if any peers already exist. New peers receive `10.8.0.2+` / `fd10:8::2+`.
4. Confirm the interface is live on the host: `ip addr show wg0` shows both gateway addresses and `ss -lunp | grep 51820` shows `wg-portal` listening.

Pocket ID OIDC setup:
1. In Pocket ID administration, create user groups `vpn-users` and `vpn-admins` and add the admin account to `vpn-admins` (add regular VPN users to `vpn-users`). A user must belong to at least one of these groups for wg-portal to accept the login.
2. Create an OIDC client named e.g. `WireGuard Portal` with custom client ID `wg-portal` (the client ID in the config template), callback URL `https://vpn.altmann.it/api/v0/auth/login/pocket-id/callback`, confidential client (not public), and PKCE enabled (wg-portal sends PKCE `S256`). Restrict sign-in to the groups `vpn-users` and `vpn-admins` — Pocket ID clients start group-restricted with no groups.
3. Copy the generated client secret into the Podman secret and restart wg-portal (if you chose a different client ID, update `client_id` under `auth.oidc` in `/etc/wg-portal/config.yml` too):

```sh
umask 077
printf '%s' '<client-secret>' > /tmp/wg-portal-oidc-client-secret
podman secret create --replace wg-portal-oidc-client-secret /tmp/wg-portal-oidc-client-secret
shred -u /tmp/wg-portal-oidc-client-secret
systemctl restart wg-portal.service
```

4. Verify “Login with Pocket ID” works with a `vpn-admins` user and that the account has admin rights (can manage interfaces/peers). Only then disable local login: set `core.disable_admin_user: true` and `auth.hide_login_form: true` in `/etc/wg-portal/config.yml`, then `systemctl restart wg-portal.service`. Finally, sign in with the OIDC admin account and delete the temporary `admin@wgportal.local` user (`disable_admin_user` only stops it from being recreated). To recover from a mistake, set both back to `false` and restart.

Peer connectivity checks (from an external client using the downloaded wg-quick config):
- `wg show` / `wg-quick up` handshake succeeds; `curl -4 https://vpn.altmann.it/app/` and `curl -6 https://vpn.altmann.it/app/` return `200` while connected (proves Caddy trusts the peer subnets).
- `ping -4 10.8.0.1` and browsing over IPv4 work; `curl -4 https://ifconfig.me` shows the server IPv4. IPv6 egress works when the client has IPv6 and the server's stable/rotated IPv6 route is healthy.
- Traffic from a client to a non-tunnel site is masqueraded on `eth0`; if it fails, inspect `nft list table inet wireguard`, forwarding sysctls, and `journalctl -u wg-portal`.

### Wiki.js (wiki.altmann.it)

Wiki.js runs at `https://wiki.altmann.it` with PostgreSQL 18 (`wiki-db`) and no Redis. `Caddy/sites/wiki.conf` proxies to `wiki:3000` and restricts `/_admin`, admin-only API prefixes (except the public `GET /_api/system/flags` read), `/_terminal`, and `/_scim` to private ranges, the WireGuard peer subnets (`10.8.0.0/24`, `fd10:8::/64`), plus the home-admin IP allowlist; non-trusted clients get `403`. `/_mcp` and its OAuth 2.1 routes are intentionally public; Wiki.js permissions remain the second layer. The database password lives in the `wiki-db-password` Podman secret (read via `DB_PASS_FILE`); `/etc/wiki/wiki.env` holds non-secret runtime settings plus the temporary first-boot admin seed.

First-run setup (after starting `wiki-db.service` and `wiki.service` with the secrets from [First-time deployment](#first-time-deployment)):
1. Open `https://wiki.altmann.it/` from the LAN/VPN or an allowlisted home-admin IP and sign in with the seeded admin from `ADMIN_EMAIL`/`ADMIN_PASS` in `/etc/wiki/wiki.env` (if unset, Wiki.js creates `admin@example.com` / `12345678`). Set the seed values before first start.
2. In Administration → General, set the site hostname to `wiki.altmann.it`. Under Administration → Security, enable **Trust X-Forwarded-* Proxy Headers** so Wiki.js honors the `X-Forwarded-*` headers Caddy provides.
3. Create Wiki.js groups `wiki-users` (read/write page rules, comments, uploads) and `wiki-admins` (include `manage:system`). Remove content-granting page rules from the default **Users** group so only mapped groups grant access.
4. In Administration → Authentication, add a Pocket ID OIDC strategy: issuer `https://auth.altmann.it`, scopes `openid profile email groups`, discovery + PKCE, group mapping by name with `unassignMissingGroups` enabled, and Allow Registration on. Save the strategy and copy its exact callback URL `https://wiki.altmann.it/_api/auth/<strategy-uuid>/callback` (the strategy UUID is generated when the strategy is saved).
5. In Pocket ID administration, create the user groups `wiki-users` and `wiki-admins`, then create a confidential OIDC client with custom client ID `wiki`, the exact callback URL from step 4, PKCE enabled, restricted to the `wiki-users` and `wiki-admins` Pocket ID groups. Copy the generated client secret into the Wiki.js OIDC strategy configuration only — it is stored in Wiki.js's database, not in a Podman secret or Git.
6. Verify a `wiki-admins` user gets admin access via Pocket ID and a `wiki-users` user can log in and use the wiki. Only then remove `ADMIN_EMAIL`/`ADMIN_PASS` from `/etc/wiki/wiki.env`, restart `wiki.service`, and harden local login: set `restrictLogin: true` on the seeded admin's local auth (Administration → Users) and hide the local login form (Administration → Login: mark the local strategy invisible, keep OIDC visible). Keep the seeded account — it is the same account now linked to Pocket ID as the OIDC admin, so do not delete it. Local password login is then refused even with the correct password (`ERR_LOGIN_RESTRICTED`), and break-glass recovery is the CLI in step 7.
7. Break-glass recovery from the host (`list-admins` lists only accounts holding `manage:system`, not arbitrary accounts; `grant-admin` and `reset-password` take the account email via `--email`):
   ```sh
   podman exec -it wiki node --no-experimental-webstorage backend/cli.ts list-admins
   podman exec -it wiki node --no-experimental-webstorage backend/cli.ts grant-admin --email <email>
   podman exec -it wiki node --no-experimental-webstorage backend/cli.ts reset-password --email <email>
   ```
8. MCP is enabled publicly with the Wiki.js defaults (`/_mcp`, OAuth 2.1 discovery/authorize/token, default tool groups; no anonymous, assets, data-room, or destructive tools). The Wiki.js **API** must stay enabled for MCP/personal tokens. The `wiki-users` group holds `use:mcp`; `wiki-admins` gets it through `manage:system`. SCIM provisioning is intentionally disabled: Pocket ID's SCIM client would delete/mismatch existing Wiki.js users and built-in groups, so OIDC JIT provisioning and group mapping remain the source of user/group state. `Caddy/sites/wiki.conf` keeps `/_scim*` blocked externally and restricts `/_api/system*` while exempting `GET /_api/system/flags`.

### Vikunja (todo.altmann.it)

Vikunja runs at `https://todo.altmann.it` with PostgreSQL 18 (`vikunja-db`) and no Redis. `Caddy/sites/todo.conf` proxies to `vikunja:3456` and restricts the admin UI (`/admin`) and the admin APIs (`/api/v1/admin/*`, `/api/v2/admin/*`) to private ranges, the WireGuard peer subnets (`10.8.0.0/24`, `fd10:8::/64`), plus the home-admin IP allowlist; non-trusted clients get `403`. The app itself is public behind Pocket ID login. Non-secret config lives in `/etc/vikunja/vikunja.env` (template `Caddy/quadlets/vikunja.env.tmpl`); the database password, service secret, and OIDC client secret live in Podman secrets injected as env. The mailer is disabled (in-app notifications only, no SMTP/reminder email) and attachment uploads use the upstream default size limit.

First-run setup (after starting `vikunja-db.service` and `vikunja.service` with the secrets from [First-time deployment](#first-time-deployment); on the very first start the app may restart until PostgreSQL finishes initializing):
1. In Pocket ID administration, create the user group `vikunja-users` and add the household accounts that may use Vikunja.
2. Create a confidential OIDC client with custom client ID `vikunja`, callback URL `https://todo.altmann.it/auth/openid/pocketid`, PKCE off (Vikunja uses the authorization-code flow with the client secret), restricted to the `vikunja-users` group. Store its client secret in the `vikunja-oidc-client-secret` Podman secret and restart `vikunja.service`.
3. Verify a `vikunja-users` login works end-to-end (Vikunja auto-creates the local user on first OIDC login) and that a user outside the group is rejected by Pocket ID. Local auth and registration are already disabled in `/etc/vikunja/vikunja.env` (`VIKUNJA_AUTH_LOCAL_ENABLED=false`, `VIKUNJA_SERVICE_ENABLEREGISTRATION=false`), so there is no local password to manage; break-glass recovery is the `vikunja user` CLI (`podman exec -it vikunja /app/vikunja/vikunja user ...`).
4. Sharing is managed inside Vikunja (teams/projects). Pocket ID groups deliberately do not sync to Vikunja teams: the OIDC scope stays at the default `openid profile email` with no `groups` scope.

### CrowdSec integration

CrowdSec runs as agent on the host, bouncer in the container:

- The CrowdSec agent/LAPI runs on the host by default on `127.0.0.1:8080`, which the container cannot reach. Change `api_server.listen_uri` to `0.0.0.0:8080` in `/etc/crowdsec/config.yaml` (or bind it to the bridge IP), then restrict access with UFW:

```sh
ufw allow in on caddynet0 from 172.19.0.0/16 to any port 8080 proto tcp
```

- Security note: with `listen_uri: 0.0.0.0:8080` CrowdSec listens on a dual-stack wildcard (`*:8080`). Make sure the firewall default-denies inbound 8080 on **both** IPv4 and IPv6, allowing only loopback and the `caddynet` source subnet (UFW must have IPv6 enabled, or add equivalent `iptables`/`ip6tables` rules). Verify from an external host that port 8080 is unreachable.

- Register the bouncer on the host and put the key in `/etc/caddy/.env`:

```sh
cscli bouncers add caddy
```

- Inside the container, the podman host is the bridge gateway `172.19.0.1`, so `CROWDSEC_API_URL=http://172.19.0.1:8080/`. (Alternative: `host.containers.internal`, which podman also maps to the gateway on a rootful bridge network.)
- Keep `enable_hard_fails` commented out while bringing this up so Caddy starts even when the LAPI isn't reachable yet; the bouncer then streams decisions every `ticker_interval` (60s by default) once connectivity works.
- Caddy writes structured JSON access logs to stdout (`access_log` snippet imported by every site fragment), which Podman forwards to journald. On the host, install the CrowdSec collections (`cscli collections install crowdsecurity/caddy crowdsecurity/http-dos crowdsecurity/http-extended-context crowdsecurity/linux-lpe`):
  - `crowdsecurity/caddy` — `caddy-logs` parser plus `base-http-scenarios`/`http-cve` HTTP detections.
  - `crowdsecurity/http-dos` — four HTTP L7 DoS scenarios (cache bypass, random URI, UA switching, invalid HTTP versions).
  - `crowdsecurity/http-extended-context` — adds `target_fqdn` to HTTP alert context.
  - `crowdsecurity/linux-lpe` — `pkexec`/segfault parsers plus CVE-2021-4034 and CVE-2023-4911.
- Add host acquisition drop-ins under `/etc/crowdsec/acquis.d/` and reload CrowdSec (`crowdsec -t && systemctl reload crowdsec`); the updater does not manage CrowdSec config:

```yaml
# /etc/crowdsec/acquis.d/caddy.yaml
source: journalctl
journalctl_filter:
  - "_SYSTEMD_UNIT=caddy.service"
labels:
  type: syslog
```

```yaml
# /etc/crowdsec/acquis.d/linux-lpe-kernel.yaml
source: journalctl
journalctl_filter:
  - "_TRANSPORT=kernel"
labels:
  type: syslog
```

```yaml
# /etc/crowdsec/acquis.d/linux-lpe-pkexec.yaml
source: journalctl
journalctl_filter:
  - "SYSLOG_IDENTIFIER=pkexec"
labels:
  type: syslog
```

- Confirm `cscli metrics show acquisition` lists the journald sources with parsed lines and `cscli collections list` shows all four collections enabled.

### Coraza WAF (OWASP CRS, detection-only)

The custom Caddy image embeds [Coraza](https://github.com/corazawaf/coraza-caddy) (`github.com/corazawaf/coraza-caddy/v2` v2.7.1, pinned by tag + immutable commit in `refs.txt` and reported in the image labels) together with the OWASP Core Rule Set 4.31.0 it ships. There is no separate WAF container, no CRS volume, and no rule sync — the rules live in the binary.

`Caddy/Caddyfile` defines the shared `(waf_detection)` snippet; each of the seven production site fragments (`auth`, `searxng`, `invidious`, `comet`, `vpn`, `wiki`, `todo`) imports it inside its `route` immediately **after** `crowdsec`, so CrowdSec stays the first layer and Coraza inspects every request the bouncer allows (including trusted/admin traffic). The smoke-test examples `hello.conf`/`whoami.conf` are not deployed and do not import it:

```caddyfile
route {
    crowdsec
    import waf_detection
    # ... existing site matchers / reverse_proxy
}
```

The snippet runs `SecRuleEngine DetectionOnly` (rule matches are logged, nothing is ever blocked) and `SecAuditEngine Off` (no body-bearing audit log — detection-only logging must not become a sensitive-data sink).

**Two-stage rollout.** The image/module stage must be deployed first: merge the `refs.txt`/Dockerfile/workflow changes, let CI build the image and commit the digest pin, and let the updater reconcile the host — verify with `podman exec caddy caddy list-modules | grep http.handlers.waf` — before the activation config (snippet + imports) reaches `main`. As a mechanical backstop, `homelab-update.sh` validates the staged `Caddyfile`/`sites/` with the freshly pulled pinned image (`caddy validate` in a throwaway container) **before** any backup, file change, or restart, so a WAF configuration can never reach an image without the module. The updater script does not self-update: reinstall `/usr/local/bin/homelab-update.sh` after the commit that adds the preflight guard lands on `main`.

**journald rate-limit override (host-managed).** CRS can emit many rule-match lines per request; journald's default per-service rate limit could drop both the WAF findings and the JSON access logs the host CrowdSec agent parses. Install `deploy/caddy-journald-rate-limit.conf` as `/etc/systemd/system/caddy.service.d/30-coraza-log-rate.conf`, then `systemctl daemon-reload && systemctl restart caddy.service`. The updater does not copy or manage this file. Afterwards confirm acquisition still works: `cscli metrics show acquisition` lists the caddy journald source, and normal traffic keeps producing access logs in `journalctl -u caddy.service`.

**Log review and tuning (detection-only window).**

```sh
journalctl -u caddy.service -o cat --since -24h | grep -E '\[id "[0-9]+"\]'
journalctl -u caddy.service -o cat --since -7d | grep -E 'WAF rule|Coraza|\[id "[0-9]+"\]'
```

- No site-specific CRS exclusions without a legitimate request example **and** the matched rule ID: record rule ID, hostname, path, HTTP method, and why the request was legitimate before changing rules.
- Do not disable a broad CRS category based on one event; prefer narrow, evidence-backed exclusions; keep CRS default parity where possible so later enforcement is predictable.
- Review login/admin paths first: rule-match logs can include truncated matched-data fragments (e.g. POST fields); tune the specific rule/path rather than turning off body inspection globally.

**Rollback** is configuration-only: remove the `import waf_detection` lines (or restore the previous fragments) and let the updater restart Caddy; the image module is inert when unconfigured. During the observation window the scheduled reference workflow holds the two `caddy-coraza-waf*` refs constant (frozen by `tests/test-caddy-coraza-build.sh`) so the false-positive baseline is measured against one CRS version; unfreeze after the enforcement decision.

### Kernel settings for HTTP/3 (QUIC)

Caddy serves HTTP/3 on 443/udp; the kernel defaults for the UDP buffers are too small. Add to `/etc/sysctl.conf` on the host and reboot or `sysctl -p`:

```sh
net.core.rmem_max=2500000
net.core.wmem_max=2500000
```

## Verification checklist (fresh server, first bring-up)

Run these on the host, in order. Assumes only the quadlets above are deployed and the CrowdSec agent is already installed on the host (from the "Crowdsec für SSH etc." work).

1. Deploy and start, in dependency order: follow [First-time deployment](#first-time-deployment) exactly (including filling in `/etc/caddy/.env` and creating the Pocket ID, Invidious, Comet, Wiki.js, and wg-portal Podman secrets and WireGuard NAT/sysctl files), then continue below.

2. DNS at INWX: create A and AAAA records for `auth.altmann.it`, `searx.altmann.it`, `yt.altmann.it`, `comet.altmann.it`, `vpn.altmann.it`, and `wiki.altmann.it` (and any other production site hostnames): A → `<server public IPv4>` and AAAA → the server's stable public IPv6 address (on this host `2a01:4f8:c014:c23b::1`). Do not use the `smart-ipv6-rotator` random address for AAAA. Note that the wildcard `*.altmann.it` A record points elsewhere; explicit service A records override it (there is no wildcard AAAA record). Under the
   global `acme_dns inwx` config, issuance uses the DNS-01 challenge, so TLS works
   **without** port 80 open; but port 80/443 must be open for serving traffic on both IPv4 and IPv6
   (`ufw allow 80/tcp && ufw allow 443/tcp && ufw allow 443/udp`, with IPv6 enabled, or equivalent
   `ip6tables`/nftables rules).

2b. IPv6 ingress checks:

```sh
# From an external IPv6-capable network (after DNS propagation):
curl -6 -I https://auth.altmann.it/
getent ahosts auth.altmann.it | grep ':'   # or query AAAA with dig/DoH

# On the host: both IPv4 and IPv6 bindings should be present.
podman inspect caddy --format '{{json .HostConfig.PortBindings}}'
ss -lntup | grep -E ':(80|443)\b'
curl --noproxy '*' -6 -sS -o /dev/null -w '%{http_code}\n' \
  --resolve auth.altmann.it:443:[2a01:4f8:c014:c23b::1] https://auth.altmann.it/
```

3. Config sanity check before diving into logs:

```sh
podman exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
podman exec caddy caddy list-modules | grep -E "inwx|crowdsec|waf"   # modules built in (INWX DNS, CrowdSec bouncer, Coraza WAF handler)
```

4. TLS via INWX — watch issuance in the logs and on disk:

```sh
journalctl -u caddy -f | grep -iE "acme|certificate"
podman exec caddy ls /data/caddy/certificates/acme-v02.api.letsencrypt.org-directory/
```

5. Pocket ID checks:

```sh
curl -sS -o /dev/null -w 'auth page=%{http_code}\n' https://auth.altmann.it/
curl -sS -o /dev/null -w 'auth healthz=%{http_code}\n' https://auth.altmann.it/healthz   # expect 204
podman healthcheck run pocket-id
podman inspect pocket-id --format 'health={{.State.Health.Status}} readonly={{.HostConfig.ReadonlyRootfs}} ports={{json .HostConfig.PortBindings}}'
pid=$(podman inspect pocket-id --format '{{.State.Pid}}')
grep -E '^(Uid|Gid|CapEff|NoNewPrivs):' /proc/$pid/status   # CapEff must be 0000000000000000
stat -c '%u:%g %a %s' /proc/$pid/root/run/secrets/encryption_key   # 65532:65532 400 44
```

   - `podman ps` must show port mappings only for `caddy` (`80`, `443/tcp`, `443/udp`); `pocket-id`, `searxng` (and any optional test containers) publish no host ports.
   - From the LAN/VPN or an allowlisted home-admin IP, `https://auth.altmann.it/signup/setup` is available for creating the first admin account; from any other public/non-private IP both `/api/admin/*` and `/api/signup/setup` return HTTP 403 from Caddy.
   - Pocket ID logs (`podman logs pocket-id`) should show no encryption-key errors and no outbound analytics/version/icon/MDS calls. The empty `MAXMIND_LICENSE_KEY` warning is expected.
   - From a public path, Pocket ID request logs should show your real client IP in `ip=...` (not the Caddy container IP), confirming `TRUST_PROXY=172.19.0.2,fd19:7e57:0:1::2` and Caddy's `X-Real-IP`/`X-Forwarded-For` handling.

6. SearXNG checks:

```sh
podman healthcheck run searxng
podman inspect searxng --format 'health={{.State.Health.Status}} readonly={{.HostConfig.ReadonlyRootfs}} ports={{json .HostConfig.PortBindings}} user={{.Config.User}}'
curl -sS -o /dev/null -w 'searx page=%{http_code}\n' https://searx.altmann.it/
curl -sS -o /dev/null -w 'searx healthz=%{http_code}\n' https://searx.altmann.it/healthz   # expect 200
podman exec searxng wget -q --spider http://127.0.0.1:8080/healthz && echo internal-health-ok
```

   - `searxng` runs as UID/GID `977`, has a read-only rootfs and no Linux capabilities, publishes no host ports, and resolves on `caddynet` as `searxng` (Caddy proxies `searxng:8080`). Its `settings.yml` is generated on first start in the `searxng_config` volume with a random `secret_key`.
   - DuckDuckGo workaround and instance contact link: the legacy `duckduckgo` engine (no-JS `html.duckduckgo.com`) returns CAPTCHA/403 from this server's Hetzner IP, so `searxng_config`'s `settings.yml` disables it and enables the browser-style `duckduckgo web` engine instead; `general.contact_url` points at the maintainer's blog (`https://mark.altmann.it`), rendered as the "Contact instance maintainer" link and required by the Wikipedia/Wikidata/OSM engines. If `searxng_config` is ever recreated, re-add these blocks to `settings.yml` and restart `searxng.service`:

```yaml
general:
  contact_url: "https://mark.altmann.it"

engines:
  - name: duckduckgo
    disabled: true
  - name: duckduckgo web
    disabled: false
```

   - Expected first-boot log noise: Tor engines (`ahmia`, `torch`) are skipped until configured with a Tor proxy; search still works via the default engines.

7. Invidious checks:

```sh
podman healthcheck run invidious-db
podman healthcheck run invidious-companion
podman healthcheck run invidious
podman inspect invidious --format 'health={{.State.Health.Status}} readonly={{.HostConfig.ReadonlyRootfs}} ports={{json .HostConfig.PortBindings}} user={{.Config.User}}'
podman inspect invidious-companion --format 'health={{.State.Health.Status}} readonly={{.HostConfig.ReadonlyRootfs}} ports={{json .HostConfig.PortBindings}} user={{.Config.User}}'
podman inspect invidious-db --format 'health={{.State.Health.Status}} readonly={{.HostConfig.ReadonlyRootfs}} ports={{json .HostConfig.PortBindings}} user={{.Config.User}}'
curl -sS -o /dev/null -w 'yt stats=%{http_code}\n' https://yt.altmann.it/api/v1/stats   # expect 200
curl -sS -o /dev/null -w 'yt companion auth=%{http_code}\n' https://yt.altmann.it/companion/youtubei/v1/player   # expect 401
curl -sS --max-time 30 -o /dev/null -w 'yt video=%{http_code}\n' 'https://yt.altmann.it/api/v1/videos/jNQXAC9IVRw'   # expect 200
podman secret ls   # invidious-db-password, invidious-companion-key, invidious-config
```

   - `invidious-db`, `invidious-companion`, and `invidious` publish no host ports; only `caddy` publishes `80`, `443/tcp`, `443/udp`. They run as `999:999`, `10001:65533`, and `1000:1000` respectively, with read-only rootfs and all capabilities dropped.
   - `invidious-db` resolves as `invidious-db:5432` on `caddynet`; Invidious reads its merged config from the mounted secret `/run/secrets/config.yml` (`INVIDIOUS_CONFIG_FILE`), and companion receives `SERVER_SECRET_KEY` from the `invidious-companion-key` secret. The public `/companion/*` route on Caddy must proxy to `invidious-companion:8282`, matching `public_url`/`private_url` in `/etc/invidious/config.yml`.
   - `check_tables: true` should create the Invidious tables on first start (check `podman exec invidious-db psql -U invidious -d invidious -Atc "\dt"`). The `invidious_db_data` volume is owned by `999:999` and `invidious_companion_cache` by `10001:65533`. `invidious.service` restarts hourly (`RuntimeMaxSec=1h`); a brief restart cycle in `journalctl -u invidious` is expected.

8. Comet checks:

```sh
podman healthcheck run comet-db
podman healthcheck run comet
podman inspect comet --format 'health={{.State.Health.Status}} readonly={{.HostConfig.ReadonlyRootfs}} ports={{json .HostConfig.PortBindings}} user={{.Config.User}}'
podman inspect comet-db --format 'health={{.State.Health.Status}} readonly={{.HostConfig.ReadonlyRootfs}} ports={{json .HostConfig.PortBindings}} user={{.Config.User}}'
curl -fsS https://comet.altmann.it/health   # expect {"status":"ok"}
# From LAN/VPN or an allowlisted home-admin IP (this loopback check counts as private):
curl -sS -o /dev/null -w 'comet admin=%{http_code}\n' --resolve comet.altmann.it:443:127.0.0.1 https://comet.altmann.it/admin   # expect 200 login page
curl -sS -o /dev/null -w 'comet configure=%{http_code}\n' --resolve comet.altmann.it:443:127.0.0.1 https://comet.altmann.it/configure   # expect 200 login page
# From any non-trusted public IP, /admin* and /configure* must return 403 from Caddy.
token=$(podman secret inspect --showsecret --format '{{.SecretData}}' comet-public-api-token)
curl -fsS --resolve comet.altmann.it:443:127.0.0.1 "https://comet.altmann.it/s/${token}/torznab/api?t=caps" | grep -q '<caps>'
unset token
podman stats --no-stream   # initial Comet + PostgreSQL expected around 300-500 MB idle
```

   - `comet-db` and `comet` publish no host ports; only `caddy` publishes `80`, `443/tcp`, `443/udp`. They run as `70:70` and `65532:65532` respectively, with read-only rootfs and all capabilities dropped.
   - Comet uses PostgreSQL at `comet-db:5432` (configured through the `comet-db-url` secret), reads non-secret runtime settings from `/etc/comet/comet.env`, and receives the dashboard, configure-page, and API-token credentials from Podman secrets. `/admin*` and `/configure*` are restricted at Caddy to private client ranges plus the explicit home-admin IP allowlist and also require their configured passwords; API endpoints require the `/s/<token>` prefix.
   - First startup runs schema migrations and creates `/app/data` in `comet_data`; `comet_db_data` stores PostgreSQL 18's versioned data directory. Both volumes must be backed up together with the Comet secrets.
   - The initial configuration keeps `FASTAPI_WORKERS=1`, `EXECUTOR_MAX_WORKERS=1`, the background scraper/DMM/CometNet/debrid proxy disabled, and only the public Torrentio, Zilean, BitMagnet, and MediaFusion scrapers enabled. After a normal search/request, verify from Sonarr/Radarr/Prowlarr using the Torznab URL from the upstream integration guide.

9. WireGuard / wg-portal checks:

```sh
podman healthcheck run wg-portal
podman inspect wg-portal --format 'health={{.State.Health.Status}} readonly={{.HostConfig.ReadonlyRootfs}} net={{.HostConfig.NetworkMode}} caps={{.HostConfig.CapAdd}} ports={{json .HostConfig.PortBindings}}'
ss -lntp | grep '172.19.0.1:8888'   # UI bound only to the caddynet gateway
ss -lunp | grep ':51820'            # wg-portal WireGuard on host UDP 51820 (after wg0 exists)
sysctl net.ipv4.ip_forward net.ipv6.conf.all.forwarding
nft list table inet wireguard
# Loopback counts as a private client for Caddy's vpn.altmann.it allowlist:
curl -sS -o /dev/null -w 'vpn app=%{http_code}\n' --resolve vpn.altmann.it:443:127.0.0.1 https://vpn.altmann.it/app/   # expect 200
curl -sS -o /dev/null -w 'vpn root=%{http_code}\n' --resolve vpn.altmann.it:443:127.0.0.1 https://vpn.altmann.it/      # expect 301 -> /app
# From any non-trusted public IP, https://vpn.altmann.it/ must return 403 from Caddy.
podman secret ls   # includes the five wg-portal-* secrets
```

   - `wg-portal` uses host networking (`net=host`), has no published ports, runs read-only with only `CAP_NET_ADMIN`, and binds its UI to `172.19.0.1:8888` (not `0.0.0.0`). Its Prometheus listener stays on `127.0.0.1:8787`. The web UI is reachable only through Caddy at `vpn.altmann.it`, which returns 403 unless the client is in a private range, `10.8.0.0/24`/`fd10:8::/64`, or the home-admin IP allowlist.
   - wg-portal state lives in the `wg_portal_data` volume and is encrypted with `wg-portal-encryption-passphrase`; back up both. Host NAT rules and forwarding sysctls are managed outside the GitOps updater. Confirm a WireGuard handshake and full-tunnel egress from an external client after creating `wg0` and a peer in the portal.

10. Wiki.js checks:

```sh
podman healthcheck run wiki-db
podman healthcheck run wiki
podman inspect wiki --format 'health={{.State.Health.Status}} readonly={{.HostConfig.ReadonlyRootfs}} ports={{json .HostConfig.PortBindings}} user={{.Config.User}}'
podman inspect wiki-db --format 'health={{.State.Health.Status}} readonly={{.HostConfig.ReadonlyRootfs}} ports={{json .HostConfig.PortBindings}} user={{.Config.User}}'
curl -sS -o /dev/null -w 'wiki live=%{http_code}\n' https://wiki.altmann.it/_live    # expect 200
curl -sS -o /dev/null -w 'wiki ready=%{http_code}\n' https://wiki.altmann.it/_ready  # expect 200
podman secret ls   # includes wiki-db-password
# From an external non-trusted IP: /_admin, /_api/groups, /_terminal, /_scim and /_api/system/* (except GET /_api/system/flags) must return 403; / and /login must return 200.
# MCP/OAuth are public: POST /_mcp without a token returns 401 with a WWW-Authenticate resource-metadata URL; OAuth discovery returns 200.
# From LAN/VPN or an allowlisted home-admin IP: https://wiki.altmann.it/_admin loads.
```

   - `wiki-db` and `wiki` publish no host ports; only `caddy` publishes `80`, `443/tcp`, `443/udp`. They run as `70:70` and `1000:1000` respectively, read-only with all capabilities dropped, writable tmpfs/volumes as listed in the quadlet inventory.
   - `wiki` uses PostgreSQL at `wiki-db:5432` with the password from the `wiki-db-password` secret (`DB_PASS_FILE=/run/secrets/db_password`). First startup runs schema migrations (allow up to the 300s unit start timeout); content lives in PostgreSQL and uploads in `wiki_data`. Complete the first-run setup in [Wiki.js (wiki.altmann.it)](#wikijs-wikialtmannit) before user onboarding.
   - Vikunja equivalents: `podman healthcheck run vikunja-db`, `podman healthcheck run vikunja`, `curl -sS -o /dev/null -w 'todo health=%{http_code}\n' https://todo.altmann.it/health` (expect 200). `vikunja-db`/`vikunja` publish no host ports and run read-only as `70:70`/`1000:1000`. From an external non-trusted IP, `/admin` and `/api/v1/admin/overview` must return 403 from Caddy while `/` and `/health` return 200; from LAN/VPN or an allowlisted IP the admin APIs are reachable. Confirm a `vikunja-users` Pocket ID login works and that an attachment persists across a `vikunja.service` restart. See [Vikunja (todo.altmann.it)](#vikunja-todoaltmannit).

11. CrowdSec bouncer connectivity (container → host LAPI):

```sh
cscli bouncers list                  # active caddy row (caddy or caddy@<ip>): "Last pull" must advance (~60s ticker)
podman logs caddy --since 5m 2>&1 | grep -E 'crowdsec.*(started|decision store populated)'
```

   - Caddy's admin endpoint is disabled in the Caddyfile (`admin off`), so `caddy crowdsec ping` / `caddy crowdsec check` (which call the local admin API on `localhost:2019`) are intentionally unavailable. Use `cscli bouncers list` and the live ban test below instead.

12. End-to-end ban test (proves the bouncer actually blocks). Ban your own workstation IP
    temporarily, expect an HTTP 403, then remove the decision (allow up to the ~60s ticker interval for removal to propagate):

```sh
cscli decisions add --ip <your-home-ip> -d 10m
curl -I https://auth.altmann.it/    # expect HTTP 403 Forbidden
cscli decisions remove --ip <your-home-ip>
```

13. Optional LAPI hardening check after step 12 passes: from an outside network confirm
    port 8080 is not reachable (`nc -zv <server-ip> 8080` should fail).

## Automated image updates & host deployment (GitOps)

`main` is the desired state and is always fully digest-pinned; the server polls it and reconciles:

1. Upstream Caddy or module versions change → `trigger-image-build.yml` updates `refs.txt` and dispatches `docker-image.yml`, which builds, pushes, and pins the new image digest in the quadlets.
2. Upstream Pocket ID / SearXNG / PostgreSQL / Invidious Companion / Comet / Wiki.js / Vikunja / wg-portal images change → Dependabot opens a PR against `Caddy/quadlets/Containerfile`; after auto-merge, `sync-quadlet-images.yml` copies the new references into the `*.container` quadlets. Dependabot ignores PostgreSQL semver-major updates (`library/postgres`) because major versions need a manual dump/restore; patch/minor updates remain automatic. Invidious's arm64 tag is updated manually in `Caddy/quadlets/Containerfile` when a new upstream build is needed, then synced with `scripts/quadlet-images.py`.
3. On the server, `homelab-update.timer` runs `deploy/homelab-update.sh` every 30 minutes: fetch `main` → refuse PostgreSQL major image changes on existing DB quadlets before doing anything → pull the exact pinned images (before touching any file) → validate the staged `Caddyfile`/site fragments with the freshly pulled pinned image when any Caddy config changed (abort before any file change if the image cannot parse it — this keeps WAF configuration from reaching an image without the module) → run the wiki backup guard when `wiki-db.container`/`wiki.container` changed on an existing deployment and the vikunja backup guard when `vikunja-db.container`/`vikunja.container` changed on an existing deployment → copy managed files (`Caddyfile`, production site fragments, production quadlets) → restart only the services whose files changed (Invidious DB/companion/app and Comet/Wiki.js/Vikunja DB-before-app order, other upstreams first, Caddy then wg-portal last) → verify (`systemctl is-active`, then the public health endpoints including `yt.altmann.it`, `comet.altmann.it`, `wiki.altmann.it` `/_live`+`/_ready`, `todo.altmann.it/health`, and `vpn.altmann.it`). If verification fails, the previous files are restored, the affected services are restarted again (rollback), and the run exits non-zero. Wiki.js and Vikunja schema migrations are irreversible, so never rely on rollback for schema changes: restore the pre-upgrade dump plus the previous image instead.

### Installing the updater (one time)

```sh
install -m 755 deploy/homelab-update.sh /usr/local/bin/homelab-update.sh
install -m 644 deploy/homelab-update.service deploy/homelab-update.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now homelab-update.timer
systemctl start homelab-update.service   # first run reconciles and records the current revision
```

### Day-to-day operations

```sh
systemctl start homelab-update.service            # deploy now instead of waiting for the timer
journalctl -u homelab-update.service -e           # what the last run did (pulls, restarts, health, rollback)
cat /etc/homelab/deployed-rev                     # revision currently deployed
ls /etc/homelab/backup/                           # previous file states (newest 5 kept) for manual rollback
ls /etc/homelab/wiki-dumps/                       # retained pre-upgrade Wiki.js DB dumps (mode 600)
ls /etc/homelab/vikunja-dumps/                    # retained pre-upgrade Vikunja DB dumps (mode 600)
```

### Notes and limitations

- Changes to `deploy/homelab-update.sh` itself are not self-applied: after a commit that changes the updater script, reinstall it on the server (`install -m 755 deploy/homelab-update.sh /usr/local/bin/homelab-update.sh`) before the next run. Changes to managed config files and quadlets are applied automatically.
- The updater only manages `Caddyfile`, the production site fragments (`auth.conf`, `searxng.conf`, `invidious.conf`, `comet.conf`, `vpn.conf`, `wiki.conf`, `todo.conf`), and the production quadlets (`caddy.container`, `pocket-id.container`, `searxng.container`, `invidious-db.container`, `invidious-companion.container`, `invidious.container`, `comet-db.container`, `comet.container`, `wiki-db.container`, `wiki.container`, `vikunja-db.container`, `vikunja.container`, `wg-portal.container`, `caddynet.network`). It never touches `/etc/caddy/.env`, `/etc/pocket-id/`, `/etc/invidious/`, `/etc/comet/`, `/etc/wiki/`, `/etc/vikunja/`, `/etc/wg-portal/`, `/etc/wireguard/`, Podman secrets, the Hetzner Cloud Firewall or any host firewall/nftables rules, CrowdSec, the host-managed Caddy journald override (`/etc/systemd/system/caddy.service.d/`), or sysctl settings. The `whoami`/`hello` smoke-test examples are deliberately not deployed.
- Wiki.js backup guard: when `wiki-db.container` or `wiki.container` differs from `main` on an existing deployment, `homelab-update.sh` dumps the database with `podman exec wiki-db pg_dump -U wiki -d wiki -Fc` to `/etc/homelab/wiki-dumps/` (mode `600`, retained and never pruned) before touching any managed file or restarting any service. If the dump fails or is empty the run aborts before any file changes; the guard is skipped only on a first deployment (no deployed `wiki-db.container` yet). Wiki.js schema migrations are irreversible, so never rely on updater rollback for schema changes: restore the pre-upgrade dump and the previous image instead.
- Vikunja backup guard: the same guard exists for Vikunja (`podman exec vikunja-db pg_dump -U vikunja -d vikunja -Fc` to `/etc/homelab/vikunja-dumps/`, mode `600`, retained) when `vikunja-db.container` or `vikunja.container` differs from `main` on an existing deployment; it aborts before any file change on a failed/empty dump and is skipped only on a first deployment. It dumps the database only — attachments in the `vikunja_files` volume are covered by the off-host backup, so restore both together with the previous image pin.
- PostgreSQL major upgrades: `comet-db`, `wiki-db`, `vikunja-db`, and `invidious-db` reject data directories from another major version at startup, so the updater refuses any PostgreSQL major image change before pulling or modifying files, and Dependabot ignores semver-major PostgreSQL updates. Follow [PostgreSQL major upgrades](#postgresql-major-upgrades) instead.
- A change to `caddynet.network` is never applied automatically (a bridge cannot be re-created while containers are attached). The run fails loudly instead and prints the manual steps. After installing the updated `caddynet.network`, run `systemctl daemon-reload` and recreate the network so the updater can continue.
- GHCR access: the custom Caddy package is currently **public**, so the server pulls it anonymously. If you change it to private, either restore public visibility or store a read credential on the server:
  `podman login --authfile /etc/containers/auth.json ghcr.io -u <user>` with a classic PAT that has `read:packages`, then `chmod 600 /etc/containers/auth.json`. Without access the updater fails before changing anything.
- With Dependabot auto-merge enabled, image updates reach the server without human review; health checks plus rollback are the safety net. If you prefer reviewing image updates manually, restrict `dependabot-auto-merge.yml` (or remove the `docker` group from it).

### PostgreSQL major upgrades

PostgreSQL major versions (`17`, `18`, `19`, ...) use incompatible data directories. Do not rely on the updater or hand-edit a DB quadlet to jump majors: `homelab-update.sh` will refuse it and Dependabot ignores semver-major `library/postgres` updates. Upgrade manually with a dump/restore into a fresh named volume, keeping the old volume until verified.

Example for `comet-db` (use the corresponding app service, database/user, and volume for `wiki-db`/`vikunja-db`/`invidious-db` from `Caddy/quadlets/`):

First merge the quadlet change on `main`: update `Image=` to the new major digest with `python3 scripts/quadlet-images.py set comet-db.container <new-ref>` and point `Volume=` at a fresh named volume (for example `comet_db_data_pg19:/var/lib/postgresql:U`; PostgreSQL 18+ expects `/var/lib/postgresql`, not `/var/lib/postgresql/data`).

```sh
# 1. Pause automatic updates and stop the app (keep the old DB running for the dump).
systemctl stop homelab-update.timer comet.service

# 2. Dump and verify the archive.
mkdir -p /etc/homelab/pg-dumps && chmod 700 /etc/homelab/pg-dumps
dump=/etc/homelab/pg-dumps/comet-pg18-$(date -u +%Y%m%dT%H%M%SZ).dump
podman exec comet-db pg_dump -U comet -d comet -Fc > "$dump"
chmod 600 "$dump"
podman exec -i comet-db pg_restore --list < "$dump" >/dev/null

# 3. Fetch the merged quadlet from main, stop the old database, install/start the new one.
git -C /opt/homelab fetch origin main
git -C /opt/homelab checkout --detach origin/main
systemctl stop comet-db.service
install -m 644 /opt/homelab/Caddy/quadlets/comet-db.container /etc/containers/systemd/comet-db.container
systemctl daemon-reload
systemctl start comet-db.service
# Wait until: podman inspect comet-db --format '{{.State.Health.Status}}' -> healthy

# 4. Restore into the new empty database, then start the app.
podman exec -i comet-db pg_restore -U comet -d comet --exit-on-error < "$dump"
systemctl start comet.service

# 5. Verify the app, then re-enable the updater and reconcile the revision once.
systemctl start homelab-update.timer
systemctl start homelab-update.service
```

After verification, remove the old volume manually if no rollback copy is needed. Repeat for `wiki-db` (`wiki`/`wiki`) and `invidious-db` (`invidious`/`invidious`), using a fresh volume name per major (for example `invidious_db_data_pg19:/var/lib/postgresql:U`; the old PG17 volume is mounted at `/var/lib/postgresql/data`).

## Inbound IPv6 (client access)

Caddy publishes `80/tcp`, `443/tcp`, and `443/udp` on both IPv4 (`0.0.0.0`) and IPv6 (`[::]`) in `Caddy/quadlets/caddy.container`. Upstream containers remain reachable only on `caddynet` with no published ports; Caddy terminates TLS and proxies them.

For every production hostname, INWX has both an A record (stable public IPv4) and an AAAA record pointing to the server's **stable** public IPv6 address from its routed `/64` (on this host `2a01:4f8:c014:c23b::1`). The production AAAA records are `auth.altmann.it`, `searx.altmann.it`, `yt.altmann.it`, `comet.altmann.it`, `vpn.altmann.it`, and `wiki.altmann.it` (TTL 300). Never point AAAA at the `smart-ipv6-rotator` random address: that address rotates for outbound YouTube egress and is not an inbound endpoint.

The host must allow inbound 80/tcp, 443/tcp, and 443/udp for Caddy on both IPv4 and IPv6 (UFW with IPv6 enabled, or equivalent `ip6tables`/nftables rules), and inbound UDP `51820` on both IPv4 and IPv6 for the WireGuard tunnel (already allowed in the Hetzner Cloud Firewall). Caddy's `private_ranges` and explicit allowlist restrictions apply to IPv6 clients as well; the explicit home-admin allowlists in `Caddy/sites/auth.conf`, `Caddy/sites/comet.conf`, `Caddy/sites/vpn.conf`, and `Caddy/sites/wiki.conf` include both the home IPv4 `/32` and home IPv6 `/128` entries, and the admin/VPN allowlists include the WireGuard peer subnets `10.8.0.0/24` and `fd10:8::/64`. Update the home entries if your ISP changes either address.

## IPv6 rotation for YouTube

### How it works

The rotating address is for outbound Google/YouTube requests only; inbound service DNS uses the stable IPv6 address described in [Inbound IPv6 (client access)](#inbound-ipv6-client-access). Never create AAAA records for the rotator address.

The host has a routed public IPv6 `/64` (`2a01:4f8:c014:c23b::/64`). Invidious/Companion reach Google over IPv6 and the host-side [smart-ipv6-rotator](https://docs.invidious.io/ipv6-rotator/) adds a random preferred address from that `/64` plus policy routes for Google's IPv6 ranges, rotating it twice daily and at boot. `caddynet` is dual-stack; containers use private ULAs and NAT66. The rotator address must stay preferred (no `--not-preferred`): Netavark's IPv6 masquerade selects the interface's preferred address, so container egress uses the rotated public IPv6 until the next rotation. `force_resolve: ipv6` is set in `/etc/invidious/config.yml`.

The timer uses `--cron` (skips the per-run reachability test) without `--not-preferred`. Keeping the random address preferred is required for Podman/Netavark IPv6 masquerading: its `masquerade` rule rewrites container egress to the interface's preferred address, so this also makes outbound container and host traffic use the rotated address until the next rotation. Check it with:

```sh
systemctl status smart-ipv6-rotator.timer smart-ipv6-rotator.service
journalctl -u smart-ipv6-rotator.service -e
ip -6 -o addr show dev eth0 scope global
# Google ranges should have metric-1 routes via the rotator's random address:
ip -6 route show dev eth0 | grep 'metric 1 '
cat /tmp/smart-ipv6-rotator.json
```

The rotator only addresses YouTube's IP-based blocking; it does not replace fixes for Companion PO-token/SABR issues (currently `iv-org/invidious-companion#413`, with PRs #416/#417 still open).

### Fresh-server setup

Host-managed; not applied by `homelab-update.sh`:

```sh
# 1. Install the pinned rotator and its Python dependencies in an isolated venv.
#    Fedora's python3-pyroute2 is too old; upstream requires pyroute2 >= 0.9.1.
dnf install -y python3-pip
git clone https://github.com/iv-org/smart-ipv6-rotator /opt/smart-ipv6-rotator
git -C /opt/smart-ipv6-rotator checkout b9cf1f56c86dc8c8269d1f881c34ff88e43611ff
python3 -m venv /opt/smart-ipv6-rotator/.venv
/opt/smart-ipv6-rotator/.venv/bin/pip install --no-cache-dir 'pyroute2>=0.9.1' requests

# 2. Install the systemd service/timer from this repo.
install -m 644 deploy/smart-ipv6-rotator.service deploy/smart-ipv6-rotator.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable smart-ipv6-rotator.timer

# 3. Validate once manually (non-cron mode verifies the new source address),
#    then start the timer for boot + twice-daily rotation. On a long-running
#    system OnBootSec can trigger one immediate second rotation; that is harmless.
/opt/smart-ipv6-rotator/.venv/bin/python /opt/smart-ipv6-rotator/smart-ipv6-rotator.py run \
  --interface=eth0 --gateway=fe80::1 \
  --ipv6range=2a01:4f8:c014:c23b::/64 --log-level=INFO
systemctl start smart-ipv6-rotator.timer
```

For Invidious, add `force_resolve: ipv6` to `/etc/invidious/config.yml`, refresh the Podman secret (`podman secret create --replace invidious-config /etc/invidious/config.yml`), and restart `invidious.service`. Pocket ID must trust Caddy's static IPv6 address as well: set `TRUST_PROXY=172.19.0.2,fd19:7e57:0:1::2` in `/etc/pocket-id/pocket-id.env` (matching `Caddy/quadlets/pocket-id.env.tmpl`) and restart `pocket-id.service`.

`/tmp/smart-ipv6-rotator.json` and the random address/routes are recreated by the timer after reboot. To clean up manually: `/opt/smart-ipv6-rotator/.venv/bin/python /opt/smart-ipv6-rotator/smart-ipv6-rotator.py clean`.

### Migrating caddynet to dual-stack

To enable IPv6 on an existing single-stack `caddynet` (brief downtime; the updater refuses network changes), install the updated quadlets and Pocket ID env first, then stop all containers, remove and recreate the network, and start services in dependency order:

```sh
# Install updated quadlets (including the dual-stack caddynet.network) from this repo.
install -m 644 Caddy/quadlets/*.container Caddy/quadlets/caddynet.network /etc/containers/systemd/
# Update /etc/pocket-id/pocket-id.env as described above, then:
systemctl stop caddy.service comet.service comet-db.service \
  invidious.service invidious-companion.service invidious-db.service \
  searxng.service pocket-id.service
systemctl stop caddynet-network.service 2>/dev/null || true
podman network rm caddynet
systemctl daemon-reload
systemctl start caddynet-network.service
systemctl start pocket-id.service searxng.service invidious-db.service \
  invidious-companion.service invidious.service comet-db.service comet.service
systemctl start caddy.service
```

## Security notes

- DO NOT commit secrets. Keep `.env` local or use a secrets manager or Podman secrets. The Pocket ID encryption key lives only in the Podman secret `pocket-id-encryption-key`; back it up securely and never put it in `/etc/pocket-id/pocket-id.env` or Git. Invidious DB/config/companion secrets live only in Podman secrets (`invidious-db-password`, `invidious-config`, `invidious-companion-key`); `invidious_companion_key` must match the companion secret and be exactly 16 alphanumeric characters. Comet credentials live only in Podman secrets (`comet-db-password`, `comet-db-url`, `comet-admin-password`, `comet-configure-password`, `comet-public-api-token`); `/etc/comet/comet.env` contains only non-secret runtime configuration and is host-managed. wg-portal secrets live only in Podman secrets (`wg-portal-encryption-passphrase`, `wg-portal-session-secret`, `wg-portal-csrf-secret`, `wg-portal-admin-password`, `wg-portal-oidc-client-secret`); the host-managed `/etc/wg-portal/config.yml` contains no plaintext secrets and is rendered by wg-portal's environment substitution. Wiki.js's database password lives only in the Podman secret `wiki-db-password` (mounted at `/run/secrets/db_password`, read via `DB_PASS_FILE`); `/etc/wiki/wiki.env` is host-managed and contains only non-secret runtime settings plus the temporary first-boot admin seed removed after OIDC verification; the Pocket ID OIDC client secret lives only in Wiki.js's database.
- CrowdSec is used as the primary protective middleware by default for publicly available sites.
- Wiki.js admin routes (`/_admin`, admin-only API prefixes except the public `GET /_api/system/flags` read, `/_terminal`, `/_scim`) are restricted at Caddy (`Caddy/sites/wiki.conf`) to private ranges, WireGuard peer subnets, plus the explicit home-admin IP allowlist, in addition to Wiki.js permissions. MCP and its OAuth 2.1 routes are public for authenticated wiki users with `use:mcp` (`wiki-users`, and `wiki-admins` via `manage:system`); `allowAnonymous` stays off, destructive/assets/data-room tool groups stay off, and SCIM stays disabled/blocked.
- The entire WireGuard portal (`Caddy/sites/vpn.conf`) is restricted at Caddy to private ranges, the WireGuard peer subnets (`10.8.0.0/24`, `fd10:8::/64`), and the explicit home-admin IP allowlist; all other clients receive `403`. Pocket ID OIDC is the intended login after initial setup; disable the local admin and hide the local login form only after verifying OIDC admin access.
- Pocket ID's admin and initial-setup APIs are restricted to private client ranges, WireGuard peer subnets, plus an explicit home-admin IP allowlist at Caddy (`Caddy/sites/auth.conf`); use LAN/VPN or an allowlisted IP for administration. The explicit allowlist includes both the home IPv4 `/32` and IPv6 `/128` entries.
- Comet's admin and configuration routes (`/admin*`, `/configure*`, `/<configure-link>/configure`) are likewise restricted to private client ranges, WireGuard peer subnets, plus the explicit home-admin IP allowlist at Caddy (`Caddy/sites/comet.conf`), in addition to their passwords. Use LAN/VPN or an allowlisted IP for administration; keep public API and health routes reachable. The explicit allowlist includes both the home IPv4 `/32` and IPv6 `/128` entries.
- Admin/config endpoints of public-facing services must always be restricted to trusted networks as defense in depth, even when the upstream has password authentication. Keep the trusted-network matcher in sync with the home-admin IP allowlist and the WireGuard peer subnets (`10.8.0.0/24`, `fd10:8::/64`). If another VPN is added later, include its client range in the allowlists too.
- The WAF layer is in place: the custom image embeds Coraza with OWASP CRS 4.31.0, and all seven production sites run it detection-only (`SecRuleEngine DetectionOnly`, audit logging off) behind CrowdSec as a complement to IP-reputation bans; enforcement is a separate decision after the observation window. See [Coraza WAF (OWASP CRS, detection-only)](#coraza-waf-owasp-crs-detection-only).
- Open operational tasks (backups, external client verification, subsystem review) are tracked in [TODO.md](TODO.md).

## Troubleshooting

### Caddy & TLS

- If Caddy fails to obtain certificates, ensure INWX credentials in `Caddy/.env` are correct and that the DNS provider supports the target zones.
- Check container logs with `podman logs <container>` and inspect Caddy state under `/etc/caddy` or the `caddy_data`/`caddy_config` named volumes (`podman volume inspect`).

### Pocket ID

- If Pocket ID's healthcheck fails with no output, verify the generated unit still passes `HealthCmd=CMD /app/pocket-id healthcheck` (exec form). The distroless image has no `/bin/sh`, so Podman's default `CMD-SHELL` form fails.
- If Pocket ID administration or initial setup returns HTTP 403, connect from a private/LAN/VPN address or add your current public IP to the `remote_ip` allowlist in `Caddy/sites/auth.conf`, then restart Caddy. Caddy intentionally blocks `/api/admin/*` and `/api/signup/setup` from non-allowlisted public IPs.

### SearXNG

- If `https://searx.altmann.it/` returns 502 or times out, verify `searxng` is running and healthy (`podman ps`, `podman logs searxng`), that it is attached to `caddynet` with UID `977` and writable `searxng_config`/`searxng_cache` volumes, and that `/etc/caddy/sites/searxng.conf` proxies to `searxng:8080` (not `searx:8080`).

### Invidious

- If `https://yt.altmann.it/` returns 502/500 or video playback fails, verify all three Invidious services are healthy (`podman inspect invidious-db invidious-companion invidious --format '{{.Name}} {{.State.Health.Status}}'`), confirm `invidious-config` contains matching DB/companion secrets and the right `domain`/`public_url` and `force_resolve: ipv6`, check `podman logs invidious invidious-companion invidious-db`, and confirm `Caddy/sites/invidious.conf` is installed at `/etc/caddy/sites/invidious.conf`. If companion auth returns 401/403 for Invidious requests, ensure `invidious-companion-key` and `invidious_companion_key` are identical (16 alphanumeric chars). If the DB volume was created with wrong ownership, verify `podman volume inspect invidious_db_data` and that its mountpoint is owned by `999:999` (or recreate it via the `:U` mount). For IPv6 rotation, check `systemctl status smart-ipv6-rotator.timer`, `journalctl -u smart-ipv6-rotator.service -e`, the random address and Google metric-1 routes on `eth0`, and that containers received ULA IPv6 addresses (`podman inspect invidious-companion --format '{{range .NetworkSettings.Networks}}{{.GlobalIPv6Address}} {{end}}'`).

### Comet

- If `https://comet.altmann.it/` returns 502 or its healthcheck fails, verify `comet-db` and `comet` are healthy, `/etc/comet/comet.env` exists with mode `600`, and all five `comet-*` Podman secrets exist (`podman secret ls`). Check `podman logs comet comet-db`; database connection errors usually mean `comet-db-url` and `comet-db-password` do not match or PostgreSQL was initialized with a different password. The PostgreSQL 18 volume must be mounted at `/var/lib/postgresql` (not `.../data`) and run as UID/GID `70:70` for the Alpine image. The `comet` service runs as `65532:65532` with `/tmp` on tmpfs and `/app/data` from `comet_data`.
- If Torznab requests to `comet.altmann.it` return 401/403, use the API prefix `/s/<token>/torznab/api` with the token from `comet-public-api-token`. If `/admin` or `/configure` returns 403 from Caddy, the client is outside the trusted networks: connect from LAN/VPN or add the current public IP to the `remote_ip` allowlist in `Caddy/sites/comet.conf`, then restart Caddy. Both routes additionally require their Comet secrets and are intentionally blocked for non-allowlisted public IPs. Admin/config endpoints must always be restricted to trusted networks, including the planned Firezone VPN ranges once available.

### WireGuard / wg-portal

- If `https://vpn.altmann.it/` returns 502, verify `caddy` and `wg-portal` are running and healthy, `ss -lntp | grep 172.19.0.1:8888` shows wg-portal bound to the `caddynet` gateway (not `0.0.0.0`), and `/etc/wg-portal/config.yml` exists with mode `600`. Check `podman logs wg-portal` for config/OIDC errors.
- If `vpn.altmann.it` returns 403 from Caddy, the client is outside private ranges and the WireGuard peer subnets and not on the home-admin allowlist; connect from the LAN, through an established tunnel, or update the home IP entries in `Caddy/sites/vpn.conf` and restart Caddy.
- If wg-portal starts but OIDC login fails, verify the Pocket ID client ID is `wg-portal` (or matches `auth.oidc[0].client_id`), the callback URL is exactly `https://vpn.altmann.it/api/v0/auth/login/pocket-id/callback`, the `wg-portal-oidc-client-secret` secret matches the Pocket ID client secret, and the user belongs to `vpn-users` or `vpn-admins` with those groups allowed on the Pocket ID client. wg-portal fetches OIDC discovery from `auth.altmann.it` at startup; it needs TLS/Caddy/Pocket ID reachable and will retry via `Restart=always`.
- If WireGuard handshakes work but internet traffic does not, check `sysctl net.ipv4.ip_forward net.ipv6.conf.all.forwarding` (both must be `1`), `nft list table inet wireguard` (masquerade rules for `10.8.0.0/24` and `fd10:8::/64` out `eth0`), and `journalctl -u wireguard-nftables.service wg-portal`. Also confirm the client's AllowedIPs is `0.0.0.0/0, ::/0` and the portal interface `wg0` is bound to UDP `51820` on both families. The host directory `/etc/wireguard` holds only the generated/installed NAT script and rules; peers/interfaces live in the `wg_portal_data` volume.

### Wiki.js

- If `https://wiki.altmann.it/` returns 502 or its healthcheck fails, verify `wiki-db` and `wiki` are healthy (`podman inspect wiki-db wiki --format '{{.Name}} {{.State.Health.Status}}'`), `/etc/wiki/wiki.env` exists with mode `600`, and the `wiki-db-password` Podman secret exists. Check `podman logs wiki wiki-db`; database connection errors usually mean the secret password and the initialized PostgreSQL role do not match, or `DB_PASS_FILE`/`/run/secrets/db_password` is missing. First startup runs schema migrations; allow up to the 300s unit start timeout.
- If `/_admin` or another admin route returns 403 from Caddy, the client is outside private ranges, the WireGuard peer subnets, or the home-admin allowlist; connect from LAN/VPN or update the allowlist in `Caddy/sites/wiki.conf` and restart Caddy. If Pocket ID OIDC login fails, verify the client ID is `wiki`, the callback in Pocket ID exactly matches `https://wiki.altmann.it/_api/auth/<strategy-uuid>/callback` from the saved Wiki.js strategy, the user belongs to `wiki-users` or `wiki-admins` and those groups are allowed on the Pocket ID client, and `Trust X-Forwarded-* Proxy Headers` is enabled in Wiki.js.
- If `homelab-update.service` fails with `wiki backup guard: pg_dump failed...` or `...empty dump`, the wiki database was unreachable or produced no output; the run aborted before changing any file. Fix `wiki-db` and rerun `systemctl start homelab-update.service`. For recovery from a bad upgrade, stop `wiki.service`, restore the latest `/etc/homelab/wiki-dumps/wiki-*.dump` into `wiki-db` (`pg_restore`), reinstall the previous pinned `wiki.container`, then `systemctl daemon-reload` and start `wiki-db.service wiki.service`.

### Vikunja

- If `https://todo.altmann.it/health` fails or the `vikunja` healthcheck is unhealthy, verify `vikunja-db` and `vikunja` (`podman healthcheck run vikunja-db vikunja`), that `/etc/vikunja/vikunja.env` exists, and that the three `vikunja-*` Podman secrets exist. Check `podman logs vikunja vikunja-db`; database connection errors usually mean the `vikunja-db-password` secret and the initialized PostgreSQL role do not match. The first startup runs migrations (allow up to the 300s unit start timeout) and may restart-loop until PostgreSQL finishes initializing — Vikunja does not retry the DB connection. Attachment errors usually mean the `vikunja_files` volume is not owned by UID 1000 (the `:U` volume option chowns a fresh volume; an existing volume created without it must be repaired from a helper container running as 1000).
- If `/admin` or `/api/v1/admin/*` returns 403 from Caddy, the client is outside private ranges, the WireGuard peer subnets, or the home-admin allowlist; connect from LAN/VPN or update the allowlist in `Caddy/sites/todo.conf` and restart Caddy. If Pocket ID login fails, verify the client ID is `vikunja`, the callback in Pocket ID is exactly `https://todo.altmann.it/auth/openid/pocketid`, PKCE is off, and the user belongs to `vikunja-users` with that group allowed on the Pocket ID client. Local password login is intentionally disabled (`/api/v1/register` returns 404); recover accounts with the `vikunja user` CLI from the host.
- If `homelab-update.service` fails with `vikunja backup guard: pg_dump failed...` or `...empty dump`, the vikunja database was unreachable or produced no output; the run aborted before changing any file. Fix `vikunja-db` and rerun `systemctl start homelab-update.service`. For recovery from a bad upgrade, stop `vikunja.service`, restore the latest `/etc/homelab/vikunja-dumps/vikunja-*.dump` into `vikunja-db` (`pg_restore`) together with the `vikunja_files` volume backup, reinstall the previous pinned `vikunja.container`, then `systemctl daemon-reload` and start `vikunja-db.service vikunja.service`.

### GitOps updater

- If `homelab-update.service` fails with an image pull error for `ghcr.io/markaltmann/home-lab/...`, the GHCR package is private and the server has no read credential — see the GHCR access note in the [GitOps section](#automated-image-updates--host-deployment-gitops).
- If a deployment was rolled back, the failure reason is in `journalctl -u homelab-update.service` (the lines before "rolling back"). The server keeps running the previous, still-pinned revision until you retry; fix the cause and run `systemctl start homelab-update.service`. Rollback does not undo Wiki.js or Vikunja schema migrations; restore the pre-upgrade dump and previous image if a Wiki.js/Vikunja upgrade breaks.

## Contributing

- If you change the modules built into the Caddy binary, update `Dockerfile.caddy` and `refs.txt` accordingly and ensure CI labels are updated.
- Quadlet `Image=` lines are generated from `Caddy/quadlets/Containerfile` — run `python3 scripts/quadlet-images.py` after changing image references (CI does this automatically for its own digest pins and for Dependabot updates; `--check` verifies sync without writing).
- Keep secrets out of the repo. Use `Caddy/.env.tmpl` for examples only.

## Useful links

- Caddy: https://caddyserver.com/
- CrowdSec: https://crowdsec.net/
- INWX provider docs: https://caddyserver.com/docs/modules/dns.providers.inwx
- caddy-crowdsec-bouncer: https://github.com/hslatman/caddy-crowdsec-bouncer
