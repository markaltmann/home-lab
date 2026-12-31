# AGENTS.md

This repository builds and publishes a custom **Caddy** container image that bundles additional modules:
- `github.com/caddy-dns/inwx` (INWX DNS provider)
- `github.com/hslatman/caddy-crowdsec-bouncer/crowdsec` (CrowdSec bouncer)
- `github.com/corazawaf/coraza-caddy/v2` (Coraza WAF with embedded OWASP CRS 4.31.0; runs detection-only)

All web upstream services (APIs or websites) are **not reachable directly**: they publish no ports, join the `caddynet` podman network, and are exposed only as Caddy reverse-proxy sites with automatic TLS (INWX DNS-01) and the CrowdSec bouncer at the edge. The Caddy container itself is the only one with **published** ports (80/443/tcp, 443/udp, published on both IPv4 and IPv6). The deliberate exception is `wg-portal`: it uses `Network=host` (no `PublishPort`) to manage the host WireGuard interface `wg0` and listen on UDP `51820` (allowed by the Hetzner Cloud Firewall on IPv4 and IPv6), while its web UI binds only to the `caddynet` gateway `172.19.0.1:8888` and is proxied by Caddy at `vpn.altmann.it`.

There is **no application source code** here; the “product” is the container build, config, and GitHub Actions automation.

## Repository layout

- `Caddy/Dockerfile.caddy` — multi-stage build that runs `xcaddy build` to compile a custom `caddy` binary, then copies it into a Wolfi base image.
- `Caddy/Caddyfile` — example Caddy configuration (global settings + `import sites/*`).
- `Caddy/sites/` — one Caddyfile fragment per hostname (production: `auth.conf` for Pocket ID at `auth.altmann.it` (its `/api/admin/*` and `/api/signup/setup` APIs are restricted to private client ranges, WireGuard peer subnets, plus an explicit home-admin IP allowlist), `searxng.conf` for SearXNG at `searx.altmann.it`, `invidious.conf` for Invidious at `yt.altmann.it`, which also routes `/companion/*` to `invidious-companion:8282`, `comet.conf` for Comet at `comet.altmann.it` (`/admin*`, `/configure*`, and `/<configure-link>/configure` are restricted to private client ranges, WireGuard peer subnets, plus the explicit home-admin IP allowlist), `vpn.conf` for wg-portal at `vpn.altmann.it` (entire portal restricted to private ranges, WireGuard peer subnets `10.8.0.0/24`/`fd10:8::/64`, plus the explicit home-admin IP allowlist, proxying `172.19.0.1:8888`), and `wiki.conf` for Wiki.js at `wiki.altmann.it` (`/_admin`, admin-only API prefixes except public `GET /_api/system/flags`, `/_terminal`, and `/_scim` restricted to private client ranges, WireGuard peer subnets, plus the explicit home-admin IP allowlist; MCP and OAuth 2.1 routes public, proxying `wiki:3000`), and `todo.conf` for Vikunja at `todo.altmann.it` (public behind Pocket ID login; `/admin` and `/api/v1/admin/*` + `/api/v2/admin/*` restricted to private client ranges, WireGuard peer subnets, plus the explicit home-admin IP allowlist, proxying `vikunja:3456`)).
- `Caddy/quadlets/` — deployment artifacts for systemd quadlets: `caddy.container` (static IP `172.19.0.2`/IPv6 `fd19:7e57:0:1::2`/MAC, publishes 80/443 on both IPv4 `0.0.0.0` and IPv6 `[::]`), `whoami.container` (optional smoke-test upstream example, not deployed in production, static IP `172.19.0.4`/MAC), `pocket-id.container` (hardened Pocket ID for `auth.altmann.it`, static IP `172.19.0.3`/MAC, pinned digest, secret-mounted encryption key, no published ports, exec-form healthcheck for the distroless image), `searxng.container` (SearXNG for `searx.altmann.it`, static IP `172.19.0.5`/MAC, upstream image pinned by tag+digest, no published ports, UID/GID `977`, read-only rootfs, named volumes `searxng_config`/`searxng_cache`), `invidious-db.container` (PostgreSQL 17 for Invidious, static IP `172.19.0.6`/MAC, no published ports, UID/GID `999:999`, read-only rootfs, tmpfs `/run/postgresql`, volume `invidious_db_data`, password via secret `invidious-db-password`), `invidious-companion.container` (Invidious Companion, static IP `172.19.0.7`/MAC, no published ports, UID/GID `10001:65533`, read-only rootfs, volume `invidious_companion_cache`, `SERVER_SECRET_KEY` via secret `invidious-companion-key`), `invidious.container` (Invidious for `yt.altmann.it`, static IP `172.19.0.8`/MAC, arm64 image tag pinned by digest, no published ports, UID/GID `1000:1000`, read-only rootfs, full config/secret mounted from `invidious-config` at `/run/secrets/config.yml`), `invidious-config.yml.tmpl` (template for `/etc/invidious/config.yml`, never commit filled copy; includes `force_resolve: ipv6`), `wiki-db.container` (PostgreSQL 18 for Wiki.js, static IP `172.19.0.14`/MAC, no published ports, UID/GID `70:70`, read-only rootfs, tmpfs `/run/postgresql`, volume `wiki_db_data` at `/var/lib/postgresql`, password via secret `wiki-db-password`, healthcheck `pg_isready -U wiki -d wiki`), `wiki.container` (Wiki.js 3.13.0 for `wiki.altmann.it`, static IP `172.19.0.13`/MAC, pinned digest, no published ports, UID/GID `1000:1000`, read-only rootfs, tmpfs `/tmp`, volume `wiki_data:/wiki/data`, baked Chromium under `/wiki/.cache/puppeteer` left unmasked, host env `/etc/wiki/wiki.env`, secret `wiki-db-password` mounted via `DB_PASS_FILE=/run/secrets/db_password`, healthcheck `/_ready`), `wiki.env.tmpl` (non-secret runtime env template for `/etc/wiki/wiki.env`; DB connection, `DB_PASS_FILE`, commented first-boot `ADMIN_EMAIL`/`ADMIN_PASS` seed), `vikunja-db.container` (PostgreSQL 18 Alpine for Vikunja, static IP `172.19.0.11`/MAC, no published ports, UID/GID `70:70`, read-only rootfs, tmpfs `/run/postgresql`, volume `vikunja_db_data` at `/var/lib/postgresql`, password via secret `vikunja-db-password`, healthcheck `pg_isready -U vikunja -d vikunja`), `vikunja.container` (Vikunja 2.9.1 for `todo.altmann.it`, static IP `172.19.0.12`/MAC, pinned digest, no published ports, UID/GID `1000:1000`, read-only rootfs, tmpfs `/tmp`, volume `vikunja_files:/app/vikunja/files`, host env `/etc/vikunja/vikunja.env`, DB password/service secret/OIDC client secret injected as env from Podman secrets, healthcheck via the image's built-in `vikunja healthcheck` subcommand), `vikunja.env.tmpl` (non-secret runtime env template for `/etc/vikunja/vikunja.env`; public URL, DB connection, registration/local auth disabled, mailer disabled, Caddy-only trusted proxies, Pocket ID OIDC provider `pocketid` with default scope and no `groups` sync), `wg-portal.container` (WireGuard Portal for `vpn.altmann.it`, `Network=host`, no published ports, only `CAP_NET_ADMIN`, read-only rootfs, volume `wg_portal_data`, host config `/etc/wg-portal/config.yml`, secrets injected as env from Podman secrets; UI bound to `172.19.0.1:8888`, WireGuard on host UDP `51820`, healthcheck `/app/`), `wg-portal-config.yml.tmpl` (non-secret template for `/etc/wg-portal/config.yml`; Pocket ID OIDC client `wg-portal`, callback `https://vpn.altmann.it/api/v0/auth/login/pocket-id/callback`, `vpn-users`/`vpn-admins` allowlist + `^vpn-admins$` admin mapping, default CIDRs `10.8.0.0/24`/`fd10:8::/64`, port `51820`, metrics `127.0.0.1:8787`), `caddynet.network` (dual-stack bridge: 172.19.0.0/16 + private ULA `fd19:7e57:0:1::/64` for IPv6 egress, interface `caddynet0`, IPv4 dynamic range `172.19.0.128/25`), `.env.tmpl` (Caddy env template; fill values on the server as `/etc/caddy/.env`, never commit filled copies), `pocket-id.env.tmpl` (non-secret Pocket ID runtime env for `/etc/pocket-id/pocket-id.env`).
- `Caddy/podman-compose.yml` — dev-only compose stack for quick local testing.
- `Caddy/quadlets/Containerfile` — Dependabot-tracked manifest that mirrors the quadlet `Image=` references (Dependabot's Docker ecosystem cannot parse Podman `*.container` files). Quadlet image references are only ever written through `scripts/quadlet-images.py`.
- `scripts/quadlet-images.py` — syncs `Caddy/quadlets/Containerfile` with the `*.container` quadlets (`--check` verifies without writing, plain run syncs, `set <quadlet> <image-ref>` updates one entry).
- `deploy/` — host-side GitOps updater: `homelab-update.sh` plus `homelab-update.service`/`homelab-update.timer` (poll `main`, pull pinned images, restart changed services, health-check, rollback on failure), plus host-managed `smart-ipv6-rotator.service`/`smart-ipv6-rotator.timer` (rotate IPv6 source for Google/YouTube using `/opt/smart-ipv6-rotator`, pinned upstream commit `b9cf1f56c86dc8c8269d1f881c34ff88e43611ff` in a venv because Fedora's pyroute2 is too old), host-managed WireGuard NAT/sysctl templates (`wireguard-nftables.nft`, `wireguard-nftables.service`, `wireguard-sysctl.conf`), and the host-managed Caddy journald rate-limit override template (`caddy-journald-rate-limit.conf` → `/etc/systemd/system/caddy.service.d/30-coraza-log-rate.conf`). `homelab-update.sh` manages `wiki.conf` and both wiki quadlets (with a pre-upgrade database dump guard into `/etc/homelab/wiki-dumps/`) as well as `todo.conf` and both vikunja quadlets (with an analogous pre-upgrade database dump guard into `/etc/homelab/vikunja-dumps/`; the `vikunja_files` volume is not covered by the guard) and `vpn.conf` and `wg-portal.container` but never touches `/etc/wiki/`, `/etc/vikunja/`, `/etc/wg-portal/`, `/etc/wireguard/`, `/etc/sysctl.d/`, nftables, the Caddy journald override, or the Hetzner Cloud Firewall.
- `tests/test-homelab-update-wiki-guard.sh` — plain-bash integration test for `deploy/homelab-update.sh` wiki integration/backup guard and PostgreSQL major-version guard (stubbed `podman`/`systemctl`/`curl`, temp git fixtures; covers guard success, dump failure/empty abort before file changes, no-op without wiki changes, first-deployment skip, PostgreSQL major abort, and same-major digest updates). `tests/test-homelab-update-vikunja-guard.sh` is the analogous test for the vikunja backup guard.
- `tests/test-homelab-update-caddy-validate.sh` — integration test for the updater's Caddy config preflight: staged `Caddyfile`/`sites/` must be validated with the freshly pulled pinned image before any backup, file change, or restart; validation failure aborts with files untouched.
- `tests/test-caddy-coraza-build.sh` / `tests/test-caddy-coraza-config.sh` — contract tests for the pinned Coraza module (refs.txt pins, Dockerfile ARGs/labels/build args, frozen Coraza refs in the scheduled workflow) and for the detection-only activation (every production route runs `crowdsec` before `waf`; exact CRS directives with `SecRuleEngine DetectionOnly` and `SecAuditEngine Off`). The config test needs the local test image `localhost/caddy-coraza:test`.
- `refs.txt` — versions used for labeling/build metadata and as the change trigger for the image build workflow.
- `TODO.md` — open manual admin tasks for the deployed services (backups, external client verification, optional subsystem review).
- `.github/workflows/`
  - `docker-image.yml` — builds the multi-arch image when `refs.txt` or `Caddy/Dockerfile.caddy` changes; on `main` it pushes via `redhat-actions/push-to-registry`, records the digest, and commits the pinned `:latest@sha256:...` reference into `Caddy/quadlets/Containerfile` and `caddy.container`.
  - `trigger-image-build.yml` — scheduled workflow that checks upstream versions, updates `refs.txt`, and explicitly dispatches the image build (pushes made with `GITHUB_TOKEN` do not trigger other workflows).
  - `sync-quadlet-images.yml` — after Dependabot merges changes to `Caddy/quadlets/Containerfile`, copies them into the real quadlets via `scripts/quadlet-images.py` and commits. Also runs hourly on a schedule, because auto-merges performed with `GITHUB_TOKEN` do not trigger push events.
  - `osv-scanner.yml` / `scorecard.yml` — security scanning.

## Essential workflows and how to change versions

### Version source of truth

`refs.txt` is parsed by the build workflow and used to set build args/labels.

Format observed in `refs.txt`:
- `caddy=vX.Y.Z`
- `caddy-commit=<git-sha>`
- `caddy-crowdsec-bouncer=vX.Y.Z`
- `caddy-crowdsec-bouncer-commit=<git-sha>`
- `caddy-dns-inwx=vX.Y.Z`
- `caddy-dns-inwx-commit=<git-sha>`
- `caddy-coraza-waf=vX.Y.Z`
- `caddy-coraza-waf-commit=<git-sha>`

Each component has both a semantic version tag and an immutable git commit SHA. The commit SHAs are resolved by the scheduled workflow using `git ls-remote --tags` and are used to pin `xcaddy build --with module@<sha>` for reproducible, tamper-resistant builds (SLSA supply-chain hardening). During the Coraza detection-only observation window the two `caddy-coraza-waf*` keys are held constant: the scheduled workflow re-emits the existing values instead of resolving upstream, so the false-positive baseline is measured against one CRS version (frozen by `tests/test-caddy-coraza-build.sh`; unfreeze after the enforcement decision).

The build workflow `docker-image.yml` is configured to trigger on changes to `refs.txt`.

### Image build (CI)

In `.github/workflows/docker-image.yml`:
- Parses `refs.txt` into environment variables.
- Builds `./Caddy/Dockerfile.caddy` via `redhat-actions/buildah-build@v3.2.0` (build only — this action version no longer pushes).
- Targets platforms: `linux/amd64,linux/arm64`.
- On `main` (not on PRs), pushes the manifest to `ghcr.io/${{ github.repository }}/caddy:latest` via `redhat-actions/push-to-registry@v3.0.1`, records the pushed digest, and commits the pinned reference `ghcr.io/markaltmann/home-lab/caddy:latest@sha256:<digest>` into `Caddy/quadlets/Containerfile` and `caddy.container` (using `scripts/quadlet-images.py set`). The quadlet therefore always references an immutable image.

### Scheduled updates (CI)

In `.github/workflows/trigger-image-build.yml`:
- Uses `git ls-remote --tags` against the two Go module repos to discover latest semantic version tag.
- Rewrites `refs.txt` and commits/pushes if changed.
- Then explicitly dispatches `docker-image.yml` via `gh workflow run` (pushes made with `GITHUB_TOKEN` do not trigger other workflows, so without this the build would never run).

### Quadlet image references & Dependabot

- `Caddy/quadlets/Containerfile` is the single source of truth for quadlet `Image=` lines; Dependabot's Docker ecosystem watches it (`directory: /Caddy/quadlets`) but ignores the custom Caddy image (CI owns its digest pin) and PostgreSQL semver-major updates (major upgrades need a manual dump/restore).
- Never hand-edit `Image=` in a `*.container` file: edit the `Containerfile` and run `python3 scripts/quadlet-images.py`.
- On the server, `deploy/homelab-update.sh` (timer: every 30 min) deploys whatever is on `main`: pulls the pinned images, copies managed files, restarts only changed services, health-checks, and rolls back on failure. The updater script itself is not self-updated: reinstall `/usr/local/bin/homelab-update.sh` after changing `deploy/homelab-update.sh` (and keep the deployed-rev reconcile in mind). It refuses PostgreSQL major image changes for `comet-db`/`wiki-db`/`vikunja-db`/`invidious-db` before touching anything (see README "PostgreSQL major upgrades"). When `wiki-db.container` or `wiki.container` changes on an existing deployment, the updater first runs the wiki backup guard (`podman exec wiki-db pg_dump -U wiki -d wiki -Fc` to `/etc/homelab/wiki-dumps/`, mode `600`, retained/not pruned) and aborts before any managed file change if the dump fails or is empty; it skips only on a first deployment. An analogous vikunja backup guard (`podman exec vikunja-db pg_dump -U vikunja -d vikunja -Fc` to `/etc/homelab/vikunja-dumps/`) runs when `vikunja-db.container` or `vikunja.container` changes on an existing deployment; it covers the database only, not the `vikunja_files` attachments volume. Wiki.js/Vikunja schema migrations are irreversible — rollback restores files only, so restore the pre-upgrade dump and previous image instead. See README "Automated image updates & host deployment".

## Local development / verification

This repo doesn’t define a canonical local test runner. The most representative local checks are:

### Build the container image locally

Use Podman or Docker to build `Caddy/Dockerfile.caddy`.

Inputs required by the Dockerfile build (as `--build-arg`):
- `CADDY_IMAGE_VERSION`
- `BUILD_DATE`
- `GITHUB_SHA`
- `CADDY_CROWDSEC_BOUNCER_VERSION`
- `CADDY_DNS_INWX_VERSION`

These values are provided in CI from `refs.txt` plus runtime metadata.

### Run the built image

The container entrypoint runs:
- `/usr/bin/caddy run --config /etc/caddy/Caddyfile --adapter caddyfile`

So, when running locally you typically bind-mount a `Caddyfile` to `/etc/caddy/Caddyfile`.

Note: For quick local testing we recommend using `podman-compose` (see `Caddy/podman-compose.yml`).

Long-term run mode (note for agents):

- **Production / long-run:** podman quadlets are the canonical method — see the ready-to-use files in `Caddy/quadlets/` and the deployment/verification instructions in the "Production deployment (systemd quadlets)" section of [README.md](README.md#production-deployment-systemd-quadlets). Deployment sketch: copy the quadlet files to `/etc/containers/systemd/` (not `/etc/quadlet.d/`), config to `/etc/caddy/`, Pocket ID env to `/etc/pocket-id/pocket-id.env`, Invidious config to `/etc/invidious/config.yml`, wg-portal config to `/etc/wg-portal/config.yml` (from `Caddy/quadlets/wg-portal-config.yml.tmpl`, no secrets), Wiki.js env to `/etc/wiki/wiki.env` (from `Caddy/quadlets/wiki.env.tmpl`, fill temporary `ADMIN_EMAIL`/`ADMIN_PASS` for first start), Vikunja env to `/etc/vikunja/vikunja.env` (from `Caddy/quadlets/vikunja.env.tmpl`, non-secret only), install host-managed WireGuard NAT/sysctl files (see README), create the `pocket-id-encryption-key`, `invidious-db-password`, `invidious-companion-key` (exactly 16 alphanumeric chars matching `invidious_companion_key`), `invidious-config`, `comet-db-password`/`comet-db-url`/`comet-admin-password`/`comet-configure-password`/`comet-public-api-token`, `wiki-db-password`, `vikunja-db-password`/`vikunja-service-secret`/`vikunja-oidc-client-secret`, and `wg-portal-encryption-passphrase`/`wg-portal-session-secret`/`wg-portal-csrf-secret`/`wg-portal-admin-password`/`wg-portal-oidc-client-secret` Podman secrets, then `systemctl daemon-reload && systemctl start caddynet-network.service pocket-id.service searxng.service invidious-db.service invidious-companion.service invidious.service comet-db.service comet.service wiki-db.service wiki.service vikunja-db.service vikunja.service caddy.service wg-portal.service` (network → upstreams → Caddy → wg-portal, because wg-portal fetches Pocket ID OIDC discovery at startup). SearXNG config is generated into the `searxng_config` volume on first start. Quadlet units are transient: do not use `systemctl enable`; the `[Install] WantedBy=...` section in the `.container` files is applied by the generator at `daemon-reload`/boot. Ongoing updates are handled by the `homelab-update.timer` GitOps updater (see `deploy/` and the "Automated image updates & host deployment" README section) — after the initial manual deployment, config/image changes land on the server through it, not through manual file copies.
- `podman generate systemd` is legacy — don't use it.
- Development / test: use `podman-compose` or `podman run` as needed to iterate quickly.

Do NOT commit secrets into the repo. Keep `.env` out of version control and use a secrets manager where possible.

### Updater regression test

Run `bash tests/test-homelab-update-wiki-guard.sh` to verify the updater's wiki unit list, DB-before-app restart order, health checks, and backup-guard behavior (dump success, dump failure/empty abort before any file change, skip when no wiki unit changed, skip on first deployment). Run `bash tests/test-homelab-update-vikunja-guard.sh` for the analogous vikunja guard checks. Also run `bash tests/test-homelab-update-caddy-validate.sh` for the Caddy config preflight (validation with the pinned image before any file change; abort leaves files untouched) and `bash tests/test-caddy-coraza-build.sh` / `bash tests/test-caddy-coraza-config.sh` for the Coraza module pins and the detection-only activation contract (the config test needs the local test image `localhost/caddy-coraza:test`).

### YAML and JSON parser validation

Whenever modifying or creating YAML (`.yml`, `.yaml`) or JSON (`.json`) files (including GitHub workflows in `.github/workflows/`, dependabot configuration, quadlets, or plugin configurations):
- **Always validate syntax with a parser before completing changes.**
- For YAML files: Run `ruby -e 'require "yaml"; Dir.glob(".github/**/*.yml").each { |f| YAML.load_file(f) }'` (or parse modified YAML file). If `ruby` is unavailable, use `python3 -c 'import yaml,sys; yaml.safe_load(open(sys.argv[1])); print("ok", sys.argv[1])' <file>` (PyYAML is installed on the server).
- For JSON files: Run `python3 -m json.tool <file> > /dev/null` (or parse modified JSON file).
- Never leave git conflict markers (`<<<<<<<`, `=======`, `>>>>>>>`) in files.


## Caddyfile conventions and gotchas

- `Caddy/Caddyfile` contains the global settings (ACME via `acme_dns inwx`, `crowdsec` provider) and imports all site fragments.
- One fragment per host under `Caddy/sites/*.conf`, e.g. `whoami.conf` with `route { crowdsec; reverse_proxy whoami:80; }`.
- **Upstreams are addressed by container name** (`reverse_proxy whoami:80`). This only resolves if the upstream joins `caddynet.network` in its own quadlet (`Network=caddynet.network`). Never use `localhost`/`127.0.0.1` — that is the Caddy container itself.
- **IPv6 rotation:** `caddynet` is dual-stack (private ULA IPv6 + NAT66); host-side `smart-ipv6-rotator` adds a preferred random address from the server's routed `/64` and policy routes for Google IPv6 ranges, and Invidious sets `force_resolve: ipv6`. Keep the random address preferred (do not pass `--not-preferred`): Netavark's IPv6 `masquerade` rule rewrites container egress to the interface's preferred address, so the rotated address is used for container traffic too. The rotator is host-managed like CrowdSec/sysctl, not installed by `homelab-update.sh`; see README "IPv6 rotation for YouTube". Never put the host IPv6 config or container egress on IPv4-only networks; a change to `caddynet.network` still requires the manual network recreation documented in README.
- **Inbound IPv6:** Caddy publishes 80/tcp, 443/tcp, and 443/udp on both `0.0.0.0` and `[::]` via `PublishPort` in `caddy.container`. Upstreams stay on private `caddynet` addresses with no published ports; `wg-portal` uses host networking and listens on UDP `51820` on both IPv4 and IPv6 (allowed in the Hetzner Cloud Firewall). Every production hostname (`auth`, `searx`, `yt`, `comet`, `vpn`, `wiki`, `todo`) needs an INWX A record (server IPv4) and AAAA record pointing at the server's stable IPv6 address (never the rotator's random egress address). Host firewalling must allow 80/443 on IPv4 and IPv6 and UDP `51820` on IPv4 and IPv6; the admin/VPN allowlists include both the home-admin IPv4 `/32` and IPv6 `/128` entries — update them when either address changes.
- Caddy has static `IP=172.19.0.2`/`IP6=fd19:7e57:0:1::2` on `caddynet`; Pocket ID sets `TRUST_PROXY=172.19.0.2,fd19:7e57:0:1::2` so it trusts only Caddy and sees real client IPs. Keep both values in sync (or update both together). `Caddy/sites/auth.conf` also overrides `X-Real-IP` with the client address and restricts `/api/admin/*` plus `/api/signup/setup` to private ranges, WireGuard peer subnets `10.8.0.0/24`/`fd10:8::/64`, plus an explicit home-admin IP allowlist; public sign-in/OIDC remains reachable. Update the allowlisted home IP there when the ISP changes it, then restart Caddy.
- **WireGuard VPN:** `wg-portal` runs rootful with `Network=host` and only `CAP_NET_ADMIN`, no `PublishPort`, and binds its web UI to `172.19.0.1:8888` (the `caddynet` gateway). It manages host interface `wg0` (`10.8.0.1/24`, `fd10:8::1/64`, listen port `51820`); peers are full-tunnel `AllowedIPs = 0.0.0.0/0, ::/0` and get `10.8.0.2+`/`fd10:8::2+`. Host-side NAT/sysctl (`deploy/wireguard-nftables.*`, `deploy/wireguard-sysctl.conf`) are host-managed, not applied by the updater. `Caddy/sites/vpn.conf` proxies `172.19.0.1:8888` and allows only private ranges, `10.8.0.0/24`, `fd10:8::/64`, and the home-admin IP allowlist. Auth is Pocket ID OIDC (`pocket-id`, callback `https://vpn.altmann.it/api/v0/auth/login/pocket-id/callback`, `client_id: wg-portal`, scopes `openid profile email groups`, `vpn-users`/`vpn-admins` allowlist, admin regex `^vpn-admins$`); verify OIDC admin before setting `core.disable_admin_user: true` and `auth.hide_login_form: true`. Template: `Caddy/quadlets/wg-portal-config.yml.tmpl` (never commit filled secrets; template itself contains none). Health endpoint is `/app/` (root `/` is a 301 to `/app`). Do not rotate `wg-portal-encryption-passphrase` once keys exist in the SQLite volume.
- **Restrict admin/config endpoints to trusted networks** as defense in depth, even when the upstream also requires a password. Use a Caddy `remote_ip` allowlist (`private_ranges`, WireGuard peer subnets `10.8.0.0/24`/`fd10:8::/64`, plus the explicit home-admin IP allowlist, matching `auth.conf`/`comet.conf`/`vpn.conf`/`wiki.conf`/`todo.conf`), return `403` to non-trusted clients, and keep only necessary public APIs, health checks, and sign-in routes reachable. Document and test both allowed and blocked paths when changing these matchers. If another VPN is deployed later, add its client network/range to the trusted allowlists as well, and keep the home-admin IP allowlist updated when the ISP changes.
- **Wiki.js admin restrictions:** `Caddy/sites/wiki.conf` restricts `/_admin`, admin-only API prefixes (`/_api/groups*`, `/_api/mail*`, `/_api/scheduler*`, `/_api/audit*`, `/_api/api-keys*`, `/_api/hooks*`, `/_api/import*`), `/_terminal*`, and `/_scim*` to private ranges, WireGuard peer subnets `10.8.0.0/24`/`fd10:8::/64`, plus the home-admin IP allowlist, returning `403` otherwise; public wiki content, login, OIDC callback, profile, normal SPA APIs, `/_mcp*`, `/_api/oauth*`, and `GET /_api/system/flags` remain reachable and rely on Wiki.js permissions as the second layer. A separate matcher blocks all other `/_api/system*` externally because the API is enabled for MCP/personal tokens. MCP is enabled publicly with default tool groups and `use:mcp` granted to `wiki-users`; SCIM is intentionally disabled (Pocket ID SCIM would delete/mismatch existing users and built-ins), so `/_scim*` stays blocked.
- **Vikunja admin restrictions:** `Caddy/sites/todo.conf` restricts `/admin` and the admin APIs (`/api/v1/admin/*`, `/api/v2/admin/*`) to private ranges, WireGuard peer subnets `10.8.0.0/24`/`fd10:8::/64`, plus the home-admin IP allowlist, returning `403` otherwise; the app itself and the Pocket ID login flow stay public, with the `vikunja-users` Pocket ID group gating sign-in (local auth and registration disabled in `/etc/vikunja/vikunja.env`, no `groups` scope so Pocket ID groups do not sync to Vikunja teams; sharing is managed in Vikunja teams/projects). Vikunja admin endpoints also require a Vikunja admin account as the second layer. The mailer is disabled (no SMTP/reminder email) and attachments use the upstream default size limit.
- Public sites get the `crowdsec` middleware inside a `route` block (see `whoami.conf` / `hello.conf`).
- **Coraza WAF (detection-only):** the custom image embeds `coraza-caddy` v2.7.1 with OWASP CRS 4.31.0 (pinned in `refs.txt`, held constant during the observation window). The `(waf_detection)` snippet in `Caddy/Caddyfile` is imported in every production site's `route` **after** `crowdsec` — Coraza must never shadow the bouncer; the `hello`/`whoami` examples do not import it. It runs `SecRuleEngine DetectionOnly` and `SecAuditEngine Off`: no blocking, no audit log. Never add site-specific CRS exclusions without a legitimate request example and rule ID, and review login/admin match logs first (they can contain truncated matched-data fragments). New production sites must import the snippet too. Pinned by `tests/test-caddy-coraza-build.sh` and `tests/test-caddy-coraza-config.sh`.
- **Two-stage WAF rollout & updater preflight:** the image/module stage must be deployed and host-reconciled before the activation config (snippet + imports) reaches `main`. `homelab-update.sh` validates the staged Caddyfile/sites with the freshly pulled pinned image (`caddy validate` in a throwaway container) before any backup, file change, or restart — a WAF config can never reach an image without the module (`tests/test-homelab-update-caddy-validate.sh`). The updater script is not self-updating: reinstall `/usr/local/bin/homelab-update.sh` after changing it. Host-managed journald override: `deploy/caddy-journald-rate-limit.conf` → `/etc/systemd/system/caddy.service.d/30-coraza-log-rate.conf` (`LogRateLimitIntervalSec=0`) keeps CRS log bursts from dropping the access logs CrowdSec parses; the updater does not manage it.
- **Secrets must not be committed**: The configuration uses environment variables (e.g., `{$INWX_PASSWORD}`) to avoid committing secrets to version control. Pocket ID's encryption key is stored only as the Podman secret `pocket-id-encryption-key` and referenced via `ENCRYPTION_KEY_FILE=/run/secrets/encryption_key`; never put it in `.env` or Git. Invidious secrets live only in Podman secrets `invidious-db-password`, `invidious-config` (full YAML config mounted at `/run/secrets/config.yml`, `INVIDIOUS_CONFIG_FILE`), and `invidious-companion-key` (injected as `SERVER_SECRET_KEY`, exactly 16 alphanumeric characters matching `invidious_companion_key`). `Caddy/sites/invidious.conf` must keep `/companion/*` routed to `invidious-companion:8282` and all other paths to `invidious:3000`. Comet secrets live only in Podman secrets `comet-db-password`, `comet-db-url`, `comet-admin-password`, `comet-configure-password`, and `comet-public-api-token` (`/etc/comet/comet.env` is non-secret). wg-portal secrets live only in Podman secrets `wg-portal-encryption-passphrase`, `wg-portal-session-secret`, `wg-portal-csrf-secret`, `wg-portal-admin-password`, and `wg-portal-oidc-client-secret` (injected as env vars; `/etc/wg-portal/config.yml` is non-secret and uses `${WG_PORTAL_OIDC_CLIENT_SECRET}` substitution). Wiki.js's database password lives only in the Podman secret `wiki-db-password` (mounted at `/run/secrets/db_password`, read via `DB_PASS_FILE`) and its Pocket ID OIDC client secret lives only in Wiki.js's database; `/etc/wiki/wiki.env` is host-managed and contains only non-secret runtime settings plus the temporary first-boot `ADMIN_EMAIL`/`ADMIN_PASS` seed (removed after OIDC verification). Vikunja secrets live only in Podman secrets `vikunja-db-password`, `vikunja-service-secret`, and `vikunja-oidc-client-secret` (injected as env vars `VIKUNJA_DATABASE_PASSWORD`, `VIKUNJA_SERVICE_SECRET`, `VIKUNJA_AUTH_OPENID_PROVIDERS_POCKETID_CLIENTSECRET`); `/etc/vikunja/vikunja.env` is host-managed and non-secret only.
- **Quadlet images are digest-pinned and generated**: `Image=` lines in `*.container` files come from `Caddy/quadlets/Containerfile` via `scripts/quadlet-images.py`. Never hand-edit them; the Caddy pin is owned by the build workflow, upstream pins by Dependabot.
- **Syntax**: Ensure Caddyfile syntax complies with official module directives (e.g., block properties separated by spaces, no colons or quoted keys).

## Security / supply chain

- OSV-Scanner is configured via `.github/workflows/osv-scanner.yml` (scheduled + PR checks).
- OpenSSF Scorecard runs via `.github/workflows/scorecard.yml`.
- Secret scanning runs via `.github/workflows/secret-scanning.yml` (TruffleHog).
- Dependabot config exists at `.github/dependabot.yml`.

## Common agent tasks

### Add a new service behind Caddy

1. Author a quadlet `<name>.container` (join `Network=caddynet.network`, **no** `PublishPort` entry) and copy it to the server's `/etc/containers/systemd/`.
2. Add a fragment `Caddy/sites/<name>.conf` with `route { crowdsec; import waf_detection; reverse_proxy <name>:<port>; }` (production sites only — the `hello`/`whoami` examples stay without the WAF import).
3. Create INWX A and AAAA records pointing the hostname at the server's stable public IPv4 and IPv6 addresses (never the rotator's random IPv6 address). TLS and the bouncer come automatically from the global Caddyfile config; the site needs no port opened beyond Caddy's own 80/443 on IPv4 and IPv6.

### Update modules included in the custom Caddy build

Edit `Caddy/Dockerfile.caddy` and adjust the `xcaddy build` `--with ...` entries.

### Update versions/labels and trigger a new image build

Edit `refs.txt` (or let the scheduled workflow update it). Any change to `refs.txt` triggers the build workflow.

### Validate CI wiring

When modifying workflows, ensure:
- `docker-image.yml` still reads versions from `refs.txt` correctly.
- The build args passed in CI match the `ARG` names in `Caddy/Dockerfile.caddy`.
