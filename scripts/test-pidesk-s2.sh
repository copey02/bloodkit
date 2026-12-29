#!/usr/bin/env bash
# The small features for text, notifications, the detail and pictures, in a real app built with the ordinary build script:
# show_detail and toggle_detail, tabs and buttons that follow the inspector's edge (Mac) or stand in the navigation bar (iOS), bare and secret text areas, fields that pass Escape on, a list for what is being typed (with_lists, on_typed,
# text_replace, with_marks), show_pictures, open_notification_settings and notifications with buttons.
# The app stays in the background. No notification, System Settings page or secure input reaches the system.
#   ./scripts/test-pidesk-s2.sh          the Mac app
#   ./scripts/test-pidesk-s2.sh --ios    the iPhone host on this Mac (Mac Catalyst)
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d /tmp/bk_smalls.XXXXXX)"
ID=dev.bloodkit.test.smalls.mac
if [[ "${1:-}" == "--ios" ]]; then ID=dev.bloodkit.test.smalls.ios; fi
forget() { defaults delete "$ID" >/dev/null 2>&1 || true; } # drafts of an earlier run would come back
trap 'rm -rf "$TMP_DIR"; forget' EXIT
forget
# The app keeps what is typed in a form for its next start, and never a secret. The harness types into both.
drafts() {
    local kept; kept="$(defaults read "$ID" 2>/dev/null || true)"
    grep -q 'draft p/a/a/16/note' <<<"$kept" || { echo "BAD  the note's draft was not kept, so this proves nothing"; return 1; }
    if grep -Eq 'second line|16/key' <<<"$kept"; then echo "BAD  the secret was kept"; return 1; fi
    echo "ok   the note's draft is kept, the secret is not"
}
export BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-$TMP_DIR/blood-cache}" # Blood rejects a cache inside the workspace
WS="$TMP_DIR/ws"
mkdir -p "$WS/smalls/src"
cp -R "$ROOT/bloodkit" "$ROOT/scripts" "$WS/"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "smalls"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
cp "$ROOT/scripts/pidesk-s2/package.blood" "$WS/smalls/"
cp "$ROOT/scripts/pidesk-s2/app.blood" "$WS/smalls/src/"

if [[ "${1:-}" == "--ios" ]]; then
    source "$ROOT/scripts/lib-catalyst.sh"
    build_catalyst "$WS" smalls Smalls "$ID" "$ROOT/scripts/pidesk-s2/ios_harness.m"
    run_catalyst "$WS/Smalls.app" "$WS/log.txt" SMALLS_ 90
    drafts
    exit $?
fi

(cd "$WS" && ./scripts/build-mac.sh --app smalls --name Smalls --bundle-id "$ID" --out-dir "$WS/out")
xcrun --sdk macosx clang -target arm64-apple-macos14.0 -fobjc-arc -O2 -Wall -Wextra -Werror -dynamiclib "$ROOT/scripts/pidesk-s2/mac_harness.m" \
    -framework Cocoa -framework QuartzCore -framework UserNotifications -framework Carbon -o "$WS/harness.dylib"
DYLD_INSERT_LIBRARIES="$WS/harness.dylib" "$WS/out/Smalls.app/Contents/MacOS/Smalls" --bk-background 2>&1 | tee "$WS/log.txt"
grep -q '^SMALLS_PASS' "$WS/log.txt"
drafts
