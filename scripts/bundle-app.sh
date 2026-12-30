#!/usr/bin/env bash
# Package any BloodKit release binary into a native macOS .app bundle
# Usage: scripts/bundle-app.sh [--sign IDENTITY] <binary-path> <AppName> <bundle-id> [output-dir] [icon.icns] [accent RRGGBB[,DARK_RRGGBB]]
# Without --sign or CODESIGN_IDENTITY it is signed with the first valid Developer ID Application or Apple Development
# certificate, and ad hoc if there is none, if it can't sign, or with BK_SIGN_ADHOC=1.
set -euo pipefail

SIGN_WITH=""
if [[ "${1:-}" == --sign && -n "${2:-}" ]]; then SIGN_WITH="$2"; shift 2; fi
if [[ $# -lt 3 ]]; then
  echo "Usage: $0 [--sign IDENTITY] <binary-path> <AppName> <bundle-id> [output-dir] [icon.icns] [accent RRGGBB[,DARK_RRGGBB]]" >&2
  exit 1
fi

BIN_PATH="$1"
APP_NAME="$2"
BUNDLE_ID="$3"
OUT_DIR="${4:-build}"
ICON_PATH="${5:-}"
ACCENT="${6:-}"
MACOS_MIN=15.0
source "$(dirname "$0")/app-metadata.sh"
bk_check_app_identity "$APP_NAME" "$BUNDLE_ID"
EXECUTABLE="$(bk_executable_name "$APP_NAME")"

if [[ ! -f "$BIN_PATH" ]]; then
  echo "error: binary not found: $BIN_PATH" >&2
  exit 1
fi

APP_BUNDLE="$OUT_DIR/${APP_NAME}.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"
chmod +x "$MACOS_DIR/$EXECUTABLE"

MAC_VERSION=1.0.0 MAC_BUILD=1 MAC_CATEGORY="" MAC_ICON="" MAC_ENTITLEMENTS="" MAC_COPYRIGHT="" MAC_CREDITS=""
if [[ -n "${BK_PLIST_APP:-}" && -f "${BK_PLIST_ROOT:-}/bk.json" ]]; then
  metadata="$(/usr/bin/python3 -I -B "$(dirname "$0")/bk_ship.py" _mac "$BK_PLIST_ROOT" "$BK_PLIST_APP")"
  eval "$metadata"
  bk_check_version --version "$MAC_VERSION"
  bk_check_version --build "$MAC_BUILD"
  if [[ -n "$MAC_ENTITLEMENTS" ]]; then bk_check_entitlements "$MAC_ENTITLEMENTS"; fi
  if [[ -z "$ICON_PATH" ]]; then ICON_PATH="$MAC_ICON"; fi
fi
ICON_PLIST=""
if [[ -n "$ICON_PATH" && -f "$ICON_PATH" ]]; then
  case "$ICON_PATH" in
    *.icns) cp "$ICON_PATH" "$RES_DIR/AppIcon.icns" ;;
    *.png)
      iconset="$(mktemp -d "$OUT_DIR/.icons.XXXXXX")/AppIcon.iconset"
      mkdir "$iconset"
      for size in 16 32 128 256 512; do
        sips -z "$size" "$size" "$ICON_PATH" --out "$iconset/icon_${size}x${size}.png" >/dev/null
        sips -z "$((size*2))" "$((size*2))" "$ICON_PATH" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
      done
      iconutil -c icns "$iconset" -o "$RES_DIR/AppIcon.icns"
      rm -rf "$(dirname "$iconset")" ;;
    *) echo "Mac icon must be .png or .icns" >&2; exit 1 ;;
  esac
  ICON_PLIST="  <key>CFBundleIconFile</key>
  <string>AppIcon</string>"
fi

PLIST_NAME="$(bk_plist_text "$APP_NAME")"
PLIST_EXECUTABLE="$(bk_plist_text "$EXECUTABLE")"
cat > "$CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>${PLIST_EXECUTABLE}</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${PLIST_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$MAC_VERSION</string>
  <key>CFBundleVersion</key>
  <string>$MAC_BUILD</string>
  <key>LSMinimumSystemVersion</key>
  <string>${MACOS_MIN}</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key>
  <true/>
${ICON_PLIST}
</dict>
</plist>
EOF

# documents from bk.json, when build-mac.sh says whose app this is
if [[ -n "${BK_PLIST_APP:-}" && -f "${BK_PLIST_ROOT:-}/bk.json" ]]; then
  /usr/bin/python3 -I -B "$(dirname "$0")/bk_ship.py" _app plist "$BK_PLIST_ROOT" mac "$BK_PLIST_APP" "$CONTENTS/Info.plist"
fi

if [[ -n "$MAC_CATEGORY" ]]; then
  plutil -insert LSApplicationCategoryType -string "$MAC_CATEGORY" "$CONTENTS/Info.plist"
fi
# The About panel shows both. BloodKit reads BKCredits itself, as AppKit only knows a file for it.
if [[ -n "$MAC_COPYRIGHT" ]]; then
  plutil -insert NSHumanReadableCopyright -string "$MAC_COPYRIGHT" "$CONTENTS/Info.plist"
fi
if [[ -n "$MAC_CREDITS" ]]; then
  plutil -insert BKCredits -string "$MAC_CREDITS" "$CONTENTS/Info.plist"
fi
if [[ -n "$ACCENT" ]]; then
  "$(dirname "$0")/accent-color.sh" "$ACCENT" macosx "$MACOS_MIN" "$RES_DIR" "$CONTENTS/Info.plist"
fi

plutil -lint -s "$CONTENTS/Info.plist"
bk_sign_mac_app "$APP_BUNDLE" "$MAC_ENTITLEMENTS" "$SIGN_WITH"

SIZE_KB=$(du -sk "$APP_BUNDLE" | awk '{print $1}')
echo "ok: bundled $APP_BUNDLE (${SIZE_KB} KB)"
