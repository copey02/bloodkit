@interface BKCanvasView (R2P3Scroll)
- (void)mountHostedViewsInDocViews;
@end

static uint64_t bk_hash_glass_regions(const BkGlassRegion *r, size_t count) {
    uint64_t h = 14695981039346656037ULL ^ count;
    const uint8_t *p = (const uint8_t *)r;
    size_t n = count * sizeof(BkGlassRegion);
    for (size_t i = 0; i < n; i++) {
        h ^= (uint64_t)p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

// A headless window has no hosted pages or sheets. Blood's tests give it some with `bk_test_surface`, and read back what was
// presented on each of them, in order.
enum { BK_TEST_PAGE = 1u, BK_TEST_SPLIT_PAGE = 32u, BK_TEST_SHEET = 64u, BK_TEST_COVER = 65u, BK_TEST_SURFACES = 66u };
struct BkTestSurfaces {
    uint32_t bound;
    BkVec2 sizes[BK_TEST_SURFACES];
    uint32_t count;
    struct { uint32_t surface; float marker_w; } presents[64];
};

static uint32_t bk_test_surface_info(const BkWindowSlot *slot, uint32_t surface_id, BkSurfaceInfo *out_info) {
    if (out_info) memset(out_info, 0, sizeof(BkSurfaceInfo));
    const struct BkTestSurfaces *t = slot ? slot->test_surfaces : NULL;
    if (!t || !out_info || surface_id >= BK_TEST_SURFACES || t->sizes[surface_id].x <= 0.0f) return 0u;
    // A sheet of negative height is one that the user has just pulled down.
    if (t->sizes[surface_id].y < 0.0f) {
        out_info->flags = BK_SURFACE_DISMISSED;
        return 0u;
    }
    *out_info = (BkSurfaceInfo){.surface_id = surface_id, .flags = BK_SURFACE_VISIBLE, .backing_scale = 1.0f,
                                .width_pt = t->sizes[surface_id].x, .height_pt = t->sizes[surface_id].y};
    return 1u;
}

// The marker is a rectangle 7 points high, 0 if the frame has none.
static void bk_test_note_present(struct BkTestSurfaces *t, const BkFrameHeader *hdr, const BkUIInstance *ui, size_t ui_count) {
    float marker = 0.0f;
    for (size_t i = 0; i < ui_count; i++) {
        if (fabsf(ui[i].rect.w - 7.0f * hdr->backing_scale) < 0.01f) marker = ui[i].rect.z / hdr->backing_scale;
    }
    if (t->count < 64u) {
        t->presents[t->count].surface = t->bound;
        t->presents[t->count].marker_w = marker;
    }
    t->count++;
}

// Gives a headless window the hosted surface `surface_id` (one of `BK_TEST_*`), or takes it away with a width of 0. Surface 0 is
// the window itself.
void bk_test_surface(uint64_t handle, uint32_t surface_id, float w_pt, float h_pt) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->is_headless || surface_id >= BK_TEST_SURFACES) return;
    if (!slot->test_surfaces) slot->test_surfaces = calloc(1, sizeof(struct BkTestSurfaces));
    if (!slot->test_surfaces) return;
    slot->test_surfaces->sizes[surface_id] = (BkVec2){w_pt, h_pt};
    if (surface_id == 0u) {
        slot->width_pt = w_pt;
        slot->height_pt = h_pt;
    }
}

uint32_t bk_test_present_count(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return slot && slot->test_surfaces ? slot->test_surfaces->count : 0u;
}

uint32_t bk_test_present_surface(uint64_t handle, uint32_t index) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return slot && slot->test_surfaces && index < 64u ? slot->test_surfaces->presents[index].surface : 0u;
}

float bk_test_present_marker(uint64_t handle, uint32_t index) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return slot && slot->test_surfaces && index < 64u ? slot->test_surfaces->presents[index].marker_w : 0.0f;
}

uint32_t bk_present_frame(uint64_t handle,
                          const BkFrameHeader *hdr,
                          const BkUIInstance *ui, size_t ui_count,
                          const BkCardInstance *cards, size_t card_count,
                          const BkGlyphInstance *glyphs, size_t glyph_count,
                          const BkCutoutUniforms *cutouts, size_t cutout_count,
                          const BkGlassRegion *glass_regions, size_t glass_region_count) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->test_surfaces && hdr) bk_test_note_present(slot->test_surfaces, hdr, ui, ui_count);
    if (!slot || !slot->metal || !hdr) return 0;

    BOOL firstReveal = (slot->awaiting_first_present && !slot->is_headless && slot->window != nil);
    BOOL syncTx = (hdr->flags & BK_FRAME_SYNC_TX) != 0 ||
                  slot->force_sync_present ||
                  firstReveal ||
                  (slot->canvas && [slot->canvas isSplitViewMoving]);
    BKCanvasView *target = slot->canvas ? [slot->canvas activeSurfaceCanvas] : nil;
    // Move hosted AppKit clips inside their scroll entries' docView before presenting so native scrolling
    // moves every control/text field with zero per-frame frame rewrites and no syncTx transaction.
    if (target) [target mountHostedViewsInDocViews];
    BOOL withViews = [target hostedMovedLately];
    if (withViews) syncTx = YES;
    if (!syncTx) [target flushSyncTransaction];
    if (target && target != slot->canvas) {
        double presentStart = CACurrentMediaTime();
        uint32_t shown = bk_metal_present_layer(slot->metal, target.metalLayer, syncTx, hdr, ui, ui_count, cards, card_count, glyphs, glyph_count, cutouts, cutout_count);
        double presentEnd = CACurrentMediaTime();
        [target flushSyncTransaction];
        if (shown) {
            [slot->canvas recordPresentFrom:presentStart to:presentEnd path:bk_metal_present_path(slot->metal)
                                      sync:syncTx withViews:withViews subsurface:YES];
            [slot->canvas presentedSurface:target];
        }
        [target notePresent:shown != 0];
        [slot->canvas reclaimIfResting];
        return shown;
    }
    if (slot->canvas) {
        if (hdr->width_pt >= 1.0f && hdr->height_pt >= 1.0f) {
            float wantScale = (hdr->backing_scale >= 1.0f) ? hdr->backing_scale : (slot->backing_scale >= 1.0f ? slot->backing_scale : 1.0f);
            CGSize wantPx = CGSizeMake(fmax(1.0, round((double)hdr->width_pt * (double)wantScale)),
                                       fmax(1.0, round((double)hdr->height_pt * (double)wantScale)));
            if (fabs(slot->canvas.metalLayer.contentsScale - (CGFloat)wantScale) > 0.01 ||
                fabs(slot->canvas.metalLayer.drawableSize.width - wantPx.width) > 0.5 ||
                fabs(slot->canvas.metalLayer.drawableSize.height - wantPx.height) > 0.5) {
                bk_metal_update_layer_size(slot->metal, slot->canvas.metalLayer, hdr->width_pt, hdr->height_pt, wantScale, slot->canvas.bkInLiveResize);
            }
        }
        if (slot->canvas.bkInLiveResize) syncTx = YES;
        // Inactive windows de-emphasise native glass (matching AppKit's foggy non-key material).
        const BkGlassRegion *effGlass = glass_regions;
        size_t effGlassCount = glass_region_count;
        BkGlassRegion *inactiveGlass = NULL;
        if (glass_region_count > 0 && glass_regions && slot->window && !slot->window.isKeyWindow && !slot->window.isSheet) {
            inactiveGlass = (BkGlassRegion *)malloc(glass_region_count * sizeof(BkGlassRegion));
            if (inactiveGlass) {
                memcpy(inactiveGlass, glass_regions, glass_region_count * sizeof(BkGlassRegion));
                for (size_t gi = 0; gi < glass_region_count; gi++) inactiveGlass[gi].alpha *= 0.86f;
                effGlass = inactiveGlass;
            }
        }
        uint64_t gh = (effGlassCount > 0 && effGlass) ? bk_hash_glass_regions(effGlass, effGlassCount) : 0;
        if (gh != slot->last_glass_hash) {
            slot->last_glass_hash = gh;
            slot->static_glass_frames = 0;
            slot->has_dynamic_glass_motion = (effGlassCount > 0);
        } else if (slot->has_dynamic_glass_motion) {
            slot->static_glass_frames++;
            if (slot->static_glass_frames > 4) {
                slot->has_dynamic_glass_motion = NO;
            }
        }
        if (slot->has_dynamic_glass_motion) syncTx = YES;
        [slot->canvas syncGlassRegions:effGlass count:effGlassCount];
        if (inactiveGlass) free(inactiveGlass);
    }

    double presentStart = CACurrentMediaTime();
    uint32_t ok = bk_metal_present(slot->metal, syncTx, hdr, ui, ui_count, cards, card_count, glyphs, glyph_count, cutouts, cutout_count);
    double presentEnd = CACurrentMediaTime();
    if (slot->canvas) {
        [slot->canvas flushSyncTransaction];
        if (ok) [slot->canvas recordPresentFrom:presentStart to:presentEnd path:bk_metal_present_path(slot->metal)
                                          sync:syncTx withViews:withViews subsurface:NO];
        [slot->canvas notePresent:ok != 0];
        [slot->canvas reclaimIfResting];
    }
    if (firstReveal) {
        slot->awaiting_first_present = NO;
        [slot->canvas takeFirstKeys];
        BOOL isPanel = (slot->style_mode == BK_WIN_FLOATING_PANEL || slot->style_mode == BK_WIN_OVERLAY_HUD);
        if (slot->no_activate || isPanel) {
            [slot->window orderFront:nil];
        } else {
            [slot->window makeKeyAndOrderFront:nil];
            [NSApp activateIgnoringOtherApps:YES];
        }
        [slot->canvas beginSheet];
    }
    return ok;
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
    char pathBuf[1024];
    size_t n = (png_path_len < sizeof(pathBuf) - 1) ? png_path_len : (sizeof(pathBuf) - 1);
    memcpy(pathBuf, png_path, n);
    pathBuf[n] = '\0';
    return bk_metal_render_png(slot->metal, hdr, ui, ui_count, cards, card_count, glyphs, glyph_count, cutouts, cutout_count, pathBuf);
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
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) return;
    uint32_t idle = (slot->canvas && [slot->canvas isDisplayLinkPaused]) ? 1u : 0u;
    uint32_t ax = slot->canvas ? [slot->canvas axBuildCount] : 0u;
    bk_metal_get_metrics(slot->metal, idle, ax, out_metrics);
}

uint32_t bk_get_device_name(uint64_t handle, uint8_t *out_buf, size_t cap) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) return 0;
    return bk_metal_device_name(slot->metal, out_buf, cap);
}

// Typography & SF Symbols Delegates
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
    if (!slot || !slot->metal) return;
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

static NSMutableDictionary<NSString *, dispatch_source_t> *g_mac_repeat_timers = nil;

static void bk_mac_repeat_timers_cancel_window(uint64_t handle) {
    if (!g_mac_repeat_timers || handle == 0) return;
    NSString *prefix = [NSString stringWithFormat:@"%llu:", (unsigned long long)handle];
    NSMutableArray<NSString *> *drop = nil;
    for (NSString *k in g_mac_repeat_timers) {
        if ([k hasPrefix:prefix]) {
            if (!drop) drop = [NSMutableArray array];
            [drop addObject:k];
        }
    }
    for (NSString *k in drop) {
        dispatch_source_t t = g_mac_repeat_timers[k];
        if (t) dispatch_source_cancel(t);
        [g_mac_repeat_timers removeObjectForKey:k];
    }
}

void bk_repeat_timer_start(uint64_t handle, uint32_t timer_id, uint32_t interval_ms) {
    if (handle == 0 || timer_id == 0) return;
    if (interval_ms < 16u) interval_ms = 16u;
    if (!g_mac_repeat_timers) g_mac_repeat_timers = [NSMutableDictionary dictionary];
    NSString *key = bk_timer_key(handle, timer_id);
    dispatch_source_t old = g_mac_repeat_timers[key];
    if (old) {
        dispatch_source_cancel(old);
        [g_mac_repeat_timers removeObjectForKey:key];
    }
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    uint64_t ns = (uint64_t)interval_ms * NSEC_PER_MSEC;
    uint64_t leeway = MIN(ns / 4ULL, 20ULL * NSEC_PER_MSEC);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)ns), ns, leeway);
    dispatch_source_set_event_handler(timer, ^{
        BkWindowSlot *cur = bk_slot_get(handle);
        if (!cur) {
            dispatch_source_t t = g_mac_repeat_timers[key];
            if (t) {
                dispatch_source_cancel(t);
                [g_mac_repeat_timers removeObjectForKey:key];
            }
            return;
        }
        BkEvent ev = {0};
        ev.kind = BK_EV_REPEAT_TICK;
        ev.a = timer_id;
        ev.d = (uint32_t)handle;
        ev.timestamp_s = CACurrentMediaTime();
        bk_slot_push_event(cur, ev);
        if (!cur->is_headless) bk_wake_main_loop();
    });
    g_mac_repeat_timers[key] = timer;
    dispatch_resume(timer);
}

void bk_repeat_timer_stop(uint64_t handle, uint32_t timer_id) {
    if (!g_mac_repeat_timers) return;
    NSString *key = bk_timer_key(handle, timer_id);
    dispatch_source_t t = g_mac_repeat_timers[key];
    if (t) {
        dispatch_source_cancel(t);
        [g_mac_repeat_timers removeObjectForKey:key];
    }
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
                if (g_app_initialized && NSApp && !cur->is_headless) {
                    NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                                       location:NSZeroPoint
                                                  modifierFlags:0
                                                      timestamp:0
                                                   windowNumber:0
                                                        context:nil
                                                        subtype:0
                                                          data1:0
                                                          data2:0];
                    [NSApp postEvent:wake atStart:NO];
                }
                CFRunLoopWakeUp(CFRunLoopGetMain());
            });
        return 1u;
    }
}

void bk_texture_cancel_request(uint64_t handle, uint32_t request_id) {
    bk_metal_texture_cancel_request(handle, request_id);
}
