#!/usr/bin/env bash
# Moves the lists of a real BloodKit app (UIKit host, once with tiled scroll and once without) by a long way, in
# every way an app can, and looks at the pixels of the tiles on screen: status-bar tap after hard flicks, jumps,
# animated scrolls, a search that shortens the list, another tab and back, a pushed page and back, the background
# and back, a list that gets shorter in each of these places, turning, split view.
#
#   ./scripts/test-ios-tiled-jumps.sh                 on the booted iPhone, iPhone Duo or iPad simulator
#   ./scripts/test-ios-tiled-jumps.sh --udid UDID     on that simulator
#   ./scripts/test-ios-tiled-jumps.sh --mac           on this Mac without a simulator (Mac Catalyst, in the background)
#                                                     (about a minute and a half; --pages takes less than one)
#   ... --pages            instead, delete rows, and move between lists and forms, empty states, sheets, tabs, light and dark, the
#                          background and split view, with tiles on and then off: no blank, stale or wrongly coloured page,
#                          and (--mac) no keyboard over the field that is typed in
#   ... --kit DIR          another app and another test: scripts/DIR/app.blood and scripts/DIR/harness.m (test-ios-varied-rows.sh)
#   ... --refresh          instead, pull pages of every kind down with a finger, with tiles and without: the app is told once,
#                          the system's spinner stays while the app loads and sleeps, and leaves as UIKit's does
#   ... --sections         instead, a list with 100 sections of 300 rows: jumps, flicks, rows that come and go in the middle,
#                          one section left, larger text, no work without a new tile, and the readout of the scroll log
#   ... --top              instead, send pages back to their top, by the app and by a second tap on the current tab: they stop
#                          there in one move, with the large title open
#   ... --delete           instead, delete rows of a list in sections: all rows, headers and footers below go up once
#   ... --ref REV          test BloodKit as it was at that commit
#   ... --unfixed          the same for 4155fc9, which has the fault: exits 0 when the test DOES find blank tiles
#   ... --watch SECONDS    for jumps or --sections, keep checking every 2 s afterwards while you tap, fold or turn by hand
#   ... --out DIR          keep log.txt and the pictures there
#
# One copy of the app runs with tiles and one without. With --mac they run side by side, and there are two of each: a Mac
# window and one with the size, scale and safe areas of an iPhone 17 (--pages and --kit have the Mac window only, --refresh the iPhone-sized one). A simulator
# shows one app at a time, so they run after each other there.
#
# Each line says: strips = 72 pt bands of list on screen, no_tile = bands with no tile, no_text = bands whose
# tile holds no text, wrong_pixels = pixels that change when the same tiles are drawn again, wrong_rows = rows that
# VoiceOver doesn't find in their place, still_drawing = the app draws although nothing happens.
# The last line is TILE_JUMPS_PASS or TILE_JUMPS_FAIL.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"
UDID="" ; MAC=0 ; HALVES=() ; TEST=tiled-jumps ; REF="" ; WANT_FAIL=0 ; WATCH=0 ; OUT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --udid) UDID="$2"; shift 2 ;;
        --mac) MAC=1; shift ;;
        --pages) TEST=tiled-pages; shift ;;
        --kit) TEST="$2"; shift 2 ;;
        --refresh) TEST=pull-refresh; shift ;;
        --sections) TEST=tiled-sections; shift ;;
        --top) TEST=scroll-top; shift ;;
        --delete) TEST=swipe-delete; shift ;;
        --ref) REF="$2"; shift 2 ;;
        --unfixed) REF=4155fc9; WANT_FAIL=1; shift ;;
        --watch)
            [[ "${2:-}" =~ ^[0-9]{1,9}$ ]] || { echo "--watch needs a number of seconds." >&2; exit 2; }
            WATCH=$((10#$2)); shift 2 ;;
        --out) OUT="$2"; shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

if [[ "$MAC" -eq 0 && -z "$UDID" ]]; then
    UDID="$(xcrun simctl list devices booted | grep -Eo '[A-F0-9]{8}-([A-F0-9]{4}-){3}[A-F0-9]{12}' | head -n 1 || true)"
    [[ -n "$UDID" ]] || { echo "error: no booted iOS Simulator found (or use --mac)." >&2; exit 1; }
fi

ID=dev.bloodkit.test.tilejumps
TMP_DIR="$(mktemp -d /tmp/bk_tile_jumps.XXXXXX)"
APP_COPIES=()
if [[ "$MAC" -eq 1 ]]; then
    source "$ROOT/scripts/lib-catalyst.sh"
    trap 'exit 1' HUP INT TERM
fi
cleanup() {
    local copy
    if [[ "$MAC" -eq 0 ]]; then
        xcrun simctl terminate "$UDID" "$ID" >/dev/null 2>&1 || true
        xcrun simctl uninstall "$UDID" "$ID" >/dev/null 2>&1 || true
    elif [[ "${#APP_COPIES[@]}" -gt 0 ]]; then
        for copy in "${APP_COPIES[@]}"; do stop_catalyst_test "$copy" TileJumps; done
    fi
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache"
OUT="${OUT:-$TMP_DIR/out}"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"; rm -f "$OUT/log.txt"

# 1. A workspace of its own: BloodKit from here or from REF, and the test app.
WS="$TMP_DIR/ws"
mkdir -p "$WS/tilejumps/src"
if [[ -n "$REF" ]]; then
    git -C "$ROOT" archive "$REF" bloodkit | tar -x -C "$WS"
else
    cp -R "$ROOT/bloodkit" "$WS/bloodkit"
fi
BK="$WS/bloodkit"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "tilejumps"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
sed 's/rows100k/tilejumps/' "$ROOT/examples/rows100k/package.blood" > "$WS/tilejumps/package.blood"
sed 's/^namespace .*/namespace tilejumps/' "$ROOT/scripts/$TEST/app.blood" > "$WS/tilejumps/src/app.blood"
sips -s format png /System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericFolderIcon.icns --out "$TMP_DIR/art.png" >/dev/null
"$ROOT/scripts/gen-entry.sh" "$WS/tilejumps" tilejumps TileJumps "$ID" >/dev/null

# 2. Build it for the simulator, or for this Mac as a Catalyst app.
if [[ "$MAC" -eq 1 ]]; then
    TARGET=arm64-apple-ios17.4-macabi
    SDK=macosx
    IOS="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
    FLAGS=(-isystem "$IOS/usr/include" -iframework "$IOS/System/Library/Frameworks" -L "$IOS/usr/lib")
    cp "$BK/mac/shaders.metallib" "$BK/ios/shaders_ios.metallib"
    APP="$TMP_DIR/TileJumps.app"; BIN="$APP/Contents/MacOS/TileJumps"; PLIST="$APP/Contents/Info.plist"
else
    TARGET=arm64-apple-ios17.4-simulator
    SDK=iphonesimulator
    FLAGS=(-Wall)
    APP="$TMP_DIR/TileJumps.app"; BIN="$APP/TileJumps"; PLIST="$APP/Info.plist"
fi
mkdir -p "$(dirname "$BIN")"
echo "Building the test app from ${REF:-this copy} for $TARGET ..."
(cd "$WS" && "$BLOOD" build tilejumps.main --release --target "$TARGET" --emit staticlib -o "$TMP_DIR/libapp.a")
pids=()
for f in "$BK/mac/bloodkit_metal.m" "$BK/ios/bloodkit_uikit.m" "$BK/mac/bloodkit_audio.m" "$BK/mac/bloodkit_net.m" "$BK/mac/bloodkit_path.m" "$ROOT/scripts/$TEST/harness.m"; do
    xcrun --sdk "$SDK" clang -target "$TARGET" -std=c23 -fobjc-arc -O2 -Wno-deprecated-declarations -Wno-unused-command-line-argument \
        "${FLAGS[@]}" -I"$BK/mac" -c "$f" -o "$TMP_DIR/$(basename "$f" .m).o" &
    pids+=($!)
done
for p in "${pids[@]}"; do wait "$p"; done
FW=()
for f in UIKit Network Foundation Metal QuartzCore CoreText CoreGraphics ImageIO UniformTypeIdentifiers Security UserNotifications \
         LocalAuthentication AVFoundation AVFAudio CoreVideo CoreMedia IOSurface; do FW+=(-framework "$f"); done
# An older BloodKit, for --ref, was linked to these; a newer one loads them when it first needs them.
for f in SafariServices PhotosUI MediaPlayer; do
    if grep -q "^#import <$f/" "$BK/ios/bloodkit_uikit.m" "$BK/mac/bloodkit_audio.m"; then FW+=(-framework "$f"); fi
done
xcrun --sdk "$SDK" clang -target "$TARGET" -fobjc-arc -Wno-unused-command-line-argument "${FLAGS[@]}" "$TMP_DIR"/*.o "$TMP_DIR/libapp.a" "${FW[@]}" -Wl,-U,_bk_native_scroll_peek -o "$BIN"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>TileJumps</string>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleName</key><string>TileJumps</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>BKTiledScroll</key><true/>
  <key>UIBackgroundModes</key><array><string>audio</string></array>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UILaunchScreen</key><dict/>
  <key>UISupportedInterfaceOrientations</key><array>
    <string>UIInterfaceOrientationPortrait</string><string>UIInterfaceOrientationLandscapeLeft</string>
    <string>UIInterfaceOrientationLandscapeRight</string></array>
  <key>UIApplicationSceneManifest</key><dict>
    <key>UIApplicationSupportsMultipleScenes</key><false/>
    <key>UISceneConfigurations</key><dict><key>UIWindowSceneSessionRoleApplication</key><array><dict>
      <key>UISceneConfigurationName</key><string>Default Configuration</string>
      <key>UISceneDelegateClassName</key><string>BKIOSSceneDelegate</string>
    </dict></array></dict></dict>
</dict></plist>
EOF
if [[ "$MAC" -eq 1 ]]; then plutil -insert LSUIElement -bool true "$PLIST"; fi
codesign --force --sign - "$APP" 2>/dev/null

# 3. Run it. Each copy writes to a folder of its own until its last line.
if [[ "$TEST" != tiled-jumps ]]; then HALVES=(tiles "no tiles")
elif [[ "$MAC" -eq 1 ]]; then HALVES=(window "window, no tiles" iPhone "iPhone, no tiles")
else HALVES=(device "device, no tiles"); fi
if [[ "$WANT_FAIL" -eq 1 && "$TEST" == tiled-jumps ]]; then # the fault is in the tiles
    if [[ "$MAC" -eq 1 ]]; then HALVES=(window iPhone); else HALVES=(device); fi
fi
RESULT=TILE_JUMPS_
if [[ "$WATCH" -gt 0 && ( "$TEST" == tiled-jumps || "$TEST" == tiled-sections ) ]]; then
    RESULT=TILE_JUMPS_WATCH_
fi
start_half() { # NAME
    local args=(--tile-jumps-out "$OUT/$1" --tile-jumps-watch "$WATCH" -art "$TMP_DIR/art.png") copy
    [[ "$1" == *"no tiles" ]] && args+=(--tile-jumps-untiled "$OUT/tiles")
    [[ "$1" == iPhone* ]] && args+=(--tile-jumps-iphone 1)
    mkdir -p "$OUT/$1"
    rm -f "$OUT/$1/log.txt"
    if [[ "$MAC" -eq 0 ]]; then
        xcrun simctl launch --terminate-running-process "$UDID" "$ID" "${args[@]}" >/dev/null
        return
    fi
    # A bundle id for each copy, or macOS takes them for one app.
    copy="$TMP_DIR/$1.app"
    cp -R "$APP" "$copy"
    plutil -replace CFBundleIdentifier -string "$ID.$(echo "$1" | tr -d ' ,')$$" "$copy/Contents/Info.plist"
    codesign --force --sign - "$copy" 2>/dev/null
    APP_COPIES+=("$copy")
    start_catalyst_test "$copy" "${args[@]}"
}
wait_for_halves() {
    # One deadline for the copies running together. Wait for the verdict after
    # the final check has settled. Short sleeps also let TERM interrupt a watch.
    local half complete i
    for ((i=0; i<300+WATCH; i++)); do
        complete=1
        for half in "$@"; do
            grep -Eq "^${RESULT}(PASS|FAIL)(:|$)" "$OUT/$half/log.txt" 2>/dev/null || complete=0
        done
        if [[ "$complete" -eq 1 ]]; then return 0; fi
        sleep 1
    done
}
if [[ "$MAC" -eq 0 ]]; then xcrun simctl install "$UDID" "$APP"; fi
for h in "${HALVES[@]}"; do
    start_half "$h"
    [[ "$MAC" -eq 1 ]] || wait_for_halves "$h"
done
if [[ "$MAC" -eq 1 ]]; then wait_for_halves "${HALVES[@]}"; fi
GOOD=0; BAD=0; ENDED=0
for h in "${HALVES[@]}"; do
    log="$OUT/$h/log.txt"
    [[ -f "$log" ]] || { echo "The app wrote nothing ($h): did it start?"; continue; }
    grep -v '^TILE_JUMPS_' "$log" | sed -E "s/^(ok  |BAD ) /\1 $h, /" || true
    bad="$(grep -c '^BAD ' "$log" || true)"
    GOOD=$((GOOD + $(grep -c '^ok  ' "$log" || true))); BAD=$((BAD + bad))
    # --unfixed needs a real failed check. An incomplete log proves nothing.
    if grep -Eq "^${RESULT}FAIL(:|$)" "$log" && [[ "$bad" -eq 0 ]]; then
        echo "BAD  $h: the app reported a failure without a failed check"
        BAD=$((BAD + 1))
    elif grep -Eq "^${RESULT}(PASS|FAIL)(:|$)" "$log"; then
        ENDED=$((ENDED + 1))
    else
        echo "BAD  $h: the app did not get to the end"
        BAD=$((BAD + 1))
    fi
done
if [[ "$BAD" -eq 0 && "$ENDED" -eq "${#HALVES[@]}" ]]; then FOUND=0; WORD=PASS; else FOUND=1; WORD=FAIL; fi
echo "TILE_JUMPS_$WORD: $BAD of $((GOOD + BAD)) checks bad" | tee "$OUT/log.txt"

if [[ "$WANT_FAIL" -eq 1 ]]; then
    if [[ "$BAD" -gt 0 && "$ENDED" -eq "${#HALVES[@]}" ]]; then echo "OK: the test finds the fault in $REF"; exit 0; fi
    echo "The test does NOT find the fault in $REF" >&2; exit 1
fi
exit "$FOUND"
