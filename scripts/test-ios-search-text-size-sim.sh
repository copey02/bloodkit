#!/usr/bin/env bash
# The search field of an iPad page while the text size changes (on Mac Catalyst it cannot): the navigation bar must be as high
# as in an app that starts with that size, larger and smaller, and a list that is scrolled down must stay where it is.
# It changes the simulator's text size and sets it back. Takes about half a minute.
#   ./scripts/test-ios-search-text-size-sim.sh --udid UDID [--ref REV]     --ref tests BloodKit as it was at that commit
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UDID="" REF=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --udid) UDID="${2:-}"; shift 2 ;;
        --ref) REF="${2:-}"; shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done
[[ -n "$UDID" ]] || { echo "usage: $0 --udid UDID [--ref REV]" >&2; exit 2; }
# An iPhone hides the field until the page is pulled down.
[[ "$(xcrun simctl getenv "$UDID" SIMULATOR_MODEL_IDENTIFIER)" == iPad* ]] || { echo "error: $UDID is not a booted iPad simulator" >&2; exit 2; }
ID=dev.bloodkit.test.searchtextsize
# Without a size to give back, nothing may be changed. Xcode 27.2 reports Small and extra-Small with a capital S.
WAS="$(xcrun simctl ui "$UDID" content_size)" || WAS=""
case "$WAS" in
    extra-[Ss]mall|[Ss]mall|medium|large|extra-large|extra-extra-large|extra-extra-extra-large) ;;
    accessibility-medium|accessibility-large|accessibility-extra-large) ;;
    accessibility-extra-extra-large|accessibility-extra-extra-extra-large) ;;
    *) echo "error: cannot read the text size of $UDID (got '$WAS'), so it was left as it is" >&2; exit 1 ;;
esac
T="$(mktemp -d /tmp/bk_search_text_size.XXXXXX)"
INSTALLED=0
cleanup() {
    local rc=$?
    if ! xcrun simctl ui "$UDID" content_size "$WAS"; then
        echo "error: could not restore the text size $WAS on $UDID" >&2
        if [[ "$rc" -eq 0 ]]; then rc=1; fi
    fi
    if [[ "$INSTALLED" -eq 1 ]]; then
        xcrun simctl terminate "$UDID" $ID >/dev/null 2>&1 || true
        xcrun simctl uninstall "$UDID" $ID >/dev/null 2>&1 || true
    fi
    rm -rf "$T"
    exit "$rc"
}
trap cleanup EXIT
export BLOOD_CACHE_DIR="$T/blood-cache"

# A workspace of its own with the test app
WS="$T/ws"
mkdir -p "$WS/searchtextsize/src"
cp -R "$ROOT/scripts" "$ROOT/assets" "$WS/"
if [[ -n "$REF" ]]; then git -C "$ROOT" archive "$REF" bloodkit | tar -x -C "$WS"; else cp -R "$ROOT/bloodkit" "$WS/bloodkit"; fi
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "searchtextsize"]\n}\n' "$("$ROOT/scripts/workspace-toolchain.sh")" > "$WS/workspace.blood"
sed 's/rows100k/searchtextsize/' "$ROOT/examples/rows100k/package.blood" > "$WS/searchtextsize/package.blood"
cp "$ROOT/scripts/search-text-size/app.blood" "$WS/searchtextsize/src/"
(cd "$WS" && ./scripts/build-ios.sh --app searchtextsize --name SearchTextSize --bundle-id $ID --sim) > "$T/build.txt" 2>&1 || { cat "$T/build.txt" >&2; exit 1; }
xcrun --sdk iphonesimulator clang -target arm64-apple-ios17.4-simulator -fobjc-arc -Wall -dynamiclib "$ROOT/scripts/search-text-size/harness.m" \
    -framework UIKit -framework Foundation -o "$T/harness.dylib"
codesign --force --sign - "$T/harness.dylib" 2>/dev/null
xcrun simctl install "$UDID" "$WS/build/ios-sim/SearchTextSize.app"
INSTALLED=1

LARGEST=accessibility-extra-extra-extra-large
# start LOG [Y]: a new app, scrolled down to Y
start() {
    : > "$1"
    SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$T/harness.dylib" SIMCTL_CHILD_SCROLL_TO="${2:-0}" \
        xcrun simctl launch --terminate-running-process --console "$UDID" $ID >> "$1" 2>&1 &
}
# measured LOG N: the Nth thing it measures, without the name of the size
measured() {
    for _ in $(seq 1 100); do
        if [[ "$(grep -ac '^MEASURED ' "$1" || true)" -ge "$2" ]]; then
            grep -a '^MEASURED ' "$1" | sed -n "$2p" | tr -d '\r' | cut -d' ' -f3-
            return
        fi
        sleep 0.2
    done
    cat "$1" >&2; echo "SEARCH_TEXT_SIZE_FAIL: the app did not measure" >&2; return 1
}
size() { xcrun simctl ui "$UDID" content_size "$1"; }
FAILED=0
same() { # WHAT WANTED GOT
    if [[ "$2" == "$3" ]]; then echo "ok   $1: $3"; else echo "FAIL $1: $3, not $2"; FAILED=1; fi
}

size $LARGEST; start "$T/log"; LARGEST_FRESH="$(measured "$T/log" 1)"
size large;    start "$T/log"; LARGE_FRESH="$(measured "$T/log" 1)"
[[ "$LARGEST_FRESH" != "$LARGE_FRESH" ]] || { echo "SEARCH_TEXT_SIZE_FAIL: both sizes look the same"; exit 1; }
size $LARGEST; same "at the top, large to largest" "$LARGEST_FRESH" "$(measured "$T/log" 2)"
size large;    same "at the top, largest to large" "$LARGE_FRESH" "$(measured "$T/log" 3)"

start "$T/log" 1000; DOWN="$(measured "$T/log" 1)"
[[ "$DOWN" == *"offset 1000" ]] || { echo "SEARCH_TEXT_SIZE_FAIL: the list did not scroll: $DOWN"; exit 1; }
size $LARGEST; same "scrolled down, large to largest" "$DOWN" "$(measured "$T/log" 2)"
size large;    same "scrolled down, largest to large" "$DOWN" "$(measured "$T/log" 3)"
[[ "$FAILED" -eq 0 ]] || { echo "SEARCH_TEXT_SIZE_FAIL"; exit 1; }
echo "SEARCH_TEXT_SIZE_PASS"
