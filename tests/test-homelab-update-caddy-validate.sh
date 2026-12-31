#!/usr/bin/env bash
# Integration test for the deploy/homelab-update.sh Caddy config preflight
# guard: staged Caddyfile/sites must be validated with the freshly pulled
# pinned caddy image BEFORE any backup, file change or restart. Self-contained:
# temp fixtures + stub bins, modeled on test-homelab-update-wiki-guard.sh.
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
  run)
    # Validation container: exit per CADDY_VALIDATE_MODE.
    case "${CADDY_VALIDATE_MODE:-ok}" in
      ok) exit 0 ;;
      fail) exit 1 ;;
    esac ;;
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

commit_push() {
  git -C "$SDIR/seed" add -A
  git -C "$SDIR/seed" commit -q -m "$1"
  git -C "$SDIR/seed" push -q origin main
  REV2=$(git -C "$SDIR/seed" rev-parse HEAD)
}

run_update() {
  env CALLS_LOG="$SDIR/calls.log" \
    CADDY_VALIDATE_MODE="${CADDY_VALIDATE_MODE:-ok}" WIKI_MODE=ok \
    CLONE_DIR="$SDIR/clone" STATE_DIR="$SDIR/state" \
    ETC_CADDY_DIR="$SDIR/etc/caddy" \
    ETC_SYSTEMD_DIR="$SDIR/etc/containers/systemd" \
    REPO_URL="$SDIR/remote.git" PATH="$SDIR/bin:$PATH" \
    bash "$REPO_ROOT/deploy/homelab-update.sh"
}

# Counted podman validation calls ("run ... validate --config ...").
count_validate() {
  [ -f "$SDIR/calls.log" ] || { printf '0\n'; return 0; }
  grep -c '^run .* validate --config' "$SDIR/calls.log" || true
}

assert_no_restarts() {
  if [ -f "$SDIR/calls.log" ] && grep -q '^restart' "$SDIR/calls.log"; then
    fail "$1: unexpected restart call: $(grep '^restart' "$SDIR/calls.log" | tr '\n' ' ')"
  fi
}

assert_no_backups() {
  if find "$SDIR/state/backup" -maxdepth 1 -name 'pre-*' -print -quit 2>/dev/null | grep -q .; then
    fail "$1: unexpected backup dir under $SDIR/state/backup"
  fi
}

assert_rev1_file() { # repo-relative path, deployed dest
  local expected="$SDIR/rev1-expected"
  git -C "$SDIR/seed" show "$REV1:$1" > "$expected"
  cmp -s "$expected" "$2" || fail "$1 was modified despite guard abort"
}

# Scenario 1: site file changes, validation succeeds -> exactly one
# "podman run ... caddy validate" with the pinned caddy image, file deployed,
# deployed-rev advances.
new_fixture scenario1
predeploy
printf '\n# rev2 auth change\n' >> "$SDIR/seed/Caddy/sites/auth.conf"
commit_push rev2
CADDY_VALIDATE_MODE=ok
if ! out=$(run_update 2>&1); then
  fail "scenario 1: update failed unexpectedly: $out"
fi
[ "$(count_validate)" -eq 1 ] || fail "scenario 1: expected exactly 1 caddy validate call, got $(count_validate)"
# Pin the corrected shape: the image ENTRYPOINT is already /usr/bin/caddy, so
# a literal "caddy" command arg would yield "/usr/bin/caddy caddy validate".
grep -q '^run .* stub:1 validate --config' "$SDIR/calls.log" \
  || fail "scenario 1: validation did not use the pinned caddy image ref from caddy.container"
if grep -q ' caddy validate' "$SDIR/calls.log"; then
  fail "scenario 1: validate call contains a literal 'caddy' command (image ENTRYPOINT is already caddy)"
fi
cmp -s "$SDIR/seed/Caddy/sites/auth.conf" "$SDIR/etc/caddy/sites/auth.conf" \
  || fail "scenario 1: auth.conf was not deployed"
[ "$(<"$SDIR/state/deployed-rev")" = "$REV2" ] || fail "scenario 1: deployed-rev not updated to rev2"

# Scenario 2: site file changes, validation fails -> command fails, deployed
# Caddyfile/site files stay at rev1, no restart, no backup dir, deployed-rev
# stays rev1.
new_fixture scenario2
predeploy
printf '\n# rev2 auth change\n' >> "$SDIR/seed/Caddy/sites/auth.conf"
commit_push rev2
CADDY_VALIDATE_MODE=fail
if out=$(run_update 2>&1); then
  fail "scenario 2: update unexpectedly succeeded on validation failure"
fi
[ "$(count_validate)" -eq 1 ] || fail "scenario 2: guard did not attempt validation"
assert_rev1_file Caddy/Caddyfile "$SDIR/etc/caddy/Caddyfile"
s=""
for s in auth searxng invidious comet vpn wiki todo; do
  assert_rev1_file "Caddy/sites/$s.conf" "$SDIR/etc/caddy/sites/$s.conf"
done
assert_no_restarts "scenario 2"
assert_no_backups "scenario 2"
[ "$(<"$SDIR/state/deployed-rev")" = "$REV1" ] || fail "scenario 2: deployed-rev changed despite abort"

# Scenario 3: only a non-Caddy file changes -> no validation call, deploy ok.
new_fixture scenario3
predeploy
printf '\n# rev2 searxng quadlet change\n' >> "$SDIR/seed/Caddy/quadlets/searxng.container"
commit_push rev2
CADDY_VALIDATE_MODE=ok
if ! out=$(run_update 2>&1); then
  fail "scenario 3: update failed unexpectedly: $out"
fi
[ "$(count_validate)" -eq 0 ] || fail "scenario 3: validation ran without a Caddy config change"
cmp -s "$SDIR/seed/Caddy/quadlets/searxng.container" "$SDIR/etc/containers/systemd/searxng.container" \
  || fail "scenario 3: searxng.container was not deployed"
[ "$(<"$SDIR/state/deployed-rev")" = "$REV2" ] || fail "scenario 3: deployed-rev not updated to rev2"

# Scenario 4: the root Caddyfile changes -> validation occurs before deployment.
new_fixture scenario4
predeploy
printf '\n# rev2 Caddyfile change\n' >> "$SDIR/seed/Caddy/Caddyfile"
commit_push rev2
CADDY_VALIDATE_MODE=ok
if ! out=$(run_update 2>&1); then
  fail "scenario 4: update failed unexpectedly: $out"
fi
[ "$(count_validate)" -eq 1 ] || fail "scenario 4: expected exactly 1 caddy validate call, got $(count_validate)"
validate_line=$(printf '%s\n' "$out" | grep -n -m1 'validating staged Caddy config' | cut -d: -f1 || true)
changed_line=$(printf '%s\n' "$out" | grep -n -m1 'changed:' | cut -d: -f1 || true)
{ [ -n "$validate_line" ] && [ -n "$changed_line" ] && [ "$validate_line" -lt "$changed_line" ]; } \
  || fail "scenario 4: validation did not run before deployment (validate=$validate_line changed=$changed_line)"
cmp -s "$SDIR/seed/Caddy/Caddyfile" "$SDIR/etc/caddy/Caddyfile" \
  || fail "scenario 4: Caddyfile was not deployed"
[ "$(<"$SDIR/state/deployed-rev")" = "$REV2" ] || fail "scenario 4: deployed-rev not updated to rev2"

echo "all caddy validate guard scenarios passed"
