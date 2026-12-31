#!/usr/bin/env bash
# homelab-update.sh — pull-based (GitOps) deployment for the quadlet stack.
#
# The repository's main branch is the desired state: quadlets reference images
# pinned by digest (the custom Caddy image is pinned automatically by the
# docker-image workflow; upstream images by Dependabot). This script runs on
# the server, fetches main, pulls the exact pinned images, copies the managed
# config files into place, and restarts only the services whose files changed.
# If a service fails to come up healthy afterwards, the previously deployed
# files are restored and the affected services restarted again (rollback).
#
# Managed (overwritten) on the server:
#   Caddy/Caddyfile                   -> /etc/caddy/Caddyfile
#   Caddy/sites/auth.conf, searxng.conf, invidious.conf, comet.conf, vpn.conf,
#               wiki.conf, todo.conf
#                                     -> /etc/caddy/sites/
#   Caddy/quadlets/caddy.container,
#             pocket-id.container,
#             searxng.container,
#             invidious-db.container,
#             invidious-companion.container,
#             invidious.container,
#             comet-db.container,
#             comet.container,
#             wiki-db.container,
#             wiki.container,
#             vikunja-db.container,
#             vikunja.container,
#             wg-portal.container          -> /etc/containers/systemd/
# Never touched: /etc/caddy/.env, /etc/pocket-id/, /etc/invidious/, /etc/comet/,
# /etc/wiki/, /etc/vikunja/, /etc/wg-portal/, /etc/wireguard/, Podman secrets,
# firewall/nftables, CrowdSec, sysctl (host-managed).
#
# Install (see README.md "Automated image updates & host deployment"):
#   install -m 755 deploy/homelab-update.sh /usr/local/bin/homelab-update.sh
#   install -m 644 deploy/homelab-update.service deploy/homelab-update.timer /etc/systemd/system/
#   systemctl daemon-reload && systemctl enable --now homelab-update.timer
#   systemctl start homelab-update.service   # initial run records current rev
#
# GHCR access: the custom Caddy image lives in a private GHCR package. Either
# make the package public, or create a PAT with read:packages and run
#   podman login --authfile /etc/containers/auth.json ghcr.io -u <user>
# (chmod 600 /etc/containers/auth.json). This script picks the authfile up
# automatically. Without access, the script fails BEFORE changing anything.

set -euo pipefail

REPO_URL="${REPO_URL:-https://github.com/markaltmann/home-lab.git}"
CLONE_DIR="${CLONE_DIR:-/opt/homelab}"
STATE_DIR="${STATE_DIR:-/etc/homelab}"
ETC_CADDY_DIR="${ETC_CADDY_DIR:-/etc/caddy}"
ETC_SYSTEMD_DIR="${ETC_SYSTEMD_DIR:-/etc/containers/systemd}"
REV_FILE="$STATE_DIR/deployed-rev"
BACKUP_ROOT="$STATE_DIR/backup"
LOCK_FILE="$STATE_DIR/update.lock"
KEEP_BACKUPS=5

# Pre-upgrade wiki database dumps (custom pg_dump format). Not pruned: each
# 3.x upgrade is rare and the spec requires retaining pre-upgrade dumps.
WIKI_DUMP_DIR="$STATE_DIR/wiki-dumps"

# Pre-upgrade vikunja database dumps (custom pg_dump format). Not pruned for
# the same reason as the wiki dumps: Vikunja migrations are irreversible.
VIKUNJA_DUMP_DIR="$STATE_DIR/vikunja-dumps"

# Production services managed by this script (whoami/hello are smoke-test
# examples and are deliberately not deployed).
NETWORK_QUADLET="caddynet.network"
CONTAINER_QUADLETS=(
  caddy.container
  pocket-id.container
  searxng.container
  invidious-db.container
  invidious-companion.container
  invidious.container
  comet-db.container
  comet.container
  wiki-db.container
  wiki.container
  vikunja-db.container
  vikunja.container
  wg-portal.container
)
SITES=(auth.conf searxng.conf invidious.conf comet.conf vpn.conf wiki.conf todo.conf)

# HTTP health checks after any restart ("<url> <expected status>").
HEALTH_CHECKS=(
  "https://auth.altmann.it/healthz 204"
  "https://auth.altmann.it/ 200"
  "https://searx.altmann.it/healthz 200"
  "https://searx.altmann.it/ 200"
  "https://yt.altmann.it/api/v1/stats 200"
  # Unauthenticated companion API must be rejected (proves the /companion/* route).
  "https://yt.altmann.it/companion/youtubei/v1/player 401"
  "https://comet.altmann.it/health 200"
  "https://wiki.altmann.it/_live 200"
  "https://wiki.altmann.it/_ready 200"
  "https://todo.altmann.it/health 200"
  # wg-portal redirects / -> /app; /app/ serves the SPA and returns 200.
  "https://vpn.altmann.it/app/ 200"
)

log() { printf '[homelab-update] %s\n' "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }

http_code() {
  local url=$1 host
  # Connect to Caddy on loopback instead of resolving the public hostname, so
  # stale/negative resolver caches or hairpin NAT cannot fail a healthy deploy.
  # SNI and certificate validation still use the real hostname.
  host=${url#*://}
  host=${host%%/*}
  host=${host%%:*}
  curl -sS -o /dev/null --max-time 10 \
    --resolve "$host:443:127.0.0.1" \
    -w '%{http_code}' "$url" 2>/dev/null || echo 000
}

unit_exists() { # unit
  [ "$(systemctl show -p LoadState --value "$1" 2>/dev/null)" != "not-found" ]
}

wait_http() { # url expected [tries]
  local url=$1 want=$2 tries=${3:-24} i=0 got
  while :; do
    got=$(http_code "$url")
    if [ "$got" = "$want" ]; then
      log "health ok: $url -> $want"
      return 0
    fi
    i=$((i + 1))
    if [ "$i" -ge "$tries" ]; then
      log "health check failed: $url (want $want, got $got)" >&2
      return 1
    fi
    sleep 5
  done
}

wait_active() { # unit [timeout_s]
  local unit=$1 timeout=${2:-90} waited=0
  while [ "$waited" -lt "$timeout" ]; do
    if systemctl is-active --quiet "$unit"; then
      log "active: $unit"
      return 0
    fi
    sleep 2
    waited=$((waited + 2))
  done
  systemctl --no-pager --lines=20 status "$unit" >&2 || true
  return 1
}

install_managed() { # src dest backup_copy
  local src=$1 dest=$2 bak=$3
  if [ -e "$dest" ]; then
    cp -a "$dest" "$bak"
  else
    printf '%s\n' "$dest" >> "$backup_dir/added.txt"
  fi
  install -m 644 "$src" "$dest"
}

restore_backup() { # backup_dir
  local bdir=$1 f
  [ -d "$bdir" ] || return 0
  if [ -f "$bdir/added.txt" ]; then
    while IFS= read -r f; do
      [ -n "$f" ] && rm -f -- "$f"
    done < "$bdir/added.txt"
  fi
  if [ -e "$bdir/Caddyfile" ]; then
    install -m 644 "$bdir/Caddyfile" "$ETC_CADDY_DIR/Caddyfile"
  fi
  for f in "$bdir"/sites/*; do
    if [ -e "$f" ]; then
      install -m 644 "$f" "$ETC_CADDY_DIR/sites/$(basename "$f")"
    fi
  done
  for f in "$bdir"/systemd/*; do
    if [ -e "$f" ]; then
      install -m 644 "$f" "$ETC_SYSTEMD_DIR/$(basename "$f")"
    fi
  done
  return 0
}

podman_pull() { # image_ref
  local ref=$1
  if [ -f /etc/containers/auth.json ]; then
    podman pull --authfile /etc/containers/auth.json "$ref" >/dev/null
  else
    podman pull "$ref" >/dev/null
  fi
}

# True when a managed Caddy config file (root Caddyfile or any production
# site fragment) differs between the checkout and what is deployed.
caddy_config_changed() {
  cmp -s "$CLONE_DIR/Caddy/Caddyfile" "$ETC_CADDY_DIR/Caddyfile" || return 0
  local f
  for f in "${SITES[@]}"; do
    cmp -s "$CLONE_DIR/Caddy/sites/$f" "$ETC_CADDY_DIR/sites/$f" || return 0
  done
  return 1
}

# Validate the staged Caddy config with the freshly pulled pinned image before
# any file change: an image without a needed module (e.g. Coraza) cannot parse
# the config, and deploying it anyway would fail every 30 minutes.
caddy_validate_config() {
  local image
  image=$(awk -F= '$1=="Image"{print $2; exit}' "$repo_quadlets/caddy.container")
  [ -n "$image" ] || die "no Image= line in caddy.container"
  local args=(--rm --network=none
    -v "$CLONE_DIR/Caddy/Caddyfile:/etc/caddy/Caddyfile:ro,Z"
    -v "$CLONE_DIR/Caddy/sites:/etc/caddy/sites:ro,Z")
  if [ -f "$ETC_CADDY_DIR/.env" ]; then
    args+=(--env-file "$ETC_CADDY_DIR/.env")
  fi
  log "validating staged Caddy config with $image"
  # Deviation from the plan's literal snippet: the image ENTRYPOINT is already
  # /usr/bin/caddy, so podman args append to it — passing a literal "caddy"
  # command would run "/usr/bin/caddy caddy validate" (unknown command).
  podman run "${args[@]}" "$image" validate \
    --config /etc/caddy/Caddyfile --adapter caddyfile
}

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

postgres_major() { # image_ref
  local ref=$1 tag
  case "$ref" in
    *postgres:*) ;;
    *) return 1 ;;
  esac
  tag=${ref##*postgres:}
  tag=${tag%%@*}
  if [[ "$tag" =~ ^([0-9]+) ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  fi
  return 1
}

# PostgreSQL majors have incompatible data directories; never let an automatic
# update replace one major with another (which crash-loops the DB on startup).
check_postgres_majors() { # repo_quadlets
  local repo_quadlets=$1 quadlet dest old_ref new_ref old_major new_major
  for quadlet in comet-db.container wiki-db.container invidious-db.container vikunja-db.container; do
    dest="$ETC_SYSTEMD_DIR/$quadlet"
    [ -e "$dest" ] || continue
    old_ref=$(awk -F= '$1=="Image"{print $2; exit}' "$dest")
    new_ref=$(awk -F= '$1=="Image"{print $2; exit}' "$repo_quadlets/$quadlet")
    if old_major=$(postgres_major "$old_ref"); then
      if ! new_major=$(postgres_major "$new_ref") || [ "$old_major" != "$new_major" ]; then
        die "refusing PostgreSQL major upgrade for $quadlet ($old_major -> ${new_major:-unknown}); PostgreSQL majors need a manual dump/restore. See README.md \"PostgreSQL major upgrades\"."
      fi
    fi
  done
}

# Dump the wiki database before any wiki unit file is changed or restarted.
# Wiki.js runs irreversible schema migrations at startup, so the rollback path
# cannot undo an upgrade — this dump is the only recovery point. Fails the
# whole deployment (before touching any managed file) when the dump fails or
# is empty; a temporarily unavailable database must abort, never skip.
wiki_backup_guard() {
  local dump_file
  mkdir -p "$WIKI_DUMP_DIR"
  chmod 700 "$WIKI_DUMP_DIR"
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
  chmod 600 "$dump_file.tmp"
  mv "$dump_file.tmp" "$dump_file"
  log "wiki backup guard: dump ok ($(stat -c %s "$dump_file") bytes)"
}

# True when a vikunja unit change is pending on an EXISTING deployment: a
# deployed vikunja-db.container exists and either vikunja quadlet differs from
# main. On a first deployment there is no database to protect, so it skips.
vikunja_units_changed() {
  [ -e "$ETC_SYSTEMD_DIR/vikunja-db.container" ] || return 1
  local q
  for q in vikunja-db.container vikunja.container; do
    if ! cmp -s "$repo_quadlets/$q" "$ETC_SYSTEMD_DIR/$q"; then
      return 0
    fi
  done
  return 1
}

# Dump the vikunja database before any vikunja unit file is changed or
# restarted. Vikunja runs irreversible schema migrations at startup, so the
# rollback path cannot undo an upgrade — this dump is the only recovery point
# (the vikunja_files volume is covered by the off-host backup, not this guard).
# Fails the whole deployment (before touching any managed file) when the dump
# fails or is empty; a temporarily unavailable database must abort, never skip.
vikunja_backup_guard() {
  local dump_file
  mkdir -p "$VIKUNJA_DUMP_DIR"
  chmod 700 "$VIKUNJA_DUMP_DIR"
  dump_file="$VIKUNJA_DUMP_DIR/vikunja-$(date -u +%Y%m%dT%H%M%SZ).dump"
  log "vikunja backup guard: dumping vikunja database to $dump_file"
  if ! podman exec vikunja-db pg_dump -U vikunja -d vikunja -Fc > "$dump_file.tmp"; then
    rm -f "$dump_file.tmp"
    die "vikunja backup guard: pg_dump failed (is vikunja-db running?); aborting before any file changes"
  fi
  if [ ! -s "$dump_file.tmp" ]; then
    rm -f "$dump_file.tmp"
    die "vikunja backup guard: pg_dump produced an empty dump; aborting before any file changes"
  fi
  chmod 600 "$dump_file.tmp"
  mv "$dump_file.tmp" "$dump_file"
  log "vikunja backup guard: dump ok ($(stat -c %s "$dump_file") bytes)"
}

main() {
  mkdir -p "$STATE_DIR" "$ETC_CADDY_DIR/sites" "$ETC_SYSTEMD_DIR" "$BACKUP_ROOT"
  exec 9>"$LOCK_FILE"
  flock -n 9 || { log 'another update run holds the lock; exiting'; exit 0; }

  if [ ! -d "$CLONE_DIR/.git" ]; then
    log "cloning $REPO_URL into $CLONE_DIR"
    git clone -q "$REPO_URL" "$CLONE_DIR"
  fi
  git -C "$CLONE_DIR" fetch -q origin main
  local target_rev
  target_rev=$(git -C "$CLONE_DIR" rev-parse origin/main)
  git -C "$CLONE_DIR" checkout -q --detach "$target_rev"

  local deployed_rev=""
  [ -f "$REV_FILE" ] && deployed_rev=$(<"$REV_FILE")
  if [ "$deployed_rev" = "$target_rev" ]; then
    log "already at $target_rev"
    exit 0
  fi
  if [ -n "$deployed_rev" ]; then
    log "updating $deployed_rev -> $target_rev"
  else
    log "first run (no recorded revision); reconciling with $target_rev"
  fi

  local repo_quadlets="$CLONE_DIR/Caddy/quadlets"

  # Network changes are rare and a bridge cannot be re-created while containers
  # are attached; require a manual step instead of half-applying it.
  if ! cmp -s "$repo_quadlets/$NETWORK_QUADLET" "$ETC_SYSTEMD_DIR/$NETWORK_QUADLET"; then
    die "$NETWORK_QUADLET changed on main ($target_rev). Redeploy manually: stop caddy/pocket-id/searxng/invidious/comet/wiki/vikunja services, 'systemctl stop caddynet-network.service', install the new file, 'systemctl daemon-reload', then start network -> upstreams -> caddy."
  fi

  # PostgreSQL majors need a manual dump/restore; fail before changing anything.
  check_postgres_majors "$repo_quadlets"

  # 1. Pull every pinned image BEFORE touching any file (fail-safe).
  local quadlet ref
  for quadlet in "${CONTAINER_QUADLETS[@]}"; do
    ref=$(awk -F= '$1=="Image"{print $2; exit}' "$repo_quadlets/$quadlet")
    [ -n "$ref" ] || die "no Image= line in $quadlet"
    log "pulling $ref"
    if ! podman_pull "$ref"; then
      log "image pull failed: $ref" >&2
      case "$ref" in
        ghcr.io/markaltmann/*)
          log "hint: the GHCR package is private. Make it public (package settings) or run: podman login --authfile /etc/containers/auth.json ghcr.io -u <user> (PAT with read:packages)." >&2
          ;;
      esac
      exit 1
    fi
  done

  # Validate staged Caddy config with the pinned image BEFORE the wiki backup
  # guard, any backup, file change or restart: a config the image cannot parse
  # (e.g. WAF directives on an image without the module) must abort here.
  if caddy_config_changed; then
    caddy_validate_config || die "staged Caddy config failed validation with the pinned image; aborting before any file changes"
  fi

  # Wiki.js upgrades run irreversible schema migrations at startup. Dump and
  # verify the wiki database BEFORE any managed file change or restart.
  if wiki_units_changed; then
    wiki_backup_guard
  fi

  # Vikunja upgrades run irreversible schema migrations at startup too. Dump
  # and verify the vikunja database BEFORE any managed file change or restart.
  if vikunja_units_changed; then
    vikunja_backup_guard
  fi

  # 2. Backup current deployed files, then install the new ones.
  # mktemp keeps the dir unique: two runs starting in the same second must
  # never share a backup dir, or the later run's rollback could restore the
  # earlier run's (older) files.
  local backup_dir
  backup_dir=$(mktemp -d "$BACKUP_ROOT/pre-${deployed_rev:-initial}-XXXXXXXX")
  mkdir -p "$backup_dir/sites" "$backup_dir/systemd"

  local changed=() f src dest unit
  if ! cmp -s "$CLONE_DIR/Caddy/Caddyfile" "$ETC_CADDY_DIR/Caddyfile"; then
    install_managed "$CLONE_DIR/Caddy/Caddyfile" "$ETC_CADDY_DIR/Caddyfile" "$backup_dir/Caddyfile"
    changed+=(caddy.service)
    log "changed: $ETC_CADDY_DIR/Caddyfile"
  fi
  for f in "${SITES[@]}"; do
    dest="$ETC_CADDY_DIR/sites/$f"
    if ! cmp -s "$CLONE_DIR/Caddy/sites/$f" "$dest"; then
      install_managed "$CLONE_DIR/Caddy/sites/$f" "$dest" "$backup_dir/sites/$f"
      changed+=(caddy.service)
      log "changed: $dest"
    fi
  done
  for quadlet in "${CONTAINER_QUADLETS[@]}"; do
    dest="$ETC_SYSTEMD_DIR/$quadlet"
    if ! cmp -s "$repo_quadlets/$quadlet" "$dest"; then
      install_managed "$repo_quadlets/$quadlet" "$dest" "$backup_dir/systemd/$quadlet"
      unit="${quadlet%.container}.service"
      case " ${changed[*]} " in
        *" $unit "*) ;;
        *) changed+=("$unit") ;;
      esac
      log "changed: $dest"
    fi
  done

  if [ "${#changed[@]}" -eq 0 ]; then
    log "managed files unchanged; nothing to restart"
    printf '%s\n' "$target_rev" > "$REV_FILE"
    exit 0
  fi

  # Restart order: upstreams first, Caddy (the edge), then wg-portal last.
  # For Invidious, database -> companion -> app; Comet/Wiki/Vikunja, db -> app.
  # wg-portal fetches Pocket ID OIDC discovery through Caddy at startup.
  local ordered=()
  for unit in pocket-id.service searxng.service \
      invidious-db.service invidious-companion.service invidious.service \
      comet-db.service comet.service \
      wiki-db.service wiki.service \
      vikunja-db.service vikunja.service \
      caddy.service wg-portal.service; do
    case " ${changed[*]} " in
      *" $unit "*) ordered+=("$unit") ;;
    esac
  done
  log "restarting: ${ordered[*]}"

  local failed=0
  systemctl daemon-reload
  for unit in "${ordered[@]}"; do
    log "restarting $unit"
    if ! systemctl restart "$unit"; then
      log "$unit failed to restart" >&2
      failed=1
      break
    fi
  done

  # 3. Verify services and endpoints; roll back on failure.
  if [ "$failed" = 0 ]; then
    for unit in "${ordered[@]}"; do
      if ! wait_active "$unit"; then
        log "$unit did not become active" >&2
        failed=1
        break
      fi
    done
  fi
  if [ "$failed" = 0 ]; then
    local check
    for check in "${HEALTH_CHECKS[@]}"; do
      if ! wait_http $check; then
        failed=1
        break
      fi
    done
  fi

  if [ "$failed" = 1 ]; then
    log "verification failed; rolling back to previous files" >&2
    for unit in "${ordered[@]}"; do
      systemctl stop "$unit" 2>/dev/null || true
    done
    if ! restore_backup "$backup_dir"; then
      log "rollback warning: restore_backup returned non-zero" >&2
    fi
    if ! systemctl daemon-reload; then
      log "rollback warning: daemon-reload failed" >&2
    fi
    local rollback_failed=0
    for unit in "${ordered[@]}"; do
      # Units introduced by the failed deployment disappear after rollback.
      if ! unit_exists "$unit"; then
        log "rollback: $unit no longer exists; skipping"
        continue
      fi
      log "rollback: restarting $unit"
      if ! systemctl restart "$unit"; then
        log "rollback: failed to restart $unit" >&2
        rollback_failed=1
      fi
    done
    # The edge must never be left stopped because a rollback hiccuped.
    if unit_exists caddy.service && ! systemctl is-active --quiet caddy.service; then
      log "rollback: starting caddy.service"
      systemctl start caddy.service || {
        log "rollback: failed to start caddy.service" >&2
        rollback_failed=1
      }
    fi
    if [ "$rollback_failed" = 1 ]; then
      die "deployment of $target_rev failed and rollback was incomplete. Previous files were restored; manually verify/start the affected services and inspect: journalctl -u homelab-update.service -e."
    fi
    die "deployment of $target_rev failed and was rolled back (previous files restored). Inspect: journalctl -u homelab-update.service -e and the service status above."
  fi

  printf '%s\n' "$target_rev" > "$REV_FILE"
  log "deployed $target_rev successfully"

  # 4. Prune old backups (keep newest $KEEP_BACKUPS by mtime, not by name).
  (
    cd "$BACKUP_ROOT"
    ls -1dt */ 2>/dev/null | tail -n +$((KEEP_BACKUPS + 1)) | xargs -r rm -rf
  )
}

main "$@"
