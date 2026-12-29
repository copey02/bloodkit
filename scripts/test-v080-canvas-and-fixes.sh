#!/usr/bin/env bash
# Canvases that take a page, a pushed page, the inspector and a cover in a real app built with the ordinary build script:
# pictures, buttons and drags on them, and no frames at rest. On the Mac also an inspector that stays as it was left
# (keep_detail) and that ends open however its slide is turned round, and Cmd+C for drawn text while a text area, a field or
# the sidebar has the keyboard. On both, what is copied without a window doesn't reach the system's clipboard.
# The app stays in the background. Its clipboard is the test's own.
#   ./scripts/test-v080-canvas-and-fixes.sh          the Mac app
#   ./scripts/test-v080-canvas-and-fixes.sh --ios    the iPhone host on this Mac (Mac Catalyst)
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
unset BK_TEST_CLIPBOARD
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/scripts/v080-canvas-and-fixes"
TMP_DIR="$(mktemp -d /tmp/bk_studio.XXXXXX)"
WS="$TMP_DIR/ws"
ID=dev.bloodkit.test.studio.mac
PARTS=(kept,turns player tall,cover copying) # side by side, each in a copy of the app with settings of its own
if [[ "${1:-}" == "--ios" ]]; then ID=dev.bloodkit.test.studio.ios PARTS=(); fi
forget() { # an earlier run's window would come back
    local part
    for part in "" ${PARTS[@]+"${PARTS[@]/#/.}"}; do defaults delete "$ID${part//,/-}" >/dev/null 2>&1 || true; done
}
trap 'rm -rf "$TMP_DIR"; forget' EXIT
forget
export BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-$TMP_DIR/blood-cache}" # Blood rejects a cache inside the workspace
mkdir -p "$WS/studio/src"
cp -R "$ROOT/bloodkit" "$ROOT/scripts" "$WS/"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "studio"]\n}\n' "$("$ROOT/scripts/workspace-toolchain.sh")" > "$WS/workspace.blood"
cp "$SRC/package.blood" "$WS/studio/"
cp "$SRC/app.blood" "$WS/studio/src/"

# The clipboard of a process without a window, on the host that $1 names
clipboard_test() {
    local sdk fw out="$TMP_DIR/clipboard-$1" flags=()
    sdk="$(xcrun --sdk macosx --show-sdk-path)"
    if [[ "$1" == ios ]]; then
        flags=(-target arm64-apple-ios17.4-macabi -isystem "$sdk/System/iOSSupport/usr/include" -iframework "$sdk/System/iOSSupport/System/Library/Frameworks"
               -L"$sdk/System/iOSSupport/usr/lib" -framework UIKit)
    else
        flags=(-framework AppKit)
    fi
    for fw in Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVFAudio \
              UniformTypeIdentifiers UserNotifications ImageIO CoreMedia CoreVideo Security LocalAuthentication; do flags+=(-framework "$fw"); done
    xcrun --sdk macosx clang -std=c23 -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions -I"$ROOT/bloodkit/mac" -I"$ROOT/bloodkit" \
        "$SRC/clipboard.m" "$ROOT/bloodkit/mac/bloodkit_metal.m" "$ROOT/bloodkit/mac/bloodkit_audio.m" "${flags[@]}" -o "$out"
    "$out"
    BK_TEST_CLIPBOARD=1 "$out"
}

if [[ "${1:-}" == "--ios" ]]; then
    clipboard_test ios > "$TMP_DIR/clipboard.log" 2>&1 & clip=$!
    source "$ROOT/scripts/lib-catalyst.sh"
    build_catalyst "$WS" studio Studio "$ID" "$SRC/ios_harness.m"
    result=0
    run_catalyst "$WS/Studio.app" "$WS/log.txt" STUDIO_ 90 || result=$?
    wait "$clip" || result=1
    cat "$TMP_DIR/clipboard.log"
    exit "$result"
fi

clipboard_test mac > "$TMP_DIR/clipboard.log" 2>&1 & clip=$!
xcrun --sdk macosx clang -target arm64-apple-macos14.0 -fobjc-arc -O2 -Wall -Wextra -Werror -dynamiclib "$SRC/mac_harness.m" \
    -framework Cocoa -framework Metal -framework QuartzCore -framework ImageIO -o "$WS/harness.dylib" & harness=$!
(cd "$WS" && ./scripts/build-mac.sh --app studio --name Studio --bundle-id "$ID" --out-dir "$WS/out")
wait "$harness"
# A red picture for cv.image
/usr/bin/python3 - "$WS/art.png" <<'PY'
import struct, sys, zlib
chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
rows = (b"\0" + b"\xe0\x20\x20" * 64) * 64
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 64, 64, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
PY
pids=()
for part in "${PARTS[@]}"; do
    name="${part//,/-}" app="$TMP_DIR/${part//,/-}/Studio.app"
    mkdir -p "$TMP_DIR/$name"
    cp -R "$WS/out/Studio.app" "$app"
    plutil -replace CFBundleIdentifier -string "$ID.$name" "$app/Contents/Info.plist"
    codesign --force --sign - "$app" 2>/dev/null
    BK_ONLY="$part" BK_ART="$WS/art.png" DYLD_INSERT_LIBRARIES="$WS/harness.dylib" "$app/Contents/MacOS/Studio" --bk-background > "$TMP_DIR/$name.log" 2>&1 &
    pids+=($!)
done
result=0
for i in "${!PARTS[@]}"; do
    wait "${pids[$i]}" || result=1
    echo "-- ${PARTS[$i]}"
    cat "$TMP_DIR/${PARTS[$i]//,/-}.log"
    grep -q '^STUDIO_PASS' "$TMP_DIR/${PARTS[$i]//,/-}.log" || result=1
done
wait "$clip" || result=1
echo "-- clipboard"
cat "$TMP_DIR/clipboard.log"
[[ $result == 0 ]] && echo V080_CANVAS_PASS || echo V080_CANVAS_FAIL
exit "$result"
