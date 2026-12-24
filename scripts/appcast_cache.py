#!/usr/bin/env python3
"""Remove old Glyvox copies from the cache Sparkle's generate_appcast fills.

The tool unpacks every update it lists into ~/Library/Caches/Sparkle_generate_appcast and
keeps it there, about 125 MB a release. Glyvox makes no delta updates and lists one archive at
a time, so nothing reads an old copy again. Other apps' copies stay: a folder counts as ours
only when it holds a single app with one of Glyvox's own bundle identifiers.

Without --apply this lists what a release would remove."""

import argparse
import plistlib
import re
import shutil
import time
from pathlib import Path

CACHE = Path.home() / "Library/Caches/Sparkle_generate_appcast"
APP = "com.ixchen.glyvox"
TEST = re.compile(r"com\.ixchen\.glyvox\.(?:updater-test\.[0-9a-f]{32}|e2e\.[a-z]+)")
KEPT_BUILDS = 3
# A test in another checkout may still be using what it unpacked a moment ago.
TEST_AGE = 3600


def identity(entry):
    """The bundle identifier and build of the one app a cache folder holds, or None."""
    if entry.is_symlink() or not re.fullmatch(r"[0-9a-f]{64}", entry.name) or not entry.is_dir():
        return None
    children = list(entry.iterdir())
    if len(children) != 1 or children[0].suffix != ".app" or children[0].is_symlink():
        return None
    try:
        info = plistlib.loads((children[0] / "Contents/Info.plist").read_bytes())
        return info["CFBundleIdentifier"], int(info["CFBundleVersion"])
    except (OSError, ValueError, KeyError, TypeError, plistlib.InvalidFileException):
        return None


def outdated(cache=CACHE, now=None):
    """Cache folders of Glyvox builds older than the newest few, and of finished updater tests."""
    now = time.time() if now is None else now
    if not cache.is_dir():
        return []
    releases, old = [], []
    for entry in sorted(cache.iterdir()):
        found = identity(entry)
        if not found:
            continue
        if found[0] == APP:
            releases.append((found[1], entry))
        elif TEST.fullmatch(found[0]) and now - entry.stat().st_mtime > TEST_AGE:
            old.append(entry)
    kept = sorted({build for build, _ in releases})[-KEPT_BUILDS:]
    return [entry for build, entry in releases if build not in kept] + old


def prune(cache=CACHE, now=None):
    """Remove them. Packaging has already succeeded, so a failure here is only reported."""
    removed = 0
    try:
        for entry in outdated(cache, now):
            shutil.rmtree(entry)
            removed += 1
    except OSError as error:
        print(f"Could not clear Sparkle's cache of old Glyvox builds: {error.strerror}")
    return removed


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="Remove the folders instead of listing them")
    if parser.parse_args().apply:
        print(f"Removed {prune()} old copies")
    else:
        for path in outdated():
            print(path.name[:12], *identity(path))
