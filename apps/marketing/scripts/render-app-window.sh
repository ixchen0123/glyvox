#!/usr/bin/env bash
# Renders the homepage's real app window (the interface section) from a Debug
# build: the Settings page at the fixed 784-point width, light and dark,
# with an isolated empty data directory (--e2e-local), so no history, usage
# count or personal setting appears. The fixture never starts the shortcut, so
# the sidebar footer reads "Finish Setup".
# The renders are converted to grayscale, as the app looks with the system's
# Graphite accent; the site carries no hue (scripts/check-neutral.mjs).
#
# Usage, from the repository root:
#   apps/marketing/scripts/render-app-window.sh ["path/to/Glyvox Debug.app"]
set -euo pipefail

app="${1:-}"
if [[ -z "$app" ]]; then
  app="$(ls -td "$HOME"/Library/Developer/Xcode/DerivedData/glyvox-*/Build/Products/Debug/"Glyvox Debug.app" 2>/dev/null | head -n 1 || true)"
fi
if [[ ! -x "$app/Contents/MacOS/Glyvox Debug" ]]; then
  echo "No Glyvox Debug build found; build Debug first or pass the .app path." >&2
  exit 1
fi
command -v magick >/dev/null || { echo "ImageMagick (magick) is required." >&2; exit 1; }

out="apps/marketing/public/app"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/data" "$work/renders" "$out"

GLYVOX_RENDER_MIC_DEVICES=single GLYVOX_RENDER_HEIGHT=1000 \
  "$app/Contents/MacOS/Glyvox Debug" --e2e-local "$work/data" \
  --render-window configuration "$work/renders" >/dev/null

for appearance in light dark; do
  magick -quiet "$work/renders/configuration-$appearance.png" \
    -colorspace Gray -colorspace sRGB -strip -quality 86 \
    "$out/configuration-$appearance.webp"
done
python3 - "$out" <<'PY'
import json
import sys
from pathlib import Path

for appearance in ("light", "dark"):
    image = Path(sys.argv[1]) / f"configuration-{appearance}.webp"
    origin = (f"Origin: native Glyvox Debug Settings window in {appearance} mode, "
              "rendered at 784 by 1000 points with isolated empty data and one "
              "fixture microphone by apps/marketing/scripts/render-app-window.sh; "
              "converted to grayscale WebP. No image-generation model was used.")
    image.with_suffix(image.suffix + ".json").write_text(
        json.dumps({"prompt": origin}, indent=2) + "\n", encoding="utf-8")
PY
chmod 644 "$out"/configuration-*.webp
ls -l "$out"
