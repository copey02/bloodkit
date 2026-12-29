// BloodKit Local-First SQLite3 ABI
//
// Built on the system /usr/lib/libsqlite3.dylib (WAL + FTS5 + Session extension).
// Apple's sqlite3.h omits the session/changeset declarations even though the
// library exports them on macOS, iOS and the iOS simulator. This header declares
// the 18 missing prototypes plus the compact bk_db_* bridge used by Blood.

#ifndef BLOODKIT_DB_ABI_H
#define BLOODKIT_DB_ABI_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <sqlite3.h>

#ifdef __cplusplus
extern "C" {
#endif

// ----------------------------------------------------------------------------
// The 18 missing session / changeset prototypes (sqlite.org/sessionintro.html)
// ----------------------------------------------------------------------------

typedef struct sqlite3_session sqlite3_session;
typedef struct sqlite3_changeset_iter sqlite3_changeset_iter;

#ifndef SQLITE_CHANGESET_DATA
#define SQLITE_CHANGESET_DATA         1
#define SQLITE_CHANGESET_NOTFOUND     2
#define SQLITE_CHANGESET_CONFLICT     3
#define SQLITE_CHANGESET_CONSTRAINT   4
#define SQLITE_CHANGESET_FOREIGN_KEY  5
#define SQLITE_CHANGESET_OMIT         0
#define SQLITE_CHANGESET_REPLACE      1
#define SQLITE_CHANGESET_ABORT        2
#endif

sqlite3_int64 sqlite3session_changeset_size(sqlite3_session *pSession);
int sqlite3session_create(sqlite3 *db, const char *zDb, sqlite3_session **ppSession);
void sqlite3session_delete(sqlite3_session *pSession);
int sqlite3session_attach(sqlite3_session *pSession, const char *zTab);
int sqlite3session_enable(sqlite3_session *pSession, int bEnable);
int sqlite3session_indirect(sqlite3_session *pSession, int bIndirect);
int sqlite3session_isempty(sqlite3_session *pSession);
int sqlite3session_changeset(sqlite3_session *pSession, int *pnChangeset, void **ppChangeset);
int sqlite3session_diff(sqlite3_session *pSession, const char *zFromDb, const char *zTbl, char **pzErrMsg);

int sqlite3changeset_apply(
    sqlite3 *db,
    int nChangeset,
    void *pChangeset,
    int (*xFilter)(void *pCtx, const char *zTab),
    int (*xConflict)(void *pCtx, int eConflict, sqlite3_changeset_iter *pIter),
    void *pCtx
);
int sqlite3changeset_invert(int nIn, const void *pIn, int *pnOut, void **ppOut);
int sqlite3changeset_start(sqlite3_changeset_iter **pp, int nChangeset, void *pChangeset);
int sqlite3changeset_next(sqlite3_changeset_iter *pIter);
int sqlite3changeset_op(sqlite3_changeset_iter *pIter, const char **pzTab, int *pnCol, int *pOp, int *pbIndirect);
int sqlite3changeset_old(sqlite3_changeset_iter *pIter, int iVal, sqlite3_value **ppValue);
int sqlite3changeset_new(sqlite3_changeset_iter *pIter, int iVal, sqlite3_value **ppValue);
int sqlite3changeset_pk(sqlite3_changeset_iter *pIter, unsigned char **pabPK, int *pnCol);
int sqlite3changeset_finalize(sqlite3_changeset_iter *pIter);

// ----------------------------------------------------------------------------
// bk_db_* bridge (own service, zero collision with bloodkit_abi.h)
// ----------------------------------------------------------------------------

enum {
    BK_DB_OK = 0,
    BK_DB_ERR = 1,
    BK_DB_CONFLICT = 2, // the rows differ from what the changeset expects; nothing changed
    BK_DB_STALE = 3,    // the database is closed, or the step is no longer the next one
    BK_DB_EMPTY = 4,    // nothing to undo or redo
};

enum {
    BK_DB_DURABILITY_NORMAL = 0,
    BK_DB_DURABILITY_FULL = 1,
};

enum {
    BK_DB_ARG_NULL = 0,
    BK_DB_ARG_INT = 1,
    BK_DB_ARG_REAL = 2,
    BK_DB_ARG_TEXT = 3,
    BK_DB_ARG_BLOB = 4,
};

// Packed blobs:
//   list:   [u32 count][u32 len + bytes]*
//   args:   [u32 argc][tag, payload]*
//   stmts:  [u32 n][u32 sql_len + sql][u32 args_len + args]*
//   result: [u32 ncols][u32 name_len + name]*[u32 nrows][tag, payload]*
//   undo history: [u32 n][u32 id][u32 flags][u64 stamp bits][u32 edits][u32 len + label][u32 len + tables]*
// All integers are little-endian.
//
// A handle or token names a slot and the generation it was given out for, never an address. One that was closed or freed
// is refused by every call, even after its slot has been taken again.

uint32_t bk_db_open(
    const uint8_t *path, size_t path_len,
    const uint8_t *migrations, size_t migrations_len,
    const uint8_t *tables, size_t tables_len,
    uint32_t durability,
    uint64_t *out_handle,
    uint8_t *err_buf, size_t err_cap, size_t *out_err_len
);
void bk_db_close(uint64_t handle);
uint32_t bk_db_last_error(uint64_t handle, uint8_t *out_buf, size_t cap);

// A number that changes whenever rows of `table` may have changed. Reads memory only: it never runs SQL.
uint64_t bk_db_table_rev(uint64_t handle, const uint8_t *table, size_t table_len);
// Runs PRAGMA data_version. Returns 1, and changes every table's revision, when another connection has committed.
uint32_t bk_db_poll(uint64_t handle);

uint32_t bk_db_exec(
    uint64_t handle,
    const uint8_t *sql, size_t sql_len,
    const uint8_t *args, size_t args_len
);
// Runs all statements or none. With `undo` the changeset goes to the caller, who frees it, and not to the undo journal.
uint32_t bk_db_tx(
    uint64_t handle,
    const uint8_t *stmts, size_t stmts_len,
    uint32_t undo,
    uint64_t *out_changeset
);

// ----------------------------------------------------------------------------
// The undo journal of a connection
// ----------------------------------------------------------------------------
//
// `bk_db_tx_ex` runs a transaction and adds it to the journal, and with a window to the app's NSUndoManager. An edit with
// the same `key` as the last one, at most BK_DB_COALESCE_S after it, joins that step, which takes the new label.
// Every other write (bk_db_exec, bk_db_tx, a query that writes) ends the redo steps and such a run of edits.

#define BK_DB_COALESCE_S 0.5
#define BK_DB_UNDO_LEVELS 100

enum { BK_DB_HISTORY_REDO = 1, BK_DB_HISTORY_CONFLICTED = 2 };

// `now_s` < 0 takes the wall clock. `out_changeset` stays the journal's: it is valid as long as its step, unless
// bk_db_undo_take gives it to the caller. `out_entry` is 0 when no row of an attached table changed.
uint32_t bk_db_tx_ex(
    uint64_t handle,
    const uint8_t *stmts, size_t stmts_len,
    const uint8_t *label, size_t label_len,
    const uint8_t *key, size_t key_len,
    double now_s,
    uint64_t *out_changeset,
    uint32_t *out_entry, uint32_t *out_coalesced
);
// Undoes or redoes the next step, which has to be `entry` unless that is 0. A step that conflicts stays, marked as such.
uint32_t bk_db_undo_apply(uint64_t handle, uint32_t entry, uint32_t is_redo, uint32_t *out_conflict);
uint32_t bk_db_undo_count(uint64_t handle, uint32_t is_redo);
uint32_t bk_db_undo_label(uint64_t handle, uint32_t is_redo, uint8_t *out_buf, size_t cap);
// Oldest step first. Returns a token for bk_db_result_len/copy/free.
uint64_t bk_db_undo_history(uint64_t handle);
void bk_db_undo_clear(uint64_t handle);
// Moves a changeset out of the journal to the caller. Returns 0 for one that is gone.
uint32_t bk_db_undo_take(uint64_t handle, uint64_t changeset);

// A number that changes with every commit, undo and redo of this connection, and when bk_db_poll sees another one's.
uint64_t bk_db_rev(uint64_t handle);
// How many results and changesets are held, for tests of leaks.
uint64_t bk_db_live_blobs(void);

uint64_t bk_db_query(
    uint64_t handle,
    const uint8_t *sql, size_t sql_len,
    const uint8_t *args, size_t args_len
);
uint64_t bk_db_result_len(uint64_t token);
uint32_t bk_db_result_copy(uint64_t token, uint8_t *out_buf, size_t cap);
void bk_db_result_free(uint64_t token);

uint64_t bk_db_changeset_len(uint64_t token);
uint32_t bk_db_changeset_copy(uint64_t token, uint8_t *out_buf, size_t cap);
uint32_t bk_db_changeset_tables(uint64_t token, uint8_t *out_buf, size_t cap);
void bk_db_changeset_free(uint64_t token);

uint32_t bk_db_apply(
    uint64_t handle,
    const uint64_t *tokens, size_t count,
    uint32_t invert,
    uint32_t *out_conflict
);

uint32_t bk_db_pragma_text(
    uint64_t handle,
    const uint8_t *pragma, size_t pragma_len,
    uint8_t *out_buf, size_t cap
);

uint64_t bk_db_f64_bits(double value);
double bk_db_f64_from_bits(uint64_t bits);

#ifdef __cplusplus
}
#endif

#endif // BLOODKIT_DB_ABI_H
