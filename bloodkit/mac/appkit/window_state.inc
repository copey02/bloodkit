#include "../bloodkit_event_ring.h"

static BkWindowSlot g_slots[BK_MAX_WINDOWS];
static uint64_t g_next_handle = 1;
static BOOL g_app_initialized = NO;

// Global menu bar builder state
#define BK_MAX_MENUS 16
static NSMenu *g_pending_bar = nil;
static NSMenu *g_pending_submenus[BK_MAX_MENUS];
static uint32_t g_pending_menu_count = 0;
static NSMenu *g_pending_windows_menu = nil;
static NSMenu *g_pending_help_menu = nil;
static NSStatusItem *g_status_item = nil;

// Opt-in live redraw callback invoked during macOS NSEventTrackingRunLoopMode (live resize, open menus & split slides).
// Apps override this weak stub with `@export("bk_macos_live_tick")` calling `bloodkit.app_live_tick`.
static BOOL g_warned_stub_live_tick = NO;
__attribute__((weak)) void bk_macos_live_tick(uint64_t app_handle, uint64_t win_handle) {
    (void)app_handle;
    (void)win_handle;
    if (!g_warned_stub_live_tick) {
        g_warned_stub_live_tick = YES;
        fprintf(stderr, "[BloodKit] Warning: live tick handle is set, but @export(\"bk_macos_live_tick\") is not exported (add symbols: [\"bk_macos_live_tick\"] in package.blood and call bloodkit.app_live_tick).\n");
    }
}
static BkWindowSlot *g_live_tick_slot;

static void bk_warn_if_no_live_tick(BkWindowSlot *slot, const char *reason) {
    if (!slot || slot->is_headless || slot->live_app_handle != 0 || slot->warned_no_live_tick) return;
    slot->warned_no_live_tick = YES;
    fprintf(stderr, "[BloodKit] Warning: %s started with no live tick handle set; use bloodkit.app_run + @export(\"bk_macos_live_tick\") so content redraws during live resize, open menus, and split animations.\n",
            reason ? reason : "live tracking");
}

static void bk_invoke_live_tick(BkWindowSlot *slot) {
    if (g_live_tick_slot || !slot || slot->live_app_handle == 0 || slot->is_headless) return;
    if (slot->canvas) [slot->canvas releasePacingHold];
    g_live_tick_slot = slot;
    bk_macos_live_tick(slot->live_app_handle, slot->handle);
    if (slot->canvas) {
        [slot->canvas flushSyncTransaction];
    }
    g_live_tick_slot = NULL;
}

// ----------------------------------------------------------------------------
// Slot Table & Event Queue Helpers
// ----------------------------------------------------------------------------

BkWindowSlot *bk_slot_get(uint64_t handle) {
    if (handle == 0) return NULL;
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (g_slots[i].in_use && g_slots[i].handle == handle) {
            return &g_slots[i];
        }
    }
    return NULL;
}

static BkWindowSlot *bk_slot_alloc(void) {
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (!g_slots[i].in_use) {
            g_slots[i].window = nil;
            g_slots[i].canvas = nil;
            g_slots[i].undo_mgr = nil;
            g_slots[i].tint = nil;
            g_slots[i].metal = NULL;
            g_slots[i].in_use = YES;
            g_slots[i].handle = g_next_handle++;
            bk_ring_init(&g_slots[i]);
            g_slots[i].style_mode = 0;
            g_slots[i].behind_window_mode = 0;
            g_slots[i].width_pt = 0.0f;
            g_slots[i].height_pt = 0.0f;
            g_slots[i].backing_scale = 2.0f;
            g_slots[i].live_app_handle = 0;
            g_slots[i].is_headless = NO;
            g_slots[i].warned_no_live_tick = NO;
            g_slots[i].awaiting_first_present = NO;
            g_slots[i].no_activate = NO;
            g_slots[i].force_sync_present = NO;
            g_slots[i].has_dynamic_glass_motion = NO;
            g_slots[i].static_glass_frames = 0;
            g_slots[i].last_glass_hash = 0;
            return &g_slots[i];
        }
    }
    return NULL;
}

static BkWindowSlot g_no_window; // events for the app while no window is open; handle 0, never `in_use`

/// The slot that gets what is meant for the app and not for one window.
static BkWindowSlot *bk_front_slot(void); // the window the app was used in last, or bk_app_slot()
static BkWindowSlot *bk_app_slot(void) {
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (g_slots[i].in_use && !g_slots[i].is_headless) return &g_slots[i];
    }
    if (!g_no_window.ev_ring) bk_ring_init(&g_no_window);
    return &g_no_window;
}

/// YES while the app is blocked waiting for an event. AppKit runs display links, toolbar actions and accessibility inside
/// that wait without ending it, so whatever they queue would sit there until the timeout: a 16 ms wait is two 120 Hz frames.
static BOOL g_poll_waiting = NO;
static int g_poll_depth = 0;
static BkWindowSlot *g_poll_window; // NULL while taking events for the whole app

static void bk_poll_post_end(void) {
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0
                                    windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:YES];
}

/// Ends the wait for an event without asking for a frame: the player bar's own ticks and drags need none.
static void bk_wake_main_loop(void) {
    if (g_app_initialized && NSApp) {
        [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0
                                        windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:NO];
    }
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

static void bk_poll_end_wait(void) {
    if (!g_poll_waiting || !NSThread.isMainThread) return;
    g_poll_waiting = NO;
    bk_poll_post_end();
}

/// YES inside a loop of AppKit's own: an open menu, a control being dragged, a modal panel. The app's loop stands still
/// until it ends, so frames have to come from the display link.
static BOOL bk_in_nested_loop(void) {
    NSRunLoopMode mode = NSRunLoop.mainRunLoop.currentMode;
    return mode && ![mode isEqualToString:NSDefaultRunLoopMode];
}

static BOOL bk_slot_has_ready_events(BkWindowSlot *s) {
    if (!s || s->ev_head == s->ev_tail) return NO;
    if (s->canvas && [s->canvas isPacingHeld]) return NO;
    return YES;
}

static BOOL bk_any_queued(void) {
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (g_slots[i].in_use && g_slots[i].ev_head != g_slots[i].ev_tail) return YES;
    }
    return NO;
}

static BOOL bk_any_ready(void) {
    if (g_no_window.ev_head != g_no_window.ev_tail) return YES;
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (g_slots[i].in_use && bk_slot_has_ready_events(&g_slots[i])) return YES;
    }
    return NO;
}

static BOOL bk_event_is_urgent(uint32_t kind) {
    return kind == BK_EV_CLOSE_REQUESTED ||
           kind == BK_EV_RESIZE ||
           kind == BK_EV_DPI_CHANGED ||
           kind == BK_EV_REOPEN ||
           kind == BK_EV_LIFECYCLE ||
           kind == BK_EV_FOCUS_CHANGED ||
           kind == BK_EV_APPEARANCE_CHANGED;
}

/// The main run loop is about to sleep. Whatever is queued by now has been seen by nobody.
static void bk_main_loop_sleeps(CFRunLoopObserverRef obs, CFRunLoopActivity act, void *info) {
    (void)obs; (void)act; (void)info;
    if (!bk_in_nested_loop()) {
        // A menu that opened inside our wait took the event that should have ended it.
        if (g_poll_depth > 0 && (g_poll_window ? bk_slot_has_ready_events(g_poll_window) : bk_any_ready())) bk_poll_post_end();
        return;
    }
    if (!bk_any_queued()) return;
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (g_slots[i].in_use && !g_slots[i].is_headless) [g_slots[i].canvas drawQueuedInNestedLoop];
    }
}

static void bk_watch_main_loop(void) {
    CFRunLoopObserverRef obs = CFRunLoopObserverCreate(NULL, kCFRunLoopBeforeWaiting, true, 0, bk_main_loop_sleeps, NULL);
    CFRunLoopAddObserver(CFRunLoopGetMain(), obs, kCFRunLoopCommonModes);
    CFRelease(obs);
}

/// Runs AppKit until an event ends the wait or `until` passes. While AppKit steps an animation only events meant for the app
/// end it: each step draws our content itself, and a frame drawn between two steps shows it one step ahead of AppKit's views.
static void bk_run_events(NSDate *until, BkWindowSlot *only, BOOL waitingForRefresh) {
    for (;;) {
        NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES];
        while (ev) {
            g_poll_waiting = NO;
            [NSApp sendEvent:ev];
            ev = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate distantPast] inMode:NSDefaultRunLoopMode dequeue:YES];
        }
        if (!only && g_no_window.ev_head != g_no_window.ev_tail) return;
        BOOL stepping = NO;
        BOOL pacingHeld = NO;
        for (int i = 0; i < BK_MAX_WINDOWS; i++) {
            BkWindowSlot *s = &g_slots[i];
            if (!s->in_use || (only && s != only)) continue;
            if (bk_slot_has_ready_events(s)) return;
            if (s->canvas && s->canvas.isStepping) stepping = YES;
            // An unrelated AppKit event needn't end a wait for the display link.
            if ([s->canvas isPacingHeld] || (waitingForRefresh && [s->canvas waitsForRefresh])) pacingHeld = YES;
        }
        if (stepping) {
            until = [NSDate dateWithTimeIntervalSinceNow:0.008];
            g_poll_waiting = YES;
            continue;
        }
        if (pacingHeld && [until timeIntervalSinceNow] > 0.0) {
            g_poll_waiting = YES;
            continue;
        }
        return;
    }
}

void bk_slot_push_event(BkWindowSlot *slot, BkEvent ev) {
    if (!slot) return;
    BOOL held = NO;
    if (slot->canvas && !slot->is_headless) {
        if (ev.kind == BK_EV_FRAME_TICK) {
            // Frame tick (from display link, drawStep, or unpaced wake) delivers ready work immediately.
        } else if (bk_event_is_urgent(ev.kind)) {
            [slot->canvas releasePacingHold];
        } else {
            double now = CACurrentMediaTime();
            if ([slot->canvas shouldPaceInputAt:now]) {
                [slot->canvas armPacingHoldAt:now];
                held = YES;
            } else if ([slot->canvas isPacingHeld]) {
                [slot->canvas releasePacingHold];
            }
        }
    }
    if (!held) bk_poll_end_wait();
    bk_ring_push(slot, ev);
}

static uint32_t bk_mods_from_flags(NSEventModifierFlags f) {
    uint32_t m = 0;
    if (f & NSEventModifierFlagShift)   m |= BK_MOD_SHIFT;
    if (f & NSEventModifierFlagControl) m |= BK_MOD_CTRL;
    if (f & NSEventModifierFlagOption)  m |= BK_MOD_ALT;
    if (f & NSEventModifierFlagCommand) m |= BK_MOD_CMD;
    return m;
}

// ----------------------------------------------------------------------------
// What a window goes on with after Quit (`ui_kept.blood`)
// ----------------------------------------------------------------------------

// Blood stores the state in the app's defaults. Whether a launch may use it is AppKit's word: only a window that AppKit brings
// back goes on where it was, so not if the person closes windows when quitting. Its saved state names the run it is from, and
// only Quit writes that name down. Force Quit and a crash don't, so after them the app starts fresh.
#define BK_KEPT_MODE @"bk.kept.mode" // KEPT_MODE in ui_kept.blood; only for this process, in the registration domain
#define BK_KEPT_RUN @"bk.kept.run"   // in the window's coder
#define BK_KEPT_QUIT @"bk.kept.quit" // the run that ended with Quit

static NSString *bk_kept_run(void) {
    static NSString *run;
    if (!run) run = NSUUID.UUID.UUIDString;
    return run;
}

/// The run that ended with Quit, if that was the last one. Read once: this run hasn't ended.
static NSString *bk_kept_last_quit(void) {
    static NSString *last;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        last = [NSUserDefaults.standardUserDefaults stringForKey:BK_KEPT_QUIT] ?: @"";
        [NSUserDefaults.standardUserDefaults removeObjectForKey:BK_KEPT_QUIT];
    });
    return last;
}

static void bk_kept_set_mode(NSString *mode) {
    [NSUserDefaults.standardUserDefaults registerDefaults:@{BK_KEPT_MODE: mode}];
}

/// Takes the place of `BKWindowRestorer`, which answers AppKit. AppKit asks in the first poll of the app's loop as a rule: the
/// window is there and has not drawn. Blood offers its state until then (`kept_take_offer`).
@interface BKKeptRestorer : NSObject <NSWindowRestoration>
@end

@implementation BKKeptRestorer
+ (void)restoreWindowWithIdentifier:(NSUserInterfaceItemIdentifier)identifier state:(NSCoder *)state
                  completionHandler:(void (^)(NSWindow *, NSError *))completionHandler {
    NSString *run = [state decodeObjectOfClass:NSString.class forKey:BK_KEPT_RUN];
    if (run && [run isEqualToString:bk_kept_last_quit()]) {
        bk_kept_set_mode(@"2");
        for (int i = 0; i < BK_MAX_WINDOWS; i++) if (g_slots[i].in_use) [g_slots[i].canvas requestDisplayLinkWake:YES];
    }
    Class<NSWindowRestoration> restorer = NSClassFromString(@"BKWindowRestorer");
    [restorer restoreWindowWithIdentifier:identifier state:state completionHandler:completionHandler];
}
@end

@implementation BKWindow (Kept)
/// A window with a name, which AppKit saves.
- (void)setRestorationClass:(Class<NSWindowRestoration>)restorationClass {
    [super setRestorationClass:restorationClass ? BKKeptRestorer.class : Nil];
    if (!restorationClass) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        if (![defaults stringForKey:BK_KEPT_MODE]) bk_kept_set_mode(@"1");
        (void)bk_kept_last_quit();
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil
                                                    usingBlock:^(NSNotification *note) {
            (void)note;
            [NSUserDefaults.standardUserDefaults setObject:bk_kept_run() forKey:BK_KEPT_QUIT];
            [NSUserDefaults.standardUserDefaults synchronize];
        }];
    });
    [self invalidateRestorableState];
}

- (void)encodeRestorableStateWithCoder:(NSCoder *)coder {
    [super encodeRestorableStateWithCoder:coder];
    [coder encodeObject:bk_kept_run() forKey:BK_KEPT_RUN];
}
@end
