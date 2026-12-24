#!/usr/bin/env python3
"""Keep Podman quadlet image references in sync with the Dependabot manifest.

Dependabot's Docker ecosystem only scans files whose names contain
"Dockerfile" or "Containerfile"; it does not scan Podman's *.container files.
Caddy/quadlets/Containerfile is therefore the Dependabot-visible source of
truth. This script copies each `FROM` reference from that manifest into the
matching quadlet's `Image=` line.

Usage:
    python3 scripts/quadlet-images.py            # sync all quadlets
    python3 scripts/quadlet-images.py --check    # fail if drift exists
    python3 scripts/quadlet-images.py set <quadlet> <image-ref>
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
QUADLET_DIR = ROOT / "Caddy" / "quadlets"
MANIFEST = QUADLET_DIR / "Containerfile"

MARKER_RE = re.compile(r"^#\s*quadlet:\s*(\S+\.container)\s*$")
FROM_RE = re.compile(r"^FROM\s+(\S+)(?:\s+AS\s+\S+)?\s*$", re.IGNORECASE)
IMAGE_RE = re.compile(r"^Image=(.+)$")


def fail(message: str) -> "NoReturn":
    print(f"error: {message}", file=sys.stderr)
    raise SystemExit(2)


def parse_manifest() -> dict[str, str]:
    if not MANIFEST.is_file():
        fail(f"missing Dependabot manifest {MANIFEST.relative_to(ROOT)}")

    entries: dict[str, str] = {}
    pending: str | None = None

    for lineno, raw in enumerate(MANIFEST.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        marker = MARKER_RE.match(line)
        if marker:
            if pending is not None:
                fail(
                    f"{MANIFEST.relative_to(ROOT)}:{lineno}: "
                    f"previous '# quadlet: {pending}' marker has no FROM line"
                )
            pending = marker.group(1)
            continue

        if not line or line.startswith("#"):
            continue

        if line.upper().startswith("FROM "):
            from_match = FROM_RE.match(line)
            if not from_match:
                fail(f"{MANIFEST.relative_to(ROOT)}:{lineno}: invalid FROM line: {line}")
            if pending is None:
                fail(
                    f"{MANIFEST.relative_to(ROOT)}:{lineno}: "
                    "FROM line must be preceded by a '# quadlet: <name>.container' comment"
                )
            if pending in entries:
                fail(f"{MANIFEST.relative_to(ROOT)}:{lineno}: duplicate entry for {pending}")
            entries[pending] = from_match.group(1)
            pending = None
            continue

        fail(f"{MANIFEST.relative_to(ROOT)}:{lineno}: unsupported line: {line}")

    if pending is not None:
        fail(f"{MANIFEST.relative_to(ROOT)}: '# quadlet: {pending}' marker has no FROM line")

    quadlet_files = {path.name for path in QUADLET_DIR.glob("*.container")}
    missing = sorted(quadlet_files - set(entries))
    extra = sorted(set(entries) - quadlet_files)
    if missing:
        fail("quadlet file(s) missing from Caddy/quadlets/Containerfile: " + ", ".join(missing))
    if extra:
        fail("Containerfile references unknown quadlet file(s): " + ", ".join(extra))

    return entries


def render_quadlet(name: str, image_ref: str) -> tuple[Path, str, str]:
    path = QUADLET_DIR / name
    old_content = path.read_text(encoding="utf-8")
    lines = old_content.splitlines()
    matches = [index for index, line in enumerate(lines) if IMAGE_RE.match(line)]
    if len(matches) != 1:
        fail(f"{path.relative_to(ROOT)} must contain exactly one Image= line, found {len(matches)}")

    lines[matches[0]] = f"Image={image_ref}"
    return path, old_content, "\n".join(lines) + "\n"


def sync(check: bool) -> int:
    entries = parse_manifest()
    changed: list[str] = []

    for name in sorted(entries):
        path, old_content, new_content = render_quadlet(name, entries[name])
        if old_content == new_content:
            continue
        changed.append(name)
        if not check:
            path.write_text(new_content, encoding="utf-8")

    if changed:
        verb = "would update" if check else "updated"
        for name in changed:
            print(f"{verb} {name}")
        if check:
            print("Run: python3 scripts/quadlet-images.py", file=sys.stderr)
            return 1
    else:
        print("All quadlet image references are in sync.")

    return 0


def set_image(quadlet: str, image_ref: str) -> int:
    if not re.fullmatch(r"\S+", image_ref):
        fail("image reference must be a single non-whitespace token")
    if "@" in image_ref and not re.search(r"@sha256:[0-9a-f]{64}$", image_ref):
        fail("digest-pinned image references must end in @sha256:<64 hex chars>")

    entries = parse_manifest()
    if quadlet not in entries:
        fail(f"unknown quadlet '{quadlet}'")

    lines = MANIFEST.read_text(encoding="utf-8").splitlines()
    pending: str | None = None
    updated = False

    for index, raw in enumerate(lines):
        line = raw.strip()
        marker = MARKER_RE.match(line)
        if marker:
            pending = marker.group(1)
            continue
        if line.upper().startswith("FROM ") and pending == quadlet:
            lines[index] = f"FROM {image_ref}"
            updated = True
            break

    if not updated:
        fail(f"could not find FROM entry for {quadlet} in Caddy/quadlets/Containerfile")

    MANIFEST.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return sync(check=False)


def main(argv: list[str]) -> int:
    if len(argv) == 1:
        return sync(check=False)
    if argv[1] == "--check" and len(argv) == 2:
        return sync(check=True)
    if argv[1] == "set" and len(argv) == 4:
        return set_image(argv[2], argv[3])

    print(__doc__.strip(), file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
