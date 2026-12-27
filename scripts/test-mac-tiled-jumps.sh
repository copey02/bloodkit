#!/usr/bin/env bash
# The Mac half of test-ios-tiled-jumps.sh: a real BloodKit app in the background, once with tiled scroll and once
# without, whose list jumps by 50,000 rows, scrolls to the top, changes size while far down and gets shorter in every way
# it can: by a search, on another page, under a sheet, while its window is hidden, from another window.
# Looks at the pixels of the tiles and at the row under each point, and checks that the app draws nothing at rest.
# It needs a free part of a display, about 60 pt square, and looks for one itself. Without one it ends with SKIPPED and 0;
# a fault that it does find is a failure in any case.
#   ./scripts/test-mac-tiled-jumps.sh [--ref REV] [--covered | --in-the-way]
#       --ref         tests BloodKit as it was at that commit (4155fc9 has the fault)
#       --covered     tests this test: a window of its own covers the list all the time, which must end with SKIPPED
#       --in-the-way  the same window stays where the list's opened: the list's moves aside, and all is checked
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REF=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --ref) REF="$2"; shift 2 ;;
        --covered) export BK_TILE_JUMPS_COVER=follows; shift ;;
        --in-the-way) export BK_TILE_JUMPS_COVER=stays; shift ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done
TMP_DIR="$(mktemp -d /tmp/bk_tile_jumps_mac.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache" # Blood rejects a cache inside the workspace
WS="$TMP_DIR/ws"

mkdir -p "$WS/tilejumps/src"
if [[ -n "$REF" ]]; then git -C "$ROOT" archive "$REF" bloodkit | tar -x -C "$WS"; else cp -R "$ROOT/bloodkit" "$WS/bloodkit"; fi
cp -R "$ROOT/scripts" "$WS/scripts"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "tilejumps"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
sed 's/rows100k/tilejumps/' "$ROOT/examples/rows100k/package.blood" > "$WS/tilejumps/package.blood"
cp "$ROOT/scripts/tiled-jumps/app.blood" "$WS/tilejumps/src/app.blood"
(cd "$WS" && ./scripts/build-mac.sh --app tilejumps --name TileJumpsMac --bundle-id dev.bloodkit.test.tilejumpsmac --out-dir "$WS/out")
xcrun --sdk macosx clang -target arm64-apple-macos14.0 -fobjc-arc -O2 -Wall -Wextra -Werror -dynamiclib "$ROOT/scripts/tiled-jumps/mac_harness.m" \
    -framework Cocoa -framework IOSurface -framework QuartzCore -o "$WS/harness.dylib"
BAD=0
SKIPPED=""
for tiled in 1 0; do
    echo "tiled scroll: $tiled"
    E=0
    BK_TILED_SCROLL=$tiled DYLD_INSERT_LIBRARIES="$WS/harness.dylib" "$WS/out/TileJumpsMac.app/Contents/MacOS/TileJumpsMac" --bk-background | tee "$WS/result.txt" || E=${PIPESTATUS[0]}
    WHY="$(sed -n 's/^TILE_JUMPS_SKIPPED //p' "$WS/result.txt")"
    if [[ $E == 77 && -n "$WHY" ]]; then SKIPPED="$WHY"; elif [[ $E != 0 ]]; then BAD=1; fi
done
if [[ $BAD == 0 && -n "$SKIPPED" ]]; then echo "SKIPPED: not all was checked, $SKIPPED"; fi
exit $BAD
