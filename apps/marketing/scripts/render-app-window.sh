#!/usr/bin/env bash
# Renders the homepage's real app window (the interface section) from a Debug
# build: the Configuration page at the fixed 784-point width, light and dark,
# with an isolated empty data directory (--e2e-local), so the sidebar reads
# "Ready to dictate" and no history, usage count or personal setting appears.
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

GLYVOX_RENDER_MIC_DEVICES=single GLYVOX_RENDER_HEIGHT=760 \
  "$app/Contents/MacOS/Glyvox Debug" --e2e-local "$work/data" \
  --render-window configuration "$work/renders" >/dev/null

for appearance in light dark; do
  magick -quiet "$work/renders/configuration-$appearance.png" \
    -colorspace Gray -colorspace sRGB -strip -quality 86 \
    "$out/configuration-$appearance.webp"
done
chmod 644 "$out"/configuration-*.webp
ls -l "$out"
