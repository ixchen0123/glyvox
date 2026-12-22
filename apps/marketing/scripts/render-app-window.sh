#!/usr/bin/env bash
# Renders the homepage's real app window (beside the download) from a Debug
# build: the Settings page at the fixed 784-point width, light and dark,
# with an isolated empty data directory (--e2e-local), so no history, usage
# count or personal setting appears. The fixture never starts the shortcut, so
# the sidebar footer reads "Finish Setup". The page shows the window's top
# 762 points, so the picture ends there.
# It renders the interface in each of the site's languages: English for the
# English pages and the app's own translation for each translated page
# (configuration-<code>-*). Render from a Debug build of the current
# release's sources.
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
mkdir -p "$out"

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"

# Site locale, output prefix, app launch arguments (placed before --e2e-local).
render() {
  local locale="$1" prefix="$2"
  shift 2
  mkdir -p "$work/data-$locale" "$work/renders-$locale"
  GLYVOX_RENDER_MIC_DEVICES=single GLYVOX_RENDER_HEIGHT=1000 \
    "$app/Contents/MacOS/Glyvox Debug" "$@" --e2e-local "$work/data-$locale" \
    --render-window configuration "$work/renders-$locale" >/dev/null
  for appearance in light dark; do
    magick -quiet "$work/renders-$locale/configuration-$appearance.png" \
      -gravity North -crop 1568x1524+0+0 +repage -colorspace Gray -colorspace sRGB -strip -quality 86 \
      "$out/$prefix-$appearance.webp"
  done
}
render en configuration -AppleLanguages '(en)' -AppleLocale en_US
render zh-tw configuration-zh-tw -AppleLanguages '(zh-Hant)' -AppleLocale zh_TW
render zh-cn configuration-zh-cn -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
render es configuration-es -AppleLanguages '(es)' -AppleLocale es_ES
render ja configuration-ja -AppleLanguages '(ja)' -AppleLocale ja_JP

python3 - "$out" "$version" <<'PY'
import json
import sys
from pathlib import Path

languages = {
    "configuration": "English",
    "configuration-zh-tw": "Traditional Chinese (zh-Hant, Taiwan)",
    "configuration-zh-cn": "Simplified Chinese (zh-Hans)",
    "configuration-es": "Spanish",
    "configuration-ja": "Japanese",
}
for prefix, language in languages.items():
    for appearance in ("light", "dark"):
        image = Path(sys.argv[1]) / f"{prefix}-{appearance}.webp"
        origin = (f"Origin: native Glyvox {sys.argv[2]} Debug Settings window in "
                  f"{appearance} mode with the {language} interface, rendered at "
                  "784 by 1000 points with isolated empty data and one fixture "
                  "microphone by apps/marketing/scripts/render-app-window.sh; "
                  "cropped to the top 762 points and converted to grayscale WebP. No image-generation model was used.")
        image.with_suffix(image.suffix + ".json").write_text(
            json.dumps({"prompt": origin}, indent=2) + "\n", encoding="utf-8")
PY
chmod 644 "$out"/configuration-*.webp
ls -l "$out"
