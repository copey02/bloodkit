#!/usr/bin/env bash
# Verifies and benchmarks R3-P5, in about a minute:
#   - 13-language highlighter, find and selection on a 10,000-line file
#   - Derived<K, V> and Db.table_rev, which runs no SQL
#   - ThumbHash, inline form errors, the undo pill, sheets, zoom sources
#   - the craft audit: every planted fault is found, and the recipes and examples have none
#   - the four recipes whose bugs R3-45 found
# Timings are measured first, with nothing beside them.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
KIT="$ROOT/bloodkit"
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
BLOOD="${BLOOD:-blood}"
TMP="$(mktemp -d /tmp/bk-r3p5.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
: "${BLOOD_CACHE_DIR:=$TMP/blood-cache}"
export BLOOD_CACHE_DIR
RECIPES="async-fetch context-menu keyed-store multi-window search-filter sheet-form tabbed-settings undo-redo"
PASSED=0
ok() { PASSED=$((PASSED + 1)); echo "ok    $1"; }
fail() { echo "FAIL  $1"; echo "BK_R3P5_FAIL"; exit 1; }

# A copy of the workspace, so tests can be added to apps without touching them.
APPS="$TMP/apps"
mkdir -p "$APPS/examples"
cp -R "$KIT" "$APPS/bloodkit"
cp -R "$ROOT/recipes" "$APPS/recipes"
cp -R "$ROOT/examples/notes" "$ROOT/examples/log" "$APPS/examples/"
{
    printf 'Workspace {\n    toolchain: %s\n    members: ["bloodkit", "examples/notes", "examples/log"' \
        "$(sed -n 's/^[[:space:]]*toolchain:[[:space:]]*\("[^"]*"\).*/\1/p' "$ROOT/workspace.blood")"
    for r in $RECIPES; do printf ', "recipes/%s"' "$r"; done
    printf ']\n}\n'
} > "$APPS/workspace.blood"

# craft_test <app folder>: adds a test that runs the craft audit on the whole app.
craft_test() {
    local name
    name="$(sed -n 's/^namespace[[:space:]]*//p' "$1/src/state.blood" | head -n 1)"
    cat > "$1/src/r3p5_craft_tests.blood" <<EOF
namespace $name

@tag("vm")
test "R3P5 craft audit" {
    let report = bloodkit.ui_audit_craft_app<Data, Win, Msg>(
        init_data,
        init_win,
        { d, w, a => draw(mut d, mut w, mut a) },
        { d, w, move m, fx => on(mut d, mut w, move m, mut fx) }
    )
    let found = ""
    for f in report.findings { if f.severity == "error" { found = "\${found}\${f.rule} on \${f.page}: \${f.detail}; " } }
    assert(found == "")
    assert(report.frames > 0u64)
}
EOF
}
for r in $RECIPES; do craft_test "$APPS/recipes/$r"; done
craft_test "$APPS/examples/notes"
craft_test "$APPS/examples/log"

cat > "$APPS/recipes/keyed-store/src/r3p5_tests.blood" <<'EOF'
namespace recipe_keyed_store

test "R3P5 a corrupt store takes no Add, and its file is not written" {
    for text in ["{", "[]", "{\"next_id\":0,\"items\":[]}"] {
        let data = init_data()
        let win = init_win()
        let fx = bloodkit.Effects.new<Msg>()
        on(mut data, mut win, .Loaded(bloodkit.DataLoadResult { key: "store", state: .Ok, text: text.clone(), error: "" }), mut fx)
        on(mut data, mut win, .Add, mut fx)
        on(mut data, mut win, .Toggle(1u64), mut fx)
        assert(data.status == "corrupt" && data.items.len() == 0u64 && data.next_id == 1u64 && fx.cmds.len() == 0u64)
        // Its button says so
        let app = bloodkit.App.new<Msg>(bloodkit.UiFrameInputs.empty())
        draw(mut data, mut win, mut app)
        assert(app.plan.destinations[0].root_page.toolbar[0].disabled)
    }
}
EOF
cat > "$APPS/recipes/context-menu/src/r3p5_tests.blood" <<'EOF'
namespace recipe_context_menu

test "R3P5 Delete takes the selected row and not the first" {
    let data = init_data()
    let win = init_win()
    let fx = bloodkit.Effects.new<Msg>()
    on(mut data, mut win, .Add, mut fx)
    on(mut data, mut win, .Add, mut fx)
    win.selected.set_single("item_2")
    on(mut data, mut win, .DeleteSelected, mut fx)
    assert(data.items.len() == 2u64 && data.items[0].id == 1u64 && data.items[1].id == 3u64 && win.selected.is_empty())
    // Nothing selected, nothing deleted
    on(mut data, mut win, .DeleteSelected, mut fx)
    assert(data.items.len() == 2u64)
}
EOF
cat > "$APPS/recipes/tabbed-settings/src/r3p5_tests.blood" <<'EOF'
namespace recipe_tabbed_settings

test "R3P5 both settings come back after a relaunch" {
    for (tab, notify) in [(0u64, true), (0u64, false), (1u64, true), (1u64, false)] {
        let data = init_data()
        let win = init_win()
        let fx = bloodkit.Effects.new<Msg>()
        on(mut data, mut win, .Notify(notify), mut fx)
        on(mut data, mut win, .Tab(tab), mut fx)
        let saved = fx.cmds[fx.cmds.len() - 1u64]
        assert(saved.kind == bloodkit.UI_FX_DEFAULTS_SET)
        let again = init_data()
        again.notify = !notify
        on(mut again, mut win, .PrefsLoaded(saved.b.clone()), mut fx)
        assert(again.tab == tab && again.notify == notify)
    }
}
EOF
cat > "$APPS/examples/notes/src/r3p5_timing_tests.blood" <<'EOF'
namespace notes

test "R3P5 native timing: 100k notes sort once and later draws reuse the rows" {
    provide { std.sys.Host } {
        let data = init_data()
        data.items = Vec.with_capacity(100000u64)
        for i in 0..100000u64 {
            let n = (i * 7919u64) % 100000u64
            data.items.push(NoteItem { id: i + 1u64, title: "Note ${n}", subtitle: "Sub", category: n % 4u64,
                priority: (n % 11u64).to_f32() / 10.0, favorite: n % 10u64 == 0u64, notes: "" })
        }
        let win = init_win()
        let t0 = std.perf.now_ns()
        ensure_rows(data, mut win, false)
        let miss = std.perf.now_ns() - t0
        t0 = std.perf.now_ns()
        for _ in 0..100u64 { ensure_rows(data, mut win, false) }
        let hit = (std.perf.now_ns() - t0) / 100u64
        assert(win.rows.misses == 1u64 && win.rows.hits == 100u64)
        let rows = win.rows.val
        assert(rows.pinned.len() == 10000u64 && rows.others.len() == 90000u64)
        for i in 1..rows.others.len() {
            assert(std.text.cmp(ascii_lower(data.items[rows.others[i - 1u64]].title), ascii_lower(data.items[rows.others[i]].title)) == .Less)
        }
        std.sys.Stdio.eprintln("R3P5_METRIC notes_100k_sort_ms=${miss.to_f64() / 1000000.0} notes_100k_hit_ms=${hit.to_f64() / 1000000.0}")
    }
}
EOF

# 1. Timings, alone. The tests are built first, so no compiler runs beside them.
echo "== timings =="
metrics() { sed -n 's/^.*R3P5_METRIC //p' "$1"; }
(cd "$ROOT" && "$BLOOD" test bloodkit -k "R3P5" --show-output) > "$TMP/kit.log" 2>&1 || { cat "$TMP/kit.log"; fail "BloodKit's own R3P5 tests"; }
KIT_LINE="$(tail -n 1 "$TMP/kit.log")"
(cd "$APPS" && BLOOD_CACHE_DIR="$BLOOD_CACHE_DIR/apps" "$BLOOD" test examples/notes -k "R3P5 native timing" --show-output) > "$TMP/notes.log" 2>&1 || { cat "$TMP/notes.log"; fail "Notes timing"; }
{ metrics "$TMP/kit.log"; metrics "$TMP/notes.log"; } > "$TMP/metrics"
cat "$TMP/metrics"
ok "BloodKit's R3P5 tests: $KIT_LINE"

/usr/bin/python3 -I -B - "$TMP/metrics" <<'PY' || fail "a target was missed"
import re, sys
m = {k: float(v) for k, v in re.findall(r'(\w+)=([-+0-9.e]+)', open(sys.argv[1]).read())}
most = dict(hl_edit1_ms=0.1, hl_block_open_ms=0.5, hl_block_close_ms=0.5, sel_drag_ms=0.05, eol_jumps=0,
            derived_hit_ms=0.1, notes_100k_hit_ms=0.1, thumbhash_decode_ms=0.2)
exact = dict(hl_golden_langs=13, derived_misses=1, derived_hits=100, craft_rules=11)
least = dict(hl_block_lines=500, table_rev_write_kinds=5)
bad = [f"{k}: {m.get(k)} is over {v}" for k, v in most.items() if m.get(k, 1e9) > v]
bad += [f"{k}: {m.get(k)} is not {v}" for k, v in exact.items() if m.get(k) != v]
bad += [f"{k}: {m.get(k)} is under {v}" for k, v in least.items() if m.get(k, -1) < v]
if m.get("craft_planted", 0) < 1 or m.get("craft_found") != m.get("craft_planted"): bad.append("craft faults were missed")
for b in bad: print("      " + b)
if bad: sys.exit(1)
print("ok    targets: " + ", ".join(f"{k} {m[k]:g} <= {v:g}" for k, v in most.items()))
PY
PASSED=$((PASSED + 1))

# 2. The rest is not timed and runs side by side, each part with a cache of its own.
native() {
    cd "$KIT" || return 1
    local flags="-arch arm64 -std=c23 -fobjc-arc -O2 -Wall -Wextra -Werror -Wno-c23-extensions -Imac -fsyntax-only"
    local pids="" p
    # shellcheck disable=SC2086
    {
        xcrun --sdk macosx clang $flags -mmacosx-version-min=14.0 mac/bloodkit_appkit.m mac/bloodkit_db.m & pids="$pids $!"
        xcrun --sdk iphonesimulator clang $flags -mios-simulator-version-min=17.4 ios/bloodkit_uikit.m mac/bloodkit_db.m & pids="$pids $!"
        xcrun --sdk iphoneos clang $flags -miphoneos-version-min=17.4 ios/bloodkit_uikit.m mac/bloodkit_db.m & pids="$pids $!"
    }
    for p in $pids; do wait "$p" || return 1; done
}

# Every way into SQLite that runs a statement is counted.
no_sql() {
    cat > "$TMP/count.c" <<'CEOF'
#include <sqlite3.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static long g_sql;
static int c_prepare(sqlite3 *d, const char *s, int n, sqlite3_stmt **o, const char **t) { g_sql++; return sqlite3_prepare_v2(d, s, n, o, t); }
static int c_step(sqlite3_stmt *s) { g_sql++; return sqlite3_step(s); }
static int c_exec(sqlite3 *d, const char *s, int (*f)(void *, int, char **, char **), void *a, char **e) { g_sql++; return sqlite3_exec(d, s, f, a, e); }
#define sqlite3_prepare_v2 c_prepare
#define sqlite3_step c_step
#define sqlite3_exec c_exec
#include "bloodkit_db.m"
static uint64_t open_db(const char *path) {
    uint64_t h = 0;
    uint8_t err[256];
    size_t err_len = 0;
    const uint8_t none[4] = {0};
    uint32_t rc = bk_db_open((const uint8_t *)path, strlen(path), none, 4, none, 4, 0, &h, err, sizeof err, &err_len);
    if (rc != 0 || !h) { printf("open failed: %u %.*s\n", rc, (int)err_len, err); exit(1); }
    return h;
}
static void run(uint64_t h, const char *sql) { if (bk_db_exec(h, (const uint8_t *)sql, strlen(sql), NULL, 0) != 0) { printf("failed: %s\n", sql); exit(1); } }
static uint64_t rev(uint64_t h) { return bk_db_table_rev(h, (const uint8_t *)"t", 1); }
int main(int argc, char **argv) {
    uint64_t a = open_db(argv[argc - 1]), b = open_db(argv[argc - 1]);
    run(a, "CREATE TABLE t(id INTEGER PRIMARY KEY, v TEXT)");
    run(a, "INSERT INTO t(v) VALUES('x'),('y')");
    (void)bk_db_poll(b);
    long before = g_sql;
    uint64_t sum = 0;
    for (int i = 0; i < 100000; i++) sum += rev(a);
    long ran = g_sql - before;
    uint64_t r0 = rev(a); run(a, "DELETE FROM t"); uint64_t r1 = rev(a);
    uint64_t s0 = rev(b); uint32_t polled = bk_db_poll(b); uint64_t s1 = rev(b);
    printf("R3P5_METRIC table_rev_calls=100000 table_rev_sql=%ld truncate_moves=%d other_connection_moves=%d counted_sql=%ld\n", ran, r1 != r0, polled == 1 && s1 != s0, g_sql);
    return (ran == 0 && r1 != r0 && polled == 1 && s1 != s0 && before > 0 && sum > 0) ? 0 : 1;
}
CEOF
    xcrun --sdk macosx clang -x objective-c -arch arm64 -mmacosx-version-min=14.0 -std=c23 -fobjc-arc -O1 -Wno-c23-extensions -I"$KIT/mac" \
        "$TMP/count.c" -lsqlite3 -framework Foundation -o "$TMP/count" || return 1
    "$TMP/count" "$TMP/count.db"
}

# Pure tests in the VM, where nothing native can be called.
vm() {
    local out k
    cd "$ROOT" || return 1
    for k in "R3P5 craft:" "R3P5 thumbhash:" "R3P5 validation" "R3P5 sheet"; do
        out="$("$BLOOD" test bloodkit -k "$k" --engine vm 2>&1)" || { echo "$out"; return 1; }
        echo "$k $(echo "$out" | tail -n 1)"
    done
}

# Each app's own tests, those added above, and the craft audit.
apps() {
    local out r
    export BLOOD_CACHE_DIR="$BLOOD_CACHE_DIR/apps"
    cd "$APPS" || return 1
    for r in $RECIPES; do
        out="$("$BLOOD" test "recipes/$r" --engine vm 2>&1)" || { echo "$out"; return 1; }
        echo "$r $(echo "$out" | tail -n 1)"
        /usr/bin/python3 -B "$ROOT/scripts/bk_lint.py" --strict "recipes/$r" || return 1
    done
    for r in notes log; do
        out="$("$BLOOD" test "examples/$r" -k "R3P5 craft audit" --engine vm 2>&1)" || { echo "$out"; return 1; }
        echo "$r $(echo "$out" | tail -n 1)"
    done
}

echo "== native code, SQL count, VM and apps =="
native > "$TMP/native.log" 2>&1 & NATIVE=$!
no_sql > "$TMP/no_sql.log" 2>&1 & NO_SQL=$!
vm > "$TMP/vm.log" 2>&1 & VM=$!
apps > "$TMP/apps.log" 2>&1 & APPS_PID=$!
BAD=""
wait "$NATIVE" && ok "native code compiles without a warning on macOS, iOS and the simulator" || BAD="$BAD native"
wait "$NO_SQL" && ok "Db.table_rev runs no SQL: $(cat "$TMP/no_sql.log")" || BAD="$BAD no_sql"
wait "$VM" && ok "pure tests in the VM" || BAD="$BAD vm"
wait "$APPS_PID" && ok "recipes, Notes and Log: their tests, the four fixed bugs, and 0 craft errors" || BAD="$BAD apps"
if [ -n "$BAD" ]; then for b in $BAD; do echo "-- $b"; cat "$TMP/$b.log"; done; fail "$BAD"; fi
cat "$TMP/vm.log" "$TMP/apps.log"

echo "BK_R3P5_OK ($PASSED checks, ${SECONDS}s)"
