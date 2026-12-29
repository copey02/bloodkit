#!/usr/bin/env bash
# An app with pictures in every place: rows, a grid, a form, a hero, the player bar, the sidebar. Their files come later, are
# replaced, are written over and go away while the app shows them, and the test looks at the window's pixels. Also buttons
# side by side, fitted pictures and the progress of the player bar being dragged.
#   ./scripts/test-player.sh          the Mac app, in the background
#   ./scripts/test-player.sh --ios    the iPhone app, on this Mac (Mac Catalyst)
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d /tmp/bk_player.XXXXXX)"; TMP_DIR="$(cd "$TMP_DIR" && pwd -P)"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache" # Blood rejects a cache inside the workspace
WS="$TMP_DIR/ws"
mkdir -p "$WS/player/src"
cp -R "$ROOT/bloodkit" "$ROOT/scripts" "$WS/"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "player"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
cp "$ROOT/scripts/player/package.blood" "$WS/player/"
cp "$ROOT/scripts/player/app.blood" "$WS/player/src/"

if [[ "${1:-}" == "--ios" ]]; then
    source "$ROOT/scripts/lib-catalyst.sh"
    build_catalyst "$WS" player PlayerTest dev.bloodkit.test.player "$ROOT/scripts/player/ios_harness.m"
    run_catalyst "$WS/PlayerTest.app" "$WS/log.txt" PLAYER_ 120 --pics "$WS/a/b/pics"
    mkdir "$WS/warning"
    run_catalyst "$WS/PlayerTest.app" "$WS/warning.txt" PLAYER_ 35 --pics "$WS/warning" --bk-tiled-scroll --test-warning
    exit $?
fi

(cd "$WS" && ./scripts/build-mac.sh --app player --name PlayerTest --bundle-id dev.bloodkit.test.player --out-dir "$WS/out")
xcrun --sdk macosx clang -target arm64-apple-macos14.0 -fobjc-arc -O2 -Wall -Wextra -Werror -dynamiclib "$ROOT/scripts/player/mac_harness.m" \
    -framework Cocoa -framework QuartzCore -o "$WS/harness.dylib"
DYLD_INSERT_LIBRARIES="$WS/harness.dylib" "$WS/out/PlayerTest.app/Contents/MacOS/PlayerTest" --bk-background --pics "$WS/a/b/pics" 2>&1 | tee "$WS/log.txt"
grep -q '^PLAYER_PASS' "$WS/log.txt"
