#!/usr/bin/env bash
# Markdown, code and diffs in a real app built with the ordinary build script: selecting text across blocks, Edit > Copy, the
# services, links, Copy buttons, the header of a diff, find, text that streams in, and no frames at rest.
# The app stays in the background. The clipboard is the test's own, and no link leaves the app.
#   ./scripts/test-pidesk-s3-richtext.sh          the Mac app
#   ./scripts/test-pidesk-s3-richtext.sh --ios    the iPhone host on this Mac (Mac Catalyst)
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d /tmp/bk_richtext.XXXXXX)"
ID=dev.bloodkit.test.richtext.mac
if [[ "${1:-}" == "--ios" ]]; then ID=dev.bloodkit.test.richtext.ios; fi
forget() { defaults delete "$ID" >/dev/null 2>&1 || true; } # an earlier run's scroll position would come back
trap 'rm -rf "$TMP_DIR"; forget' EXIT
forget
export BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-$TMP_DIR/blood-cache}" # Blood rejects a cache inside the workspace
WS="$TMP_DIR/ws"
mkdir -p "$WS/richtext/src"
cp -R "$ROOT/bloodkit" "$ROOT/scripts" "$WS/"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "richtext"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
cp "$ROOT/scripts/pidesk-s3-richtext/package.blood" "$WS/richtext/"
cp "$ROOT/scripts/pidesk-s3-richtext/app.blood" "$WS/richtext/src/"

if [[ "${1:-}" == "--ios" ]]; then
    source "$ROOT/scripts/lib-catalyst.sh"
    build_catalyst "$WS" richtext RichText "$ID" "$ROOT/scripts/pidesk-s3-richtext/ios_harness.m"
    run_catalyst "$WS/RichText.app" "$WS/log.txt" RICHTEXT_ 90
    exit $?
fi

(cd "$WS" && ./scripts/build-mac.sh --app richtext --name RichText --bundle-id "$ID" --out-dir "$WS/out")
xcrun --sdk macosx clang -target arm64-apple-macos14.0 -fobjc-arc -O2 -Wall -Wextra -Werror -dynamiclib "$ROOT/scripts/pidesk-s3-richtext/mac_harness.m" \
    -framework Cocoa -framework Metal -framework QuartzCore -o "$WS/harness.dylib"
DYLD_INSERT_LIBRARIES="$WS/harness.dylib" "$WS/out/RichText.app/Contents/MacOS/RichText" --bk-background 2>&1 | tee "$WS/log.txt"
grep -q '^RICHTEXT_PASS' "$WS/log.txt"
