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
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REF=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --ref) REF="$2"; shift 2 ;;
        --shots) mkdir -p "$2"; export BK_EMPTY_SHOTS="$(cd "$2" && pwd)"; shift 2 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done
TMP_DIR="$(mktemp -d /tmp/bk_empty_state.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache" # Blood rejects a cache inside the workspace
WS="$TMP_DIR/ws"

mkdir -p "$WS/emptystate/src"
if [[ -n "$REF" ]]; then git -C "$ROOT" archive "$REF" bloodkit | tar -x -C "$WS"; else cp -R "$ROOT/bloodkit" "$WS/bloodkit"; fi
cp -R "$ROOT/scripts" "$WS/scripts"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "emptystate"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
sed 's/rows100k/emptystate/' "$ROOT/examples/rows100k/package.blood" > "$WS/emptystate/package.blood"
cp "$ROOT/scripts/empty-state/app.blood" "$WS/emptystate/src/app.blood"
xcrun --sdk macosx clang -target arm64-apple-macos14.0 -fobjc-arc -O2 -Wall -Wextra -Werror -dynamiclib "$ROOT/scripts/empty-state/mac_harness.m" \
    -framework Cocoa -framework IOSurface -framework QuartzCore -o "$WS/harness.dylib" & HARNESS=$!
(cd "$WS" && ./scripts/build-mac.sh --app emptystate --name EmptyState --bundle-id dev.bloodkit.test.emptystate --out-dir "$WS/out")
wait $HARNESS
BAD=0
for tiled in 1 0; do
    echo "tiled scroll: $tiled"
    BK_TILED_SCROLL=$tiled DYLD_INSERT_LIBRARIES="$WS/harness.dylib" "$WS/out/EmptyState.app/Contents/MacOS/EmptyState" --bk-background || BAD=1
done
exit $BAD
