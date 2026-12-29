#!/usr/bin/env bash
# An app with a worker of its own (`pub fn work(w: bloodkit.Worker<Msg>)`), built with the ordinary build script. Its
# worker and four tasks send 100,000 numbered messages at a time. None may be lost, doubled or out of order, whatever the
# window is doing, nothing may run at rest, and the app waits for the worker when it quits.
#   ./scripts/test-worker.sh          the Mac app, in the background
#   ./scripts/test-worker.sh --ios    the iPhone host on this Mac (Mac Catalyst), also while the app is in the background
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d /tmp/bk_worker.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache" # Blood rejects a cache inside the workspace
WS="$TMP_DIR/ws"
mkdir -p "$WS/worktest/src"
cp -R "$ROOT/bloodkit" "$ROOT/scripts" "$WS/"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "worktest"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
cp "$ROOT/scripts/worker/package.blood" "$WS/worktest/"
cp "$ROOT/scripts/worker/app.blood" "$WS/worktest/src/"

entry() { (cd "$WS" && ./scripts/gen-entry.sh worktest worktest WorkTest x); }
generated="$WS/worktest/src/bk_entry_gen.blood"
example="$WS/worktest/src/example.blood"
# A comment, a saved copy and quoted source aren't custom entry points. Keep the comment
# in the app we actually run, so reaching a weak worker stub also fails the message test.
printf '\n// @export("bk_app_work")\n' >> "$WS/worktest/src/app.blood"
echo '@export("bk_app_work")' > "$WS/worktest/src/old.blood.bak"
cat > "$example" <<'BLOOD'
namespace worktest
const example: str = r#"@export("bk_app_work")"#
const example2: str = """
    @export("bk_app_work")
    pub fn work(w: bloodkit.Worker<Msg>) needs { Example }
    """
BLOOD
mv "$WS/worktest/src/app.blood" "$WS/worktest/"
entry
if grep -q 'work_start' "$generated"; then echo 'BAD  a quoted declaration started a worker'; exit 1; fi
mv "$WS/worktest/app.blood" "$WS/worktest/src/"
entry
grep -q '^@export("bk_app_work")' "$generated" || { echo 'BAD  quoted worker export suppressed the real one'; exit 1; }
grep -q 'provide { bloodkit.Wake, std.tasks.PoolTasks, std.sys.Host }' "$generated" || { echo 'BAD  worker needs'; exit 1; }
cp "$generated" "$WS/automatic"
entry
cmp "$WS/automatic" "$generated" || { echo "BAD  the last generated entry changed the next one"; exit 1; }

cat > "$example" <<'BLOOD'
namespace worktest
@export(
    "bk_app_work"
)
pub fn custom_entry(worker_box: u64) {}
BLOOD
entry
if grep -q 'bk_app_work' "$generated" || ! grep -q 'work_start' "$generated"; then echo 'BAD  custom worker hook'; exit 1; fi
sed 's/"bk_app_work"/r#"bk_app_work"#/' "$example" > "$WS/raw"
mv "$WS/raw" "$example"
entry
if grep -q 'bk_app_work' "$generated"; then echo 'BAD  raw symbol name duplicated the export'; exit 1; fi
rm "$example" "$WS/worktest/src/old.blood.bak"

# A mention outside the manifest's symbols list does not let the worker start.
sed 's/, "bk_app_work"//' "$ROOT/scripts/worker/package.blood" > "$WS/worktest/package.blood"
echo '// "bk_app_work"' >> "$WS/worktest/package.blood"
if entry 2> "$WS/err.txt"; then echo "BAD  a manifest without bk_app_work was taken"; exit 1; fi
grep -q 'symbols: \["bk_macos_live_tick", "bk_ios_app_\*", "bk_app_work"\]' "$WS/err.txt" || { echo "BAD  no hint"; exit 1; }
cp "$ROOT/scripts/worker/package.blood" "$WS/worktest/"
echo "ok   worker entry generation"

if [[ "${1:-}" == "--ios" ]]; then
    source "$ROOT/scripts/lib-catalyst.sh"
    build_catalyst "$WS" worktest WorkTest dev.bloodkit.test.worker "$ROOT/scripts/worker/ios_harness.m"
    run_catalyst "$WS/WorkTest.app" "$WS/log.txt" WORKER_ 120
    exit $?
fi

(cd "$WS" && ./scripts/build-mac.sh --app worktest --name WorkTest --bundle-id dev.bloodkit.test.worker --out-dir "$WS/out")
xcrun --sdk macosx clang -target arm64-apple-macos14.0 -fobjc-arc -O2 -Wall -Wextra -Werror -dynamiclib "$ROOT/scripts/worker/mac_harness.m" \
    -framework Cocoa -framework QuartzCore -o "$WS/harness.dylib"
BK_TEST_BYE="$WS/bye.txt" DYLD_INSERT_LIBRARIES="$WS/harness.dylib" "$WS/out/WorkTest.app/Contents/MacOS/WorkTest" --bk-background 2>&1 | tee "$WS/log.txt"
grep -q '^WORKER_PASS' "$WS/log.txt" || exit 1
for lane in "" stream lookups; do
    [[ "$(cat "$WS/bye.txt$lane" 2>/dev/null)" == bye ]] || { echo "BAD  the app did not wait for the worker of lane '$lane' when it quit"; exit 1; }
done
echo "ok   the app quit after the workers of all lanes had finished"
