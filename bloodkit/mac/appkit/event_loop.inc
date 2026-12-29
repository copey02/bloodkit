static double g_last_update_windows_time = 0.0;
/// Session-relative clock: origin `g_session_t0` is anchored once at host startup
/// (see window_views.inc) so BloodKit times start at 0.0 and avoid the ~0.5 s f32 ULP cliff.
static double bk_session_now(void) {
    if (g_session_t0 <= 0.0) g_session_t0 = CACurrentMediaTime();
    return CACurrentMediaTime() - g_session_t0;
}

__attribute__((constructor)) static void bk_session_clock_ctor(void) {
    if (g_session_t0 <= 0.0) g_session_t0 = CACurrentMediaTime();
}

static void bk_maybe_update_windows(void) {
    double now = CACurrentMediaTime();
    if (now - g_last_update_windows_time >= 0.1) {
        g_last_update_windows_time = now;
        [NSApp updateWindows];
    }
}

static uint32_t bk_slot_take_events(BkWindowSlot *slot, BkEvent *out, size_t max) {
    uint32_t n = bk_ring_poll(slot, out, max);
    if (n > 0) [slot->canvas frameBegins];
    return n;
}

static double bk_poll_wait(BkWindowSlot *only, BOOL queued, uint32_t wait_ms) {
    if (queued) return 0.0;
    BOOL windows = NO, seen = NO, held = NO, waits = NO, blood = YES;
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        BkWindowSlot *s = &g_slots[i];
        if (!s->in_use || s->is_headless || (only && s != only)) continue;
        windows = YES;
        if (!s->live_app_handle) blood = NO;
        if (!s->live_app_handle || ![s->canvas nobodySees]) seen = YES;
        if (s->canvas.isPacingHeld) held = YES;
        if ([s->canvas waitsForRefresh]) waits = YES;
    }
    // Something moves, but in no window that shows. No refresh holds the app back there, and it would draw as fast as it can.
    if (wait_ms <= 16 && windows && !seen) return 0.25;
    if (wait_ms == UINT32_MAX) return held || waits ? 2.0 : INFINITY;
    // The declarative loop asks for two seconds when nothing is due, and does nothing when they are over: whatever happens
    // wakes it with an event. Half a turn a second of that, and what AppKit does after each, is all that an app at rest costs.
    if (wait_ms == 2000 && !only && blood && windows && !held && !waits) return 60.0;
    if (wait_ms > 0) return (double)wait_ms / 1000.0;
    return waits ? 0.025 : 0.0; // in case the link stops
}

static void bk_poll_appkit(BkWindowSlot *only, BOOL queued, uint32_t wait_ms) {
    double wait = bk_poll_wait(only, queued, wait_ms);
    NSDate *until = isinf(wait) ? NSDate.distantFuture : wait > 0.0 ? [NSDate dateWithTimeIntervalSinceNow:wait] : NSDate.distantPast;
    BkWindowSlot *previous = g_poll_window;
    BOOL wasWaiting = g_poll_waiting;
    g_poll_window = only;
    g_poll_waiting = wait > 0.0;
    g_poll_depth++;
    bk_run_events(until, only, wait_ms == 0 && wait > 0.0);
    g_poll_depth--;
    g_poll_waiting = wasWaiting;
    g_poll_window = previous;
    bk_maybe_update_windows();
}

static void bk_session_anchor_if_needed(void) {
    if (g_session_t0 <= 0.0) g_session_t0 = CACurrentMediaTime();
}

/// Without AppKit's loop: at most a frame for an app that would wait until something happens, as nothing may.
static void bk_poll_run_loop(BOOL queued, uint32_t wait_ms) {
    if (wait_ms == UINT32_MAX) wait_ms = 16;
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, queued ? 0.0 : (double)wait_ms / 1000.0, true);
}

/// `wait_ms` is how long to wait for the first event: 0 not at all, `UINT32_MAX` for as long as it takes.
uint32_t bk_poll_events(uint64_t handle, BkEvent *out_events, size_t max_events, uint32_t wait_ms) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !out_events || max_events == 0) return 0;
    // Set by the loops that Blood runs. A host that polls from C brings its own pool.
    if (slot->live_app_handle != 0) bk_begin_turn();

    if (!slot->is_headless && !g_live_tick_slot) {
        @autoreleasepool {
            bk_poll_appkit(slot, bk_slot_has_ready_events(slot), wait_ms);
        }
    } else if (slot->is_headless) {
        bk_poll_run_loop(slot->ev_head != slot->ev_tail, wait_ms);
    }

    if (g_live_tick_slot != slot && [slot->canvas isPacingHeld]) return 0;
    return bk_slot_take_events(slot, out_events, max_events);
}

uint32_t bk_app_poll_events(BkEvent *out_events, size_t max_events, uint32_t wait_ms) {
    if (!out_events || max_events == 0) return 0;

    bk_begin_turn();
    BOOL anyQueued = bk_any_ready();

    if (g_app_initialized && !g_live_tick_slot) { // with no window open too, for the menus and the Dock
        @autoreleasepool {
            bk_poll_appkit(NULL, anyQueued, wait_ms);
        }
    } else if (!g_app_initialized) {
        bk_poll_run_loop(anyQueued, wait_ms);
    }

    return bk_app_drain_events(out_events, max_events);
}

uint32_t bk_app_drain_events(BkEvent *out_events, size_t max_events) {
    if (!out_events || !max_events) return 0;
    uint32_t n = 0;
    for (int i = -1; i < BK_MAX_WINDOWS && n < max_events; i++) {
        BkWindowSlot *slot = i < 0 ? &g_no_window : &g_slots[i];
        if (i >= 0 && !slot->in_use) continue;
        if (i >= 0 && g_live_tick_slot != slot && [slot->canvas isPacingHeld]) continue;
        n += bk_slot_take_events(slot, out_events + n, max_events - n);
    }
    return n;
}

uint32_t bk_event_text_copy(uint64_t handle, uint32_t off, uint32_t len, uint8_t *out_buf, size_t cap) {
    BkWindowSlot *slot = handle ? bk_slot_get(handle) : &g_no_window;
    return bk_ring_copy_text(slot, off, len, out_buf, cap);
}

void bk_request_frame(uint64_t handle, uint32_t immediate_wake) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) [slot->canvas requestDisplayLinkWake:(immediate_wake != 0)];
}

void bk_set_idle_paused(uint64_t handle, uint32_t paused) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) [slot->canvas setDisplayLinkPaused:(paused != 0)];
}

uint32_t bk_r2_session_clock_ready(void) {
    bk_session_anchor_if_needed();
    return g_session_t0 > 0.0 ? 1u : 0u;
}

double bk_time_seconds(void) {
    return bk_session_now();
}

/// The accent color picked in System Settings, or nil while that is Multicolor, which leaves it to the app. macOS keeps no
/// number for Multicolor. Graphite is the only one without a hue, unless the app brings such a color itself.
static NSColor *bk_user_accent(void) {
    NSColor *accent = [NSColor.controlAccentColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (!accent) return nil;
    id picked = [NSUserDefaults.standardUserDefaults objectForKey:@"AppleAccentColor"];
    BOOL own = [picked respondsToSelector:@selector(integerValue)] && [picked integerValue] >= -1 && [picked integerValue] <= 6;
    BOOL graphite = accent.saturationComponent < 0.15 && ![NSBundle.mainBundle objectForInfoDictionaryKey:@"NSAccentColorName"];
    return own || graphite ? accent : nil;
}

/// The app's tint where the user leaves the color to the app.
static NSColor *bk_effective_tint(BkWindowSlot *slot) {
    return slot && slot->tint && !bk_user_accent() ? slot->tint : nil;
}

void bk_get_system_prefs(uint64_t handle, BkSystemPrefs *out_prefs) {
    if (!out_prefs) return;
    memset(out_prefs, 0, sizeof(*out_prefs));
    out_prefs->layout_rtl = NSApp.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft;
    out_prefs->is_dark = 1;
    out_prefs->is_active = 1;
    out_prefs->accent_r = 0.204f;
    out_prefs->accent_g = 0.471f;
    out_prefs->accent_b = 0.965f;
    out_prefs->backing_scale = 2.0f;

    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    if (slot->tint) {
        out_prefs->accent_r = (float)slot->tint.redComponent;
        out_prefs->accent_g = (float)slot->tint.greenComponent;
        out_prefs->accent_b = (float)slot->tint.blueComponent;
    }
    if (slot->is_headless) return;

    @autoreleasepool {
        NSAppearance *app = slot->window ? slot->window.effectiveAppearance : NSApp.effectiveAppearance;
        NSAppearanceName best = [app bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
        out_prefs->is_dark = [best isEqualToString:NSAppearanceNameDarkAqua] ? 1u : 0u;
        NSWorkspace *ws = [NSWorkspace sharedWorkspace];
        out_prefs->reduce_transparency = ws.accessibilityDisplayShouldReduceTransparency ? 1u : 0u;
        out_prefs->increase_contrast   = ws.accessibilityDisplayShouldIncreaseContrast ? 1u : 0u;
        out_prefs->reduce_motion       = ws.accessibilityDisplayShouldReduceMotion ? 1u : 0u;
        bk_reduce_motion_set_system(out_prefs->reduce_motion);
        out_prefs->diff_without_color  = ws.accessibilityDisplayShouldDifferentiateWithoutColor ? 1u : 0u;
        out_prefs->is_active           = (slot->window && slot->window.isKeyWindow) ? 1u : 0u;
        out_prefs->backing_scale       = slot->backing_scale;

        NSColor *acc = bk_effective_tint(slot) ? nil : [NSColor.controlAccentColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        if (acc) {
            out_prefs->accent_r = (float)acc.redComponent;
            out_prefs->accent_g = (float)acc.greenComponent;
            out_prefs->accent_b = (float)acc.blueComponent;
        }
    }
}
