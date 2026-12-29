// ----------------------------------------------------------------------------
// Window Delegate (Close, Key Focus, Appearance)
// ----------------------------------------------------------------------------

@interface BKWindowDelegate : NSObject <NSWindowDelegate>
@property (nonatomic, assign) uint64_t bkHandle;
@end

@implementation BKWindowDelegate
- (NSUndoManager *)windowWillReturnUndoManager:(NSWindow *)window {
    (void)window;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    return slot ? slot->undo_mgr : nil;
}
- (BOOL)windowShouldClose:(NSWindow *)sender {
    (void)sender;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_CLOSE_REQUESTED;
        bk_slot_push_event(slot, ev);
    }
    return NO;
}
- (void)windowDidBecomeKey:(NSNotification *)note {
    (void)note;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_FOCUS_CHANGED;
        ev.a = 1;
        bk_slot_push_event(slot, ev);
        [slot->canvas tintChanged];
        [slot->canvas requestDisplayLinkWake:YES];
    }
}
- (void)windowDidResignKey:(NSNotification *)note {
    (void)note;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_FOCUS_CHANGED;
        ev.a = 0;
        bk_slot_push_event(slot, ev);
        [slot->canvas tintChanged];
        [slot->canvas requestDisplayLinkWake:YES];
    }
}
- (void)bkUpdateVisibilityForWindow:(NSWindow *)win {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !slot->canvas || !slot->metal || !win) return;
    if (slot->awaiting_first_present) return;
    [slot->canvas beginSheet];
    BOOL hidden = win.isMiniaturized || ((win.occlusionState & NSWindowOcclusionStateVisible) == 0);
    if (hidden) {
        [slot->canvas setDisplayLinkPaused:YES];
        [slot->canvas reclaimTiledScrollMemory:YES];
        bk_metal_set_volatile(slot->metal, YES);
        // Reclaim full-resolution Retina swapchain IOSurfaces while miniaturized/occluded
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        slot->canvas.metalLayer.drawableSize = CGSizeMake(1.0, 1.0);
        slot->canvas.metalLayer.maximumDrawableCount = 2;
        [CATransaction commit];
    } else {
        bk_metal_update_drawable_size(slot->metal, slot->width_pt, slot->height_pt, slot->backing_scale, slot->canvas.bkInLiveResize);
        // Push RESIZE so static/idle apps immediately re-render after drawable reclamation
        BkEvent ev = {0};
        ev.kind = BK_EV_RESIZE;
        ev.x = slot->width_pt;
        ev.y = slot->height_pt;
        ev.dx = slot->backing_scale;
        ev.d = (uint32_t)slot->handle;
        bk_slot_push_event(slot, ev);
        if (slot->live_app_handle != 0) {
            BOOL prevForce = slot->force_sync_present;
            slot->force_sync_present = YES;
            bk_invoke_live_tick(slot);
            slot->force_sync_present = prevForce;
        }
        [slot->canvas requestDisplayLinkWake:YES];
    }
}
- (void)windowDidMiniaturize:(NSNotification *)note {
    [self bkUpdateVisibilityForWindow:(NSWindow *)note.object];
}
- (void)windowDidDeminiaturize:(NSNotification *)note {
    [self bkUpdateVisibilityForWindow:(NSWindow *)note.object];
}
- (void)windowDidChangeOcclusionState:(NSNotification *)note {
    [self bkUpdateVisibilityForWindow:(NSWindow *)note.object];
}
- (void)windowDidResize:(NSNotification *)note {
    (void)note;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !slot->canvas || !slot->window) return;
    // Sync final post-resize geometry and schedule a transaction-aligned redraw (covers external
    // setFrame:/AXSize resizes, zoom, and full-screen transitions where bkInLiveResize is NO).
    [slot->canvas bkSyncGeometryWithWindow];
    [slot->canvas drawInThisTransaction];
}
- (void)windowDidChangeScreen:(NSNotification *)note {
    (void)note;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot && slot->canvas) [slot->canvas noteScreenChanged];
}
- (void)windowDidChangeBackingProperties:(NSNotification *)note {
    NSWindow *win = (NSWindow *)note.object;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !win) return;
    float newScale = (float)(win.backingScaleFactor > 0.5 ? win.backingScaleFactor : 1.0);
    // Never reallocate the swapchain while miniaturized (it would undo the 1x1 reclaim). Color-space-only
    // changes carry the same scale and are already handled by the canvas view's own callback.
    if (win.isMiniaturized) {
        slot->backing_scale = newScale;
        return;
    }
    if (fabsf(slot->backing_scale - newScale) < 0.001f) return;
    slot->backing_scale = newScale;
    if (slot->metal) {
        bk_metal_update_drawable_size(slot->metal, slot->width_pt, slot->height_pt, newScale, slot->canvas ? slot->canvas.bkInLiveResize : NO);
    }
    BkEvent ev = {0};
    ev.kind = BK_EV_DPI_CHANGED;
    ev.x = slot->width_pt;
    ev.y = slot->height_pt;
    ev.dx = newScale;
    ev.d = (uint32_t)slot->handle;
    bk_slot_push_event(slot, ev);
    if (slot->canvas) [slot->canvas requestDisplayLinkWake:YES];
}
@end

// ----------------------------------------------------------------------------
// NSApplicationDelegate & Live System Appearance / A11y / Accent Observers
// ----------------------------------------------------------------------------

@interface BKAppDelegate : NSObject <NSApplicationDelegate>
@end

static BKAppDelegate *g_app_delegate = nil;

static uint32_t g_sys_colors_epoch = 1u;

static void bk_broadcast_appearance_changed(void) {
    g_sys_colors_epoch++;
    if (g_sys_colors_epoch == 0u) g_sys_colors_epoch = 1u;
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (g_slots[i].in_use && !g_slots[i].is_headless) {
            BkEvent ev = {0};
            ev.kind = BK_EV_APPEARANCE_CHANGED;
            ev.d = (uint32_t)g_slots[i].handle;
            bk_slot_push_event(&g_slots[i], ev);
            [g_slots[i].canvas tintChanged];
            if (g_slots[i].canvas) [g_slots[i].canvas requestDisplayLinkWake:YES];
        }
    }
}

/// Hidden is the Mac's background: nothing of the app shows. One that is only inactive still shows its windows.
static void bk_push_lifecycle(uint32_t phase) {
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (!g_slots[i].in_use || !g_slots[i].canvas) continue;
        bk_slot_push_event(&g_slots[i], (BkEvent){.kind = BK_EV_LIFECYCLE, .a = phase, .d = (uint32_t)g_slots[i].handle});
    }
}

@implementation BKAppDelegate
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender;
    BkWindowSlot *slot = bk_app_slot();
    if (!flag) [slot->window makeKeyAndOrderFront:nil];
    BkEvent ev = {0};
    ev.kind = BK_EV_REOPEN;
    ev.a = flag ? 1u : 0u;
    ev.d = (uint32_t)slot->handle;
    bk_slot_push_event(slot, ev);
    [slot->canvas requestDisplayLinkWake:YES];
    return YES;
}
- (void)application:(NSApplication *)application openURLs:(NSArray<NSURL *> *)urls {
    (void)application;
    BkWindowSlot *target = bk_app_slot();
    for (NSURL *url in urls) bk_slot_push_open_url(target, url.absoluteString);
}
- (void)onSystemAppearanceOrA11yChanged:(NSNotification *)note {
    (void)note;
    bk_reduce_motion_set_system([NSWorkspace sharedWorkspace].accessibilityDisplayShouldReduceMotion ? 1u : 0u);
    bk_broadcast_appearance_changed();
}
- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    (void)object; (void)change; (void)context;
    if ([keyPath isEqualToString:@"effectiveAppearance"]) {
        bk_broadcast_appearance_changed();
    }
}
- (void)onSignificantTimeChanged:(NSNotification *)note {
    (void)note;
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (g_slots[i].in_use && g_slots[i].canvas) {
            BkEvent ev = {0};
            ev.kind = BK_EV_SIGNIFICANT_TIME_CHANGE;
            ev.d = (uint32_t)g_slots[i].handle;
            bk_slot_push_event(&g_slots[i], ev);
        }
    }
    bk_app_wake();
}
- (void)applicationDidHide:(NSNotification *)note { (void)note; bk_push_lifecycle(2u); }
- (void)applicationDidUnhide:(NSNotification *)note { (void)note; bk_push_lifecycle(3u); }
@end

// ----------------------------------------------------------------------------
// Public C Host API (`bk_*`)
// ----------------------------------------------------------------------------

extern void *objc_autoreleasePoolPush(void);
extern void objc_autoreleasePoolPop(void *pool);

static void bk_end_call(void **pool) {
    if (*pool) objc_autoreleasePoolPop(*pool);
}

/// First line of a call that an app makes each frame: lets go of what AppKit autoreleased in it. An app with a loop of its own
/// may have no pool and no live tick, and then `bk_begin_turn` doesn't run either. Not inside a turn of AppKit's: it may be
/// tracking the very view that goes.
#define BK_CALL_POOL \
    __attribute__((cleanup(bk_end_call), unused)) void *bkCallPool = g_live_tick_slot ? NULL : objc_autoreleasePoolPush()

/// Lets go of what AppKit autoreleased since the last turn, as its own event loop does. No pool is around a loop written in
/// Blood, so all of it, closed windows with everything in them too, would stay until the app quits.
static void bk_begin_turn(void) {
    static void *turnPool = NULL;
    if (g_live_tick_slot) return; // inside a turn of AppKit's
    if (turnPool) objc_autoreleasePoolPop(turnPool);
    turnPool = objc_autoreleasePoolPush();
}

void bk_app_init(void) {
    if (g_app_initialized) return;
    if (g_session_t0 <= 0.0) g_session_t0 = CACurrentMediaTime();
    g_app_initialized = YES;
    bk_metal_prepare();
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSWindow setAllowsAutomaticWindowTabbing:NO];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        g_menu_target = [[BKMenuTarget alloc] init];
        g_app_delegate = [[BKAppDelegate alloc] init];
        [NSApp setDelegate:g_app_delegate];

        // Observe live Dark/Light Mode, Accent Color, and Reduce Transparency / Increase Contrast toggles
        [NSApp addObserver:g_app_delegate forKeyPath:@"effectiveAppearance" options:NSKeyValueObservingOptionNew context:NULL];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:g_app_delegate selector:@selector(onSystemAppearanceOrA11yChanged:)
                   name:NSSystemColorsDidChangeNotification object:nil];
        [nc addObserver:g_app_delegate selector:@selector(onSignificantTimeChanged:)
                   name:NSCalendarDayChangedNotification object:nil];
        [nc addObserver:g_app_delegate selector:@selector(onSignificantTimeChanged:)
                   name:NSSystemTimeZoneDidChangeNotification object:nil];
        [nc addObserver:g_app_delegate selector:@selector(onSignificantTimeChanged:)
                   name:NSCurrentLocaleDidChangeNotification object:nil];
        [[[NSWorkspace sharedWorkspace] notificationCenter]
            addObserver:g_app_delegate selector:@selector(onSystemAppearanceOrA11yChanged:)
                   name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
        bk_reduce_motion_set_system([NSWorkspace sharedWorkspace].accessibilityDisplayShouldReduceMotion ? 1u : 0u);

        // Deliver pressure on the main queue so each window can release only artwork it owns.
        static dispatch_source_t pressure;
        pressure = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
            DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, dispatch_get_main_queue());
        if (pressure) {
            dispatch_source_set_event_handler(pressure, ^{
                for (int i = 0; i < BK_MAX_WINDOWS; i++) {
                    BkWindowSlot *slot = &g_slots[i];
                    if (!slot->in_use || slot->is_headless) continue;
                    bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_MEMORY_WARNING, .d = (uint32_t)slot->handle});
                    [slot->canvas requestDisplayLinkWake:YES];
                }
            });
            dispatch_activate(pressure);
        }

        bk_watch_main_loop();
        [NSApp finishLaunching];
    }
    bk_begin_turn(); // for the windows made before the first poll
}

static BOOL bk_background_launch_enabled(void) {
    static int cached = -1;
    if (cached >= 0) return cached != 0;
    BOOL on = NO;
    const char *env = getenv("BK_BACKGROUND");
    if (env && env[0] != '\0' && env[0] != '0') on = YES;
    if (!on) {
        for (NSString *arg in [[NSProcessInfo processInfo] arguments]) {
            if ([arg isEqualToString:@"--bk-background"]) { on = YES; break; }
        }
    }
    cached = on ? 1 : 0;
    return on;
}

/// The height asked for a Settings window is its page's, as in SwiftUI. The page also runs under the title bar, which blurs it.
static CGFloat bk_settings_title_bar_height(void) {
    return [NSWindow frameRectForContentRect:NSZeroRect styleMask:NSWindowStyleMaskTitled].size.height;
}

uint64_t bk_window_create(const uint8_t *title, size_t title_len,
                          float w_pt, float h_pt,
                          float min_w_pt, float min_h_pt,
                          uint32_t style_mode, uint32_t flags) {
    if (!g_app_initialized && style_mode != BK_WIN_HEADLESS) {
        bk_app_init();
    }
    BkWindowSlot *slot = bk_slot_alloc();
    if (!slot) return 0;

    slot->style_mode = style_mode;
    slot->width_pt = w_pt;
    slot->height_pt = h_pt;
    slot->backing_scale = 2.0f;
    slot->is_headless = (style_mode == BK_WIN_HEADLESS);
    slot->test_background_tick = NO;
    slot->test_surfaces = NULL;

    if (slot->is_headless) {
        slot->metal = bk_metal_create(nil, YES);
        return slot->handle;
    }

    @autoreleasepool {
        BOOL isPanel = (style_mode == BK_WIN_FLOATING_PANEL || style_mode == BK_WIN_OVERLAY_HUD);
        NSWindowStyleMask mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                 NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable |
                                 NSWindowStyleMaskFullSizeContentView;
        if (isPanel) {
            // Non-activating panel: HUDs/utility panels must not activate the app or steal key focus.
            mask = NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel | NSWindowStyleMaskFullSizeContentView;
        } else if (style_mode == BK_WIN_SETTINGS) {
            mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskFullSizeContentView;
            h_pt += (float)bk_settings_title_bar_height();
            slot->height_pt = h_pt;
        }
        NSRect frame = NSMakeRect(0, 0, w_pt, h_pt);
        NSWindow *win = nil;
        if (isPanel) {
            BKPanel *panel = [[BKPanel alloc] initWithContentRect:frame
                                                       styleMask:mask
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
            panel.becomesKeyOnlyIfNeeded = YES;
            panel.floatingPanel = YES;
            panel.hidesOnDeactivate = NO;
            panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                       NSWindowCollectionBehaviorFullScreenAuxiliary;
            panel.bkHandle = slot->handle;
            win = panel;
        } else {
            BKWindow *bkw = [[BKWindow alloc] initWithContentRect:frame
                                                       styleMask:mask
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
            bkw.bkHandle = slot->handle;
            win = bkw;
        }
        win.titleVisibility = (style_mode == BK_WIN_SETTINGS) ? NSWindowTitleVisible : NSWindowTitleHidden;
        win.titlebarAppearsTransparent = (style_mode != BK_WIN_SETTINGS);
        win.releasedWhenClosed = NO;
        // Custom 44pt unified titlebars draw under the full-size content view; AppKit tabbing
        // would overlay a 44pt tab strip that we do not lay out.
        win.tabbingMode = NSWindowTabbingModeDisallowed;
        if (style_mode == BK_WIN_STANDARD) {
            // Attach a lightweight per-window unified toolbar so macOS centers traffic lights at y=26
            // (matching Finder/Music) without cross-window toolbar identifier interference.
            NSString *tbId = [NSString stringWithFormat:@"BloodKitUnifiedToolbar.%llu", (unsigned long long)slot->handle];
            NSToolbar *tb = [[NSToolbar alloc] initWithIdentifier:tbId];
            tb.allowsUserCustomization = NO;
            tb.autosavesConfiguration = NO;
            tb.displayMode = NSToolbarDisplayModeIconOnly;
            win.toolbar = tb;
            win.toolbarStyle = NSWindowToolbarStyleUnified;
            win.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
        } else if (style_mode == BK_WIN_SETTINGS) {
            win.toolbarStyle = NSWindowToolbarStylePreference;
            win.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace;
        }
        if (min_w_pt > 0 && min_h_pt > 0) {
            win.minSize = NSMakeSize(min_w_pt, min_h_pt);
        }
        if (style_mode == BK_WIN_FLOATING_PANEL) {
            win.level = NSFloatingWindowLevel;
            win.backgroundColor = [NSColor windowBackgroundColor];
        } else if (style_mode == BK_WIN_OVERLAY_HUD) {
            win.level = NSStatusWindowLevel;
            win.opaque = NO;
            win.backgroundColor = [NSColor clearColor];
            win.hasShadow = NO;
        } else {
            win.backgroundColor = [NSColor windowBackgroundColor];
        }
        if (title && title_len > 0) {
            NSString *t = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
            if (t) win.title = t;
        }

        BKCanvasView *cv = [[BKCanvasView alloc] initWithFrame:frame handle:slot->handle];
        win.contentView = cv;
        BKWindowDelegate *del = [[BKWindowDelegate alloc] init];
        del.bkHandle = slot->handle;
        win.delegate = del;
        objc_setAssociatedObject(win, "bk_delegate", del, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        slot->window = (BKWindow *)win;
        slot->canvas = cv;
        slot->backing_scale = (float)(win.backingScaleFactor > 0.5 ? win.backingScaleFactor : 1.0);
        slot->metal = bk_metal_create(cv.metalLayer, NO);
        if (slot->metal) {
            bk_metal_update_drawable_size(slot->metal, w_pt, h_pt, slot->backing_scale, NO);
        }

        [win center];
        // Cascade additional standard windows off the current key window so Cmd+N windows don't stack invisibly.
        // cascadeTopLeftFromPoint: is stateless: it positions the window and returns the next start point.
        if (style_mode == BK_WIN_STANDARD) {
            static NSPoint g_next_cascade_point = {0.0, 0.0};
            static BOOL g_has_cascade_point = NO;
            NSWindow *kw = [NSApp keyWindow];
            if (kw && kw != win && kw.isVisible && [kw isKindOfClass:[BKWindow class]] &&
                (kw.styleMask & NSWindowStyleMaskTitled) != 0) {
                NSPoint start = NSMakePoint(NSMinX(kw.frame), NSMaxY(kw.frame));
                NSPoint afterStart = [win cascadeTopLeftFromPoint:start];
                // Position the new window one cascade step from kw's top-left and retain the next point.
                g_next_cascade_point = [win cascadeTopLeftFromPoint:afterStart];
                g_has_cascade_point = YES;
            } else if (g_has_cascade_point) {
                g_next_cascade_point = [win cascadeTopLeftFromPoint:g_next_cascade_point];
            } else {
                // NSZeroPoint leaves the centered frame in place and returns the next cascade point.
                g_next_cascade_point = [win cascadeTopLeftFromPoint:NSZeroPoint];
                g_has_cascade_point = YES;
            }
        }
        // Hold the window offscreen until its very first Metal frame presents synchronously
        // so autosave frame restore, NSSplitViewController, NSToolbar, and initial pixels appear
        // together in one clean commit with zero blank/flash frame!
        slot->awaiting_first_present = YES;
        slot->no_activate = ((flags & BK_WINF_NO_ACTIVATE) != 0u) || bk_background_launch_enabled();
        [cv requestDisplayLinkWake:YES];
    }
    return slot->handle;
}

static void bk_mac_repeat_timers_cancel_window(uint64_t handle);
static void bk_timers_cancel_for_window(uint64_t handle);

// The closing slot is still reserved and can itself be the first active window.
uint64_t bk_audio_sibling_window(uint64_t handle) {
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (g_slots[i].in_use && g_slots[i].handle != handle) return g_slots[i].handle;
    }
    return 0;
}

void bk_window_destroy(uint64_t handle) {
    bk_metal_texture_cancel_window(handle);
    bk_mac_repeat_timers_cancel_window(handle);
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    bk_timers_cancel_for_window(handle);
    // AppKit leaves a menu open when its window closes, and the app waits in it for a click or Escape.
    if (g_ctxmenu_window == handle) [g_ctxmenu cancelTrackingWithoutAnimation];
    if (slot->canvas) [slot->canvas shutdown];
    if (slot->window) {
        // A window that closes under its sheet stays with it for good.
        for (NSWindow *sheet in [slot->window.sheets copy]) [slot->window endSheet:sheet];
        [slot->window setFrameAutosaveName:@""]; // the next window may take the name before this one is gone
        [slot->window close];
    }
    if (slot->metal) {
        bk_metal_destroy(slot->metal);
        slot->metal = NULL;
    }
    bk_async_purge_window(handle); // last, as a file panel that closes with its window answers too
    slot->canvas = nil;
    slot->window = nil;
    slot->undo_mgr = nil;
    bk_audio_window_destroyed(handle);
    bk_ring_release(slot);
    free(slot->test_surfaces);
    slot->test_surfaces = NULL;
    slot->in_use = NO;
}

void bk_window_set_title(uint64_t handle, const uint8_t *title, size_t title_len) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window || !title) return;
    NSString *t = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
    if (t) slot->window.title = t;
}

void bk_window_set_size(uint64_t handle, float w_pt, float h_pt) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    if (slot->style_mode == BK_WIN_SETTINGS) h_pt += (float)bk_settings_title_bar_height();
    slot->width_pt = w_pt;
    slot->height_pt = h_pt;
    if (slot->window) {
        [slot->window setContentSize:NSMakeSize(w_pt, h_pt)];
    }
}

void bk_window_set_visible(uint64_t handle, uint32_t visible) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window) return;
    if (visible) {
        slot->awaiting_first_present = NO;
        BOOL isPanel = (slot->style_mode == BK_WIN_FLOATING_PANEL || slot->style_mode == BK_WIN_OVERLAY_HUD);
        if (slot->no_activate || isPanel) {
            [slot->window orderFront:nil];
        } else {
            [slot->window makeKeyAndOrderFront:nil];
        }
    } else {
        [slot->window orderOut:nil];
    }
}

void bk_window_focus(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window) return;
    slot->awaiting_first_present = NO;
    if (slot->window.isMiniaturized) {
        [slot->window deminiaturize:nil];
    }
    [slot->window makeKeyAndOrderFront:nil];
    if (slot->canvas) {
        [slot->canvas keepKeysOnFocus];
        [slot->canvas requestDisplayLinkWake:YES];
    }
    [NSApp activateIgnoringOtherApps:YES];
}

uint32_t bk_ios_request_new_scene(const uint8_t *act_type, size_t act_len, const uint8_t *info, size_t info_len) {
    (void)act_type; (void)act_len; (void)info; (void)info_len;
    return 0u;
}

void bk_window_set_behind_window_mode(uint64_t handle, uint32_t mode) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    slot->behind_window_mode = mode;
    if (slot->canvas) [slot->canvas setBehindWindowMode:mode];
}

void bk_window_set_appearance(uint64_t handle, uint32_t mode) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window) return;
    g_sys_colors_epoch++;
    if (g_sys_colors_epoch == 0u) g_sys_colors_epoch = 1u;
    if (mode == 0) slot->window.appearance = nil;
    else if (mode == 1) slot->window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    else slot->window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
}

void bk_window_start_drag(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window || !slot->canvas) return;
    NSEvent *ev = slot->canvas.lastMouseDownEvent;
    if (!ev) ev = [NSApp currentEvent];
    if (ev) {
        [slot->window performWindowDragWithEvent:ev];
    }
}

void bk_window_titlebar_double_click(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window) return;
    NSString *action = [[NSUserDefaults standardUserDefaults] stringForKey:@"AppleActionOnDoubleClick"];
    if ([action isEqualToString:@"Minimize"]) {
        [slot->window miniaturize:nil];
    } else if (![action isEqualToString:@"None"]) {
        [slot->window zoom:nil];
    }
}

void bk_window_toggle_fullscreen(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->window) [slot->window toggleFullScreen:nil];
}

void bk_window_set_autosave_name(uint64_t handle, const uint8_t *name, size_t name_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window || !name || name_len == 0) return;
    NSString *s = [[NSString alloc] initWithBytes:name length:name_len encoding:NSUTF8StringEncoding];
    if (!s || s.length == 0) return;
    BOOL restored = [slot->window setFrameUsingName:s];
    [slot->window setFrameAutosaveName:s];
    if (restored) {
        NSSize csz = slot->window.contentView ? slot->window.contentView.bounds.size : slot->window.frame.size;
        if (csz.width >= 1.0 && csz.height >= 1.0) {
            slot->width_pt = (float)csz.width;
            slot->height_pt = (float)csz.height;
            float sc = (float)(slot->window.backingScaleFactor > 0.5 ? slot->window.backingScaleFactor : 1.0);
            slot->backing_scale = sc;
            if (slot->metal) {
                bk_metal_update_drawable_size(slot->metal, slot->width_pt, slot->height_pt, sc, NO);
            }
        }
    }
}

void bk_window_get_size(uint64_t handle, float *out_w, float *out_h, float *out_scale) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    if (slot->canvas && slot->window && !slot->is_headless) {
        NSSize sz = slot->canvas.bounds.size;
        if (sz.width >= 1.0 && sz.height >= 1.0) {
            slot->width_pt = (float)sz.width;
            slot->height_pt = (float)sz.height;
        }
        CGFloat sc = slot->window.backingScaleFactor;
        if (sc >= 0.5) slot->backing_scale = (float)sc;
    }
    if (out_w) *out_w = slot->width_pt;
    if (out_h) *out_h = slot->height_pt;
    if (out_scale) *out_scale = slot->backing_scale;
}

void bk_window_stoplight_bounds(uint64_t handle, BkRect *out_rect) {
    if (!out_rect) return;
    *out_rect = (BkRect){ 12.0f, 12.0f, 54.0f, 14.0f };
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window || !slot->canvas) return;
    NSButton *b0 = [slot->window standardWindowButton:NSWindowCloseButton];
    NSButton *b2 = [slot->window standardWindowButton:NSWindowZoomButton];
    if (b0 && b2) {
        NSRect r0 = [slot->canvas convertRect:b0.bounds fromView:b0];
        NSRect r2 = [slot->canvas convertRect:b2.bounds fromView:b2];
        NSRect u = NSUnionRect(r0, r2);
        *out_rect = (BkRect){ (float)u.origin.x, (float)u.origin.y, (float)u.size.width, (float)u.size.height };
    }
}
