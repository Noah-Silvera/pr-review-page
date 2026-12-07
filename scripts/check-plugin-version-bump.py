#!/usr/bin/env python3
"""Usage: python scripts/check-plugin-version-bump.py <base-ref> <head-ref>"""

import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).parent.parent
MANIFEST = ".claude-plugin/plugin.json"
UNPACKAGED = (
    ".github",
    ".claude-plugin/marketplace.json",
    "docs",
    "examples",
    "scripts",
    "server",
    "AGENTS.md",
    "README.md",
    "CHANGELOG.md",
)


def git(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True)


def changed_files(base: str, head: str) -> list[str]:
    result = git("diff", "--name-only", f"{base}...{head}")
    result.check_returncode()
    return [line.strip() for line in result.stdout.splitlines() if line.strip()]


def version_at(ref: str) -> str | None:
    result = git("show", f"{ref}:{MANIFEST}")
    if result.returncode != 0:
        return None
    try:
        return json.loads(result.stdout).get("version")
    except json.JSONDecodeError:
        return None


def packaged(path: str) -> bool:
    return path != MANIFEST and not any(path == p or path.startswith(p + "/") for p in UNPACKAGED)


def main() -> int:
    if len(sys.argv) != 3:
        print("Usage: check-plugin-version-bump.py <base-ref> <head-ref>", file=sys.stderr)
        return 2
    base, head = sys.argv[1], sys.argv[2]

    touching = sorted(f for f in changed_files(base, head) if packaged(f))
    base_version, head_version = version_at(base), version_at(head)

    if not touching or base_version is None or head_version is None or base_version != head_version:
        print(f"✓ version {base_version} → {head_version}; {len(touching)} packaged file(s) changed.")
        return 0

    print(f"✗ still {head_version}, but packaged files changed:\n")
    for f in touching:
        print(f"  - {f}")
    print(f"\nBump `version` in {MANIFEST} (see https://semver.org).")
    return 1


if __name__ == "__main__":
    sys.exit(main())
