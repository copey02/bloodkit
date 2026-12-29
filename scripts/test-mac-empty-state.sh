#!/usr/bin/env bash
# A real BloodKit app in the background, once with tiled scroll and once without: long text in the empty state of a page,
# an inspector, a page with other blocks and Settings, and section headers that don't fit in a list. Resizes and scrolls,
# and checks that nothing leaves its pane, that AppKit's buttons are below the text, and that VoiceOver reads each text once.
# The titles of sections are headings for VoiceOver, in lists and in the forms of a page, an inspector, a pushed page, a sheet,
# a cover and Settings.
#   ./scripts/test-mac-empty-state.sh [--ref REV] [--shots DIR]
#       --ref    tests BloodKit as it was at that commit (ed6f4a5 has the fault)
#       --shots  keeps a picture of the window at each stage
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
. "$(dirname "$0")/lib-test-harness.sh"
REF=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --ref) REF="$2"; shift 2 ;;
        --shots) mkdir -p "$2"; export BK_EMPTY_SHOTS="$(cd "$2" && pwd)"; shift 2 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done
test_harness_init bk_empty_state
WS="$TMP_DIR/ws"

mkdir -p "$WS/emptystate/src"
workspace_init "$WS" "$REF" emptystate
workspace_example_package "$WS" emptystate
cp "$ROOT/scripts/empty-state/app.blood" "$WS/emptystate/src/app.blood"
mac_driver_compile "$ROOT/scripts/empty-state/mac_harness.m" "$WS/harness.dylib" \
    -target arm64-apple-macos14.0 -framework IOSurface -framework QuartzCore & HARNESS=$!
(cd "$WS" && ./scripts/build-mac.sh --app emptystate --name EmptyState --bundle-id dev.bloodkit.test.emptystate --out-dir "$WS/out")
wait $HARNESS
BAD=0
for tiled in 1 0; do
    echo "tiled scroll: $tiled"
    BK_TILED_SCROLL=$tiled DYLD_INSERT_LIBRARIES="$WS/harness.dylib" "$WS/out/EmptyState.app/Contents/MacOS/EmptyState" --bk-background || BAD=1
done
exit $BAD
