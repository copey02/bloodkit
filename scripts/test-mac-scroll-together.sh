#!/usr/bin/env bash
# When a page scrolls on the Mac, the text that BloodKit draws and the AppKit controls beside it must move as one.
# Windows in the background get the wheel, and pictures of them show whether what is drawn and what AppKit draws have moved
# equally far. Without the repair the text comes one to three refreshes after the controls.
#   1. the host alone: at 1x and 2x, two windows, a sheet, a popover, a window that changes size, at most two cheap scroll
#      frames a refresh, no older frame over or under the new one when frames go back to Metal after the scroll, a page
#      without controls that is on screen with the next refresh too, and nothing left of closed sheets and popovers
#   2. two real BloodKit apps: one that scrolls by itself with the low-level layer, and a declarative form, with tiled
#      scroll and without
#   ./scripts/test-mac-scroll-together.sh [--ref REV]     REV: tests BloodKit as it was at that commit (dec64af has the fault)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REF=""
if [[ "${1:-}" == "--ref" ]]; then REF="$2"; elif [[ $# -gt 0 ]]; then echo "unknown option: $1" >&2; exit 2; fi
BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"
TMP_DIR="$(mktemp -d /tmp/bk_scroll_together.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache" # Blood rejects a cache inside the workspace
WS="$TMP_DIR/ws"

mkdir -p "$WS/scrolllow/src" "$WS/scrollform/src"
if [[ -n "$REF" ]]; then git -C "$ROOT" archive "$REF" bloodkit | tar -x -C "$WS"; else cp -R "$ROOT/bloodkit" "$WS/bloodkit"; fi
cp -R "$ROOT/scripts" "$WS/scripts"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "scrolllow", "scrollform"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
sed 's/rows100k/scrollform/' "$ROOT/examples/rows100k/package.blood" > "$WS/scrollform/package.blood"
sed -e 's/rows100k/scrolllow/' -e 's/, "bk_ios_app_\*"//' "$ROOT/examples/rows100k/package.blood" > "$WS/scrolllow/package.blood"
cp "$ROOT/scripts/scroll-together/low.blood" "$WS/scrolllow/src/app.blood"
cp "$ROOT/scripts/scroll-together/form.blood" "$WS/scrollform/src/app.blood"
(cd "$WS" && BLOOD="$BLOOD" ./scripts/build-mac.sh --entry scrolllow.main --name ScrollLow --bundle-id dev.bloodkit.test.scrolllow --out-dir "$WS/out" \
    && BLOOD="$BLOOD" ./scripts/build-mac.sh --app scrollform --name ScrollForm --bundle-id dev.bloodkit.test.scrollform --out-dir "$WS/out")
xcrun --sdk macosx clang -target arm64-apple-macos14.0 -fobjc-arc -O2 -Wall -Wextra -Werror -dynamiclib "$ROOT/scripts/scroll-together/mac_harness.m" \
    -framework Cocoa -framework QuartzCore -o "$WS/harness.dylib"
xcrun --sdk macosx clang -target arm64-apple-macos14.0 -fobjc-arc -O2 -Wall -Wextra -Werror -Wno-c23-extensions -I"$WS/bloodkit/mac" \
    "$ROOT/scripts/scroll-together/host.m" "$WS/bloodkit/mac/bloodkit_metal.m" "$WS/bloodkit/mac/bloodkit_appkit.m" "$WS/bloodkit/mac/bloodkit_audio.m" \
    -framework Cocoa -framework Metal -framework QuartzCore -framework CoreText -framework CoreGraphics -framework CoreImage \
    -framework CoreVideo -framework IOSurface -framework AVFoundation -framework AudioToolbox -framework UniformTypeIdentifiers \
    -framework UserNotifications -framework ImageIO -framework CoreMedia -framework MediaPlayer -framework Security \
    -framework LocalAuthentication -o "$WS/host"
BAD=0
echo "the host alone"
E=0
"$WS/host" || E=$?
if [[ $E == 77 ]]; then echo "SKIPPED"; elif [[ $E != 0 ]]; then BAD=1; fi
check() { # name, app, tiled, left, middle
    local e=0
    echo "$1"
    BK_TOGETHER_LEFT=$4 BK_TOGETHER_MIDDLE=$5 BK_TILED_SCROLL=$3 DYLD_INSERT_LIBRARIES="$WS/harness.dylib" \
        "$WS/out/$2.app/Contents/MacOS/$2" --bk-background || e=$?
    if [[ $e == 77 ]]; then echo "SKIPPED"; elif [[ $e != 0 ]]; then BAD=1; fi
}
check "low-level app that scrolls by itself" ScrollLow 0 30 330
check "form" ScrollForm 0 30 330
check "form with tiled scroll" ScrollForm 1 30 330
exit $BAD
