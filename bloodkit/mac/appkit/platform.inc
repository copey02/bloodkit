void bk_context_menu_regions_sync(uint64_t handle,
                                  const BkContextMenuRegion *regions, size_t region_count,
                                  const BkContextMenuItem *items, size_t item_count,
                                  const uint8_t *strings, size_t strings_len) {
    (void)handle; (void)regions; (void)region_count;
    (void)items; (void)item_count; (void)strings; (void)strings_len;
}

uint32_t bk_context_menu_lifted_id(uint64_t handle) {
    (void)handle;
    return 0u;
}

void bk_surface_layout_margins(uint64_t handle, float *out_leading, float *out_trailing) {
    (void)handle;
    if (out_leading) *out_leading = 16.0f;
    if (out_trailing) *out_trailing = 16.0f;
}

void bk_native_swipe_rows_sync(uint64_t handle,
                               const BkNativeSwipeRow *rows, size_t row_count,
                               const BkNativeSwipeAction *actions, size_t action_count,
                               const uint8_t *strings, size_t strings_len) {
    (void)handle; (void)rows; (void)row_count;
    (void)actions; (void)action_count; (void)strings; (void)strings_len;
}

uint32_t bk_native_swipe_poll(uint64_t handle, uint32_t row_id) {
    (void)handle; (void)row_id;
    return 0u;
}

uint32_t bk_native_swipe_is_held(uint64_t handle, uint32_t row_id) {
    (void)handle; (void)row_id;
    return 0u;
}

static uint32_t bk_pack_nscolor(NSColor *c) {
    if (!c) return 0xFF007AFFu;
    NSColor *s = [c colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
    if (!s) return 0xFF007AFFu;
    CGFloat r = 0, g = 0, b = 0, a = 1;
    [s getRed:&r green:&g blue:&b alpha:&a];
    uint32_t ua = (uint32_t)llround(fmax(0.0, fmin(1.0, a)) * 255.0);
    uint32_t ur = (uint32_t)llround(fmax(0.0, fmin(1.0, r)) * 255.0);
    uint32_t ug = (uint32_t)llround(fmax(0.0, fmin(1.0, g)) * 255.0);
    uint32_t ub = (uint32_t)llround(fmax(0.0, fmin(1.0, b)) * 255.0);
    return (ua << 24) | (ur << 16) | (ug << 8) | ub;
}

static BkSystemColors g_sys_colors_cache[4];
static uint32_t g_sys_colors_cache_epoch[4] = { 0u, 0u, 0u, 0u };

void bk_get_system_colors(uint64_t handle, uint32_t is_light, uint32_t high_contrast, BkSystemColors *out_colors) {
    (void)handle;
    if (!out_colors) return;
    uint32_t slotIdx = ((is_light ? 1u : 0u) << 1u) | (high_contrast ? 1u : 0u);
    if (g_sys_colors_cache_epoch[slotIdx] == g_sys_colors_epoch) {
        *out_colors = g_sys_colors_cache[slotIdx];
        return;
    }
    @autoreleasepool {
        NSAppearanceName name = is_light
            ? (high_contrast ? NSAppearanceNameAccessibilityHighContrastAqua : NSAppearanceNameAqua)
            : (high_contrast ? NSAppearanceNameAccessibilityHighContrastDarkAqua : NSAppearanceNameDarkAqua);
        NSAppearance *app = [NSAppearance appearanceNamed:name];
        __block BkSystemColors sc;
        memset(&sc, 0, sizeof(sc));
        void (^fill)(void) = ^{
            sc.blue = bk_pack_nscolor([NSColor systemBlueColor]);
            sc.red = bk_pack_nscolor([NSColor systemRedColor]);
            sc.orange = bk_pack_nscolor([NSColor systemOrangeColor]);
            sc.yellow = bk_pack_nscolor([NSColor systemYellowColor]);
            sc.green = bk_pack_nscolor([NSColor systemGreenColor]);
            sc.mint = bk_pack_nscolor([NSColor systemMintColor]);
            sc.teal = bk_pack_nscolor([NSColor systemTealColor]);
            sc.cyan = bk_pack_nscolor([NSColor systemCyanColor]);
            sc.indigo = bk_pack_nscolor([NSColor systemIndigoColor]);
            sc.purple = bk_pack_nscolor([NSColor systemPurpleColor]);
            sc.pink = bk_pack_nscolor([NSColor systemPinkColor]);
            sc.brown = bk_pack_nscolor([NSColor systemBrownColor]);
            sc.gray = bk_pack_nscolor([NSColor systemGrayColor]);
            sc.gray2 = is_light ? 0xFFAEAEB2u : 0xFF636366u;
            sc.gray3 = is_light ? 0xFFC7C7CCu : 0xFF48484Au;
            sc.gray4 = is_light ? 0xFFD1D1D6u : 0xFF3A3A3Cu;
            sc.gray5 = is_light ? 0xFFE5E5EAu : 0xFF2C2C2Eu;
            sc.gray6 = is_light ? 0xFFF2F2F7u : 0xFF1C1C1Eu;
            sc.label = bk_pack_nscolor([NSColor labelColor]);
            sc.secondary_label = bk_pack_nscolor([NSColor secondaryLabelColor]);
            sc.tertiary_label = bk_pack_nscolor([NSColor tertiaryLabelColor]);
            // Use textBackgroundColor / controlBackgroundColor for canvas_bg so dark mode is always
            // Apple's neutral #1E1E1E (never macOS-14 compat #323232 or blue-black) across SDK versions.
            sc.bg = bk_pack_nscolor([NSColor controlBackgroundColor]);
            sc.secondary_bg = bk_pack_nscolor([NSColor controlBackgroundColor]);
            sc.grouped_bg = is_light ? 0xFFF2F2F7u : 0xFF000000u;
            sc.secondary_grouped_bg = is_light ? 0xFFFFFFFFu : 0xFF1C1C1Eu;
            sc.separator = bk_pack_nscolor([NSColor separatorColor]);
            sc.selected_control_text = bk_pack_nscolor(NSColor.selectedControlTextColor);
            sc.alternate_selected_control_text = bk_pack_nscolor(NSColor.alternateSelectedControlTextColor);
            sc.selected_content_bg = bk_pack_nscolor([NSColor selectedContentBackgroundColor]);
            sc.unemphasized_selected_bg = bk_pack_nscolor([NSColor unemphasizedSelectedContentBackgroundColor]);
            NSArray<NSColor *> *altCols = [NSColor alternatingContentBackgroundColors];
            sc.alternating_row_bg = bk_pack_nscolor(altCols.count > 1 ? altCols[1] : [NSColor controlBackgroundColor]);
            if (@available(macOS 14.0, *)) {
                sc.quinary_label = bk_pack_nscolor([NSColor quinaryLabelColor]);
            } else {
                sc.quinary_label = bk_pack_nscolor([NSColor quaternaryLabelColor]);
            }
        };
        if (app) {
            [app performAsCurrentDrawingAppearance:fill];
        } else {
            fill();
        }
        g_sys_colors_cache[slotIdx] = sc;
        g_sys_colors_cache_epoch[slotIdx] = g_sys_colors_epoch;
        *out_colors = sc;
    }
}

float bk_text_style_size(uint32_t style) {
    @autoreleasepool {
        switch (style) {
            case BK_TEXT_STYLE_BODY:        return (float)[NSFont systemFontSize];
            case BK_TEXT_STYLE_HEADLINE:    return (float)[NSFont systemFontSize];
            case BK_TEXT_STYLE_SUBHEADLINE: return (float)[NSFont smallSystemFontSize];
            case BK_TEXT_STYLE_CALLOUT:     return (float)[NSFont systemFontSizeForControlSize:NSControlSizeSmall] + 1.0f;
            case BK_TEXT_STYLE_FOOTNOTE:    return (float)[NSFont systemFontSizeForControlSize:NSControlSizeMini] + 1.0f;
            case BK_TEXT_STYLE_CAPTION1:    return (float)[NSFont systemFontSizeForControlSize:NSControlSizeMini] + 1.0f;
            case BK_TEXT_STYLE_CAPTION2:    return (float)[NSFont systemFontSizeForControlSize:NSControlSizeMini];
            case BK_TEXT_STYLE_TITLE1:      return 22.0f;
            case BK_TEXT_STYLE_TITLE2:      return 17.0f;
            case BK_TEXT_STYLE_TITLE3:      return 15.0f;
            case BK_TEXT_STYLE_LARGE_TITLE: return 26.0f;
            default:                        return (float)[NSFont systemFontSize];
        }
    }
}

// Blood's iOS tick tests use an AppKit headless window for their event queue.
void bk_test_background_tick(uint64_t handle, uint32_t active) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->is_headless) slot->test_background_tick = active != 0;
}

void bk_test_push_bar_event(uint64_t handle, uint32_t kind, uint32_t button) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->is_headless) bk_slot_push_event(slot, (BkEvent){.kind = kind, .a = button, .d = (uint32_t)handle});
}

/// A file dropped on the window: `path`, as UIKit's drop interaction sends it.
void bk_test_push_file_drop(uint64_t handle, const uint8_t *path, size_t path_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->is_headless) return;
    BkEvent ev = {.kind = BK_EV_FILE_DROP, .d = (uint32_t)handle};
    ev.text_off = bk_slot_push_text(slot, path, (uint32_t)path_len, &ev.text_len);
    bk_slot_push_event(slot, ev);
}

// Every test binary shares one defaults domain, so tests need keys no other process or test uses.
uint64_t bk_test_unique_id(void) {
    static _Atomic uint32_t sequence;
    return ((uint64_t)(uint32_t)getpid() << 32) | ++sequence;
}

// Setting "" with bk_defaults_set would leave the key behind.
void bk_test_defaults_remove(const uint8_t *key, size_t key_len) {
    if (!key || key_len == 0) return;
    @autoreleasepool {
        NSString *k = [[NSString alloc] initWithBytes:key length:key_len encoding:NSUTF8StringEncoding];
        if (k) [[NSUserDefaults standardUserDefaults] removeObjectForKey:k];
    }
}

/// One pixel of a PNG that `bk_render_offscreen_png` wrote, as 0xRRGGBBAA with premultiplied colours. 0 if it can't be read.
uint32_t bk_test_png_pixel(const uint8_t *path, size_t path_len, uint32_t x, uint32_t y) {
    @autoreleasepool {
        NSString *file = [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding];
        if (!file) return 0;
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:file], NULL);
        CGImageRef img = src ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
        if (src) CFRelease(src);
        if (!img) return 0;
        uint8_t px[4] = {0};
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef cg = CGBitmapContextCreate(px, 1, 1, 8, 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGFloat h = (CGFloat)CGImageGetHeight(img);
        if (cg) {
            CGContextSetBlendMode(cg, kCGBlendModeCopy);
            CGContextDrawImage(cg, CGRectMake(-(CGFloat)x, (CGFloat)y + 1.0 - h, (CGFloat)CGImageGetWidth(img), h), img);
            CGContextRelease(cg);
        }
        CGColorSpaceRelease(cs);
        CGImageRelease(img);
        return (uint32_t)px[0] << 24 | (uint32_t)px[1] << 16 | (uint32_t)px[2] << 8 | px[3];
    }
}

uint32_t bk_window_in_background_tick(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return slot && slot->is_headless && slot->test_background_tick ? 1u : 0u;
}

void bk_host_push_media_event(uint64_t handle, uint32_t cmd, float value) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_MEDIA_COMMAND;
    ev.a = cmd;
    ev.x = value;
    ev.d = (uint32_t)slot->handle;
    bk_slot_push_event(slot, ev);
    if (slot->canvas) [slot->canvas requestDisplayLinkWake:YES];
}

// ----------------------------------------------------------------------------
// Native Apple NSUndoManager Bridge (macOS Edit Menu + Cmd+Z / Cmd+Shift+Z)
// ----------------------------------------------------------------------------

/// For the app's own steps, each a group of its own. Typing goes to `BKMacHostedTextEntry.typing` or the field editor's.
static NSUndoManager *bk_new_app_undo_manager(void) {
    NSUndoManager *um = [[NSUndoManager alloc] init];
    um.groupsByEvent = NO;
    return um;
}

/// One stack for the app: its windows show the same `Data` and database, so Cmd+Z in any of them takes back the last edit.
/// The windows keep it. Closing one leaves it to the others, and it goes with the last.
static __weak NSUndoManager *g_bk_shared_undo_mgr = nil;

/// The window the person works in. A sheet's own window counts for the one it is on.
static BkWindowSlot *bk_undo_front_slot(void) {
    NSWindow *front = NSApp.keyWindow ?: NSApp.mainWindow;
    front = front.sheetParent ?: front;
    BkWindowSlot *any = NULL;
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (!g_slots[i].in_use || g_slots[i].is_headless) continue;
        if (front && g_slots[i].window == front) return &g_slots[i];
        if (!any) any = &g_slots[i];
    }
    return any;
}

static void bk_undo_recorded(BkWindowSlot *slot) { (void)slot; }

#define BK_UNDO_BRIDGE_HOST
#include "../bloodkit_undo_bridge.h"

/// Nobody hears the `fx.undo` steps of a window that is gone, however it closed.
static void bk_undo_watch_closing(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillCloseNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            for (int i = 0; i < BK_MAX_WINDOWS; i++) {
                if (g_slots[i].in_use && g_slots[i].window && g_slots[i].window == note.object) bk_undo_clear_window(&g_slots[i]);
            }
        }];
    });
}

/// A window that is on screen takes part in the app's stack. One without a page, as in tests, has a stack of its own.
static NSUndoManager *bk_ensure_undo_manager(BkWindowSlot *slot) {
    if (!slot) return nil;
    if (slot->undo_mgr) return slot->undo_mgr;
    if (!slot->is_headless) bk_undo_watch_closing();
    slot->undo_mgr = slot->is_headless ? bk_new_app_undo_manager() : bk_undo_shared(bk_new_app_undo_manager);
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
    if (!slot) return;
    bk_undo_clear_window(slot);
    [slot->canvas clearHostedTypingUndo];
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
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    NSColor *tint = (a > 0.001f) ? [NSColor colorWithSRGBRed:r green:g blue:b alpha:a] : nil;
    if (slot->tint == tint || [slot->tint isEqual:tint]) return;
    slot->tint = tint;
    if (!slot->canvas) return;
    [slot->canvas tintChanged];
    BkEvent ev = {0};
    ev.kind = BK_EV_APPEARANCE_CHANGED;  // the window reads its accent colour again
    ev.d = (uint32_t)handle;
    bk_slot_push_event(slot, ev);
    [slot->canvas requestDisplayLinkWake:YES];
}

void bk_scroll_log_set_enabled(uint32_t enabled) { (void)enabled; }
uint32_t bk_scroll_log_last_summary(uint8_t *out_buf, size_t cap) { (void)out_buf; (void)cap; return 0u; }
void bk_scroll_log_record_tile_draw(double draw_ms) { (void)draw_ms; }
void bk_scroll_log_record_tile_miss(uint32_t missing_or_stale) { (void)missing_or_stale; }

uint32_t bk_scroll_tiles_begin(uint64_t handle,
                               uint32_t scroll_id,
                               uint64_t content_gen,
                               float tile_w_pt,
                               float tile_h_pt,
                               uint32_t flags,
                               BkScrollTileRequest *out_reqs,
                               uint32_t max_reqs) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return 0u;
    return [slot->canvas scrollTilesBegin:scroll_id
                               contentGen:content_gen
                                  tileWPt:tile_w_pt
                                  tileHPt:tile_h_pt
                                    flags:flags
                                  outReqs:out_reqs
                                  maxReqs:max_reqs];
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
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || !slot->metal) return 0u;
    return [slot->canvas scrollTileCommit:scroll_id
                                   engine:slot->metal
                                    tileX:tile_x
                                    tileY:tile_y
                               contentGen:content_gen
                                   header:hdr
                                       ui:ui uiCount:ui_count
                                    cards:cards cardCount:card_count
                                   glyphs:glyphs glyphCount:glyph_count
                                  cutouts:cutouts cutoutCount:cutout_count];
}

void bk_scroll_tiles_invalidate_range(uint64_t handle, uint32_t scroll_id, float y0_pt, float y1_pt) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return;
    [slot->canvas scrollTilesInvalidateRange:scroll_id y0:y0_pt y1:y1_pt];
}

void bk_scroll_tiles_end(uint64_t handle, uint32_t scroll_id) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return;
    [slot->canvas scrollTilesEnd:scroll_id];
}

void bk_ios_surface_set_tiled_bg(uint64_t handle, uint32_t scroll_id, uint32_t active,
                                 float r, float g, float b, float a) {
    (void)handle; (void)scroll_id; (void)active; (void)r; (void)g; (void)b; (void)a;
}
