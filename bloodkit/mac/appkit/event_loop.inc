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
    if (wait_ms > 0) return (double)wait_ms / 1000.0;
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        BkWindowSlot *s = &g_slots[i];
        if (s->in_use && !s->is_headless && (!only || s == only) && [s->canvas waitsForRefresh]) return 0.025; // in case the link stops
    }
    return 0.0;
}

static void bk_poll_appkit(BkWindowSlot *only, BOOL queued, uint32_t wait_ms) {
    double wait = bk_poll_wait(only, queued, wait_ms);
    NSDate *until = wait > 0.0 ? [NSDate dateWithTimeIntervalSinceNow:wait] : [NSDate distantPast];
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
        BOOL empty = (slot->ev_head == slot->ev_tail);
        double sec = (empty && wait_ms > 0) ? ((double)wait_ms / 1000.0) : 0.0;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, sec, true);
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
        double sec = (!anyQueued && wait_ms > 0) ? ((double)wait_ms / 1000.0) : 0.0;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, sec, true);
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

void bk_get_system_prefs(uint64_t handle, BkSystemPrefs *out_prefs) {
    if (!out_prefs) return;
    memset(out_prefs, 0, sizeof(*out_prefs));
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

        NSColor *acc = slot->tint ? nil : [[NSColor controlAccentColor] colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
        if (acc) {
            out_prefs->accent_r = (float)acc.redComponent;
            out_prefs->accent_g = (float)acc.greenComponent;
            out_prefs->accent_b = (float)acc.blueComponent;
        }
    }
}
