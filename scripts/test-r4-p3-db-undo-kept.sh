#!/usr/bin/env bash
# R4-P3: the database in every generated app, `Db.tx` on the app's own Undo, and what a window goes on with after Quit.
#   host   two real Mac windows and SQLite under the address sanitizer: one undo stack, joined edits, empty transactions,
#          conflicts, closed databases, 1,000 edits taken back without a leak, 100 rounds of undo and redo with FTS5
#   blood  the runtime's side: `R4P3 db` (journal, fx.db_watch, two windows, file drops) and `R4P3 kept` (drafts come back,
#          passwords are never stored, the state is written before iOS suspends the app)
#   mac    a new app from `bk new` that opens a database without a `provide` of its own: it is built, used, quit and launched
#          again (goes on where it was), then killed and launched again (starts fresh), then quit with windows that close at
#          Quit (starts fresh)
#   ios    the same app for the simulator
#   ./scripts/test-r4-p3-db-undo-kept.sh [host|blood|mac|ios]
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
. "$(dirname "$0")/lib-test-harness.sh"
PART="${1:-all}"
case "$PART" in all|host|blood|mac|ios) ;; *) echo "unknown part: $PART" >&2; exit 2 ;; esac
test_harness_init bk_r4p3
ID="dev.bloodkit.test.r4p3x$$" # of the app that this test builds: what macOS keeps for it goes too
forget_app() {
    defaults delete "$ID" >/dev/null 2>&1 || true
    rm -rf "$HOME/Library/Saved Application State/$ID.savedState" "$HOME/Library/Preferences/$ID.plist"
}
trap 'forget_app; rm -rf "$TMP_DIR"' EXIT
export BK_BACKGROUND=1

host_test() {
cat > "$TMP_DIR/harness.m" <<'OBJC'
#define BK_HARNESS_FAIL_PREFIX "R4P3_HOST_FAIL"
#include "mac_harness.h"
#include "bloodkit_db_abi.h"

static int g_ok = 0;
#define PASS(fmt, ...) do { g_ok++; printf("ok  %2d " fmt "\n", g_ok, ##__VA_ARGS__); } while (0)

// --- Database calls with packed arguments ---
static void put32(NSMutableData *d, uint32_t v) { [d appendBytes:&v length:4]; }
static void putText(NSMutableData *d, NSString *s) {
    NSData *b = [s dataUsingEncoding:NSUTF8StringEncoding];
    put32(d, (uint32_t)b.length);
    [d appendData:b];
}
static NSData *list(NSArray<NSString *> *items) {
    NSMutableData *d = [NSMutableData data];
    put32(d, (uint32_t)items.count);
    for (NSString *s in items) putText(d, s);
    return d;
}
static NSData *stmts(NSArray<NSString *> *sql) {
    NSMutableData *d = [NSMutableData data];
    put32(d, (uint32_t)sql.count);
    for (NSString *s in sql) { putText(d, s); put32(d, 4); put32(d, 0); } // no arguments
    return d;
}
static uint64_t openDb(void) {
    NSString *words =
        @"CREATE VIRTUAL TABLE notes_fts USING fts5(title, body, content='notes', content_rowid='id');"
         "CREATE TRIGGER ai AFTER INSERT ON notes BEGIN INSERT INTO notes_fts(rowid,title,body) VALUES(new.id,new.title,new.body); END;"
         "CREATE TRIGGER ad AFTER DELETE ON notes BEGIN INSERT INTO notes_fts(notes_fts,rowid,title,body) VALUES('delete',old.id,old.title,old.body); END;"
         "CREATE TRIGGER au AFTER UPDATE ON notes BEGIN INSERT INTO notes_fts(notes_fts,rowid,title,body) VALUES('delete',old.id,old.title,old.body);"
         "INSERT INTO notes_fts(rowid,title,body) VALUES(new.id,new.title,new.body); END;";
    NSData *mig = list(@[@"CREATE TABLE notes(id INTEGER PRIMARY KEY, title TEXT NOT NULL, body TEXT NOT NULL DEFAULT '');", words]);
    NSData *tables = list(@[@"notes"]);
    uint64_t db = 0;
    uint8_t err[256];
    size_t n = 0;
    CHECK(bk_db_open((const uint8_t *)"", 0, mig.bytes, mig.length, tables.bytes, tables.length, 0, &db, err, sizeof(err), &n) == BK_DB_OK,
          "open: %.*s", (int)n, err);
    return db;
}
static uint32_t sql(uint64_t db, NSString *s) { return bk_db_exec(db, (const uint8_t *)s.UTF8String, strlen(s.UTF8String), NULL, 0); }
typedef struct { uint32_t rc, entry, joined; uint64_t set; } Tx;
static Tx tx(uint64_t db, NSArray<NSString *> *what, NSString *label, NSString *key, double at) {
    NSData *s = stmts(what);
    Tx t = {0};
    t.rc = bk_db_tx_ex(db, s.bytes, s.length, (const uint8_t *)label.UTF8String, strlen(label.UTF8String), (const uint8_t *)key.UTF8String,
                       strlen(key.UTF8String), at, &t.set, &t.entry, &t.joined);
    return t;
}
static Tx title(uint64_t db, NSString *to, NSString *label, NSString *key, double at) {
    return tx(db, @[[NSString stringWithFormat:@"UPDATE notes SET title='%@' WHERE id=1", to]], label, key, at);
}
/// The first column of the first row, as text.
static NSString *one(uint64_t db, NSString *s) {
    uint64_t t = bk_db_query(db, (const uint8_t *)s.UTF8String, strlen(s.UTF8String), NULL, 0);
    CHECK(t, "no result for %@", s);
    NSMutableData *d = [NSMutableData dataWithLength:bk_db_result_len(t)];
    bk_db_result_copy(t, d.mutableBytes, d.length);
    bk_db_result_free(t);
    const uint8_t *p = d.bytes;
    uint32_t cols, len, rows;
    memcpy(&cols, p, 4); p += 4;
    for (uint32_t i = 0; i < cols; i++) { memcpy(&len, p, 4); p += 4 + len; }
    memcpy(&rows, p, 4); p += 4;
    if (!rows) return nil;
    uint8_t tag = *p++;
    if (tag == BK_DB_ARG_INT) { int64_t v; memcpy(&v, p, 8); return @(v).stringValue; }
    if (tag != BK_DB_ARG_TEXT) return @"";
    memcpy(&len, p, 4);
    return [[NSString alloc] initWithBytes:p + 4 length:len encoding:NSUTF8StringEncoding];
}
static NSString *now(uint64_t db) { return one(db, @"SELECT title FROM notes WHERE id=1"); }

// --- Windows ---
static uint64_t openWindow(const char *name) {
    uint64_t h = bk_window_create((const uint8_t *)name, strlen(name), 420, 300, 200, 150, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
    CHECK(h, "no window");
    return h;
}
static NSWindow *window(uint64_t h) { return bk_slot_get(h)->window; }
/// The Undo events of a window since the last call, as "a/b/c a/b/c".
static NSArray<NSArray<NSNumber *> *> *undos(uint64_t h) {
    BkEvent evs[256];
    uint32_t n = bk_poll_events(h, evs, 256, 0);
    NSMutableArray *out = [NSMutableArray array];
    for (uint32_t i = 0; i < n; i++) if (evs[i].kind == BK_EV_UNDO) [out addObject:@[@(evs[i].a), @(evs[i].b), @(evs[i].c)]];
    return out;
}
static NSString *menuTitle(uint64_t h) { return window(h).undoManager.undoMenuItemTitle; }
static void cmdZ(uint64_t h) { CHECK([window(h).firstResponder tryToPerform:@selector(undo:) with:nil], "nobody takes Undo"); }

int main(void) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        uint64_t blobs = bk_db_live_blobs();
        uint64_t db = openDb();
        CHECK(sql(db, @"INSERT INTO notes(id,title) VALUES(1,'v0')") == BK_DB_OK, "insert");
        // Before there is a window
        Tx early = title(db, @"early", @"Early", @"", 1);
        uint64_t a = openWindow("A"), b = openWindow("B");
        NSUndoManager *um = window(a).undoManager;
        CHECK(um && um == window(b).undoManager, "two windows, two stacks");
        PASS("two windows share one NSUndoManager");
        CHECK(um.canUndo && [menuTitle(a) isEqualToString:@"Undo Early"], "an edit from before the window: '%@'", menuTitle(a));
        bk_undo_perform(a);
        CHECK([now(db) isEqualToString:@"v0"] && !um.canUndo && um.canRedo, "undo of the first edit");
        CHECK([undos(a) isEqual:(@[@[@(early.entry), @0, @1]])], "the window heard %@", undos(a));
        PASS("an edit made before the first window can be undone in it");
        bk_db_undo_clear(db);
        CHECK(!um.canUndo && !um.canRedo && bk_db_undo_count(db, 1) == 0, "clear");
        PASS("bk_db_undo_clear empties the native stack too");

        Tx none = tx(db, @[@"UPDATE notes SET title='x' WHERE id=99"], @"Nothing", @"", 2);
        CHECK(none.rc == BK_DB_OK && none.entry == 0 && none.set == 0 && !um.canUndo && bk_db_undo_count(db, 0) == 0, "a transaction without rows is a step");
        PASS("a transaction that changes 0 rows makes 0 undo steps");

        Tx one1 = title(db, @"T", @"Type T", @"title:1", 10.0), two = title(db, @"Ti", @"Type Ti", @"title:1", 10.3),
           three = title(db, @"Tit", @"Type Tit", @"title:1", 10.8);
        CHECK(!one1.joined && two.joined && three.joined && two.entry == one1.entry && three.entry == one1.entry, "edits within 500 ms don't join");
        CHECK([menuTitle(a) isEqualToString:@"Undo Type Tit"] && [menuTitle(b) isEqualToString:@"Undo Type Tit"], "the menu says '%@'", menuTitle(b));
        PASS("3 edits of one field, each within 500 ms: 1 native group, \"%s\"", menuTitle(a).UTF8String);
        Tx late = title(db, @"Late", @"Late", @"title:1", 11.31);
        CHECK(!late.joined, "an edit after 510 ms joins");
        cmdZ(b);
        CHECK([now(db) isEqualToString:@"Tit"], "Undo took more than the last edit: %@", now(db));
        cmdZ(b);
        CHECK([now(db) isEqualToString:@"v0"] && !um.canUndo, "one Undo doesn't take back the whole run: %@", now(db));
        PASS("an edit 510 ms later is a step of its own; one Undo takes back a whole run");
        CHECK(undos(a).count + undos(b).count == 2, "not one event for each step");
        [um redo]; [um redo];
        CHECK([now(db) isEqualToString:@"Late"] && !um.canRedo && [menuTitle(a) isEqualToString:@"Undo Late"], "redo: %@", now(db));
        PASS("Redo replays both, in order");
        (void)undos(a); (void)undos(b);

        // Cmd+Z in B for what A wrote: by the time B hears of it, the rows are back
        bk_db_undo_clear(db);
        bk_undo_register(a, 7, (const uint8_t *)"Own", 3);
        Tx fromA = title(db, @"by A", @"Edit in A", @"", 20);
        bk_undo_perform(b);
        CHECK([now(db) isEqualToString:@"Late"], "Undo in B: %@", now(db));
        NSArray *heard = undos(b);
        CHECK([heard isEqual:(@[@[@(fromA.entry), @0, @1]])] && undos(a).count == 0, "B heard %@", heard);
        PASS("Undo in window B takes back what A wrote, and B hears of it once the rows are back");
        bk_undo_perform(b);
        CHECK([undos(a) isEqual:(@[@[@7, @0, @0]])] && undos(b).count == 0, "a step of fx.undo went to another window");
        PASS("a step of fx.undo still goes to the window that made it, after the database's step above it");
        bk_redo_perform(b); bk_redo_perform(a);
        CHECK([now(db) isEqualToString:@"by A"], "redo across windows: %@", now(db));
        (void)undos(a); (void)undos(b);

        // Somebody else's write in between
        CHECK(sql(db, @"UPDATE notes SET title='theirs' WHERE id=1") == BK_DB_OK, "their write");
        for (int i = 0; i < 3; i++) {
            bk_undo_perform(b);
            CHECK([undos(b) isEqual:(@[@[@(fromA.entry), @0, @2]])], "a conflict wasn't told");
            CHECK([now(db) isEqualToString:@"theirs"], "a conflict changed the row: %@", now(db));
            CHECK(um.canUndo && !um.canRedo && [menuTitle(b) isEqualToString:@"Undo Edit in A"] && bk_db_undo_count(db, 0) == 1, "the step is gone: '%@'", menuTitle(b));
        }
        PASS("3 undos that conflict change nothing, keep the step and leave nothing to redo");
        [um undo]; // as AppKit does, without BloodKit's own call around it
        pumpRunLoop(0.05);
        CHECK(um.canUndo && !um.canRedo && [menuTitle(a) isEqualToString:@"Undo Edit in A"], "the native stack isn't rebuilt after AppKit's own undo: '%@'", menuTitle(a));
        PASS("the native stack is rebuilt after a conflict in AppKit's own undo too");
        CHECK(sql(db, @"UPDATE notes SET title='by A' WHERE id=1") == BK_DB_OK, "their undo");
        (void)undos(a); (void)undos(b);
        bk_undo_perform(b); bk_undo_perform(b);
        CHECK([now(db) isEqualToString:@"Late"] && [undos(a) isEqual:(@[@[@7, @0, @0]])], "after the conflict: %@", now(db));
        PASS("the step works once the row is as it was, and the step of fx.undo below it is still there");
        CHECK(um.canRedo && sql(db, @"UPDATE notes SET body='b' WHERE id=1") == BK_DB_OK && bk_db_undo_count(db, 1) == 0, "a barrier leaves something to redo");
        (void)undos(b);
        PASS("a write that can't be undone ends the database's redo steps");

        // The windows come and go, the journal stays
        bk_db_undo_clear(db);
        bk_undo_clear(a);
        Tx kept = title(db, @"kept", @"Kept", @"", 30);
        bk_undo_register(b, 9, (const uint8_t *)"B only", 6);
        bk_undo_register(a, 8, (const uint8_t *)"A only", 6);
        bk_window_destroy(a);
        CHECK([menuTitle(b) isEqualToString:@"Undo B only"], "a closed window left its step: '%@'", menuTitle(b));
        bk_undo_clear(b);
        CHECK(um.canUndo && [menuTitle(b) isEqualToString:@"Undo Kept"], "a closed window took the database's steps: '%@'", menuTitle(b));
        PASS("a closed window takes its own steps along, and leaves the database's");
        um = nil;
        bk_window_destroy(b);
        pumpRunLoop(0.05);
        a = openWindow("A2");
        CHECK([menuTitle(a) isEqualToString:@"Undo Kept"] && bk_db_undo_count(db, 0) == 1, "the next window has '%@'", menuTitle(a));
        bk_undo_perform(a);
        CHECK([now(db) isEqualToString:@"Late"] && [undos(a).firstObject[0] isEqual:@(kept.entry)], "undo in the next window: %@", now(db));
        PASS("the last window closes: the next one gets the database's steps back");

        // Off the main thread the edit is made at once, and Undo has it a moment later
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ (void)title(db, @"worker", @"Worker", @"", 40); dispatch_semaphore_signal(done); });
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        pumpRunLoop(0.05);
        CHECK([now(db) isEqualToString:@"worker"] && [menuTitle(a) isEqualToString:@"Undo Worker"], "from a worker: '%@'", menuTitle(a));
        PASS("an edit of a worker thread is on the main thread's undo stack");

        // More than the journal holds
        bk_db_undo_clear(db);
        for (int i = 0; i < 130; i++) (void)title(db, [NSString stringWithFormat:@"n%d", i], @"Many", @"", 100 + i);
        um = window(a).undoManager;
        int steps = 0;
        while (um.canUndo) { bk_undo_perform(a); steps++; (void)undos(a); }
        CHECK(steps == BK_DB_UNDO_LEVELS && [now(db) isEqualToString:@"n29"], "%d steps, then %@", steps, now(db));
        PASS("130 edits: the last %d can be undone, on the native stack as in the journal", steps);

        // FTS5
        bk_db_undo_clear(db);
        Tx words = tx(db, @[@"INSERT INTO notes(id,title,body) VALUES(2,'quartz crystal','shines')", @"UPDATE notes SET title='quartz one' WHERE id=1",
                            @"DELETE FROM notes WHERE id=1"], @"Words", @"", 300);
        CHECK(words.rc == BK_DB_OK && words.entry, "words");
        // The check counts as a write, after which nothing can be redone: here each round makes the edit anew
        NSString *check = @"INSERT INTO notes_fts(notes_fts, rank) VALUES('integrity-check', 1)", *found = @"SELECT count(*) FROM notes_fts WHERE notes_fts MATCH 'quartz'";
        for (int i = 0; i < 100; i++) {
            bk_undo_perform(a);
            (void)undos(a);
            CHECK(sql(db, check) == BK_DB_OK && [one(db, found) isEqualToString:@"0"], "FTS5 is out of step after undo %d", i);
            CHECK(tx(db, @[@"INSERT INTO notes(id,title,body) VALUES(2,'quartz crystal','shines')", @"DELETE FROM notes WHERE id=1"], @"Words", @"", 301 + i).entry, "again");
            CHECK(sql(db, check) == BK_DB_OK && [one(db, found) isEqualToString:@"1"], "FTS5 is out of step after edit %d", i);
        }
        PASS("100 rounds of undo and new edits: FTS5 passes its integrity check after each");
        bk_undo_perform(a);
        (void)undos(a);
        int rounds = 0;
        for (; rounds < 100; rounds++) { // and with a real redo, checked by what the index finds
            bk_redo_perform(a);
            CHECK([one(db, found) isEqualToString:@"1"], "redo %d", rounds);
            bk_undo_perform(a);
            CHECK([one(db, found) isEqualToString:@"0"], "undo %d", rounds);
            (void)undos(a);
        }
        CHECK(sql(db, check) == BK_DB_OK, "FTS5 is out of step");
        CHECK([one(db, @"PRAGMA integrity_check") isEqualToString:@"ok"], "integrity_check");
        PASS("%d undo/redo cycles: the index finds what the table has, FTS5 and database integrity ok", rounds);

        // Leaks and time
        bk_db_undo_clear(db);
        uint64_t before = bk_db_live_blobs();
        double txMs = 0, undoMs = 0;
        for (int i = 0; i < 1000; i++) {
            double t0 = CACurrentMediaTime();
            Tx t = title(db, [NSString stringWithFormat:@"c%d", i], @"Cycle", @"", 1000 + i);
            double t1 = CACurrentMediaTime();
            bk_undo_perform(a);
            undoMs += (CACurrentMediaTime() - t1) * 1e3;
            txMs += (t1 - t0) * 1e3;
            CHECK(t.entry, "cycle %d", i);
            (void)undos(a);
        }
        bk_db_undo_clear(db);
        CHECK(bk_db_live_blobs() == before, "%llu blobs leaked", bk_db_live_blobs() - before);
        PASS("1,000 edits and undos leak 0 blobs");
        printf("R4P3_METRIC %s tx_ms=%.4f native_undo_ms=%.4f leaked_blobs=%llu fts_cycles=%d undo_levels=%d\n", bkSanitized ? "asan" : "release",
               txMs / 1000, undoMs / 1000, bk_db_live_blobs() - before, rounds + 100, steps);

        // The database goes away under the steps
        Tx last = title(db, @"last", @"Last", @"", 5000);
        CHECK(um.canUndo, "no step");
        bk_db_close(db);
        CHECK(!um.canUndo && !um.canRedo, "steps of a closed database: '%@'", menuTitle(a));
        bk_undo_perform(a); cmdZ(a);
        CHECK(undos(a).count == 0, "a closed database sent an event");
        PASS("closing the database takes its steps off the native stack, and Undo does nothing");
        uint32_t conflict = 0;
        CHECK(bk_db_undo_apply(db, 0, 0, &conflict) == BK_DB_STALE && bk_db_undo_apply(db, last.entry, 1, &conflict) == BK_DB_STALE, "undo on a closed database");
        CHECK(bk_db_apply(db, &last.set, 1, 1, &conflict) != BK_DB_OK && bk_db_changeset_len(last.set) == 0 && tx(db, @[@"SELECT 1"], @"", @"", 0).rc != BK_DB_OK, "a stale changeset");
        bk_db_close(db); bk_db_close(0); bk_db_changeset_free(last.set); bk_db_changeset_free(last.set); bk_db_result_free(last.set);
        PASS("undo, apply, a second close and a second free on stale handles are refused");
        uint64_t next = openDb();
        CHECK(next != db && bk_db_undo_apply(db, 0, 0, &conflict) == BK_DB_STALE && sql(db, @"SELECT 1") != BK_DB_OK && bk_db_rev(db) == 0, "an old handle opens the new database");
        PASS("another database in the same slot is not the old one");
        // Closed while its undo step is on the main queue
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            (void)sql(next, @"INSERT INTO notes(id,title) VALUES(1,'v0')");
            for (int i = 0; i < 50; i++) (void)title(next, [NSString stringWithFormat:@"r%d", i], @"Race", @"", i);
            bk_db_close(next);
            dispatch_semaphore_signal(done);
        });
        while (dispatch_semaphore_wait(done, DISPATCH_TIME_NOW)) { bk_undo_perform(a); (void)undos(a); pumpRunLoop(0.002); }
        pumpRunLoop(0.05);
        CHECK(!window(a).undoManager.canUndo && bk_db_live_blobs() == blobs, "%llu blobs left, can undo %d", bk_db_live_blobs() - blobs, window(a).undoManager.canUndo);
        PASS("a worker edits and closes the database while Undo is used: no step and no blob is left");
        bk_window_destroy(a);
        printf("R4P3_HOST_PASS %d\n", g_ok);
    }
    return 0;
}
OBJC
    local kind
    for kind in asan release; do
        local san=() flag=false
        [[ $kind == asan ]] && { san=(-g -fsanitize=address,undefined -fno-sanitize-recover=undefined); flag=true; }
        mac_host_compile "$TMP_DIR/host-$kind" "$TMP_DIR/harness.m" -std=gnu23 -O1 "-DbkSanitized=$flag" ${san[@]+"${san[@]}"} \
            "$BLOODKIT_DIR/mac/bloodkit_db.m" -lsqlite3 &
    done
    wait
    for kind in asan release; do
        "$TMP_DIR/host-$kind" > "$TMP_DIR/host-$kind.log" 2>&1 || { cat "$TMP_DIR/host-$kind.log"; echo "R4P3_FAIL: host ($kind)"; return 1; }
        grep -q '^R4P3_HOST_PASS' "$TMP_DIR/host-$kind.log" || { cat "$TMP_DIR/host-$kind.log"; return 1; }
        ! grep -q 'ERROR: AddressSanitizer\|runtime error:' "$TMP_DIR/host-$kind.log" || { cat "$TMP_DIR/host-$kind.log"; return 1; }
    done
    cat "$TMP_DIR/host-asan.log"
    grep R4P3_METRIC "$TMP_DIR/host-release.log"
}

blood_test() {
    local out
    out="$(cd "$ROOT" && blood test bloodkit -k "R4P3 db" -k "R4P3 kept" 2>&1)" || { echo "$out"; return 1; }
    echo "$out" | tail -1
    echo "$out" | grep -q 'passed=9 failed=0 skipped=0 refused=0' || { echo "$out"; echo "R4P3_FAIL: expected 9 tests"; return 1; }
}

# A new app whose own code has no `provide`
new_app() {
    "$ROOT/bin/bk" new "Kept App" "$ID" "$1" > "$1.log" 2>&1 || { cat "$1.log"; return 1; }
    cat > "$1/kept_app/src/state.blood" <<'BLOOD'
namespace kept_app

pub const APP_TITLE: str = "Kept App"

pub struct Data { pub db: bloodkit.Db, pub titles: Vec<str> }
pub struct Win { pub tab: str, pub path: bloodkit.NavPath, pub note: str, pub pass: str }
pub enum Msg { Start, Reload, Add, Go }

pub fn init_data() -> Data needs { bloodkit.BkDbHost } {
    let db = bloodkit.Db.open("", ["CREATE TABLE note(id INTEGER PRIMARY KEY, title TEXT NOT NULL);"], ["note"], .Normal)
    Data { db: db, titles: [] }
}

pub fn init_win() -> Win { Win { tab: "one", path: bloodkit.NavPath.new(), note: "", pass: "" } }

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) needs { bloodkit.BkDbHost } {
    match msg {
        .Start => fx.db_watch(.Reload),
        .Reload => data.titles = titles(mut data.db),
        .Add => {
            let _ = data.db.tx("Add Note", [bloodkit.DbStmt.new("INSERT INTO note(title) VALUES(?)").arg(bloodkit.DbArg.text("A note"))], "")
            data.titles = titles(mut data.db)
            fx.undo_notice("Note Added", "Undo")
        },
        .Go => {
            win.tab = "two"
            win.path.push("deep", "Deep")
        },
    }
}

pub fn titles(mut db: bloodkit.Db) -> Vec<str> needs { bloodkit.BkDbHost } {
    let out: Vec<str> = []
    let rows = db.query("SELECT title FROM note ORDER BY id", [])
    for i in 0..rows.rows.len() { out.push(rows.rows[i][0].as_str() ?? "") }
    out
}
BLOOD
    cat > "$1/kept_app/src/draw.blood" <<'BLOOD'
namespace kept_app

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title(APP_TITLE)
    app.on_startup(.Start)
    app.active_destination(mut win.tab)
    app.nav_path(mut win.path)
    app.menu("Test") { m =>
        m.item("Go", "", 0u32, true, .Go)
        m.item("Add", "", 0u32, true, .Add)
        m.item("At ${win.tab} ${win.path.depth()} notes ${data.titles.len()} pass ${win.pass.len()} note ${win.note}", "", 0u32, true, .Reload)
    }
    app.destination("one", "One", "1.circle") { d => d.virtual_list("list", data.titles.len()) { r => r.title(data.titles[r.index]) } }
    app.destination("two", "Two", "2.circle") { d =>
        d.virtual_list("other", 1u64) { r => r.title("Row") }
        if win.path.depth() > 0u64 {
            d.pushed_page("deep", "Deep") { p =>
                p.form { f =>
                    f.section("Draft") { s =>
                        s.text_field("note", "Note", mut win.note, "Note")
                        s.text_field_secure("pass", "Password", mut win.pass, "Password")
                    }
                }
            }
        }
    }
}
BLOOD
    printf 'namespace kept_app\n\ntest "the state starts empty" { assert(init_win().path.is_empty()) }\n' > "$1/kept_app/src/tests.blood"
    ! grep -rn "provide" "$1/kept_app/src" || { echo "R4P3_FAIL: the app has a provide"; return 1; }
}

mac_test() {
# In the app: it plays the person, and then says in a file what it sees.
cat > "$TMP_DIR/driver.m" <<'OBJC'
#import <Cocoa/Cocoa.h>
static NSMutableString *g_log;
static void say(NSString *s) { [g_log appendFormat:@"%@\n", s]; [g_log writeToFile:@(getenv("R4P3_LOG")) atomically:YES encoding:NSUTF8StringEncoding error:nil]; }
static void finish(NSString *how) {
    say(how);
    kill(getpid(), SIGKILL); // not a Quit
}
static NSMenuItem *item(NSMenu *menu, NSString *title) {
    for (NSMenuItem *i in menu.itemArray) {
        NSMenuItem *hit = i.submenu ? item(i.submenu, title) : ([i.title hasPrefix:title] ? i : nil);
        if (hit) return hit;
    }
    return nil;
}
static void press(NSString *title) {
    NSMenuItem *i = item(NSApp.mainMenu, title);
    if (!i || ![NSApp sendAction:i.action to:i.target from:i]) finish([NSString stringWithFormat:@"BAD no menu item %@", title]);
}
static NSWindow *page(void) {
    for (NSWindow *w in NSApp.windows) if (w.visible && [NSStringFromClass(w.class) isEqualToString:@"BKWindow"]) return w;
    return nil;
}
static void fields(NSView *v, NSMutableArray *into) {
    if ([v isKindOfClass:NSTextField.class] && ((NSTextField *)v).editable && !v.hiddenOrHasHiddenAncestor) [into addObject:v];
    for (NSView *s in v.subviews) fields(s, into);
}
static NSTextField *field(BOOL secure) {
    NSMutableArray<NSTextField *> *all = [NSMutableArray array];
    fields(page().contentView, all);
    for (NSTextField *f in all) if ([f isKindOfClass:NSSecureTextField.class] == secure) return f;
    return nil;
}
static NSString *at(void) { return item(NSApp.mainMenu, @"At ").title ?: @""; }
/// Runs each step once its condition holds.
typedef struct { BOOL (^when)(void); void (^then)(void); } Step;
static Step g_steps[16];
static int g_step, g_count, g_tries;
static void add(BOOL (^when)(void), void (^then)(void)) { g_steps[g_count++] = (Step){when, then}; }
static void type(BOOL secure, NSString *text) {
    [page() makeFirstResponder:field(secure)];
    NSTextView *editor = (NSTextView *)page().firstResponder;
    if (![editor isKindOfClass:NSTextView.class]) finish(@"BAD no field editor");
    [editor insertText:text replacementRange:editor.selectedRange];
}
static void tick(void) {
    if (g_step < g_count && g_steps[g_step].when()) { g_tries = 0; g_steps[g_step++].then(); }
    else if (++g_tries > 200) finish([NSString stringWithFormat:@"BAD step %d never came: %@", g_step, at()]);
    if (g_step < g_count) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ tick(); });
}
__attribute__((constructor)) static void start(void) {
    unsetenv("DYLD_INSERT_LIBRARIES");
    g_log = [NSMutableString new];
    BOOL use = !strcmp(getenv("R4P3_DO"), "use");
    if (use) {
        add(^{ return (BOOL)[at() isEqualToString:@"At one 0 notes 0 pass 0 note "]; }, ^{ press(@"Go"); });
        add(^{ return (BOOL)(field(NO) && field(YES)); }, ^{ type(NO, @"a draft"); });
        add(^{ return [at() hasSuffix:@"note a draft"]; }, ^{ type(YES, @"hunter2secret"); });
        add(^{ return [at() containsString:@"pass 13"]; }, ^{ [page() makeFirstResponder:nil]; press(@"Add"); });
        add(^{ return (BOOL)([at() containsString:@"notes 1"] && [page().undoManager.undoMenuItemTitle isEqualToString:@"Undo Add Note"]); },
            ^{ say(@"ok  the menu says Undo Add Note"); [page().undoManager undo]; });
        add(^{ return [at() containsString:@"notes 0"]; }, ^{ say(@"ok  Undo takes the row back, and fx.db_watch reads it anew"); [page().undoManager redo]; });
        add(^{ return [at() containsString:@"notes 1"]; }, ^{ say([@"ok  used: " stringByAppendingString:at()]); });
        __block int wait = 0;
        add(^{ return (BOOL)(++wait > 10); }, ^{ press(@"Quit "); });
    } else {
        __block int wait = 0; // for what comes back, or to be sure that nothing does
        add(^{ return (BOOL)(page() != nil && at().length > 0 && ++wait > 25); }, ^{
            NSTextField *plain = field(NO), *secret = field(YES);
            finish([NSString stringWithFormat:@"%@ | field %@ | password %@", at(), plain ? plain.stringValue : @"none", secret ? @(secret.stringValue.length) : @"none"]);
        });
    }
    dispatch_async(dispatch_get_main_queue(), ^{ tick(); });
}
OBJC
    local app="$TMP_DIR/mac-app" bin bad=0 log="$TMP_DIR/seen" got
    new_app "$app"
    mac_driver_compile "$TMP_DIR/driver.m" "$TMP_DIR/driver.dylib"
    (cd "$app" && ./bin/bk build mac) > "$TMP_DIR/mac.log" 2>&1 || { cat "$TMP_DIR/mac.log"; echo "R4P3_FAIL: the Mac app does not build"; return 1; }
    echo "ok  bk new, Db.open, Db.tx and fx.db_watch without a provide: built for the Mac"
    bin="$(find "$app/build" -path '*Kept App.app/Contents/MacOS/*' -type f | head -1)"
    [[ -n "$bin" ]] || { echo "R4P3_FAIL: no Mac app"; return 1; }
    ! nm "$bin" 2>/dev/null | grep -v ' _bk_dev_warn$' | grep -E 'ui_dev_|dev_keep|dev_check|bk_dev_' || { echo "R4P3_FAIL: code of the dev loop in a release build"; return 1; }
    echo "ok  no code of the dev loop in the release build"
    launch() {
        rm -f "$log"
        # Its own process ends each run, and `timeout` one that hangs
        (R4P3_DO="$1" R4P3_LOG="$log" DYLD_INSERT_LIBRARIES="$TMP_DIR/driver.dylib" exec "$bin" --bk-background -NSQuitAlwaysKeepsWindows "$2") > "$TMP_DIR/run.log" 2>&1 &
        local pid=$! i
        for ((i = 0; i < 300; i++)); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
        kill -9 "$pid" 2>/dev/null && { echo "BAD the app hangs"; bad=1; }
        wait "$pid" 2>/dev/null || true
        [[ -s "$log" ]] || { echo "BAD the app said nothing"; tail -20 "$TMP_DIR/run.log"; bad=1; touch "$log"; }
        ! grep BAD "$log" || bad=1
    }
    want() { if [[ "$2" == "$3" ]]; then echo "ok  $1: $2"; else echo "BAD $1: '$2', expected '$3'"; bad=1; fi; }
    launch use YES; grep '^ok' "$log" || true
    got="$(defaults export "$ID" - 2>/dev/null)"
    if [[ "$got" == *"a draft"* ]]; then echo "ok  the draft is in the app's defaults"; else echo "BAD no draft stored"; bad=1; fi
    if [[ "$got" == *hunter2* ]] || grep -rqs hunter2 "$HOME/Library/Preferences/$ID.plist" "$HOME/Library/Saved Application State/$ID.savedState"; then
        echo "BAD the password is stored"; bad=1; else echo "ok  the password is stored nowhere"; fi
    # What the shell says about a killed app goes away
    launch look YES 2>/dev/null; want "after Quit" "$(cat "$log")" "At two 1 notes 0 pass 0 note a draft | field a draft | password 0"
    launch look YES 2>/dev/null; want "after a kill" "$(cat "$log")" "At one 0 notes 0 pass 0 note  | field none | password none"
    launch use NO
    launch look NO 2>/dev/null; want "after Quit, if windows close with it" "$(cat "$log")" "At one 0 notes 0 pass 0 note  | field none | password none"
    return $bad
}

ios_test() {
    local app="$TMP_DIR/ios-app" bin
    new_app "$app"
    (cd "$app" && ./bin/bk build ios) > "$TMP_DIR/ios.log" 2>&1 || { cat "$TMP_DIR/ios.log"; echo "R4P3_FAIL: the iOS app does not build"; return 1; }
    echo "ok  bk new, Db.open, Db.tx and fx.db_watch without a provide: built for the iOS simulator"
    bin="$(find "$app/build" -path '*Kept App.app/Kept App' -type f | head -1)"
    [[ -n "$bin" ]] || { echo "R4P3_FAIL: no iOS app"; return 1; }
    ! nm "$bin" 2>/dev/null | grep -v ' _bk_dev_warn$' | grep -E 'ui_dev_|dev_keep|dev_check|bk_dev_' || { echo "R4P3_FAIL: code of the dev loop in a release build"; return 1; }
}

START=$SECONDS
PARTS=(host blood mac ios)
[[ "$PART" == all ]] || PARTS=("$PART")
PIDS=()
for p in "${PARTS[@]}"; do ("${p}_test") > "$TMP_DIR/$p.out" 2>&1 & PIDS+=($!); done
BAD=0
for i in "${!PARTS[@]}"; do
    if wait "${PIDS[$i]}"; then state=pass; else state=FAIL; BAD=1; fi
    echo "== ${PARTS[$i]}: $state"
    cat "$TMP_DIR/${PARTS[$i]}.out"
done
(( BAD == 0 )) || { echo "R4P3_FAIL"; exit 1; }
echo "R4P3_ALL_PASS ($PART, $((SECONDS - START)) s)"
