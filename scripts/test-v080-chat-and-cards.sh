#!/usr/bin/env bash
# A page of cards and a chat in a real app built with the ordinary build script: lazy cards with their menus and keys, a
# conversation that follows its end until it is scrolled, the button back, a composer that grows, completions, questions, find,
# copying across messages, and no frames at rest.
# The app stays in the background. The clipboard is the test's own.
#   ./scripts/test-v080-chat-and-cards.sh          the Mac app
#   ./scripts/test-v080-chat-and-cards.sh --ios    the iPhone host on this Mac (Mac Catalyst)
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d /tmp/bk_talk.XXXXXX)"
ID=dev.bloodkit.test.talk.mac
if [[ "${1:-}" == "--ios" ]]; then ID=dev.bloodkit.test.talk.ios; fi
forget() { defaults delete "$ID" >/dev/null 2>&1 || true; } # an earlier run's scroll position would come back
trap 'rm -rf "$TMP_DIR"; forget' EXIT
forget
export BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-$TMP_DIR/blood-cache}" # Blood rejects a cache inside the workspace
WS="$TMP_DIR/ws"
mkdir -p "$WS/talk/src"
cp -R "$ROOT/bloodkit" "$ROOT/scripts" "$WS/"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "talk"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
cp "$ROOT/scripts/v080-chat-and-cards/package.blood" "$WS/talk/"
cp "$ROOT/scripts/v080-chat-and-cards/app.blood" "$WS/talk/src/"

if [[ "${1:-}" == "--ios" ]]; then
    source "$ROOT/scripts/lib-catalyst.sh"
    build_catalyst "$WS" talk Talk "$ID" "$ROOT/scripts/v080-chat-and-cards/ios_harness.m"
    run_catalyst "$WS/Talk.app" "$WS/log.txt" TALK_ 90
    exit $?
fi

(cd "$WS" && ./scripts/build-mac.sh --app talk --name Talk --bundle-id "$ID" --out-dir "$WS/out")
xcrun --sdk macosx clang -target arm64-apple-macos14.0 -fobjc-arc -O2 -Wall -Wextra -Werror -dynamiclib "$ROOT/scripts/v080-chat-and-cards/mac_harness.m" \
    -framework Cocoa -framework Metal -framework QuartzCore -o "$WS/harness.dylib"
DYLD_INSERT_LIBRARIES="$WS/harness.dylib" "$WS/out/Talk.app/Contents/MacOS/Talk" --bk-background 2>&1 | tee "$WS/log.txt"
grep -q '^TALK_PASS' "$WS/log.txt"
