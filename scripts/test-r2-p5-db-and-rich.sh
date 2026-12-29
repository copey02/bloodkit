#!/usr/bin/env bash
# Verifies and benchmarks R2-P5:
#   - Local-first system SQLite3 (WAL/NORMAL, FTS5, session changeset undo)
#   - Effects.child / Effects.embed (sentinel-safe rebasing)
#   - Pure source-addressable MdDoc / DiffDoc / UiTextLayout kernel
#   - Tier-A PlanSnapshot + O(n log n) LIS diff on --engine vm
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT="$ROOT/bloodkit"
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
BLOOD="${BLOOD:-blood}"
TMP="$(mktemp -d /tmp/bk-r2p5.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
: "${BLOOD_CACHE_DIR:=$TMP/blood-cache}"
export BLOOD_CACHE_DIR
PASSED=0
ok() { PASSED=$((PASSED + 1)); echo "ok    $1"; }
fail() { echo "FAIL  $1"; echo "BK_R2P5_FAIL"; exit 1; }

# 1. Native host compiles warning-free on macOS, iOS and the iOS Simulator, and links sqlite3.
echo "== native host: bloodkit_db.m on all 3 SDKs =="
xcrun --sdk macosx clang -arch arm64 -mmacosx-version-min=14.0 -std=c23 -fobjc-arc -O2 \
    -Wall -Wextra -Werror -Wno-c23-extensions -I"$KIT/mac" \
    -c "$KIT/mac/bloodkit_db.m" -o "$TMP/db-macos.o" || fail "bloodkit_db.m macosx"
xcrun --sdk iphonesimulator clang -arch arm64 -mios-simulator-version-min=17.4 -std=c23 -fobjc-arc -O2 \
    -Wall -Wextra -Werror -Wno-c23-extensions -I"$KIT/mac" \
    -c "$KIT/mac/bloodkit_db.m" -o "$TMP/db-sim.o" || fail "bloodkit_db.m iphonesimulator"
xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=17.4 -std=c23 -fobjc-arc -O2 \
    -Wall -Wextra -Werror -Wno-c23-extensions -I"$KIT/mac" \
    -c "$KIT/mac/bloodkit_db.m" -o "$TMP/db-ios.o" || fail "bloodkit_db.m iphoneos"
cat > "$TMP/ios_link_probe.c" <<'EOF'
#include <stdint.h>
#include "bloodkit_db_abi.h"
int main(void) {
    double v = bk_db_f64_from_bits(bk_db_f64_bits(1.5));
    return v == 1.5 ? 0 : 1;
}
EOF
xcrun --sdk iphonesimulator clang -arch arm64 -mios-simulator-version-min=17.4 -std=c23 -fobjc-arc \
    -I"$KIT/mac" "$TMP/ios_link_probe.c" "$TMP/db-sim.o" -lsqlite3 -framework Foundation \
    -o "$TMP/link-sim" || fail "iOS Simulator link (-lsqlite3)"
xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=17.4 -std=c23 -fobjc-arc \
    -I"$KIT/mac" "$TMP/ios_link_probe.c" "$TMP/db-ios.o" -lsqlite3 -framework Foundation \
    -o "$TMP/link-ios" || fail "iOS link (-lsqlite3)"
ok "bloodkit_db.m compiles cleanly on macOS, iOS and iOS Simulator (+ -lsqlite3 links)"

# 2. Blood checks (types + native tests compile).
"$BLOOD" check --all-errors bloodkit > "$TMP/check.log" 2>&1 || { cat "$TMP/check.log"; fail "blood check bloodkit"; }
ok "blood check --all-errors bloodkit"

# 3. Pure kernel VM tests: Effects.embed, Markdown, Diff, UiTextLayout, PlanSnapshot.
echo "== VM kernel tests =="
VM_OUT="$("$BLOOD" test bloodkit --engine vm \
    -k "R2P5 effects" -k "R2P5 markdown" -k "R2P5 diff" -k "R2P5 layout: wraps" \
    -k "R2P5 layout: stream" -k "R2P5 plan:" 2>&1)" || { echo "$VM_OUT"; fail "VM kernel tests"; }
echo "$VM_OUT"
echo "$VM_OUT" | grep -q "passed=8 failed=0" || fail "VM kernel tests expected 8/8"
ok "pure kernel tests on --engine vm (8/8): Effects.embed + MdDoc/DiffDoc/UiTextLayout + PlanSnapshot"

# 4. Native DB tests: migrations, pragmas, FTS5 undo/redo, conflicts, coalescing.
echo "== native SQLite / undo tests =="
DB_OUT="$("$BLOOD" test bloodkit -k "R2P5 db" --show-output 2>&1)" || { echo "$DB_OUT"; fail "DB tests"; }
echo "$DB_OUT"
echo "$DB_OUT" | grep -q "passed=6 failed=0" || fail "expected 6 DB tests passing"
ok "DB native tests 6/6 (migrations, WAL/NORMAL, FTS5, 100 undo/redo cycles, column/none-found conflicts, coalescing)"

# 5. Rich kernel native timing (12k stream + unchanged 160-item frame).
echo "== rich kernel timing =="
RICH_OUT="$("$BLOOD" test bloodkit -k "R2P5 native timing: 12k" --show-output 2>&1)" || { echo "$RICH_OUT"; fail "rich timing test"; }
echo "$RICH_OUT"
RICH_METRIC="$(echo "$RICH_OUT" | grep 'R2P5_METRIC rich_' | tail -n 1)"
[ -n "$RICH_METRIC" ] || fail "missing rich timing metric"
echo "$RICH_METRIC"

# 6. Snapshot LIS native timing on 500 rows.
echo "== PlanSnapshot LIS timing =="
SNAP_OUT="$("$BLOOD" test bloodkit -k "R2P5 native timing: snapshot" --show-output 2>&1)" || { echo "$SNAP_OUT"; fail "snapshot timing test"; }
echo "$SNAP_OUT"
SNAP_METRIC="$(echo "$SNAP_OUT" | grep 'R2P5_METRIC snapshot_' | tail -n 1)"
[ -n "$SNAP_METRIC" ] || fail "missing snapshot timing metric"
echo "$SNAP_METRIC"

# Verify timing thresholds with exact numbers.
/usr/bin/python3 - "$RICH_METRIC" "$SNAP_METRIC" <<'PY'
import re, sys
rich = dict(re.findall(r'(\w+)=([0-9.]+)', sys.argv[1]))
snap = dict(re.findall(r'(\w+)=([0-9.]+)', sys.argv[2]))
unchanged = float(rich['rich_unchanged_cache_ms'])
stream = float(rich['rich_stream_avg_ms'])
frame = float(rich['rich_frame160_ms'])
lis_avg = float(snap['lis_diff_avg_ms'])
lis_worst = float(snap['lis_diff_worst_ms'])
assert unchanged <= 0.8, f"12k unchanged stream {unchanged} ms > 0.8"
assert stream <= 0.8, f"12k streaming {stream} ms > 0.8"
assert frame <= 0.15, f"160-item unchanged frame {frame} ms > 0.15"
assert lis_avg < 5.0, f"LIS diff avg {lis_avg} ms >= 5"
assert lis_worst < 5.0, f"LIS diff worst {lis_worst} ms >= 5"
print(f"ok    thresholds: stream_avg={stream:.4f}ms<=0.8, unchanged_cache={unchanged:.4f}ms<=0.8, frame160={frame:.4f}ms<=0.15, lis_avg={lis_avg:.4f}ms<5, lis_worst={lis_worst:.4f}ms<5")
PY
ok "rich kernel + snapshot timing thresholds"

# 7. 50 runs of move-to-front LIS diff on --engine vm: 0 flakes.
echo "== VM LIS move-to-front: 50 runs =="
FLAKES=0
RUNS=50
for i in $(seq 1 "$RUNS"); do
    OUT="$("$BLOOD" test bloodkit --engine vm -k "R2P5 plan: move-to-front" 2>&1)" || true
    if ! echo "$OUT" | grep -q "passed=1 failed=0"; then
        FLAKES=$((FLAKES + 1))
        echo "$OUT"
    fi
done
[ "$FLAKES" -eq 0 ] || fail "VM move-to-front flakes=$FLAKES/$RUNS"
echo "R2P5_METRIC vm_lis_runs=$RUNS vm_lis_flakes=$FLAKES"
ok "move-to-front reports 1 move on all 50 --engine vm runs (0 flakes)"

# 8. Native C benchmark for SQLite timings, FTS5 integrity, column conflict abort.
echo "== SQLite native benchmark =="
cat > "$TMP/bench.c" <<'CEOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "bloodkit_db_abi.h"

typedef struct { unsigned char *p; size_t n, cap; } Buf;
static void b_reserve(Buf *b, size_t extra) {
    if (b->n + extra <= b->cap) return;
    size_t c = b->cap ? b->cap * 2 : 256;
    while (c < b->n + extra) c *= 2;
    b->p = (unsigned char *)realloc(b->p, c);
    b->cap = c;
}
static void b_u8(Buf *b, unsigned v) { b_reserve(b, 1); b->p[b->n++] = (unsigned char)v; }
static void b_u32(Buf *b, unsigned v) {
    b_reserve(b, 4);
    b->p[b->n++] = v & 255; b->p[b->n++] = (v >> 8) & 255;
    b->p[b->n++] = (v >> 16) & 255; b->p[b->n++] = (v >> 24) & 255;
}
static void b_i64(Buf *b, long long v) {
    unsigned long long u = (unsigned long long)v;
    b_reserve(b, 8);
    for (int i = 0; i < 8; i++) b->p[b->n++] = (unsigned char)((u >> (i * 8)) & 255);
}
static void b_bytes(Buf *b, const void *d, size_t n) { b_reserve(b, n); if (n) memcpy(b->p + b->n, d, n); b->n += n; }
static void pack_list(Buf *b, const char **items, int n) {
    b_u32(b, (unsigned)n);
    for (int i = 0; i < n; i++) {
        size_t l = strlen(items[i]);
        b_u32(b, (unsigned)l); b_bytes(b, items[i], l);
    }
}
static void pack_args_insert3(Buf *b, long long id, const char *a, const char *c) {
    b_u32(b, 3);
    b_u8(b, BK_DB_ARG_INT); b_i64(b, id);
    b_u8(b, BK_DB_ARG_TEXT); b_u32(b, (unsigned)strlen(a)); b_bytes(b, a, strlen(a));
    b_u8(b, BK_DB_ARG_TEXT); b_u32(b, (unsigned)strlen(c)); b_bytes(b, c, strlen(c));
}
static void pack_tx_many(Buf *b, const char *sql, int n, long long id_base) {
    b_u32(b, (unsigned)n);
    for (int i = 0; i < n; i++) {
        b_u32(b, (unsigned)strlen(sql)); b_bytes(b, sql, strlen(sql));
        Buf a = {0}; pack_args_insert3(&a, id_base + i, "note title text", "body text");
        b_u32(b, (unsigned)a.n); b_bytes(b, a.p, a.n); free(a.p);
    }
}
static void pack_tx_one(Buf *b, const char *sql, long long id) {
    b_u32(b, 1);
    b_u32(b, (unsigned)strlen(sql)); b_bytes(b, sql, strlen(sql));
    Buf a = {0}; pack_args_insert3(&a, id, "title", "body");
    b_u32(b, (unsigned)a.n); b_bytes(b, a.p, a.n); free(a.p);
}
static void pack_args_text_int(Buf *b, const char *s, long long id) {
    b_u32(b, 2);
    b_u8(b, BK_DB_ARG_TEXT); b_u32(b, (unsigned)strlen(s)); b_bytes(b, s, strlen(s));
    b_u8(b, BK_DB_ARG_INT); b_i64(b, id);
}
static double now_ms(void) {
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}
static uint32_t exec_sql_str(uint64_t h, const char *sql) {
    return bk_db_exec(h, (const uint8_t *)sql, strlen(sql), NULL, 0);
}
static uint32_t exec_text_int(uint64_t h, const char *sql, const char *s, long long id) {
    Buf a = {0}; pack_args_text_int(&a, s, id);
    uint32_t rc = bk_db_exec(h, (const uint8_t *)sql, strlen(sql), a.p, a.n);
    free(a.p);
    return rc;
}
static uint32_t tx_update_title(uint64_t h, const char *title, long long id, uint64_t *tok) {
    const char *sql = "UPDATE items SET title=? WHERE id=?";
    Buf tx = {0};
    b_u32(&tx, 1);
    b_u32(&tx, (unsigned)strlen(sql)); b_bytes(&tx, sql, strlen(sql));
    Buf a = {0}; pack_args_text_int(&a, title, id);
    b_u32(&tx, (unsigned)a.n); b_bytes(&tx, a.p, a.n); free(a.p);
    uint32_t rc = bk_db_tx(h, tx.p, tx.n, 1, tok);
    free(tx.p);
    return rc;
}
int main(int argc, char **argv) {
    const char *path = argc > 1 ? argv[1] : ":memory:";
    const char *mig =
        "CREATE TABLE items(id INTEGER PRIMARY KEY, title TEXT NOT NULL, body TEXT NOT NULL, rating REAL NOT NULL DEFAULT 0);\n"
        "CREATE TABLE notes(id INTEGER PRIMARY KEY, title TEXT NOT NULL, body TEXT NOT NULL);\n"
        "CREATE VIRTUAL TABLE notes_fts USING fts5(title, body, content='notes', content_rowid='id', tokenize='porter unicode61 remove_diacritics 2');\n"
        "CREATE TRIGGER notes_ai AFTER INSERT ON notes BEGIN INSERT INTO notes_fts(rowid,title,body) VALUES(new.id,new.title,new.body); END;\n"
        "CREATE TRIGGER notes_ad AFTER DELETE ON notes BEGIN INSERT INTO notes_fts(notes_fts,rowid,title,body) VALUES('delete',old.id,old.title,old.body); END;\n"
        "CREATE TRIGGER notes_au AFTER UPDATE ON notes BEGIN INSERT INTO notes_fts(notes_fts,rowid,title,body) VALUES('delete',old.id,old.title,old.body); INSERT INTO notes_fts(rowid,title,body) VALUES(new.id,new.title,new.body); END;";
    Buf mblob = {0};
    const char *migs[] = { mig };
    pack_list(&mblob, migs, 1);
    const char *tabs[] = { "items", "notes" };
    Buf tblob = {0}; pack_list(&tblob, tabs, 2);
    uint64_t h = 0; unsigned char eb[512]; size_t el = 0;
    uint32_t rc = bk_db_open((const uint8_t *)path, strlen(path), mblob.p, mblob.n, tblob.p, tblob.n, 0, &h, eb, sizeof(eb), &el);
    if (rc) { fprintf(stderr, "open failed: %.*s\n", (int)el, eb); return 1; }
    const char *SQL_ITEMS = "INSERT INTO items(id,title,body) VALUES(?,?,?)";
    // 5,000 rows in one transaction.
    Buf tx5k = {0}; pack_tx_many(&tx5k, SQL_ITEMS, 5000, 1);
    uint64_t cs = 0;
    double t0 = now_ms();
    rc = bk_db_tx(h, tx5k.p, tx5k.n, 0, &cs);
    double t1 = now_ms();
    if (rc) { fprintf(stderr, "tx5k failed\n"); return 1; }
    double tx5k_ms = t1 - t0;
    // 500 single-row autocommits.
    double au0 = now_ms();
    for (int i = 0; i < 500; i++) {
        Buf args = {0}; pack_args_insert3(&args, 100000 + i, "auto title", "auto body");
        rc = bk_db_exec(h, (const uint8_t *)SQL_ITEMS, strlen(SQL_ITEMS), args.p, args.n);
        free(args.p);
        if (rc) { fprintf(stderr, "autocommit failed\n"); return 1; }
    }
    double au1 = now_ms();
    double auto_ms = au1 - au0;
    // 1,000 single-row tx with vs without a micro-session.
    int N = 1000;
    double p0 = now_ms();
    for (int i = 0; i < N; i++) {
        Buf tx = {0}; pack_tx_one(&tx, SQL_ITEMS, 300000 + i);
        rc = bk_db_tx(h, tx.p, tx.n, 0, &cs);
        free(tx.p);
        if (rc) { fprintf(stderr, "plain tx failed\n"); return 1; }
    }
    double p1 = now_ms();
    double s0 = now_ms();
    uint64_t last_cs = 0;
    for (int i = 0; i < N; i++) {
        Buf tx = {0}; pack_tx_one(&tx, SQL_ITEMS, 400000 + i);
        rc = bk_db_tx(h, tx.p, tx.n, 1, &last_cs);
        free(tx.p);
        if (rc) { fprintf(stderr, "undo tx failed\n"); return 1; }
        if (last_cs) bk_db_changeset_free(last_cs);
    }
    double s1 = now_ms();
    double micro_overhead_us = ((s1 - s0) - (p1 - p0)) * 1000.0 / (double)N;
    double micro_total_us = (s1 - s0) * 1000.0 / (double)N;
    // FTS5 integrity after 100 undo/redo cycles; changeset attaches only the base table.
    const char *SQL_NOTES = "INSERT INTO notes(id,title,body) VALUES(?,?,?)";
    uint64_t fts_tok = 0;
    Buf ftx = {0}; pack_tx_one(&ftx, SQL_NOTES, 1);
    rc = bk_db_tx(h, ftx.p, ftx.n, 1, &fts_tok);
    free(ftx.p);
    uint32_t fts_ok = (rc == 0 && fts_tok != 0);
    int cycles = 0;
    if (fts_ok) {
        for (int i = 0; i < 100; i++) {
            uint32_t oc = 0;
            if (bk_db_apply(h, &fts_tok, 1, 1, &oc) != 0) { fts_ok = 0; break; }
            if (bk_db_apply(h, &fts_tok, 1, 0, &oc) != 0) { fts_ok = 0; break; }
            cycles++;
        }
        if (fts_ok && exec_sql_str(h, "INSERT INTO notes_fts(notes_fts) VALUES('integrity-check')") != 0) fts_ok = 0;
        if (fts_ok) {
            const char *q = "SELECT count(*) FROM notes_fts";
            uint64_t tok = bk_db_query(h, (const uint8_t *)q, strlen(q), NULL, 0);
            if (!tok) fts_ok = 0; else bk_db_result_free(tok);
        }
    }
    uint32_t tables_ok = 0;
    if (fts_tok) {
        unsigned char tb[256] = {0};
        uint32_t tl = bk_db_changeset_tables(fts_tok, tb, sizeof(tb));
        if (tl == 5 && memcmp(tb, "notes", 5) == 0) tables_ok = 1;
        bk_db_changeset_free(fts_tok);
    }
    // Column-level conflict abort vs different-column undo on two connections.
    uint32_t conflict_ok = 1;
    uint64_t hb = 0;
    if (strcmp(path, ":memory:") != 0) {
        rc = bk_db_open((const uint8_t *)path, strlen(path), mblob.p, mblob.n, tblob.p, tblob.n, 0, &hb, eb, sizeof(eb), &el);
        if (rc) conflict_ok = 0;
    } else {
        conflict_ok = 0;
    }
    if (conflict_ok) {
        uint64_t tok1 = 0, tok2 = 0;
        const char *sql_body = "UPDATE items SET body='from B' WHERE id=1";
        const char *sql_title_b = "UPDATE items SET title='B title', body='B body' WHERE id=1";
        if (tx_update_title(h, "A title", 1, &tok1) != 0) conflict_ok = 0;
        if (conflict_ok && exec_sql_str(hb, sql_body) != 0) conflict_ok = 0;
        uint32_t oc = 0;
        if (conflict_ok && bk_db_apply(h, &tok1, 1, 1, &oc) != 0) conflict_ok = 0;
        if (conflict_ok && bk_db_apply(h, &tok1, 1, 0, &oc) != 0) conflict_ok = 0;
        if (tok1) bk_db_changeset_free(tok1);
        if (conflict_ok && tx_update_title(h, "A title 2", 1, &tok2) != 0) conflict_ok = 0;
        if (conflict_ok && exec_sql_str(hb, sql_title_b) != 0) conflict_ok = 0;
        oc = 0;
        if (conflict_ok) {
            uint32_t crc = bk_db_apply(h, &tok2, 1, 1, &oc);
            if (crc != BK_DB_CONFLICT || oc != 1u) conflict_ok = 0;
        }
        if (tok2) bk_db_changeset_free(tok2);
    }
    if (hb) bk_db_close(hb);
    printf("R2P5_METRIC sqlite_version=%s sqlite_5k_tx_ms=%.4f sqlite_500_autocommit_ms=%.4f sqlite_micro_overhead_us=%.2f sqlite_micro_total_us=%.2f fts_cycles=%d fts_integrity=%u changeset_tables_ok=%u column_conflict_ok=%u\n",
           sqlite3_libversion(), tx5k_ms, auto_ms, micro_overhead_us, micro_total_us, cycles, fts_ok, tables_ok, conflict_ok);
    free(tx5k.p); free(tblob.p); free(mblob.p);
    bk_db_close(h);
    return (fts_ok && tables_ok && conflict_ok) ? 0 : 1;
}
CEOF
xcrun --sdk macosx clang -std=c23 -fobjc-arc -O2 -I"$KIT/mac" \
    "$TMP/bench.c" "$KIT/mac/bloodkit_db.m" -lsqlite3 -framework Foundation -o "$TMP/bench" || fail "compile DB bench"
DB_METRIC="$("$TMP/bench" "$TMP/bench.sqlite")" || { echo "$DB_METRIC"; fail "DB bench assertions (FTS/conflict/tables)"; }
echo "$DB_METRIC"
/usr/bin/python3 - "$DB_METRIC" <<'PY'
import re, sys
m = dict(re.findall(r'(\w+)=([0-9.a-zA-Z_]+)', sys.argv[1]))
v5k = float(m['sqlite_5k_tx_ms'])
auto = float(m['sqlite_500_autocommit_ms'])
micro = float(m['sqlite_micro_overhead_us'])
total = float(m['sqlite_micro_total_us'])
assert v5k <= 3.0, f"5k tx {v5k} ms > 3.0"
assert auto <= 25.0, f"500 autocommits {auto} ms > 25"
assert micro <= 40.0, f"micro-session overhead {micro} us > 40"
assert m['fts_cycles'] == '100' and m['fts_integrity'] == '1', "FTS integrity failed"
assert m['changeset_tables_ok'] == '1', "session attached shadow tables"
assert m['column_conflict_ok'] == '1', "column conflict abort failed"
print(f"ok    thresholds: 5k_tx={v5k:.4f}ms<=3.0, 500_autocommit={auto:.4f}ms<=25, micro_overhead={micro:.2f}us<=40, micro_total={total:.2f}us")
PY
ok "SQLite timings, FTS5 integrity, base-table attach and column conflict abort"

echo
echo "R2-P5: all $PASSED checks passed."
