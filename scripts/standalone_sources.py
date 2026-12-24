"""Production App sources prepared for standalone `swiftc` fixtures.

Fixtures compile a few App views without GlyvoxCore. These helpers copy the
production definitions they depend on instead of hand-written stand-ins, so a
fixture keeps exercising the real type scale.
"""
from pathlib import Path
import os
import re
import subprocess

REPO = Path(__file__).resolve().parents[1]
# Keeps a fixture's windows off the screen; the fixture calls `OffscreenWindows.start()` first.
OFFSCREEN_WINDOWS = ("-D", "STANDALONE_FIXTURE", REPO / "Sources/App/Debug/OffscreenWindows.swift")

# GlyvoxCore resolves its catalog through SwiftPM's generated accessor.
BUNDLE_MODULE_SHIM = "import Foundation\nextension Bundle { static let module = Bundle.main }\n"


def compile_fixture(*arguments, binary: Path, **options) -> bool:
    """Compiles a fixture to `binary`. False when there is nothing to run:
    `verify-native-checks.py --typecheck` only asks whether its sources still fit together."""
    typecheck = os.environ.get("GLYVOX_TYPECHECK_ONLY") == "1"
    result = ["-typecheck"] if typecheck else ["-o", binary]
    subprocess.run([str(part) for part in ("xcrun", "swiftc", "-parse-as-library", *arguments, *result)], check=True, **options)
    return not typecheck


def typography(repo: Path) -> str:
    """`Typography.swift` with the production `TextSizePreference` and no GlyvoxCore."""
    source = (repo / "Sources/App/Views/Typography.swift").read_text()
    source = source.replace("import GlyvoxCore\n", "", 1)
    # The settings overload reads AppSettings and RenderMode; fixtures pass a preference.
    source, removed = re.subn(r"\n    /// The saved preference[^\n]*\n    func textSize\(from settings: AppSettings\) -> some View \{\n.*?\n    \}\n",
                              "\n", source, count=1, flags=re.S)
    if removed != 1:
        raise RuntimeError("Typography.textSize(from:) not found")
    settings = (repo / "Packages/GlyvoxCore/Sources/GlyvoxCore/Settings/AppSettings.swift").read_text()
    preference = re.search(r"public enum TextSizePreference: .*?\n\}\n", settings, re.S)
    if preference is None:
        raise RuntimeError("TextSizePreference not found")
    return source + "\n" + preference.group(0)
