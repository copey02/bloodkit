#!/usr/bin/env bash
# Give a bundle an accent colour the way Xcode does: an "AccentColor" in a compiled asset catalogue, named by NSAccentColorName.
# On the Mac a colour the user picked in System Settings > Appearance wins over it, as in every Mac app.
# Run it before signing.
#
# Usage: scripts/accent-color.sh <RRGGBB[,DARK_RRGGBB]> <macosx|iphoneos|iphonesimulator> <min-os> <resources-dir> <Info.plist>
set -euo pipefail

if [[ $# -ne 5 || ! "$1" =~ ^#?[0-9A-Fa-f]{6}(,#?[0-9A-Fa-f]{6})?$ ]]; then
  echo "Usage: $0 <RRGGBB[,DARK_RRGGBB]> <macosx|iphoneos|iphonesimulator> <min-os> <resources-dir> <Info.plist>" >&2
  exit 1
fi

HEX="${1//#/}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SET="$TMP/Assets.xcassets/AccentColor.colorset"
mkdir -p "$SET"

entry() { # entry RRGGBB [appearances]
  echo "{\"idiom\":\"universal\"${2:-},\"color\":{\"color-space\":\"srgb\",\"components\":{\"red\":\"0x${1:0:2}\",\"green\":\"0x${1:2:2}\",\"blue\":\"0x${1:4:2}\",\"alpha\":\"1.000\"}}}"
}
COLORS="$(entry "${HEX%%,*}")"
if [[ "$HEX" == *,* ]]; then
  COLORS="$COLORS,$(entry "${HEX##*,}" ',"appearances":[{"appearance":"luminosity","value":"dark"}]')"
fi
echo "{\"colors\":[$COLORS],\"info\":{\"author\":\"xcode\",\"version\":1}}" > "$SET/Contents.json"
echo '{"info":{"author":"xcode","version":1}}' > "$TMP/Assets.xcassets/Contents.json"

xcrun actool "$TMP/Assets.xcassets" --compile "$4" --platform "$2" --minimum-deployment-target "$3" \
  --accent-color AccentColor --output-partial-info-plist "$TMP/partial.plist" --errors --warnings \
  --output-format human-readable-text </dev/null >"$TMP/log" 2>&1 || { cat "$TMP/log" >&2; exit 1; }
[[ -f "$4/Assets.car" ]] || { cat "$TMP/log" >&2; exit 1; }
/usr/libexec/PlistBuddy -c "Merge $TMP/partial.plist" "$5" >/dev/null
