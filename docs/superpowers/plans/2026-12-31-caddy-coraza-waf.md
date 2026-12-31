# Caddy Coraza WAF (OWASP CRS) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Embed OWASP Coraza with CRS 4.31.0 in the custom Caddy image and activate it in detection-only mode for all six deployed production sites, without introducing blocking or a separate WAF service.

**Architecture:** The custom Caddy binary gains the pinned `coraza-caddy/v2` module. A shared Caddyfile snippet configures embedded CRS in `DetectionOnly` mode, and each production site imports it after `crowdsec` in its existing `route`. The image/module work and the Caddy activation are deployed in two stages, with a new updater pre-validation guard preventing WAF configuration from reaching an image that lacks the module.

**Tech Stack:** Caddy 2.11.9, `coraza-caddy` v2.7.1 (embedded OWASP CRS 4.31.0), xcaddy, Podman quadlets, systemd, GitHub Actions, Bash integration tests, journald.

**Spec:** `docs/superpowers/specs/2026-12-29-caddy-coraza-waf-design.md`

## Global Constraints

- Coraza module pin exactly: `github.com/corazawaf/coraza-caddy/v2` v2.7.1 at commit `e2e89e83348d9e88cca84c34421e9e5bbaf962b2`.
- Refs keys exactly: `caddy-coraza-waf=v2.7.1` and `caddy-coraza-waf-commit=e2e89e83348d9e88cca84c34421e9e5bbaf962b2`.
- Production sites exactly: `auth.altmann.it`, `searx.altmann.it`, `yt.altmann.it`, `comet.altmann.it`, `vpn.altmann.it`, `wiki.altmann.it`. The `hello.conf` and `whoami.conf` examples are not deployed and are not modified.
- Route order exactly: `crowdsec`, then `import waf_detection`, then existing site matchers/upstream.
- CRS directives exactly: `Include @coraza.conf-recommended`, `Include @crs-setup.conf.example`, `Include @owasp_crs/*.conf`, `SecRuleEngine DetectionOnly`, `SecAuditEngine Off`.
- No blocking, no site-specific CRS exclusions, no CrowdSec decision integration, no separate WAF container, and no CRS volume/bind mount in this rollout.
- No secrets in Git or logs. Do not enable audit logging or upload retention.
- `deploy/homelab-update.sh` is not self-updating: after changing it, reinstall `/usr/local/bin/homelab-update.sh` on the host before relying on the new guard.
- The current local `feature/coraza-waf` branch has diverged from `origin/main` and contains unrelated commits. Start implementation from `origin/main`; cherry-pick only spec commits `3120ded` and `36b10b0`, or otherwise recreate the two spec-file commits on a clean branch. Do not merge the current branch as-is.
- Deployment order is mandatory: image/module stage first, wait for CI digest pin and host reconciliation, then activation stage.

## Review Focus

1. **Old Caddy image receives WAF configuration** — the updater must validate staged Caddy config with the newly pulled pinned image and abort before any file change/restart. Pinned by the updater preflight integration test in Task 2.
2. **Coraza runs before CrowdSec or is missing on a production site** — adapted config must show `crowdsec` before `waf` in every production route. Pinned by the Caddy config adaptation test in Task 3.
3. **The scheduled reference workflow drops or accidentally bumps the frozen Coraza refs** — `refs.txt` must retain `caddy-coraza-waf` and `caddy-coraza-waf-commit` unchanged while other refs update. Pinned by the build/reference contract test in Task 1.
4. **CRS logging crowds out CrowdSec's JSON access logs** — the host-managed journald rate-limit override must be present and Caddy logs must continue reaching CrowdSec. Pinned by operational verification in Task 6.
5. **Detection-only logging becomes a sensitive-data sink** — audit logging stays off and matched-data fragments on login/admin paths are reviewed before any enforcement change. Pinned by config assertions in Task 3 and the log-review procedure in Task 7.

---

### Task 1: Pin the Coraza module and protect its references

**Files:**
- Modify: `refs.txt`
- Modify: `Caddy/Dockerfile.caddy`
- Modify: `.github/workflows/docker-image.yml`
- Modify: `.github/workflows/trigger-image-build.yml`
- Create: `tests/test-caddy-coraza-build.sh`

**Interfaces:**
- Consumes: existing `refs.txt` parser and build-arg pattern; `resolve_ref()` in the reference workflow.
- Produces: a custom Caddy image containing Caddy module `http.handlers.waf`; refs keys `caddy-coraza-waf` and `caddy-coraza-waf-commit`; a frozen-reference behavior for the observation window. Task 3 uses the locally built test image tag `localhost/caddy-coraza:test`.

- [ ] **Step 1: Prepare a clean image-stage branch**

```bash
git fetch origin
git switch -c feature/coraza-waf-image origin/main
git cherry-pick 3120ded 36b10b0
git cherry-pick "$(git log feature/coraza-waf -1 --format=%H -- docs/superpowers/plans/2026-12-31-caddy-coraza-waf.md)"
```

Expected: `git status --short --branch` is clean; `git log --oneline origin/main..HEAD` contains the two spec commits and this plan commit. If those SHAs are unavailable, copy the approved spec and plan from the diverged branch into new commits instead.

- [ ] **Step 2: Write the failing reference/build contract test**

Create `tests/test-caddy-coraza-build.sh` as a plain-Bash test. It must fail before implementation and assert:

- `refs.txt` contains exactly `caddy-coraza-waf=v2.7.1` and `caddy-coraza-waf-commit=e2e89e83348d9e88cca84c34421e9e5bbaf962b2`.
- `Caddy/Dockerfile.caddy` declares `ARG CADDY_CORAZA_WAF_VERSION` and `ARG CADDY_CORAZA_WAF_COMMIT`.
- `Caddy/Dockerfile.caddy` builds with `--with github.com/corazawaf/coraza-caddy/v2@${CADDY_CORAZA_WAF_COMMIT}`.
- Dockerfile labels contain `org.opencontainers.image.component.caddy-coraza-waf` and `org.opencontainers.image.component.caddy-coraza-waf.commit`.
- `.github/workflows/docker-image.yml` passes both values as `CADDY_CORAZA_WAF_VERSION` and `CADDY_CORAZA_WAF_COMMIT` build args.
- `.github/workflows/trigger-image-build.yml` reads the current `caddy-coraza-waf*` values from `refs.txt` instead of resolving a new latest version, and writes both keys back when rewriting `refs.txt`.

- [ ] **Step 3: Run the test to verify it fails**

Run: `bash tests/test-caddy-coraza-build.sh`
Expected: FAIL with a missing Coraza refs key or missing Dockerfile/workflow assertion.

- [ ] **Step 4: Add the module and refs**

Add to `refs.txt`:

```text
caddy-coraza-waf=v2.7.1
caddy-coraza-waf-commit=e2e89e83348d9e88cca84c34421e9e5bbaf962b2
```

In `Caddy/Dockerfile.caddy`, add the two ARGs, extend `xcaddy build` with `--with github.com/corazawaf/coraza-caddy/v2@${CADDY_CORAZA_WAF_COMMIT}`, and add the two OCI component labels. Follow the existing CrowdSec bouncer pattern exactly.

In `.github/workflows/docker-image.yml`, pass:

```yaml
CADDY_CORAZA_WAF_VERSION=${{ env.caddy-coraza-waf }}
CADDY_CORAZA_WAF_COMMIT=${{ env.caddy-coraza-waf-commit }}
```

- [ ] **Step 5: Freeze Coraza in the scheduled reference workflow**

In `.github/workflows/trigger-image-build.yml`, do not call `resolve_ref()` for Coraza during this feature. Read the existing values from `refs.txt`, export them as workflow outputs, and include them when rewriting `refs.txt`. Add a comment:

```bash
# Hold Coraza refs constant during the detection-only observation window;
# replace this block with resolve_ref when enforcement work begins.
```

- [ ] **Step 6: Run the contract test and validate YAML**

Run:

```bash
bash tests/test-caddy-coraza-build.sh
python3 - <<'PY'
import yaml
for f in ['.github/workflows/docker-image.yml', '.github/workflows/trigger-image-build.yml']:
    yaml.safe_load(open(f))
    print('ok', f)
PY
```

Expected: both pass; YAML parser prints `ok` for both workflows.

- [ ] **Step 7: Build the test image and verify the module**

```bash
podman build \
  --build-arg VERSION=2.11.9 \
  --build-arg CADDY_VERSION=v2.11.9 \
  --build-arg CADDY_COMMIT=0d98caea58f794f88e709b1bef2880996a471bca \
  --build-arg BUILD_DATE=$(date -u +%Y-%m-%dT%H:%M:%SZ) \
  --build-arg GITHUB_SHA=local \
  --build-arg CADDY_CROWDSEC_BOUNCER_VERSION=v0.15.2 \
  --build-arg CADDY_CROWDSEC_BOUNCER_COMMIT=e9d2bdeb4832a356f431db0f8cd5fdae94ec544b \
  --build-arg CADDY_DNS_INWX_VERSION=v0.4.1 \
  --build-arg CADDY_DNS_INWX_COMMIT=0f77239a2ff4144dcbae5339535cfe4f539c3143 \
  --build-arg CADDY_CORAZA_WAF_VERSION=v2.7.1 \
  --build-arg CADDY_CORAZA_WAF_COMMIT=e2e89e83348d9e88cca84c34421e9e5bbaf962b2 \
  -t localhost/caddy-coraza:test \
  -f Caddy/Dockerfile.caddy .
podman run --rm --network=none localhost/caddy-coraza:test caddy list-modules | grep -Fx 'http.handlers.waf'
```

Expected: build succeeds; module list contains exactly `http.handlers.waf`.

- [ ] **Step 8: Commit**

```bash
git add refs.txt Caddy/Dockerfile.caddy .github/workflows/docker-image.yml .github/workflows/trigger-image-build.yml tests/test-caddy-coraza-build.sh
git commit -m "build(caddy): add pinned Coraza WAF module"
```

---

### Task 2: Add the updater preflight validation guard

**Files:**
- Modify: `deploy/homelab-update.sh`
- Create: `tests/test-homelab-update-caddy-validate.sh`

**Interfaces:**
- Consumes: `SITES`, `repo_quadlets`, `CLONE_DIR`, `ETC_CADDY_DIR`, and the pulled `caddy.container` image reference.
- Produces: functions `caddy_config_changed()` and `caddy_validate_config()`; updater behavior that validates staged Caddy config after image pulls and before backup/install/restart.

- [ ] **Step 1: Write the failing integration test**

Create `tests/test-homelab-update-caddy-validate.sh`, modeled on `tests/test-homelab-update-wiki-guard.sh`. Use temp Git fixtures and stub `podman`/`systemctl`/`curl`. The podman stub must log `run` arguments and support `CADDY_VALIDATE_MODE=ok|fail`.

Scenarios:

1. A production site file changes and validation succeeds: exactly one `podman run ... caddy validate` call occurs, the file is deployed, and `deployed-rev` advances.
2. A production site file changes and validation fails: the command fails, deployed Caddyfile/site files remain at revision 1, no `restart` call occurs, and `deployed-rev` remains revision 1.
3. Only a non-Caddy file changes: no validation call occurs.
4. The root `Caddyfile` changes: validation occurs before deployment.

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash tests/test-homelab-update-caddy-validate.sh`
Expected: FAIL because the updater does not yet call `caddy validate`.

- [ ] **Step 3: Implement the guard**

In `deploy/homelab-update.sh`, add:

```bash
caddy_config_changed() {
  cmp -s "$CLONE_DIR/Caddy/Caddyfile" "$ETC_CADDY_DIR/Caddyfile" || return 0
  local f
  for f in "${SITES[@]}"; do
    cmp -s "$CLONE_DIR/Caddy/sites/$f" "$ETC_CADDY_DIR/sites/$f" || return 0
  done
  return 1
}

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
  podman run "${args[@]}" "$image" caddy validate \
    --config /etc/caddy/Caddyfile --adapter caddyfile
}
```

Call it after all pinned images have been pulled and before the wiki backup guard or backup directory creation:

```bash
if caddy_config_changed; then
  caddy_validate_config || die "staged Caddy config failed validation with the pinned image; aborting before any file changes"
fi
```

- [ ] **Step 4: Run all updater tests**

```bash
bash tests/test-homelab-update-caddy-validate.sh
bash tests/test-homelab-update-wiki-guard.sh
```

Expected: both pass; the existing wiki guard output remains `all wiki backup guard scenarios passed`.

- [ ] **Step 5: Commit**

```bash
git add deploy/homelab-update.sh tests/test-homelab-update-caddy-validate.sh
git commit -m "feat(update): validate Caddy config before deployment"
```

---

### Task 3: Activate detection-only WAF in production routes

**Files:**
- Modify: `Caddy/Caddyfile`
- Modify: `Caddy/sites/auth.conf`
- Modify: `Caddy/sites/searxng.conf`
- Modify: `Caddy/sites/invidious.conf`
- Modify: `Caddy/sites/comet.conf`
- Modify: `Caddy/sites/vpn.conf`
- Modify: `Caddy/sites/wiki.conf`
- Create: `tests/test-caddy-coraza-config.sh`

**Interfaces:**
- Consumes: Task 1 test image `localhost/caddy-coraza:test` and the existing site route structure.
- Produces: Caddy snippet `(waf_detection)`; global `order coraza_waf first`; six production routes with `crowdsec` followed by `import waf_detection`.

- [ ] **Step 1: Write the failing config test**

Create `tests/test-caddy-coraza-config.sh`. It must:

- Run `caddy adapt` against the repo `Caddy/Caddyfile` and `Caddy/sites/` using `localhost/caddy-coraza:test`.
- Parse the JSON and assert each of the six production hostnames has a route subroute containing handler `crowdsec` before handler `waf`.
- Assert the WAF handler directives contain `SecRuleEngine DetectionOnly` and `SecAuditEngine Off`, and do not contain `SecRuleEngine On`.
- Fail before implementation because `waf` is absent.

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash tests/test-caddy-coraza-config.sh`
Expected: FAIL because the WAF snippet and imports do not exist.

- [ ] **Step 3: Add the shared WAF snippet**

In `Caddy/Caddyfile`, add `order coraza_waf first` inside the global settings block and define:

```caddyfile
(waf_detection) {
    coraza_waf {
        load_owasp_crs
        directives `
            Include @coraza.conf-recommended
            Include @crs-setup.conf.example
            Include @owasp_crs/*.conf
            SecRuleEngine DetectionOnly
            SecAuditEngine Off
        `
    }
}
```

- [ ] **Step 4: Import it into every production route**

In each of the six production fragments, change:

```caddyfile
route {
    crowdsec
```

to:

```caddyfile
route {
    crowdsec
    import waf_detection
```

Keep all existing matchers, `respond`, and `reverse_proxy` directives unchanged and after the import. Do not modify `hello.conf` or `whoami.conf`.

- [ ] **Step 5: Run the config test and Caddy validation**

```bash
bash tests/test-caddy-coraza-config.sh
podman run --rm --network=none \
  -v "$PWD/Caddy/Caddyfile:/etc/caddy/Caddyfile:ro,Z" \
  -v "$PWD/Caddy/sites:/etc/caddy/sites:ro,Z" \
  localhost/caddy-coraza:test \
  caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
```

Expected: both pass.

- [ ] **Step 6: Commit**

```bash
git add Caddy/Caddyfile Caddy/sites/auth.conf Caddy/sites/searxng.conf Caddy/sites/invidious.conf Caddy/sites/comet.conf Caddy/sites/vpn.conf Caddy/sites/wiki.conf tests/test-caddy-coraza-config.sh
git commit -m "feat(caddy): enable Coraza WAF in detection-only mode"
```

---

### Task 4: Add operational docs and the journald guard artifact

**Files:**
- Create: `deploy/caddy-journald-rate-limit.conf`
- Modify: `README.md`
- Modify: `AGENTS.md`
- Modify: `TODO.md`

**Interfaces:**
- Consumes: Tasks 1–3 behavior and the host-managed systemd override path.
- Produces: documented two-stage rollout, updater reinstall requirement, WAF detection-only configuration, journald guard, and review commands.

- [ ] **Step 1: Create the host-managed journald override**

Create `deploy/caddy-journald-rate-limit.conf`:

```ini
[Service]
# CRS can emit many rule-match lines per request. Do not let journald's
# per-service rate limit drop Caddy access logs that CrowdSec parses.
LogRateLimitIntervalSec=0
```

The file is a template for `/etc/systemd/system/caddy.service.d/30-coraza-log-rate.conf`; it is not copied by the updater.

- [ ] **Step 2: Update README**

Document:

- Custom Caddy image now includes Coraza and embedded CRS 4.31.0.
- `waf_detection` runs after `crowdsec` on all six production sites in detection-only mode.
- The two-stage deployment order and the updater preflight validation.
- Host-managed journald override and that the updater does not manage it.
- Log review commands and the rule that no site-specific exclusions are added without a legitimate request example and rule ID.
- Rollback: remove imports/snippet; the image module is inert when unconfigured.

- [ ] **Step 3: Update AGENTS and TODO**

`AGENTS.md`: add Coraza to the custom-image description, refs list, updater preflight behavior, WAF conventions, and the note that the updater script must be reinstalled after changes.

`TODO.md`: add completed image/preflight items when deployed, and open manual items for installing the journald override, reinstalling the updater, observing for seven days, reviewing rule IDs, and deciding on enforcement separately.

- [ ] **Step 4: Run repository validation**

```bash
bash tests/test-caddy-coraza-build.sh
bash tests/test-homelab-update-caddy-validate.sh
bash tests/test-caddy-coraza-config.sh
bash tests/test-homelab-update-wiki-guard.sh
python3 - <<'PY'
import glob, yaml
for f in glob.glob('.github/**/*.yml', recursive=True):
    yaml.safe_load(open(f))
    print('ok', f)
PY
git diff --check
```

Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add deploy/caddy-journald-rate-limit.conf README.md AGENTS.md TODO.md
git commit -m "docs: document Coraza WAF rollout"
```

---

### Task 5: Deploy the image and updater-guard stage

**Files:**
- No repository changes.
- Host state: `/usr/local/bin/homelab-update.sh`, deployed Caddy image.

**Interfaces:**
- Consumes: Task 1–2 branch and the published CI image digest.
- Produces: deployed Caddy image containing `http.handlers.waf`; updated host updater script. No WAF Caddyfile is active yet.

- [ ] **Step 1: Merge the image-stage PR**

Open a PR from the clean image-stage branch to `main`. It must contain only Tasks 1–2 and the spec commits. Merge after review.

- [ ] **Step 2: Wait for CI image publication**

Confirm `.github/workflows/docker-image.yml` succeeds and commits the new digest pin into `Caddy/quadlets/Containerfile` and `caddy.container`. Confirm `main` contains the new image reference.

- [ ] **Step 3: Reinstall the updater on the host**

```bash
sudo install -m 755 /opt/homelab/deploy/homelab-update.sh /usr/local/bin/homelab-update.sh
```

Expected: the host script contains `caddy_validate_config`.

- [ ] **Step 4: Reconcile and verify**

```bash
sudo systemctl start homelab-update.service
podman exec caddy caddy list-modules | grep -Fx 'http.handlers.waf'
systemctl is-active caddy
curl -sS -o /dev/null -w '%{http_code}\n' --resolve wiki.altmann.it:443:127.0.0.1 https://wiki.altmann.it/_ready
```

Expected: module exists, Caddy is active, Wiki.js readiness returns `200`. The deployed Caddyfile still has no `import waf_detection`.

---

### Task 6: Deploy activation and verify detection-only WAF

**Files:**
- No repository changes beyond Task 4.
- Host state: `/etc/systemd/system/caddy.service.d/30-coraza-log-rate.conf`, deployed Caddy config.

**Interfaces:**
- Consumes: Task 5 deployed image and Task 3–4 activation branch.
- Produces: WAF active in detection-only mode on all six production sites.

- [ ] **Step 1: Install the host journald override before activation**

```bash
sudo install -D -m 644 deploy/caddy-journald-rate-limit.conf \
  /etc/systemd/system/caddy.service.d/30-coraza-log-rate.conf
sudo systemctl daemon-reload
systemctl cat caddy | grep -F 'LogRateLimitIntervalSec=0'
```

Expected: the `grep` succeeds, showing the generated `caddy.service` loaded the drop-in.

- [ ] **Step 2: Merge the activation PR**

Open a PR from a clean branch based on `main` after Task 5, containing Task 3–4 changes. Merge after review.

- [ ] **Step 3: Let the updater deploy**

Wait for `homelab-update.service` or run it. Confirm the updater logs validation of the staged Caddy config and restarts only `caddy.service`.

- [ ] **Step 4: Verify route order on the host**

```bash
podman exec caddy caddy adapt --config /etc/caddy/Caddyfile --adapter caddyfile \
  | python3 -c 'import sys; s=sys.stdin.read(); assert s.count("\"waf\"") >= 6; assert "SecRuleEngine DetectionOnly" in s; assert "SecAuditEngine Off" in s'
```

Expected: succeeds. Also inspect at least one site's adapted route and confirm `crowdsec` precedes `waf`.

- [ ] **Step 5: Exercise normal and suspicious traffic**

From loopback, request each production health/root endpoint and confirm expected status. Then send one harmless CRS-triggering request, such as a query containing a classic SQL-injection marker, and confirm:

- The request is not blocked while `SecRuleEngine DetectionOnly` is active.
- Caddy journald contains a Coraza/CRS rule-match line.
- Existing JSON access logs still reach `cscli metrics`/CrowdSec acquisition.

- [ ] **Step 6: Record resource baseline**

Capture `podman stats --no-stream caddy`, `systemctl status caddy`, and a short `journalctl -u caddy.service` window. Compare against the pre-deployment baseline. Investigate sustained growth, OOM events, or health-check degradation before continuing the observation window.

---

### Task 7: Observe, review findings, and gate enforcement

**Files:**
- No production code changes in this task.
- Create a follow-up GitHub issue for any enforcement/exclusion work.

**Interfaces:**
- Consumes: active detection-only WAF and at least seven days of logs.
- Produces: reviewed rule findings and a separate decision on blocking mode.

- [ ] **Step 1: Review rule matches daily**

```bash
journalctl -u caddy.service -o cat --since -24h \
  | grep -E 'WAF rule|Coraza|\[id "[0-9]+"\]'
```

Group findings by hostname, rule ID, path, and method. Do not disable broad CRS categories from a single event.

- [ ] **Step 2: Review sensitive matches first**

Prioritize login, OIDC, admin, token, and POST paths. If matched-data fragments contain credentials or other sensitive values, record the exact rule/path and plan a narrow exclusion or logging mitigation before any enforcement change. Do not add a global request-body exclusion.

- [ ] **Step 3: Complete the observation gate**

After at least seven days of normal use, confirm:

- No unexplained service breakage.
- False-positive rule list is documented with legitimate request examples.
- Caddy resource usage is stable.
- CrowdSec still receives Caddy access logs.
- Coraza refs remained frozen during the window.

- [ ] **Step 4: Create the enforcement follow-up issue**

Open a separate GitHub issue proposing `SecRuleEngine On`, any narrow exclusions, and the rollout/rollback plan. Do not switch blocking mode in this feature. Link the issue from `TODO.md`.

---

## Self-review notes

- Spec coverage: image pinning, embedded CRS, route ordering, detection-only mode, updater guard, journald guard, frozen refs, log-risk acceptance, two-stage deployment, seven-day observation, and enforcement gate all map to Tasks 1–7.
- The only branch-specific hazard is the current diverged `feature/coraza-waf`; Task 1 Step 1 forces a clean image-stage branch from `origin/main`.
- No task enables blocking or adds site-specific exclusions; those are deliberately deferred to Task 7's follow-up issue.
