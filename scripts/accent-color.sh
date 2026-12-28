#!/usr/bin/env bash
# Give a bundle an accent colour the way Xcode does: an "AccentColor" in a compiled asset catalogue, named by NSAccentColorName.
# On the Mac a colour the user picked in System Settings > Appearance wins over it, as in every Mac app.
# With an icon, a 1024x1024 PNG or a layered .icon from Icon Composer, the same catalogue gets the iOS app icon. The accent may then be "".
# Run it before signing.
#
# Usage: scripts/accent-color.sh <RRGGBB[,DARK_RRGGBB]> <macosx|iphoneos|iphonesimulator> <min-os> <resources-dir> <Info.plist> [icon.png|icon.icon]
set -euo pipefail

ICON="${6:-}"
if [[ $# -lt 5 || $# -gt 6 || ( ! "$1" =~ ^#?[0-9A-Fa-f]{6}(,#?[0-9A-Fa-f]{6})?$ && ! ( -z "$1" && -n "$ICON" ) ) ]]; then
  echo "Usage: $0 <RRGGBB[,DARK_RRGGBB]> <macosx|iphoneos|iphonesimulator> <min-os> <resources-dir> <Info.plist> [icon.png|icon.icon]" >&2
  exit 1
fi

HEX="${1//#/}"
# actool resolves a relative path in the folder of whoever started its server first
OUT="$(cd "$4" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
CATALOG="$TMP/Assets.xcassets"
mkdir -p "$CATALOG"
echo '{"info":{"author":"xcode","version":1}}' > "$CATALOG/Contents.json"
WHAT=()
LAYERED=()

entry() { # entry RRGGBB [appearances]
  echo "{\"idiom\":\"universal\"${2:-},\"color\":{\"color-space\":\"srgb\",\"components\":{\"red\":\"0x${1:0:2}\",\"green\":\"0x${1:2:2}\",\"blue\":\"0x${1:4:2}\",\"alpha\":\"1.000\"}}}"
}
if [[ -n "$HEX" ]]; then
  COLORS="$(entry "${HEX%%,*}")"
  if [[ "$HEX" == *,* ]]; then
    COLORS="$COLORS,$(entry "${HEX##*,}" ',"appearances":[{"appearance":"luminosity","value":"dark"}]')"
  fi
  mkdir "$CATALOG/AccentColor.colorset"
  echo "{\"colors\":[$COLORS],\"info\":{\"author\":\"xcode\",\"version\":1}}" > "$CATALOG/AccentColor.colorset/Contents.json"
  WHAT+=(--accent-color AccentColor)
fi
if [[ "${ICON%/}" == *.icon ]]; then
  # actool takes it beside the catalogue, and its name is the icon's
  cp -RL "${ICON%/}" "$TMP/AppIcon.icon"
  LAYERED=("$TMP/AppIcon.icon")
  WHAT+=(--app-icon AppIcon --target-device iphone --target-device ipad)
elif [[ -n "$ICON" ]]; then
  mkdir "$CATALOG/AppIcon.appiconset"
  cp "$ICON" "$CATALOG/AppIcon.appiconset/icon.png"
  echo '{"images":[{"filename":"icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}' \
    > "$CATALOG/AppIcon.appiconset/Contents.json"
  WHAT+=(--app-icon AppIcon --target-device iphone --target-device ipad)
fi

xcrun actool "$CATALOG" ${LAYERED[@]+"${LAYERED[@]}"} --compile "$OUT" --platform "$2" --minimum-deployment-target "$3" \
  "${WHAT[@]}" --output-partial-info-plist "$TMP/partial.plist" --errors --warnings \
  --output-format human-readable-text </dev/null >"$TMP/log" 2>&1 || { cat "$TMP/log" >&2; exit 1; }
[[ -f "$OUT/Assets.car" ]] || { cat "$TMP/log" >&2; exit 1; }
/usr/libexec/PlistBuddy -c "Merge $TMP/partial.plist" "$5" >/dev/null
