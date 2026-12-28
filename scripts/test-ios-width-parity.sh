#!/usr/bin/env bash
# Keep a selected row, scroll position and edits through a fold, rotation and unfold.
#   ./scripts/test-ios-width-parity.sh --udid UDID   booted iPad Simulator
#   ./scripts/test-ios-width-parity.sh --mac         Mac Catalyst
#   ... --tiled                                    exercise the tiled row accessibility path
#   ... [--mac] --build-only DIR                    leave DIR/WidthParity.app without launching
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOOD="${BLOOD:-$(command -v blood || echo "$HOME/.blood/bin/blood")}"
UDID="" MAC=0 BUILD="" TILED=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --mac) MAC=1; shift ;;
        --tiled) TILED=true; shift ;;
        --udid|--build-only)
            [[ -n "${2:-}" && "$2" != --* ]] || { echo "$1 needs a value" >&2; exit 2; }
            if [[ "$1" == --udid ]]; then UDID="$2"; else BUILD="$2"; fi
            shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done
if [[ -n "$UDID" && ( "$MAC" == 1 || -n "$BUILD" ) ]] || [[ -z "$UDID" && "$MAC" == 0 && -z "$BUILD" ]]; then
    echo "Choose --udid UDID, --mac, or [--mac] --build-only DIR." >&2
    exit 2
fi

ID=dev.bloodkit.test.widthparity
TMP_DIR="$(mktemp -d /tmp/bk_width_parity.XXXXXX)"
INSTALLED=0
cleanup() {
    local failed=0
    if [[ $INSTALLED == 1 ]]; then
        xcrun simctl terminate "$UDID" "$ID" >/dev/null 2>&1 || true
        xcrun simctl uninstall "$UDID" "$ID" >/dev/null || failed=1
    fi
    rm -rf "$TMP_DIR"
    if [[ $failed == 1 ]]; then echo "Could not uninstall $ID" >&2; exit 1; fi
}
trap cleanup EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache" # Blood rejects a cache inside the workspace
WS="$TMP_DIR/ws"

KIT="$ROOT/scripts/width-parity"
BK="$WS/bloodkit"
mkdir -p "$WS/widthparity/src"
cp -R "$ROOT/bloodkit" "$BK"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "widthparity"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
sed 's/rows100k/widthparity/' "$ROOT/examples/rows100k/package.blood" > "$WS/widthparity/package.blood"
cp "$KIT"/*.blood "$WS/widthparity/src/"
"$ROOT/scripts/gen-entry.sh" "$WS/widthparity" widthparity WidthParity "$ID" >/dev/null

APP="$WS/WidthParity.app"
if [[ $MAC == 1 ]]; then
    SDK=macosx TARGET=arm64-apple-ios17.4-macabi
    IOS="$(xcrun --sdk "$SDK" --show-sdk-path)/System/iOSSupport"
    FLAGS=(-target "$TARGET" -isystem "$IOS/usr/include" -iframework "$IOS/System/Library/Frameworks")
    LINK=(-L"$IOS/usr/lib")
    cp "$BK/mac/shaders.metallib" "$BK/ios/shaders_ios.metallib"
    BIN="$APP/Contents/MacOS/WidthParity" PLIST="$APP/Contents/Info.plist"
else
    SDK=iphonesimulator TARGET=arm64-apple-ios17.4-simulator
    FLAGS=(-target "$TARGET") LINK=()
    BIN="$APP/WidthParity" PLIST="$APP/Info.plist"
fi
mkdir -p "$(dirname "$BIN")"
echo "Building WidthParity for $TARGET (tiled=$TILED) ..."
(cd "$WS" && "$BLOOD" build widthparity.main --release --target "$TARGET" --emit staticlib -o "$WS/libapp.a")
pids=()
for f in "$BK/mac/bloodkit_metal.m" "$BK/ios/bloodkit_uikit.m" "$BK/mac/bloodkit_audio.m" "$BK/mac/bloodkit_net.m" "$BK/mac/bloodkit_path.m" "$KIT/harness.m"; do
    xcrun --sdk "$SDK" clang -std=c23 -fobjc-arc -O2 -Wall -Wextra -Werror \
        "${FLAGS[@]}" -I"$BK/mac" -c "$f" -o "$WS/$(basename "$f" .m).o" &
    pids+=($!)
done
failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
[[ $failed == 0 ]] || exit 1
for f in UIKit Network Foundation Metal QuartzCore CoreText CoreGraphics ImageIO UniformTypeIdentifiers Security UserNotifications \
         LocalAuthentication AVFoundation AVFAudio CoreVideo CoreMedia IOSurface; do LINK+=(-framework "$f"); done
xcrun --sdk "$SDK" clang -fobjc-arc "${FLAGS[@]}" "$WS"/*.o "$WS/libapp.a" "${LINK[@]}" -o "$BIN"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleExecutable</key><string>WidthParity</string>
  <key>CFBundleName</key><string>WidthParity</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>BKTiledScroll</key><$TILED/>
  <!-- iPad windowed mode can reject programmatic orientation changes. -->
  <key>UIRequiresFullScreen</key><true/>
  <key>UILaunchScreen</key><dict/>
  <key>UISupportedInterfaceOrientations</key><array>
    <string>UIInterfaceOrientationPortrait</string><string>UIInterfaceOrientationPortraitUpsideDown</string>
    <string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string>
  </array>
  <key>UIApplicationSceneManifest</key><dict>
    <key>UIApplicationSupportsMultipleScenes</key><false/>
    <key>UISceneConfigurations</key><dict><key>UIWindowSceneSessionRoleApplication</key><array><dict>
      <key>UISceneConfigurationName</key><string>Default Configuration</string>
      <key>UISceneDelegateClassName</key><string>BKIOSSceneDelegate</string>
    </dict></array></dict>
  </dict>
</dict></plist>
PLIST
if [[ "$MAC" -eq 1 ]]; then plutil -insert LSUIElement -bool true "$PLIST"; fi
codesign --force --sign - "$APP"
if [[ -n "$BUILD" ]]; then
    mkdir -p "$BUILD"
    mv "$APP" "$BUILD/"
    echo "$BUILD/WidthParity.app"
    exit 0
fi
LOG="$WS/log"
if [[ $MAC == 1 ]]; then
    source "$ROOT/scripts/lib-catalyst.sh"
    run_catalyst "$APP" "$LOG" WIDTH_PARITY_ 35
else
    xcrun simctl install "$UDID" "$APP"
    INSTALLED=1
    xcrun simctl launch --terminate-running-process "$UDID" "$ID" --test-out "$LOG" >/dev/null
    for _ in $(seq 1 35); do
        grep -q '^WIDTH_PARITY_' "$LOG" 2>/dev/null && break
        sleep 1
    done
    cat "$LOG" || echo "The app wrote no log" >&2
    grep -q '^WIDTH_PARITY_PASS' "$LOG"
fi
