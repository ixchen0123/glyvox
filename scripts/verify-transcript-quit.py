#!/usr/bin/env python3
"""Quit the built Debug app while its transcript editor holds an unsaved change (AD-363)."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile

from process_tree import stop_tree


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    app = parser.parse_args().app.resolve(strict=True)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if not str(info.get("CFBundleIdentifier", "")).startswith("com.ixchen.glyvox.debug"):
        parser.error("Use a Debug build with the isolated E2E entry point.")
    env = {name: os.environ[name] for name in ("HOME", "PATH", "TMPDIR", "USER", "LOGNAME", "LANG") if name in os.environ}
    with tempfile.TemporaryDirectory(prefix="glyvox-transcript-quit-") as directory:
        process = subprocess.Popen([app / "Contents/MacOS" / info["CFBundleExecutable"], "--e2e-local", directory,
                                    "--e2e-action", "quit-with-transcript", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"], env=env)
        try:
            code = process.wait(timeout=60)
        except subprocess.TimeoutExpired:
            stop_tree(process)
            raise SystemExit("FAIL: the app did not end within 60 seconds")
        report = Path(directory) / "result.json"
        result = json.loads(report.read_text()) if report.exists() else {}
    if code != 0 or result.get("status") != "passed":
        raise SystemExit(f"FAIL: exit {code}. {result.get('error', 'No report')}")
    if "Changes to a transcript are not saved." not in result["questions"][0]:
        raise SystemExit(f"FAIL: unexpected question: {result['questions'][0]}")
    print("PASS: Quit asks about the unsaved transcript, Keep Open keeps it, and Quit and Discard ends Glyvox")


if __name__ == "__main__":
    main()
