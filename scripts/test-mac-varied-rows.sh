#!/usr/bin/env bash
# A real BloodKit app in the background, once with tiled scroll and once without: a transcript of 100,000 lines, each as
# high as its text, a list and a table with pictures of 44 pt, a grid, and a list among other blocks. Scrolls, jumps,
# resizes, adds and removes rows, and lets the app scroll to a row in every way. No line may move under the reader.
#   ./scripts/test-mac-varied-rows.sh [--shots DIR]     --shots keeps a picture of the window at each stage
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "${1:-}" == "--shots" ]]; then mkdir -p "$2"; export BK_VARIED_SHOTS="$(cd "$2" && pwd)"; fi
TMP_DIR="$(mktemp -d /tmp/bk_varied_rows.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache" # Blood rejects a cache inside the workspace
WS="$TMP_DIR/ws"

mkdir -p "$WS/variedrows/src"
cp -R "$ROOT/bloodkit" "$WS/bloodkit"
cp -R "$ROOT/scripts" "$WS/scripts"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "variedrows"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
sed 's/rows100k/variedrows/' "$ROOT/examples/rows100k/package.blood" > "$WS/variedrows/package.blood"
cp "$ROOT/scripts/varied-rows/app.blood" "$WS/variedrows/src/app.blood"
(cd "$WS" && ./scripts/build-mac.sh --app variedrows --name VariedRows --bundle-id dev.bloodkit.test.variedrows --out-dir "$WS/out")
xcrun --sdk macosx clang -target arm64-apple-macos14.0 -fobjc-arc -O2 -Wall -Wextra -Werror -dynamiclib "$ROOT/scripts/varied-rows/mac_harness.m" \
    -framework Cocoa -framework IOSurface -framework QuartzCore -o "$WS/harness.dylib"
cp /System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericFolderIcon.icns "$WS/art.icns"
sips -s format png "$WS/art.icns" --out "$WS/art.png" >/dev/null
BAD=0
for tiled in 1 0; do
    echo "tiled scroll: $tiled"
    BK_TILED_SCROLL=$tiled DYLD_INSERT_LIBRARIES="$WS/harness.dylib" "$WS/out/VariedRows.app/Contents/MacOS/VariedRows" --bk-background -art "$WS/art.png" || BAD=1
done
exit $BAD
