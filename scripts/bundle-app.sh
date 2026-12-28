#!/usr/bin/env bash
# Package any BloodKit release binary into a native macOS .app bundle
# Usage: scripts/bundle-app.sh <binary-path> <AppName> <bundle-id> [output-dir] [icon.icns] [accent RRGGBB[,DARK_RRGGBB]] [languages en,de]
set -euo pipefail

if [[ $# -lt 3 ]]; then
  echo "Usage: $0 <binary-path> <AppName> <bundle-id> [output-dir] [icon.icns] [accent RRGGBB[,DARK_RRGGBB]] [languages en,de]" >&2
  exit 1
fi

BIN_PATH="$1"
APP_NAME="$2"
BUNDLE_ID="$3"
OUT_DIR="${4:-build}"
ICON_PATH="${5:-}"
ACCENT="${6:-}"
LANGUAGES="${7:-}"
MACOS_MIN=15.0
source "$(dirname "$0")/app-metadata.sh"
bk_check_app_identity "$APP_NAME" "$BUNDLE_ID"
if [[ -n "$LANGUAGES" ]]; then bk_check_languages "$LANGUAGES"; fi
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

ICON_PLIST=""
if [[ -n "$ICON_PATH" && -f "$ICON_PATH" ]]; then
  cp "$ICON_PATH" "$RES_DIR/AppIcon.icns"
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
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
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

if [[ -n "$LANGUAGES" ]]; then bk_add_languages "$CONTENTS/Info.plist" "$LANGUAGES"; fi
if [[ -n "$ACCENT" ]]; then
  "$(dirname "$0")/accent-color.sh" "$ACCENT" macosx "$MACOS_MIN" "$RES_DIR" "$CONTENTS/Info.plist"
fi

# Ad-hoc sign so macOS Gatekeeper / local launch & Accessibility permissions work cleanly
plutil -lint -s "$CONTENTS/Info.plist"
codesign --force --sign - "$APP_BUNDLE"

SIZE_KB=$(du -sk "$APP_BUNDLE" | awk '{print $1}')
echo "ok: bundled $APP_BUNDLE (${SIZE_KB} KB)"
