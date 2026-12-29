// BloodKit Local-First SQLite3 host implementation.
// Shared by macOS, iOS and the iOS Simulator through the system libsqlite3.

#import <Foundation/Foundation.h>
#include <TargetConditionals.h>
#include <sqlite3.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <strings.h>
#include <stdatomic.h>
#include "bloodkit_db_abi.h"

#define BK_DB_MAGIC 0x424B4442u
#define BK_DB_APPLICATION_ID 0x424B4442u
#define BK_DB_BLOB_MAGIC 0x424B424Cu
#define BK_STMT_CACHE 16
#define BK_REV_TABLES 64

typedef struct {
    sqlite3_stmt *stmt;
    char *sql;
    size_t len;
    uint64_t writes;   // revs[] slots this statement can write, triggers and cascades included
    bool wide;         // DDL, ROLLBACK, or more tables than there are slots: every table may differ
} BkDbStmt;

typedef struct {
    char *name;
    uint32_t rev;
} BkTableRev;

typedef struct {
    uint32_t magic;
    sqlite3 *db;
    char **tables;
    size_t table_count;
    char last_err[512];
    BkDbStmt stmts[BK_STMT_CACHE];
    size_t stmt_count;
    size_t stmt_next;
    bool in_memory;
    BkTableRev revs[BK_REV_TABLES];
    size_t rev_count;
    uint32_t epoch;           // replaced when any table may have changed; unique in this process
    uint64_t dirty;           // slots written since the last flush
    bool dirty_wide;
    BkDbStmt *recording;      // statement being prepared, for the authorizer
    const char *hook_table;   // last table the update hook saw
    sqlite3_stmt *version_stmt;
    int64_t data_version;
} BkDb;

typedef struct {
    uint32_t magic;
    int len;
    uint8_t *data;
} BkDbBlob;

typedef struct {
    const uint8_t *p;
    size_t len;
    size_t off;
} BkRd;

typedef struct {
    uint8_t *p;
    size_t len;
    size_t cap;
} BkBuf;

static BkDb *db_from_handle(uint64_t handle) {
    if (handle == 0u) return NULL;
    BkDb *d = (BkDb *)(uintptr_t)handle;
    if (d->magic != BK_DB_MAGIC) return NULL;
    return d;
}

static BkDbBlob *blob_from_token(uint64_t token) {
    if (token == 0u) return NULL;
    BkDbBlob *b = (BkDbBlob *)(uintptr_t)token;
    if (b->magic != BK_DB_BLOB_MAGIC) return NULL;
    return b;
}

static void db_set_err(BkDb *d, const char *fmt, ...) {
    if (!d) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(d->last_err, sizeof(d->last_err), fmt, ap);
    va_end(ap);
}

static void db_set_sqlite_err(BkDb *d, const char *what) {
    if (!d) return;
    if (d->db) db_set_err(d, "%s: %s", what, sqlite3_errmsg(d->db));
    else db_set_err(d, "%s", what);
}

static void fill_err(uint8_t *buf, size_t cap, size_t *out_len, const char *msg) {
    size_t n = msg ? strlen(msg) : 0u;
    if (out_len) *out_len = n;
    if (!buf || cap == 0u) return;
    size_t copy = n < cap - 1u ? n : cap - 1u;
    if (copy > 0u && msg) memcpy(buf, msg, copy);
    buf[copy] = 0u;
}

static char *dup_cstr(const char *s) {
    size_t n = strlen(s);
    char *out = (char *)malloc(n + 1u);
    if (!out) return NULL;
    memcpy(out, s, n + 1u);
    return out;
}

static bool rd_u32(BkRd *r, uint32_t *out) {
    if (r->off + 4u > r->len) return false;
    const uint8_t *p = r->p + r->off;
    *out = (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
    r->off += 4u;
    return true;
}

static bool rd_blob(BkRd *r, const uint8_t **out, size_t *out_len) {
    uint32_t n = 0u;
    if (!rd_u32(r, &n)) return false;
    if ((size_t)n > r->len - r->off) return false;
    *out = r->p + r->off;
    *out_len = (size_t)n;
    r->off += (size_t)n;
    return true;
}

static bool bb_reserve(BkBuf *b, size_t extra) {
    if (extra > SIZE_MAX - b->len) return false;
    size_t need = b->len + extra;
    if (need <= b->cap) return true;
    size_t cap = b->cap ? b->cap * 2u : 128u;
    while (cap < need) {
        if (cap > SIZE_MAX / 2u) { cap = need; break; }
        cap *= 2u;
    }
    uint8_t *p = (uint8_t *)realloc(b->p, cap);
    if (!p) return false;
    b->p = p;
    b->cap = cap;
    return true;
}

static bool bb_bytes(BkBuf *b, const void *data, size_t n) {
    if (!bb_reserve(b, n)) return false;
    if (n > 0u) memcpy(b->p + b->len, data, n);
    b->len += n;
    return true;
}

static bool bb_u8(BkBuf *b, uint8_t v) { return bb_bytes(b, &v, 1u); }

static bool bb_u32(BkBuf *b, uint32_t v) {
    uint8_t x[4] = { (uint8_t)(v & 255u), (uint8_t)((v >> 8) & 255u),
                     (uint8_t)((v >> 16) & 255u), (uint8_t)((v >> 24) & 255u) };
    return bb_bytes(b, x, 4u);
}

static bool bb_u64(BkBuf *b, uint64_t v) {
    uint8_t x[8];
    for (int i = 0; i < 8; i++) x[i] = (uint8_t)((v >> (i * 8)) & 255u);
    return bb_bytes(b, x, 8u);
}

static void bb_patch_u32(BkBuf *b, size_t at, uint32_t v) {
    if (at + 4u > b->len) return;
    b->p[at] = (uint8_t)(v & 255u);
    b->p[at + 1u] = (uint8_t)((v >> 8) & 255u);
    b->p[at + 2u] = (uint8_t)((v >> 16) & 255u);
    b->p[at + 3u] = (uint8_t)((v >> 24) & 255u);
}

// ----------------------------------------------------------------------------
// Table revisions: which tables changed, known without running SQL
// ----------------------------------------------------------------------------

static uint32_t next_epoch(void) {
    static _Atomic uint32_t epoch = 0u;
    return atomic_fetch_add_explicit(&epoch, 1u, memory_order_relaxed) + 1u;
}

/// Slot for a table name, added when new; -1 when all are taken.
static int rev_slot(BkDb *d, const char *name) {
    for (size_t i = 0; i < d->rev_count; i++) {
        if (strcasecmp(d->revs[i].name, name) == 0) return (int)i;
    }
    if (d->rev_count == BK_REV_TABLES) return -1;
    char *copy = dup_cstr(name);
    if (!copy) return -1;
    d->revs[d->rev_count] = (BkTableRev){ copy, 0u };
    return (int)d->rev_count++;
}

static void note_write(BkDb *d, const char *table) {
    if (!table || strncasecmp(table, "sqlite_", 7u) == 0) return;
    int slot = rev_slot(d, table);
    uint64_t bit = slot < 0 ? 0u : (uint64_t)1u << slot;
    if (d->recording) {
        d->recording->writes |= bit;
        if (slot < 0) d->recording->wide = true;
    } else {
        d->dirty |= bit;
        if (slot < 0) d->dirty_wide = true;
    }
}

/// SQLite calls this while compiling a statement, once per table it can write. Unlike the update hook that covers
/// `DELETE FROM t` without a WHERE, WITHOUT ROWID tables and rows REPLACE removes. It never refuses anything.
static int db_authorize(void *ctx, int action, const char *a, const char *b, const char *schema, const char *trigger) {
    (void)b; (void)schema; (void)trigger;
    BkDb *d = (BkDb *)ctx;
    if (action == SQLITE_INSERT || action == SQLITE_UPDATE || action == SQLITE_DELETE) {
        note_write(d, a);
    } else if (d->recording
               && ((action >= SQLITE_CREATE_INDEX && action <= SQLITE_CREATE_VIEW)
                   || (action >= SQLITE_DROP_INDEX && action <= SQLITE_DROP_VIEW)
                   || action == SQLITE_ALTER_TABLE || action == SQLITE_ATTACH || action == SQLITE_DETACH
                   || action == SQLITE_CREATE_VTABLE || action == SQLITE_DROP_VTABLE
                   || ((action == SQLITE_TRANSACTION || action == SQLITE_SAVEPOINT) && a && strcmp(a, "ROLLBACK") == 0))) {
        d->recording->wide = true;
    }
    return SQLITE_OK;
}

/// Rows written by SQL this file didn't prepare itself, such as an undo changeset.
static void db_update_hook(void *ctx, int op, const char *schema, const char *table, sqlite3_int64 rowid) {
    (void)op; (void)schema; (void)rowid;
    BkDb *d = (BkDb *)ctx;
    if (table == d->hook_table) return;
    d->hook_table = table;
    note_write(d, table);
}

/// Marks what `st` wrote, if it changed any rows since `before`.
static void note_step(BkDb *d, const BkDbStmt *st, int64_t before) {
    if (st->wide) d->dirty_wide = true;
    else if (sqlite3_total_changes64(d->db) != before) d->dirty |= st->writes;
}

static void rev_discard(BkDb *d) {
    d->dirty = 0u;
    d->dirty_wide = false;
    d->hook_table = NULL;
}

static bool exec_sql(BkDb *d, const char *sql) {
    char *msg = NULL;
    int rc = sqlite3_exec(d->db, sql, NULL, NULL, &msg);
    if (rc != SQLITE_OK) {
        db_set_err(d, "%s", msg ? msg : sqlite3_errmsg(d->db));
        if (msg) sqlite3_free(msg);
        return false;
    }
    if (msg) sqlite3_free(msg);
    return true;
}

static int pragma_int(sqlite3 *db, const char *sql) {
    sqlite3_stmt *st = NULL;
    int value = -1;
    if (sqlite3_prepare_v2(db, sql, -1, &st, NULL) != SQLITE_OK) return -1;
    if (sqlite3_step(st) == SQLITE_ROW) value = sqlite3_column_int(st, 0);
    sqlite3_finalize(st);
    return value;
}

static bool pragma_text_equals(sqlite3 *db, const char *sql, const char *want, bool *ok) {
    sqlite3_stmt *st = NULL;
    *ok = false;
    if (sqlite3_prepare_v2(db, sql, -1, &st, NULL) != SQLITE_OK) return false;
    if (sqlite3_step(st) == SQLITE_ROW) {
        const unsigned char *txt = sqlite3_column_text(st, 0);
        if (txt && strcasecmp((const char *)txt, want) == 0) *ok = true;
    }
    sqlite3_finalize(st);
    return true;
}

static void db_stmt_cache_clear(BkDb *d) {
    for (size_t i = 0; i < BK_STMT_CACHE; i++) {
        if (d->stmts[i].stmt) sqlite3_finalize(d->stmts[i].stmt);
        free(d->stmts[i].sql);
        d->stmts[i].stmt = NULL;
        d->stmts[i].sql = NULL;
        d->stmts[i].len = 0u;
        d->stmts[i].writes = 0u;
        d->stmts[i].wide = false;
    }
    d->stmt_count = 0u;
    d->stmt_next = 0u;
}

/// Publishes the marks as new revisions. Call it once the writes are committed.
static void rev_flush(BkDb *d) {
    if (d->dirty_wide) {
        d->epoch = next_epoch();
        // The schema may have changed, and with it which tables a cached statement's triggers write.
        db_stmt_cache_clear(d);
    } else {
        for (size_t i = 0; i < d->rev_count; i++) {
            if ((d->dirty >> i) & 1u) d->revs[i].rev++;
        }
    }
    rev_discard(d);
}

/// Reads PRAGMA data_version, which moves when another connection commits. -1 on error.
static int64_t read_data_version(BkDb *d) {
    if (!d->version_stmt && sqlite3_prepare_v2(d->db, "PRAGMA data_version;", -1, &d->version_stmt, NULL) != SQLITE_OK) return -1;
    int64_t v = sqlite3_step(d->version_stmt) == SQLITE_ROW ? sqlite3_column_int64(d->version_stmt, 0) : -1;
    sqlite3_reset(d->version_stmt);
    return v;
}

static void db_destroy(BkDb *d) {
    if (!d) return;
    db_stmt_cache_clear(d);
    if (d->version_stmt) sqlite3_finalize(d->version_stmt);
    if (d->db) sqlite3_close_v2(d->db);
    for (size_t i = 0; i < d->rev_count; i++) free(d->revs[i].name);
    for (size_t i = 0; i < d->table_count; i++) free(d->tables[i]);
    free(d->tables);
    d->magic = 0u;
    free(d);
}

static BkDbStmt *db_stmt_get(BkDb *d, const uint8_t *sql, size_t len) {
    for (size_t i = 0; i < d->stmt_count; i++) {
        if (d->stmts[i].len == len && (len == 0u || memcmp(d->stmts[i].sql, sql, len) == 0)) {
            sqlite3_reset(d->stmts[i].stmt);
            return &d->stmts[i];
        }
    }
    if (len > (size_t)INT_MAX) {
        db_set_err(d, "SQL statement is too long");
        return NULL;
    }
    char *copy = (char *)malloc(len + 1u);
    if (!copy) {
        db_set_err(d, "out of memory");
        return NULL;
    }
    memcpy(copy, sql, len);
    copy[len] = 0;
    sqlite3_stmt *st = NULL;
    const char *tail = NULL;
    BkDbStmt rec = { .sql = copy, .len = len };
    d->recording = &rec;
    int rc = sqlite3_prepare_v2(d->db, copy, (int)len, &st, &tail);
    d->recording = NULL;
    if (rc != SQLITE_OK) {
        db_set_err(d, "prepare: %s", sqlite3_errmsg(d->db));
        free(copy);
        return NULL;
    }
    while (tail && *tail) {
        if (*tail != ' ' && *tail != '\t' && *tail != '\n' && *tail != '\r' && *tail != ';') {
            db_set_err(d, "prepare: multiple statements in one slot");
            sqlite3_finalize(st);
            free(copy);
            return NULL;
        }
        tail++;
    }
    if (!st) {
        db_set_err(d, "prepare: empty statement");
        free(copy);
        return NULL;
    }
    size_t slot = d->stmt_count;
    if (slot < BK_STMT_CACHE) {
        d->stmt_count++;
    } else {
        slot = d->stmt_next % BK_STMT_CACHE;
        d->stmt_next = (d->stmt_next + 1u) % BK_STMT_CACHE;
        sqlite3_finalize(d->stmts[slot].stmt);
        free(d->stmts[slot].sql);
    }
    rec.stmt = st;
    d->stmts[slot] = rec;
    return &d->stmts[slot];
}

static bool bind_args(BkDb *d, sqlite3_stmt *st, const uint8_t *args, size_t args_len) {
    if (!args || args_len == 0u) {
        uint32_t expected = (uint32_t)sqlite3_bind_parameter_count(st);
        if (expected != 0u) {
            db_set_err(d, "expected %u bind arguments, got 0", expected);
            return false;
        }
        return true;
    }
    BkRd r = { args, args_len, 0u };
    uint32_t argc = 0u;
    if (!rd_u32(&r, &argc)) {
        db_set_err(d, "malformed bind arguments");
        return false;
    }
    uint32_t expected = (uint32_t)sqlite3_bind_parameter_count(st);
    if (argc != expected) {
        db_set_err(d, "expected %u bind arguments, got %u", expected, argc);
        return false;
    }
    for (uint32_t i = 0; i < argc; i++) {
        if (r.off >= r.len) {
            db_set_err(d, "malformed bind argument");
            return false;
        }
        uint8_t tag = r.p[r.off++];
        int rc = SQLITE_OK;
        if (tag == BK_DB_ARG_NULL) {
            rc = sqlite3_bind_null(st, (int)i + 1);
        } else if (tag == BK_DB_ARG_INT) {
            if (r.off + 8u > r.len) { db_set_err(d, "malformed int argument"); return false; }
            uint64_t bits = 0u;
            for (int k = 0; k < 8; k++) bits |= ((uint64_t)r.p[r.off + (size_t)k]) << (k * 8);
            r.off += 8u;
            rc = sqlite3_bind_int64(st, (int)i + 1, (sqlite3_int64)bits);
        } else if (tag == BK_DB_ARG_REAL) {
            if (r.off + 8u > r.len) { db_set_err(d, "malformed real argument"); return false; }
            uint64_t bits = 0u;
            for (int k = 0; k < 8; k++) bits |= ((uint64_t)r.p[r.off + (size_t)k]) << (k * 8);
            r.off += 8u;
            double v = 0.0;
            memcpy(&v, &bits, sizeof(v));
            rc = sqlite3_bind_double(st, (int)i + 1, v);
        } else if (tag == BK_DB_ARG_TEXT) {
            const uint8_t *data = NULL;
            size_t n = 0u;
            if (!rd_blob(&r, &data, &n) || n > (size_t)INT_MAX) { db_set_err(d, "malformed text argument"); return false; }
            rc = sqlite3_bind_text(st, (int)i + 1, (const char *)data, (int)n, SQLITE_TRANSIENT);
        } else if (tag == BK_DB_ARG_BLOB) {
            const uint8_t *data = NULL;
            size_t n = 0u;
            if (!rd_blob(&r, &data, &n) || n > (size_t)INT_MAX) { db_set_err(d, "malformed blob argument"); return false; }
            rc = sqlite3_bind_blob(st, (int)i + 1, data, (int)n, SQLITE_TRANSIENT);
        } else {
            db_set_err(d, "unknown bind argument tag %u", (unsigned)tag);
            return false;
        }
        if (rc != SQLITE_OK) {
            db_set_sqlite_err(d, "bind");
            return false;
        }
    }
    if (r.off != r.len) {
        db_set_err(d, "trailing bytes in bind arguments");
        return false;
    }
    return true;
}

static bool step_stmt(BkDb *d, sqlite3_stmt *st, const char *what) {
    int rc = sqlite3_step(st);
    if (rc != SQLITE_DONE && rc != SQLITE_ROW) {
        db_set_err(d, "%s: %s", what, sqlite3_errmsg(d->db));
        sqlite3_reset(st);
        return false;
    }
    return true;
}

static char *resolve_db_path(const uint8_t *path, size_t path_len, bool *out_memory, char **out_dir) {
    *out_memory = false;
    *out_dir = NULL;
    char *raw = (char *)malloc(path_len + 1u);
    if (!raw) return NULL;
    if (path_len > 0u && path) memcpy(raw, path, path_len);
    raw[path_len] = 0;
    if (path_len == 0u || strcmp(raw, ":memory:") == 0) {
        free(raw);
        *out_memory = true;
        return dup_cstr(":memory:");
    }
    if (raw[0] == '/') {
        const char *slash = strrchr(raw, '/');
        if (slash && slash != raw) {
            size_t n = (size_t)(slash - raw);
            *out_dir = (char *)malloc(n + 1u);
            if (*out_dir) { memcpy(*out_dir, raw, n); (*out_dir)[n] = 0; }
        }
        return raw;
    }
    char *full = NULL;
    @autoreleasepool {
        NSArray<NSString *> *dirs = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
        NSString *base = dirs.count > 0 ? dirs.firstObject : nil;
        if (!base) base = NSTemporaryDirectory();
        NSString *bundle = [[NSBundle mainBundle] bundleIdentifier];
        if (!bundle || bundle.length == 0u) bundle = @"dev.bloodkit.app";
        NSString *dir = [base stringByAppendingPathComponent:bundle];
        NSString *name = [NSString stringWithUTF8String:raw];
        if (!name) name = [NSString stringWithUTF8String:"state.sqlite"];
        NSString *fullPath = [dir stringByAppendingPathComponent:name];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSError *err = nil;
        if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&err]) {
            full = NULL;
        } else {
            full = dup_cstr(fullPath.UTF8String);
            *out_dir = dup_cstr(dir.UTF8String);
#if TARGET_OS_IPHONE
            NSDictionary *attrs = @{NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication};
            [fm setAttributes:attrs ofItemAtPath:dir error:nil];
#endif
        }
    }
    free(raw);
    return full;
}

uint32_t bk_db_open(
    const uint8_t *path, size_t path_len,
    const uint8_t *migrations, size_t migrations_len,
    const uint8_t *tables, size_t tables_len,
    uint32_t durability,
    uint64_t *out_handle,
    uint8_t *err_buf, size_t err_cap, size_t *out_err_len
) {
    if (out_handle) *out_handle = 0u;
    if (out_err_len) *out_err_len = 0u;
    if (!out_handle) return BK_DB_ERR;

    BkDb *d = (BkDb *)calloc(1u, sizeof(BkDb));
    if (!d) {
        fill_err(err_buf, err_cap, out_err_len, "out of memory");
        return BK_DB_ERR;
    }
    d->magic = BK_DB_MAGIC;
    bool memory = false;
    char *dir = NULL;
    char *cpath = resolve_db_path(path, path_len, &memory, &dir);
    if (!cpath) {
        fill_err(err_buf, err_cap, out_err_len, "cannot resolve database path");
        free(dir);
        db_destroy(d);
        return BK_DB_ERR;
    }
    d->in_memory = memory;

    int rc = sqlite3_open_v2(cpath, &d->db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, NULL);
    if (rc != SQLITE_OK) {
        db_set_err(d, "open: %s", d->db ? sqlite3_errmsg(d->db) : "out of memory");
        goto fail;
    }
    sqlite3_extended_result_codes(d->db, 1);
    sqlite3_busy_timeout(d->db, 5000);
    sqlite3_set_authorizer(d->db, db_authorize, d);
    sqlite3_update_hook(d->db, db_update_hook, d);

#if TARGET_OS_IPHONE
    if (!memory) {
        @autoreleasepool {
            NSString *p = [NSString stringWithUTF8String:cpath];
            if (p) {
                NSDictionary *attrs = @{NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication};
                [[NSFileManager defaultManager] setAttributes:attrs ofItemAtPath:p error:nil];
            }
        }
    }
#endif

    if (!exec_sql(d, "PRAGMA busy_timeout = 5000;")) goto fail;
    if (!exec_sql(d, "PRAGMA temp_store = MEMORY;")) goto fail;
    if (!exec_sql(d, "PRAGMA foreign_keys = ON;")) goto fail;
    if (!memory) {
        if (!exec_sql(d, "PRAGMA journal_mode = WAL;")) goto fail;
        bool is_wal = false;
        if (!pragma_text_equals(d->db, "PRAGMA journal_mode;", "wal", &is_wal) || !is_wal) {
            db_set_err(d, "open: journal_mode is not WAL");
            goto fail;
        }
    }
    if (!exec_sql(d, durability == BK_DB_DURABILITY_FULL
                     ? "PRAGMA synchronous = FULL;"
                     : "PRAGMA synchronous = NORMAL;")) goto fail;

    // Parse migrations list.
    uint32_t mig_count = 0u;
    BkRd mig_rd = { migrations, migrations_len, 0u };
    if (migrations_len > 0u) {
        if (!rd_u32(&mig_rd, &mig_count)) {
            db_set_err(d, "open: malformed migrations blob");
            goto fail;
        }
    }
    int version = pragma_int(d->db, "PRAGMA user_version;");
    if (version < 0) {
        db_set_err(d, "open: cannot read user_version");
        goto fail;
    }
    if ((uint32_t)version > mig_count) {
        db_set_err(d, "open: database is from a newer app version (user_version %d > %u)", version, mig_count);
        goto fail;
    }

    int app_id = pragma_int(d->db, "PRAGMA application_id;");
    if (app_id < 0) {
        db_set_err(d, "open: cannot read application_id");
        goto fail;
    }
    if (app_id != 0 && (uint32_t)app_id != BK_DB_APPLICATION_ID) {
        db_set_err(d, "open: database application_id 0x%08x does not belong to BloodKit", (unsigned)app_id);
        goto fail;
    }
    if (app_id == 0) {
        char sql[64];
        snprintf(sql, sizeof(sql), "PRAGMA application_id = %u;", (unsigned)BK_DB_APPLICATION_ID);
        if (!exec_sql(d, sql)) goto fail;
    }

    for (uint32_t i = 0u; i < mig_count; i++) {
        const uint8_t *sql_ptr = NULL;
        size_t sql_len = 0u;
        if (!rd_blob(&mig_rd, &sql_ptr, &sql_len)) {
            db_set_err(d, "open: malformed migration %u", (unsigned)i);
            goto fail;
        }
        if (i < (uint32_t)version) continue;
        char *sql = (char *)malloc(sql_len + 1u);
        if (!sql) {
            db_set_err(d, "out of memory");
            goto fail;
        }
        if (sql_len > 0u) memcpy(sql, sql_ptr, sql_len);
        sql[sql_len] = 0;
        if (!exec_sql(d, "BEGIN IMMEDIATE;")) { free(sql); goto fail; }
        bool ok = exec_sql(d, sql);
        free(sql);
        if (!ok) {
            (void)exec_sql(d, "ROLLBACK;");
            goto fail;
        }
        char ver_sql[64];
        snprintf(ver_sql, sizeof(ver_sql), "PRAGMA user_version = %u;", (unsigned)(i + 1u));
        if (!exec_sql(d, ver_sql)) {
            (void)exec_sql(d, "ROLLBACK;");
            goto fail;
        }
        if (!exec_sql(d, "COMMIT;")) {
            (void)exec_sql(d, "ROLLBACK;");
            goto fail;
        }
    }

    // Parse explicit base-table list for sqlite3session_attach.
    if (tables_len > 0u) {
        BkRd tab_rd = { tables, tables_len, 0u };
        uint32_t n = 0u;
        if (!rd_u32(&tab_rd, &n)) {
            db_set_err(d, "open: malformed tables blob");
            goto fail;
        }
        d->tables = (char **)calloc(n > 0u ? (size_t)n : 1u, sizeof(char *));
        if (!d->tables) {
            db_set_err(d, "out of memory");
            goto fail;
        }
        for (uint32_t i = 0; i < n; i++) {
            const uint8_t *tp = NULL;
            size_t tl = 0u;
            if (!rd_blob(&tab_rd, &tp, &tl)) {
                db_set_err(d, "open: malformed tables blob");
                goto fail;
            }
            char *t = (char *)malloc(tl + 1u);
            if (!t) {
                db_set_err(d, "out of memory");
                goto fail;
            }
            if (tl > 0u) memcpy(t, tp, tl);
            t[tl] = 0;
            d->tables[d->table_count++] = t;
        }
    }

    rev_discard(d);   // migrations are part of what a new connection starts from
    d->epoch = next_epoch();
    d->data_version = read_data_version(d);

    free(cpath);
    free(dir);
    *out_handle = (uint64_t)(uintptr_t)d;
    return BK_DB_OK;

fail:
    {
        char msg[512];
        snprintf(msg, sizeof(msg), "%s", d->last_err[0] ? d->last_err : "database open failed");
        fill_err(err_buf, err_cap, out_err_len, msg);
    }
    free(cpath);
    free(dir);
    db_destroy(d);
    return BK_DB_ERR;
}

void bk_db_close(uint64_t handle) {
    BkDb *d = db_from_handle(handle);
    if (!d) return;
    db_destroy(d);
}

uint64_t bk_db_table_rev(uint64_t handle, const uint8_t *table, size_t table_len) {
    BkDb *d = db_from_handle(handle);
    if (!d) return 0u;
    uint32_t rev = 0u;
    for (size_t i = 0; i < d->rev_count; i++) {
        const char *name = d->revs[i].name;
        if (strlen(name) == table_len && strncasecmp(name, (const char *)table, table_len) == 0) {
            rev = d->revs[i].rev;
            break;
        }
    }
    return ((uint64_t)d->epoch << 32) | rev;
}

uint32_t bk_db_poll(uint64_t handle) {
    BkDb *d = db_from_handle(handle);
    if (!d) return 0u;
    int64_t v = read_data_version(d);
    if (v < 0 || v == d->data_version) return 0u;
    d->data_version = v;
    d->dirty_wide = true;
    rev_flush(d);
    return 1u;
}

uint32_t bk_db_last_error(uint64_t handle, uint8_t *out_buf, size_t cap) {
    BkDb *d = db_from_handle(handle);
    if (!d) {
        if (out_buf && cap > 0u) out_buf[0] = 0u;
        return 0u;
    }
    size_t n = strlen(d->last_err);
    if (out_buf && cap > 0u) {
        size_t copy = n < cap - 1u ? n : cap - 1u;
        if (copy > 0u) memcpy(out_buf, d->last_err, copy);
        out_buf[copy] = 0u;
    }
    return (uint32_t)n;
}

uint32_t bk_db_exec(
    uint64_t handle,
    const uint8_t *sql, size_t sql_len,
    const uint8_t *args, size_t args_len
) {
    BkDb *d = db_from_handle(handle);
    if (!d) return BK_DB_ERR;
    d->last_err[0] = 0;
    BkDbStmt *ds = db_stmt_get(d, sql, sql_len);
    if (!ds) return BK_DB_ERR;
    sqlite3_stmt *st = ds->stmt;
    if (!bind_args(d, st, args, args_len)) {
        sqlite3_reset(st);
        return BK_DB_ERR;
    }
    int64_t before = sqlite3_total_changes64(d->db);
    bool ok = step_stmt(d, st, "exec");
    // Ends the statement: a RETURNING row left pending would hold the write open.
    if (ok && sqlite3_reset(st) != SQLITE_OK) {
        db_set_sqlite_err(d, "exec");
        ok = false;
    }
    if (!ok) {
        rev_discard(d);
        return BK_DB_ERR;
    }
    note_step(d, ds, before);
    rev_flush(d);
    return BK_DB_OK;
}

uint32_t bk_db_tx(
    uint64_t handle,
    const uint8_t *stmts, size_t stmts_len,
    uint32_t undo,
    uint64_t *out_changeset
) {
    if (out_changeset) *out_changeset = 0u;
    BkDb *d = db_from_handle(handle);
    if (!d) return BK_DB_ERR;
    d->last_err[0] = 0;
    BkRd r = { stmts, stmts_len, 0u };
    uint32_t nstmts = 0u;
    if (!rd_u32(&r, &nstmts)) {
        db_set_err(d, "malformed transaction blob");
        return BK_DB_ERR;
    }
    sqlite3_session *sess = NULL;
    bool in_tx = false;
    if (undo) {
        int rc = sqlite3session_create(d->db, "main", &sess);
        if (rc != SQLITE_OK) {
            db_set_sqlite_err(d, "session create");
            return BK_DB_ERR;
        }
        sqlite3session_enable(sess, 1);
        for (size_t i = 0; i < d->table_count; i++) {
            rc = sqlite3session_attach(sess, d->tables[i]);
            if (rc != SQLITE_OK) {
                db_set_err(d, "session attach %s: %s", d->tables[i], sqlite3_errmsg(d->db));
                sqlite3session_delete(sess);
                return BK_DB_ERR;
            }
        }
    }
    if (!exec_sql(d, "BEGIN IMMEDIATE;")) {
        if (sess) sqlite3session_delete(sess);
        return BK_DB_ERR;
    }
    in_tx = true;
    for (uint32_t i = 0; i < nstmts; i++) {
        const uint8_t *sql = NULL;
        size_t sql_len = 0u;
        const uint8_t *args = NULL;
        size_t args_len = 0u;
        if (!rd_blob(&r, &sql, &sql_len) || !rd_blob(&r, &args, &args_len)) {
            db_set_err(d, "malformed transaction statement %u", (unsigned)i);
            goto fail;
        }
        BkDbStmt *ds = db_stmt_get(d, sql, sql_len);
        if (!ds) goto fail;
        if (!bind_args(d, ds->stmt, args, args_len)) {
            sqlite3_reset(ds->stmt);
            goto fail;
        }
        int64_t before = sqlite3_total_changes64(d->db);
        if (!step_stmt(d, ds->stmt, "tx")) goto fail;
        note_step(d, ds, before);
    }
    if (r.off != r.len) {
        db_set_err(d, "trailing bytes in transaction blob");
        goto fail;
    }
    if (!exec_sql(d, "COMMIT;")) goto fail;
    in_tx = false;
    rev_flush(d);
    if (sess) {
        int n = 0;
        void *blob = NULL;
        int rc = sqlite3session_changeset(sess, &n, &blob);
        sqlite3session_delete(sess);
        sess = NULL;
        if (rc != SQLITE_OK) {
            db_set_sqlite_err(d, "session changeset");
            return BK_DB_ERR;
        }
        if (n > 0 && blob) {
            uint64_t token = 0u;
            BkDbBlob *b = (BkDbBlob *)malloc(sizeof(BkDbBlob));
            if (!b) {
                sqlite3_free(blob);
                db_set_err(d, "out of memory");
                return BK_DB_ERR;
            }
            b->magic = BK_DB_BLOB_MAGIC;
            b->len = n;
            b->data = (uint8_t *)malloc((size_t)n);
            if (!b->data) {
                free(b);
                sqlite3_free(blob);
                db_set_err(d, "out of memory");
                return BK_DB_ERR;
            }
            memcpy(b->data, blob, (size_t)n);
            sqlite3_free(blob);
            token = (uint64_t)(uintptr_t)b;
            if (out_changeset) *out_changeset = token;
        } else if (blob) {
            sqlite3_free(blob);
        }
    }
    return BK_DB_OK;

fail:
    if (in_tx) (void)exec_sql(d, "ROLLBACK;");
    if (sess) sqlite3session_delete(sess);
    rev_discard(d);
    return BK_DB_ERR;
}

static void result_blob_free(BkDbBlob *b) {
    if (!b) return;
    free(b->data);
    b->magic = 0u;
    free(b);
}

uint64_t bk_db_query(
    uint64_t handle,
    const uint8_t *sql, size_t sql_len,
    const uint8_t *args, size_t args_len
) {
    BkDb *d = db_from_handle(handle);
    if (!d) return 0u;
    d->last_err[0] = 0;
    BkDbStmt *ds = db_stmt_get(d, sql, sql_len);
    if (!ds) return 0u;
    sqlite3_stmt *st = ds->stmt;
    if (!bind_args(d, st, args, args_len)) {
        sqlite3_reset(st);
        return 0u;
    }
    int64_t before = sqlite3_total_changes64(d->db);
    int ncols = sqlite3_column_count(st);
    BkBuf buf = { NULL, 0u, 0u };
    bool ok = bb_u32(&buf, (uint32_t)ncols);
    for (int i = 0; ok && i < ncols; i++) {
        const char *name = sqlite3_column_name(st, i);
        size_t n = name ? strlen(name) : 0u;
        ok = n <= (size_t)UINT32_MAX && bb_u32(&buf, (uint32_t)n) && bb_bytes(&buf, name ? name : "", n);
    }
    size_t rows_at = buf.len;
    ok = ok && bb_u32(&buf, 0u);
    uint32_t nrows = 0u;
    while (ok) {
        int rc = sqlite3_step(st);
        if (rc == SQLITE_ROW) {
            for (int i = 0; ok && i < ncols; i++) {
                int type = sqlite3_column_type(st, i);
                if (type == SQLITE_INTEGER) {
                    uint64_t bits = (uint64_t)(sqlite3_int64)sqlite3_column_int64(st, i);
                    ok = bb_u8(&buf, BK_DB_ARG_INT) && bb_u64(&buf, bits);
                } else if (type == SQLITE_FLOAT) {
                    double v = sqlite3_column_double(st, i);
                    uint64_t bits = 0u;
                    memcpy(&bits, &v, sizeof(bits));
                    ok = bb_u8(&buf, BK_DB_ARG_REAL) && bb_u64(&buf, bits);
                } else if (type == SQLITE_TEXT) {
                    const unsigned char *txt = sqlite3_column_text(st, i);
                    int n = sqlite3_column_bytes(st, i);
                    ok = n >= 0 && (size_t)n <= (size_t)UINT32_MAX
                        && bb_u8(&buf, BK_DB_ARG_TEXT) && bb_u32(&buf, (uint32_t)n)
                        && bb_bytes(&buf, txt ? (const void *)txt : (const void *)"", (size_t)(n > 0 ? n : 0));
                } else if (type == SQLITE_BLOB) {
                    const void *bp = sqlite3_column_blob(st, i);
                    int n = sqlite3_column_bytes(st, i);
                    ok = n >= 0 && (size_t)n <= (size_t)UINT32_MAX
                        && bb_u8(&buf, BK_DB_ARG_BLOB) && bb_u32(&buf, (uint32_t)n)
                        && bb_bytes(&buf, bp, (size_t)(n > 0 ? n : 0));
                } else {
                    ok = bb_u8(&buf, BK_DB_ARG_NULL);
                }
            }
            nrows++;
        } else if (rc == SQLITE_DONE) {
            break;
        } else {
            db_set_sqlite_err(d, "query");
            ok = false;
        }
    }
    sqlite3_reset(st);
    // INSERT ... RETURNING and friends write too.
    note_step(d, ds, before);
    rev_flush(d);
    if (!ok) {
        free(buf.p);
        return 0u;
    }
    bb_patch_u32(&buf, rows_at, nrows);
    BkDbBlob *b = (BkDbBlob *)malloc(sizeof(BkDbBlob));
    if (!b) {
        free(buf.p);
        db_set_err(d, "out of memory");
        return 0u;
    }
    b->magic = BK_DB_BLOB_MAGIC;
    b->len = (int)buf.len;
    b->data = buf.p;
    return (uint64_t)(uintptr_t)b;
}

uint64_t bk_db_result_len(uint64_t token) {
    BkDbBlob *b = blob_from_token(token);
    return b ? (uint64_t)b->len : 0u;
}

uint32_t bk_db_result_copy(uint64_t token, uint8_t *out_buf, size_t cap) {
    BkDbBlob *b = blob_from_token(token);
    if (!b) return 0u;
    size_t n = (size_t)b->len < cap ? (size_t)b->len : cap;
    if (n > 0u && out_buf) memcpy(out_buf, b->data, n);
    return (uint32_t)n;
}

void bk_db_result_free(uint64_t token) {
    result_blob_free(blob_from_token(token));
}

uint64_t bk_db_changeset_len(uint64_t token) {
    BkDbBlob *b = blob_from_token(token);
    return b ? (uint64_t)b->len : 0u;
}

uint32_t bk_db_changeset_copy(uint64_t token, uint8_t *out_buf, size_t cap) {
    BkDbBlob *b = blob_from_token(token);
    if (!b) return 0u;
    size_t n = (size_t)b->len < cap ? (size_t)b->len : cap;
    if (n > 0u && out_buf) memcpy(out_buf, b->data, n);
    return (uint32_t)n;
}

uint32_t bk_db_changeset_tables(uint64_t token, uint8_t *out_buf, size_t cap) {
    BkDbBlob *b = blob_from_token(token);
    if (!b) return 0u;
    sqlite3_changeset_iter *it = NULL;
    if (sqlite3changeset_start(&it, b->len, b->data) != SQLITE_OK || !it) return 0u;
    char out[1024];
    size_t len = 0u;
    while (sqlite3changeset_next(it) == SQLITE_ROW) {
        const char *tab = NULL;
        int ncol = 0, op = 0, indirect = 0;
        if (sqlite3changeset_op(it, &tab, &ncol, &op, &indirect) != SQLITE_OK || !tab) continue;
        bool seen = false;
        size_t tl = strlen(tab);
        size_t pos = 0u;
        while (pos < len) {
            const char *comma = (const char *)memchr(out + pos, ',', len - pos);
            size_t seg = comma ? (size_t)(comma - (out + pos)) : len - pos;
            if (seg == tl && memcmp(out + pos, tab, tl) == 0) { seen = true; break; }
            if (!comma) break;
            pos += seg + 1u;
        }
        if (!seen && len + tl + (len > 0u ? 1u : 0u) < sizeof(out)) {
            if (len > 0u) out[len++] = ',';
            memcpy(out + len, tab, tl);
            len += tl;
        }
    }
    sqlite3changeset_finalize(it);
    size_t copy = len < cap ? len : cap;
    if (copy > 0u && out_buf) memcpy(out_buf, out, copy);
    return (uint32_t)len;
}

void bk_db_changeset_free(uint64_t token) {
    result_blob_free(blob_from_token(token));
}

typedef struct {
    uint32_t code;
    int count;
} BkConflictCtx;

static int db_conflict_cb(void *ctx, int eConflict, sqlite3_changeset_iter *it) {
    (void)it;
    BkConflictCtx *c = (BkConflictCtx *)ctx;
    if (c && c->count == 0) c->code = (uint32_t)eConflict;
    if (c) c->count++;
    return SQLITE_CHANGESET_ABORT;
}

uint32_t bk_db_apply(
    uint64_t handle,
    const uint64_t *tokens, size_t count,
    uint32_t invert,
    uint32_t *out_conflict
) {
    if (out_conflict) *out_conflict = 0u;
    BkDb *d = db_from_handle(handle);
    if (!d) return BK_DB_ERR;
    d->last_err[0] = 0;
    if (!exec_sql(d, "BEGIN IMMEDIATE;")) return BK_DB_ERR;
    bool ok = true;
    uint32_t status = BK_DB_OK;
    for (size_t step = 0; step < count; step++) {
        size_t idx = invert ? (count - 1u - step) : step;
        BkDbBlob *b = blob_from_token(tokens[idx]);
        if (!b) {
            db_set_err(d, "invalid changeset token");
            ok = false;
            status = BK_DB_ERR;
            break;
        }
        int n = b->len;
        void *inverted = NULL;
        int apply_n = n;
        void *apply_data = b->data;
        if (invert) {
            int rc = sqlite3changeset_invert(n, b->data, &apply_n, &inverted);
            if (rc != SQLITE_OK) {
                db_set_err(d, "changeset invert failed (%d)", rc);
                ok = false;
                status = BK_DB_ERR;
                break;
            }
            apply_data = inverted;
        }
        BkConflictCtx ctx = { 0u, 0 };
        int rc = sqlite3changeset_apply(d->db, apply_n, apply_data, NULL, db_conflict_cb, &ctx);
        if (inverted) sqlite3_free(inverted);
        if (rc != SQLITE_OK) {
            if (ctx.count > 0 || rc == SQLITE_ABORT) {
                if (out_conflict) *out_conflict = ctx.code;
                db_set_err(d, "changeset conflict (%u)", (unsigned)ctx.code);
                status = BK_DB_CONFLICT;
            } else {
                db_set_err(d, "changeset apply failed (%d): %s", rc, sqlite3_errmsg(d->db));
                status = BK_DB_ERR;
            }
            ok = false;
            break;
        }
    }
    if (ok) {
        if (!exec_sql(d, "COMMIT;")) {
            (void)exec_sql(d, "ROLLBACK;");
            rev_discard(d);
            return BK_DB_ERR;
        }
        rev_flush(d);   // marked by the authorizer and the update hook as the changesets went in
        return BK_DB_OK;
    }
    (void)exec_sql(d, "ROLLBACK;");
    rev_discard(d);
    return status;
}

uint32_t bk_db_pragma_text(
    uint64_t handle,
    const uint8_t *pragma, size_t pragma_len,
    uint8_t *out_buf, size_t cap
) {
    BkDb *d = db_from_handle(handle);
    if (!d) return 0u;
    char *sql = (char *)malloc(pragma_len + 1u);
    if (!sql) return 0u;
    if (pragma_len > 0u && pragma) memcpy(sql, pragma, pragma_len);
    sql[pragma_len] = 0;
    sqlite3_stmt *st = NULL;
    uint32_t out_len = 0u;
    int rc = sqlite3_prepare_v2(d->db, sql, -1, &st, NULL);
    free(sql);
    if (rc != SQLITE_OK) {
        db_set_sqlite_err(d, "pragma");
        return 0u;
    }
    if (sqlite3_step(st) == SQLITE_ROW) {
        const unsigned char *txt = sqlite3_column_text(st, 0);
        if (txt) {
            size_t n = strlen((const char *)txt);
            out_len = (uint32_t)n;
            if (out_buf && cap > 0u) {
                size_t copy = n < cap - 1u ? n : cap - 1u;
                memcpy(out_buf, txt, copy);
                out_buf[copy] = 0u;
            }
        }
    } else {
        db_set_sqlite_err(d, "pragma");
    }
    sqlite3_finalize(st);
    return out_len;
}

uint64_t bk_db_f64_bits(double value) {
    uint64_t bits = 0u;
    memcpy(&bits, &value, sizeof(bits));
    return bits;
}

double bk_db_f64_from_bits(uint64_t bits) {
    double value = 0.0;
    memcpy(&value, &bits, sizeof(value));
    return value;
}
