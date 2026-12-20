#!/usr/bin/env python3
"""Write the agent skill's commands.md and settings.md from the command catalogs.

Compiles the Foundation-only GlyvoxControl sources into a temporary program, so no
app build is needed. --check only compares and exits 1 when a page is stale;
SkillReferenceTests makes the same comparison in the test suite.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / "Packages/GlyvoxControl/Sources/GlyvoxControl"
REFERENCES = ROOT / "skills/glyvox/references"
MAIN = """import Foundation
let pages = Dictionary(uniqueKeysWithValues: SkillReference.pages.map { ($0.file, $0.text) })
FileHandle.standardOutput.write(try JSONEncoder().encode(pages))
"""


def render():
    with tempfile.TemporaryDirectory(prefix="glyvox-reference-") as folder:
        main, program = Path(folder, "main.swift"), Path(folder, "reference")
        main.write_text(MAIN)
        subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-Onone", "-module-name", "SkillReferenceTool",
                        "-o", program, main, *sorted(SOURCES.rglob("*.swift"))], check=True)
        return json.loads(subprocess.run([program], check=True, capture_output=True).stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true", help="change nothing; fail when a page is stale")
    args = parser.parse_args()
    stale = []
    for name, text in sorted(render().items()):
        path = REFERENCES / name
        if path.is_file() and path.read_text() == text:
            continue
        stale.append(name)
        if not args.check:
            path.write_text(text)
    if args.check and stale:
        sys.exit(f"Stale: {', '.join(stale)}. Run python3 scripts/generate-cli-reference.py.")
    print(f"{'Updated ' + ', '.join(stale) if stale else 'Up to date'}.")


if __name__ == "__main__":
    main()
