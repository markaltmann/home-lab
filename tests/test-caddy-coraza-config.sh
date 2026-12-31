#!/usr/bin/env bash
# Config contract test for the detection-only Coraza WAF activation.
#
# Adapts the repo Caddyfile + sites/ with the Task 1 test image
# (localhost/caddy-coraza:test, which embeds http.handlers.waf) and asserts:
#   1. every one of the six production hostnames has a route subroute whose
#      handler chain runs `crowdsec` BEFORE `waf` (Coraza must not shadow the
#      CrowdSec bouncer, and must be present on every production site);
#   2. the `waf` handler directives embed the exact CRS configuration:
#      the three Include lines, `SecRuleEngine DetectionOnly`,
#      `SecAuditEngine Off`, and never `SecRuleEngine On` (no blocking).
#
# Fails before the WAF snippet/imports exist because no `waf` handler is
# produced by `caddy adapt`.
#
# NOTE: the custom image ENTRYPOINT is already /usr/bin/caddy, so podman args
# append to it — never pass a literal "caddy" command after the image.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$REPO_ROOT"

IMAGE=localhost/caddy-coraza:test

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

command -v podman >/dev/null 2>&1 || fail "podman not found"
podman image exists "$IMAGE" || fail "test image $IMAGE not found (build it first — Task 1)"
command -v python3 >/dev/null 2>&1 || fail "python3 not found"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# Dummy env file for the {$VAR} placeholders the Caddyfile/sites require.
# adapt/validate only parse the config; they never contact INWX or CrowdSec.
cat > "$T/test.env" <<'EOF'
INWX_USERNAME=dummy
INWX_PASSWORD=dummy
INWX_SHARED_SECRET=dummy
CROWDSEC_API_URL=http://localhost:8080
CROWDSEC_API_KEY=dummy
EOF

# Adapt the repo config with the WAF-capable image.
if ! podman run --rm --network=none \
    -v "$REPO_ROOT/Caddy/Caddyfile:/etc/caddy/Caddyfile:ro,Z" \
    -v "$REPO_ROOT/Caddy/sites:/etc/caddy/sites:ro,Z" \
    --env-file "$T/test.env" \
    "$IMAGE" \
    adapt --config /etc/caddy/Caddyfile --adapter caddyfile \
    > "$T/adapted.json" 2> "$T/adapt.err"; then
  fail "caddy adapt failed with $IMAGE:"$'\n'"$(cat "$T/adapt.err")"
fi

python3 - "$T/adapted.json" <<'PYEOF'
import json
import re
import sys

path = sys.argv[1]
try:
    with open(path) as fh:
        data = json.load(fh)
except Exception as exc:  # noqa: BLE001
    print("FAIL: could not parse adapted JSON: %s" % exc, file=sys.stderr)
    sys.exit(1)

PROD_HOSTS = [
    "auth.altmann.it",
    "searx.altmann.it",
    "yt.altmann.it",
    "comet.altmann.it",
    "vpn.altmann.it",
    "wiki.altmann.it",
    "todo.altmann.it",
]

REQUIRED_INCLUDES = [
    "Include @coraza.conf-recommended",
    "Include @crs-setup.conf.example",
    "Include @owasp_crs/*.conf",
]

def fail(msg):
    print("FAIL: " + msg, file=sys.stderr)
    sys.exit(1)

def collect_handle_lists(node, out):
    """Collect every handler chain (the list under each 'handle' key)."""
    if isinstance(node, dict):
        for key, val in node.items():
            if key == "handle" and isinstance(val, list):
                out.append(val)
            collect_handle_lists(val, out)
    elif isinstance(node, list):
        for item in node:
            collect_handle_lists(item, out)

def collect_waf_handlers(node, out):
    if isinstance(node, dict):
        if node.get("handler") == "waf":
            out.append(node)
        for val in node.values():
            collect_waf_handlers(val, out)
    elif isinstance(node, list):
        for item in node:
            collect_waf_handlers(item, out)

servers = data.get("apps", {}).get("http", {}).get("servers", {})
if not servers:
    fail("adapted config has no http servers")

# 1. Each production host must run crowdsec before waf in one handler chain.
for host in PROD_HOSTS:
    matched = False
    for srv in servers.values():
        for route in srv.get("routes", []):
            hosts = set()
            for matcher in route.get("match", []):
                for h in matcher.get("host", []):
                    hosts.add(h)
            if host not in hosts:
                continue
            chains = []
            collect_handle_lists(route.get("handle", []), chains)
            for chain in chains:
                names = [h.get("handler") for h in chain if isinstance(h, dict)]
                if "crowdsec" in names and "waf" in names:
                    if names.index("crowdsec") < names.index("waf"):
                        matched = True
                        break
            if matched:
                break
        if matched:
            break
    if not matched:
        fail("no route subroute with 'crowdsec' before 'waf' for host " + host)

# 2. The waf handler(s) carry the exact detection-only CRS configuration.
wafs = []
collect_waf_handlers(data, wafs)
if not wafs:
    fail("no 'waf' handler found in the adapted config")
for waf in wafs:
    directives = waf.get("directives", "")
    for inc in REQUIRED_INCLUDES:
        if inc not in directives:
            fail("waf directives missing %r: %r" % (inc, directives))
    if "SecRuleEngine DetectionOnly" not in directives:
        fail("waf directives missing 'SecRuleEngine DetectionOnly': %r" % directives)
    if "SecAuditEngine Off" not in directives:
        fail("waf directives missing 'SecAuditEngine Off': %r" % directives)
    if re.search(r"SecRuleEngine\s+On\b", directives):
        fail("waf directives enable blocking ('SecRuleEngine On'): %r" % directives)

print("OK: coraza WAF config contract satisfied "
      "(%d production hosts crowdsec->waf, %d waf handler(s) detection-only)"
      % (len(PROD_HOSTS), len(wafs)))
PYEOF

echo "all coraza config checks passed"
