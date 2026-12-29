# Wiki.js 3.13.0 (`wiki.altmann.it`) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add Wiki.js 3.13.0 behind Caddy at `wiki.altmann.it` with PostgreSQL 18, Pocket ID OIDC group mapping, trusted-network admin restrictions, and an updater-side pre-upgrade database backup guard.

**Architecture:** Two new quadlets (`wiki-db` PostgreSQL 18, `wiki` Wiki.js) on `caddynet` with no published ports, a `Caddy/sites/wiki.conf` fragment with the standard trusted-IP matcher for admin routes, and a backup guard in `deploy/homelab-update.sh` that dumps the wiki database via `podman exec wiki-db pg_dump` before any wiki unit file is changed or restarted. Repo artifacts only — server rollout is manual and documented in `README.md`/`TODO.md`.

**Tech Stack:** Podman quadlets, systemd, Caddy (existing image), PostgreSQL 18 Alpine, Wiki.js 3.13.0 (built-in `/wiki/config.yml` with `$(VAR)` env substitution), bash integration test with command stubs.

**Spec:** `docs/superpowers/specs/2026-12-28-wikijs-design.md` (approved). This plan argues from the spec; executors read both.

## Global Constraints

- Images pinned tag+digest; never hand-edit `Image=` in a `*.container` — edit `Caddy/quadlets/Containerfile` and run `python3 scripts/quadlet-images.py`.
  - Wiki.js: `docker.io/requarks/wiki:3.13.0@sha256:6932e9cb0fb56efb8cbcfa108ff4fb624eff4affaf245073ca26dabb0a85b1a7` (runs as `node`, UID/GID `1000:1000`, workdir `/wiki`, port 3000, image contains `curl`, `PUPPETEER_CACHE_DIR=/wiki/.cache/puppeteer`).
  - PostgreSQL: `docker.io/library/postgres:18-alpine@sha256:8b91ad9fee480dd9c050dd82285299bd6922db2a7cf19afb00fdb936ec561ce5` (UID/GID `70:70`, data at `/var/lib/postgresql`).
- Static addresses: `wiki` = `172.19.0.13` / `fd19:7e57:0:1::13` / MAC `02:19:00:00:00:13`; `wiki-db` = `172.19.0.14` / `fd19:7e57:0:1::14` / MAC `02:19:00:00:00:14`. No collisions (`.11`/`.12` reserved for Vikunja).
- Volumes: `wiki_data:/wiki/data:U`, `wiki_db_data:/var/lib/postgresql:U`. No Redis.
- Secret: only `wiki-db-password`, mounted `type=mount,target=db_password` (uid/gid/mode per container user, `mode=0400`); password reaches Wiki.js via `DB_PASS_FILE=/run/secrets/db_password` against the image's built-in config (env `$(DB_PASS)` stays unset and is overridden by `DB_PASS_FILE` in `backend/core/config.ts`).
- No `PublishPort` anywhere; both join `Network=caddynet.network`; `ReadOnly=true` + `ReadOnlyTmpfs=true`; `NoNewPrivileges=true`; `DropCapability=ALL`.
- Trusted allowlist (verbatim in all matchers): `private_ranges 10.8.0.0/24 fd10:8::/64 92.209.236.202/32 2a02:8070:188:ebc0:acd0:399e:a74:31a8/128`; non-trusted admin requests get `403`.
- Updater guard: `pg_dump -U wiki -d wiki -Fc` via `podman exec wiki-db`, verify exit 0 + non-empty file, abort **before any managed file is installed** on failure; must not silently skip when the DB is unreachable; skip only when `wiki-db.container` was never deployed (first deployment).
- Updater restart order keeps DB-before-app pairs; `wiki-db.service wiki.service` go after `comet-db.service comet.service`, before `caddy.service`.
- Wiki.js schema migrations are irreversible; never assume DB downgrade in any rollback path.
- No secrets in Git; `wiki.env.tmpl` is a non-secret template. YAML/JSON edits are parser-validated (AGENTS.md rule). No new runtime dependencies; the test is plain bash + coreutils + git.

## Review Focus

1. **A normal wiki-user flow breaks because Caddy blocks an API prefix the SPA needs** — e.g. `/_api/system*` is boot-critical-adjacent (flags normally arrive via `/_api/bootstrap`, but `stores/flags.js` can call `system/flags`), and `/_api/locales*`, `/_api/users/*`, `/_api/sites/*`, `/_api/icons*` are all used by non-admin UI. Expected: the matcher blocks only prefixes verified admin-only (`/_admin*`, groups, mail, scheduler, audit, api-keys, hooks, import, oauth, plus `/_terminal*`, `/_scim*`, `/_mcp*`); a rollout check (Task 4 TODO item) exercises an external wiki-user session before any extension of the matcher. Pinned by: `wiki.conf` content check (Task 2) + TODO rollout item.
2. **Backup guard runs but produces an empty/corrupt dump and deployment proceeds** — expected: abort. Pinned by: test scenario "empty dump aborts" (Task 3).
3. **Guard silently skips because wiki-db is down or unreachable** — expected: `pg_dump` failure aborts the run before file changes. Pinned by: test scenario "dump failure aborts" (Task 3).
4. **Wiki.js cannot write its data dirs under `ReadOnly=true` and crash-loops** — expected: writable `/wiki/data` volume + tmpfs `/tmp` and `/wiki/.cache`; `ReadOnlyTmpfs=true` already covers `/run`, `/dev/shm` (Chromium). Pinned by: quadlet content check (Task 1) + rollout `podman logs` check (Task 4 TODO).
5. **OIDC callback mismatch breaks login after setup** — the strategy UUID in `https://wiki.altmann.it/_api/auth/<strategy-uuid>/callback` is generated when the strategy is saved; registering a stale URL in Pocket ID breaks login. Expected: exact-callback registration and post-setup login verification. Pinned by: TODO rollout items (Task 4).

---

### Task 1: Quadlets, image pins, env template

**Files:**
- Create: `Caddy/quadlets/wiki-db.container`
- Create: `Caddy/quadlets/wiki.container`
- Create: `Caddy/quadlets/wiki.env.tmpl`
- Modify: `Caddy/quadlets/Containerfile`

**Interfaces:**
- Consumes: existing quadlet conventions (`comet-db.container`, `comet.container`, `invidious.container`), `scripts/quadlet-images.py` manifest sync.
- Produces: container names `wiki`, `wiki-db` (DNS names on `caddynet` used by Task 2's `reverse_proxy wiki:3000` and Task 3's `podman exec wiki-db`); Podman secret name `wiki-db-password`; host env file path `/etc/wiki/wiki.env`; service names `wiki.service`, `wiki-db.service` consumed by Task 3.

- [ ] **Step 1: Create `Caddy/quadlets/wiki-db.container`**

Mirror `comet-db.container` exactly, changing only names/addresses/secret/health:

```ini
[Unit]
Description=Wiki.js PostgreSQL Database
After=network-online.target
Wants=network-online.target

[Container]
Image=docker.io/library/postgres:18-alpine@sha256:8b91ad9fee480dd9c050dd82285299bd6922db2a7cf19afb00fdb936ec561ce5
ContainerName=wiki-db
HostName=wiki-db
Environment=POSTGRES_DB=wiki
Environment=POSTGRES_USER=wiki
Environment=POSTGRES_PASSWORD_FILE=/run/secrets/db_password
Secret=wiki-db-password,type=mount,target=db_password,uid=70,gid=70,mode=0400
# PostgreSQL 18 keeps versioned data under /var/lib/postgresql; :U chowns a fresh volume to postgres (70:70).
Volume=wiki_db_data:/var/lib/postgresql:U
Network=caddynet.network
# Static IPs in the reserved range (.2 Caddy, .3 Pocket ID, .4 whoami, .5 SearXNG, .6 Invidious DB, .7 Companion, .8 Invidious, .9 Comet DB, .10 Comet, .13 wiki, .14 wiki-db; .11/.12 reserved for Vikunja).
IP=172.19.0.14
IP6=fd19:7e57:0:1::14
# Static MAC keeps bridge ARP stable across container restarts.
PodmanArgs=--mac-address=02:19:00:00:00:14
# No PublishPort on purpose: Postgres is only reachable through caddynet.
ReadOnly=true
ReadOnlyTmpfs=true
# PostgreSQL needs a writable Unix socket directory.
Tmpfs=/run/postgresql:rw,mode=0777
User=70
Group=70
NoNewPrivileges=true
DropCapability=ALL
PidsLimit=256
Memory=512m
HealthCmd=CMD pg_isready -U wiki -d wiki
HealthInterval=30s
HealthTimeout=5s
HealthRetries=3
HealthStartPeriod=15s

[Service]
Restart=always
TimeoutStartSec=120

[Install]
WantedBy=multi-user.target default.target
```

- [ ] **Step 2: Create `Caddy/quadlets/wiki.container`**

Follows `invidious.container`/`comet.container` patterns; orders after `wiki-db.service`; health hits the readiness endpoint (`/_ready` returns 503 until `setReady()`, 200 after — verified in Wiki.js `backend/index.ts` + graceful-server):

```ini
[Unit]
Description=Wiki.js Wiki
After=network-online.target wiki-db.service
Wants=network-online.target wiki-db.service

[Container]
Image=docker.io/requarks/wiki:3.13.0@sha256:6932e9cb0fb56efb8cbcfa108ff4fb624eff4affaf245073ca26dabb0a85b1a7
ContainerName=wiki
HostName=wiki
# Non-secret runtime configuration (DB connection, DB_PASS_FILE path). The image's
# built-in /wiki/config.yml substitutes $(DB_HOST) etc.; DB_PASS_FILE overrides db.pass.
EnvironmentFile=/etc/wiki/wiki.env
Secret=wiki-db-password,type=mount,target=db_password,uid=1000,gid=1000,mode=0400
# :U chowns a fresh volume to the image user (node, 1000:1000); covers the image's
# declared /wiki/data/content and /wiki/data/repo volumes.
Volume=wiki_data:/wiki/data:U
Network=caddynet.network
IP=172.19.0.13
IP6=fd19:7e57:0:1::13
# Static MAC keeps bridge ARP stable across container restarts.
PodmanArgs=--mac-address=02:19:00:00:00:13
# No PublishPort on purpose: Wiki.js is only reachable through Caddy.
ReadOnly=true
ReadOnlyTmpfs=true
# Chromium/Puppeteer scratch space; ReadOnlyTmpfs covers /run and /dev/shm.
Tmpfs=/tmp:rw,size=512m,mode=1777
Tmpfs=/wiki/.cache:rw,size=256m,mode=1777
# Upstream image runs as node (UID/GID 1000).
User=1000
Group=1000
NoNewPrivileges=true
DropCapability=ALL
PidsLimit=512
Memory=1536m
HealthCmd=CMD /usr/bin/curl -fsS --max-time 5 http://127.0.0.1:3000/_ready
HealthInterval=30s
HealthTimeout=10s
HealthRetries=3
HealthStartPeriod=120s

[Service]
Restart=always
# First start runs schema migrations; later starts still re-verify the schema.
TimeoutStartSec=300

[Install]
WantedBy=multi-user.target default.target
```

- [ ] **Step 3: Create `Caddy/quadlets/wiki.env.tmpl`**

```sh
# Wiki.js runtime environment (non-secret) — copy to /etc/wiki/wiki.env.
# Secrets live only in the Podman secret wiki-db-password, mounted at
# /run/secrets/db_password and read through DB_PASS_FILE.
# Optional first-boot admin seed (Wiki.js creates admin@example.com/12345678
# otherwise); set for the FIRST start only, remove after OIDC admin verification:
#   ADMIN_EMAIL=<real-admin-email>
#   ADMIN_PASS=<generated-strong-password>

DB_HOST=wiki-db
DB_PORT=5432
DB_USER=wiki
DB_NAME=wiki
DB_SCHEMA=wiki
DB_SSL=false
DB_PASS_FILE=/run/secrets/db_password
```

- [ ] **Step 4: Add both pins to `Caddy/quadlets/Containerfile`**

Insert after the `# quadlet: comet.container` FROM block, before `# quadlet: wg-portal.container`:

```
# quadlet: wiki-db.container
FROM docker.io/library/postgres:18-alpine@sha256:8b91ad9fee480dd9c050dd82285299bd6922db2a7cf19afb00fdb936ec561ce5

# quadlet: wiki.container
FROM docker.io/requarks/wiki:3.13.0@sha256:6932e9cb0fb56efb8cbcfa108ff4fb624eff4affaf245073ca26dabb0a85b1a7
```

- [ ] **Step 5: Sync and verify image references**

Run: `python3 scripts/quadlet-images.py && python3 scripts/quadlet-images.py --check`
Expected: first command prints "All quadlet image references are in sync." (or updates the two new quadlets), `--check` exits 0.

- [ ] **Step 6: Commit**

```bash
git add Caddy/quadlets/wiki-db.container Caddy/quadlets/wiki.container Caddy/quadlets/wiki.env.tmpl Caddy/quadlets/Containerfile
git commit -m "wiki: add Wiki.js and PostgreSQL quadlets with digest-pinned images"
```

---

### Task 2: Caddy site fragment

**Files:**
- Create: `Caddy/sites/wiki.conf`

**Interfaces:**
- Consumes: global snippets (`access_log`, `security_headers`, `inwx_tls`), `crowdsec` middleware, upstream name `wiki:3000` (Task 1).
- Produces: `wiki.altmann.it` site; the `@admin-outside` matcher is the pinned defense-in-depth boundary referenced by Task 4's rollout checks.

- [ ] **Step 1: Create `Caddy/sites/wiki.conf`**

```caddyfile
wiki.altmann.it {
    import access_log
    import security_headers
    import inwx_tls 18s

    # Keep Wiki.js's admin UI, clearly-admin-only API prefixes, and the admin
    # terminal/SCIM/MCP endpoints private (LAN/VPN, including WireGuard peer
    # subnets 10.8.0.0/24 and fd10:8::/64, plus the home-admin IP allowlist).
    # Public clients keep the wiki content, login, OIDC callback, profile and
    # normal page APIs: /_api/users/*, /_api/sites/*, /_api/locales*,
    # /_api/bootstrap, /_api/auth/* are NOT blocked here (Wiki.js permissions
    # protect them; the SPA fetches some from every session).
    # shortcut: /_api/system* not blocked until rollout proves system/flags is
    # never fetched outside admin contexts, extend the matcher then.
    @admin-outside {
        path /_admin /_admin/* /_api/groups /_api/groups/* /_api/mail /_api/mail/* /_api/scheduler /_api/scheduler/* /_api/audit /_api/audit/* /_api/api-keys /_api/api-keys/* /_api/hooks /_api/hooks/* /_api/import /_api/import/* /_api/oauth /_api/oauth/* /_terminal /_terminal/* /_scim /_scim/* /_mcp /_mcp/*
        not remote_ip private_ranges 10.8.0.0/24 fd10:8::/64 92.209.236.202/32 2a02:8070:188:ebc0:acd0:399e:a74:31a8/128
    }

    route {
        crowdsec
        respond @admin-outside 403
        # WebSocket upgrades for /_collab work through Caddy by default.
        reverse_proxy wiki:3000
    }
}
```

- [ ] **Step 2: Verify consistency with sibling fragments**

Check: same matcher allowlist values as `auth.conf`/`comet.conf`/`vpn.conf` (byte-identical IP list); `path` matcher uses space-separated exact + `/*` pairs; no colons in block properties. Run: `grep -n "92.209.236.202/32" Caddy/sites/wiki.conf`
Expected: exactly one line, inside the matcher.

- [ ] **Step 3: Commit**

```bash
git add Caddy/sites/wiki.conf
git commit -m "wiki: add Caddy site fragment with trusted-network admin restrictions"
```

---

### Task 3: Updater wiki integration + pre-upgrade backup guard + test

**Files:**
- Modify: `deploy/homelab-update.sh`
- Test: `tests/test-homelab-update-wiki-guard.sh` (new directory)

**Interfaces:**
- Consumes: service names `wiki-db.service`/`wiki.service`, container name `wiki-db`, DB role/db `wiki` (Task 1); `STATE_DIR` (`/etc/homelab`) for the dump directory.
- Produces: dump files at `$STATE_DIR/wiki-dumps/wiki-<UTC timestamp>.dump` (custom format, restorable via `pg_restore`); test entry point `tests/test-homelab-update-wiki-guard.sh` (exit 0 = all scenarios pass).

- [ ] **Step 1: Write the failing test**

Create `tests/test-homelab-update-wiki-guard.sh`, self-contained bash (`set -euo pipefail`), no new deps. Harness:

- `T=$(mktemp -d)` with `trap 'rm -rf "$T"' EXIT`.
- Fixture bare repo at `$T/remote.git` (real git, branch `main`) containing, at rev1: `Caddy/Caddyfile`, `Caddy/sites/{auth,searxng,invidious,comet,vpn,wiki}.conf`, `Caddy/quadlets/caddynet.network`, and minimal `*.container` files for **every** name in the script's `CONTAINER_QUADLETS` array (each `[Container]` + a distinct `Image=stub:N` line).
- Pre-deployed host state: `$T/etc/caddy/sites/` populated from rev1 site files; `$T/etc/containers/systemd/` populated from rev1 quadlets (+ `caddynet.network`); `$T/state/deployed-rev` = rev1. For the first-deploy scenario, ETC and REV_FILE start empty instead.
- Stub bin dir `$T/bin` prepended to `PATH`; each stub appends `"$@"` to `$T/calls.log`:
  - `podman`: `pull *` → exit 0. `exec wiki-db pg_dump ...` → scenario-dependent: (a) emit `WIKIDUMPFAKE` to stdout, exit 0; (b) exit 1; (c) emit nothing, exit 0.
  - `systemctl`: `show -p LoadState --value` → `loaded`; `is-active --quiet` → exit 0; `restart|stop|daemon-reload` → log + exit 0.
  - `curl`: always echo `200`.
- Run helper: `env CLONE_DIR=$T/clone STATE_DIR=$T/state ETC_CADDY_DIR=$T/etc/caddy ETC_SYSTEMD_DIR=$T/etc/containers/systemd REPO_URL=$T/remote.git PATH=$T/bin:$PATH bash deploy/homelab-update.sh`.
- Scenarios (each = fresh fixture state, then scenario-specific change pushed as rev2):
  1. **wiki image changed → guard runs, deploy proceeds:** rev2 modifies `wiki.container` (append a comment). Assert: exit 0; exactly one `pg_dump` call logged; a non-empty `wiki-*.dump` exists in `$T/state/wiki-dumps/`; `$T/etc/containers/systemd/wiki.container` equals rev2 content; `calls.log` contains `restart wiki-db.service` **before** `restart wiki.service`; rev2 recorded in `deployed-rev`.
  2. **dump failure aborts before changes:** same change, stub pg_dump exits 1. Assert: exit non-zero; `wiki.container` in ETC still rev1 content; no `restart` lines in `calls.log`; no `wiki-*.dump` file.
  3. **empty dump aborts before changes:** stub pg_dump exits 0 writing nothing. Assert: exit non-zero; ETC wiki quadlets unchanged; no restarts.
  4. **no wiki change → no guard:** rev2 modifies only `searxng.conf`. Assert: exit 0; zero `pg_dump` calls; deploy completes.
  5. **first deployment skips guard:** ETC/REV_FILE empty, rev1 has wiki quadlets. Assert: exit 0; zero `pg_dump` calls; wiki quadlets installed.
- Assertions use a small `fail()`/`assert_contains calls.log "..."` helper set; final line `echo "all wiki backup guard scenarios passed"`.

Run: `bash tests/test-homelab-update-wiki-guard.sh`
Expected: FAIL (no `pg_dump` behavior exists yet in the script — scenario 1 asserts a dump that never happens; the script also restarts in the wrong order/without wiki entries).

- [ ] **Step 2: Implement the updater changes in `deploy/homelab-update.sh`**

a. Header comment: add `wiki-db.container, wiki.container` to the managed quadlets list, `wiki.conf` to the sites list, and add `/etc/wiki/` to the "Never touched" line.

b. Arrays — insert after `comet.container` in `CONTAINER_QUADLETS`: `wiki-db.container` then `wiki.container` (DB before app). Append `wiki.conf` to `SITES`.

c. `HEALTH_CHECKS` — append after the comet entries:

```bash
  "https://wiki.altmann.it/_live 200"
  "https://wiki.altmann.it/_ready 200"
```

d. New constants near `KEEP_BACKUPS=5`:

```bash
# Pre-upgrade wiki database dumps (custom pg_dump format). Not pruned: each
# 3.x upgrade is rare and the spec requires retaining pre-upgrade dumps.
WIKI_DUMP_DIR="$STATE_DIR/wiki-dumps"
```

e. New functions after `podman_pull()`:

```bash
# True when a wiki unit change is pending on an EXISTING deployment: a
# deployed wiki-db.container exists and either wiki quadlet differs from main.
# On a first deployment there is no database to protect, so the guard skips.
wiki_units_changed() {
  [ -e "$ETC_SYSTEMD_DIR/wiki-db.container" ] || return 1
  local q
  for q in wiki-db.container wiki.container; do
    if ! cmp -s "$repo_quadlets/$q" "$ETC_SYSTEMD_DIR/$q"; then
      return 0
    fi
  done
  return 1
}

# Dump the wiki database before any wiki unit file is changed or restarted.
# Wiki.js runs irreversible schema migrations at startup, so the rollback path
# cannot undo an upgrade — this dump is the only recovery point. Fails the
# whole deployment (before touching any managed file) when the dump fails or
# is empty; a temporarily unavailable database must abort, never skip.
wiki_backup_guard() {
  local dump_file
  mkdir -p "$WIKI_DUMP_DIR"
  dump_file="$WIKI_DUMP_DIR/wiki-$(date -u +%Y%m%dT%H%M%SZ).dump"
  log "wiki backup guard: dumping wiki database to $dump_file"
  if ! podman exec wiki-db pg_dump -U wiki -d wiki -Fc > "$dump_file.tmp"; then
    rm -f "$dump_file.tmp"
    die "wiki backup guard: pg_dump failed (is wiki-db running?); aborting before any file changes"
  fi
  if [ ! -s "$dump_file.tmp" ]; then
    rm -f "$dump_file.tmp"
    die "wiki backup guard: pg_dump produced an empty dump; aborting before any file changes"
  fi
  mv "$dump_file.tmp" "$dump_file"
  log "wiki backup guard: dump ok ($(stat -c %s "$dump_file") bytes)"
}
```

f. Call site — immediately after the image-pull loop (`# 2. Backup current deployed files...` comment comes after), insert:

```bash
  # Wiki.js upgrades run irreversible schema migrations at startup. Dump and
  # verify the wiki database BEFORE any managed file change or restart.
  if wiki_units_changed; then
    wiki_backup_guard
  fi
```

g. Restart order — in the `ordered=()` construction loop, insert `wiki-db.service wiki.service` immediately after `comet-db.service comet.service`:

```bash
  for unit in pocket-id.service searxng.service \
      invidious-db.service invidious-companion.service invidious.service \
      comet-db.service comet.service \
      wiki-db.service wiki.service \
      caddy.service wg-portal.service; do
```

h. Entry-point guard at the bottom (replaces the bare `main "$@"` call) so the test can source-less invoke via subshell while keeping direct execution identical:

```bash
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
```

- [ ] **Step 3: Run the test to verify it passes**

Run: `bash tests/test-homelab-update-wiki-guard.sh`
Expected: PASS, final line "all wiki backup guard scenarios passed".

- [ ] **Step 4: Syntax-check and full-repo consistency**

Run: `bash -n deploy/homelab-update.sh && bash -n tests/test-homelab-update-wiki-guard.sh && python3 scripts/quadlet-images.py --check`
Expected: all exit 0.

- [ ] **Step 5: Commit**

```bash
git add deploy/homelab-update.sh tests/test-homelab-update-wiki-guard.sh
git commit -m "updater: add wiki units and pre-upgrade pg_dump backup guard"
```

---

### Task 4: Documentation and rollout checklist

**Files:**
- Modify: `README.md`
- Modify: `AGENTS.md`
- Modify: `TODO.md`

**Interfaces:**
- Consumes: all artifacts from Tasks 1–3 (names, paths, secret name, dump dir, matcher).
- Produces: server operator instructions; `TODO.md` Wiki.js rollout checklist (the human validation gate the spec requires).

- [ ] **Step 1: README.md updates**

a. **Services behind Caddy table**: add row `| wiki.altmann.it | Wiki.js 3.13.0 | wiki:3000 | wiki.conf | Wiki content behind Pocket ID login (wiki-users/wiki-admins only); /_admin and admin-only API prefixes plus /_terminal//_scim//_mcp restricted to private ranges, WireGuard peer ranges, + home-admin IP allowlist |`.

b. **Per-service details**: add a Wiki.js bullet — PostgreSQL-backed (no Redis), digest-pinned, read-only rootfs with tmpfs, `DB_PASS_FILE` secret pattern, MCP disabled in v1, admin routes restricted at Caddy with Wiki.js permissions as the second layer.

c. **Repository layout**: extend `Caddy/sites/` and `Caddy/quadlets/` descriptions to include wiki entries; mention `tests/`.

d. **Environment & secrets**: add `wiki-db-password` row (`wiki-db.container`/`wiki.container`, "PostgreSQL password via `DB_PASS_FILE`") to the Podman secrets table; add `/etc/wiki/wiki.env` (from `Caddy/quadlets/wiki.env.tmpl`) to the host-managed files line.

e. **Quadlet inventory**: add `wiki-db.container` and `wiki.container` bullets (addresses, volumes, health cmds, dependency order).

f. **First-time deployment**: add `install -d -m 700 /etc/wiki`, `install -m 600 Caddy/quadlets/wiki.env.tmpl /etc/wiki/wiki.env` (fill `ADMIN_EMAIL`/`ADMIN_PASS` for first start), a `# 2f` secret-creation block for `wiki-db-password` (`openssl rand -hex 24`, `podman secret create`, `shred -u`, no trailing newline), add both quadlets to the install list and `wiki-db.service wiki.service` to the start line before `caddy.service`.

g. **Post-deployment notes — Backups**: add `wiki_db_data` + `wiki_data` volumes and the `wiki-db-password` secret to the off-host backup list sentence.

h. **New section "Wiki.js (wiki.altmann.it)"** after the WireGuard section, covering: first login with the seeded admin (from LAN/VPN/allowlisted IP); set site hostname to `wiki.altmann.it`; enable **Trust X-Forwarded-* Proxy Headers** under Security (Caddy provides `X-Forwarded-*`); create Wiki.js groups `wiki-users` (read/write page rules, comments, uploads) and `wiki-admins` (`manage:system`); remove content-granting page rules from the default **Users** group so only mapped groups grant access; create the Pocket ID OIDC strategy in Wiki.js admin (issuer `https://auth.altmann.it`, scopes `openid profile email groups`, discovery + PKCE, group mapping by name with `unassignMissingGroups`, Allow Registration on) and copy the exact callback `https://wiki.altmann.it/_api/auth/<strategy-uuid>/callback` into a new confidential Pocket ID client `wiki` restricted to the `wiki-users`/`wiki-admins` Pocket ID groups; store the client secret only in Wiki.js (DB); verify a `wiki-admins` user gets admin access; then remove `ADMIN_EMAIL`/`ADMIN_PASS` from `/etc/wiki/wiki.env`, disable local password login, and delete/deactivate the seeded admin; break-glass recovery via `podman exec -it wiki node --no-experimental-webstorage backend/cli.ts <grant-admin|reset-password|list-admins>`; MCP stays disabled in v1 (`/_mcp` blocked at Caddy) with the later OAuth-2.1-preferred enablement as follow-up.

i. **GitOps section**: note the wiki backup guard — when a wiki unit changes, `homelab-update.sh` dumps the DB to `/etc/homelab/wiki-dumps/` before touching any file and aborts on failure; dumps are retained (not pruned); never rely on rollback for schema changes, restore the dump + previous image instead.

- [ ] **Step 2: AGENTS.md updates**

a. Repository layout: add wiki entries to the `Caddy/sites/` production list (with restriction summary), the quadlet list (`wiki-db.container`, `wiki.container`, `wiki.env.tmpl`), and mention `tests/test-homelab-update-wiki-guard.sh` in the deploy/ section bullet.

b. Caddyfile conventions: add the Wiki.js admin-restriction note (matcher paths and the `shortcut:` rationale for not blocking `/_api/system*` yet).

c. Secrets paragraph: add `wiki-db-password` + `/etc/wiki/wiki.env` to the never-commit list.

d. Updater paragraph: add the backup-guard behavior (runs before any wiki unit change; abort on dump failure; dumps under `/etc/homelab/wiki-dumps/`).

e. Local verification section: add "run `bash tests/test-homelab-update-wiki-guard.sh`" as the updater regression check.

- [ ] **Step 3: TODO.md — new "Wiki.js" section** with unchecked manual tasks:

- [ ] Create INWX A (`91.98.42.83`) + AAAA (`2a01:4f8:c014:c23b::1`) records for `wiki.altmann.it`.
- [ ] Install `/etc/wiki/wiki.env` (with temporary `ADMIN_EMAIL`/`ADMIN_PASS`), create the `wiki-db-password` secret, install `wiki-db.container`/`wiki.container`/`wiki.conf`, reinstall `/usr/local/bin/homelab-update.sh`, then `daemon-reload` + start `wiki-db.service wiki.service`.
- [ ] Verify `/_live` + `/_ready` return 200 through Caddy; record startup duration and confirm the updater's default 120s health wait suffices (extend if migrations are slower).
- [ ] Complete the Wiki.js first-run setup per README "Wiki.js (wiki.altmann.it)": hostname, Trust Proxy, groups (`wiki-users`/`wiki-admins`), OIDC strategy + Pocket ID client with the exact strategy callback, group mapping verified with a real `wiki-admins` and a real `wiki-users` login.
- [ ] Verify users outside the groups cannot read/write (Pocket ID client group restriction and/or emptied default Users group rules).
- [ ] From an external (non-trusted) IP: `curl -I https://wiki.altmann.it/_admin` → 403; `/_api/groups` → 403; `/_terminal` → 403; `/_mcp` → 403; `/` and `/login` → 200. From trusted IP: admin UI loads.
- [ ] Exercise a normal wiki-user session end-to-end from outside the trusted networks (login, read, edit, comment, upload, icon picker, collab websocket) — confirms the matcher didn't over-block. Then restart `wiki.service` and confirm pages, history, and uploads persist (content lives in PostgreSQL, uploads in `wiki_data`).
- [ ] Confirm MCP is unavailable (admin area shows MCP disabled; `/_mcp` blocked).
- [ ] Measure wiki container memory/PIDs under render + edit load; adjust `Memory=`/`PidsLimit=` from measured usage.
- [ ] After OIDC verification: remove `ADMIN_EMAIL`/`ADMIN_PASS` from `/etc/wiki/wiki.env`, disable local password login, delete the seeded admin, restart.
- [ ] Trigger a simulated image update (manual updater run with a changed `wiki.container`) and confirm the guard writes a dump under `/etc/homelab/wiki-dumps/` before restarting; then run a one-off restore drill: create scratch DB `wiki_restore_test` in the wiki-db container, `pg_restore` the dump into it, verify page rows, drop the scratch DB.
- [ ] Back up `wiki_db_data`, `wiki_data`, and the `wiki-db-password` secret off-host (Hetzner server backups; Synology job still in planning).

- [ ] **Step 4: Commit**

```bash
git add README.md AGENTS.md TODO.md
git commit -m "docs: document Wiki.js deployment, OIDC setup, and rollout checklist"
```

---

## Self-review notes

- Spec coverage: quadlets/pins/env (T1), Caddy restrictions (T2), updater guard + order + health checks + tests (T3), deployment/OIDC/groups/backup/restore/MCP-off/docs (T4). Spec's "verify exact restricted matcher during rollout" → TODO item + `shortcut:` comment; "verify health codes/timing" → TODO item; "UID/GID verified" baked in (1000:1000 / 70:70); "admin@example.com seed" handled via documented temporary ADMIN_* env; Confluence/SMTP explicitly out of scope (spec non-goals, not planned).
- Type consistency: `wiki-db-password` (T1) ↔ docs (T4); `wiki-db` container name ↔ guard `podman exec wiki-db`; `wiki-dumps` dir ↔ docs; service names ↔ updater arrays.
- Proportion: config blocks are the deliverable (infra repo), updater diff is exact, test is specified by scenarios + assertions rather than full transcript.
