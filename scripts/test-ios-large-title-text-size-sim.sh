#!/usr/bin/env bash
# A page with a large title and nothing that scrolls, while the text size changes (on Mac Catalyst it cannot): the navigation
# bar must be as high as UIKit asks for, or the title is cut, and the app must draw its page for the new size.
# Takes a booted iPhone that stands upright: on its side a page has no large title.
# It changes the simulator's text size and sets it back. Takes about half a minute.
#   ./scripts/test-ios-large-title-text-size-sim.sh --udid UDID [--ref REV]     --ref tests BloodKit as it was at that commit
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
ID=dev.bloodkit.test.largetitletextsize
# Without a size to give back, nothing may be changed. Xcode 27.2 reports Small and extra-Small with a capital S.
WAS="$(xcrun simctl ui "$UDID" content_size)" || WAS=""
case "$WAS" in
    extra-[Ss]mall|[Ss]mall|medium|large|extra-large|extra-extra-large|extra-extra-extra-large) ;;
    accessibility-medium|accessibility-large|accessibility-extra-large) ;;
    accessibility-extra-extra-large|accessibility-extra-extra-extra-large) ;;
    *) echo "error: cannot read the text size of $UDID (got '$WAS'), so it was left as it is" >&2; exit 1 ;;
esac
T="$(mktemp -d /tmp/bk_large_title_text_size.XXXXXX)"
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
mkdir -p "$WS/largetitletextsize/src"
cp -R "$ROOT/scripts" "$ROOT/assets" "$WS/"
if [[ -n "$REF" ]]; then git -C "$ROOT" archive "$REF" bloodkit | tar -x -C "$WS"; else cp -R "$ROOT/bloodkit" "$WS/bloodkit"; fi
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "largetitletextsize"]\n}\n' "$("$ROOT/scripts/workspace-toolchain.sh")" > "$WS/workspace.blood"
sed 's/rows100k/largetitletextsize/' "$ROOT/examples/rows100k/package.blood" > "$WS/largetitletextsize/package.blood"
cp "$ROOT/scripts/large-title-text-size/app.blood" "$WS/largetitletextsize/src/"
(cd "$WS" && ./scripts/build-ios.sh --app largetitletextsize --name LargeTitleTextSize --bundle-id $ID --sim) > "$T/build.txt" 2>&1 || { cat "$T/build.txt" >&2; exit 1; }
xcrun --sdk iphonesimulator clang -target arm64-apple-ios17.4-simulator -fobjc-arc -Wall -dynamiclib "$ROOT/scripts/large-title-text-size/harness.m" \
    -framework UIKit -framework Foundation -o "$T/harness.dylib"
codesign --force --sign - "$T/harness.dylib" 2>/dev/null
xcrun simctl install "$UDID" "$WS/build/ios-sim/LargeTitleTextSize.app"
INSTALLED=1

LARGEST=accessibility-extra-extra-extra-large
# start LOG: a new app
start() {
    : > "$1"
    SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$T/harness.dylib" \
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
    cat "$1" >&2; echo "LARGE_TITLE_TEXT_SIZE_FAIL: the app did not measure" >&2; return 1
}
size() { xcrun simctl ui "$UDID" content_size "$1"; }
FAILED=0
fits() { # WHAT MEASURED
    local bar wanted cut drawn size
    read -r _ bar _ wanted _ cut _ drawn _ size <<< "$2"
    if [[ "$bar" == "$wanted" && "$cut" == 0 && "$drawn" == "$size" ]]; then echo "ok   $1: $2"; else echo "FAIL $1: $2"; FAILED=1; fi
}

size large;    start "$T/log"; LARGE="$(measured "$T/log" 1)"
[[ "$LARGE" == *"cut -1 "* ]] && { echo "error: no large title. Turn the iPhone upright, or close the iPhone Duo" >&2; exit 2; }
fits "launched at large" "$LARGE"
size $LARGEST; fits "large to largest" "$(measured "$T/log" 2)"
size large;    fits "largest to large" "$(measured "$T/log" 3)"
size $LARGEST; start "$T/log"; LARGEST_FRESH="$(measured "$T/log" 1)"; fits "launched at largest" "$LARGEST_FRESH"
[[ "${LARGE#* wanted }" != "${LARGEST_FRESH#* wanted }" ]] || { echo "LARGE_TITLE_TEXT_SIZE_FAIL: both sizes look the same"; exit 1; }
[[ "$FAILED" -eq 0 ]] || { echo "LARGE_TITLE_TEXT_SIZE_FAIL"; exit 1; }
echo "LARGE_TITLE_TEXT_SIZE_PASS"
