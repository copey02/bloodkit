#!/usr/bin/env bash
# Opens albums and goes back with a finger, in every way UIKit has, and taps another cover at every moment of the way. The cover
# that was tapped must open, once, and the pages of the app must be those of UIKit (scripts/page-stack/harness.m).
#
#   ./scripts/test-ios-page-stack.sh               on the booted iPhone simulator
#   ./scripts/test-ios-page-stack.sh --udid UDID   on that simulator
#   ./scripts/test-ios-page-stack.sh --mac         on this Mac without one (Mac Catalyst, in the background)
#   ... --ref REV        test BloodKit as it was at that commit
#   ... --reference      the same finger on an app with UIKit alone, to see what it does
#   ... --only TEXT      only the cases with this in their name
#   ... --build-only D   only leave D/PageStack.app
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/scripts/lib-catalyst.sh"
UDID="" MAC=0 REF="" ARGS=() BUILD=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --udid) UDID="$2"; shift 2 ;;
        --mac) MAC=1; shift ;;
        --ref) REF="$2"; shift 2 ;;
        --reference) ARGS+=(-reference YES); shift ;;
        --only) ARGS+=(-only "$2"); shift 2 ;;
        --build-only) BUILD="$2"; shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done
ID=dev.bloodkit.test.pagestack
if [[ -n "$BUILD" ]]; then mkdir -p "$BUILD"; DIR="$(cd "$BUILD" && pwd)"; else
    DIR="$(mktemp -d /tmp/bk_page_stack.XXXXXX)"
    trap 'rm -rf "$DIR"; [[ "$MAC" -eq 1 || -z "$UDID" ]] || xcrun simctl uninstall "$UDID" "$ID" >/dev/null 2>&1 || true' EXIT
fi
if [[ "$MAC" -eq 0 && -z "$UDID" && -z "$BUILD" ]]; then
    UDID="$(xcrun simctl list devices booted | grep -Eo '[A-F0-9]{8}-([A-F0-9]{4}-){3}[A-F0-9]{12}' | head -n 1 || true)"
    [[ -n "$UDID" ]] || { echo "error: no booted iOS Simulator found (or use --mac)." >&2; exit 1; }
fi
KIT="$ROOT/bloodkit"
if [[ -n "$REF" ]]; then git -C "$ROOT" archive "$REF" bloodkit | tar -x -C "$DIR"; KIT="$DIR/bloodkit"; fi

APP="$DIR/PageStack.app"
rm -rf "$APP"
if [[ "$MAC" -eq 1 ]]; then
    SDK=macosx; SYS="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
    FLAGS=(-target arm64-apple-ios26.0-macabi -isystem "$SYS/usr/include" -iframework "$SYS/System/Library/Frameworks" -L"$SYS/usr/lib")
    BIN="$APP/Contents/MacOS/PageStack"; PLIST="$APP/Contents/Info.plist"; mkdir -p "$APP/Contents/MacOS"
else
    SDK=iphonesimulator; FLAGS=(-target arm64-apple-ios26.0-simulator)
    BIN="$APP/PageStack"; PLIST="$APP/Info.plist"; mkdir -p "$APP"
    cp "$KIT/ios/shaders_iossim.metallib" "$APP/"
fi
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleExecutable</key><string>PageStack</string>
  <key>CFBundleName</key><string>PageStack</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UILaunchScreen</key><dict/>
  <key>UIApplicationSceneManifest</key><dict>
    <key>UIApplicationSupportsMultipleScenes</key><false/>
    <key>UISceneConfigurations</key><dict><key>UIWindowSceneSessionRoleApplication</key><array><dict>
      <key>UISceneConfigurationName</key><string>Default Configuration</string>
      <key>UISceneDelegateClassName</key><string>BKIOSSceneDelegate</string>
    </dict></array></dict>
  </dict>
</dict></plist>
PLIST
FRAMEWORKS=()
for f in UIKit Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVFAudio AVKit AudioToolbox \
         UniformTypeIdentifiers UserNotifications ImageIO CoreMedia CoreVideo MediaPlayer Security LocalAuthentication CoreHaptics \
         SafariServices PhotosUI Photos StoreKit; do FRAMEWORKS+=(-framework "$f"); done
xcrun --sdk "$SDK" clang "${FLAGS[@]}" -std=gnu23 -fobjc-arc -O1 -Wall -Wno-deprecated-declarations -Wno-unused-command-line-argument \
    -I"$KIT/mac" -I"$ROOT/scripts/tiled-jumps" \
    "$ROOT/scripts/page-stack/harness.m" "$KIT/ios/bloodkit_uikit.m" "$KIT/mac/bloodkit_metal.m" "$KIT/mac/bloodkit_audio.m" \
    "${FRAMEWORKS[@]}" -o "$BIN"
codesign -s - -f "$APP" 2>/dev/null
if [[ -n "$BUILD" ]]; then echo "$APP"; exit 0; fi

LOG="$DIR/log"
run() {
    if [[ "$MAC" -eq 1 ]]; then
        run_catalyst_log "$APP" "$LOG" 1200 PAGE_STACK_PASS PAGE_STACK_FAIL \
            -log "$LOG" -ApplePersistenceIgnoreState YES "$@" ${ARGS[@]+"${ARGS[@]}"}
        return
    fi
    : > "$LOG"
    xcrun simctl install "$UDID" "$APP"
    xcrun simctl launch --terminate-running-process "$UDID" "$ID" -log "$LOG" ${ARGS[@]+"${ARGS[@]}"} >/dev/null
    for _ in $(seq 1 1200); do grep -q '^PAGE_STACK_' "$LOG" && break; sleep 1; done
    cat "$LOG"
    grep -q '^PAGE_STACK_PASS' "$LOG"
}
OK=0 CASES=0
count() { # the cases of the run that just ended
    local n
    n="$(sed -n 's/^PAGE_STACK_[A-Z]*: [0-9]* of \([0-9]*\).*/\1/p' "$LOG" 2>/dev/null | tail -n 1 || true)" # no log when the app never started
    CASES=$((CASES + ${n:-0}))
}
run -narrow YES || OK=1  # as narrow as a phone, then a split view with its columns beside each other
count
if [[ "$MAC" -eq 1 ]]; then run || OK=1; count; fi
# --only can match the cases of one width alone, but a name that matches none proves nothing.
if [[ "$CASES" -eq 0 ]]; then echo "No case ran: the app did not start, or no case has the text after --only in its name." >&2; OK=1; fi
exit "$OK"
