
// ----------------------------------------------------------------------------
// Complete bk_* C ABI Implementation for iOS / iPadOS
// ----------------------------------------------------------------------------

void bk_app_init(void) {
    // UIApplicationMain owns initialization on iOS.
}

uint64_t bk_window_create(const uint8_t *title, size_t title_len,
                          float w_pt, float h_pt,
                          float min_w_pt, float min_h_pt,
                          uint32_t style_mode, uint32_t flags) {
    (void)title; (void)title_len; (void)min_w_pt; (void)min_h_pt; (void)flags;
    if (style_mode == BK_WIN_HEADLESS) {
        BkWindowSlot *slot = bk_slot_alloc();
        if (!slot) return 0;
        slot->style_mode = BK_WIN_HEADLESS;
        slot->is_headless = YES;
        slot->width_pt = w_pt > 1.0f ? w_pt : 393.0f;
        slot->height_pt = h_pt > 1.0f ? h_pt : 852.0f;
        slot->backing_scale = 3.0f;
        slot->metal = bk_metal_create(nil, YES);
        return slot->handle;
    }
    return g_primary_handle;
}

static void bk_ios_timers_cancel_for_window(uint64_t handle);

void bk_window_destroy(uint64_t handle) {
    bk_metal_texture_cancel_window(handle);
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    bk_ios_timers_cancel_for_window(handle);
    bk_async_purge_window(handle);
    if (slot->canvas) {
        [slot->canvas shutdown];
    }
    if (slot->metal) {
        bk_metal_destroy(slot->metal);
        slot->metal = NULL;
    }
    slot->canvas = nil;
    slot->window = nil;
    slot->undo_mgr = nil;
    bk_audio_window_destroyed(handle);
    bk_ring_release(slot);
    slot->in_use = NO;
    if (g_primary_handle == handle) {
        g_primary_handle = 0;
        for (int i = 0; i < BK_MAX_WINDOWS; i++) {
            if (g_slots[i].in_use && !g_slots[i].is_headless) {
                g_primary_handle = g_slots[i].handle;
                break;
            }
        }
    }
}

uint32_t bk_window_in_background_tick(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return slot && slot->background_tick_active ? 1u : 0u;
}

void bk_window_set_title(uint64_t handle, const uint8_t *title, size_t title_len) {
    (void)handle; (void)title; (void)title_len;
}

void bk_window_set_size(uint64_t handle, float w_pt, float h_pt) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->is_headless) return;
    slot->width_pt = w_pt;
    slot->height_pt = h_pt;
}

void bk_window_set_visible(uint64_t handle, uint32_t visible) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) slot->canvas.hidden = (visible == 0);
}

void bk_window_focus(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->window) {
        [slot->window makeKeyAndVisible];
    }
}

uint32_t bk_ios_request_new_scene(const uint8_t *act_type, size_t act_len, const uint8_t *info, size_t info_len) {
    UIApplication *app = [UIApplication sharedApplication];
    if (!app.supportsMultipleScenes) return 0u;
    @autoreleasepool {
        NSString *atype = (act_type && act_len > 0)
            ? [[NSString alloc] initWithBytes:act_type length:act_len encoding:NSUTF8StringEncoding]
            : @"dev.bloodkit.scene.new";
        NSUserActivity *ua = [[NSUserActivity alloc] initWithActivityType:(atype ?: @"dev.bloodkit.scene.new")];
        if (info && info_len > 0) {
            NSString *istr = [[NSString alloc] initWithBytes:info length:info_len encoding:NSUTF8StringEncoding];
            if (istr) ua.userInfo = @{ @"info": istr };
        }
        UISceneSessionActivationRequest *req = [UISceneSessionActivationRequest requestWithRole:UIWindowSceneSessionRoleApplication];
        req.userActivity = ua;
        [app activateSceneSessionForRequest:req errorHandler:^(NSError *err) { (void)err; }];
        return 1u;
    }
}

void bk_window_set_behind_window_mode(uint64_t handle, uint32_t mode) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    slot->behind_window_mode = mode;
    if (slot->canvas) [slot->canvas setBehindWindowMode:mode];
}

void bk_window_set_appearance(uint64_t handle, uint32_t mode) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    slot->pending_appearance = mode;
    UIWindow *win = slot->window ? slot->window : (slot->canvas ? slot->canvas.window : nil);
    if (!win) return;
    if (mode == 1) win.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    else if (mode == 2) win.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
    else win.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
}

void bk_window_start_drag(uint64_t handle) { (void)handle; }
void bk_window_titlebar_double_click(uint64_t handle) { (void)handle; }
void bk_window_toggle_fullscreen(uint64_t handle) { (void)handle; }
void bk_window_set_autosave_name(uint64_t handle, const uint8_t *name, size_t name_len) {
    (void)handle; (void)name; (void)name_len;
}

void bk_window_get_size(uint64_t handle, float *out_w, float *out_h, float *out_scale) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) {
        if (out_w) *out_w = 0.0f;
        if (out_h) *out_h = 0.0f;
        if (out_scale) *out_scale = 3.0f;
        return;
    }
    if (out_w) *out_w = slot->width_pt;
    if (out_h) *out_h = slot->height_pt;
    if (out_scale) *out_scale = slot->backing_scale > 0.5f ? slot->backing_scale : 3.0f;
}

void bk_window_stoplight_bounds(uint64_t handle, BkRect *out_rect) {
    (void)handle;
    if (!out_rect) return;
    out_rect->x = 0.0f; out_rect->y = 0.0f; out_rect->w = 0.0f; out_rect->h = 0.0f;
}

uint32_t bk_poll_events(uint64_t handle, BkEvent *out_events, size_t max_events, uint32_t wait_ms) {
    (void)wait_ms; // UIKit owns the main run loop; never block it
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !out_events || max_events == 0) return 0;
    return bk_ring_poll(slot, out_events, max_events);
}

uint32_t bk_app_poll_events(BkEvent *out_events, size_t max_events, uint32_t wait_ms) {
    (void)wait_ms;
    return bk_app_drain_events(out_events, max_events);
}

uint32_t bk_app_drain_events(BkEvent *out_events, size_t max_events) {
    if (!out_events || max_events == 0) return 0;
    uint32_t count = 0;
    for (int i = 0; i < BK_MAX_WINDOWS && count < max_events; i++) {
        if (!g_slots[i].in_use) continue;
        count += bk_ring_poll(&g_slots[i], out_events + count, max_events - count);
    }
    return count;
}

uint32_t bk_event_text_copy(uint64_t handle, uint32_t off, uint32_t len, uint8_t *out_buf, size_t cap) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return bk_ring_copy_text(slot, off, len, out_buf, cap);
}

void bk_request_frame(uint64_t handle, uint32_t immediate_wake) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [slot->canvas requestDisplayLinkWake:(immediate_wake != 0)];
    }
}

void bk_set_idle_paused(uint64_t handle, uint32_t paused) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [slot->canvas setDisplayLinkPaused:(paused != 0)];
    }
}

double bk_time_seconds(void) {
    return bk_ios_session_now();
}

void bk_get_system_prefs(uint64_t handle, BkSystemPrefs *out_prefs) {
    if (!out_prefs) return;
    memset(out_prefs, 0, sizeof(BkSystemPrefs));
    BkWindowSlot *slot = bk_slot_get(handle);
    UITraitCollection *tc = slot && slot->canvas ? slot->canvas.bkSystemTraits : [UITraitCollection currentTraitCollection];
    if (slot && slot->canvas && !slot->canvas.window && slot->window) tc = slot->window.traitCollection; // under a full-screen cover
    out_prefs->layout_rtl = tc.layoutDirection == UITraitEnvironmentLayoutDirectionRightToLeft;
    out_prefs->is_dark = (tc.userInterfaceStyle == UIUserInterfaceStyleDark) ? 1u : 0u;
    out_prefs->reduce_transparency = UIAccessibilityIsReduceTransparencyEnabled() ? 1u : 0u;
    out_prefs->increase_contrast = (tc.accessibilityContrast == UIAccessibilityContrastHigh || UIAccessibilityDarkerSystemColorsEnabled()) ? 1u : 0u;
    out_prefs->reduce_motion = UIAccessibilityIsReduceMotionEnabled() ? 1u : 0u;
    bk_reduce_motion_set_system(out_prefs->reduce_motion);
    out_prefs->diff_without_color = UIAccessibilityShouldDifferentiateWithoutColor() ? 1u : 0u;
    out_prefs->is_active = ([UIApplication sharedApplication].applicationState != UIApplicationStateBackground) ? 1u : 0u;

    UIColor *tint = slot ? slot->tint : nil;
    if (!tint) {
        NSString *accent = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSAccentColorName"];
        tint = (accent.length > 0 ? [UIColor colorNamed:accent] : nil) ?: [UIColor systemBlueColor];
    }
    CGFloat r = 0.0, g = 0.478, b = 1.0, a = 1.0;
    UIColor *resolved = [tint resolvedColorWithTraitCollection:tc];
    [resolved getRed:&r green:&g blue:&b alpha:&a];
    out_prefs->accent_r = (float)r;
    out_prefs->accent_g = (float)g;
    out_prefs->accent_b = (float)b;
    out_prefs->backing_scale = (tc.displayScale > 0.5) ? (float)tc.displayScale : 3.0f;
}

uint32_t bk_present_frame(uint64_t handle,
                          const BkFrameHeader *hdr,
                          const BkUIInstance *ui, size_t ui_count,
                          const BkCardInstance *cards, size_t card_count,
                          const BkGlyphInstance *glyphs, size_t glyph_count,
                          const BkCutoutUniforms *cutouts, size_t cutout_count,
                          const BkGlassRegion *glass_regions, size_t glass_region_count) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal || !hdr) return 0;
    BKIOSCanvasView *cv = slot->canvas ? [slot->canvas activeSurfaceCanvas] : nil;
    if (g_in_background_tick) {
        cv.bkNeedsDraw = YES;
        return 1;
    }
    if (cv && glass_region_count > 0 && glass_regions) {
        [cv syncGlassRegions:glass_regions count:glass_region_count];
    } else if (cv) {
        [cv syncGlassRegions:NULL count:0];
    }
    BOOL syncTx = ((hdr->flags & BK_FRAME_SYNC_TX) != 0) || slot->force_sync_present;
    if (cv) {
        // The tiles go away with this transaction, so the page they covered has to arrive with it.
        if (cv.bkTiledBgOnly) syncTx = YES;
        [cv setTiledBgOnly:NO scrollId:0u color:nil];
        // Guarantee CAMetalLayer frame, contentsScale & drawableSize match hdr's exact viewport/scale
        // BEFORE [layer nextDrawable], preventing any 1x-drawable / 3x-shader oversized launch frame.
        if (hdr->width_pt >= 1.0f && hdr->height_pt >= 1.0f) {
            float wantScale = (hdr->backing_scale >= 1.0f)
                ? hdr->backing_scale
                : (slot->backing_scale >= 1.0f ? slot->backing_scale : 2.0f);
            CGSize wantPx = CGSizeMake(fmax(1.0, round((double)hdr->width_pt * (double)wantScale)),
                                       fmax(1.0, round((double)hdr->height_pt * (double)wantScale)));
            CGRect layerFrame = [cv liveBounds];
            BOOL frameDiff = !CGRectEqualToRect(cv.metalLayer.frame, layerFrame);
            BOOL orderDiff = (cv.layer.sublayers.firstObject != cv.metalLayer);
            BOOL sizeDiff = (fabs(cv.metalLayer.contentsScale - (CGFloat)wantScale) > 0.01 ||
                             fabs(cv.metalLayer.drawableSize.width - wantPx.width) > 0.5 ||
                             fabs(cv.metalLayer.drawableSize.height - wantPx.height) > 0.5);
            if (frameDiff || orderDiff || sizeDiff) {
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                if (frameDiff) cv.metalLayer.frame = layerFrame;
                if (orderDiff) [cv.layer insertSublayer:cv.metalLayer atIndex:0];
                if (sizeDiff) bk_metal_update_layer_size(slot->metal, cv.metalLayer, hdr->width_pt, hdr->height_pt, wantScale, NO);
                [CATransaction commit];
            }
        }
        [cv adoptPageStyle:(hdr->is_light_mode > 0.5f)];
        if ([cv needsSceneSnapshotCache]) {
            [cv cacheSceneForSnapshot:hdr ui:ui uiCount:ui_count
                                cards:cards cardCount:card_count
                               glyphs:glyphs glyphCount:glyph_count
                              cutouts:cutouts cutoutCount:cutout_count];
        }
        if (ui_count > 0 && ui) [cv showPageColorOf:&ui[0] frame:hdr];
        cv.bkNeedsDraw = NO;
        cv.bkHasPresentedFrame = YES;
        uint32_t ok = bk_metal_present_layer(slot->metal, cv.metalLayer, syncTx, hdr,
                                             ui, ui_count, cards, card_count, glyphs, glyph_count, cutouts, cutout_count);
        [cv notePresent:ok != 0];
        return ok;
    }
    return bk_metal_present(slot->metal, syncTx, hdr, ui, ui_count, cards, card_count, glyphs, glyph_count, cutouts, cutout_count);
}

uint32_t bk_render_offscreen_png(uint64_t handle,
                                 const BkFrameHeader *hdr,
                                 const BkUIInstance *ui, size_t ui_count,
                                 const BkCardInstance *cards, size_t card_count,
                                 const BkGlyphInstance *glyphs, size_t glyph_count,
                                 const BkCutoutUniforms *cutouts, size_t cutout_count,
                                 const uint8_t *png_path, size_t png_path_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal || !hdr || !png_path || png_path_len == 0) return 0;
    char *path = (char *)malloc(png_path_len + 1);
    if (!path) return 0;
    memcpy(path, png_path, png_path_len);
    path[png_path_len] = '\0';
    uint32_t ok = bk_metal_render_png(slot->metal, hdr, ui, ui_count, cards, card_count, glyphs, glyph_count, cutouts, cutout_count, path);
    free(path);
    return ok;
}

uint32_t bk_render_offscreen_bench(uint64_t handle,
                                   const BkFrameHeader *hdr,
                                   const BkUIInstance *ui, size_t ui_count,
                                   const BkCardInstance *cards, size_t card_count,
                                   const BkGlyphInstance *glyphs, size_t glyph_count,
                                   const BkCutoutUniforms *cutouts, size_t cutout_count) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal || !hdr) return 0;
    return bk_metal_render_bench(slot->metal, hdr, ui, ui_count, cards, card_count, glyphs, glyph_count, cutouts, cutout_count);
}

void bk_get_metrics(uint64_t handle, BkFrameMetrics *out_metrics) {
    if (!out_metrics) return;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) {
        memset(out_metrics, 0, sizeof(BkFrameMetrics));
        return;
    }
    uint32_t idle = (slot->canvas && [slot->canvas isDisplayLinkPaused]) ? 1u : 0u;
    uint32_t ax = slot->canvas ? [slot->canvas axBuildCount] : 0u;
    bk_metal_get_metrics(slot->metal, idle, ax, out_metrics);
}

uint32_t bk_get_device_name(uint64_t handle, uint8_t *out_buf, size_t cap) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) return 0;
    return bk_metal_device_name(slot->metal, out_buf, cap);
}

void bk_atlas_begin_frame(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->metal) bk_metal_atlas_begin_frame(slot->metal);
}

void bk_atlas_set_scale(uint64_t handle, float scale) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->metal) bk_metal_atlas_set_scale(slot->metal, scale);
}

void bk_text_measure(uint64_t handle,
                     const uint8_t *text, size_t text_len,
                     float font_size_pt, uint32_t weight, uint32_t mono,
                     float *out_w_pt, float *out_h_pt) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) {
        if (out_w_pt) *out_w_pt = 0.0f;
        if (out_h_pt) *out_h_pt = font_size_pt;
        return;
    }
    bk_metal_text_measure(slot->metal, text, text_len, font_size_pt, weight, mono, out_w_pt, out_h_pt);
}

uint32_t bk_text_shape_line(uint64_t handle,
                            const uint8_t *text, size_t text_len,
                            float x_pt, float y_pt,
                            float font_size_pt, uint32_t weight, uint32_t mono,
                            float r, float g, float b, float a,
                            uint32_t vibrancy_mode,
                            float clip_x, float clip_y, float clip_w, float clip_h,
                            BkGlyphInstance *out_glyphs, size_t max_glyphs,
                            float *out_w_pt, float *out_h_pt) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) return 0;
    return bk_metal_text_shape_line(slot->metal, text, text_len, x_pt, y_pt, font_size_pt, weight, mono,
                                    r, g, b, a, vibrancy_mode, clip_x, clip_y, clip_w, clip_h,
                                    out_glyphs, max_glyphs, out_w_pt, out_h_pt);
}

uint32_t bk_symbol_emit(uint64_t handle,
                        const uint8_t *sym_name, size_t sym_len,
                        float x_pt, float y_pt, float size_pt, uint32_t weight,
                        float r, float g, float b, float a,
                        uint32_t vibrancy_mode,
                        float clip_x, float clip_y, float clip_w, float clip_h,
                        BkGlyphInstance *out_glyph) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) return 0;
    return bk_metal_symbol_emit(slot->metal, sym_name, sym_len, x_pt, y_pt, size_pt, weight,
                                r, g, b, a, vibrancy_mode, clip_x, clip_y, clip_w, clip_h, out_glyph);
}

uint32_t bk_text_wrap_lines(uint64_t handle,
                            const uint8_t *text, size_t text_len,
                            float max_w_pt, float font_size_pt, uint32_t weight, uint32_t mono,
                            uint32_t *out_starts, uint32_t *out_ends, size_t max_lines) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) return 0;
    return bk_metal_text_wrap_lines(slot->metal, text, text_len, max_w_pt, font_size_pt, weight, mono,
                                    out_starts, out_ends, max_lines);
}

uint32_t bk_text_truncate_bytes(uint64_t handle,
                                const uint8_t *text, size_t text_len,
                                float max_w_pt, float font_size_pt, uint32_t weight, uint32_t mono) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) return 0;
    return bk_metal_text_truncate_bytes(slot->metal, text, text_len, max_w_pt, font_size_pt, weight, mono);
}

uint32_t bk_texture_load_file(uint64_t handle, const uint8_t *path, size_t path_len, uint32_t *out_w, uint32_t *out_h) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) return 0;
    return bk_metal_texture_load_file(slot->metal, path, path_len, out_w, out_h);
}

uint32_t bk_texture_load_file_sized(uint64_t handle, const uint8_t *path, size_t path_len, uint32_t max_px, uint32_t *out_w, uint32_t *out_h) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) return 0;
    return bk_metal_texture_load_file_sized(slot->metal, path, path_len, max_px, out_w, out_h);
}

static NSMutableDictionary<NSString *, dispatch_source_t> *g_ios_repeat_timers = nil;

static NSString *bk_ios_timer_key(uint64_t handle, uint32_t timer_id) {
    return [NSString stringWithFormat:@"%llu:%u", (unsigned long long)handle, timer_id];
}

void bk_repeat_timer_start(uint64_t handle, uint32_t timer_id, uint32_t interval_ms) {
    if (handle == 0 || timer_id == 0) return;
    if (interval_ms < 16u) interval_ms = 16u;
    if (!g_ios_repeat_timers) g_ios_repeat_timers = [NSMutableDictionary dictionary];
    NSString *key = bk_ios_timer_key(handle, timer_id);
    dispatch_source_t old = g_ios_repeat_timers[key];
    if (old) {
        dispatch_source_cancel(old);
        [g_ios_repeat_timers removeObjectForKey:key];
    }
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    uint64_t ns = (uint64_t)interval_ms * NSEC_PER_MSEC;
    uint64_t leeway = MIN(ns / 4ULL, 20ULL * NSEC_PER_MSEC);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)ns), ns, leeway);
    dispatch_source_set_event_handler(timer, ^{
        BkWindowSlot *cur = bk_slot_get(handle);
        if (!cur) {
            dispatch_source_t t = g_ios_repeat_timers[key];
            if (t) {
                dispatch_source_cancel(t);
                [g_ios_repeat_timers removeObjectForKey:key];
            }
            return;
        }
        BkEvent ev = {0};
        ev.kind = BK_EV_REPEAT_TICK;
        ev.a = timer_id;
        ev.d = (uint32_t)handle;
        ev.timestamp_s = CACurrentMediaTime();
        bk_slot_push_event(cur, ev);
        if (cur->canvas) [cur->canvas requestDisplayLinkWake:YES];
    });
    g_ios_repeat_timers[key] = timer;
    dispatch_resume(timer);
}

void bk_repeat_timer_stop(uint64_t handle, uint32_t timer_id) {
    if (!g_ios_repeat_timers) return;
    NSString *key = bk_ios_timer_key(handle, timer_id);
    dispatch_source_t t = g_ios_repeat_timers[key];
    if (t) {
        dispatch_source_cancel(t);
        [g_ios_repeat_timers removeObjectForKey:key];
    }
}

void bk_mac_accessory_sync(uint64_t handle, const BkMacAccessoryConfig *cfg, const uint8_t *strings, size_t strings_len) {
    (void)handle; (void)cfg; (void)strings; (void)strings_len;
}

void bk_mac_accessory_player(uint64_t handle, const BkMacAccessoryPlayer *player, const BkNowPlayingItem *items, size_t item_count,
                             const BkNowPlayingOption *options, size_t option_count, const float *marks, size_t mark_count,
                             const uint8_t *strings, size_t strings_len) {
    (void)handle; (void)player; (void)items; (void)item_count; (void)options; (void)option_count;
    (void)marks; (void)mark_count; (void)strings; (void)strings_len;
}

void bk_mac_cover_sync(uint64_t handle, const BkMacCoverConfig *cfg, const uint8_t *strings, size_t strings_len) {
    (void)handle; (void)cfg; (void)strings; (void)strings_len;
}

uint32_t bk_texture_load_file_async(uint64_t handle, uint32_t request_id, const uint8_t *path, size_t path_len, uint32_t max_px) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal || !path || path_len == 0) return 0;
    @autoreleasepool {
        NSString *nsPath = [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding];
        if (!nsPath || nsPath.length == 0) return 0;
        BkMetalEngine *origMetal = slot->metal;
        bk_metal_texture_load_source_async(handle, request_id, origMetal, nsPath, max_px,
            ^(id<MTLTexture> tex, uint32_t w, uint32_t h, uint32_t avgRgb, uint32_t statusCode) {
                BkWindowSlot *cur = bk_slot_get(handle);
                if (!cur || cur->metal != origMetal) return;
                uint32_t texId = tex ? bk_metal_texture_register(cur->metal, tex) : 0u;
                BkEvent ev = {0};
                ev.kind = BK_EV_TEXTURE_LOADED;
                ev.mods = avgRgb; // Packed dominant/average color 0xFFRRGGBB (0 if failed)
                ev.a = texId;
                ev.b = request_id;
                ev.x = (float)w;
                ev.y = (float)h;
                ev.c = (texId != 0u) ? 1u : (statusCode == 3u ? 2u : 0u);
                ev.d = (uint32_t)handle;
                bk_slot_push_event(cur, ev);
                if (cur->canvas) [cur->canvas requestDisplayLinkWake:YES];
            });
        return 1u;
    }
}

void bk_texture_cancel_request(uint64_t handle, uint32_t request_id) {
    bk_metal_texture_cancel_request(handle, request_id);
}

uint32_t bk_texture_load_rgba(uint64_t handle, const uint8_t *rgba, size_t rgba_len, uint32_t w, uint32_t h) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) return 0;
    return bk_metal_texture_load_rgba(slot->metal, rgba, rgba_len, w, h);
}

void bk_texture_release(uint64_t handle, uint32_t tex_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->metal) bk_metal_texture_release(slot->metal, tex_id);
}

void bk_texture_pool_stats(uint64_t handle, uint32_t *out_count, uint32_t *out_capacity, uint64_t *out_bytes) {
    BkWindowSlot *slot = bk_slot_get(handle);
    bk_metal_texture_pool_stats(slot ? slot->metal : NULL, out_count, out_capacity, out_bytes);
}

uint32_t bk_video_open(uint64_t handle, const uint8_t *path_or_url, size_t len, uint32_t loop, uint32_t muted) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) return 0;
    return bk_metal_video_open(slot->metal, path_or_url, len, loop, muted);
}

void bk_video_set_playing(uint64_t handle, uint32_t video_id, uint32_t playing) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->metal) bk_metal_video_set_playing(slot->metal, video_id, playing);
}

void bk_video_close(uint64_t handle, uint32_t video_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->metal) bk_metal_video_close(slot->metal, video_id);
}
