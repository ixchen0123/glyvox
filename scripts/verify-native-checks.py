#!/usr/bin/env python3
"""Run every native check that has no other place, and say which ones failed.

    python3 scripts/verify-native-checks.py --app "<DerivedData>/Build/Products/Debug/Glyvox Debug.app"
    python3 scripts/verify-native-checks.py --typecheck [--app <the same>]

The first runs them all against one Debug build, in about six minutes. Release preparation does
that in both test scopes and stops when one fails (AD-333), so by hand it is for a change to one
component, with --only. Windows stay past the corner of the screen, nothing takes the focus, makes
a sound, asks for a permission or reads real data. Without --app only the checks that compile
their own sources run.

--typecheck compiles those sources without running anything, in a few seconds. The checks list
production files and stand-ins by hand, so a new type in the app breaks them silently: run this
before merging a change to Swift sources. `moon run glyvox:test`, CI and release preparation run it
too, and `test-release.py` refuses a check that is in no list. Two checks compile against the
frameworks of a build, so they need --app.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time

from process_tree import stop_tree
from standalone_sources import OFFSCREEN_WINDOWS, compile_fixture

REPO = Path(__file__).resolve().parents[1]
SCRIPTS = REPO / "scripts"
VIEWS = REPO / "Sources/App/Views"

# Swift fixtures and the production files each one compiles.
SWIFT = {
    "verify-native-shadows.swift": ["SurfaceShadows.swift"],
    "verify-progressive-header.swift": ["ProgressiveHeaderBlur.swift"],
    "verify-sidebar-selection.swift": ["NavigationStyle.swift", "NeumorphicSurface.swift", "SurfaceShadows.swift"],
}
# Name: script and arguments. {output} is a folder of the check's own.
FIXTURES = {
    "native-behaviors": ["verify-native-behaviors.py"],
    "model-lifecycle": ["verify-model-lifecycle.py"],
    "cleanup-quit": ["verify-data-cleanup-quit.py"],
    "cleanup-quit-legacy": ["verify-data-cleanup-quit.py", "--legacy"],
    "download-progress": ["verify-download-progress.py", "--output", "{output}"],
    "slider-controls": ["verify-native-ui-controls.py", "--output", "{output}"],
    "shadows": ["verify-native-shadows.swift"],
    "header": ["verify-progressive-header.swift"],
    "header-island": ["verify-progressive-header.swift", "--island", "{output}/island.png"],
    "sidebar-selection": ["verify-sidebar-selection.swift", "{output}"],
}
# Run elsewhere or by hand; compiled here so that a stale file list shows before a merge.
COMPILE_ONLY = {
    "keychain": ["verify-keychain.py"],
    "hud-cost": ["measure-hud.py"],
    "cli-reference": ["generate-cli-reference.py", "--check"],
}
COMPILE_WITH_APP = {
    "updater": ["verify-updater.py", "--sparkle", "{products}"],
    "app-icons": ["verify-app-icons.py", "--app", "{app}"],
}
APP_SCRIPTS = {
    "app-icons": ["verify-app-icons.py", "--app", "{app}"],
    "local-e2e-errors": ["verify-local-e2e-errors.py", "--app", "{app}"],
    "transcript-quit": ["verify-transcript-quit.py", "--app", "{app}"],
}
# Name: `--render-window` page and the GLYVOX_RENDER_ values it needs.
PAGES = {
    "history": ("history", {"VERIFY_NAVIGATION": "1", "HISTORY_COUNT": "60"}),
    "history-large": ("history", {"VERIFY_NAVIGATION": "1", "HISTORY_COUNT": "2000"}),
    "settings-search": ("settings-search", {}),
    "models-performance": ("models-performance", {}),
    "models-laziness": ("models-performance", {"VERIFY_MODEL_LAZINESS": "1"}),
    "menu": ("menu", {"MENU_NO_CAPTURE": "1"}),
    "native-ui": ("native-ui", {}),
    "native-ui-profiles": ("native-ui", {"PROFILE_ONLY": "1"}),
    "a11y-audit": ("a11y-audit", {}),
    "meeting-controls": ("meeting-controls", {}),
    "hud-disco-settings": ("hud-disco-settings", {}),
    "hud-styles": ("hud-styles", {}),
}
# Checks that stay a person's decision, and why.
MANUAL = {
    "verify-cli-refiner-context.py": "runs the installed Claude Code and Codex; after either updates",
    "verify-cli-requests.py": "a capture server that the opt-in CLI tests start",
    "verify-running-app.py": "compares the copy of Glyvox a person is running",
    "verify-whisper-long.py": "loads an installed Whisper model and needs a long recording",
}


def swift_fixture(folder: Path, name: str, arguments: list[str]) -> int:
    binary = folder / "fixture"
    if not compile_fixture(*OFFSCREEN_WINDOWS, *(VIEWS / file for file in SWIFT[name]), SCRIPTS / name, binary=binary):
        return 0
    return subprocess.run([binary, *arguments]).returncode


def said_pass(log: str) -> bool:
    """A page's check can print its failure and still exit 0."""
    return "PASS" in log and "FAIL" not in log


def run(name: str, command: list, folder: Path, environment: dict, timeout: int = 600) -> dict:
    started = time.monotonic()
    log = folder / "log.txt"
    with log.open("w") as output:
        process = subprocess.Popen([str(part) for part in command], stdout=output, stderr=subprocess.STDOUT,
                                   cwd=REPO, env={**os.environ, **environment})
        try:
            code = process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            stop_tree(process)
            code = -1
            output.write(f"\nTimed out after {timeout} seconds\n")
    text = log.read_text(errors="replace")
    passed = code == 0 and (name not in PAGES or said_pass(text))
    result = {"check": name, "passed": passed, "exit": code, "seconds": round(time.monotonic() - started, 1)}
    print(f"{'PASS' if passed else 'FAIL'}: {name} ({result['seconds']} s)", flush=True)
    if not passed:
        lines = text.splitlines()
        telling = [line for line in lines if "error:" in line or "FAIL" in line or "Precondition failed" in line]
        print("\n".join(f"  {line[:300]}" for line in (telling or lines)[-6:]), flush=True)
    return result


def save(results: list[dict], root: Path) -> None:
    """After every check, so that a run that is stopped still says how far it came."""
    draft = root / "report.json.part"
    draft.write_text(json.dumps(results, indent=2) + "\n")
    draft.replace(root / "report.json")


def main() -> int:
    if sys.argv[1:2] == ["--swift-fixture"]:  # One Swift fixture, in a process of its own.
        return swift_fixture(Path(sys.argv[2]), sys.argv[3], sys.argv[4:])
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--app", type=Path, help="a Debug build")
    parser.add_argument("--typecheck", action="store_true", help="only compile the checks' sources")
    parser.add_argument("--only", nargs="+", metavar="CHECK", choices=[*FIXTURES, *APP_SCRIPTS, *PAGES], help="run these checks")
    parser.add_argument("--output", type=Path, help="keep logs, images and report.json here")
    args = parser.parse_args()
    if args.typecheck and args.only:
        parser.error("--typecheck compiles every check")
    if args.app and not (args.app / "Contents/Info.plist").is_file():
        parser.error(f"No app at {args.app}")

    with tempfile.TemporaryDirectory(prefix="glyvox-native-checks-") as temporary:
        root = (args.output or Path(temporary)).resolve()

        def folder(name: str) -> Path:
            (root / name).mkdir(parents=True, exist_ok=True)
            return root / name

        def script(name: str, command: list[str]) -> list:
            file, *rest = (part.format(output=folder(name), app=args.app,
                                       products=args.app and args.app.absolute().parent) for part in command)
            if file in SWIFT:
                return [sys.executable, "-B", __file__, "--swift-fixture", folder(name), file, *rest]
            return [sys.executable, "-B", SCRIPTS / file, *rest]

        if args.typecheck:
            compiled = {**FIXTURES, **COMPILE_ONLY, **(COMPILE_WITH_APP if args.app else {})}
            distinct = {command[0]: name for name, command in reversed(compiled.items())}
            with ThreadPoolExecutor(max_workers=4) as pool:
                results = list(pool.map(lambda name: run(name, script(name, compiled[name]), folder(name),
                                                         {"GLYVOX_TYPECHECK_ONLY": "1"}), distinct.values()))
            if not args.app:
                print("Not compiled without --app: " + ", ".join(COMPILE_WITH_APP))
        else:
            wanted = args.only or [*FIXTURES, *(APP_SCRIPTS if args.app else ()), *(PAGES if args.app else ())]
            if not args.app and any(name not in FIXTURES for name in wanted):
                parser.error("These checks need --app")
            results = []
            for name in wanted:
                if name not in PAGES:
                    command, environment = script(name, {**FIXTURES, **APP_SCRIPTS}[name]), {}
                else:
                    page, values = PAGES[name]
                    info = plistlib.loads((args.app / "Contents/Info.plist").read_bytes())
                    data = folder(name) / "data"
                    # Foundation drops /private only from a path that exists, so the model folder has to:
                    # native-ui refuses one that does not resolve to a place inside the data folder.
                    (data / "models").mkdir(parents=True, exist_ok=True)
                    command = [args.app / "Contents/MacOS" / info["CFBundleExecutable"], "--e2e-local", data,
                               "--render-window", page, folder(name) / "images",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
                    environment = {f"GLYVOX_RENDER_{key}": value for key, value in {"OFFSCREEN": "1", **values}.items()}
                    environment["GLYVOX_E2E_MODEL_ROOT"] = str(data / "models")
                results.append(run(name, command, folder(name), environment))
                if args.output:
                    save(results, root)
            if not args.app:
                print("Not run without --app: " + ", ".join([*APP_SCRIPTS, *PAGES]))
        if args.output:
            save(results, root)
    failed = [result["check"] for result in results if not result["passed"]]
    print(f"{len(results) - len(failed)} passed, {len(failed)} failed" + (f": {', '.join(failed)}" if failed else ""))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
