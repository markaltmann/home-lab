# HomeLab

Personal homelab infrastructure, services configuration, and custom Caddy container image bundling INWX DNS and CrowdSec bouncer modules.

[![Scorecard supply-chain security](https://github.com/markaltmann/home-lab/actions/workflows/scorecard.yml/badge.svg)](https://github.com/markaltmann/home-lab/actions/workflows/scorecard.yml) [![Build Multi-Arch Caddy Image](https://github.com/markaltmann/home-lab/actions/workflows/docker-image.yml/badge.svg)](https://github.com/markaltmann/home-lab/actions/workflows/docker-image.yml)

Quick links
- Repository image: `ghcr.io/markaltmann/home-lab/caddy:latest` (quadlets pin it by digest; CI updates the pin after each build)
- Build CI: `.github/workflows/docker-image.yml`
- Version source: `refs.txt`

Table of contents
- Overview
- Quickstart (podman-compose)
- Manual build & run (podman)
- Configuration layout
- Long-term / production (systemd quadlets)
- Security notes & TODO
- Troubleshooting

Overview

This repository produces a custom `caddy` binary (via `xcaddy`) and packages it into a container image. It is intended as the reverse-proxy / TLS edge for a homelab of self-hosted services. There is no application source code here — the product is the container build, configuration, and CI that builds and publishes the image.

What this repo contains (high level)
- `Caddy/Dockerfile.caddy` — multi-stage build using `xcaddy` to compile Caddy with the selected modules.
- `Caddy/Caddyfile` — global Caddy settings (ACME via INWX, CrowdSec provider) and `import sites/*`.
- `Caddy/sites/` — per-site small Caddyfile fragments (example site files included).
- `Caddy/quadlets/` — systemd quadlet units and env templates for production (Caddy, network, Pocket ID, SearXNG) plus the optional `whoami` smoke-test example.
- `Caddy/podman-compose.yml` — local dev compose definition for quick testing.
- `Caddy/.env.tmpl` — template for required environment variables (copy to `Caddy/.env` for local testing).
- `refs.txt` — version references used by CI to label and build the image.
- `Caddy/quadlets/Containerfile` — Dependabot-tracked manifest mirroring the quadlet image references (Dependabot's Docker ecosystem cannot parse Podman `*.container` files).
- `scripts/quadlet-images.py` — keeps `Caddy/quadlets/Containerfile` and the `*.container` quadlets in sync.
- `deploy/` — host-side GitOps updater (`homelab-update.sh` + systemd service/timer) that pulls pinned images and restarts changed services.

Quickstart — podman-compose (fast local iteration)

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

Manual build & run (podman)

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

Configuration layout

- The root `Caddy/Caddyfile` contains global settings (ACME via `acme_dns inwx`, and the `crowdsec` provider) and imports `Caddy/sites/*`.
- Add one site fragment per host under `Caddy/sites/` (production: `auth.conf` for Pocket ID at `auth.altmann.it` and `searxng.conf`; optional local smoke-test examples: `hello.conf`, `whoami.conf`).
- CrowdSec is enabled by default (global provider + per-site `crowdsec` middleware lines in the examples). If you need to exclude a site from CrowdSec for testing you can remove the `crowdsec` line from that site's fragment.
- TLS issuance is configured globally using the INWX DNS provider. Leave TLS implicit unless you require site-specific overrides.
- Pocket ID (`Caddy/sites/auth.conf`) proxies `auth.altmann.it` to `pocket-id:1411`. It keeps `/api/admin/*` and the initial admin setup API (`/api/signup/setup`) restricted to private network ranges (LAN/VPN) plus an explicit home-admin IP allowlist, while sign-in and OIDC endpoints remain public. The admin UI and initial setup must therefore be completed from the LAN/VPN or an allowlisted IP. Caddy sends the real client IP in `X-Forwarded-For` and overwrites `X-Real-IP`, matching Pocket ID's `TRUST_PROXY=172.19.0.2` setting for the Caddy container.
- SearXNG (`Caddy/sites/searxng.conf`) proxies `searx.altmann.it` to `searxng:8080` with CrowdSec and the standard security headers. It runs the upstream SearXNG image (not a Chainguard/Docker hardened image; Docker Hardened Images only publishes a `searxng` package, not a container image), pinned by tag and digest and hardened at runtime via its quadlet.

Environment / secrets

- Use `Caddy/.env.tmpl` as the template. Copy to `Caddy/.env` and fill values locally. Do NOT commit `.env`.
- For local testing without real DNS/TLS you can temporarily add `tls internal` to a site fragment to use Caddy's internal CA.

Build & CI

- `refs.txt` is the source of truth for module/image versions used by the CI workflow.
- `.github/workflows/docker-image.yml` parses `refs.txt`, builds the multi-arch image with Buildah (`linux/amd64` + `linux/arm64`), and — on `main` — pushes it to GHCR via `redhat-actions/push-to-registry`. It then commits the pinned reference `ghcr.io/markaltmann/home-lab/caddy:latest@sha256:<digest>` into `Caddy/quadlets/Containerfile` and `caddy.container`, so the deployed quadlet always runs an immutable, reviewable image.
- `.github/workflows/trigger-image-build.yml` checks upstream versions daily (07:00 UTC), commits `refs.txt` when something changed, and explicitly dispatches the image build (pushes made with `GITHUB_TOKEN` do not trigger other workflows).
- Dependabot tracks GitHub Actions and the container images used by the quadlets. Because its Docker ecosystem cannot read Podman `*.container` files, it watches `Caddy/quadlets/Containerfile` instead; after a merge, `.github/workflows/sync-quadlet-images.yml` copies the new references into the real quadlets via `scripts/quadlet-images.py` (it also runs hourly, because merges made with `GITHUB_TOKEN` do not trigger push events). The custom Caddy image is excluded from Dependabot — the build workflow owns its digest pin.
- The `Dockerfile.caddy` adds informative labels for provenance and included module versions.

Long-term / production (systemd quadlets)

- For production, the recommended approach is to run containers as systemd-managed units (Podman quadlets) instead of `podman-compose`.
- Ready-to-use quadlet files live in `Caddy/quadlets/`:
  - `caddynet.network` — the `caddynet` bridge network (172.19.0.0/16) that Caddy and all upstream services join. The bridge interface is named `caddynet0` so UFW rules can target it deterministically. Dynamic addresses come from `172.19.0.128/25`, leaving `172.19.0.2-127` for the static service IPs.
  - `caddy.container` — the Caddy container (uses the published GHCR image, mounts config from `/etc/caddy/`, persists `/data` and `/config` in named volumes `caddy_data`/`caddy_config`, and has static IP `172.19.0.2` on `caddynet`). Its `Image=` line is digest-pinned and updated automatically by the build workflow — do not hand-edit it; override via `Caddy/quadlets/Containerfile` and `scripts/quadlet-images.py`.
  - `whoami.container` — optional smoke-test upstream example (not deployed in production). Joins `caddynet`, publishes no ports, and listens on container port 80 with only `CAP_NET_BIND_SERVICE` added; it is only reachable through the Caddy reverse proxy, so there is no way around TLS.
  - `pocket-id.container` — Pocket ID v3.3.0 (pinned multi-arch digest) for `auth.altmann.it` (static IP `172.19.0.3`). Joins `caddynet`, publishes no ports, runs as UID/GID `65532` with a read-only rootfs and all capabilities dropped, persists `/app/data` and `/app/cache` in named volumes `pocket_id_data`/`pocket_id_cache`, and reads its encryption key from the Podman secret `pocket-id-encryption-key`. The image is distroless (no `/bin/sh`), so `HealthCmd=CMD /app/pocket-id healthcheck` uses Podman's exec-form healthcheck (`CMD-SHELL` would fail).
  - `searxng.container` — SearXNG for `searx.altmann.it` (static IP `172.19.0.5`), upstream image pinned by version tag and digest. Joins `caddynet`, publishes no ports, runs as UID/GID `977` with a read-only rootfs and all capabilities dropped, persists `/etc/searxng` and `/var/cache/searxng` in named volumes `searxng_config`/`searxng_cache`, and checks `/healthz` with `wget`. On first start the image generates `/etc/searxng/settings.yml` with a random `secret_key` in `searxng_config`; back up that volume if you need to preserve the key.
  - `.env.tmpl` — template for the Caddy secrets env file (`/etc/caddy/.env`).
  - `pocket-id.env.tmpl` — template for the non-secret Pocket ID runtime env file (`/etc/pocket-id/pocket-id.env`): `APP_URL=https://auth.altmann.it`, `TRUST_PROXY=172.19.0.2` (only the Caddy proxy), `ENCRYPTION_KEY_FILE=/run/secrets/encryption_key`, and outbound analytics/version/icon/MDS calls disabled.
- Rootful Podman reads quadlet files from `/etc/containers/systemd/` (not `/etc/quadlet.d/`). Deployment on the server (as root):

```sh
# 1. Install config and quadlets
install -d -m 755 /etc/caddy /etc/caddy/sites /etc/pocket-id /etc/containers/systemd
install -m 644 Caddy/Caddyfile /etc/caddy/Caddyfile
install -m 644 Caddy/sites/auth.conf Caddy/sites/searxng.conf /etc/caddy/sites/   # production sites only; skip smoke-test examples
install -m 600 Caddy/quadlets/.env.tmpl /etc/caddy/.env   # then fill in INWX_* and CROWDSEC_* values
install -m 644 Caddy/quadlets/pocket-id.env.tmpl /etc/pocket-id/pocket-id.env
install -m 644 Caddy/quadlets/caddynet.network Caddy/quadlets/caddy.container \
  Caddy/quadlets/pocket-id.container Caddy/quadlets/searxng.container /etc/containers/systemd/

# 2. Store the Pocket ID encryption key as a Podman secret (never in .env or Git)
umask 077
openssl rand -base64 32 | tr -d '\n' > /tmp/pocket-id-encryption-key
podman secret create --replace pocket-id-encryption-key /tmp/pocket-id-encryption-key
shred -u /tmp/pocket-id-encryption-key

# 3. Generate units and start (network -> upstreams -> Caddy)
systemctl daemon-reload
systemctl start caddynet-network.service pocket-id.service searxng.service
systemctl start caddy.service
```

- Notes:
  - Quadlet-generated services are transient units: `systemctl enable` is not supported for them. To start on boot, the `.container` files include `[Install] WantedBy=multi-user.target default.target`; the Podman generator applies this during `systemctl daemon-reload` and at boot. The generated network unit from `caddynet.network` is named `caddynet-network.service`, while `.container` files still reference it by filename as `Network=caddynet.network` (this must match `Network=<filename>` exactly, not the service name).
  - Every upstream service that a site fragment reverse-proxies (e.g. `pocket-id:1411`, or the optional `whoami:80` smoke test) must join the same network (`Network=caddynet.network` in its own `.container` file) for DNS name resolution to work.
  - Static IPs are assigned explicitly in the `.container` files: Caddy `172.19.0.2`, Pocket ID `172.19.0.3`, SearXNG `172.19.0.5` (the optional smoke-test `whoami` example uses `172.19.0.4`). The network IPAM range is `172.19.0.128/25` so dynamically addressed containers cannot collide with these reserved addresses. Matching static MAC addresses (`PodmanArgs=--mac-address=...`) keep the bridge ARP table stable across container restarts (avoiding a brief 502 after Pocket ID restarts).
  - `Restart=always` in `[Service]` sets the systemd restart policy for quadlets (do not use `Restart=` inside `[Container]`; the generator rejects unsupported keys there).
  - The Caddyfile reads variables (`{$INWX_USERNAME}` etc.) from the container environment, which comes from `EnvironmentFile=/etc/caddy/.env`. The `:Z` mount option on `/etc/caddy` bind mounts labels them for SELinux on startup.
  - `TRUST_PROXY=172.19.0.2` in `/etc/pocket-id/pocket-id.env` must match Caddy's static `IP=` in `caddy.container` so Pocket ID trusts only Caddy and still sees real client IPs for rate limiting and audit logs. If you change Caddy's IP, update both files.
  - Back up the Podman secret (`podman secret inspect --showsecret pocket-id-encryption-key`) somewhere safe; without it the encrypted Pocket ID data cannot be recovered. Also back up the `searxng_config` volume if you need to preserve SearXNG's generated `settings.yml` / `secret_key`. Do not put secrets in `.env`, Git, or shell history.
  - Complete the Pocket ID initial admin setup at `https://auth.altmann.it/signup/setup` from the LAN/VPN or an allowlisted home-admin IP (the current home IP is in `Caddy/sites/auth.conf`). Its API (`/api/signup/setup`) and the admin API (`/api/admin/*`) are intentionally blocked for non-allowlisted public client IPs; public users can still sign in and use OIDC apps. Update the allowlisted IP if your ISP changes it.
  - When migrating from the old compose stack, stop/remove the compose containers and `caddy_caddynet` network first (it uses the same `172.19.0.0/16` subnet), then seed the `caddy_data`/`caddy_config` volumes from `Caddy/data`/`Caddy/config` to keep existing certificates.
- CrowdSec integration (agent on host, bouncer in container):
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
- QUIC UDP buffers (Caddy serves HTTP/3 on 443/udp; the kernel defaults are too small). Add to `/etc/sysctl.conf` on the host and reboot or `sysctl -p`:

```sh
net.core.rmem_max=2500000
net.core.wmem_max=2500000
```

### Verification checklist (fresh server, first bring-up)

Run these on the host, in order. Assumes only the quadlets above are deployed and the
CrowdSec agent is already installed on the host (from the "Crowdsec für SSH etc." work).

1. Deploy and start, in dependency order (following the deployment block above):

```sh
install -d -m 755 /etc/caddy/sites /etc/pocket-id /etc/containers/systemd
install -m 644 Caddy/Caddyfile /etc/caddy/Caddyfile
install -m 644 Caddy/sites/auth.conf Caddy/sites/searxng.conf /etc/caddy/sites/   # production sites only
install -m 600 Caddy/quadlets/.env.tmpl /etc/caddy/.env && vi /etc/caddy/.env
install -m 644 Caddy/quadlets/pocket-id.env.tmpl /etc/pocket-id/pocket-id.env
install -m 644 Caddy/quadlets/caddynet.network Caddy/quadlets/caddy.container \
  Caddy/quadlets/pocket-id.container Caddy/quadlets/searxng.container /etc/containers/systemd/
# Create the pocket-id-encryption-key Podman secret as shown in the deployment block.

systemctl daemon-reload
systemctl start caddynet-network.service pocket-id.service searxng.service
systemctl start caddy.service
```

2. DNS at INWX: create an A record `auth.altmann.it` (and any other production site hostnames) → `<server public IP>`. Under the
   global `acme_dns inwx` config, issuance uses the DNS-01 challenge, so TLS works
   **without** port 80 open; but port 80/443 must be open for serving traffic
   (`ufw allow 80/tcp && ufw allow 443/tcp && ufw allow 443/udp`).

3. Config sanity check before diving into logs:

```sh
podman exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
podman exec caddy caddy list-modules | grep -E "inwx|crowdsec"   # modules built in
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
   - From a public path, Pocket ID request logs should show your real client IP in `ip=...` (not the Caddy container IP), confirming `TRUST_PROXY=172.19.0.2` and Caddy's `X-Real-IP`/`X-Forwarded-For` handling.

6. SearXNG checks:

```sh
podman healthcheck run searxng
podman inspect searxng --format 'health={{.State.Health.Status}} readonly={{.HostConfig.ReadonlyRootfs}} ports={{json .HostConfig.PortBindings}} user={{.Config.User}}'
curl -sS -o /dev/null -w 'searx page=%{http_code}\n' https://searx.altmann.it/
curl -sS -o /dev/null -w 'searx healthz=%{http_code}\n' https://searx.altmann.it/healthz   # expect 200
podman exec searxng wget -q --spider http://127.0.0.1:8080/healthz && echo internal-health-ok
```

   - `searxng` runs as UID/GID `977`, has a read-only rootfs and no Linux capabilities, publishes no host ports, and resolves on `caddynet` as `searxng` (Caddy proxies `searxng:8080`). Its `settings.yml` is generated on first start in the `searxng_config` volume with a random `secret_key`.
   - DuckDuckGo workaround: the legacy `duckduckgo` engine (no-JS `html.duckduckgo.com`) returns CAPTCHA/403 from this server's Hetzner IP, so `searxng_config`'s `settings.yml` disables it and enables the browser-style `duckduckgo web` engine instead. If `searxng_config` is ever recreated, re-add this block to `settings.yml` and restart `searxng.service`:

```yaml
engines:
  - name: duckduckgo
    disabled: true
  - name: duckduckgo web
    disabled: false
```

   - Expected first-boot log noise: engines requiring `general.contact_url` (Wikipedia/Wikidata/OSM) or Tor (ahmia/torch) are skipped until configured; search still works via the default engines.

7. CrowdSec bouncer connectivity (container → host LAPI):

```sh
cscli bouncers list                  # active caddy row (caddy or caddy@<ip>): "Last pull" must advance (~60s ticker)
podman logs caddy --since 5m 2>&1 | grep -E 'crowdsec.*(started|decision store populated)'
```

   - Caddy's admin endpoint is disabled in the Caddyfile (`admin off`), so `caddy crowdsec ping` / `caddy crowdsec check` (which call the local admin API on `localhost:2019`) are intentionally unavailable. Use `cscli bouncers list` and the live ban test below instead.

8. End-to-end ban test (proves the bouncer actually blocks). Ban your own workstation IP
   temporarily, expect an HTTP 403, then remove the decision (allow up to the ~60s ticker interval for removal to propagate):

```sh
cscli decisions add --ip <your-home-ip> -d 10m
curl -I https://auth.altmann.it/    # expect HTTP 403 Forbidden
cscli decisions remove --ip <your-home-ip>
```

9. Optional LAPI hardening check after step 7 passes: from an outside network confirm
   port 8080 is not reachable (`nc -zv <server-ip> 8080` should fail).

Automated image updates & host deployment (GitOps)

`main` is the desired state and is always fully digest-pinned; the server polls it and reconciles:

1. Upstream Caddy or module versions change → `trigger-image-build.yml` updates `refs.txt` and dispatches `docker-image.yml`, which builds, pushes, and pins the new image digest in the quadlets.
2. Upstream Pocket ID / SearXNG images change → Dependabot opens a PR against `Caddy/quadlets/Containerfile`; after auto-merge, `sync-quadlet-images.yml` copies the new references into the `*.container` quadlets.
3. On the server, `homelab-update.timer` runs `deploy/homelab-update.sh` every 30 minutes: fetch `main` → pull the exact pinned images (before touching any file) → copy managed files (`Caddyfile`, production site fragments, production quadlets) → restart only the services whose files changed (upstreams first, Caddy last) → verify (`systemctl is-active`, then the public health endpoints). If verification fails, the previous files are restored, the affected services are restarted again (rollback), and the run exits non-zero.

Install the updater on the server (one time):

```sh
install -m 755 deploy/homelab-update.sh /usr/local/bin/homelab-update.sh
install -m 644 deploy/homelab-update.service deploy/homelab-update.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now homelab-update.timer
systemctl start homelab-update.service   # first run reconciles and records the current revision
```

Day-to-day operations:

```sh
systemctl start homelab-update.service            # deploy now instead of waiting for the timer
journalctl -u homelab-update.service -e           # what the last run did (pulls, restarts, health, rollback)
cat /etc/homelab/deployed-rev                     # revision currently deployed
ls /etc/homelab/backup/                           # previous file states (newest 5 kept) for manual rollback
```

Notes:

- The updater only manages `Caddyfile`, the production site fragments (`auth.conf`, `searxng.conf`), and the production quadlets (`caddy.container`, `pocket-id.container`, `searxng.container`, `caddynet.network`). It never touches `/etc/caddy/.env`, `/etc/pocket-id/`, Podman secrets, UFW, CrowdSec, or sysctl settings. The `whoami`/`hello` smoke-test examples are deliberately not deployed.
- A change to `caddynet.network` is never applied automatically (a bridge cannot be re-created while containers are attached). The run fails loudly instead and prints the manual steps.
- GHCR access: the custom Caddy package is currently **private**, so the server cannot pull it anonymously. Either make the package public (Package settings → Change visibility), or store a read credential on the server:
  `podman login --authfile /etc/containers/auth.json ghcr.io -u <user>` with a classic PAT that has `read:packages`, then `chmod 600 /etc/containers/auth.json`. Without access the updater fails before changing anything.
- With Dependabot auto-merge enabled, image updates reach the server without human review; health checks plus rollback are the safety net. If you prefer reviewing image updates manually, restrict `dependabot-auto-merge.yml` (or remove the `docker` group from it).

Security notes & TODO

- DO NOT commit secrets. Keep `.env` local or use a secrets manager or Podman secrets. The Pocket ID encryption key lives only in the Podman secret `pocket-id-encryption-key`; back it up securely and never put it in `/etc/pocket-id/pocket-id.env` or Git.
- CrowdSec is used as the primary protective middleware by default for publicly available sites.
- Pocket ID's admin and initial-setup APIs are restricted to private client ranges plus an explicit home-admin IP allowlist at Caddy (`Caddy/sites/auth.conf`); use LAN/VPN or an allowlisted IP for administration.
- TODO: Evaluate adding a WAF layer (Caddy + Coraza + OWASP ModSecurity Core Rule Set) as a complement/alternative to CrowdSec — run an engineering spike to evaluate false positives and operational cost.

Troubleshooting

- If Caddy fails to obtain certificates, ensure INWX credentials in `Caddy/.env` are correct and that the DNS provider supports the target zones.
- Check container logs with `podman logs <container>` and inspect Caddy state under `/etc/caddy` or the `caddy_data`/`caddy_config` named volumes (`podman volume inspect`).
- If Pocket ID returns an encryption-key error, verify the Podman secret exists (`podman secret ls`), that `/etc/pocket-id/pocket-id.env` still sets `ENCRYPTION_KEY_FILE=/run/secrets/encryption_key`, and that the key file has no trailing newline. Replacing the key on an existing database makes encrypted data unreadable.
- If Pocket ID's healthcheck fails with no output, verify the generated unit still passes `HealthCmd=CMD /app/pocket-id healthcheck` (exec form). The distroless image has no `/bin/sh`, so Podman's default `CMD-SHELL` form fails.
- If Pocket ID administration or initial setup returns HTTP 403, connect from a private/LAN/VPN address or add your current public IP to the `remote_ip` allowlist in `Caddy/sites/auth.conf`, then restart Caddy. Caddy intentionally blocks `/api/admin/*` and `/api/signup/setup` from non-allowlisted public IPs.
- If `https://searx.altmann.it/` returns 502 or times out, verify `searxng` is running and healthy (`podman ps`, `podman logs searxng`), that it is attached to `caddynet` with UID `977` and writable `searxng_config`/`searxng_cache` volumes, and that `/etc/caddy/sites/searxng.conf` proxies to `searxng:8080` (not `searx:8080`).
- If `homelab-update.service` fails with an image pull error for `ghcr.io/markaltmann/home-lab/...`, the GHCR package is private and the server has no read credential — see the GHCR access note in the GitOps section above.
- If a deployment was rolled back, the failure reason is in `journalctl -u homelab-update.service` (the lines before "rolling back"). The server keeps running the previous, still-pinned revision until you retry; fix the cause and run `systemctl start homelab-update.service`.

Contributing

- If you change the modules built into the Caddy binary, update `Dockerfile.caddy` and `refs.txt` accordingly and ensure CI labels are updated.
- Quadlet `Image=` lines are generated from `Caddy/quadlets/Containerfile` — run `python3 scripts/quadlet-images.py` after changing image references (CI does this automatically for its own digest pins and for Dependabot updates; `--check` verifies sync without writing).
- Keep secrets out of the repo. Use `Caddy/.env.tmpl` for examples only.

Useful links
- Caddy: https://caddyserver.com/
- CrowdSec: https://crowdsec.net/
- INWX provider docs: https://caddyserver.com/docs/modules/dns.providers.inwx
- caddy-crowdsec-bouncer: https://github.com/hslatman/caddy-crowdsec-bouncer

