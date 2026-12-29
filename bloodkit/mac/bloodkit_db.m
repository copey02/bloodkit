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
#include <pthread.h>
#include <time.h>
#include "bloodkit_db_abi.h"
#include "bloodkit_undo_bridge.h"

#define BK_DB_APPLICATION_ID 0x424B4442u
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

/// One step of the undo journal: a transaction, and those that joined it.
typedef struct {
    uint32_t id;
    bool conflicted;
    double stamp;
    char *label;
    char *key;        // "" once no edit may join
    uint64_t *sets;   // changeset tokens, oldest first
    size_t count;
    size_t cap;
} BkUndoEntry;

typedef struct {
    BkUndoEntry *v;   // the next step to take is the last
    size_t n;
    size_t cap;
} BkUndoStack;

typedef struct {
    BkUndoStack undo;
    BkUndoStack redo;
} BkDbUndo;

typedef struct {
    uint64_t handle;
    pthread_mutex_t lock;     // held during each call; recursive, since the native undo stack calls back
    int refs;                 // calls under way, and one for the handle; guarded by g_live_lock
    bool closed;
    BkDbUndo journal;
    uint32_t opened;          // the first epoch, so that two connections never share a bk_db_rev
    uint32_t commits;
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

/// A query's result or a changeset. It lives as long as its token.
typedef struct {
    int len;
    uint8_t *data;
    uint64_t journal; // the connection whose journal holds this changeset, or 0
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

// ----------------------------------------------------------------------------
// Live handles: what a number from outside may still name
// ----------------------------------------------------------------------------

typedef struct {
    void *ptr;
    uint32_t gen;       // never 0, so no handle is
    uint32_t next_free; // index + 1
} BkLiveSlot;

typedef struct {
    BkLiveSlot *v;
    uint32_t n;
    uint32_t cap;
    uint32_t free_head;
    uint32_t live;
} BkLiveTable;

static pthread_mutex_t g_live_lock = PTHREAD_MUTEX_INITIALIZER;
static BkLiveTable g_live_dbs;
static BkLiveTable g_live_blobs;

/// 0 when out of memory.
static uint64_t live_add(BkLiveTable *t, void *ptr) {
    pthread_mutex_lock(&g_live_lock);
    uint32_t i = 0u;
    if (t->free_head) {
        i = t->free_head - 1u;
        t->free_head = t->v[i].next_free;
    } else {
        if (t->n == t->cap) {
            uint32_t cap = t->cap ? t->cap * 2u : 16u;
            BkLiveSlot *v = (BkLiveSlot *)realloc(t->v, (size_t)cap * sizeof(BkLiveSlot));
            if (!v) {
                pthread_mutex_unlock(&g_live_lock);
                return 0u;
            }
            t->v = v;
            t->cap = cap;
        }
        i = t->n++;
        t->v[i].gen = 1u;
    }
    t->v[i].ptr = ptr;
    t->live++;
    uint64_t handle = ((uint64_t)t->v[i].gen << 32) | (i + 1u);
    pthread_mutex_unlock(&g_live_lock);
    return handle;
}

/// Call it with g_live_lock held.
static BkLiveSlot *live_slot(BkLiveTable *t, uint64_t handle) {
    uint32_t i = (uint32_t)handle;
    if (i == 0u || i > t->n) return NULL;
    BkLiveSlot *s = &t->v[i - 1u];
    return s->ptr && s->gen == (uint32_t)(handle >> 32) ? s : NULL;
}

static void *live_get(BkLiveTable *t, uint64_t handle) {
    pthread_mutex_lock(&g_live_lock);
    BkLiveSlot *s = live_slot(t, handle);
    void *ptr = s ? s->ptr : NULL;
    pthread_mutex_unlock(&g_live_lock);
    return ptr;
}

static void *live_remove(BkLiveTable *t, uint64_t handle) {
    pthread_mutex_lock(&g_live_lock);
    BkLiveSlot *s = live_slot(t, handle);
    void *ptr = NULL;
    if (s) {
        ptr = s->ptr;
        s->ptr = NULL;
        if (++s->gen == 0u) s->gen = 1u;
        s->next_free = t->free_head;
        t->free_head = (uint32_t)handle;
        t->live--;
    }
    pthread_mutex_unlock(&g_live_lock);
    return ptr;
}

static void db_destroy(BkDb *d);
static void journal_clear(BkDb *d);

static void db_unref(BkDb *d) {
    pthread_mutex_lock(&g_live_lock);
    bool last = --d->refs == 0;
    pthread_mutex_unlock(&g_live_lock);
    if (last) db_destroy(d);
}

static void db_leave(BkDb **held) {
    if (!*held) return;
    pthread_mutex_unlock(&(*held)->lock);
    db_unref(*held);
}

/// The open connection, locked and kept until `db_leave`. NULL for a handle that is closed or was never given out.
static BkDb *db_enter(uint64_t handle) {
    pthread_mutex_lock(&g_live_lock);
    BkLiveSlot *s = live_slot(&g_live_dbs, handle);
    BkDb *d = s ? (BkDb *)s->ptr : NULL;
    if (d) d->refs++;
    pthread_mutex_unlock(&g_live_lock);
    if (!d) return NULL;
    pthread_mutex_lock(&d->lock);
    if (!d->closed) return d;
    db_leave(&d); // closed while this call waited
    return NULL;
}

/// The connection for the rest of the function.
#define BK_DB_ENTER(d, handle) __attribute__((cleanup(db_leave))) BkDb *d = db_enter(handle)

static BkDbBlob *blob_from_token(uint64_t token) { return (BkDbBlob *)live_get(&g_live_blobs, token); }

/// Gives `data`, from malloc, a token. Frees it and returns 0 when out of memory.
static uint64_t blob_add(uint8_t *data, size_t len) {
    BkDbBlob *b = len <= (size_t)INT_MAX ? (BkDbBlob *)calloc(1u, sizeof(BkDbBlob)) : NULL;
    if (b) {
        b->len = (int)len;
        b->data = data;
        uint64_t token = live_add(&g_live_blobs, b);
        if (token) return token;
    }
    free(b);
    free(data);
    return 0u;
}

static void blob_free(uint64_t token) {
    BkDbBlob *b = (BkDbBlob *)live_remove(&g_live_blobs, token);
    if (!b) return;
    free(b->data);
    free(b);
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

/// Ends a failed transaction. The error is the one that led here, also when SQLite has rolled back by itself already.
static void roll_back(BkDb *d) {
    sqlite3_exec(d->db, "ROLLBACK;", NULL, NULL, NULL);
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
    pthread_mutex_destroy(&d->lock);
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

// ----------------------------------------------------------------------------
// The undo journal
// ----------------------------------------------------------------------------

static uint32_t next_entry_id(void) {
    static _Atomic uint32_t last = 0u; // one count for all connections: they share the app's native stack
    uint32_t id = atomic_fetch_add_explicit(&last, 1u, memory_order_relaxed) + 1u;
    return id ? id : next_entry_id();
}

static double wall_clock(void) {
    struct timespec t;
    clock_gettime(CLOCK_REALTIME, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

static char *dup_bytes(const uint8_t *p, size_t n) {
    char *out = (char *)malloc(n + 1u);
    if (!out) return NULL;
    if (n > 0u) memcpy(out, p, n);
    out[n] = 0;
    return out;
}

static void entry_free(BkUndoEntry *e) {
    for (size_t i = 0; i < e->count; i++) blob_free(e->sets[i]);
    free(e->sets);
    free(e->label);
    free(e->key);
    *e = (BkUndoEntry){0};
}

static bool stack_reserve(BkUndoStack *s) {
    if (s->n < s->cap) return true;
    size_t cap = s->cap ? s->cap * 2u : 8u;
    BkUndoEntry *v = (BkUndoEntry *)realloc(s->v, cap * sizeof(BkUndoEntry));
    if (!v) return false;
    s->v = v;
    s->cap = cap;
    return true;
}

static BkUndoEntry stack_take(BkUndoStack *s, size_t i) {
    BkUndoEntry e = s->v[i];
    memmove(&s->v[i], &s->v[i + 1u], (s->n - i - 1u) * sizeof(BkUndoEntry));
    s->n--;
    return e;
}

static bool journal_find(BkDb *d, uint32_t id, BkUndoStack **out_stack, size_t *out_i) {
    BkUndoStack *stacks[2] = { &d->journal.undo, &d->journal.redo };
    for (int k = 0; k < 2; k++) {
        for (size_t i = stacks[k]->n; i-- > 0u;) {
            if (stacks[k]->v[i].id != id) continue;
            *out_stack = stacks[k];
            *out_i = i;
            return true;
        }
    }
    return false;
}

/// Removes a step here and from the native stack. It is out of the journal by the time that one says it let go.
static void journal_drop(BkDb *d, BkUndoStack *s, size_t i) {
    BkUndoEntry e = stack_take(s, i);
    if (g_bk_undo_bridge.drop) g_bk_undo_bridge.drop(d->handle, e.id);
    entry_free(&e);
}

/// The next edit starts a step of its own.
static void journal_barrier(BkDb *d) {
    if (d->journal.undo.n > 0u) d->journal.undo.v[d->journal.undo.n - 1u].key[0] = 0;
}

/// A change that can't be undone: what could be redone may no longer fit the rows.
static void journal_touch(BkDb *d) {
    while (d->journal.redo.n > 0u) journal_drop(d, &d->journal.redo, d->journal.redo.n - 1u);
    journal_barrier(d);
}

static void journal_clear(BkDb *d) {
    if (g_bk_undo_bridge.drop && d->journal.undo.n + d->journal.redo.n > 0u) g_bk_undo_bridge.drop(d->handle, 0u);
    BkUndoStack *stacks[2] = { &d->journal.undo, &d->journal.redo };
    for (int k = 0; k < 2; k++) {
        for (size_t i = 0; i < stacks[k]->n; i++) entry_free(&stacks[k]->v[i]);
        free(stacks[k]->v);
        *stacks[k] = (BkUndoStack){0};
    }
}

/// Publishes what was committed. `journaled` when the journal gets these rows as a step.
static void committed(BkDb *d, bool journaled) {
    bool wrote = d->dirty != 0u || d->dirty_wide;
    rev_flush(d);
    if (!wrote) return;
    d->commits++;
    if (!journaled) journal_touch(d);
}

static uint32_t apply_sets(BkDb *d, const uint64_t *tokens, size_t count, bool invert, uint32_t *out_conflict);

static uint32_t journal_apply(BkDb *d, uint32_t id, bool redo, uint32_t *out_conflict) {
    BkUndoStack *from = redo ? &d->journal.redo : &d->journal.undo;
    BkUndoStack *to = redo ? &d->journal.undo : &d->journal.redo;
    if (from->n == 0u) return id ? BK_DB_STALE : BK_DB_EMPTY;
    BkUndoEntry *e = &from->v[from->n - 1u];
    if (id && e->id != id) return BK_DB_STALE;
    if (!stack_reserve(to)) {
        db_set_err(d, "out of memory");
        return BK_DB_ERR;
    }
    uint32_t rc = apply_sets(d, e->sets, e->count, !redo, out_conflict);
    if (rc != BK_DB_OK) {
        if (rc == BK_DB_CONFLICT) e->conflicted = true;
        return rc;
    }
    e->conflicted = false;
    e->key[0] = 0;
    to->v[to->n++] = stack_take(from, from->n - 1u);
    journal_barrier(d);
    return BK_DB_OK;
}

// What the native stack asks of the journal

static uint32_t bridge_apply(uint64_t handle, uint32_t entry, uint32_t is_redo) {
    BK_DB_ENTER(d, handle);
    if (!d) return BK_DB_STALE;
    d->last_err[0] = 0;
    uint32_t conflict = 0u;
    return journal_apply(d, entry, is_redo != 0u, &conflict);
}

static uint32_t bridge_state(uint64_t handle, uint32_t entry) {
    BK_DB_ENTER(d, handle);
    BkUndoStack *s = NULL;
    size_t i = 0u;
    if (!d || !journal_find(d, entry, &s, &i)) return 0u;
    return s == &d->journal.redo ? 2u : 1u;
}

static void bridge_forget(uint64_t handle, uint32_t entry) {
    BK_DB_ENTER(d, handle);
    BkUndoStack *s = NULL;
    size_t i = 0u;
    if (!d || !journal_find(d, entry, &s, &i)) return;
    BkUndoEntry e = stack_take(s, i);
    entry_free(&e);
}

static void bridge_each(void (*fn)(uint64_t db, uint32_t entry, uint32_t is_redo, const char *label)) {
    for (uint32_t k = 0u;; k++) {
        pthread_mutex_lock(&g_live_lock);
        bool more = k < g_live_dbs.n;
        BkLiveSlot s = more ? g_live_dbs.v[k] : (BkLiveSlot){0};
        pthread_mutex_unlock(&g_live_lock);
        if (!more) return;
        if (!s.ptr) continue;
        BK_DB_ENTER(d, ((uint64_t)s.gen << 32) | (k + 1u));
        if (!d) continue;
        for (size_t i = 0; i < d->journal.undo.n; i++) fn(d->handle, d->journal.undo.v[i].id, 0u, d->journal.undo.v[i].label);
        for (size_t i = d->journal.redo.n; i-- > 0u;) fn(d->handle, d->journal.redo.v[i].id, 1u, d->journal.redo.v[i].label);
    }
}

__attribute__((constructor)) static void bridge_connect(void) {
    g_bk_undo_bridge.apply = bridge_apply;
    g_bk_undo_bridge.state = bridge_state;
    g_bk_undo_bridge.forget = bridge_forget;
    g_bk_undo_bridge.each = bridge_each;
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
    d->refs = 1;
    pthread_mutexattr_t attr;
    pthread_mutexattr_init(&attr);
    pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&d->lock, &attr);
    pthread_mutexattr_destroy(&attr);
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
    d->epoch = d->opened = next_epoch();
    d->data_version = read_data_version(d);

    d->handle = live_add(&g_live_dbs, d);
    if (!d->handle) {
        db_set_err(d, "out of memory");
        goto fail;
    }
    free(cpath);
    free(dir);
    *out_handle = d->handle;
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
    BK_DB_ENTER(d, handle);
    if (!d) return;
    (void)live_remove(&g_live_dbs, handle);
    d->closed = true;
    journal_clear(d);
    db_unref(d); // the handle's; the memory goes when this call and any other lets go
}

uint64_t bk_db_table_rev(uint64_t handle, const uint8_t *table, size_t table_len) {
    BK_DB_ENTER(d, handle);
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
    BK_DB_ENTER(d, handle);
    if (!d) return 0u;
    int64_t v = read_data_version(d);
    if (v < 0 || v == d->data_version) return 0u;
    d->data_version = v;
    d->dirty_wide = true;
    rev_flush(d);
    d->commits++;
    return 1u;
}

uint32_t bk_db_last_error(uint64_t handle, uint8_t *out_buf, size_t cap) {
    BK_DB_ENTER(d, handle);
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
    BK_DB_ENTER(d, handle);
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
    committed(d, false);
    return BK_DB_OK;
}

/// The changeset of what `sess` saw, as a token, or 0 when no row changed. False when it could not be made.
static bool take_changeset(BkDb *d, sqlite3_session *sess, uint64_t *out_token) {
    *out_token = 0u;
    int n = 0;
    void *blob = NULL;
    if (sqlite3session_changeset(sess, &n, &blob) != SQLITE_OK) {
        db_set_sqlite_err(d, "session changeset");
        return false;
    }
    if (n > 0 && blob) {
        uint8_t *copy = (uint8_t *)malloc((size_t)n);
        if (copy) {
            memcpy(copy, blob, (size_t)n);
            *out_token = blob_add(copy, (size_t)n);
        }
        if (!*out_token) db_set_err(d, "out of memory");
    }
    sqlite3_free(blob);
    return n <= 0 || *out_token != 0u;
}

/// Runs the statements in one transaction. With `step`, a change becomes an undo step with its label, key and stamp.
/// Whatever can fail happens before COMMIT, so an error always means that nothing was written.
static uint32_t run_tx(BkDb *d, const uint8_t *stmts, size_t stmts_len, bool undo, BkUndoEntry *step, bool *joined, uint64_t *out_changeset) {
    d->last_err[0] = 0;
    BkRd r = { stmts, stmts_len, 0u };
    uint32_t nstmts = 0u;
    if (!rd_u32(&r, &nstmts)) {
        db_set_err(d, "malformed transaction blob");
        return BK_DB_ERR;
    }
    sqlite3_session *sess = NULL;
    uint64_t token = 0u;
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
    if (sess && !take_changeset(d, sess, &token)) goto fail;
    BkUndoEntry *top = NULL;
    if (step && token) {
        BkUndoStack *undos = &d->journal.undo;
        top = undos->n > 0u ? &undos->v[undos->n - 1u] : NULL;
        bool joins = top && step->key[0] && strcmp(top->key, step->key) == 0 && !top->conflicted
            && step->stamp >= top->stamp && step->stamp - top->stamp <= BK_DB_COALESCE_S
            && (!g_bk_undo_bridge.is_top || g_bk_undo_bridge.is_top(top->id));
        if (!joins) top = NULL;
        BkUndoEntry *into = top ? top : step;
        if (into->count == into->cap) {
            size_t cap = into->cap ? into->cap * 2u : 1u;
            uint64_t *sets = (uint64_t *)realloc(into->sets, cap * sizeof(uint64_t));
            if (sets) {
                into->sets = sets;
                into->cap = cap;
            }
        }
        BkDbBlob *b = blob_from_token(token);
        if (into->count == into->cap || !b || !stack_reserve(undos)) {
            db_set_err(d, "out of memory");
            goto fail;
        }
        b->journal = d->handle;
        if (top) top = &undos->v[undos->n - 1u]; // which the reserve may have moved
    }
    if (!exec_sql(d, "COMMIT;")) goto fail;
    if (sess) sqlite3session_delete(sess);
    // An undoable edit that changed no undoable row leaves the journal as it is: nothing in it can conflict with this.
    committed(d, step != NULL);
    if (out_changeset) *out_changeset = token;
    if (!step || !token) return BK_DB_OK;

    while (d->journal.redo.n > 0u) journal_drop(d, &d->journal.redo, d->journal.redo.n - 1u);
    if (top) {
        top->sets[top->count++] = token;
        top->stamp = step->stamp;
        char *old = top->label;
        top->label = step->label;
        step->label = old;
        step->id = top->id;
        *joined = true;
        if (g_bk_undo_bridge.rename) g_bk_undo_bridge.rename(d->handle, top->id, top->label);
        return BK_DB_OK;
    }
    step->sets[step->count++] = token;
    step->id = next_entry_id();
    BkUndoEntry added = *step;
    step->sets = NULL; // the journal's now, as are the texts
    step->count = step->cap = 0u;
    step->label = step->key = NULL;
    d->journal.undo.v[d->journal.undo.n++] = added;
    if (g_bk_undo_bridge.record) g_bk_undo_bridge.record(d->handle, added.id, added.label);
    while (d->journal.undo.n > BK_DB_UNDO_LEVELS) journal_drop(d, &d->journal.undo, 0u);
    return BK_DB_OK;

fail:
    if (in_tx) roll_back(d);
    if (sess) sqlite3session_delete(sess);
    blob_free(token);
    rev_discard(d);
    return BK_DB_ERR;
}

uint32_t bk_db_tx(
    uint64_t handle,
    const uint8_t *stmts, size_t stmts_len,
    uint32_t undo,
    uint64_t *out_changeset
) {
    if (out_changeset) *out_changeset = 0u;
    BK_DB_ENTER(d, handle);
    if (!d) return BK_DB_ERR;
    return run_tx(d, stmts, stmts_len, undo != 0u && out_changeset, NULL, NULL, out_changeset);
}

uint32_t bk_db_tx_ex(
    uint64_t handle,
    const uint8_t *stmts, size_t stmts_len,
    const uint8_t *label, size_t label_len,
    const uint8_t *key, size_t key_len,
    double now_s,
    uint64_t *out_changeset,
    uint32_t *out_entry, uint32_t *out_coalesced
) {
    if (out_changeset) *out_changeset = 0u;
    if (out_entry) *out_entry = 0u;
    if (out_coalesced) *out_coalesced = 0u;
    BK_DB_ENTER(d, handle);
    if (!d) return BK_DB_ERR;
    BkUndoEntry step = {
        .stamp = now_s < 0.0 ? wall_clock() : now_s,
        .label = dup_bytes(label, label_len),
        .key = dup_bytes(key, key_len),
    };
    uint32_t rc = BK_DB_ERR;
    bool joined = false;
    if (step.label && step.key) rc = run_tx(d, stmts, stmts_len, true, &step, &joined, out_changeset);
    else db_set_err(d, "out of memory");
    if (out_entry) *out_entry = step.id;
    if (out_coalesced) *out_coalesced = joined ? 1u : 0u;
    entry_free(&step);
    return rc;
}

uint32_t bk_db_undo_apply(uint64_t handle, uint32_t entry, uint32_t is_redo, uint32_t *out_conflict) {
    if (out_conflict) *out_conflict = 0u;
    BK_DB_ENTER(d, handle);
    if (!d) return BK_DB_STALE;
    d->last_err[0] = 0;
    uint32_t rc = journal_apply(d, entry, is_redo != 0u, out_conflict);
    if (rc == BK_DB_OK && g_bk_undo_bridge.rebuild) g_bk_undo_bridge.rebuild();
    return rc;
}

uint32_t bk_db_undo_count(uint64_t handle, uint32_t is_redo) {
    BK_DB_ENTER(d, handle);
    return d ? (uint32_t)(is_redo ? d->journal.redo.n : d->journal.undo.n) : 0u;
}

uint32_t bk_db_undo_label(uint64_t handle, uint32_t is_redo, uint8_t *out_buf, size_t cap) {
    BK_DB_ENTER(d, handle);
    if (!d) return 0u;
    const BkUndoStack *s = is_redo ? &d->journal.redo : &d->journal.undo;
    if (s->n == 0u) return 0u;
    const char *label = s->v[s->n - 1u].label;
    size_t n = strlen(label);
    if (out_buf) memcpy(out_buf, label, n < cap ? n : cap);
    return (uint32_t)n;
}

void bk_db_undo_clear(uint64_t handle) {
    BK_DB_ENTER(d, handle);
    if (d) journal_clear(d);
}

uint32_t bk_db_undo_take(uint64_t handle, uint64_t changeset) {
    BK_DB_ENTER(d, handle);
    BkDbBlob *b = blob_from_token(changeset);
    if (!d || !b) return 0u;
    if (b->journal != handle) return b->journal == 0u;
    BkUndoStack *stacks[2] = { &d->journal.undo, &d->journal.redo };
    for (int k = 0; k < 2; k++) {
        for (size_t i = stacks[k]->n; i-- > 0u;) {
            BkUndoEntry *e = &stacks[k]->v[i];
            for (size_t j = 0; j < e->count; j++) {
                if (e->sets[j] != changeset) continue;
                memmove(&e->sets[j], &e->sets[j + 1u], (e->count - j - 1u) * sizeof(uint64_t));
                b->journal = 0u;
                if (--e->count == 0u) journal_drop(d, stacks[k], i);
                return 1u;
            }
        }
    }
    return 0u;
}

uint64_t bk_db_rev(uint64_t handle) {
    BK_DB_ENTER(d, handle);
    return d ? ((uint64_t)d->opened << 32) | d->commits : 0u;
}

uint64_t bk_db_live_blobs(void) {
    pthread_mutex_lock(&g_live_lock);
    uint64_t n = g_live_blobs.live;
    pthread_mutex_unlock(&g_live_lock);
    return n;
}

uint64_t bk_db_query(
    uint64_t handle,
    const uint8_t *sql, size_t sql_len,
    const uint8_t *args, size_t args_len
) {
    BK_DB_ENTER(d, handle);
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
    committed(d, false);
    if (!ok) {
        free(buf.p);
        return 0u;
    }
    bb_patch_u32(&buf, rows_at, nrows);
    uint64_t token = blob_add(buf.p, buf.len);
    if (!token) db_set_err(d, "query result is too large");
    return token;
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
    blob_free(token);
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

/// Adds the tables a changeset touches to the comma-separated list `out`, each once. Returns its new length.
static size_t add_tables(const BkDbBlob *b, char *out, size_t len, size_t cap) {
    sqlite3_changeset_iter *it = NULL;
    if (!b || sqlite3changeset_start(&it, b->len, b->data) != SQLITE_OK || !it) return len;
    while (sqlite3changeset_next(it) == SQLITE_ROW) {
        const char *tab = NULL;
        int ncol = 0, op = 0, indirect = 0;
        if (sqlite3changeset_op(it, &tab, &ncol, &op, &indirect) != SQLITE_OK || !tab) continue;
        size_t tl = strlen(tab);
        bool seen = false;
        for (size_t pos = 0u; pos < len && !seen;) {
            const char *comma = (const char *)memchr(out + pos, ',', len - pos);
            size_t seg = comma ? (size_t)(comma - (out + pos)) : len - pos;
            seen = seg == tl && memcmp(out + pos, tab, tl) == 0;
            pos += seg + 1u;
        }
        if (!seen && len + tl + (len > 0u ? 1u : 0u) < cap) {
            if (len > 0u) out[len++] = ',';
            memcpy(out + len, tab, tl);
            len += tl;
        }
    }
    sqlite3changeset_finalize(it);
    return len;
}

uint32_t bk_db_changeset_tables(uint64_t token, uint8_t *out_buf, size_t cap) {
    char out[1024];
    size_t len = add_tables(blob_from_token(token), out, 0u, sizeof(out));
    if (len > 0u && out_buf) memcpy(out_buf, out, len < cap ? len : cap);
    return (uint32_t)len;
}

void bk_db_changeset_free(uint64_t token) {
    BkDbBlob *b = blob_from_token(token);
    if (!b || (b->journal && !bk_db_undo_take(b->journal, token))) return;
    blob_free(token);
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

/// Applies all changesets or none. Commits, but leaves the journal alone.
static uint32_t apply_sets(BkDb *d, const uint64_t *tokens, size_t count, bool invert, uint32_t *out_conflict) {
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
            roll_back(d);
            rev_discard(d);
            return BK_DB_ERR;
        }
        committed(d, true); // marked by the authorizer and the update hook as the changesets went in
        return BK_DB_OK;
    }
    roll_back(d);
    rev_discard(d);
    return status;
}

uint32_t bk_db_apply(
    uint64_t handle,
    const uint64_t *tokens, size_t count,
    uint32_t invert,
    uint32_t *out_conflict
) {
    if (out_conflict) *out_conflict = 0u;
    BK_DB_ENTER(d, handle);
    if (!d) return BK_DB_STALE;
    d->last_err[0] = 0;
    uint32_t rc = apply_sets(d, tokens, count, invert != 0u, out_conflict);
    if (rc == BK_DB_OK) journal_touch(d);
    return rc;
}

/// The steps in the order they were made: those to undo, then those to redo.
uint64_t bk_db_undo_history(uint64_t handle) {
    BK_DB_ENTER(d, handle);
    if (!d) return 0u;
    BkBuf buf = { NULL, 0u, 0u };
    size_t undos = d->journal.undo.n, redos = d->journal.redo.n;
    bool ok = bb_u32(&buf, (uint32_t)(undos + redos));
    for (size_t i = 0; ok && i < undos + redos; i++) {
        bool redo = i >= undos;
        const BkUndoEntry *e = redo ? &d->journal.redo.v[redos - 1u - (i - undos)] : &d->journal.undo.v[i];
        char tables[1024];
        size_t len = 0u;
        for (size_t k = 0; k < e->count; k++) len = add_tables(blob_from_token(e->sets[k]), tables, len, sizeof(tables));
        uint32_t flags = (redo ? BK_DB_HISTORY_REDO : 0u) | (e->conflicted ? BK_DB_HISTORY_CONFLICTED : 0u);
        size_t label = strlen(e->label);
        ok = bb_u32(&buf, e->id) && bb_u32(&buf, flags) && bb_u64(&buf, bk_db_f64_bits(e->stamp)) && bb_u32(&buf, (uint32_t)e->count)
            && bb_u32(&buf, (uint32_t)label) && bb_bytes(&buf, e->label, label)
            && bb_u32(&buf, (uint32_t)len) && bb_bytes(&buf, tables, len);
    }
    if (!ok) {
        free(buf.p);
        return 0u;
    }
    return blob_add(buf.p, buf.len);
}

uint32_t bk_db_pragma_text(
    uint64_t handle,
    const uint8_t *pragma, size_t pragma_len,
    uint8_t *out_buf, size_t cap
) {
    BK_DB_ENTER(d, handle);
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
