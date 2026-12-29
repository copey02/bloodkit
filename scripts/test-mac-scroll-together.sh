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
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
. "$(dirname "$0")/lib-test-harness.sh"
REF=""
if [[ "${1:-}" == "--ref" ]]; then REF="$2"; elif [[ $# -gt 0 ]]; then echo "unknown option: $1" >&2; exit 2; fi
test_harness_init bk_scroll_together
BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"
WS="$TMP_DIR/ws"

mkdir -p "$WS/scrolllow/src" "$WS/scrollform/src"
workspace_init "$WS" "$REF" scrolllow scrollform
workspace_example_package "$WS" scrollform
sed -e 's/rows100k/scrolllow/' -e 's/, "bk_ios_app_\*"//' "$ROOT/examples/rows100k/package.blood" > "$WS/scrolllow/package.blood"
cp "$ROOT/scripts/scroll-together/low.blood" "$WS/scrolllow/src/app.blood"
cp "$ROOT/scripts/scroll-together/form.blood" "$WS/scrollform/src/app.blood"
(cd "$WS" && BLOOD="$BLOOD" ./scripts/build-mac.sh --entry scrolllow.main --name ScrollLow --bundle-id dev.bloodkit.test.scrolllow --out-dir "$WS/out" \
    && BLOOD="$BLOOD" ./scripts/build-mac.sh --app scrollform --name ScrollForm --bundle-id dev.bloodkit.test.scrollform --out-dir "$WS/out")
mac_driver_compile "$ROOT/scripts/scroll-together/mac_harness.m" "$WS/harness.dylib" \
    -target arm64-apple-macos14.0 -framework QuartzCore
mac_host_compile "$WS/host" "$ROOT/scripts/scroll-together/host.m" -target arm64-apple-macos14.0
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
