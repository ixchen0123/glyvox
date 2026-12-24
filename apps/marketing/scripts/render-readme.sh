#!/usr/bin/env bash
# Renders the repository README's images into apps/marketing/readme/: a light
# and dark banner with the app icon, and framed light and dark windows of the
# real app (Home, Models, History, Transcribe, the transcript editor, Profiles
# and Settings) from a Debug build. Every render uses an isolated data
# directory (--e2e-local), the app's sample records and one fixture microphone,
# so no personal history, device or setting appears, with the English
# interface whatever the Mac's language is and times in UTC. The windows are converted
# to grayscale like the website's renders, framed by compose-readme.swift and
# saved as WebP with transparency so they sit on GitHub's light and dark
# backgrounds. They live beside the website (not in docs/) so that changing them
# never counts as an app change for a release.
#
# Usage, from the repository root:
#   apps/marketing/scripts/render-readme.sh ["path/to/Glyvox Debug.app"]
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

out="apps/marketing/readme"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$out" "$work/renders" "$work/framed"

render() {
  local page="$1" height="$2"
  mkdir -p "$work/data-$page"
  TZ=UTC GLYVOX_RENDER_SAMPLE_DATA=1 GLYVOX_RENDER_MEDIA=1 GLYVOX_RENDER_MIC_DEVICES=single \
    GLYVOX_RENDER_HEIGHT="$height" \
    "$app/Contents/MacOS/Glyvox Debug" -AppleLanguages '(en)' -AppleLocale en_US \
    --e2e-local "$work/data-$page" \
    --render-window "$page" "$work/renders" >/dev/null
}
render home 660
render models 660
render history 1000
render meetings 660
render media-editor 660
render profiles 660
render configuration 1000

swift apps/marketing/scripts/compose-readme.swift "$work/renders" Sources/App/Assets.xcassets "$work/framed"

rm -f "$out"/*.webp
for image in "$work"/framed/*.png; do
  name="$(basename "$image" .png)"
  magick -quiet "$image" -strip -quality 88 -define webp:alpha-quality=90 "$out/$name.webp"
done
chmod 644 "$out"/*.webp
ls -l "$out"
