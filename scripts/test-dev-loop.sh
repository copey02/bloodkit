#!/bin/bash
# Tests the dev loop as a developer uses it: scripts/dev.sh on the bash that comes with macOS, a new app, saves,
# mistakes, kill -9, and a release build at the same moment. Also doctor.sh, and that no release has dev code.
#
# Usage: ./scripts/test-dev-loop.sh [--udid <SIM_UDID>] [--skip-ios]
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain

export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
BLOOD="$(command -v blood)"
export BLOOD
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

SIM_UDID=""
SKIP_IOS=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --udid) SIM_UDID="$2"; shift 2 ;;
        --skip-ios) SKIP_IOS=1; shift ;;
        *) echo "Unknown arg: $1" >&2; exit 1 ;;
    esac
done

. "$ROOT/scripts/lib-local-lock.sh"
bk_heavy_lock test-dev-loop.sh
# A folder with a space and an accent, as people have them.
TMP="$(mktemp -d /tmp/bk_dev_loop_test.XXXXXX)"; TMP="$(cd "$TMP" && pwd -P)"
APP="$TMP/Mes été apps/app"
SRC="$APP/dev_loop_test/src"
DEV="$APP/build/.dev/mac-dev_loop_test"
STATE="$DEV/state"
DEV_BIN="$DEV/copy/build/DevLoopTest.app/Contents/MacOS/DevLoopTest"
LOG="$TMP/loop.log"
TEST_BUNDLE="dev.bloodkit.devlooptest"
ISO_HOME="$TMP/home"   # for the app's data; blood keeps the real one, where its toolchains are
mkdir -p "$ISO_HOME/Library/Application Support" "$(dirname "$APP")"
LOOP=""
TOOLS=""
if [[ "$SKIP_IOS" -eq 1 ]]; then
    # doctor.sh asks simctl and devicectl. Without the iPhone nobody may touch them, and there may be none.
    TOOLS="$TMP/tools:"
    mkdir "$TMP/tools"
    cat > "$TMP/tools/xcrun" <<'EOF'
#!/bin/bash
case "$1 $2 $3" in
    "simctl list runtimes") echo "iOS 27.0 (27.0 - 24A000) - com.apple.CoreSimulator.SimRuntime.iOS-27-0" ;;
    "simctl list devices")
        if [[ " $* " == *" -j "* ]]; then
            cat <<'JSON'
{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[
    {"name":"iPhone 17","udid":"00000000-0000-0000-0000-000000000000","state":"Booted","isAvailable":true}
]}}
JSON
        else
            echo "    iPhone 17 (00000000-0000-0000-0000-000000000000) (Booted)"
        fi
        ;;
    simctl*|devicectl*) exit 1 ;;
    *) exec /usr/bin/xcrun "$@" ;;
esac
EOF
    chmod +x "$TMP/tools/xcrun"
    export PATH="$TOOLS$PATH"
fi

cleanup() {
    if [[ -n "$LOOP" ]]; then kill "$LOOP" 2>/dev/null || true; wait "$LOOP" 2>/dev/null || true; fi
    if [[ "$SKIP_IOS" -eq 0 && -n "$SIM_UDID" ]]; then
        xcrun simctl terminate "$SIM_UDID" "$TEST_BUNDLE" 2>/dev/null || true
        xcrun simctl uninstall "$SIM_UDID" "$TEST_BUNDLE" 2>/dev/null || true
    fi
    rm -rf "$TMP"
    bk_heavy_unlock
}
trap cleanup EXIT
export BLOOD_CACHE_DIR="$TMP/blood-cache"

pass() { printf "PASS: %s\n" "$1"; }
fail() {
    printf "FAIL: %s\n" "$1" >&2
    for f in "$LOG" "$STATE/state.json"; do if [[ -f "$f" ]]; then tail -40 "$f" >&2; fi; done
    exit 1
}

# wait_for SECONDS WHAT COMMAND... : until the command works
wait_for() {
    local tries=$(( $1 * 10 )) what="$2"
    shift 2
    while [[ "$tries" -gt 0 ]]; do
        if "$@" >/dev/null 2>&1; then return 0; fi
        sleep 0.1
        tries=$((tries - 1))
    done
    fail "waited in vain for: $what"
}
says() { grep -c -- "$1" "$LOG" || true; }
said() { [[ "$(says "$1")" -ge "$2" ]]; }         # said TEXT TIMES
newer() { [[ -n "$(find "$1" -prune -newer "$2" 2>/dev/null)" ]]; }   # -nt of this bash only knows whole seconds
app_pid() { pgrep -f "^$DEV_BIN" | head -n 1; }
gone() { [[ -z "$(app_pid)" ]]; }
start_loop() {
    : > "$LOG"
    CFFIXED_USER_HOME="$ISO_HOME" /bin/bash "$TMP/linked-app/scripts/dev.sh" mac "$@" >"$LOG" 2>&1 &
    LOOP=$!
}
stop_loop() { kill -TERM "$LOOP"; wait "$LOOP" 2>/dev/null || true; LOOP=""; }
kept() {   # kept KEY : what the app keeps under it, as text. "|" stands for the U+001F in the key of a scroll view
    python3 - "$STATE/state.json" "$1" <<'PY'
import json, sys
for e in json.load(open(sys.argv[1]))["kept"]:
    if e["key"].replace("\x1f", "|") == sys.argv[2]: print(e["text"], ",".join(e["ids"]), "yes" if e["yes"] else "no", round(e["y"]))
PY
}
kept_is() { [[ "$(kept "$1")" == "$2" ]]; }
waits() {   # The keys that have not gone back into the app yet, one a line. For those the file only repeats what it was given.
    python3 - "$STATE/state.json" <<'PY'
import json, sys
for e in json.load(open(sys.argv[1]))["kept"]:
    if e["key"] == "waiting": print("\n".join(e["ids"]).replace("\x1f", "|"))
PY
}

"$ROOT/scripts/new-app.sh" DevLoopTest "$TEST_BUNDLE" "$APP" >/dev/null
# Exercise both the script path and the explicit workspace through a symlink.
ln -s "$APP" "$TMP/linked-app"
cp "$SRC/draw.blood" "$TMP/good_draw.blood"
git -C "$APP" -c init.defaultBranch=main init -q

# ---------------------------------------------------------------------------
echo "=== [1/7] The loop: first start, idle, saves, mistakes ==="
# ---------------------------------------------------------------------------
# A package that apps share is listed first, and there is no bk.json to say which one is the app.
mkdir -p "$APP/shared/src" "$STATE"
printf 'Package {\n    name: "shared"\n    caps: []\n}\n' > "$APP/shared/package.blood"
printf 'namespace shared\n\npub fn twice(n: u64) -> u64 { n * 2u64 }\n' > "$APP/shared/src/shared.blood"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["shared", "dev_loop_test", "vendor/*"]\n}\n' "$TOOLCHAIN" > "$APP/workspace.blood"
mv "$APP/bk.json" "$TMP/bk.json"
# A lock left behind, with the number of a process that runs but isn't ours.
echo 1 > "$DEV/lock"

FRONT="$(lsappinfo front)"
echo "this is no code" >> "$SRC/draw.blood"
start_loop
wait_for 90 "the first build to fail" said "BUILD FAILED" 1
said "Nothing to start yet" 1 || fail "a failed first build must not speak of a running app"
said "draw.blood:" 1 || fail "the error doesn't name the file"
[[ ! -f "$STATE/error.txt" ]] || fail "there is an overlay for an app that doesn't run"
cp "$TMP/good_draw.blood" "$SRC/draw.blood"
wait_for 90 "the first start" said "ready in" 1
pass "a failed first build says so, and the next save starts the right app (shared package first, foreign lock file)"

sleep 4
kill -0 "$LOOP" 2>/dev/null || fail "the loop ended while nothing happened"
PID1="$(app_pid)"
[[ -n "$PID1" ]] || fail "the app ended while nothing happened"
echo "// one" >> "$SRC/state.blood"
wait_for 90 "the second start" said "ready in" 2
[[ -n "$(app_pid)" && "$(app_pid)" != "$PID1" ]] || fail "the save didn't restart the app"
pass "still there after 4 idle seconds, and a save restarts the app"

if /bin/bash "$APP/scripts/dev.sh" mac >"$TMP/second.log" 2>&1; then fail "a second loop for the same app started"; fi
grep -q "already runs.*process $LOOP" "$TMP/second.log" || fail "the second loop doesn't name the first: $(cat "$TMP/second.log")"
pass "a second loop for the same app stops and names the first"

PID2="$(app_pid)"
echo "this is no code" >> "$SRC/draw.blood"
wait_for 90 "the failed build" said "BUILD FAILED" 2
[[ "$(app_pid)" == "$PID2" ]] || fail "a failed build ended the app"
grep -q "draw.blood:" "$STATE/error.txt" || fail "the app wasn't given the error"
mv "$APP/workspace.blood" "$TMP/workspace.blood"      # as a git checkout does for a moment, or for longer
wait_for 90 "the missing workspace" said "no workspace.blood" 1
mv "$TMP/workspace.blood" "$APP/workspace.blood"
cp "$TMP/good_draw.blood" "$SRC/draw.blood"
wait_for 90 "the repaired build" said "ready in" 3
[[ ! -f "$STATE/error.txt" ]] || fail "the error stayed"
pass "mistakes leave the app running and show in it; repairs start it again"

# Saves in a row, some during a build: the last one counts.
for i in 1 2 3 4 5 6; do echo "// quick $i" >> "$SRC/draw.blood"; sleep 0.4; done
echo '// the last' >> "$SRC/draw.blood"
last_one_runs() {   # copied, then built, then started, then told
    local copied="$DEV/copy/dev_loop_test/src/draw.blood"
    grep -q "the last" "$copied" && newer "$DEV_BIN" "$copied" && newer "$STATE/ready" "$DEV_BIN" && newer "$LOG" "$STATE/ready"
}
wait_for 90 "a start after the last save" last_one_runs
pass "quick saves end with the last one running"
# To blood, a folder inside src is part of the package whatever its name is.
N="$(says "ready in")"; BAD="$(says "BUILD FAILED")"
mkdir "$SRC/build"
printf 'namespace dev_loop_test\n\npub fn from_a_folder() -> u64 { 1u64 }\n' > "$SRC/build/plan.blood"
printf 'pub fn uses_a_folder() -> u64 { from_a_folder() }\n' >> "$SRC/draw.blood"
wait_for 90 "a start with a folder named build" said "ready in" $((N + 1))
[[ "$(says "BUILD FAILED")" == "$BAD" ]] || fail "code in src/build is missing in the copy"
pass "a folder named build among the sources is built too"
git -C "$APP" status --porcelain -uall | sed 's/^?? //' > "$TMP/untracked"
grep -q "^dev_loop_test/src/build/plan.blood" "$TMP/untracked" || fail "git doesn't see the app's own folder named build"
if grep -E "^build/|\.blood/|bk_entry_gen" "$TMP/untracked"; then fail "git sees what the builds leave"; fi
pass "a new app's .gitignore has the build output, and only that"
if grep -q "Warning" "$LOG"; then fail "a warning on the unchanged starter"; fi
[[ "$(lsappinfo front)" == "$FRONT" || "$(lsappinfo info -only name "$(lsappinfo front)")" != *DevLoopTest* ]] || fail "the app came to the front"
pass "no warning on the starter, which shows an item, and the app never came to the front"

# ---------------------------------------------------------------------------
echo "=== [2/7] A release build at the same moment ==="
# ---------------------------------------------------------------------------
DEV_TRACES='__bk_dev_build__|BUILD ERROR|BK_DEV_DIR|BKDevError|duplicate row id|bk_dev_state'
no_dev_code() {
    if LC_ALL=C grep -aEq "$DEV_TRACES" "$1"; then fail "dev code in $1"; fi
    # bk_dev_warn is in every build: `blood run` names mistakes with it, and it says nothing in a release.
    if nm "$1" 2>/dev/null | grep -v " _bk_dev_warn$" | grep -E "bk_dev_|ui_dev_|dev_check|dev_keep"; then fail "dev symbols in $1"; fi
}
N="$(says "ready in")"
for i in 1 2 3; do
    echo "// at the same moment $i" >> "$SRC/draw.blood"
    (cd "$APP" && /bin/bash scripts/build-mac.sh --app dev_loop_test --name DevLoopTest --bundle-id "$TEST_BUNDLE" >"$TMP/release.log" 2>&1) \
        || { cat "$TMP/release.log" >&2; fail "the release build failed next to the loop"; }
    no_dev_code "$APP/build/DevLoopTest.app/Contents/MacOS/DevLoopTest"
done
wait_for 90 "the loop to go on" said "ready in" $((N + 1))
if [[ -n "$(find "$APP" -path "$APP/build" -prune -o -name "bk_entry_gen*" -print)" ]]; then fail "a generated file is left among the sources"; fi
LC_ALL=C grep -aEq "$DEV_TRACES" "$DEV_BIN" || fail "the dev build has none of the traces this test looks for"
pass "release builds during saves have no dev code"

# If the dev code ever got into a release, the build must fail.
cp -cR "$DEV/copy" "$TMP/copy"
rm -f "$TMP/copy/dev_loop_test/src/bk_entry_gen.blood"
if (cd "$TMP/copy" && /bin/bash scripts/build-mac.sh --app dev_loop_test --name Wrong --bundle-id "$TEST_BUNDLE" --out-dir "$TMP/wrong" >"$TMP/wrong.log" 2>&1); then
    fail "build-mac.sh finished a release with dev code"
fi
grep -q "dev loop's code" "$TMP/wrong.log" || { cat "$TMP/wrong.log" >&2; fail "build-mac.sh failed for another reason"; }
pass "build-mac.sh refuses a release with dev code"

# The iPhone's dev build keeps what is still good, and only that. No simulator is needed for this.
ios_dev_build() {
    (cd "$APP" && /bin/bash scripts/build-ios.sh --app dev_loop_test --name DevLoopTest --bundle-id "$TEST_BUNDLE" \
        --bloodkit-dir "$APP/vendor/bloodkit" --sim --dev --out-dir "$TMP/ios" >"$TMP/ios.log" 2>&1) || { tail -30 "$TMP/ios.log" >&2; fail "the iPhone dev build"; }
}
ios_dev_build
touch "$TMP/before"
ios_dev_build
newer "$TMP/before" "$TMP/ios/ios-sim/bloodkit_uikit.o" || fail "the iPhone dev build compiles the host code again for nothing"
echo "// changed" >> "$APP/vendor/bloodkit/mac/bloodkit_internal.h"
ios_dev_build
for obj in bloodkit_uikit bloodkit_metal bloodkit_net; do
    newer "$TMP/ios/ios-sim/$obj.o" "$TMP/before" || fail "$obj.o is older than a header it uses"
done
sed -i '' '$d' "$APP/vendor/bloodkit/mac/bloodkit_internal.h"
pass "the iPhone's dev build compiles the host code again when a header changes, and not before"

# A simulator that has just been booted can take its time to install and start an app. That is not the app's fault.
cat > "$TMP/slow_start.py" <<'EOF'
import os, sys
sys.path.insert(0, sys.argv[1])
sys.dont_write_bytecode = True
import dev_loop
ready, now = sys.argv[2], [100.0]
def sleep(seconds):
    now[0] += seconds
    if now[0] > 110.0: open(ready, "w").close()
class Clock: monotonic = staticmethod(lambda: now[0]); sleep = staticmethod(sleep)
class Loop:
    watch_app, look = (lambda self: True), (lambda self: {})
    class state_files: has = staticmethod(lambda name: name == "ready" and os.path.exists(ready))
    class device: where = "in a slow simulator"
dev_loop.time = Clock
# Built in 3 s and started 97 s later. The first frame comes 10 s after that.
sys.exit(0 if dev_loop.Loop.wait_for_frame(Loop(), 0.0, 3.0, {}) else 1)
EOF
/usr/bin/python3 "$TMP/slow_start.py" "$APP/scripts" "$TMP/slow_ready" >"$TMP/slow.log" || { cat "$TMP/slow.log" >&2; fail "the loop gives up on an app because the simulator was slow to start it"; }
pass "the time to install and start an app isn't taken from its first frame"

# The release app doesn't look at anything the loop leaves.
mkdir -p "$TMP/planted"
printf 'draw.blood:1:1\nplanted\n' > "$TMP/planted/error.txt"
CFFIXED_USER_HOME="$ISO_HOME" BK_BACKGROUND=1 BK_DEV_DIR="$TMP/planted" \
    "$APP/build/DevLoopTest.app/Contents/MacOS/DevLoopTest" >/dev/null 2>&1 &
REL=$!
sleep 2
kill "$REL" 2>/dev/null || fail "the release app ended by itself"
wait "$REL" 2>/dev/null || true
[[ "$(/bin/ls "$TMP/planted")" == "error.txt" ]] || fail "the release app wrote dev files"
pass "the release app ignores the dev loop's files"

# ---------------------------------------------------------------------------
echo "=== [3/7] kill -9 ==="
# ---------------------------------------------------------------------------
echo "// killed" >> "$SRC/draw.blood"
wait_for 20 "a build to interrupt" test -f "$DEV/build.pid"
BUILD_GROUP="$(cat "$DEV/build.pid")"
kill -9 "$LOOP"; wait "$LOOP" 2>/dev/null || true; LOOP=""
wait_for 5 "the app of a killed loop to end" gone
start_loop --workspace "$TMP/linked-app"
new_build() { [[ -f "$DEV/build.pid" && "$(cat "$DEV/build.pid")" != "$BUILD_GROUP" ]]; }
wait_for 20 "a new build" new_build
if pgrep -g "$BUILD_GROUP" >/dev/null 2>&1; then fail "the old build still runs next to the new one"; fi
wait_for 90 "a start after kill -9 in a build" said "ready in" 1
echo "// saved after the kill" >> "$SRC/draw.blood"
wait_for 90 "a save after kill -9" said "ready in" 2
kill -9 "$LOOP"; wait "$LOOP" 2>/dev/null || true; LOOP=""
wait_for 5 "the app of a killed loop to end" gone
pass "after kill -9, in a build or not, the app ends and a new loop works"

start_loop
wait_for 90 "a start" said "ready in" 1
cp "$SRC/draw.blood" "$TMP/no_hang.blood"
sed -i '' 's/^pub fn draw(.*{$/&\
    while data.items.len() < 1000000u64 { data.next_id = data.next_id % 7u64 + 1u64 }/' "$SRC/draw.blood"
wait_for 90 "a build that hangs" grep -q "1000000" "$DEV/copy/dev_loop_test/src/draw.blood"
wait_for 90 "its start" test ! -f "$STATE/ready"
sleep 3
cp "$TMP/no_hang.blood" "$SRC/draw.blood"
wait_for 90 "the repair of an app that hangs in its first frame" said "ready in" 2
if said "has drawn nothing" 1; then fail "the loop waited for the app that hangs before it took the save"; fi
pass "a save repairs an app that hangs at once"
kill -9 "$(app_pid)"
wait_for 5 "word of the crash" said "the app crashed" 1
echo "// after the crash" >> "$SRC/draw.blood"
wait_for 90 "a start after the crash" said "ready in" 3
plist_has() { grep -q "$1" "$DEV/copy/build/DevLoopTest.app/Contents/Info.plist"; }
sed -i '' 's/^  <key>CFBundleIdentifier<\/key>/  <key>NSCameraUsageDescription<\/key><string>To scan<\/string>\
&/' "$APP/scripts/bundle-app.sh"
wait_for 90 "a start after a change to the bundle" said "ready in" 4
plist_has "To scan" || fail "the app runs with the old Info.plist"
sed 's/^{$/{ "accent": "8B3DFF",/' "$TMP/bk.json" > "$APP/bk.json"
wait_for 90 "a start with an accent color" said "ready in" 5
plist_has "NSAccentColorName" || fail "the accent color in bk.json wasn't taken"
echo '{ "nmae": "DevLoopTest" }' > "$APP/bk.json"
wait_for 10 "word of a mistake in bk.json" said 'there is no setting "nmae"' 1
[[ -f "$STATE/error.txt" && -n "$(app_pid)" ]] || fail "a mistake in bk.json must show on top of the running app"
# An app from before bk.json
rm "$APP/bk.json"
echo '"$ROOT/scripts/build-mac.sh" --app "$ROOT/dev_loop_test" --name DevLoopTest --accent FF0000 --run' > "$APP/scripts/run-mac.sh"
wait_for 90 "a start with run-mac.sh" said "ready in" 6
plist_has "NSAccentColorName" || fail "the accent color in run-mac.sh wasn't taken"
rm "$APP/scripts/run-mac.sh"
pass "a new key in the Info.plist and a new accent color are there after a reload"
stop_loop
wait_for 5 "the app to end with the loop" gone
pass "a crash of the app is told and the next save starts it; ending the loop ends the app"

# ---------------------------------------------------------------------------
echo "=== [4/7] What the app keeps ==="
# ---------------------------------------------------------------------------
mv "$TMP/bk.json" "$APP/bk.json"
cat > "$SRC/state.blood" <<'EOF'
namespace dev_loop_test

pub struct Page { pub find: str, pub col: str, pub up: bool, pub selected: bloodkit.SelectionSet }
pub struct Data { pub count: u64, pub pressed: str }
pub struct Win { pub tab: str, pub a: Page, pub b: Page, pub path: bloodkit.NavPath, pub sheet: bool, pub name: str }
pub enum Msg { Sheet(bool), Go(str) }

pub fn new_page() -> Page { Page { find: "", col: "Name", up: true, selected: bloodkit.SelectionSet.single("row_0") } }
pub fn init_data() -> Data { Data { count: 200u64, pressed: "" } }
pub fn init_win() -> Win { Win { tab: "a", a: new_page(), b: new_page(), path: bloodkit.NavPath.new(), sheet: false, name: "" } }
pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .Sheet(open) => { win.sheet = open }
        .Go(who) => { data.pressed = "${data.pressed}${who}. " }
    }
}
EOF
cat > "$SRC/draw.blood" <<'EOF'
namespace dev_loop_test

// Both pages and their inspectors use the same ids, as one function for several pages does.
fn page(mut d: bloodkit.Destination<Msg>, id: str, count: u64, mut p: Page) {
    d.search(mut p.find, "Search")
    d.toolbar_button("go", "Go Bar", "star", .Plain, .Go("bar ${id}"))
    d.collection("rows", count) { c =>
        c.column("Name", 200.0, 100.0)
        c.column("Size", 100.0, 60.0)
        c.sort(mut p.col, mut p.up)
        c.with_selection(mut p.selected) { c =>
            c.rows { r =>
                r.id("row_${r.index}")
                r.cell("Name", "Row ${r.index}")
                r.cell("Size", "${r.index}")
            }
        }
    }
    d.detail(id, "Detail") { p => p.form { f => f.section("One") { s => s.value("Text", "x"); s.button("go", "Go", .Go(id.clone())) } } }
}

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("DevLoopTest")
    app.subtitle(data.pressed)
    if app.has_launch_arg("-sheet") { app.on_startup(.Sheet(true)) }
    app.active_destination(mut win.tab)
    app.nav_path(mut win.path)
    app.destination("a", "First", "list.bullet") { d => page(mut d, "a", data.count, mut win.a) }
    app.destination("b", "Second", "star") { d => page(mut d, "b", data.count, mut win.b) }
    if win.sheet {
        app.sheet("name", "Name") { sh =>
            sh.confirm("checkmark", true, .Sheet(false))
            sh.confirm_title("Done")
            sh.form { f => f.section("") { s => s.text_field("go", "Name", mut win.name, "") } }
        }
    }
}
EOF
start_loop --reset-state
wait_for 90 "the test app" said "ready in" 1
kept_is "tab" "a  no 0" || fail "the first state is wrong: $(kept tab)"
stop_loop
wait_for 5 "the app to end" gone

# A probe in the running dev build does what a person does with the trackpad and the toolbar. AppKit tells the
# app nothing about either.
cat > "$TMP/probe.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#import <IOSurface/IOSurfaceRef.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
static id find(NSView *v, BOOL (^ok)(NSView *)) {
    if (ok(v)) return v;
    for (NSView *s in v.subviews) { id r = find(s, ok); if (r) return r; }
    return nil;
}
static NSScrollView *list(NSWindow *w) {
    return find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSScrollView.class] && ((NSScrollView *)v).documentView.frame.size.height > 2000.0; });
}
static NSView *overlay(NSWindow *w) {
    return find(w.contentView, ^BOOL(NSView *v) { return [NSStringFromClass(v.class) isEqualToString:@"BKDevErrorView"]; });
}
static NSSplitViewController *split(NSWindow *w) {
    NSView *sv = find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSSplitView.class] && [((NSSplitView *)v).delegate isKindOfClass:NSSplitViewController.class]; });
    return (NSSplitViewController *)((NSSplitView *)sv).delegate;
}
static NSButton *button(NSWindow *w, NSString *title) {
    return find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:title]; });
}
/// What the tiles of the list show in the part on screen, on white, one byte a pixel. `bare` counts the rows (28 pt) without a tile or without text.
static NSData *picture(NSScrollView *sv, int *bare) {
    NSRect vis = sv.contentView.bounds;
    double scale = sv.window.backingScaleFactor;
    size_t w = (size_t)(vis.size.width * scale), h = (size_t)(vis.size.height * scale);
    NSMutableData *out = [NSMutableData dataWithLength:w * h];
    uint8_t *px = out.mutableBytes;
    for (CALayer *t in sv.documentView.layer.sublayers) {
        if (t.hidden || !t.contents || CFGetTypeID((__bridge CFTypeRef)t.contents) != IOSurfaceGetTypeID()) continue;
        IOSurfaceRef surf = (__bridge IOSurfaceRef)t.contents;
        IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL);
        const uint8_t *base = IOSurfaceGetBaseAddress(surf);
        long top = lround((t.frame.origin.y - vis.origin.y) * scale), left = lround((t.frame.origin.x - vis.origin.x) * scale);
        for (long y = 0; y < (long)IOSurfaceGetHeight(surf); y++) for (long x = 0; x < (long)IOSurfaceGetWidth(surf); x++) {
            if (y + top < 0 || y + top >= (long)h || x + left < 0 || x + left >= (long)w) continue;
            const uint8_t *c = base + (size_t)y * IOSurfaceGetBytesPerRow(surf) + (size_t)x * 4u; // see-through where nothing is drawn
            px[(size_t)(y + top) * w + (size_t)(x + left)] = (uint8_t)MIN(255, c[1] + 255 - c[3]);
        }
        IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
    }
    size_t row = (size_t)(28.0 * scale);
    *bare = 0;
    for (size_t y = 0; y + row <= h; y += row) {
        int lo = 255, hi = 0;
        for (size_t k = y * w; k < (y + row) * w; k++) { lo = MIN(lo, px[k]); hi = MAX(hi, px[k]); }
        if (hi - lo < 70) (*bare)++;
    }
    return out;
}
static void scroll(NSScrollView *sv, double y) {
    [sv.contentView scrollToPoint:NSMakePoint(0, y)];
    [sv reflectScrolledClipView:sv.contentView];
}
static void after(double s, dispatch_block_t b) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(s * NSEC_PER_SEC)), dispatch_get_main_queue(), b); }
static void need(BOOL ok, const char *what) { if (!ok) { printf("PROBE_FAIL: %s\n", what); fflush(stdout); _exit(1); } }
// The injected probe can start before the first draw. A sheet is a window
// of its own and AppKit can list it ahead of the window underneath.
static void withList(NSString *mode, double delay, CFTimeInterval deadline, void (^probe)(NSWindow *, NSScrollView *)) {
    after(delay, ^{
        BOOL foundWindow = NO, foundList = NO;
        BOOL wantSheet = [mode isEqualToString:@"sheet"];
        for (NSWindow *w in NSApp.windows) {
            if (!w.isVisible || w.sheetParent) continue;
            foundWindow = YES;
            NSScrollView *sv = list(w);
            if (!sv) continue;
            foundList = YES;
            if (wantSheet && !w.attachedSheet) continue;
            // The dev timer can add the error one tick after the window appears.
            if ([mode isEqualToString:@"overlay"] && !overlay(w)) continue;
            probe(w, sv);
            return;
        }
        const char *missing = wantSheet ? "no sheet" : "no error overlay";
        need(CACurrentMediaTime() < deadline, !foundWindow ? "no window" : !foundList ? "no list" : missing);
        withList(mode, 0.1, deadline, probe);
    });
}
// A window that others cover gives its tiles back. The test runs in the background, where any window may cover it.
static NSWindowOcclusionState never_covered(id self, SEL cmd) { (void)self; (void)cmd; return NSWindowOcclusionStateVisible; }
__attribute__((constructor)) static void start(void) {
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(occlusionState)), (IMP)never_covered);
    NSString *mode = NSProcessInfo.processInfo.environment[@"PROBE"];
    NSString *err = [NSProcessInfo.processInfo.environment[@"BK_DEV_DIR"] stringByAppendingPathComponent:@"error.txt"];
    withList(mode, 1.5, CACurrentMediaTime() + 10.0, ^(NSWindow *w, NSScrollView *sv) {
        double y = sv.documentVisibleRect.origin.y;
        BOOL open = !split(w).splitViewItems.lastObject.isCollapsed;
        printf("PROBE y=%.0f inspector=%d sidebar=%d\n", y, open, !split(w).splitViewItems.firstObject.isCollapsed);
        if ([mode isEqualToString:@"look"]) { fflush(stdout); _exit(0); }
        if ([mode isEqualToString:@"tiles"]) {
            // The list went to its kept place at the start. Its tiles must show the same as after a scroll to there.
            int bare = 0;
            NSData *back = picture(sv, &bare);
            printf("PROBE bare=%d\n", bare);
            need(y > 100.0 && bare == 0, "a list that came back to its place has empty tiles");
            scroll(sv, 0.0);
            after(1.5, ^{
                NSData *top = picture(sv, &(int){0});
                scroll(sv, 3000.0);
                after(2.0, ^{ // by now the tiles of the old place are free
                    scroll(sv, y);
                    after(1.5, ^{
                        int again = 0;
                        NSData *there = picture(sv, &again);
                        need(again == 0 && [there isEqualToData:back], "the tiles show something else than after a scroll to the same place");
                        need(![top isEqualToData:back], "the tiles show the top of the list");
                        printf("PROBE_OK\n"); fflush(stdout); _exit(0);
                    });
                });
            });
            return;
        }
        if ([mode isEqualToString:@"sheet"]) {
            NSWindow *sheet = w.attachedSheet;
            need(sheet != nil, "no sheet");
            [@"draw.blood:9:5\na mistake\n" writeToFile:err atomically:YES encoding:NSUTF8StringEncoding error:nil];
            after(0.8, ^{
                NSView *ov = overlay(sheet);
                need(ov && sheet.contentView.subviews.lastObject == ov && overlay(w), "the sheet or its window lacks the error");
                need(NSContainsRect(ov.bounds, ov.subviews.firstObject.frame), "the card doesn't fit on the sheet");
                [button(sheet, @"Dismiss") performClick:nil];
                need(!overlay(sheet) && !overlay(w), "Dismiss on the sheet doesn't dismiss");
                [@"draw.blood:12:3\nanother\n" writeToFile:err atomically:YES encoding:NSUTF8StringEncoding error:nil];
                after(0.8, ^{
                    need(overlay(sheet) && overlay(w), "the next error doesn't show");
                    unlink(err.UTF8String);
                    after(0.8, ^{
                        need(!overlay(sheet) && !overlay(w), "the error stays when the build is repaired");
                        [button(sheet, @"Done") performClick:nil];
                        after(1.0, ^{
                            need(!w.attachedSheet, "the sheet doesn't close any more");
                            // Two buttons, on two pages, with the id "go", and one in the toolbar
                            [button(w, @"Go") performClick:nil];
                            after(1.0, ^{
                                printf("PROBE pressed=%s\n", w.subtitle.UTF8String);
                                need([w.subtitle isEqualToString:@"a. "], "a click on one page's button is heard elsewhere too, or not at all");
                                printf("PROBE_OK\n"); fflush(stdout); _exit(0);
                            });
                        });
                    });
                });
            });
            return;
        }
        if ([mode isEqualToString:@"use"]) {
            need(open, "the inspector is closed at first");
            [sv.contentView scrollToPoint:NSMakePoint(0, 1120.0)];
            [sv reflectScrolledClipView:sv.contentView];
            after(1.2, ^{
                [split(w) toggleInspector:nil];
                [split(w) toggleSidebar:nil];
                after(2.0, ^{ printf("PROBE_OK\n"); fflush(stdout); _exit(0); });
            });
            return;
        }
        if ([mode isEqualToString:@"second"]) {
            for (NSMenuItem *top in NSApp.mainMenu.itemArray) {
                NSInteger i = [top.submenu indexOfItemWithTitle:@"New Window"];
                if (i >= 0) [top.submenu performActionForItemAtIndex:i];
            }
            after(1.5, ^{
                NSWindow *other = nil;
                for (NSWindow *o in NSApp.windows) if (o != w && o.isVisible && list(o)) other = o;
                need(other != nil, "no second window");
                NSScrollView *l = list(other);
                [l.contentView scrollToPoint:NSMakePoint(0, 840.0)];
                [l reflectScrolledClipView:l.contentView];
                after(1.0, ^{
                    [w performClose:nil];
                    after(1.5, ^{ printf("PROBE_OK\n"); fflush(stdout); _exit(0); });
                });
            });
            return;
        }
        NSView *ov = overlay(w);
        need(ov && w.contentView.subviews.lastObject == ov, "the error isn't on top");
        need([ov.subviews.firstObject.appearance.name isEqualToString:NSAppearanceNameDarkAqua], "the card isn't dark in light mode");
        NSButton *dismiss = find(ov, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class]; });
        [dismiss performClick:nil];
        need(overlay(w) == nil, "Dismiss doesn't dismiss");
        [w.contentView addSubview:[[NSView alloc] initWithFrame:NSZeroRect]];
        [@"draw.blood:12:3\nanother\n" writeToFile:err atomically:YES encoding:NSUTF8StringEncoding error:nil];
        after(0.8, ^{
            need(overlay(w) && w.contentView.subviews.lastObject == overlay(w), "the next error doesn't show");
            for (NSMenuItem *top in NSApp.mainMenu.itemArray) {
                NSInteger i = [top.submenu indexOfItemWithTitle:@"New Window"];
                if (i >= 0) [top.submenu performActionForItemAtIndex:i];
            }
            after(1.5, ^{
                int windows = 0;
                for (NSWindow *other in NSApp.windows) {
                    if (!other.isVisible || !(other.styleMask & NSWindowStyleMaskTitled)) continue;
                    windows++;
                    need(overlay(other) != nil, "a window lacks the error");
                }
                need(windows == 2, "no second window");
                unlink(err.UTF8String);
                after(0.8, ^{
                    for (NSWindow *other in NSApp.windows) need(overlay(other) == nil, "the error stays when the build is repaired");
                    printf("PROBE_OK\n");
                    fflush(stdout);
                    _exit(0);
                });
            });
        });
    });
}
EOF
clang -shared -fobjc-arc -framework Cocoa -framework IOSurface -framework QuartzCore "$TMP/probe.m" -o "$TMP/libprobe.dylib"
probe() {   # probe MODE [APP_ARGUMENTS]
    local mode="$1"
    shift
    PROBE="$mode" CFFIXED_USER_HOME="$ISO_HOME" BK_BACKGROUND=1 BK_DEV_DIR="$STATE" DYLD_INSERT_LIBRARIES="$TMP/libprobe.dylib" \
        "$DEV_BIN" -NSRequiresAquaSystemAppearance YES "$@" > "$TMP/probe.log" 2>&1 || true
    if grep -q "PROBE_FAIL" "$TMP/probe.log" || ! grep -q "PROBE" "$TMP/probe.log" \
        || { [[ "$mode" != "look" ]] && ! grep -q "PROBE_OK" "$TMP/probe.log"; }; then cat "$TMP/probe.log" >&2; fail "probe $mode"; fi
}
probe use
kept_is "scroll p/a|a::page0" "  no 1120" || fail "the scroll position wasn't kept: $(kept "scroll p/a|a::page0")"
kept_is "inspector" "  no 0" || fail "closing the inspector wasn't kept: $(kept inspector)"
kept_is "sidebar" "  no 0" || fail "closing the sidebar wasn't kept: $(kept sidebar)"
pass "a scroll, a closed sidebar and a closed inspector are kept without any other event"
probe look
grep -q "PROBE y=1120 inspector=0 sidebar=0" "$TMP/probe.log" || { cat "$TMP/probe.log" >&2; fail "the scroll position, the sidebar or the inspector didn't come back"; }
pass "all three come back"
probe second
kept_is "scroll p/a|a::page0" "  no 840" || fail "with the first window closed, the second one isn't kept: $(kept "scroll p/a|a::page0")"
pass "when the first window closes, the next one is kept"
python3 - "$STATE/state.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for e in d["kept"]:
    if e["key"] == "scroll p/a\x1fa::page0": e["y"] = 1120.0
    if e["key"] in ("inspector", "sidebar"): e["yes"] = False
json.dump(d, open(sys.argv[1], "w"))
PY

# The state of a session on the second page, put in by hand. After the start the app writes what it really shows.
python3 - "$STATE/state.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
want = {"tab": {"text": "b"}, "path": {"ids": ["row_7", "Seven"]}, "search p/b/b": {"text": "find me"},
        "sort p/b/b/rows": {"text": "Size", "yes": False}, "pick p/b/b/rows": {"ids": ["row_3", "row_150"]}, "scroll p/b\x1fb::page0": {"y": 560.0},
        "pick p/a/a/rows": {"ids": []}}
for e in d["kept"]:
    e.update(want.pop(e["key"], {}))
for k, v in want.items():
    d["kept"].append(dict({"key": k, "text": "", "ids": [], "yes": False, "x": 0.0, "y": 0.0}, **v))
json.dump(d, open(sys.argv[1], "w"))
PY
session_is_back() {
    # The list of the page that isn't shown has no scroll view yet. All else must be in the app and not only in the file.
    [[ "$(waits)" == "scroll p/a|a::page0" ]] && kept_is "tab" "b  no 0" && kept_is "path" " row_7,Seven no 0" && kept_is "search p/b/b" "find me  no 0" \
        && kept_is "sort p/b/b/rows" "Size  no 0" && kept_is "pick p/b/b/rows" " row_3,row_150 no 0" && kept_is "scroll p/b|b::page0" "  no 560" \
        && kept_is "search p/a/a" "  no 0" && kept_is "sort p/a/a/rows" "Name  yes 0" && kept_is "pick p/a/a/rows" "  no 0" \
        && kept_is "scroll p/a|a::page0" "  no 1120" && kept_is "inspector" "  no 0"
}
start_loop
wait_for 90 "the session" said "ready in" 1
wait_for 5 "the session to come back to its own pages" session_is_back
echo "// again" >> "$SRC/draw.blood"
wait_for 90 "the reload" said "ready in" 2
wait_for 5 "the session to come back in a reload" session_is_back
if grep -q "Warning" "$LOG"; then fail "a warning on correct code"; fi
stop_loop
wait_for 5 "the app to end" gone
probe look
grep -q "PROBE y=560 inspector=0" "$TMP/probe.log" || { cat "$TMP/probe.log" >&2; fail "the second page isn't where it was"; }
pass "page, path, search, sort, selection, scroll and inspector survive a reload, each on its own page with the same ids"

export BK_TILED_SCROLL=1
probe tiles
unset BK_TILED_SCROLL
session_is_back || { cat "$STATE/state.json" >&2; fail "the tiled list isn't where it was"; }
pass "with tiled scroll, a list that comes back to its place shows the right rows"

# A sheet is a window of its own, over the page that is kept.
sed -i '' 's/if app.has_launch_arg("-sheet")/if true/' "$SRC/draw.blood"
start_loop
wait_for 90 "the app with a sheet" said "ready in" 1
wait_for 5 "the session to come back with a sheet open" session_is_back
echo "this is no code" >> "$SRC/draw.blood"
wait_for 90 "the failed build under a sheet" said "The app goes on running" 1
sed -i '' '$d' "$SRC/draw.blood"
wait_for 90 "a reload with an open sheet" said "ready in" 2
wait_for 5 "the session to come back in a reload with an open sheet" session_is_back
if grep -q "Warning" "$LOG"; then fail "a warning on ids that several places share"; fi
sed -i '' -e 's/if true/if app.has_launch_arg("-sheet")/' -e 's/s.button("go", "Go", .Go(id.clone()))/&; s.button("go", "Twice", .Go("x"))/' "$SRC/draw.blood"
wait_for 90 "a reload with a mistake in it" said "ready in" 3
wait_for 5 "word of an id used twice" said 'Warning: two controls in the detail of [ab] have the id "go"' 2
[[ "$(says "Warning")" -eq 2 ]] || fail "not one warning for each of the two inspectors"
sed -i '' 's/; s.button("go", "Twice", .Go("x"))//' "$SRC/draw.blood"
wait_for 90 "the repair" said "ready in" 4
stop_loop
wait_for 5 "the app to end" gone
pass "a reload with an open sheet keeps the page; an id is told when one place has it twice, and only then"

printf 'draw.blood:9:5\na mistake\n' > "$STATE/error.txt"
probe overlay
pass "the error shows on top, dark in light mode, can be dismissed, comes for the next mistake, in every window, and goes with the repair"
echo '{"kept": []}' > "$STATE/state.json"
probe sheet -sheet
pass "the error shows on a sheet too, all of it, and the sheet works afterwards; a button answers for its own page only"

# A page of forms and lists whose rows are as high as their text. A new start knows none of the heights, so the page has to
# go back to the row that was at the top of the screen, and not to where that row was.
cp "$SRC/draw.blood" "$TMP/two_pages.blood"
cat > "$SRC/draw.blood" <<'EOF'
namespace dev_loop_test

fn lines(mut d: bloodkit.Destination<Msg>, id: str, count: u64, first: u64, mut p: Page) {
    d.collection(id, count) { c =>
        c.with_selection(mut p.selected) { c =>
            c.rows { r =>
                let n = first + r.index
                let text = "Line ${n}."
                for i in 0..(n * 7919u64) % 40u64 { text = "${text} lighthouse" }
                r.id("line_${n}")
                r.title(text)
                r.title_lines(0u32)
            }
        }
    }
}

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("DevLoopTest")
    app.destination("blocks", "Blocks", "doc") { d =>
        d.form { f => f.section("Above") { s => s.text_field("name", "Name", mut win.name, "") } }
        lines(mut d, "notes", data.count, 0u64, mut win.a)
        d.form { f => f.section("Between") { s => s.button("go", "Go", .Go("between")) } }
        lines(mut d, "more", data.count, 1000u64, mut win.b)
    }
}
EOF
python3 - "$STATE/state.json" <<'PY'
import json, sys
def e(key, ids, y): return {"key": key, "text": "", "ids": ids, "yes": False, "x": 0.0, "y": y}
page = "p/blocks\x1fblocks::page0"
json.dump({"kept": [e("pick p/blocks/blocks/notes", ["line_7"], 0.0), e("pick p/blocks/blocks/more", ["line_1120", "line_1121"], 0.0),
                    e("scroll " + page, [page + "::30p/blocks\x1fmore", "120", "9"], 9000.0)]}, open(sys.argv[1], "w"))
PY
blocks_are_back() {
    [[ -z "$(waits)" ]] && kept_is "pick p/blocks/blocks/notes" " line_7 no 0" && kept_is "pick p/blocks/blocks/more" " line_1120,line_1121 no 0" \
        && [[ "$(kept "scroll p/blocks|blocks::page0" | tr '\037' '|')" == " p/blocks|blocks::page0::30p/blocks|more,120,9 no "* ]]
}
start_loop
wait_for 90 "a page of forms and lists" said "ready in" 1
wait_for 5 "its rows and selections to come back" blocks_are_back
echo "// again" >> "$SRC/draw.blood"
wait_for 90 "a reload of that page" said "ready in" 2
wait_for 5 "its rows and selections to come back in a reload" blocks_are_back
if grep -q "Warning" "$LOG"; then fail "a warning on a page of forms and lists"; fi
stop_loop
wait_for 5 "the app to end" gone
Y="$(kept "scroll p/blocks|blocks::page0" | sed 's/.* //')"
[[ "$Y" -gt 9100 ]] || fail "the page only went to its old offset: $Y"
pass "a page of forms and lists comes back to the same row and selections, whatever the heights above turn out to be"

# ---------------------------------------------------------------------------
echo "=== [5/7] The hooks' own tests, with the real hooks in ==="
# ---------------------------------------------------------------------------
KIT="$TMP/kit"
mkdir -p "$KIT"
cp -R "$ROOT/bloodkit" "$KIT/bloodkit"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit"]\n}\n' "$TOOLCHAIN" > "$KIT/workspace.blood"
grep "^pub fn ui_dev_" "$KIT/bloodkit/src/dev_hooks.blood" | sed 's/(.*//' | sort > "$TMP/empty_hooks"
grep "^pub fn ui_dev_" "$KIT/bloodkit/dev/dev_hooks.blood.in" | sed 's/(.*//' | sort > "$TMP/real_hooks"
diff "$TMP/empty_hooks" "$TMP/real_hooks" >&2 || fail "the empty and the real hooks are not the same"
cp "$KIT/bloodkit/dev/dev_hooks.blood.in" "$KIT/bloodkit/src/dev_hooks.blood"
cp "$KIT/bloodkit/dev/dev_hooks_tests.blood.in" "$KIT/bloodkit/src/dev_hooks_tests.blood"
cp "$KIT"/bloodkit/dev/{bloodkit_dev.m,*.inc} "$KIT/bloodkit/mac/"
(cd "$KIT" && "$BLOOD" test bloodkit >"$TMP/hooks.log" 2>&1) || { tail -40 "$TMP/hooks.log" >&2; fail "blood test with the real hooks"; }
grep -E "executed=" "$TMP/hooks.log" | tail -n 1
pass "blood test bloodkit with the real hooks"

# ---------------------------------------------------------------------------
echo "=== [6/7] doctor.sh ==="
# ---------------------------------------------------------------------------
doctor() { ("$@" /bin/bash "$DOC/scripts/doctor.sh" 2>&1) || true; }
DOC="$APP"
(cd / && /bin/bash "$APP/scripts/doctor.sh" >"$TMP/doctor.log" 2>&1) || { cat "$TMP/doctor.log" >&2; fail "doctor.sh fails on a Mac that is fine"; }
doctor env PATH="$TOOLS/usr/bin:/bin:/usr/sbin:/sbin" > "$TMP/doctor.log"
grep -q "not on your shell PATH" "$TMP/doctor.log" || fail "doctor.sh doesn't miss blood on the PATH"
doctor env DEVELOPER_DIR=/nonexistent > "$TMP/doctor.log"
if grep -q "✓ Xcode" "$TMP/doctor.log"; then cat "$TMP/doctor.log" >&2; fail "doctor.sh is content with an Xcode that doesn't run"; fi
grep -q "✗.*Xcode" "$TMP/doctor.log" || fail "doctor.sh doesn't report a broken Xcode"
[[ "$(grep -c "✗" "$TMP/doctor.log")" == "$(grep -c "Fix:.*unset DEVELOPER_DIR" "$TMP/doctor.log")" ]] \
    || { cat "$TMP/doctor.log" >&2; fail "doctor.sh advises something else than DEVELOPER_DIR when only that is broken"; }
DOC="$TMP/ws"
mkdir -p "$DOC/scripts"
cp "$ROOT/scripts/doctor.sh" "$ROOT/scripts/"{bk_app,bk_dev_ctl,bk_diag,bk_doctor,bk_host_cache,bk_warmup,dev_loop,diagnostics}.py "$DOC/scripts/"
doctor_pin() {
    doctor env > "$TMP/doctor.log"
    if grep -Eq "Traceback|Cannot read iOS Simulator devices" "$TMP/doctor.log"; then
        cat "$TMP/doctor.log" >&2
        fail "doctor.sh failed to read simulator devices in the toolchain fixture"
    fi
    if [[ "$SKIP_IOS" -eq 1 ]] && ! grep -Fq "✓ Booted Simulator: iPhone 17 (00000000-0000-0000-0000-000000000000)" "$TMP/doctor.log"; then
        cat "$TMP/doctor.log" >&2
        fail "doctor.sh didn't report the stubbed iPhone"
    fi
}
printf 'Workspace {\n    toolchain: "0.0.99"\n    members: []\n}\n' > "$DOC/workspace.blood"
doctor_pin
if grep -q "matches workspace toolchain" "$TMP/doctor.log"; then fail "doctor.sh accepts toolchain 0.0.99"; fi
printf 'Workspace {\n    members: []\n}\n' > "$DOC/workspace.blood"
doctor_pin
grep -q "no toolchain pinned" "$TMP/doctor.log" || fail "doctor.sh invents a toolchain"
pass "doctor.sh: a Mac that is fine, blood off the PATH, a broken Xcode, a wrong toolchain, none at all"

# ---------------------------------------------------------------------------
if [[ "$SKIP_IOS" -eq 1 ]]; then
    echo "=== [7/7] iPhone simulator: skipped ==="
    echo "ALL_DEV_LOOP_TESTS_PASSED (without the iPhone)"
    exit 0
fi
echo "=== [7/7] iPhone simulator ==="
# ---------------------------------------------------------------------------
if [[ -z "$SIM_UDID" ]]; then
    SIM_UDID="$(xcrun simctl list devices booted | grep -Ev 'BKCheck|BKAll|Duo' | grep 'iPhone' | grep -Eo '[A-F0-9]{8}-([A-F0-9]{4}-){3}[A-F0-9]{12}' | head -n 1 || true)"
fi
[[ -n "$SIM_UDID" ]] || fail "no iPhone simulator is running (pass --udid or --skip-ios)"
DEV="$APP/build/.dev/ios-dev_loop_test"
STATE="$DEV/state"
sim_app() { xcrun simctl spawn "$SIM_UDID" launchctl list | grep "$TEST_BUNDLE" | grep -Eq '^[0-9]+'; }
sim_gone() { ! sim_app; }
start_ios() { : > "$LOG"; /bin/bash "$APP/scripts/dev.sh" ios --udid "$SIM_UDID" "$@" >"$LOG" 2>&1 & LOOP=$!; }

cp "$TMP/two_pages.blood" "$SRC/draw.blood"
start_ios --reset-state
wait_for 240 "the app in the simulator" said "ready in" 1
echo "// ios" >> "$SRC/draw.blood"
wait_for 240 "a reload in the simulator" said "ready in" 2
echo "this is no code" >> "$SRC/draw.blood"
wait_for 240 "a failed build" said "The app goes on running" 1
sim_app || fail "a failed build ended the app"
sed -i '' '$d' "$SRC/draw.blood"
wait_for 240 "the repaired build" said "ready in" 3
if grep -q "Warning" "$LOG"; then fail "a warning on correct code"; fi
kill -9 "$LOOP"; wait "$LOOP" 2>/dev/null || true; LOOP=""
wait_for 5 "the app of a killed loop to end" sim_gone
pass "dev.sh ios starts, reloads, survives a mistake, and kill -9 ends the app"

python3 - "$STATE/state.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
want = {"tab": {"text": "b"}, "search p/b/b": {"text": "find me"}, "pick p/b/b/rows": {"ids": ["row_3"]}, "scroll p/b\x1fb::page0": {"y": 840.0}}
for e in d["kept"]:
    e.update(want.pop(e["key"], {}))
for k, v in want.items():
    d["kept"].append(dict({"key": k, "text": "", "ids": [], "yes": False, "x": 0.0, "y": 0.0}, **v))
json.dump(d, open(sys.argv[1], "w"))
PY
start_ios
wait_for 240 "the session in the simulator" said "ready in" 1
session_is_back() {
    [[ -z "$(waits | grep -Ex 'tab|search p/b/b|pick p/b/b/rows|scroll p/b\|b::page0')" ]] && kept_is "tab" "b  no 0" \
        && kept_is "search p/b/b" "find me  no 0" && kept_is "pick p/b/b/rows" " row_3 no 0" && kept_is "scroll p/b|b::page0" "  no 840"
}
wait_for 10 "the session to come back in the simulator" session_is_back
kill -TERM "$LOOP"; wait "$LOOP" 2>/dev/null || true; LOOP=""
wait_for 5 "the app to end with the loop" sim_gone
pass "page, search, selection and scroll position survive on the iPhone; ending the loop ends the app"

(cd "$APP" && /bin/bash scripts/build-ios.sh --app dev_loop_test --name DevLoopTest --bundle-id "$TEST_BUNDLE" --bloodkit-dir "$APP/vendor/bloodkit" --sim >"$TMP/release.log" 2>&1) \
    || { tail -30 "$TMP/release.log" >&2; fail "the iPhone release build"; }
no_dev_code "$APP/build/ios-sim/DevLoopTest.app/DevLoopTest"
pass "the iPhone release has no dev code"
echo "ALL_DEV_LOOP_TESTS_PASSED"
