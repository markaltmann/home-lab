#!/usr/bin/env bash
# Integration test for deploy/homelab-update.sh wiki integration and the
# pre-upgrade pg_dump backup guard. Self-contained: temp fixtures + stub bins.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# Fresh fixture subtree for one scenario: bare remote, seed clone, host dirs,
# stub bins, calls.log. No state leaks between scenarios.
new_fixture() { # name
  SDIR="$T/$1"
  mkdir -p "$SDIR"
  git init -q --bare "$SDIR/remote.git"
  git -C "$SDIR/remote.git" symbolic-ref HEAD refs/heads/main
  git init -q -b main "$SDIR/seed"
  git -C "$SDIR/seed" config user.email test@example.invalid
  git -C "$SDIR/seed" config user.name test
  mkdir -p "$SDIR/seed/Caddy/sites" "$SDIR/seed/Caddy/quadlets"
  printf '{\n\tadmin off\n}\n' > "$SDIR/seed/Caddy/Caddyfile"
  local s
  for s in auth searxng invidious comet vpn wiki todo; do
    printf '# %s rev1\n' "$s" > "$SDIR/seed/Caddy/sites/$s.conf"
  done
  printf '[Network]\nNetworkName=caddynet\n' > "$SDIR/seed/Caddy/quadlets/caddynet.network"
  local n=0 q
  for q in caddy pocket-id searxng invidious-db invidious-companion invidious \
      comet-db comet wiki-db wiki vikunja-db vikunja wg-portal; do
    n=$((n + 1))
    printf '[Container]\nImage=stub:%s\n' "$n" > "$SDIR/seed/Caddy/quadlets/$q.container"
  done
  printf '[Container]\nImage=docker.io/library/postgres:18-alpine@sha256:comet-old\n' > "$SDIR/seed/Caddy/quadlets/comet-db.container"
  printf '[Container]\nImage=docker.io/library/postgres:18-alpine@sha256:wiki-old\n' > "$SDIR/seed/Caddy/quadlets/wiki-db.container"
  printf '[Container]\nImage=docker.io/library/postgres:17@sha256:invidious-old\n' > "$SDIR/seed/Caddy/quadlets/invidious-db.container"
  printf '[Container]\nImage=docker.io/library/postgres:18-alpine@sha256:vikunja-old\n' > "$SDIR/seed/Caddy/quadlets/vikunja-db.container"
  git -C "$SDIR/seed" add -A
  git -C "$SDIR/seed" commit -q -m rev1
  git -C "$SDIR/seed" remote add origin "$SDIR/remote.git"
  git -C "$SDIR/seed" push -q origin main
  REV1=$(git -C "$SDIR/seed" rev-parse HEAD)
  mkdir -p "$SDIR/bin"
  install_stubs
}

install_stubs() {
  cat > "$SDIR/bin/podman" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CALLS_LOG"
case "${1:-}" in
  pull) exit 0 ;;
  exec)
    case "${WIKI_MODE:-ok}" in
      ok) printf 'WIKIDUMPFAKE' ;;
      fail) exit 1 ;;
      empty) ;;
    esac
    exit 0 ;;
  *) exit 0 ;;
esac
EOF
  cat > "$SDIR/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CALLS_LOG"
case "${1:-}" in
  show) printf 'loaded\n'; exit 0 ;;
  *) exit 0 ;;
esac
EOF
  cat > "$SDIR/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CALLS_LOG"
case "$*" in
  *auth.altmann.it/healthz*) printf '204' ;;
  *yt.altmann.it/companion/youtubei/v1/player*) printf '401' ;;
  *) printf '200' ;;
esac
EOF
  chmod +x "$SDIR/bin/podman" "$SDIR/bin/systemctl" "$SDIR/bin/curl"
}

# Pre-deployed host state from rev1 (normal existing deployment).
predeploy() {
  mkdir -p "$SDIR/etc/caddy/sites" "$SDIR/etc/containers/systemd" "$SDIR/state"
  cp -a "$SDIR/seed/Caddy/sites/." "$SDIR/etc/caddy/sites/"
  cp -a "$SDIR/seed/Caddy/Caddyfile" "$SDIR/etc/caddy/Caddyfile"
  cp -a "$SDIR/seed/Caddy/quadlets/." "$SDIR/etc/containers/systemd/"
  printf '%s\n' "$REV1" > "$SDIR/state/deployed-rev"
}

# First-deployment host state: only the network quadlet exists.
predeploy_first() {
  mkdir -p "$SDIR/etc/caddy/sites" "$SDIR/etc/containers/systemd" "$SDIR/state"
  cp -a "$SDIR/seed/Caddy/quadlets/caddynet.network" "$SDIR/etc/containers/systemd/"
}

commit_push() {
  git -C "$SDIR/seed" add -A
  git -C "$SDIR/seed" commit -q -m "$1"
  git -C "$SDIR/seed" push -q origin main
  REV2=$(git -C "$SDIR/seed" rev-parse HEAD)
}

run_update() {
  env CALLS_LOG="$SDIR/calls.log" WIKI_MODE="${WIKI_MODE:-ok}" \
    CLONE_DIR="$SDIR/clone" STATE_DIR="$SDIR/state" \
    ETC_CADDY_DIR="$SDIR/etc/caddy" \
    ETC_SYSTEMD_DIR="$SDIR/etc/containers/systemd" \
    REPO_URL="$SDIR/remote.git" PATH="$SDIR/bin:$PATH" \
    bash "$REPO_ROOT/deploy/homelab-update.sh"
}

call_count() {
  [ -f "$SDIR/calls.log" ] || { printf '0\n'; return 0; }
  grep -c -- "$1" "$SDIR/calls.log" || true
}

assert_no_restarts() {
  if [ -f "$SDIR/calls.log" ] && grep -q '^restart' "$SDIR/calls.log"; then
    fail "$1: unexpected restart call: $(grep '^restart' "$SDIR/calls.log" | tr '\n' ' ')"
  fi
}

assert_no_dumps() {
  if find "$SDIR/state" -name 'wiki-*.dump*' -print -quit 2>/dev/null | grep -q .; then
    fail "$1: unexpected wiki dump file under $SDIR/state"
  fi
}

assert_rev1_quadlet() { # name (file in seed) dest
  local expected="$SDIR/rev1-expected"
  git -C "$SDIR/seed" show "$REV1:Caddy/quadlets/$1" > "$expected"
  cmp -s "$expected" "$2" || fail "$1 was modified despite guard abort"
}

# Scenario 1: wiki image changed -> guard runs, deploy proceeds.
new_fixture scenario1
predeploy
printf '\n# rev2 wiki-db change\n' >> "$SDIR/seed/Caddy/quadlets/wiki-db.container"
printf '\n# rev2 wiki change\n' >> "$SDIR/seed/Caddy/quadlets/wiki.container"
commit_push rev2
WIKI_MODE=ok
if ! out=$(run_update 2>&1); then
  fail "scenario 1: update failed unexpectedly: $out"
fi
[ "$(call_count pg_dump)" -eq 1 ] || fail "scenario 1: expected exactly 1 pg_dump call, got $(call_count pg_dump)"
dump_file=$(find "$SDIR/state/wiki-dumps" -maxdepth 1 -type f -name 'wiki-*.dump' -print -quit)
[ -n "$dump_file" ] && [ -s "$dump_file" ] || fail "scenario 1: expected non-empty wiki-*.dump"
cmp -s "$SDIR/seed/Caddy/quadlets/wiki.container" "$SDIR/etc/containers/systemd/wiki.container" \
  || fail "scenario 1: ETC wiki.container does not match rev2"
db_line=$(grep -n -m1 '^restart wiki-db\.service$' "$SDIR/calls.log" | cut -d: -f1 || true)
app_line=$(grep -n -m1 '^restart wiki\.service$' "$SDIR/calls.log" | cut -d: -f1 || true)
[ -n "$db_line" ] && [ -n "$app_line" ] && [ "$db_line" -lt "$app_line" ] \
  || fail "scenario 1: expected restart wiki-db.service before restart wiki.service"
[ "$(<"$SDIR/state/deployed-rev")" = "$REV2" ] || fail "scenario 1: deployed-rev not updated to rev2"
[ "$(stat -c %a "$SDIR/state/wiki-dumps")" = "700" ] || fail "scenario 1: wiki-dumps dir mode is not 700"
[ "$(stat -c %a "$dump_file")" = "600" ] || fail "scenario 1: dump file mode is not 600"

# Scenario 2: dump failure aborts before any managed file change/restart.
new_fixture scenario2
predeploy
printf '\n# rev2 wiki-db change\n' >> "$SDIR/seed/Caddy/quadlets/wiki-db.container"
printf '\n# rev2 wiki change\n' >> "$SDIR/seed/Caddy/quadlets/wiki.container"
commit_push rev2
WIKI_MODE=fail
if out=$(run_update 2>&1); then
  fail "scenario 2: update unexpectedly succeeded on pg_dump failure"
fi
[ "$(call_count pg_dump)" -eq 1 ] || fail "scenario 2: guard did not attempt pg_dump"
assert_rev1_quadlet wiki-db.container "$SDIR/etc/containers/systemd/wiki-db.container"
assert_rev1_quadlet wiki.container "$SDIR/etc/containers/systemd/wiki.container"
assert_no_restarts "scenario 2"
assert_no_dumps "scenario 2"

# Scenario 3: empty dump aborts before any managed file change/restart.
new_fixture scenario3
predeploy
printf '\n# rev2 wiki-db change\n' >> "$SDIR/seed/Caddy/quadlets/wiki-db.container"
printf '\n# rev2 wiki change\n' >> "$SDIR/seed/Caddy/quadlets/wiki.container"
commit_push rev2
WIKI_MODE=empty
if out=$(run_update 2>&1); then
  fail "scenario 3: update unexpectedly succeeded on empty pg_dump"
fi
[ "$(call_count pg_dump)" -eq 1 ] || fail "scenario 3: guard did not attempt pg_dump"
assert_rev1_quadlet wiki-db.container "$SDIR/etc/containers/systemd/wiki-db.container"
assert_rev1_quadlet wiki.container "$SDIR/etc/containers/systemd/wiki.container"
assert_no_restarts "scenario 3"
assert_no_dumps "scenario 3"

# Scenario 4: no wiki change -> no guard, deploy completes.
new_fixture scenario4
predeploy
printf '\n# rev2 searxng change\n' >> "$SDIR/seed/Caddy/sites/searxng.conf"
commit_push rev2
WIKI_MODE=ok
if ! out=$(run_update 2>&1); then
  fail "scenario 4: update failed unexpectedly: $out"
fi
[ "$(call_count pg_dump)" -eq 0 ] || fail "scenario 4: guard ran without a wiki unit change"
cmp -s "$SDIR/seed/Caddy/sites/searxng.conf" "$SDIR/etc/caddy/sites/searxng.conf" \
  || fail "scenario 4: searxng.conf was not deployed"
[ "$(<"$SDIR/state/deployed-rev")" = "$REV2" ] || fail "scenario 4: deployed-rev not updated to rev2"

# Scenario 5: first deployment skips guard but installs wiki quadlets.
new_fixture scenario5
predeploy_first
WIKI_MODE=ok
if ! out=$(run_update 2>&1); then
  fail "scenario 5: first deployment failed unexpectedly: $out"
fi
[ "$(call_count pg_dump)" -eq 0 ] || fail "scenario 5: guard ran on first deployment"
cmp -s "$SDIR/seed/Caddy/quadlets/wiki-db.container" "$SDIR/etc/containers/systemd/wiki-db.container" \
  || fail "scenario 5: wiki-db.container not installed"
cmp -s "$SDIR/seed/Caddy/quadlets/wiki.container" "$SDIR/etc/containers/systemd/wiki.container" \
  || fail "scenario 5: wiki.container not installed"
[ "$(<"$SDIR/state/deployed-rev")" = "$REV1" ] || fail "scenario 5: deployed-rev not recorded"

# Scenario 6: PostgreSQL major change aborts before pulls/files/restarts.
new_fixture scenario6
predeploy
sed -i 's/postgres:17@sha256:invidious-old/postgres:19@sha256:invidious-new/' \
  "$SDIR/seed/Caddy/quadlets/invidious-db.container"
commit_push rev2
WIKI_MODE=ok
if out=$(run_update 2>&1); then
  fail "scenario 6: update unexpectedly succeeded on PostgreSQL major change"
fi
printf '%s\n' "$out" | grep -q 'refusing PostgreSQL major' \
  || fail "scenario 6: missing PostgreSQL major guard message: $out"
assert_rev1_quadlet invidious-db.container "$SDIR/etc/containers/systemd/invidious-db.container"
assert_no_restarts "scenario 6"
assert_no_dumps "scenario 6"
[ ! -s "$SDIR/calls.log" ] || fail "scenario 6: ran podman/systemctl/curl before failing: $(cat "$SDIR/calls.log")"

# Scenario 7: same-major PostgreSQL digest update proceeds.
new_fixture scenario7
predeploy
sed -i 's/postgres:18-alpine@sha256:comet-old/postgres:18-alpine@sha256:comet-new/' \
  "$SDIR/seed/Caddy/quadlets/comet-db.container"
commit_push rev2
WIKI_MODE=ok
if ! out=$(run_update 2>&1); then
  fail "scenario 7: same-major update failed unexpectedly: $out"
fi
cmp -s "$SDIR/seed/Caddy/quadlets/comet-db.container" \
  "$SDIR/etc/containers/systemd/comet-db.container" \
  || fail "scenario 7: same-major comet-db.container was not deployed"
[ "$(<"$SDIR/state/deployed-rev")" = "$REV2" ] || fail "scenario 7: deployed-rev not updated to rev2"

echo "all updater wiki guard and PostgreSQL guard scenarios passed"
