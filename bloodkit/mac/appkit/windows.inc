// ----------------------------------------------------------------------------
// Window Delegate (Close, Key Focus, Appearance)
// ----------------------------------------------------------------------------

/// Between `terminate:` and the end of the process. AppKit closes the windows, and what it saved of them has to stay.
static BOOL g_terminating = NO;
/// The app quits by itself: its loop is over, and `terminate:` comes when `main` returns. See `bk_quit_app`.
static BOOL g_quitting = NO;

static NSUndoManager *bk_ensure_undo_manager(BkWindowSlot *slot);
static NSUndoManager *bk_new_app_undo_manager(void);
static void bk_restore_finish(NSWindow *win, BOOL shown);
static void bk_register_services(void);
static void bk_notify_install_delegate(void);

@interface BKWindowDelegate : NSObject <NSWindowDelegate>
@property (nonatomic, assign) uint64_t bkHandle;
@end

@implementation BKWindowDelegate
- (NSUndoManager *)windowWillReturnUndoManager:(NSWindow *)window {
    (void)window;
    // Never nil, not even while the window goes: NSWindow would make a manager of its own and keep it for good.
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    return slot ? bk_ensure_undo_manager(slot) : bk_new_app_undo_manager();
}
- (BOOL)windowShouldClose:(NSWindow *)sender {
    (void)sender;
    if (g_terminating || g_quitting) return YES;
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
        bk_menu_flags_apply(slot); // the menu bar is one for all windows, and what is checked and greyed in it is this one's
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
    BOOL hidden = g_displays_asleep || NSApp.hidden || win.isMiniaturized || bk_window_occluded(win);
    BKCanvasView *canvas = slot->canvas;
    BOOL wasUnseen = canvas->_unseen;
    canvas->_hiddenWindow = hidden;
    canvas->_unseen = [canvas nobodySees];
    bk_metal_suspend_videos(slot->metal, canvas->_unseen);
    if (wasUnseen && !canvas->_unseen && canvas->_owesMemoryWarning) {
        canvas->_owesMemoryWarning = NO;
        bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_MEMORY_WARNING, .d = (uint32_t)slot->handle});
    }
    if (hidden) {
        if (canvas->_unseen && canvas.isPacingHeld) { // no refresh would end it
            [canvas releasePacingHold];
            bk_poll_end_wait();
        }
        [slot->canvas setDisplayLinkPaused:YES];
        [slot->canvas reclaimTiledScrollMemory:YES];
        bk_metal_set_volatile(slot->metal, YES);
        // Reclaim full-resolution Retina swapchain IOSurfaces while miniaturized/occluded
        [canvas shrinkDrawable];
        if (wasUnseen && !canvas->_unseen) [canvas requestDisplayLinkWake:YES]; // a sheet over all of the window came back
    } else {
        bk_restore_finish(win, YES);
        [canvas fitDrawableToSlot:slot];
        bk_report_scale(slot);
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
    if (!slot || !slot->canvas) return;
    [slot->canvas noteScreenChanged];
    if (!slot->canvas->_hiddenWindow) [slot->canvas requestDisplayLinkWake:YES];
}
/// A tab bar came or went. The window keeps its size, and the page below the bars doesn't (see bk_window_set_tabbing_mode).
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change context:(void *)context {
    (void)keyPath; (void)object; (void)context;
    if ([change[NSKeyValueChangeOldKey] isEqual:change[NSKeyValueChangeNewKey]]) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !slot->canvas || slot->awaiting_first_present) return;
    [slot->canvas bkSyncGeometryWithWindow];
    [slot->canvas drawInThisTransaction];
}
/// The bar and the traffic lights leave the page in full screen and come back after it, without a change of size at times.
- (void)bkFullScreenChanged {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !slot->canvas || !slot->window) return;
    [slot->canvas noteScreenChanged]; // its Space may be on another display
    [slot->canvas bkSyncGeometryWithWindow];
    [slot->window invalidateCursorRectsForView:slot->canvas];
    [slot->canvas drawInThisTransaction];
}
- (void)windowDidEnterFullScreen:(NSNotification *)note { (void)note; [self bkFullScreenChanged]; }
- (void)windowDidExitFullScreen:(NSNotification *)note { (void)note; [self bkFullScreenChanged]; }
- (void)windowDidFailToEnterFullScreen:(NSWindow *)window { (void)window; [self bkFullScreenChanged]; }
- (void)windowDidChangeBackingProperties:(NSNotification *)note {
    NSWindow *win = (NSWindow *)note.object;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !win) return;
    slot->backing_scale = (float)(win.backingScaleFactor > 0.5 ? win.backingScaleFactor : 1.0);
    // In the Dock there is nothing to draw. It hears of the scale when it comes back, see bkUpdateVisibilityForWindow:.
    if (win.isMiniaturized) return;
    // The view's own callback may have come first and taken the new scale already, so ask what the app knows.
    if (fabsf(slot->dpi_reported - slot->backing_scale) < 0.001f) return;
    [slot->canvas fitDrawableToSlot:slot];
    bk_report_scale(slot);
    [slot->canvas requestDisplayLinkWake:YES];
}
@end

// ----------------------------------------------------------------------------
// NSApplicationDelegate & Live System Appearance / A11y / Accent Observers
// ----------------------------------------------------------------------------

@interface BKAppDelegate : NSObject <NSApplicationDelegate>
@end

static BKAppDelegate *g_app_delegate = nil;
enum { BK_MENU_NEW_WINDOW = 0x41000002u }; // UI_MENU_NEW_WINDOW
static BOOL g_new_tab_wanted = NO; // the next window that opens is a tab of the one in front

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

static void bk_update_visibility(BkWindowSlot *slot) {
    BKWindowDelegate *del = (BKWindowDelegate *)slot->window.delegate;
    if ([del isKindOfClass:[BKWindowDelegate class]]) [del bkUpdateVisibilityForWindow:slot->window];
}

static void bk_update_visibility_of_all(void) {
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (g_slots[i].in_use && !g_slots[i].is_headless && g_slots[i].window) bk_update_visibility(&g_slots[i]);
    }
}

static BOOL bk_window_is_hidden(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return slot && slot->canvas && [slot->canvas nobodySees];
}

/// macOS runs out of memory. A window that somebody sees tells its app, which lets go of pictures and draws. One that nobody
/// sees gives back what the engine holds, asks for no frame, and tells its app once it shows.
static void bk_memory_pressure(void) {
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        BkWindowSlot *slot = &g_slots[i];
        if (!slot->in_use || slot->is_headless) continue;
        if ([slot->canvas nobodySees]) {
            slot->canvas->_owesMemoryWarning = YES;
            [slot->canvas reclaimTiledScrollMemory:YES];
            bk_metal_reclaim_memory(slot->metal);
            continue;
        }
        bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_MEMORY_WARNING, .d = (uint32_t)slot->handle});
        [slot->canvas requestDisplayLinkWake:YES];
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
/// The + of a tab bar, and New Tab in the File menu: the app makes a window, which `bk_window_set_tabbing_mode` makes a tab.
- (void)newWindowForTab:(id)sender {
    (void)sender;
    BkWindowSlot *slot = [g_menu_target slot];
    if (!slot) return;
    g_new_tab_wanted = YES;
    bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_MENU_ACTION, .a = BK_MENU_NEW_WINDOW, .d = (uint32_t)slot->handle});
    [slot->canvas requestDisplayLinkWake:YES];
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
- (void)applicationDidHide:(NSNotification *)note { (void)note; bk_push_lifecycle(2u); bk_update_visibility_of_all(); }
- (void)applicationDidUnhide:(NSNotification *)note { (void)note; bk_push_lifecycle(3u); bk_update_visibility_of_all(); }
- (void)onDisplaysSleep:(NSNotification *)note { (void)note; g_displays_asleep = YES; bk_update_visibility_of_all(); }
- (void)onDisplaysWake:(NSNotification *)note { (void)note; g_displays_asleep = NO; bk_update_visibility_of_all(); }
/// The Mac got hot or cool, went into Low Power Mode or left it, or its displays changed. Comes on any thread.
- (void)onDisplayRateChanged:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        for (int i = 0; i < BK_MAX_WINDOWS; i++) {
            if (g_slots[i].in_use) [g_slots[i].canvas noteScreenChanged];
        }
    });
}
/// Of a sheet or a popover: its window asks nobody for a frame when it comes out from under another app's.
- (void)onAnyOcclusionChange:(NSNotification *)note {
    NSWindow *win = note.object;
    if ([win isKindOfClass:[BKWindow class]] || [win isKindOfClass:[BKPanel class]]) return; // its delegate knows
    while (win && ![win isKindOfClass:[BKWindow class]]) win = win.sheetParent ?: win.parentWindow;
    BkWindowSlot *slot = win ? bk_slot_get(((BKWindow *)win).bkHandle) : NULL;
    if (slot && slot->canvas && slot->canvas->_hiddenWindow) bk_update_visibility(slot);
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app { (void)app; return YES; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    (void)sender;
    g_terminating = YES;
    return NSTerminateNow;
}
@end

// ----------------------------------------------------------------------------
// Resume: the windows that were open when the app quit (NSWindowRestoration)
// ----------------------------------------------------------------------------

/// AppKit asks for each window while the app launches, before the app has made any, so its answers wait here under the
/// window's autosave name.
typedef void (^BKRestoreAnswer)(NSWindow *, NSError *);
static NSMutableDictionary<NSString *, BKRestoreAnswer> *g_restores;

static NSWindow *bk_window_named(NSString *name) {
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (g_slots[i].in_use && [g_slots[i].window.identifier isEqualToString:name]) return g_slots[i].window;
    }
    return nil;
}

/// Hands the window to AppKit, which puts it back as it was: its place, its Space, full screen, the Dock. Only when it
/// `shown` its first frame, as AppKit orders it front. A window that goes before that is answered for with nil.
static void bk_restore_finish(NSWindow *win, BOOL shown) {
    NSString *name = win.identifier;
    BKRestoreAnswer answer = name ? g_restores[name] : nil;
    if (!answer) return;
    [g_restores removeObjectForKey:name];
    answer(shown ? win : nil, nil);
}

/// The app opens one window by itself. For each of the others it is asked for a new one, as with Cmd+N; that takes the
/// lowest name that is free, so it is the one that was open.
static void bk_restore_ask_for_windows(void) {
    for (NSString *name in g_restores) {
        if (bk_window_named(name) || [name rangeOfString:@"_Win_[0-9]+$" options:NSRegularExpressionSearch].location == NSNotFound) continue;
        BkWindowSlot *slot = bk_app_slot();
        bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_MENU_ACTION, .a = BK_MENU_NEW_WINDOW, .d = (uint32_t)slot->handle});
        [slot->canvas requestDisplayLinkWake:YES];
    }
}

@interface BKWindowRestorer : NSObject <NSWindowRestoration>
@end

@implementation BKWindowRestorer
+ (void)restoreWindowWithIdentifier:(NSUserInterfaceItemIdentifier)identifier state:(NSCoder *)state
                  completionHandler:(void (^)(NSWindow *, NSError *))completionHandler {
    (void)state;
    if (identifier.length == 0 || g_restores[identifier]) {
        completionHandler(nil, nil);
        return;
    }
    if (!g_restores) g_restores = [NSMutableDictionary dictionary];
    g_restores[identifier] = completionHandler;
    static BOOL asked = NO;
    if (asked) return;
    asked = YES;
    // The first turn of the app's loop, so its own window is there
    dispatch_async(dispatch_get_main_queue(), ^{ bk_restore_ask_for_windows(); });
    // AppKit holds back what else it restores until it has every answer.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        for (NSString *name in g_restores.allKeys) {
            NSWindow *win = bk_window_named(name);
            BKRestoreAnswer answer = g_restores[name];
            [g_restores removeObjectForKey:name];
            answer(win, nil);
        }
    });
}
@end

static void bk_terminate_at_exit(void) {
    if (NSThread.isMainThread && !g_terminating) @autoreleasepool { [NSApp terminate:nil]; }
}

/// The app's loop is over. Only `terminate:` saves the windows for the next launch, and it never returns, so it waits until
/// the app's `main` does: the worker may still have something to write. Until then the windows stay.
static void bk_quit_app(void) {
    if (!g_app_initialized || g_quitting || g_terminating) return;
    g_quitting = YES;
    atexit(bk_terminate_at_exit);
}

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
        [NSWindow setAllowsAutomaticWindowTabbing:NO]; // until a window asks for tabs, see bk_window_set_tabbing_mode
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

        // macOS says that the Mac got hot only to those who have asked once how hot it is
        (void)NSProcessInfo.processInfo.thermalState;
        for (NSNotificationName name in @[NSProcessInfoThermalStateDidChangeNotification, NSProcessInfoPowerStateDidChangeNotification,
                                          NSApplicationDidChangeScreenParametersNotification]) {
            [nc addObserver:g_app_delegate selector:@selector(onDisplayRateChanged:) name:name object:nil];
        }
        [nc addObserver:g_app_delegate selector:@selector(onAnyOcclusionChange:) name:NSWindowDidChangeOcclusionStateNotification object:nil];
        [NSWorkspace.sharedWorkspace.notificationCenter addObserver:g_app_delegate selector:@selector(onDisplaysSleep:)
                                                               name:NSWorkspaceScreensDidSleepNotification object:nil];
        [NSWorkspace.sharedWorkspace.notificationCenter addObserver:g_app_delegate selector:@selector(onDisplaysWake:)
                                                               name:NSWorkspaceScreensDidWakeNotification object:nil];

        // Deliver pressure on the main queue so each window can release only artwork it owns.
        static dispatch_source_t pressure;
        pressure = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
            DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, dispatch_get_main_queue());
        if (pressure) {
            dispatch_source_set_event_handler(pressure, ^{ bk_memory_pressure(); });
            dispatch_activate(pressure);
        }

        bk_register_services();
        bk_notify_install_delegate();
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
/// This is what the title bar takes, with the toolbar of a window with panes (`win`, nil before there is one).
static CGFloat bk_settings_chrome_height(NSWindow *win) {
    if (win.toolbar.isVisible) return NSHeight(win.contentView.frame) - NSHeight(win.contentLayoutRect);
    return [NSWindow frameRectForContentRect:NSZeroRect styleMask:NSWindowStyleMaskTitled].size.height;
}

/// The smallest size of a window, with the bars on top that its page goes under. AppKit would add them once more.
static void bk_window_set_min_size(NSWindow *win, CGFloat w, CGFloat h) {
    win.minSize = NSMakeSize(w, h);
    CGFloat added = win.minSize.height - h;
    if (added > 0) win.minSize = NSMakeSize(w, h - added);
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
    slot->dpi_reported = 0.0f;
    slot->is_headless = (style_mode == BK_WIN_HEADLESS);
    slot->test_background_tick = NO;
    slot->test_surfaces = NULL;
    (void)bk_ensure_undo_manager(slot); // before NSWindow asks for it

    if (slot->is_headless) {
        slot->metal = bk_metal_create(nil, YES);
        return slot->handle;
    }
    bk_clipboard_had_window = YES;

    @autoreleasepool {
        BOOL isPanel = (style_mode == BK_WIN_FLOATING_PANEL || style_mode == BK_WIN_OVERLAY_HUD);
        NSWindowStyleMask mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                 NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable |
                                 NSWindowStyleMaskFullSizeContentView;
        if (isPanel) {
            // Non-activating panel: HUDs/utility panels must not activate the app or steal key focus.
            mask = NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel | NSWindowStyleMaskFullSizeContentView;
        } else if (style_mode == BK_WIN_SETTINGS) {
            mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView;
            h_pt += (float)bk_settings_chrome_height(nil);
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
        win.tabbingMode = NSWindowTabbingModeDisallowed; // until the app asks for tabs, see bk_window_set_tabbing_mode
        win.restorable = NO; // until it has a name, see bk_window_set_autosave_name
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
        if (style_mode == BK_WIN_STANDARD && min_w_pt == 640.0f && min_h_pt == 420.0f) {
            // The default of WindowConfig. It would keep a window from half or a quarter of a small display.
            min_w_pt = 480.0f;
            min_h_pt = 360.0f;
        }
        if (min_w_pt > 0 && min_h_pt > 0) bk_window_set_min_size(win, min_w_pt, min_h_pt);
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
            bk_metal_watch_visibility(slot->metal, bk_window_is_hidden, slot->handle);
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
                NSRect from = kw.frame;
                if (@available(macOS 15.0, *)) from = kw.cascadingReferenceFrame; // where it was before macOS tiled it
                NSPoint start = NSMakePoint(NSMinX(from), NSMaxY(from));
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

static void bk_window_follow_tab_bar(NSWindow *win, BOOL on);
static void bk_mac_repeat_timers_cancel_window(uint64_t handle);
static void bk_timers_cancel_for_window(uint64_t handle);

// The closing slot is still reserved and can itself be the first active window.
uint64_t bk_audio_sibling_window(uint64_t handle) {
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (g_slots[i].in_use && g_slots[i].handle != handle) return g_slots[i].handle;
    }
    return 0;
}

/// `UINT64_MAX` is no window but the whole app: `app_host_destroy_all` says so before it closes the windows.
void bk_window_destroy(uint64_t handle) {
    if (handle == UINT64_MAX) {
        bk_quit_app();
        return;
    }
    bk_metal_texture_cancel_window(handle);
    bk_mac_repeat_timers_cancel_window(handle);
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    bk_timers_cancel_for_window(handle);
    if (g_quitting && slot->window) { // it stays for AppKit to save
        slot->live_app_handle = 0;
        [slot->canvas setDisplayLinkPaused:YES];
        return;
    }
    // AppKit leaves a menu open when its window closes, and the app waits in it for a click or Escape.
    if (g_ctxmenu_window == handle) [g_ctxmenu cancelTrackingWithoutAnimation];
    if (slot->canvas) [slot->canvas shutdown];
    if (slot->window) {
        // A window that closes under its sheet stays with it for good.
        for (NSWindow *sheet in [slot->window.sheets copy]) [slot->window endSheet:sheet];
        bk_restore_finish(slot->window, NO);
        if (!g_terminating) [slot->window setFrameAutosaveName:@""]; // the next window may take the name before this one is gone
        bk_window_follow_tab_bar(slot->window, NO);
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
    slot->pending_drops = nil;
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

void bk_window_set_represented_url(uint64_t handle, const uint8_t *path, size_t len) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window) return;
    NSString *file = path && len > 0 ? [[NSString alloc] initWithBytes:path length:len encoding:NSUTF8StringEncoding] : nil;
    slot->window.representedURL = file.length > 0 ? [NSURL fileURLWithPath:file.stringByExpandingTildeInPath] : nil;
}

void bk_window_set_document_edited(uint64_t handle, uint32_t edited) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->window) slot->window.documentEdited = edited != 0u;
}

void bk_window_set_subtitle(uint64_t handle, const uint8_t *text, size_t len) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window) return;
    slot->window.subtitle = (text && len > 0 ? [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding] : nil) ?: @"";
}

/// Gives a Settings window the size of its pane, its top left corner in place. A pane that is taller than the screen scrolls.
void bk_window_settings_resize(uint64_t handle, float width, float height, uint32_t animated) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    NSWindow *win = slot ? slot->window : nil;
    if (!win || slot->style_mode != BK_WIN_SETTINGS || width < 1.0f || height < 1.0f) return;
    NSRect now = win.frame;
    NSRect to = [win frameRectForContentRect:NSMakeRect(0, 0, width, height + bk_settings_chrome_height(win))];
    NSScreen *screen = win.screen ?: NSScreen.mainScreen;
    if (screen) to.size.height = fmin(to.size.height, NSHeight(screen.visibleFrame));
    to.origin = NSMakePoint(NSMinX(now), NSMaxY(now) - NSHeight(to));
    // One that would end below the screen moves up, as when a person makes a window taller
    if (screen && NSMinY(to) < NSMinY(screen.visibleFrame)) to.origin.y = NSMinY(screen.visibleFrame);
    bk_window_set_min_size(win, NSWidth(to), NSHeight(to));
    if (NSEqualRects(NSIntegralRect(now), NSIntegralRect(to))) return;
    if (!animated || !win.isVisible || slot->awaiting_first_present) {
        [win setFrame:to display:NO];
        return;
    }
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *move) {
        move.duration = 0.2;
        move.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [win.animator setFrame:to display:YES];
    }];
}

void bk_window_set_size(uint64_t handle, float w_pt, float h_pt) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    if (slot->style_mode == BK_WIN_SETTINGS) h_pt += (float)bk_settings_chrome_height(slot->window);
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
    BOOL background = bk_background_launch_enabled();
    if (background) [slot->window orderFront:nil];
    else [slot->window makeKeyAndOrderFront:nil];
    if (slot->canvas) {
        [slot->canvas keepKeysOnFocus];
        [slot->canvas requestDisplayLinkWake:YES];
    }
    if (!background) [NSApp activateIgnoringOtherApps:YES];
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
    if (!slot || !slot->window || !slot->canvas || bk_window_is_fullscreen(slot->window)) return;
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
    if (slot->style_mode == BK_WIN_STANDARD) {
        slot->window.identifier = s;
        slot->window.restorationClass = [BKWindowRestorer class];
        slot->window.restorable = YES;
    }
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
    if (bk_window_is_fullscreen(slot->window)) {
        *out_rect = (BkRect){0};
        return;
    }
    NSButton *b0 = [slot->window standardWindowButton:NSWindowCloseButton];
    NSButton *b2 = [slot->window standardWindowButton:NSWindowZoomButton];
    if (b0 && b2) {
        NSRect r0 = [slot->canvas convertRect:b0.bounds fromView:b0];
        NSRect r2 = [slot->canvas convertRect:b2.bounds fromView:b2];
        NSRect u = NSUnionRect(r0, r2);
        *out_rect = (BkRect){ (float)u.origin.x, (float)u.origin.y, (float)u.size.width, (float)u.size.height };
    }
}
