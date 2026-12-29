# Caddy Coraza WAF (OWASP CRS) — Design Spec

**Date:** 2026-12-29
**Status:** Approved approach: Coraza embedded in the custom Caddy image, starting in detection-only mode.
**Feature ticket:** https://github.com/markaltmann/home-lab/issues/88

## Intent and why

Add a second, request-inspection layer in front of the deployed web services:
OWASP Coraza running as a Caddy module with the OWASP Core Rule Set (CRS).
CrowdSec remains the first layer for IP reputation, behavioural bans and Caddy
log-derived decisions. Coraza adds ModSecurity-compatible request/response
inspection that can catch payload-level attacks which do not yet create a
CrowdSec decision.

The first rollout is **detection-only**: CRS rules log what they would have
blocked, but no request is interrupted. This lets us measure false positives on
the real sites before enforcement.

## Goals

- Run Coraza inside the existing custom Caddy image; no extra edge proxy or
  WAF container.
- Use the CRS version embedded by `coraza-caddy`, so no CRS checkout, volume,
  bind mount or rule sync is needed.
- Inspect all requests handled by the deployed production Caddy sites:
  `auth.altmann.it`, `searx.altmann.it`, `yt.altmann.it`, `comet.altmann.it`,
  `vpn.altmann.it`, and `wiki.altmann.it`, including trusted/admin traffic.
- Keep the existing supply-chain pattern: module version and immutable commit
  are pinned in `refs.txt`, used by `Caddy/Dockerfile.caddy`, reported in image
  labels, refreshed by the scheduled reference workflow, and the built image is
  digest-pinned into `Caddy/quadlets/caddy.container` by CI.
- Preserve CrowdSec as the first middleware in each site route.
- Produce actionable Caddy/journald logs for rule tuning.

## Non-goals for this feature

- No automatic blocking in the initial deployment.
- No automatic conversion of Coraza findings into CrowdSec decisions or bans.
- No replacement of the existing Caddy trusted-network allowlists or per-service
  authentication/authorization.
- No separate Coraza/NGINX reverse proxy container.
- No site-specific CRS exclusions until observed logs justify them.

## Anti-goals / failure conditions

- A deployment that can apply WAF Caddyfile configuration to an old Caddy image
  that does not contain the `coraza_waf` module.
- Public service functionality breaking because CRS is enabled prematurely in
  blocking mode.
- WAF logs containing full request bodies or uploaded file contents in a way
  that creates a new sensitive-data sink.
- A CRS rule rollout that bypasses the existing GitOps updater or manually
  edited host files.

## Approaches considered

### A. Coraza Caddy module in the custom image — selected

Add `github.com/corazawaf/coraza-caddy/v2` to `xcaddy build`, configure it with
the embedded CRS, and import it from a shared Caddy snippet.

- Pros: one edge process; fits the existing custom-image, GitOps and digest-pin
  workflow; no new service or network hop; CRS is embedded in the binary.
- Cons: Caddy memory/CPU rises; CRS tuning becomes Caddy configuration; a bad
  blocking rule affects all sites.

### B. CrowdSec AppSec component

Enable the `appsec` handler in the existing Caddy CrowdSec bouncer and run
CrowdSec's AppSec service.

- Pros: detection and remediation remain inside CrowdSec; possible closer
  integration with CrowdSec alerts.
- Cons: new service and network boundary; body-forwarding limits; less directly
  Coraza-in-Caddy than requested.

### C. Separate Coraza proxy container

Put a standalone WAF container in front of or behind Caddy.

- Pros: isolates WAF failures from Caddy.
- Cons: extra service, TLS/network complexity, weaker fit with the repository
  rule that Caddy is the only public edge.

## Selected design

### Image and dependency pinning

`refs.txt` gains:

```text
caddy-coraza-waf=v2.7.1
caddy-coraza-waf-commit=e2e89e83348d9e88cca84c34421e9e5bbaf962b2
```

`Caddy/Dockerfile.caddy` gains matching `ARG` values, passes
`github.com/corazawaf/coraza-caddy/v2@<commit>` to `xcaddy build`, and adds
OCI labels for the module version and commit. `docker-image.yml` passes the new
build args. `trigger-image-build.yml` resolves the latest `coraza-caddy` tag and
peeled commit with the same `git ls-remote` pattern used for the other modules
and includes the two new keys when rewriting `refs.txt`.

Coraza v2.7.1 uses Caddy 2.11.9 and embeds OWASP CRS 4.31.0. The CRS version is
therefore not pinned separately in `refs.txt`; it is part of the pinned
`coraza-caddy` module version. The scheduled update workflow only updates the
module reference; a CRS-specific update is delivered by updating Coraza.

During the initial seven-day detection-only observation window, the two Coraza
references in `refs.txt` are held constant so the false-positive baseline is
measured against one CRS version. The scheduled reference workflow must
temporarily preserve the existing Coraza keys instead of bumping them; remove
that freeze after the observation window and the enforcement decision.

### Caddy configuration

Add a shared snippet in `Caddy/Caddyfile`:

```caddyfile
{
    order coraza_waf first
    # existing ACME/CrowdSec global settings...
}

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

Each deployed production site fragment adds `import waf_detection` inside its
existing `route`, immediately after `crowdsec`:

```caddyfile
route {
    crowdsec
    import waf_detection
    # existing site matchers/respond/reverse_proxy directives
}
```

Ordering intent:

1. TLS and routing remain Caddy's.
2. CrowdSec checks IP decisions first, so known-bad clients do not consume WAF
   work.
3. Coraza inspects every request that CrowdSec allows, including trusted/
   administrative traffic and requests that a site would subsequently reject
   with a local 403 matcher.
4. Existing site matchers and upstream proxying continue unchanged.

`SecRuleEngine DetectionOnly` means CRS matches are logged but not enforced.
`SecAuditEngine Off` avoids a second body-bearing audit log; Coraza's Caddy
error-callback logs and Caddy's existing journald logs are the review surface.

The smoke-test fragments `hello.conf` and `whoami.conf` are not deployed in
production and are not required to import the snippet.

### Deployment sequence and mechanical guard

This feature must be deployed in two main-branch stages to avoid the updater
applying Caddy configuration that the currently pinned image cannot parse:

1. **Module stage:** update `refs.txt`, `Caddy/Dockerfile.caddy`, image labels
   and both workflows; merge. Let `docker-image.yml` publish the new image and
   commit the digest pin into the quadlets. Wait for the updater to reconcile
   the new digest and verify Caddy is healthy and contains `coraza_waf`.
2. **Activation stage:** add the `(waf_detection)` snippet and imports to the
   production site fragments; merge. The updater pulls the already-pinned
   image, applies the Caddy config, restarts Caddy, runs its health checks and
   rolls back the files on failure.

The Caddy config and Dockerfile changes may live in one feature branch, but the
activation commit must not reach `main` before the image digest that includes
the module is deployed.

To make that rule mechanical, the GitOps updater must validate the staged
Caddy configuration against the newly pulled pinned Caddy image **before**
installing or backing up any managed file. When the updater detects a Caddy
config change, it runs the image's `caddy validate` against the staged
`Caddyfile` and `sites/` tree in a temporary container. Validation failure
aborts the deployment before any file change or Caddy restart. This prevents a
merge-order mistake from becoming a repeated install/fail/rollback loop every
30 minutes.

Before activation, install a host-managed journald rate-limit override for
`caddy.service`, for example
`/etc/systemd/system/caddy.service.d/30-coraza-log-rate.conf` with
`LogRateLimitIntervalSec=0`. CRS can emit many match lines per request, and
journald's default per-service rate limit could otherwise drop both WAF findings
and the JSON access logs that the host CrowdSec agent parses. This file is
host-managed like the WireGuard/CrowdSec host configuration and is not copied by
the updater. After activation, verify `cscli metrics`/acquisition still show the
Caddy journal source receiving access logs.

### Logging and tuning

Coraza logs rule matches through Caddy's logger to stdout/journald. Review with
the Caddy service logs, for example:

```sh
journalctl -u caddy.service -o cat --since -24h | grep -E '\[id "[0-9]+"\]'
journalctl -u caddy.service -o cat --since -7d | grep -E 'WAF rule|Coraza|\[id "[0-9]+"\]'
```

Tuning policy for the detection-only period:

- Do not disable a broad CRS category based on one event.
- Prefer narrow, host/path-specific exclusions backed by a legitimate request
  example.
- Record the rule ID, hostname, path, HTTP method and why the request was
  legitimate before changing rules.
- Keep CRS default parity where possible so later enforcement is predictable.

No automated alerting is required for this phase. The observation window is at
least seven days of normal use and includes normal editor/search/API usage.

## Verification

Build and configuration verification:

- `refs.txt` contains both Coraza keys and commit hashes.
- `docker-image.yml` passes the Coraza version/commit as build args.
- `trigger-image-build.yml` can discover and preserve the Coraza keys.
- The custom image contains the `coraza_waf` Caddy module.
- The production Caddyfile adapts and validates with the new image.
- `caddy list-modules` includes Coraza/WAF.
- Every deployed production site's adapted route contains the WAF handler after
  the CrowdSec handler.

Runtime verification after activation:

- The host-managed journald rate-limit override is present and Caddy logs are
  not being dropped during normal search/editor traffic.
- All existing updater health checks pass.
- Normal GET requests return the expected status on each production site.
- A deliberately suspicious, harmless request is logged by Coraza but is not
  blocked while `SecRuleEngine` is `DetectionOnly`.
- Caddy memory/CPU are compared before and after activation; no sustained
  degradation or OOM event.
- Wiki page editing and asset upload, SearXNG search, Invidious playback/APIs,
  Comet APIs, Pocket ID sign-in/OIDC and wg-portal all work from both a public
  client and a trusted client.
- GitOps state remains reconciled: deployed `Caddyfile`/site fragments and
  image digest match `main`, and `deployed-rev` matches the deployed revision.

## Rollback

Rollback is configuration-only:

- Remove or comment the `import waf_detection` lines, or restore the previous
  Caddyfile/site fragments.
- Restart Caddy through the updater. The image with the Coraza module may
  remain installed; it is inert when unconfigured.
- If the module stage itself causes trouble, restore the previous
  `caddy.container` digest, restart Caddy, and then restore the previous
  Caddyfile if it was already activated.

No persistent WAF state or database migration is introduced.

## Risks and mitigations

- **False positives before enforcement:** detection-only first; at least seven
  days of observation; narrow, evidence-backed exclusions only.
- **Memory/CPU on a small host:** compare Caddy resource usage before/after and
  watch for OOMs. The host has four CPUs and about 4.4 GiB available at design
  time; Caddy is currently low-usage, but WAF body inspection will increase
  both.
- **Config/image skew:** enforce the two-stage deployment sequence above.
- **Sensitive request bodies:** do not enable CRS audit logging or upload
  retention. Coraza's normal rule-match log may include truncated matched-data
  fragments, including fragments of POST fields on login/admin paths. This risk
  is accepted for the detection-only window; no broad body-inspection exclusion
  is added preemptively. Review login/admin paths first during tuning, and if a
  fragment is sensitive, tune that specific rule/path rather than turning off
  request-body inspection globally.
- **Streaming endpoints:** CRS response-body inspection is limited to configured
  text MIME types by the recommended config; verify Invidious/Companion video
  routes still stream and watch latency. If necessary, tune response inspection
  later rather than in the initial rollout.
- **Module/Caddy version drift:** the scheduled workflow updates and pins the
  module commit; the image remains digest-pinned.
