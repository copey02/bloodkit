void bk_native_text_sync(uint64_t handle,
                         const BkNativeTextField *fields, size_t field_count,
                         const BkTextOccluder *occluders, size_t occluder_count,
                         const uint8_t *strings, size_t strings_len) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    [[slot->canvas activeSurfaceCanvas] syncNativeTextFields:fields count:field_count
                                                   occluders:occluders occluderCount:occluder_count
                                                     strings:strings stringsLen:strings_len];
}

uint32_t bk_native_text_poll(uint64_t handle, uint32_t field_id,
                             uint32_t *out_flags, uint8_t *out_buf, size_t cap) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) {
        if (out_flags) *out_flags = 0u;
        return 0u;
    }
    return [[slot->canvas activeSurfaceCanvas] pollNativeTextField:field_id outFlags:out_flags outBuf:out_buf cap:cap];
}

void bk_native_text_set_focus(uint64_t handle, uint32_t field_id, uint32_t focused) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    [[slot->canvas activeSurfaceCanvas] setNativeTextFocus:field_id focused:(focused != 0u)];
}

uint32_t bk_native_text_caret(uint64_t handle, uint32_t field_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return 0u;
    return [[slot->canvas activeSurfaceCanvas] nativeTextCaret:field_id];
}

uint32_t bk_native_text_replace(uint64_t handle, uint32_t field_id, uint64_t from, uint64_t to, const uint8_t *text, size_t len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return 0u;
    NSString *put = len ? [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding] : @"";
    return put && [[slot->canvas activeSurfaceCanvas] replaceNativeText:field_id from:from to:to with:put] ? 1u : 0u;
}

uint32_t bk_native_text_is_focused(uint64_t handle, uint32_t field_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return 0u;
    return [[slot->canvas activeSurfaceCanvas] isNativeTextFocused:field_id] ? 1u : 0u;
}

void bk_native_scroll_sync(uint64_t handle,
                           const BkNativeScrollRegion *regions, size_t region_count,
                           const BkTextOccluder *occluders, size_t occluder_count) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    BKCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    [cv syncNativeScrollRegions:regions count:region_count occluders:occluders occluderCount:occluder_count];
    BOOL midFrame = region_count > 0 && (regions[0].flags & BK_NSV_UPSERT_ONLY) != 0u;
    if (!midFrame) [cv redrawMovedLists];
}

uint32_t bk_native_scroll_poll(uint64_t handle, uint32_t scroll_id,
                               double *out_offset_x, double *out_offset_y,
                               double *out_content_y, float *out_vel_y) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) {
        if (out_offset_x) *out_offset_x = 0.0;
        if (out_offset_y) *out_offset_y = 0.0;
        if (out_content_y) *out_content_y = 0.0;
        if (out_vel_y) *out_vel_y = 0.0f;
        return 0u;
    }
    return [[slot->canvas activeSurfaceCanvas] pollNativeScrollRegion:scroll_id
                                                           outOffsetX:out_offset_x
                                                           outOffsetY:out_offset_y
                                                          outContentY:out_content_y
                                                              outVelY:out_vel_y];
}

uint32_t bk_native_scroll_peek(uint64_t handle, uint32_t surface_id, uint32_t scroll_id,
                               double *out_offset_y, double *out_top_y, float *out_vel_y) {
    (void)surface_id;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return 0u;
    return [[slot->canvas activeSurfaceCanvas] peekNativeScrollRegion:scroll_id outOffsetY:out_offset_y
                                                              outTopY:out_top_y outVelY:out_vel_y];
}

float bk_native_scroll_bar_slack(uint64_t handle, uint32_t surface_id, uint32_t scroll_id) {
    (void)handle; (void)surface_id; (void)scroll_id;
    return 0.0f;
}

void bk_native_scroll_set_offset(uint64_t handle, uint32_t scroll_id,
                                 double offset_x, double offset_y, uint32_t animated) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    [[slot->canvas activeSurfaceCanvas] setNativeScrollOffset:scroll_id offsetX:offset_x offsetY:offset_y animated:(animated != 0u)];
}

uint32_t bk_window_consume_tap(uint64_t handle, float *out_x, float *out_y) {
    (void)handle;
    if (out_x) *out_x = 0.0f;
    if (out_y) *out_y = 0.0f;
    return 0u;
}

void bk_hosted_bars_sync(uint64_t handle,
                         const BkHostedBarsConfig *cfg,
                         const BkHostedNavLevel *levels, size_t level_count,
                         const BkHostedBarButton *buttons, size_t button_count,
                         const BkContextMenuItem *menu_items, size_t menu_item_count,
                         const BkHostedTabItem *tabs, size_t tab_count,
                         const uint8_t *strings, size_t strings_len) {
    // Headless iOS frame tests use the same event generations as UIKit.
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->is_headless && cfg) bk_ring_bar_synced(slot);
    (void)levels; (void)level_count;
    (void)buttons; (void)button_count; (void)menu_items; (void)menu_item_count;
    (void)tabs; (void)tab_count; (void)strings; (void)strings_len;
}

void bk_hosted_bars_layout(uint64_t handle, BkHostedBarsLayout *out_layout) {
    (void)handle;
    if (out_layout) memset(out_layout, 0, sizeof(BkHostedBarsLayout));
}

void bk_ios_split_sync(uint64_t handle,
                       const BkIOSSplitConfig *cfg,
                       const BkHostedNavLevel *primary_levels, size_t primary_count,
                       const BkHostedNavLevel *secondary_levels, size_t secondary_count,
                       const BkHostedBarButton *buttons, size_t button_count,
                       const BkContextMenuItem *menu_items, size_t menu_item_count,
                       const uint8_t *strings, size_t strings_len) {
    (void)handle; (void)cfg; (void)primary_levels; (void)primary_count;
    (void)secondary_levels; (void)secondary_count; (void)buttons; (void)button_count;
    (void)menu_items; (void)menu_item_count; (void)strings; (void)strings_len;
}

void bk_ios_split_layout(uint64_t handle, BkIOSSplitLayout *out_layout) {
    (void)handle;
    if (out_layout) memset(out_layout, 0, sizeof(BkIOSSplitLayout));
}

void bk_ios_split_set_secondary_zoom(uint64_t handle, const uint8_t *source_id, size_t source_len,
                                     float x, float y, float w, float h, float corner_radius) {
    (void)handle; (void)source_id; (void)source_len;
    (void)x; (void)y; (void)w; (void)h; (void)corner_radius;
}

uint32_t bk_ios_split_page_info(uint64_t handle, uint32_t column, uint32_t nav_level, BkSurfaceInfo *out_info) {
    return bk_test_surface_info(bk_slot_get(handle), BK_TEST_SPLIT_PAGE + column * 16u + nav_level, out_info);
}

void bk_native_controls_sync(uint64_t handle,
                             const BkNativeControl *controls, size_t control_count,
                             const BkTextOccluder *occluders, size_t occluder_count,
                             const uint8_t *strings, size_t strings_len) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    [[slot->canvas activeSurfaceCanvas] syncNativeControls:controls count:control_count
                                                 occluders:occluders occluderCount:occluder_count
                                                   strings:strings stringsLen:strings_len];
}

uint32_t bk_native_control_poll(uint64_t handle, uint32_t control_id, double *out_value) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) {
        if (out_value) *out_value = 0.0;
        return 0u;
    }
    return [[slot->canvas activeSurfaceCanvas] pollNativeControl:control_id outValue:out_value];
}

void bk_surface_bind(uint64_t handle, uint32_t surface_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->test_surfaces) slot->test_surfaces->bound = surface_id;
    if (!slot || !slot->canvas || slot->is_headless) return;
    [slot->canvas bindSurface:surface_id];
}

uint32_t bk_surface_page_info(uint64_t handle, uint32_t nav_level, BkSurfaceInfo *out_info) {
    return bk_test_surface_info(bk_slot_get(handle), BK_TEST_PAGE + nav_level, out_info);
}

uint32_t bk_surface_sheet_sync(uint64_t handle, uint32_t sheet_id, uint32_t open,
                               const BkHostedSheetConfig *cfg, BkSurfaceInfo *out_info) {
    (void)sheet_id;
    BOOL cover = cfg && (cfg->flags & BK_SHEET_FULL_SCREEN) != 0;
    return bk_test_surface_info(open ? bk_slot_get(handle) : NULL, cover ? BK_TEST_COVER : BK_TEST_SHEET, out_info);
}

uint32_t bk_surface_sheet_dismissing(uint64_t handle, uint32_t sheet_id) {
    (void)handle; (void)sheet_id;
    return 0u;
}

uint32_t bk_surface_sheet_header_sync(uint64_t handle, uint32_t surface_id,
                                      const uint8_t *title, size_t title_len,
                                      uint32_t close_ax_id, uint32_t confirm_ax_id,
                                      const uint8_t *confirm_symbol, size_t confirm_symbol_len,
                                      const uint8_t *confirm_title, size_t confirm_title_len,
                                      uint32_t confirm_enabled, uint32_t tint_argb) {
    (void)handle; (void)surface_id; (void)title; (void)title_len;
    (void)close_ax_id; (void)confirm_ax_id; (void)confirm_symbol; (void)confirm_symbol_len;
    (void)confirm_title; (void)confirm_title_len;
    (void)confirm_enabled; (void)tint_argb;
    return 0u;
}

uint32_t bk_zoom_active_source_id(uint64_t handle) {
    (void)handle;
    return 0u;
}

void bk_zoom_update_source_rect(uint64_t handle, uint32_t source_id,
                                float x, float y, float w, float h,
                                float corner_radius, uint32_t visible) {
    (void)handle; (void)source_id; (void)x; (void)y; (void)w; (void)h;
    (void)corner_radius; (void)visible;
}

void bk_zoom_set_alignment_rect(uint64_t handle, float x, float y, float w, float h) {
    (void)handle; (void)x; (void)y; (void)w; (void)h;
}

uint32_t bk_mac_popover_sync(uint64_t handle, uint32_t popover_id, uint32_t open,
                             float anchor_x, float anchor_y, float anchor_w, float anchor_h,
                             float content_w, float content_h,
                             uint32_t preferred_edge, uint32_t flags,
                             BkSurfaceInfo *out_info) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) {
        if (out_info) memset(out_info, 0, sizeof(BkSurfaceInfo));
        return 0u;
    }
    return [slot->canvas syncPopover:popover_id
                                open:(open != 0u)
                          anchorRect:CGRectMake(anchor_x, anchor_y, anchor_w, anchor_h)
                         contentSize:CGSizeMake(content_w, content_h)
                       preferredEdge:preferred_edge
                               flags:flags
                             outInfo:out_info];
}

uint32_t bk_mac_sheet_sync(uint64_t handle, uint32_t sheet_id, uint32_t open, float form_h,
                           const uint8_t *title, size_t title_len,
                           const uint8_t *confirm, size_t confirm_len, uint32_t flags,
                           BkSurfaceInfo *out_info) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return bk_test_surface_info(open ? slot : NULL, BK_TEST_SHEET, out_info);
    @autoreleasepool {
        return [slot->canvas syncSheet:sheet_id
                                  open:(open != 0u)
                            formHeight:form_h
                                 title:bk_utf8(title, title_len)
                               confirm:bk_utf8(confirm, confirm_len)
                                 flags:flags
                               outInfo:out_info];
    }
}
