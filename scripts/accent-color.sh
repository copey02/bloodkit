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

# actool takes over a second and gives the same bytes for the same input, so keep its output. The key has
# everything that goes in: platform, SDK, accent, icon bytes, actool itself and this script.
cache_key() {
  local developer sum source tool
  # shasum is a Perl script and takes 15 ms to start; the native tool takes 2.
  sum="$(command -v sha256sum)" || sum="shasum -a 256"
  developer="${DEVELOPER_DIR:-/var/db/xcode_select_link}"
  source="$(<"$0")"
  {
    printf '%s\n' v1 "$2" "$3" "$HEX" "$developer" "$source"
    # actool and the SDKs change only with Xcode, and these two files change with it. No xcrun needed.
    stat -L -f '%i.%m.%z' "$developer/usr/bin/actool" "$developer/../version.plist" 2>/dev/null
    if [[ -d "${ICON%/}" ]]; then
      (cd "${ICON%/}" && find -L . -type f -print0 | LC_ALL=C sort -z | xargs -0 $sum)
      echo layered
    elif [[ -n "$ICON" ]]; then
      $sum < "$ICON"
    fi
  } | $sum
}
CACHE_ROOT="${BK_ACTOOL_CACHE:-$HOME/Library/Caches/bloodkit/actool}"
ENTRY=""
if [[ "$CACHE_ROOT" != off ]] && KEY="$(cache_key "$@")" && KEY="${KEY%% *}" && [[ ${#KEY} -eq 64 ]]; then
  ENTRY="$CACHE_ROOT/$KEY"
  if [[ -f "$ENTRY/partial.plist" && -f "$ENTRY/out/Assets.car" ]]; then
    cp -R "$ENTRY"/out/* "$4/"
    /usr/libexec/PlistBuddy -c "Merge $ENTRY/partial.plist" "$5" >/dev/null
    exit 0
  fi
fi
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

mkdir "$TMP/out"
xcrun actool "$CATALOG" ${LAYERED[@]+"${LAYERED[@]}"} --compile "$TMP/out" --platform "$2" --minimum-deployment-target "$3" \
  "${WHAT[@]}" --output-partial-info-plist "$TMP/partial.plist" --errors --warnings \
  --output-format human-readable-text </dev/null >"$TMP/log" 2>&1 || { cat "$TMP/log" >&2; exit 1; }
[[ -f "$TMP/out/Assets.car" ]] || { cat "$TMP/log" >&2; exit 1; }
cp -R "$TMP/out/." "$OUT/"
/usr/libexec/PlistBuddy -c "Merge $TMP/partial.plist" "$5" >/dev/null
# Publish with one rename, so a reader never sees half an entry.
if [[ -n "$ENTRY" ]] && mkdir -p "$CACHE_ROOT" 2>/dev/null && STAGE="$(mktemp -d "$CACHE_ROOT/.new.XXXXXX" 2>/dev/null)"; then
  if cp -R "$TMP/out" "$STAGE/out" && cp "$TMP/partial.plist" "$STAGE/partial.plist" && [[ ! -e "$ENTRY" ]]; then
    mv "$STAGE" "$ENTRY" 2>/dev/null || true
  fi
  rm -rf "$STAGE"
fi
