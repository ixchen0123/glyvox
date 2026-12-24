#!/usr/bin/env python3
"""List the settings files that old test runs left in ~/Library/Preferences.

Until AD-302, tests and Debug tools asked UserDefaults for a random name. Removing such a
domain only empties it, so each run left files behind. This lists them by kind and deletes
nothing. `--delete` removes only names in KINDS followed by a random ID; everything else,
including every `com.…` name, is only ever listed.
"""

import argparse
from collections import defaultdict
import plistlib
from pathlib import Path
import re
import stat
import time

# Names in Glyvox's own tests and Debug tools, from the sources and their Git history.
# `glyvox` was `airdraft` before the rename.
BRANDED = """
app-rules architecture benchmark bridge capture-stall cleanup-test cleanup-verification configuration
delivery-regression delivery-tail history-retranscription hotkey-test icon-verification identity-test latency
live-text-options local-prerequisites meeting-controls meeting-verification microphone-test mobile-dictation
model-preview-setting model-startup models-kept models-performance native-ui native-ui.login owner permission-test
pipeline-automation pipeline-language pipeline-model-preview pipeline-preparation pipeline-preview pipeline-selftest
preflight preview profile-pipeline profile-preview prune recovery refinement-fidelity render retirement retry-delivery
rule-readiness safety settings-search shortlist silent speech-vocabulary speech-vocabulary-pipeline speed telemetry
telemetry.consent telemetry.onboarding telemetry.pipeline tests.summary
""".split()
BRANDED_DASH = "model-choice retired-consent retirement settings-fixture speech-choice".split()
PLAIN = ["InternationalDefaultsTests.", "OnboardingTests.", "media-dictation-", "speed-practice-", "speed-settings-",
         "transcript-gaps-", "transcription-progress-", "transcription-queue-"]

UUID = r"[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}"


def alternatives(names):
    return "|".join(sorted(map(re.escape, names), key=len, reverse=True))


KINDS = re.compile(
    rf"(?P<kind>(?:glyvox|airdraft)\.(?:{alternatives(BRANDED)})\.|(?:glyvox|airdraft)-(?:{alternatives(BRANDED_DASH)})-"
    rf"|{alternatives(PLAIN)}){UUID}(?:\.existing)?\.plist"
    r"|(?P<e2e>(?:glyvox|airdraft)\.local-e2e\.)[0-9a-f]{64}\.plist")
RANDOM = re.compile(rf"{UUID}|[0-9a-f]{{32,64}}", re.IGNORECASE)
OURS = re.compile(r"glyvox|airdraft", re.IGNORECASE)


def kind(name):
    """The kind of a file only a Glyvox test can have made, or None."""
    match = KINDS.fullmatch(name)
    return match and (match["kind"] or match["e2e"])


def scan(folder):
    """(known, unsure): kind -> [(path, stat)]. Links and folders are never counted."""
    known, unsure = defaultdict(list), defaultdict(list)
    for path in folder.iterdir():
        if path.suffix != ".plist":
            continue
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode):
            continue
        if found := kind(path.name):
            known[found].append((path, info))
        elif RANDOM.search(path.name) or OURS.search(path.name):
            unsure[RANDOM.sub("<ID>", path.name)].append((path, info))
    return known, unsure


def show(title, kinds, samples):
    files = [f for group in kinds.values() for f in group]
    print(f"{title}: {len(files)} files, {sum(i.st_blocks for _, i in files) * 512 / 1e6:.0f} MB on disk")
    for name, group in sorted(kinds.items(), key=lambda item: -len(item[1])):
        dates = sorted(i.st_mtime for _, i in group)
        day = lambda t: time.strftime("%Y-%m-%d", time.localtime(t))
        print(f"  {len(group):6}  {name}  {day(dates[0])} to {day(dates[-1])}")
        for path, info in sorted(group, key=lambda f: -f[1].st_size)[:samples]:
            try:
                keys = sorted(plistlib.loads(path.read_bytes()))
            except (OSError, ValueError, plistlib.InvalidFileException):
                keys = ["unreadable"]
            print(f"          {path.name}, {info.st_size} bytes, keys: {', '.join(keys[:6]) or 'none'}")


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--folder", type=Path, default=Path.home() / "Library/Preferences")
    parser.add_argument("--samples", type=int, default=0, help="largest files to show per kind, with the names of their keys")
    parser.add_argument("--min-age-hours", type=float, default=24, help="leave newer files alone, since a test may be using them")
    parser.add_argument("--delete", action="store_true", help="delete the known kinds for good; nothing restores them")
    args = parser.parse_args(arguments)
    known, unsure = scan(args.folder)
    show("Left by Glyvox tests", known, args.samples)
    show("Not certain, never deleted", unsure, args.samples)
    limit = time.time() - args.min_age_hours * 3600
    old = [path for group in known.values() for path, info in group if info.st_mtime < limit]
    if not args.delete:
        print(f"Nothing deleted. --delete would remove {len(old)} files older than {args.min_age_hours:g} hours.")
        return 0
    for path in old:
        path.unlink(missing_ok=True)
    print(f"Deleted {len(old)} files.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
