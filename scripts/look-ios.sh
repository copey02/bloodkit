#!/bin/bash
# Behind `bk look ios`: builds the app, starts it in the simulator, and puts it in light, dark and the largest
# text side by side in one labeled PNG. Needs nothing but Xcode. The simulator gets its own settings back.
#
#   ./scripts/look-ios.sh --app examples/log --name Log --bundle-id dev.bloodkit.log [--scene NAME] [--out FILE.png] [--baseline DIR]
#                         [--catalyst]
#
# --catalyst takes the same three pictures without a simulator: the app's iPhone host runs on this Mac (Mac Catalyst), behind
# the other windows, and starts in a second. It is for trying things out here, never for an app that ships, and it needs files
# that only the BloodKit repository has. It has no status bar, and bars and colors are a little different: a simulator has the
# last word.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
LARGEST=accessibility-extra-extra-extra-large

die() { echo "bk look: $1" >&2; exit 1; }
misuse() { echo "bk look: $1" >&2; echo "Run 'bk look --help' to see how to use it." >&2; exit 2; }

NAME=BloodKitApp SCENE="" OUT="" OUT_ROOT="$ROOT/build" PHONE="" DUO="" RELEASE=0 BASE="" CATALYST=0
APP_DIR="" ENTRY="" BUNDLE_ID="" KIT="$ROOT/bloodkit"  # what --catalyst builds from
BUILD=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --release) RELEASE=1; shift; continue ;;
        --catalyst) CATALYST=1; shift; continue ;;
        --background-audio) BUILD+=("$1"); shift; continue ;;
        --scene|--out|--out-dir|--udid|--duo-udid|--baseline)
            if [[ -z "${2:-}" || "$2" == --* ]]; then misuse "$1 requires a value."; fi
            # A line break could end up as an argument or a label of its own. Bash arguments never have a NUL.
            if [[ "$2" == *[[:cntrl:]]* ]]; then misuse "$1 must not contain line breaks or other control characters."; fi ;;
        --app|--entry|--name|--display-name|--bundle-id|--accent|--icon|--bloodkit-dir)
            [[ $# -ge 2 ]] || misuse "$1 requires a value."
            BUILD+=("$1" "$2") ;;
        --entitlements|--framework|--resource)  # also from the app's settings; the build script checks them
            if [[ -z "${2:-}" || "$2" == --* ]]; then misuse "$1 requires a value."; fi
            BUILD+=("$1" "$2") ;;
        *) misuse "it doesn't know '$1'." ;;
    esac
    case "$1" in
        --scene) SCENE="$2" ;;
        --out) OUT="$2" ;;
        --out-dir) OUT_ROOT="$2" ;;
        --udid|--duo-udid)
            [[ "$2" =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ ]] || misuse "$1 takes a simulator UDID, see 'bk doctor'."
            if [[ "$1" == --udid ]]; then PHONE="$2"; else DUO="$2"; fi ;;
        --name) NAME="$2" ;;
        --baseline) BASE="$2" ;;
        --app) APP_DIR="$2" ;;
        --entry) ENTRY="$2" ;;
        --bundle-id) BUNDLE_ID="$2" ;;
        --bloodkit-dir) KIT="$2" ;;
    esac
    shift 2
done
if [[ "$CATALYST" -eq 1 ]]; then
    [[ -z "$PHONE$DUO" ]] || misuse "--catalyst uses no simulator, so it takes no UDID."
    [[ -n "$APP_DIR" && -z "$ENTRY" ]] || misuse "--catalyst needs the app's folder: --app DIR, and no --entry."
    [[ -f "$ROOT/scripts/lib-catalyst.sh" && -f "$ROOT/scripts/gallery/catalyst_harness.m" ]] || die "--catalyst works only in the BloodKit repository."
fi
case "$OUT_ROOT" in /*) ;; *) OUT_ROOT="$PWD/$OUT_ROOT" ;; esac
LANE="${BK_LANE_ID:-}"
if [[ -n "$LANE" ]]; then
    [[ "$LANE" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || misuse "BK_LANE_ID must be letters, digits, dot, dash or underscore."
    export BLOOD_CACHE_DIR="${BK_LANE_CACHE_DIR:-$HOME/Library/Caches/bloodkit/lanes/$LANE/blood-cache}"
    LOOK="$OUT_ROOT/look/$LANE"
    HAVE_BUNDLE=0
    idx=0
    while [[ "$idx" -lt "${#BUILD[@]}" ]]; do
        if [[ "${BUILD[$idx]}" == "--bundle-id" && $((idx + 1)) -lt "${#BUILD[@]}" ]]; then
            BUILD[$((idx + 1))]="${BUILD[$((idx + 1))]}.lane-$LANE"
            HAVE_BUNDLE=1
            break
        fi
        idx=$((idx + 1))
    done
    if [[ "$HAVE_BUNDLE" -eq 0 ]]; then BUILD+=(--bundle-id "dev.bloodkit.look.lane-$LANE"); fi
else
    LOOK="$OUT_ROOT/look"
fi
TOOL="$LOOK/contact-sheet"
OUT="${OUT:-$LOOK/contact-sheet.png}"
[[ "$OUT" == *.png ]] || misuse "--out must name a .png file."
[[ ! -d "$OUT" ]] || misuse "--out is a folder: $OUT"
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
if [[ "$RELEASE" -eq 0 ]]; then BUILD+=(--dev); fi

need_tool() {
    if [[ -x "$TOOL" && ! "$ROOT/scripts/contact-sheet.m" -nt "$TOOL" ]]; then return 0; fi
    xcrun --sdk macosx clang -fobjc-arc -O2 -Wall -Wextra -Werror "$ROOT/scripts/contact-sheet.m" -o "$TOOL" \
        -framework Foundation -framework CoreGraphics -framework CoreText -framework ImageIO
}

# remember <device> <pose> <picture>: the first run keeps the picture in --baseline, and the next ones are compared with it.
# The name has the size in it, as an open Duo is another screen. The clock isn't compared: it is in the top sixteenth, or on a
# closed Duo at the right below that. Nor are 2 of 255, by which the edges of the system's glass differ from run to run.
CHANGED=0
remember() {
    local file w h ignore=() result rc=0
    if [[ -z "$BASE" ]]; then return 0; fi
    w="$(sips -g pixelWidth "$3" | sed -n 's/^ *pixelWidth: //p')" h="$(sips -g pixelHeight "$3" | sed -n 's/^ *pixelHeight: //p')"
    file="$(printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z' | LC_ALL=C tr -cs 'a-z0-9' - | sed 's/^-//; s/-$//')-${w}x$h-$2.png"
    mkdir -p "$BASE" "$LOOK/diff"
    if [[ ! -f "$BASE/$file" ]]; then cp "$3" "$BASE/$file"; echo "$file: kept in $BASE"; return 0; fi
    if [[ "$CATALYST" -eq 0 ]]; then
        ignore=(--ignore-rect "0,0,$w,$((h / 16))")
        case "$1" in *Duo*) ignore+=(--ignore-rect "$((w * 83 / 100)),$((h / 10)),$((w - w * 83 / 100)),$((h * 15 / 100))") ;; esac
    fi
    result="$("$TOOL" --diff "$BASE/$file" "$3" "$LOOK/diff/$file" --tolerance 2 ${ignore[@]+"${ignore[@]}"})" || rc=$?
    [[ "$rc" -le 1 ]] || die "cannot compare $file."
    echo "$file: $result"
    if [[ "$rc" -eq 1 ]]; then CHANGED=1; fi
}

# --- This Mac, with --catalyst ---

if [[ "$CATALYST" -eq 1 ]]; then
    APP_DIR="$(cd "$APP_DIR" 2>/dev/null && pwd -P)" || die "there is no such folder: $APP_DIR"
    PKG="$(sed -n 's/^ *name: "\([a-z0-9_]*\)".*/\1/p' "$APP_DIR/package.blood" 2>/dev/null | head -n 1)"
    [[ -n "$PKG" ]] || die "$APP_DIR has no package.blood with a name."
    WS="$LOOK/catalyst/$PKG" TMP="$(mktemp -d "${TMPDIR:-/tmp}/bk_look.XXXXXX")" PID=""
    trap 'if [[ -n "$PID" ]]; then kill -9 "$PID" 2>/dev/null || true; fi; rm -rf "$TMP"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    mkdir -p "$WS/$PKG" "$WS/bloodkit" "$WS/scripts" "$TMP/home/Library" "$TMP/shots" "$(dirname "$OUT")"
    need_tool
    # A workspace of its own: lib-catalyst.sh puts the Mac's shaders where the iPhone's are
    rsync -a --delete --exclude build --exclude .blood --exclude bk_entry_gen.blood "$KIT/" "$WS/bloodkit/"
    rsync -a --delete --exclude build --exclude __pycache__ --exclude /gallery "$ROOT/scripts/" "$WS/scripts/"
    rsync -a --delete --exclude build --exclude .blood --exclude bk_entry_gen.blood "$APP_DIR/" "$WS/$PKG/"
    printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "%s"]\n}\n' "$("$ROOT/scripts/workspace-toolchain.sh")" "$PKG" > "$WS/workspace.blood"
    # In a bash of its own: a function that `if` calls goes on after a command that failed, and would show the app from before
    if ! bash -euo pipefail -c '. "$1"; shift; build_catalyst "$@"' bash "$ROOT/scripts/lib-catalyst.sh" \
        "$WS" "$PKG" "$NAME" "${BUNDLE_ID:-dev.bloodkit.look}" "$ROOT/scripts/gallery/catalyst_harness.m" > "$LOOK/build.log" 2>&1; then
        cat "$LOOK/build.log" >&2
        die "the build failed."
    fi
    echo "Built $NAME in ${SECONDS}s"
    if [[ -n "$SCENE" ]]; then export BK_LOOK_SCENE="$SCENE"; else unset BK_LOOK_SCENE; fi
    CFFIXED_USER_HOME="$TMP/home" BK_BACKGROUND=1 BK_LOOK_DIR="$TMP/shots" \
        BK_LOOK_POSES="light:light:402x874:default dark:dark:402x874:default text:light:402x874:largest" \
        "$WS/$NAME.app/Contents/MacOS/$NAME" > "$TMP/app.log" 2>&1 & PID=$!
    LIMIT=$((SECONDS + 60)) RC=0
    while kill -0 "$PID" 2>/dev/null; do
        [[ "$SECONDS" -lt "$LIMIT" ]] || die "$NAME did not finish its poses in time."
        sleep 0.05
    done
    wait "$PID" || RC=$?
    PID=""
    grep '^bk look:' "$TMP/app.log" >&2 || true
    [[ "$RC" -eq 0 ]] || { tail -20 "$TMP/app.log" >&2; die "$NAME ended with exit code $RC."; }
    SHEET=()
    for POSE in light:Light dark:Dark text:"Largest text"; do
        SHOT="$TMP/shots/${POSE%%:*}.png"
        if "$TOOL" --unlit "$SHOT"; then echo "bk look: WARNING: ${POSE#*:}: nothing is drawn." >&2; fi
        SHEET+=("iPhone host on this Mac · ${POSE#*:}" "$SHOT")
        remember catalyst "${POSE%%:*}" "$SHOT"
    done
    "$TOOL" "$TMP/sheet.png" "$NAME${SCENE:+ · $SCENE}" 3 "${SHEET[@]}"
    mv -f "$TMP/sheet.png" "$OUT"
    echo "Contact sheet: $OUT (${SECONDS}s)"
    exit "$CHANGED"
fi

# --- The simulators ---

LOCK_WAIT="${BK_LOOK_LOCK_WAIT:-10}"
[[ "$LOCK_WAIT" =~ ^(0|[1-9][0-9]*)$ ]] || misuse "BK_LOOK_LOCK_WAIT must be a nonnegative whole number of seconds."
[[ "${BK_SIMCTL_TIMEOUT:-45}" =~ ^[1-9][0-9]*$ ]] || misuse "BK_SIMCTL_TIMEOUT must be a positive whole number of seconds."

# Bound device discovery too. Kill the whole group if xcrun or the lane picker spawned simctl.
bounded() {
    /usr/bin/python3 -B - "${BK_SIMCTL_TIMEOUT:-$1}" "${@:2}" <<'PY'
import os, signal, subprocess, sys
timeout, cmd = int(sys.argv[1]), sys.argv[2:]
# An app that isn't running is normal. A timeout while terminating it still matters.
terminate = cmd[:3] == ["xcrun", "simctl", "terminate"]
proc = subprocess.Popen(cmd, start_new_session=True, stderr=subprocess.DEVNULL if terminate else None)
try:
    rc = proc.wait(timeout=timeout)
except subprocess.TimeoutExpired:
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    proc.wait()
    print(f"bk look: CoreSimulator did not respond within {timeout}s; try killall -9 com.apple.CoreSimulator.CoreSimulatorService", file=sys.stderr)
    sys.exit(124)
sys.exit(0 if terminate else rc)
PY
}
simctl() {
    local timeout=45
    if [[ "$1" == bootstatus ]]; then timeout=90; fi
    bounded "$timeout" xcrun simctl "$@"
}

LANES_DIR="$HOME/Library/Caches/bloodkit/lanes"
if [[ -f "$ROOT/scripts/lib-local-lock.sh" ]]; then
    export BK_LANE_CLAIM_DIR="$LANES_DIR"
    . "$ROOT/scripts/lib-local-lock.sh"
fi
_claim_started() {
    if command -v _bk_lock_started >/dev/null 2>&1; then _bk_lock_started "$1"; else LC_ALL=C TZ=UTC ps -o lstart= -p "$1" 2>/dev/null || true; fi
}
_claim_read() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1; }
_claim_acquire() {  # _claim_acquire <udid> <pid>
    local udid="$1" pid="$2" claim="$LANES_DIR/$1.claim" started cur cur_pid cur_started n=0
    if command -v bk_lane_claim >/dev/null 2>&1; then bk_lane_claim "$udid" "$pid"; return $?; fi
    mkdir -p "$LANES_DIR" 2>/dev/null || return 1
    chmod 700 "$LANES_DIR" 2>/dev/null || true
    [[ ! -L "$claim" ]] || return 1
    started="$(_claim_started "$pid")"
    while [[ "$n" -lt 3 ]]; do
        n=$((n + 1))
        if ( set -C; printf 'lane=%s\npid=%s\nstarted=%s\n' "${BK_LANE_ID:-}" "$pid" "$started" > "$claim" ) 2>/dev/null; then return 0; fi
        cur_pid="$(_claim_read "$claim" pid)"; cur_started="$(_claim_read "$claim" started)"
        [[ "$cur_pid" == "$pid" ]] && return 0
        case "$cur_pid" in
            ''|*[!0-9]*) ;;
            *)
                if [[ -n "$cur_started" && "$cur_started" != "$(_claim_started "$cur_pid")" ]]; then rm -f "$claim" 2>/dev/null || true; continue; fi
                if kill -0 "$cur_pid" 2>/dev/null; then return 1; fi ;;
        esac
        rm -f "$claim" 2>/dev/null || true
    done
    return 1
}
_claim_release() {  # _claim_release <udid> <pid>
    local udid="$1" pid="$2" claim="$LANES_DIR/$1.claim"
    if command -v bk_lane_release >/dev/null 2>&1; then bk_lane_release "$udid" "$pid"; return 0; fi
    if [[ -L "$claim" ]]; then return 0; fi
    if [[ "$(_claim_read "$claim" pid)" == "$pid" ]]; then rm -f "$claim" 2>/dev/null || true; fi
}
CLAIMED_UDIDS=()
release_claims() {
    local u
    if [[ "${#CLAIMED_UDIDS[@]}" -gt 0 ]]; then
        for u in "${CLAIMED_UDIDS[@]}"; do _claim_release "$u" "$$"; done
        CLAIMED_UDIDS=()
    fi
}

# One line for each: UDID, tab, label. Without a UDID, the iPhone that `bk run ios` takes, and a Duo if there is one.
if [[ -n "$LANE" && -f "$ROOT/scripts/sim_lanes.py" ]]; then
    DEVICES="$(bounded 45 /usr/bin/python3 -B "$ROOT/scripts/sim_lanes.py" choose --scripts "$ROOT/scripts" --phone "$PHONE" --duo "$DUO" --lane "$LANE" --pid "$$" --lanes-dir "$LANES_DIR")" || exit 1
else
LIST="$(simctl list devices available -j)"
DEVICES="$(/usr/bin/python3 -B - "$ROOT/scripts" "$PHONE" "$DUO" 3<<< "$LIST" <<'PY'
import json, re, sys
sys.path.insert(0, sys.argv[1])
import dev_loop
phone, duo = sys.argv[2:]
try:
    data = json.load(open(3))
    chosen = [dev_loop.select_ios_simulator(data, phone, allow_boot=True)[0]]
    if duo:
        chosen.append(dev_loop.select_ios_simulator(data, duo, allow_boot=True)[0])
    if not phone and not duo:
        duos = [(rank, d) for _, _, rank, d in dev_loop.list_ios_simulators(data) if "Duo" in dev_loop.simulator_kind(d)]
        if duos:
            chosen.append(dev_loop.highest_ranked_device(duos))
except dev_loop.Stop as error:
    sys.exit("bk look: %s" % error)
except (OSError, ValueError, KeyError, TypeError, AttributeError):
    sys.exit("bk look: cannot read simulator devices. Run bk doctor.")
seen = set()
for d in chosen:
    if d["udid"] not in seen:
        seen.add(d["udid"])
        print(d["udid"], re.sub(r"[\x00-\x1f\x7f]", " ", d["name"]), sep="\t")
PY
)"
fi

# Claim the selected simulators before building, so a dying build releases them.
LOCK_DEADLINE=$((SECONDS + LOCK_WAIT))
trap 'release_claims' EXIT
if [[ -n "$DEVICES" ]]; then
    while IFS=$'\t' read -r CLAIM_UDID _; do
        [[ -n "$CLAIM_UDID" ]] || continue
        until _claim_acquire "$CLAIM_UDID" "$$"; do
            claim="$LANES_DIR/$CLAIM_UDID.claim"
            [[ ! -L "$claim" ]] || die "$claim must not be a link."
            if [[ "$SECONDS" -ge "$LOCK_DEADLINE" ]]; then
                holder="$(_claim_read "$claim" pid || true)"
                die "another 'bk look' is running on $CLAIM_UDID (PID ${holder:-unknown}). Try again when it is done."
            fi
            sleep 0.2
        done
        CLAIMED_UDIDS+=("$CLAIM_UDID")
    done <<< "$DEVICES"
fi

# --- Build ---

mkdir -p "$LOOK" "$(dirname "$OUT")"
# Two looks at once would take each other's dark mode for the setting to restore. Per-device locks let different
# simulators run in parallel; one place for each user, since TMPDIR and XDG_CACHE_HOME can differ between terminals.
LOCKS="$HOME/Library/Caches/bloodkit"
mkdir -p "$LOCKS"
if [[ -L "$LOCKS" || ! -O "$LOCKS" ]]; then die "$LOCKS must be a folder of your own, and not a link."; fi
chmod 700 "$LOCKS"
# Kept for older tools/tests: a legacy global look.lock is still refused if it is a link, but it is not held.
if [[ -L "$LOCKS/look.lock" ]]; then die "$LOCKS/look.lock must not be a link."; fi
LOCK_COUNT=0
while IFS=$'\t' read -r LOCK_UDID _; do
    [[ -n "$LOCK_UDID" ]] || continue
    lock="$LOCKS/look-$LOCK_UDID.lock"
    [[ ! -L "$lock" ]] || die "$lock must not be a link."
    if [[ "$LOCK_COUNT" -eq 0 ]]; then
        exec 9>>"$lock"
        fd=9
    else
        exec 8>>"$lock"
        fd=8
    fi
    remaining=$((LOCK_DEADLINE - SECONDS))
    if [[ "$remaining" -lt 0 ]]; then remaining=0; fi
    if ! lockf -s -t "$remaining" "$fd"; then
        holder="$(lsof -t "$lock" 8>&- 9>&- 2>/dev/null | grep -vx "$$" | head -n 1 || true)"
        die "another 'bk look' is running on $LOCK_UDID (PID ${holder:-unknown}). Try again when it is done."
    fi
    LOCK_COUNT=$((LOCK_COUNT + 1))
done <<< "$DEVICES"
need_tool
# 9>&-: the compiler can leave a process running, which must not keep the lock.
if ! "$ROOT/scripts/build-ios.sh" ${BUILD[@]+"${BUILD[@]}"} --sim --out-dir "$LOOK" > "$LOOK/build.log" 2>&1 9>&-; then
    cat "$LOOK/build.log" >&2
    die "the build failed."
fi
APP="$LOOK/ios-sim/$NAME.app"
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$APP/Info.plist")"
echo "Built $NAME in ${SECONDS}s"

# --- Capture ---

TMP="$(mktemp -d "${TMPDIR:-/tmp}/bk_look.XXXXXX")"
UDID="" OLD_APPEARANCE="" OLD_SIZE="" FAILED=0 DISPLAY_ARG=()

# Tries both settings. What fails stays pending, so `finish` tries only that again: two times in all for each device.
restore() {
    if [[ -z "$UDID" ]]; then return 0; fi
    local rc=0
    simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null || rc=$?
    if [[ -n "$OLD_APPEARANCE" ]]; then
        if simctl ui "$UDID" appearance "$OLD_APPEARANCE"; then OLD_APPEARANCE=""
        else echo "bk look: could not restore appearance $OLD_APPEARANCE on $UDID" >&2; fi
    fi
    if [[ -n "$OLD_SIZE" ]]; then
        if simctl ui "$UDID" content_size "$OLD_SIZE"; then OLD_SIZE=""
        else echo "bk look: could not restore content size $OLD_SIZE on $UDID" >&2; fi
    fi
    # Counted here, so a try that a signal cuts short is not one of the two
    if [[ -n "$OLD_APPEARANCE$OLD_SIZE" ]]; then FAILED=$((FAILED + 1)); return 1; fi
    UDID=""
    return "$rc"
}
finish() {
    local rc=$?
    trap '' HUP INT TERM PIPE  # a second Ctrl+C must not cut this short
    set +e
    until restore || [[ "$FAILED" -ge 2 ]]; do :; done
    if [[ -n "$UDID" && "$rc" -eq 0 ]]; then rc=1; fi  # an earlier error or signal keeps its own exit code
    release_claims
    rm -rf "$TMP"
    exit "$rc"
}
trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 141' PIPE
trap 'exit 143' TERM

shoot() { simctl io "$UDID" screenshot ${DISPLAY_ARG[@]+"${DISPLAY_ARG[@]}"} "$1" > "$TMP/shoot.log" 2>&1; }

# Asks contact-sheet a yes or no question. Any other exit code than 0 and 1 is no answer.
is() {
    local rc=0
    "$TOOL" "$@" || rc=$?
    if [[ "$rc" -gt 1 ]]; then die "cannot read a screenshot of $DEVICE (contact-sheet $1: exit code $rc)."; fi
    return "$rc"
}

# A Duo has two displays, and only the one in use is lit. simctl names them when it can't choose.
find_display() {
    local id
    DISPLAY_ARG=()
    if shoot "$TMP/display.png"; then return; fi
    for id in $(sed -n 's/^ *--display=\([0-9][0-9]*\) .*/\1/p' "$TMP/shoot.log"); do
        DISPLAY_ARG=(--display="$id")
        if shoot "$TMP/display.png" && ! is --unlit "$TMP/display.png"; then return; fi
    done
    cat "$TMP/shoot.log" >&2
    die "cannot take a screenshot of $DEVICE."
}

# settle <file> <before> <seconds>: takes shots until two in a row are the same, and not the same as <before>.
# Returns 1 if the picture went on moving, 2 if it is still <before>, 3 if it is blank.
settle() {
    local file="$1" before="$2" until=$((SECONDS + $3)) why=1 last="$TMP/last.png"
    rm -f "$last"
    while :; do
        shoot "$file" || { cat "$TMP/shoot.log" >&2; die "cannot take a screenshot of $DEVICE."; }
        if [[ -n "$PID" ]] && ! kill -0 "$PID" 2>/dev/null; then die "$NAME ended on $DEVICE. Its crash report is in Console, under Crash Reports."; fi
        if [[ -n "$before" ]] && is --same "$before" "$file"; then why=2
        elif is --blank "$file"; then why=3
        elif [[ -f "$last" ]] && is --same "$last" "$file"; then return 0
        else why=1; fi
        if [[ "$SECONDS" -ge "$until" ]]; then return "$why"; fi
        cp "$file" "$last"
        sleep 0.2
    done
}

# pose <label> <file> <before> <seconds>
pose() {
    local rc=0
    settle "$2" "$3" "$4" || rc=$?
    case "$rc" in
        1) echo "bk look: $DEVICE, $1: the picture is still moving, so this is one moment of it." >&2 ;;
        2) echo "bk look: $DEVICE, $1: looks the same as the pose before it." >&2 ;;
        3) echo "bk look: WARNING: $DEVICE, $1: nothing is drawn." >&2 ;;
    esac
    SHEET+=("$DEVICE · $1" "$2")
    SHOTS+=("$DEVICE" "$2")
}

SHEET=() SHOTS=() N=0
unset SIMCTL_CHILD_BK_LOOK_SCENE
if [[ -n "$SCENE" ]]; then export SIMCTL_CHILD_BK_LOOK_SCENE="$SCENE"; fi
while IFS=$'\t' read -r NEXT DEVICE <&3; do
    N=$((N + 1)) PID="" FAILED=0
    simctl bootstatus "$NEXT" -b > /dev/null
    # Without both settings there is nothing to give back, so then nothing may be changed.
    OLD_APPEARANCE="$(simctl ui "$NEXT" appearance)" || OLD_APPEARANCE=""
    OLD_SIZE="$(simctl ui "$NEXT" content_size)" || OLD_SIZE=""
    case "$OLD_APPEARANCE" in
        light|dark) ;;
        *) die "cannot read the appearance of $DEVICE (got '$OLD_APPEARANCE'), so it was left as it is." ;;
    esac
    case "$OLD_SIZE" in
        extra-[Ss]mall|[Ss]mall|medium|large|extra-large|extra-extra-large|extra-extra-extra-large) ;;
        accessibility-medium|accessibility-large|accessibility-extra-large) ;;
        accessibility-extra-extra-large|accessibility-extra-extra-extra-large) ;;
        *) die "cannot read the text size of $DEVICE (got '$OLD_SIZE'), so it was left as it is." ;;
    esac
    simctl terminate "$NEXT" "$BUNDLE_ID" >/dev/null
    UDID="$NEXT"  # from here on, `restore` has something to do
    simctl install "$UDID" "$APP"
    simctl ui "$UDID" appearance light
    simctl ui "$UDID" content_size large
    find_display
    settle "$TMP/home.png" "" 5 || true  # what the app has to replace
    PID="$(simctl launch "$UDID" "$BUNDLE_ID" | sed -n 's/^.*: \([0-9][0-9]*\)$/\1/p')"
    [[ -n "$PID" ]] || die "$NAME did not start on $DEVICE."
    pose Light "$TMP/$N-light.png" "$TMP/home.png" 15
    if is --same "$TMP/home.png" "$TMP/$N-light.png"; then die "$NAME started on $DEVICE but never came on screen."; fi
    simctl ui "$UDID" appearance dark
    pose Dark "$TMP/$N-dark.png" "$TMP/$N-light.png" 5
    simctl ui "$UDID" appearance light
    simctl ui "$UDID" content_size "$LARGEST"
    pose "Largest text" "$TMP/$N-text.png" "$TMP/$N-dark.png" 5
    restore || die "$DEVICE did not get its settings back."
done 3<<< "$DEVICES"

"$TOOL" "$TMP/sheet.png" "$NAME${SCENE:+ · $SCENE}" 3 "${SHEET[@]}"
mv -f "$TMP/sheet.png" "$OUT"
for ((I = 0; I < ${#SHOTS[@]}; I += 2)); do
    SHOT="${SHOTS[I + 1]}" POSE="${SHOTS[I + 1]##*-}"
    remember "${SHOTS[I]}" "${POSE%.png}" "$SHOT"
done
echo "Contact sheet: $OUT (${SECONDS}s)"
exit "$CHANGED"
