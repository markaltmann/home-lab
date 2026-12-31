#!/usr/bin/env bash
# Contract test for the pinned Coraza WAF module: refs.txt pins, Dockerfile
# ARGs/xcaddy build/OCI labels, build-workflow build args, and frozen Coraza
# refs in the scheduled reference workflow (other refs keep updating).
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$REPO_ROOT"

REFS=refs.txt
DOCKERFILE=Caddy/Dockerfile.caddy
BUILD_WF=.github/workflows/docker-image.yml
TRIGGER_WF=.github/workflows/trigger-image-build.yml

WAF_VERSION=v2.7.1
WAF_COMMIT=e2e89e83348d9e88cca84c34421e9e5bbaf962b2

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

for f in "$REFS" "$DOCKERFILE" "$BUILD_WF" "$TRIGGER_WF"; do
  [ -f "$f" ] || fail "missing file: $f"
done

# refs.txt pins: exactly one line each, exact values.
grep -qxF "caddy-coraza-waf=${WAF_VERSION}" "$REFS" \
  || fail "refs.txt missing line caddy-coraza-waf=${WAF_VERSION}"
[ "$(grep -c '^caddy-coraza-waf=' "$REFS")" -eq 1 ] \
  || fail "refs.txt must contain caddy-coraza-waf exactly once"
grep -qxF "caddy-coraza-waf-commit=${WAF_COMMIT}" "$REFS" \
  || fail "refs.txt missing line caddy-coraza-waf-commit=${WAF_COMMIT}"
[ "$(grep -c '^caddy-coraza-waf-commit=' "$REFS")" -eq 1 ] \
  || fail "refs.txt must contain caddy-coraza-waf-commit exactly once"

# Dockerfile: ARGs, pinned --with build, OCI component labels.
grep -q '^ARG CADDY_CORAZA_WAF_VERSION' "$DOCKERFILE" \
  || fail "Dockerfile missing ARG CADDY_CORAZA_WAF_VERSION"
grep -q '^ARG CADDY_CORAZA_WAF_COMMIT' "$DOCKERFILE" \
  || fail "Dockerfile missing ARG CADDY_CORAZA_WAF_COMMIT"
grep -qF -e '--with github.com/corazawaf/coraza-caddy/v2@${CADDY_CORAZA_WAF_COMMIT}' "$DOCKERFILE" \
  || fail "Dockerfile xcaddy build missing --with github.com/corazawaf/coraza-caddy/v2@<commit arg>"
grep -qxF 'LABEL org.opencontainers.image.component.caddy-coraza-waf="${CADDY_CORAZA_WAF_VERSION}"' "$DOCKERFILE" \
  || fail "Dockerfile missing component.caddy-coraza-waf label"
grep -qxF 'LABEL org.opencontainers.image.component.caddy-coraza-waf.commit="${CADDY_CORAZA_WAF_COMMIT}"' "$DOCKERFILE" \
  || fail "Dockerfile missing component.caddy-coraza-waf.commit label"

# The kaptinlin/jsonschema replace reconciles the coraza/crowdsec dependency
# conflict (coraza needs the v0.4.6 API; the bouncer's crowdsec graph requires
# v0.7.7); without it the image build fails. Re-check when pins change.
grep -qF -e '--replace github.com/kaptinlin/jsonschema=github.com/kaptinlin/jsonschema@v0.4.6' "$DOCKERFILE" \
  || fail "Dockerfile missing kaptinlin/jsonschema replace pin"

# Build workflow passes both values as build args from refs.txt env.
grep -qF -e 'CADDY_CORAZA_WAF_VERSION=${{ env.caddy-coraza-waf }}' "$BUILD_WF" \
  || fail "docker-image.yml missing CADDY_CORAZA_WAF_VERSION build arg"
grep -qF -e 'CADDY_CORAZA_WAF_COMMIT=${{ env.caddy-coraza-waf-commit }}' "$BUILD_WF" \
  || fail "docker-image.yml missing CADDY_CORAZA_WAF_COMMIT build arg"

# The scheduled workflow must not resolve a fresh Coraza version.
if grep -Eq 'resolve_ref[[:space:]]+"[^"]*corazawaf' "$TRIGGER_WF"; then
  fail "trigger workflow must not resolve_ref corazawaf/coraza-caddy during the observation window"
fi

# Behaviour: run the trigger workflow's two refs steps against a fixture
# refs.txt with a stubbed git ls-remote. The frozen Coraza keys must survive
# the rewrite while the other refs pick up the (stubbed) new upstream values.
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/bin"
cat > "$T/bin/git" <<'EOF'
#!/usr/bin/env bash
# Stub: every ls-remote resolves to the same fixed "new" tag/sha.
if [ "${1:-}" = "ls-remote" ]; then
  printf 'aaa111\trefs/tags/v9.9.9\n'
  printf 'bbb222\trefs/tags/v9.9.9^{}\n'
  exit 0
fi
exec /usr/bin/git "$@"
EOF
chmod +x "$T/bin/git"

cat > "$T/refs.txt" <<EOF
# References for build (tags and immutable commit hashes).
caddy=v1.0.0
caddy-commit=old1
caddy-crowdsec-bouncer=v1.0.0
caddy-crowdsec-bouncer-commit=old2
caddy-dns-inwx=v1.0.0
caddy-dns-inwx-commit=old3
caddy-coraza-waf=${WAF_VERSION}
caddy-coraza-waf-commit=${WAF_COMMIT}
EOF

# Extract a step's run: block from the workflow YAML by step name.
extract_step() { # file, step name
  awk -v name="$2" '
    { t = $0; sub(/^ +/, "", t) }
    t == ("- name: " name) { instep = 1; inrun = 0; next }
    instep && /^      - / { exit }
    instep && !inrun && t == "run: |" { inrun = 1; next }
    inrun { sub(/^          /, ""); print }
  ' "$1"
}

get_script=$(extract_step "$TRIGGER_WF" "Get latest upstream versions and commit hashes")
update_script=$(extract_step "$TRIGGER_WF" "Update refs.txt")
[ -n "$get_script" ] || fail "could not extract 'Get latest upstream versions and commit hashes' step"
[ -n "$update_script" ] || fail "could not extract 'Update refs.txt' step"

# Execute both steps in one shell; a fake GITHUB_OUTPUT file bridges the
# steps the way ${{ steps.refs.outputs.* }} does in Actions.
{
  echo 'set -euo pipefail'
  echo 'step_output() { grep -m1 "^$1=" "$GITHUB_OUTPUT" | cut -d= -f2-; }'
  printf '%s\n' "$get_script"
  printf '%s\n' "$update_script" \
    | sed -E 's/\$\{\{[[:space:]]*steps\.refs\.outputs\.([A-Za-z0-9_-]+)[[:space:]]*\}\}/$(step_output \1)/g'
} > "$T/run.sh"

export GITHUB_OUTPUT="$T/gh_output"
: > "$GITHUB_OUTPUT"
( cd "$T" && PATH="$T/bin:$PATH" bash run.sh )

# Frozen Coraza refs must be unchanged by the rewrite.
grep -qxF "caddy-coraza-waf=${WAF_VERSION}" "$T/refs.txt" \
  || fail "rewrite dropped the frozen caddy-coraza-waf ref"
grep -qxF "caddy-coraza-waf-commit=${WAF_COMMIT}" "$T/refs.txt" \
  || fail "rewrite dropped the frozen caddy-coraza-waf-commit ref"
[ "$(grep -c '^caddy-coraza-waf=' "$T/refs.txt")" -eq 1 ] \
  || fail "rewrite must contain caddy-coraza-waf exactly once"
[ "$(grep -c '^caddy-coraza-waf-commit=' "$T/refs.txt")" -eq 1 ] \
  || fail "rewrite must contain caddy-coraza-waf-commit exactly once"

# The other refs must still be updated from upstream resolution.
grep -qxF 'caddy=v9.9.9' "$T/refs.txt" || fail "rewrite did not update caddy ref"
grep -qxF 'caddy-commit=bbb222' "$T/refs.txt" || fail "rewrite did not update caddy-commit"
grep -qxF 'caddy-crowdsec-bouncer=v9.9.9' "$T/refs.txt" \
  || fail "rewrite did not update caddy-crowdsec-bouncer ref"
grep -qxF 'caddy-crowdsec-bouncer-commit=bbb222' "$T/refs.txt" \
  || fail "rewrite did not update caddy-crowdsec-bouncer-commit"
grep -qxF 'caddy-dns-inwx=v9.9.9' "$T/refs.txt" || fail "rewrite did not update caddy-dns-inwx ref"
grep -qxF 'caddy-dns-inwx-commit=bbb222' "$T/refs.txt" \
  || fail "rewrite did not update caddy-dns-inwx-commit"

echo "all coraza build contract checks passed"
