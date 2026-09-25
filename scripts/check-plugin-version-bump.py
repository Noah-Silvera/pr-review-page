#!/usr/bin/env python3
"""Blocks a PR that changes a plugin's packaged files without bumping that
plugin's `version` in `.claude-plugin/plugin.json`.

A plugin's packaged files are: anything directly under `plugins/<name>/`
(other than plugin.json itself), plus whatever shared resource each of the
plugin's own symlinks resolves to (a skill under `skills/`, etc.). Consumers
pin to a plugin version, so a content change with no version bump is
invisible to them until they happen to reinstall.

Symlinks are resolved against the working tree at `head`, so a plugin's
current dependency set is always what's checked — including one it just
added or dropped in this PR, which shows up as an own-directory change
anyway.

Usage: python scripts/check-plugin-version-bump.py <base-ref> <head-ref>
"""

import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).parent.parent
PLUGINS_DIR = ROOT / "plugins"


def changed_files(base: str, head: str) -> list[str]:
    # Three-dot: diff from the merge base of base/head to head, i.e. what this
    # PR actually introduced, independent of what landed on base meanwhile.
    result = subprocess.run(
        ["git", "diff", "--name-only", f"{base}...{head}"],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=True,
    )
    return [line.strip() for line in result.stdout.splitlines() if line.strip()]


def read_at(ref: str, path: str) -> str | None:
    result = subprocess.run(
        ["git", "show", f"{ref}:{path}"], cwd=ROOT, capture_output=True, text=True
    )
    return result.stdout if result.returncode == 0 else None


def plugin_version(ref: str, plugin_name: str) -> str | None:
    content = read_at(ref, f"plugins/{plugin_name}/.claude-plugin/plugin.json")
    if content is None:
        return None
    try:
        return json.loads(content).get("version")
    except json.JSONDecodeError:
        return None


def resolved_symlink_targets(plugin_dir: Path) -> set[str]:
    """Repo-relative paths this plugin's own symlinks resolve to."""
    targets = set()
    for path in plugin_dir.rglob("*"):
        if path.is_symlink():
            resolved = path.resolve()
            if resolved.exists():
                targets.add(str(resolved.relative_to(ROOT)))
    return targets


def is_under(changed_path: str, prefix: str) -> bool:
    return changed_path == prefix or changed_path.startswith(prefix + "/")


def main() -> int:
    if len(sys.argv) != 3:
        print("Usage: check-plugin-version-bump.py <base-ref> <head-ref>", file=sys.stderr)
        return 2
    base, head = sys.argv[1], sys.argv[2]

    diff = changed_files(base, head)
    if not diff:
        print("No changed files.")
        return 0

    errors: list[str] = []

    for plugin_dir in sorted(p for p in PLUGINS_DIR.iterdir() if p.is_dir()):
        name = plugin_dir.name
        base_version = plugin_version(base, name)
        head_version = plugin_version(head, name)

        # Plugin didn't exist on one side (added or removed this PR) — nothing to bump.
        if base_version is None or head_version is None:
            continue

        manifest_rel = f"plugins/{name}/.claude-plugin/plugin.json"
        own_prefix = f"plugins/{name}"
        shared_targets = resolved_symlink_targets(plugin_dir)

        touching = [
            f
            for f in diff
            if f != manifest_rel and (is_under(f, own_prefix) or any(is_under(f, t) for t in shared_targets))
        ]

        if touching and base_version == head_version:
            errors.append(
                f"`{name}` (still {head_version}): touched by {', '.join(sorted(touching))} "
                f"but `version` in {manifest_rel} did not change"
            )

    if errors:
        print(f"✗ {len(errors)} plugin(s) touched without a version bump:\n")
        for e in errors:
            print(f"  - {e}")
        print("\nBump `version` in the plugin's plugin.json (see https://semver.org).")
        return 1

    print("✓ Every touched plugin had its version bumped.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
