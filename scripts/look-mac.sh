#!/bin/bash
# Behind `bk look mac`: builds the app, starts it in the background, and puts light and dark, narrow and wide side by side in
# one labeled PNG. The window stays behind the others, takes no focus, and the app gets an empty home folder, so it reads and
# writes none of your data. Needs no Screen Recording permission.
#
#   ./scripts/look-mac.sh --app examples/log --name Log --bundle-id dev.bloodkit.log [--scene NAME] [--out FILE.png] [--baseline DIR]
#
# With --record it shows how the app moves instead: see look_record.py.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
die() { echo "bk look: $1" >&2; exit 1; }
misuse() { echo "bk look: $1" >&2; echo "Run 'bk look --help' to see how to use it." >&2; exit 2; }

for arg in "$@"; do
    case "$arg" in --record|--record=*) exec /usr/bin/python3 -B "$ROOT/scripts/look_record.py" "$@" ;; esac
done

NAME=BloodKitApp SCENE="" OUT="" OUT_ROOT="$ROOT/build" BASE="" RELEASE=0 BUILD=()
while [[ $# -gt 0 ]]; do
    if [[ "$1" == --release ]]; then RELEASE=1; shift; continue; fi
    case "$1" in
        --scene|--out|--out-dir|--baseline|--app|--entry|--name|--bundle-id|--accent)
            if [[ -z "${2:-}" || "$2" == --* ]]; then misuse "$1 requires a value."; fi
            if [[ "$2" == *[[:cntrl:]]* ]]; then misuse "$1 must not contain line breaks or other control characters."; fi ;;
        --act|--mp4|--mp4=*) misuse "$1 goes with --record." ;;
        *) misuse "it doesn't know '$1'." ;;
    esac
    case "$1" in
        --scene) SCENE="$2" ;;
        --out) OUT="$2" ;;
        --out-dir) OUT_ROOT="$2" ;;
        --baseline) BASE="$2" ;;
        *) BUILD+=("$1" "$2"); if [[ "$1" == --name ]]; then NAME="$2"; fi ;;
    esac
    shift 2
done
case "$OUT_ROOT" in /*) ;; *) OUT_ROOT="$PWD/$OUT_ROOT" ;; esac
LOOK="$OUT_ROOT/look/mac"
OUT="${OUT:-$OUT_ROOT/look/contact-sheet-mac.png}"
[[ "$OUT" == *.png ]] || misuse "--out must name a .png file."
if [[ "$RELEASE" -eq 0 ]]; then BUILD+=(--dev); fi
mkdir -p "$LOOK/shots" "$(dirname "$OUT")"

if ! "$ROOT/scripts/build-mac.sh" "${BUILD[@]}" --out-dir "$LOOK" > "$LOOK/build.log" 2>&1; then
    cat "$LOOK/build.log" >&2
    die "the build failed."
fi
TOOL="$LOOK/contact-sheet" DYLIB="$LOOK/harness.dylib"
if [[ ! -x "$TOOL" || "$ROOT/scripts/contact-sheet.m" -nt "$TOOL" ]]; then
    xcrun --sdk macosx clang -fobjc-arc -O2 -Wall -Wextra -Werror "$ROOT/scripts/contact-sheet.m" -o "$TOOL" \
        -framework Foundation -framework CoreGraphics -framework CoreText -framework ImageIO
fi
if [[ ! -f "$DYLIB" || "$ROOT/scripts/look/mac_harness.m" -nt "$DYLIB" ]]; then
    xcrun --sdk macosx clang -fobjc-arc -O2 -Wall -Wextra -Werror -dynamiclib "$ROOT/scripts/look/mac_harness.m" -o "$DYLIB" -framework Cocoa
fi
echo "Built $NAME in ${SECONDS}s"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/bk_look.XXXXXX")"
PID=""
trap 'if [[ -n "$PID" ]]; then kill "$PID" 2>/dev/null || true; fi; rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home/Library" "$TMP/shots"
APP="$LOOK/$NAME.app"
BIN="$APP/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$APP/Contents/Info.plist")"
if [[ -n "$SCENE" ]]; then export BK_LOOK_SCENE="$SCENE"; else unset BK_LOOK_SCENE; fi
front() { lsappinfo info -only bundleid "$(lsappinfo front)" 2>/dev/null | sed -n 's/^ *"*[bB]undleI[Dd]"*="\(.*\)".*/\1/p' | head -n 1; }
BEFORE="$(front)"
CFFIXED_USER_HOME="$TMP/home" BK_BACKGROUND=1 BK_LOOK_FORCE_DRAW=1 BK_LOOK_DIR="$TMP/shots" DYLD_INSERT_LIBRARIES="$DYLIB" \
    BK_LOOK_POSES="light-narrow:light:700x800 dark-narrow:dark:700x800 light-wide:light:1280x900 dark-wide:dark:1280x900" \
    "$BIN" > "$TMP/app.log" 2>&1 & PID=$!
STOLEN=0
for _ in {1..600}; do
    if ! kill -0 "$PID" 2>/dev/null; then break; fi
    NOW="$(front)"
    if [[ "$NOW" == *"$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")"* ]]; then STOLEN=1; fi
    sleep 0.1
done
if kill -0 "$PID" 2>/dev/null; then die "$NAME did not finish its poses in time."; fi
RC=0; wait "$PID" || RC=$?
PID=""
grep '^bk look:' "$TMP/app.log" >&2 || true
[[ "$RC" -eq 0 ]] || { tail -20 "$TMP/app.log" >&2; die "$NAME ended with exit code $RC."; }
[[ "$STOLEN" -eq 0 ]] || die "$NAME came to the front."

SHEET=()
for POSE in light-narrow:"Light · 700 wide" light-wide:"Light · 1280 wide" dark-narrow:"Dark · 700 wide" dark-wide:"Dark · 1280 wide"; do
    SHOT="$TMP/shots/${POSE%%:*}.png"
    if "$TOOL" --unlit "$SHOT"; then echo "bk look: WARNING: ${POSE#*:}: nothing is drawn." >&2; fi
    SHEET+=("${POSE#*:}" "$SHOT")
done
"$TOOL" "$TMP/sheet.png" "$NAME${SCENE:+ · $SCENE}" 2 "${SHEET[@]}"
mv -f "$TMP/sheet.png" "$OUT"

# The first run fills the folder, and the next ones are compared with it.
CHANGED=0
if [[ -n "$BASE" ]]; then
    mkdir -p "$BASE" "$LOOK/diff"
    for SHOT in "$TMP"/shots/*.png; do
        POSE="${SHOT##*/}"
        if [[ ! -f "$BASE/$POSE" ]]; then cp "$SHOT" "$BASE/$POSE"; echo "$POSE: kept in $BASE"; continue; fi
        RC=0; RESULT="$("$TOOL" --diff "$BASE/$POSE" "$SHOT" "$LOOK/diff/$POSE")" || RC=$?
        [[ "$RC" -le 1 ]] || die "cannot compare $POSE."
        echo "$POSE: $RESULT"
        if [[ "$RC" -eq 1 ]]; then CHANGED=1; fi
    done
fi
rm -rf "$LOOK/shots"; mv "$TMP/shots" "$LOOK/shots"
echo "In front before: ${BEFORE:-unknown}, after: $(front)"
echo "Contact sheet: $OUT (${SECONDS}s)"
exit "$CHANGED"
