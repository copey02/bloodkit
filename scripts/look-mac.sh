#!/bin/bash
# Behind `bk look mac`: builds the app, starts it in the background, and puts light and dark, narrow and wide side by side in
# one labeled PNG. The window stays behind the others, takes no focus, and the app gets an empty home folder, so it reads and
# writes none of your data. Needs no Screen Recording permission.
#
#   ./scripts/look-mac.sh --app examples/log --name Log --bundle-id dev.bloodkit.log [--scene NAME] [--out FILE.png] [--baseline DIR]
#                         [--surface main|sheet|popover]
#
# --surface sheet or popover shows that one alone, light and dark, for a scene that opens it. It has the same size over every
# window, so there are two pictures and not four.
#
# With --record it shows how the app moves instead: see look_record.py.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
die() { echo "bk look: $1" >&2; exit 1; }
misuse() { echo "bk look: $1" >&2; echo "Run 'bk look --help' to see how to use it." >&2; exit 2; }

for arg in "$@"; do
    case "$arg" in --record|--record=*) exec /usr/bin/python3 -B "$ROOT/scripts/look_record.py" "$@" ;; esac
done

NAME=BloodKitApp SCENE="" SURFACE=main OUT="" OUT_ROOT="$ROOT/build" BASE="" RELEASE=0 BUILD=()
while [[ $# -gt 0 ]]; do
    if [[ "$1" == --release ]]; then RELEASE=1; shift; continue; fi
    case "$1" in
        --scene|--surface|--out|--out-dir|--baseline|--app|--entry|--name|--bundle-id|--accent)
            if [[ -z "${2:-}" || "$2" == --* ]]; then misuse "$1 requires a value."; fi
            if [[ "$2" == *[[:cntrl:]]* ]]; then misuse "$1 must not contain line breaks or other control characters."; fi ;;
        --act|--mp4|--mp4=*) misuse "$1 goes with --record." ;;
        *) misuse "it doesn't know '$1'." ;;
    esac
    case "$1" in
        --scene) SCENE="$2" ;;
        --surface)
            case "$2" in main|sheet|popover) SURFACE="$2" ;; *) misuse "--surface is main, sheet or popover, not '$2'." ;; esac ;;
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

TOOL="$LOOK/contact-sheet" DYLIB="$LOOK/harness.dylib"
if [[ ! -x "$TOOL" || "$ROOT/scripts/contact-sheet.m" -nt "$TOOL" ]]; then
    xcrun --sdk macosx clang -fobjc-arc -O2 -Wall -Wextra -Werror "$ROOT/scripts/contact-sheet.m" -o "$TOOL" \
        -framework Foundation -framework CoreGraphics -framework CoreText -framework ImageIO & TOOL_PID=$!
fi
if [[ ! -f "$DYLIB" || "$ROOT/scripts/look/mac_harness.m" -nt "$DYLIB" ]]; then
    xcrun --sdk macosx clang -fobjc-arc -O2 -Wall -Wextra -Werror -dynamiclib "$ROOT/scripts/look/mac_harness.m" -o "$DYLIB" \
        -framework Cocoa -framework QuartzCore & DYLIB_PID=$!
fi
BUILT=0; "$ROOT/scripts/build-mac.sh" "${BUILD[@]}" --out-dir "$LOOK" > "$LOOK/build.log" 2>&1 || BUILT=1
if [[ -n "${TOOL_PID:-}" ]]; then wait "$TOOL_PID" || die "contact-sheet.m doesn't compile."; fi
if [[ -n "${DYLIB_PID:-}" ]]; then wait "$DYLIB_PID" || die "mac_harness.m doesn't compile."; fi
if [[ "$BUILT" -ne 0 ]]; then
    cat "$LOOK/build.log" >&2
    die "the build failed."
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
BEFORE="$(front)" BUNDLE="$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")"
if [[ "$SURFACE" == main ]]; then
    POSES=(light-narrow:"Light · 700 wide":light:700x800 light-wide:"Light · 1280 wide":light:1280x900
           dark-narrow:"Dark · 700 wide":dark:700x800 dark-wide:"Dark · 1280 wide":dark:1280x900)
else
    POSES=("$SURFACE-light:Light · $SURFACE:light:1280x900@$SURFACE" "$SURFACE-dark:Dark · $SURFACE:dark:1280x900@$SURFACE")
fi
ASK=""
for POSE in "${POSES[@]}"; do ASK="$ASK ${POSE%%:*}:${POSE#*:*:}"; done
if [[ "$SURFACE" == main ]]; then set -- $ASK; ASK="$1 $3 $2 $4"; fi # a baseline was made in this order
CFFIXED_USER_HOME="$TMP/home" BK_BACKGROUND=1 BK_LOOK_FORCE_DRAW=1 BK_LOOK_DIR="$TMP/shots" DYLD_INSERT_LIBRARIES="$DYLIB" \
    BK_LOOK_POSES="${ASK# }" \
    "$BIN" > "$TMP/app.log" 2>&1 & PID=$!
STOLEN=0
LIMIT=$((SECONDS + 90)) TURN=0
while kill -0 "$PID" 2>/dev/null && [[ "$SECONDS" -lt "$LIMIT" ]]; do
    # Asking for the app in front starts two programs, so not in each turn
    if (( TURN++ % 5 == 0 )) && [[ "$(front)" == *"$BUNDLE"* ]]; then STOLEN=1; fi
    sleep 0.02
done
if kill -0 "$PID" 2>/dev/null; then die "$NAME did not finish its poses in time."; fi
RC=0; wait "$PID" || RC=$?
PID=""
grep '^bk look:' "$TMP/app.log" >&2 || true
[[ "$RC" -eq 0 ]] || { tail -20 "$TMP/app.log" >&2; die "$NAME ended with exit code $RC."; }
[[ "$STOLEN" -eq 0 ]] || die "$NAME came to the front."

if grep -q ' with a sheet$' "$TMP/app.log"; then echo "bk look: note: a sheet is open, which these pictures of the window leave out. --surface sheet shows it." >&2; fi

SHEET=() LOOKS=()
for POSE in "${POSES[@]}"; do "$TOOL" --unlit "$TMP/shots/${POSE%%:*}.png" & LOOKS+=($!); done
for I in "${!POSES[@]}"; do
    POSE="${POSES[$I]}" TITLE="${POSES[$I]#*:}"
    TITLE="${TITLE%%:*}"
    if wait "${LOOKS[$I]}"; then echo "bk look: WARNING: $TITLE: nothing is drawn." >&2; fi
    SHEET+=("$TITLE" "$TMP/shots/${POSE%%:*}.png")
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
