#!/usr/bin/env bash
# One app with everything at once: a page of blocks with two lists of rows as high as their text, the player bar, a sheet, a
# cover, Settings, a pushed page and an inspector whose controls all have the same ids, rows to drag, steps to undo, and a
# worker that never stops sending. The other tests look at one of these at a time.
#   ./scripts/test-together.sh [--shots DIR]    the Mac app, in the background, with tiles and without
#   ./scripts/test-together.sh --ios [--shots DIR]    the iPhone host on this Mac (Mac Catalyst), with tiles
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d /tmp/bk_together.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache" # Blood rejects a cache inside the workspace
WS="$TMP_DIR/ws"
mkdir -p "$WS/together/src"
cp -R "$ROOT/bloodkit" "$ROOT/scripts" "$WS/"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "together"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
cp "$ROOT/scripts/together/package.blood" "$WS/together/"
cp "$ROOT/scripts/together/app.blood" "$WS/together/src/"

IOS=0; SHOTS=""
while [[ $# -gt 0 ]]; do case "$1" in
    --ios) IOS=1; shift ;;
    --shots) mkdir -p "$2"; SHOTS="$(cd "$2" && pwd)"; shift 2 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
esac; done

if [[ $IOS == 1 ]]; then
    source "$ROOT/scripts/lib-catalyst.sh"
    build_catalyst "$WS" together Together dev.bloodkit.test.together "$ROOT/scripts/together/ios_harness.m"
    run_catalyst "$WS/Together.app" "$WS/log.txt" TOGETHER_ 240 ${SHOTS:+--shots "$SHOTS"}
    exit $?
fi
if [[ -n "$SHOTS" ]]; then export BK_TOGETHER_SHOTS="$SHOTS"; fi

(cd "$WS" && ./scripts/build-mac.sh --app together --name Together --bundle-id dev.bloodkit.test.together --out-dir "$WS/out")
xcrun --sdk macosx clang -target arm64-apple-macos14.0 -fobjc-arc -O2 -Wall -Wextra -Werror -dynamiclib "$ROOT/scripts/together/mac_harness.m" \
    -framework Cocoa -framework QuartzCore -o "$WS/harness.dylib"
BAD=0
for tiled in 1 0; do
    echo "tiled scroll: $tiled"
    BK_TILED_SCROLL=$tiled DYLD_INSERT_LIBRARIES="$WS/harness.dylib" "$WS/out/Together.app/Contents/MacOS/Together" --bk-background 2>&1 | tee "$WS/log.txt" || true
    grep -q '^TOGETHER_PASS' "$WS/log.txt" || BAD=1
done
exit $BAD
