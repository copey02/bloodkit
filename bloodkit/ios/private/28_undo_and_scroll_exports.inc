
// ----------------------------------------------------------------------------
// Native Apple NSUndoManager Bridge (iOS Shake-to-Undo, 3-Finger Swipe & iPadOS Cmd+Z)
// ----------------------------------------------------------------------------

/// One stack for the app, as on the Mac: every scene and its text canvas offer the same steps to shake, the three-finger
/// swipe and Cmd+Z. The windows keep it, so it goes with the last one.
static __weak NSUndoManager *g_bk_shared_undo_mgr = nil;

static NSUndoManager *bk_new_app_undo_manager(void) {
    NSUndoManager *um = [[NSUndoManager alloc] init];
    um.groupsByEvent = NO;
    return um;
}

/// Lets a window go on where it was left (`KEPT_MODE` in ui_kept.blood). UIKit shows the app as it was when the person comes
/// back, whether iOS ended it in the meantime or not.
__attribute__((constructor)) static void bk_kept_allow(void) {
    @autoreleasepool { [NSUserDefaults.standardUserDefaults registerDefaults:@{@"bk.kept.mode": @"2"}]; }
}

static BkWindowSlot *bk_undo_front_slot(void) { return bk_slot_get(g_primary_handle); }

/// Shake and the three-finger swipe ask the first responder for its undo manager. Outside of a text field that is the canvas.
static void bk_undo_recorded(BkWindowSlot *slot) {
    if (slot && slot->canvas && !slot->canvas.isFirstResponder && ![slot->canvas hasEditingResponder]) {
        [slot->canvas becomeFirstResponder];
    }
}

#define BK_UNDO_BRIDGE_HOST
#include "../../mac/bloodkit_undo_bridge.h"

static NSUndoManager *bk_ensure_undo_manager(BkWindowSlot *slot) {
    if (!slot) return nil;
    if (!slot->undo_mgr) slot->undo_mgr = slot->is_headless ? bk_new_app_undo_manager() : bk_undo_shared(bk_new_app_undo_manager);
    return slot->undo_mgr;
}

static uint32_t bk_undo_add(uint64_t handle, uint32_t action_id, const uint8_t *name, size_t name_len, BOOL tracked) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return 0;
    @autoreleasepool {
        NSUndoManager *um = bk_ensure_undo_manager(slot);
        if (!um.isUndoRegistrationEnabled) return 0;
        BKUndoActionToken *token = [BKUndoActionToken new];
        token.actionID = action_id;
        token.handle = handle;
        if (tracked) token.retired = bk_undo_retired(um, handle, YES);
        token.name = (name && name_len > 0)
            ? [[NSString alloc] initWithBytes:name length:name_len encoding:NSUTF8StringEncoding]
            : nil;
        if (um == g_bk_shared_undo_mgr) bk_undo_notices_stale();
        bk_undo_push_step(um, token);
        bk_undo_recorded(slot);
    }
    return 1;
}

void bk_undo_register(uint64_t handle, uint32_t action_id, const uint8_t *name, size_t name_len) {
    bk_undo_add(handle, action_id, name, name_len, NO);
}

uint32_t bk_undo_register_tracked(uint64_t handle, uint32_t action_id, const uint8_t *name, size_t name_len) {
    return action_id && bk_undo_add(handle, action_id, name, name_len, YES);
}

uint32_t bk_undo_take_retired(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return 0;
    NSMutableIndexSet *retired = bk_undo_retired(slot->undo_mgr, handle, NO);
    if (!retired.count) return 0;
    // A poll may have delivered only part of the ring. Keep every unread callback resolvable.
    for (NSUInteger aid = retired.lastIndex; aid != NSNotFound; aid = [retired indexLessThanIndex:aid]) {
        BOOL pending = NO;
        for (uint32_t i = slot->ev_tail; i != slot->ev_head; i = (i + 1) % slot->ev_cap) {
            if (slot->ev_ring[i].kind == BK_EV_UNDO && slot->ev_ring[i].c == BK_UNDO_MESSAGE && slot->ev_ring[i].a == aid) {
                pending = YES;
                break;
            }
        }
        if (!pending) {
            [retired removeIndex:aid];
            return (uint32_t)aid;
        }
    }
    return 0;
}

/// Undo or Redo as if it was used in this window.
static void bk_undo_step_from(uint64_t handle, BOOL redo) {
    BkWindowSlot *slot = bk_slot_get(handle);
    NSUndoManager *um = slot ? slot->undo_mgr : nil;
    if (!(redo ? um.canRedo : um.canUndo)) return;
    g_undo_from = handle;
    @autoreleasepool { redo ? [um redo] : [um undo]; }
    g_undo_from = 0;
    bk_undo_settle();
}

void bk_undo_perform(uint64_t handle) { bk_undo_step_from(handle, NO); }
void bk_redo_perform(uint64_t handle) { bk_undo_step_from(handle, YES); }

void bk_undo_clear(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot) bk_undo_clear_window(slot);
}

uint32_t bk_undo_can_undo(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return (slot && slot->undo_mgr && slot->undo_mgr.canUndo) ? 1u : 0u;
}

uint32_t bk_undo_can_redo(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return (slot && slot->undo_mgr && slot->undo_mgr.canRedo) ? 1u : 0u;
}

uint32_t bk_undo_action_name(uint64_t handle, uint32_t is_redo, uint32_t menu_title, uint8_t *out_buf, size_t cap) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->undo_mgr) return 0u;
    @autoreleasepool {
        NSUndoManager *um = slot->undo_mgr;
        NSString *s = nil;
        if (menu_title) {
            s = is_redo ? um.redoMenuItemTitle : um.undoMenuItemTitle;
        } else {
            s = is_redo ? um.redoActionName : um.undoActionName;
        }
        if (!s || s.length == 0) return 0u;
        NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
        if (!d || d.length == 0) return 0u;
        size_t full = (size_t)d.length;
        if (out_buf && cap > 0) {
            size_t n = full < cap ? full : cap;
            memcpy(out_buf, d.bytes, n);
        }
        return (uint32_t)full;
    }
}

void bk_undo_set_levels_limit(uint64_t handle, uint32_t limit) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    NSUndoManager *um = bk_ensure_undo_manager(slot);
    um.levelsOfUndo = (NSUInteger)limit;
}

void bk_window_set_tint_color(uint64_t handle, float r, float g, float b, float a) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    @autoreleasepool {
        UIColor *tc = (a > 0.001f) ? [UIColor colorWithRed:r green:g blue:b alpha:a] : nil;
        if (slot->window && (slot->tint == tc || [slot->tint isEqual:tc])) return;
        slot->tint = tc;
        BkEvent ev = {0};
        ev.kind = BK_EV_APPEARANCE_CHANGED;  // the window reads its accent colour again
        bk_slot_push_event(slot, ev);
        if (slot->window) {
            slot->window.tintColor = tc;
        }
        if (slot->canvas) {
            slot->canvas.tintColor = tc;
            [slot->canvas requestDisplayLinkWake:YES];
        }
    }
}

void bk_scroll_log_set_enabled(uint32_t enabled) {
    g_scroll_log.enabled_cache = (enabled != 0u) ? 1 : 0;
    if (enabled == 0u) {
        os_unfair_lock_lock(&g_scroll_log.lock);
        g_scroll_log.active = NO;
        g_scroll_log.session_gen++;
        os_unfair_lock_unlock(&g_scroll_log.lock);
        dispatch_async(dispatch_get_main_queue(), ^{
            bk_scroll_log_follow(nil);
            if (g_scroll_log_hud) g_scroll_log_hud.hidden = YES;
        });
    }
}

uint32_t bk_scroll_log_last_summary(uint8_t *out_buf, size_t cap) {
    @autoreleasepool {
        NSString *s = g_scroll_log_last_summary_str;
        if (!s || s.length == 0) return 0u;
        NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
        if (!d || d.length == 0) return 0u;
        size_t full = (size_t)d.length;
        if (out_buf && cap > 0) {
            size_t n = full < cap ? full : cap;
            memcpy(out_buf, d.bytes, n);
        }
        return (uint32_t)full;
    }
}

uint32_t bk_scroll_tiles_begin(uint64_t handle,
                               uint32_t scroll_id,
                               uint64_t content_gen,
                               float tile_w_pt,
                               float tile_h_pt,
                               uint32_t flags,
                               BkScrollTileRequest *out_reqs,
                               uint32_t max_reqs) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || g_in_background_tick) return 0u;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    return cv ? [cv scrollTilesBegin:scroll_id
                          contentGen:content_gen
                             tileWPt:tile_w_pt
                             tileHPt:tile_h_pt
                               flags:flags
                             outReqs:out_reqs
                             maxReqs:max_reqs] : 0u;
}

uint32_t bk_scroll_tile_commit(uint64_t handle,
                               uint32_t scroll_id,
                               int32_t tile_x,
                               int32_t tile_y,
                               uint64_t content_gen,
                               const BkFrameHeader *hdr,
                               const BkUIInstance *ui, size_t ui_count,
                               const BkCardInstance *cards, size_t card_count,
                               const BkGlyphInstance *glyphs, size_t glyph_count,
                               const BkCutoutUniforms *cutouts, size_t cutout_count) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || !slot->metal) return 0u;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    return cv ? [cv scrollTileCommit:scroll_id
                              engine:slot->metal
                               tileX:tile_x
                               tileY:tile_y
                          contentGen:content_gen
                              header:hdr
                                  ui:ui uiCount:ui_count
                               cards:cards cardCount:card_count
                              glyphs:glyphs glyphCount:glyph_count
                             cutouts:cutouts cutoutCount:cutout_count] : 0u;
}

void bk_scroll_tiles_invalidate_range(uint64_t handle, uint32_t scroll_id, float y0_pt, float y1_pt) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    if (cv) [cv scrollTilesInvalidateRange:scroll_id y0:y0_pt y1:y1_pt];
}

void bk_scroll_tiles_end(uint64_t handle, uint32_t scroll_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    if (cv) [cv scrollTilesEnd:scroll_id];
}

void bk_ios_surface_set_tiled_bg(uint64_t handle, uint32_t scroll_id, uint32_t active,
                                 float r, float g, float b, float a) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    if (!cv) return;
    UIColor *bg = active ? [UIColor colorWithRed:r green:g blue:b alpha:a] : nil;
    [cv setTiledBgOnly:(active != 0u) scrollId:scroll_id color:bg];
}
