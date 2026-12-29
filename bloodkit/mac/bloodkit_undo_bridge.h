// BloodKit's one undo stack for the whole app: `Db.tx` steps and `fx.undo` steps on a shared NSUndoManager.
//
// The journal in bloodkit_db.m owns the database steps. The window hosts (mac/appkit/platform.inc and
// ios/private/28_undo_and_scroll_exports.inc) mirror each one as a group of the native manager, so the Edit menu, Cmd+Z,
// shake and the three-finger swipe work on it. An undo applies the changeset first and tells the app afterwards.
//
// Neither side links against the other. Tests build each host alone, so both reach the other through `g_bk_undo_bridge`.
#ifndef BLOODKIT_UNDO_BRIDGE_H
#define BLOODKIT_UNDO_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

// `BkEvent.c` of a BK_EV_UNDO: whose step it was. `a` is the action or journal entry, `b` is 1 for a redo.
enum {
    BK_UNDO_MESSAGE = 0,   // `fx.undo`: the app replays its own message
    BK_UNDO_DB_DONE = 1,   // `Db.tx`: the changeset is already applied
    BK_UNDO_DB_FAILED = 2, // `Db.tx`: rolled back, because the rows have changed since; the step stays
};

typedef struct {
    // Set by bloodkit_db.m. Each takes the database's lock, so they are safe from any thread.
    uint32_t (*apply)(uint64_t db, uint32_t entry, uint32_t is_redo); // BK_DB_OK, or why nothing changed
    uint32_t (*state)(uint64_t db, uint32_t entry);                   // 0 gone, 1 can be undone, 2 can be redone
    void (*forget)(uint64_t db, uint32_t entry);                      // the native stack dropped the step
    void (*each)(void (*fn)(uint64_t db, uint32_t entry, uint32_t is_redo, const char *label));

    // Set by the window host. Off the main thread these run on it later.
    void (*record)(uint64_t db, uint32_t entry, const char *label);
    void (*rename)(uint64_t db, uint32_t entry, const char *label);
    void (*drop)(uint64_t db, uint32_t entry); // entry 0: every step of `db`
    void (*rebuild)(void);
    bool (*is_top)(uint32_t entry);            // the next Undo is this step, so an edit may still join it
} BkUndoBridge;

__attribute__((weak)) BkUndoBridge g_bk_undo_bridge = {0};

#ifdef BK_UNDO_BRIDGE_HOST
// ----------------------------------------------------------------------------
// The native half. The including file defines `g_bk_shared_undo_mgr`, `bk_ensure_undo_manager` and `bk_undo_front_slot`.
// ----------------------------------------------------------------------------

/// One step, and the target its undo manager knows it by, so `removeAllActionsWithTarget:` finds this step and no other.
/// The manager doesn't keep its targets: the block does, and so does the inverse one, which is there before the current
/// block goes away. So a step that is deallocated is one the manager let go of for good.
@interface BKUndoActionToken : NSObject
@property(nonatomic) uint32_t actionID;                      // or the entry in the journal of `db`
@property(nonatomic) uint64_t db;                            // 0 for a step of `fx.undo`
@property(nonatomic) uint64_t handle;                        // the window whose messages an `fx.undo` step sends
@property(nonatomic) uint64_t seq;                           // order on the shared manager, oldest first
@property(nonatomic) BOOL isRedo;
@property(nonatomic, copy) NSString *name;
@property(nonatomic, strong) NSMutableIndexSet *retired;
@end

static NSHashTable<BKUndoActionToken *> *g_undo_steps;       // the steps on the shared manager, not kept alive by this
static uint64_t g_undo_seq;
static uint64_t g_undo_from;                                 // the window `bk_undo_perform` was called for
static BOOL g_undo_silent;                                   // a rebuild moves steps without applying them
static BOOL g_undo_rebuild_due;
static BKUndoActionToken *g_undo_put_back;                   // a step that could not be applied, kept until the rebuild

@implementation BKUndoActionToken
- (void)dealloc {
    [_retired addIndex:_actionID];
    // With the last window the manager goes too, but not the journal: the next window gets its steps back.
    if (_db && g_bk_shared_undo_mgr && g_bk_undo_bridge.forget) g_bk_undo_bridge.forget(_db, _actionID);
}
@end

static void bk_undo_on_main(void (^work)(void)) {
    if (NSThread.isMainThread) work();
    else dispatch_async(dispatch_get_main_queue(), work);
}

static NSArray<BKUndoActionToken *> *bk_undo_steps(void) {
    return [g_undo_steps.allObjects sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"seq" ascending:YES]]];
}

static BKUndoActionToken *bk_undo_db_step(uint64_t db, uint32_t entry) {
    for (BKUndoActionToken *t in g_undo_steps) if (t.db == db && t.actionID == entry) return t;
    return nil;
}

static void bk_undo_fire(NSUndoManager *um, BKUndoActionToken *token);

static void bk_undo_register_step(NSUndoManager *um, BKUndoActionToken *token) {
    if (!um) return;
    __weak NSUndoManager *weakManager = um; // which keeps this block
    [um registerUndoWithTarget:token handler:^(id target) {
        (void)target;
        bk_undo_fire(weakManager, token);
    }];
    if (token.name.length > 0) [um setActionName:token.name];
}

/// Adds `token` as a group of its own on top of the stack, which ends whatever could be redone.
static void bk_undo_push_step(NSUndoManager *um, BKUndoActionToken *token) {
    @autoreleasepool {
        if (um == g_bk_shared_undo_mgr) {
            if (!g_undo_steps) g_undo_steps = [NSHashTable weakObjectsHashTable];
            // The manager lets go of these now, but an autorelease pool can keep them alive past a rebuild.
            for (BKUndoActionToken *t in g_undo_steps.allObjects) if (t.isRedo) [g_undo_steps removeObject:t];
            token.seq = ++g_undo_seq;
            [g_undo_steps addObject:token];
        }
        [um beginUndoGrouping];
        bk_undo_register_step(um, token);
        [um endUndoGrouping];
    }
}

/// A notice whose button undoes "the latest step" would undo the new one now, in whichever window it stands.
static void bk_undo_notices_stale(void) {
    for (int i = 0; i < BK_MAX_WINDOWS; i++) if (g_slots[i].in_use) bk_notice_undo_stale(g_slots[i].handle);
}

static void bk_undo_forget_step(NSUndoManager *um, BKUndoActionToken *token) {
    [g_undo_steps removeObject:token];
    if (g_undo_put_back == token) g_undo_put_back = nil;
    [um removeAllActionsWithTarget:token];
}

/// Puts the native stack back in step with the journal. The steps of `fx.undo` stay where they are among them.
static void bk_undo_db_rebuild(void) {
    bk_undo_on_main(^{
        NSUndoManager *um = g_bk_shared_undo_mgr;
        if (!um) return;
        if (um.isUndoing || um.isRedoing || um.groupingLevel > 0) { g_undo_rebuild_due = YES; return; }
        g_undo_rebuild_due = NO;
        @autoreleasepool {
            NSMutableArray<BKUndoActionToken *> *steps = [NSMutableArray new], *redo = [NSMutableArray new];
            for (BKUndoActionToken *t in bk_undo_steps()) {
                if (t.db) {
                    uint32_t state = g_bk_undo_bridge.state ? g_bk_undo_bridge.state(t.db, t.actionID) : 0u;
                    if (state == 0u) { [g_undo_steps removeObject:t]; continue; }
                    t.isRedo = state == 2u;
                }
                [t.isRedo ? redo : steps addObject:t];
            }
            [steps addObjectsFromArray:redo];
            g_undo_silent = YES;
            [um removeAllActions];
            // A new group would end the redo steps, so all go on as undo steps and the last ones are undone again.
            for (BKUndoActionToken *t in steps) {
                t.isRedo = NO;
                t.seq = ++g_undo_seq;
                [um beginUndoGrouping];
                bk_undo_register_step(um, t);
                [um endUndoGrouping];
            }
            for (NSUInteger i = 0; i < redo.count; i++) [um undo];
            g_undo_silent = NO;
            g_undo_put_back = nil;
        }
    });
}

static void bk_undo_settle(void) {
    if (g_undo_rebuild_due) bk_undo_db_rebuild();
}

static void bk_undo_post(BkWindowSlot *slot, uint32_t action, BOOL is_redo, uint32_t source) {
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_UNDO;
    ev.a = action;
    ev.b = is_redo ? 1u : 0u;
    ev.c = source;
    ev.d = (uint32_t)slot->handle;
    bk_slot_push_event(slot, ev);
    if (slot->canvas) [slot->canvas requestDisplayLinkWake:YES];
}

/// The window that hears of a database step: the one Undo was used in, whichever window made the edit.
static BkWindowSlot *bk_undo_db_slot(NSUndoManager *um) {
    BkWindowSlot *slot = g_undo_from ? bk_slot_get(g_undo_from) : bk_undo_front_slot();
    if (slot) return slot;
    for (int i = 0; i < BK_MAX_WINDOWS; i++) if (g_slots[i].in_use && g_slots[i].undo_mgr == um) return &g_slots[i];
    return NULL;
}

/// The undo manager took `token` off its stack to undo or redo it.
static void bk_undo_fire(NSUndoManager *um, BKUndoActionToken *token) {
    BOOL redo = token.isRedo;
    if (token.db && !g_undo_silent) {
        uint32_t rc = g_bk_undo_bridge.apply ? g_bk_undo_bridge.apply(token.db, token.actionID, redo) : 1u;
        if (rc != 0u) {
            // The manager can't be told no, so the step comes back in a rebuild once it is done.
            g_undo_put_back = token;
            g_undo_rebuild_due = YES;
            dispatch_async(dispatch_get_main_queue(), ^{ bk_undo_settle(); });
            // A closed database took its steps with it
            if (!g_bk_undo_bridge.state || g_bk_undo_bridge.state(token.db, token.actionID) == 0u) return;
            bk_undo_post(bk_undo_db_slot(um), token.actionID, redo, BK_UNDO_DB_FAILED);
            return;
        }
    }
    token.isRedo = !redo;
    bk_undo_register_step(um, token);
    if (g_undo_silent) return;
    if (token.db) bk_undo_post(bk_undo_db_slot(um), token.actionID, redo, BK_UNDO_DB_DONE);
    else bk_undo_post(bk_slot_get(token.handle), token.actionID, redo, BK_UNDO_MESSAGE);
}

static char bk_undo_retired_key;
/// The actions of one window that its manager let go of. Windows count their actions on their own, so each has a set.
static NSMutableIndexSet *bk_undo_retired(NSUndoManager *um, uint64_t handle, BOOL create) {
    if (!um) return nil;
    NSMutableDictionary<NSNumber *, NSMutableIndexSet *> *all = objc_getAssociatedObject(um, &bk_undo_retired_key);
    if (!all && create) {
        all = [NSMutableDictionary new];
        objc_setAssociatedObject(um, &bk_undo_retired_key, all, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSMutableIndexSet *set = all[@(handle)];
    if (!set && create) all[@(handle)] = set = [NSMutableIndexSet new];
    return set;
}

/// Takes the `fx.undo` steps of a window away. On the shared manager the other windows' steps and the database's stay.
static void bk_undo_clear_window(BkWindowSlot *slot) {
    NSUndoManager *um = slot->undo_mgr;
    if (!um) return;
    if (um != g_bk_shared_undo_mgr) { [um removeAllActions]; return; }
    @autoreleasepool {
        for (BKUndoActionToken *t in bk_undo_steps()) if (!t.db && t.handle == slot->handle) bk_undo_forget_step(um, t);
    }
}

static void bk_undo_mirror(uint64_t db, uint32_t entry, uint32_t is_redo, const char *label) {
    if (bk_undo_db_step(db, entry)) return;
    BKUndoActionToken *token = [BKUndoActionToken new];
    token.actionID = entry;
    token.db = db;
    token.name = [NSString stringWithUTF8String:label ?: ""] ?: @"";
    bk_undo_push_step(g_bk_shared_undo_mgr, token);
    if (is_redo) g_undo_rebuild_due = YES; // which moves it over; another step on top would end a redo step now
}

/// The app's undo manager. The windows keep it, so it goes away with the last one. nil while there is no window.
static NSUndoManager *bk_undo_shared(NSUndoManager *(*create)(void)) {
    NSUndoManager *um = g_bk_shared_undo_mgr;
    if (um || !create) return um;
    um = create();
    g_bk_shared_undo_mgr = um;
    g_undo_steps = [NSHashTable weakObjectsHashTable];
    g_undo_rebuild_due = NO;
    // What the database did before there was a window
    if (g_bk_undo_bridge.each) g_bk_undo_bridge.each(bk_undo_mirror);
    bk_undo_settle();
    return um;
}

static void bk_undo_db_record(uint64_t db, uint32_t entry, const char *label) {
    NSString *name = [NSString stringWithUTF8String:label ?: ""] ?: @"";
    bk_undo_on_main(^{
        // A window without a page on screen, as in tests, joins the app's stack as long as its own is unused.
        for (int i = 0; i < BK_MAX_WINDOWS; i++) {
            NSUndoManager *own = g_slots[i].undo_mgr;
            if (!g_slots[i].in_use || own.canUndo || own.canRedo) continue;
            if (own != g_bk_shared_undo_mgr || !own) g_slots[i].undo_mgr = bk_undo_shared(bk_new_app_undo_manager);
        }
        NSUndoManager *um = g_bk_shared_undo_mgr;
        if (!um || !um.isUndoRegistrationEnabled) return;
        if (!g_bk_undo_bridge.state || g_bk_undo_bridge.state(db, entry) != 1u) return;
        bk_undo_notices_stale();
        bk_undo_mirror(db, entry, 0u, name.UTF8String);
        bk_undo_recorded(bk_undo_front_slot());
    });
}

/// An edit joined the step, which now goes by the latest name.
static void bk_undo_db_rename(uint64_t db, uint32_t entry, const char *label) {
    NSString *name = [NSString stringWithUTF8String:label ?: ""] ?: @"";
    bk_undo_on_main(^{
        NSUndoManager *um = g_bk_shared_undo_mgr;
        BKUndoActionToken *token = bk_undo_db_step(db, entry);
        if (!um || !token || [token.name isEqualToString:name]) return;
        token.name = name;
        // A closed group can't be renamed. On top of the stack it is replaced, and there is nothing to redo by then.
        if (token != bk_undo_steps().lastObject || um.canRedo) { bk_undo_db_rebuild(); return; }
        [um removeAllActionsWithTarget:token];
        bk_undo_push_step(um, token);
    });
}

static void bk_undo_db_drop(uint64_t db, uint32_t entry) {
    bk_undo_on_main(^{
        NSUndoManager *um = g_bk_shared_undo_mgr;
        if (!um) return;
        @autoreleasepool {
            for (BKUndoActionToken *t in g_undo_steps.allObjects) {
                if (t.db == db && (entry == 0u || t.actionID == entry)) bk_undo_forget_step(um, t);
            }
        }
    });
}

static bool bk_undo_db_is_top(uint32_t entry) {
    if (!NSThread.isMainThread || !g_bk_shared_undo_mgr) return true;
    BKUndoActionToken *top = nil;
    for (BKUndoActionToken *t in g_undo_steps) if (!t.isRedo && (!top || t.seq > top.seq)) top = t;
    return !top || (top.db && top.actionID == entry);
}

__attribute__((constructor)) static void bk_undo_bridge_host(void) {
    g_bk_undo_bridge.record = bk_undo_db_record;
    g_bk_undo_bridge.rename = bk_undo_db_rename;
    g_bk_undo_bridge.drop = bk_undo_db_drop;
    g_bk_undo_bridge.rebuild = bk_undo_db_rebuild;
    g_bk_undo_bridge.is_top = bk_undo_db_is_top;
}
#endif // BK_UNDO_BRIDGE_HOST

#endif // BLOODKIT_UNDO_BRIDGE_H
