
void bk_native_text_sync(uint64_t handle,
                         const BkNativeTextField *fields, size_t field_count,
                         const BkTextOccluder *occluders, size_t occluder_count,
                         const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        [cv syncNativeTextFields:fields count:field_count
                       occluders:occluders occluderCount:occluder_count
                         strings:strings stringsLen:strings_len];
    }
}

uint32_t bk_native_text_poll(uint64_t handle, uint32_t field_id,
                             uint32_t *out_flags, uint8_t *out_buf, size_t cap) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        return [cv pollNativeTextField:field_id outFlags:out_flags outBuf:out_buf cap:cap];
    }
    if (out_flags) *out_flags = 0u;
    return 0u;
}

void bk_native_text_set_focus(uint64_t handle, uint32_t field_id, uint32_t focused) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        [cv setNativeTextFocus:field_id focused:(focused != 0u)];
    }
}

uint32_t bk_native_text_is_focused(uint64_t handle, uint32_t field_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        return [cv isNativeTextFocused:field_id] ? 1u : 0u;
    }
    return 0u;
}

void bk_native_scroll_sync(uint64_t handle,
                           const BkNativeScrollRegion *regions, size_t region_count,
                           const BkTextOccluder *occluders, size_t occluder_count) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        [cv syncNativeScrollRegions:regions count:region_count
                          occluders:occluders occluderCount:occluder_count];
    }
}

uint32_t bk_native_scroll_poll(uint64_t handle, uint32_t scroll_id,
                               double *out_offset_x, double *out_offset_y,
                               double *out_content_y, float *out_vel_y) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        return [cv pollNativeScrollRegion:scroll_id
                               outOffsetX:out_offset_x
                               outOffsetY:out_offset_y
                              outContentY:out_content_y
                                  outVelY:out_vel_y];
    }
    if (out_offset_x) *out_offset_x = 0.0;
    if (out_offset_y) *out_offset_y = 0.0;
    if (out_content_y) *out_content_y = 0.0;
    if (out_vel_y) *out_vel_y = 0.0f;
    return 0u;
}

uint32_t bk_native_scroll_peek(uint64_t handle, uint32_t surface_id, uint32_t scroll_id,
                               double *out_offset_y, double *out_top_y, float *out_vel_y) {
    BkWindowSlot *slot = bk_slot_get(handle);
    BKIOSCanvasView *cv = slot ? [slot->canvas canvasForSurfaceId:surface_id] : nil;
    return [cv peekNativeScrollRegion:scroll_id outOffsetY:out_offset_y outTopY:out_top_y outVelY:out_vel_y];
}

float bk_native_scroll_bar_slack(uint64_t handle, uint32_t surface_id, uint32_t scroll_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    BKIOSCanvasView *cv = slot ? [slot->canvas canvasForSurfaceId:surface_id] : nil;
    return cv ? (float)[cv barSlackForScroll:scroll_id] : 0.0f;
}

void bk_native_scroll_set_offset(uint64_t handle, uint32_t scroll_id,
                                 double offset_x, double offset_y, uint32_t animated) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        [cv setNativeScrollOffset:scroll_id offsetX:offset_x offsetY:offset_y animated:(animated != 0u)];
    }
}

uint32_t bk_window_consume_tap(uint64_t handle, float *out_x, float *out_y) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        return [cv consumeCompletedTap:out_x outY:out_y];
    }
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
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        if (cv && cv.isSubSurface && [cv.bkOwnerVC isKindOfClass:[BKIOSHostedSheetVC class]]) {
            [slot->canvas syncSheetHostedBars:(BKIOSHostedSheetVC *)cv.bkOwnerVC
                                          cfg:cfg
                                       levels:levels levelCount:level_count
                                      buttons:buttons buttonCount:button_count
                                    menuItems:menu_items menuItemCount:menu_item_count
                                      strings:strings stringsLen:strings_len];
            return;
        }
        [slot->canvas syncHostedBars:cfg
                              levels:levels levelCount:level_count
                             buttons:buttons buttonCount:button_count
                           menuItems:menu_items menuItemCount:menu_item_count
                                tabs:tabs tabCount:tab_count
                             strings:strings stringsLen:strings_len];
    }
}

void bk_hosted_bars_layout(uint64_t handle, BkHostedBarsLayout *out_layout) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [slot->canvas getHostedBarsLayout:out_layout];
    } else if (out_layout) {
        memset(out_layout, 0, sizeof(BkHostedBarsLayout));
    }
}

void bk_native_controls_sync(uint64_t handle,
                             const BkNativeControl *controls, size_t control_count,
                             const BkTextOccluder *occluders, size_t occluder_count,
                             const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        [cv syncNativeControls:controls count:control_count
                     occluders:occluders occluderCount:occluder_count
                       strings:strings stringsLen:strings_len];
    }
}

uint32_t bk_native_control_poll(uint64_t handle, uint32_t control_id, double *out_value) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        return [cv pollNativeControl:control_id outValue:out_value];
    }
    if (out_value) *out_value = 0.0;
    return 0u;
}

void bk_surface_bind(uint64_t handle, uint32_t surface_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [slot->canvas bindSurfaceId:surface_id];
    }
}

uint32_t bk_surface_page_info(uint64_t handle, uint32_t nav_level, BkSurfaceInfo *out_info) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        return [slot->canvas fillPageSurfaceInfo:nav_level outInfo:out_info];
    }
    if (out_info) memset(out_info, 0, sizeof(BkSurfaceInfo));
    return 0u;
}

void bk_ios_split_sync(uint64_t handle,
                       const BkIOSSplitConfig *cfg,
                       const BkHostedNavLevel *primary_levels, size_t primary_count,
                       const BkHostedNavLevel *secondary_levels, size_t secondary_count,
                       const BkHostedBarButton *buttons, size_t button_count,
                       const BkContextMenuItem *menu_items, size_t menu_item_count,
                       const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [slot->canvas syncIOSSplit:cfg
                     primaryLevels:primary_levels primaryCount:primary_count
                   secondaryLevels:secondary_levels secondaryCount:secondary_count
                           buttons:buttons buttonCount:button_count
                         menuItems:menu_items menuItemCount:menu_item_count
                           strings:strings stringsLen:strings_len];
    }
}

void bk_ios_split_layout(uint64_t handle, BkIOSSplitLayout *out_layout) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [slot->canvas fillIOSSplitLayout:out_layout];
        return;
    }
    if (out_layout) memset(out_layout, 0, sizeof(BkIOSSplitLayout));
}

uint32_t bk_ios_split_page_info(uint64_t handle, uint32_t column, uint32_t nav_level, BkSurfaceInfo *out_info) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        return [slot->canvas fillIOSSplitPageInfo:column navLevel:nav_level outInfo:out_info];
    }
    if (out_info) memset(out_info, 0, sizeof(BkSurfaceInfo));
    return 0u;
}

uint32_t bk_surface_sheet_sync(uint64_t handle, uint32_t sheet_id, uint32_t open,
                               const BkHostedSheetConfig *cfg, BkSurfaceInfo *out_info) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        return [slot->canvas syncHostedSheet:sheet_id open:(open != 0u) cfg:cfg outInfo:out_info];
    }
    if (out_info) memset(out_info, 0, sizeof(BkSurfaceInfo));
    return 0u;
}

uint32_t bk_surface_sheet_dismissing(uint64_t handle, uint32_t sheet_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return slot && [slot->canvas isDismissingSheet:sheet_id] ? 1u : 0u;
}

uint32_t bk_surface_sheet_header_sync(uint64_t handle, uint32_t surface_id,
                                      const uint8_t *title, size_t title_len,
                                      uint32_t close_ax_id, uint32_t confirm_ax_id,
                                      const uint8_t *confirm_symbol, size_t confirm_symbol_len,
                                      const uint8_t *confirm_title, size_t confirm_title_len,
                                      uint32_t confirm_enabled, uint32_t tint_argb) {
    if (surface_id == 0u) return 0u;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return 0u;
    BKIOSCanvasView *master = slot->canvas;
    BKIOSCanvasView *cv = [master canvasForSurfaceId:surface_id];
    if (!cv || !cv.isSubSurface || ![cv.bkOwnerVC isKindOfClass:[BKIOSHostedSheetVC class]]) {
        return 0u;
    }
    BKIOSHostedSheetVC *svc = (BKIOSHostedSheetVC *)cv.bkOwnerVC;
    UINavigationController *nav = svc.bkSheetNav;
    if (!nav) return 0u;

    @autoreleasepool {
        NSString *titleStr = (title && title_len > 0)
            ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding]
            : @"";
        if (!titleStr) titleStr = @"";
        NSString *symStr = (confirm_symbol && confirm_symbol_len > 0)
            ? [[NSString alloc] initWithBytes:confirm_symbol length:confirm_symbol_len encoding:NSUTF8StringEncoding]
            : @"checkmark";
        if (symStr.length == 0) symStr = @"checkmark";
        NSString *confTitleStr = (confirm_title && confirm_title_len > 0)
            ? [[NSString alloc] initWithBytes:confirm_title length:confirm_title_len encoding:NSUTF8StringEncoding]
            : @"Done";
        if (confTitleStr.length == 0) confTitleStr = @"Done";
        BOOL en = (confirm_enabled != 0u);

        BOOL wasBar = svc.bkHasFormHeaderBar;
        svc.bkHasFormHeaderBar = YES;
        if (!wasBar && !cv.window) svc.bkHeaderCameLate = YES;
        svc.bkHasNavBar = YES;
        if (nav.navigationBarHidden) {
            [nav setNavigationBarHidden:NO animated:NO];
        }

        if (wasBar &&
            svc.bkFormHeaderCloseAxId == close_ax_id &&
            svc.bkFormHeaderConfirmAxId == confirm_ax_id &&
            svc.bkFormHeaderConfirmEnabled == en &&
            svc.bkFormHeaderTintArgb == tint_argb &&
            [titleStr isEqualToString:(svc.bkFormHeaderTitle ?: @"")] &&
            [symStr isEqualToString:(svc.bkFormHeaderConfirmSym ?: @"")] &&
            [confTitleStr isEqualToString:(svc.bkFormHeaderConfirmTitle ?: @"")]) {
            return 1u;
        }

        svc.navigationItem.title = titleStr;
        svc.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
        if (tint_argb != 0u) {
            CGFloat a = (CGFloat)((tint_argb >> 24) & 0xFFu) / 255.0;
            CGFloat r = (CGFloat)((tint_argb >> 16) & 0xFFu) / 255.0;
            CGFloat g = (CGFloat)((tint_argb >> 8) & 0xFFu) / 255.0;
            CGFloat b = (CGFloat)(tint_argb & 0xFFu) / 255.0;
            nav.navigationBar.tintColor = (a > 0.01) ? [UIColor colorWithRed:r green:g blue:b alpha:a] : nil;
        } else {
            nav.navigationBar.tintColor = nil;
        }

        if (!svc.bkFormHeaderCloseItem || svc.bkFormHeaderCloseAxId != close_ax_id) {
            __weak BKIOSCanvasView *weakMaster = master;
            uint32_t capSid = surface_id;
            uint32_t capAx = close_ax_id;
            UIAction *closeAct = [UIAction actionWithTitle:@"Close"
                                                     image:[UIImage systemImageNamed:@"xmark"]
                                                identifier:nil
                                                   handler:^(__kindof UIAction *act) {
                (void)act;
                BKIOSCanvasView *m = weakMaster;
                if (![m canvasForSurfaceId:capSid]) return;
                BkWindowSlot *sl = bk_slot_get(m.bkHandle);
                if (sl) {
                    BkEvent ev = {0};
                    ev.kind = BK_EV_AX_PRESS;
                    ev.a = capAx;
                    ev.d = capSid;
                    ev.timestamp_s = CACurrentMediaTime();
                    bk_slot_push_event(sl, ev);
                }
                [m requestDisplayLinkWake:YES];
            }];
            UIBarButtonItem *closeItem = [[UIBarButtonItem alloc] initWithPrimaryAction:closeAct];
            closeItem.accessibilityLabel = @"Close";
            svc.bkFormHeaderCloseItem = closeItem;
            svc.navigationItem.leftBarButtonItem = closeItem;
        }

        if (confirm_ax_id == 0u) {
            svc.bkFormHeaderConfirmItem = nil;
            svc.navigationItem.rightBarButtonItem = nil;
        } else if (!svc.bkFormHeaderConfirmItem ||
            svc.bkFormHeaderConfirmAxId != confirm_ax_id ||
            ![symStr isEqualToString:(svc.bkFormHeaderConfirmSym ?: @"")] ||
            ![confTitleStr isEqualToString:(svc.bkFormHeaderConfirmTitle ?: @"")]) {
            __weak BKIOSCanvasView *weakMaster = master;
            uint32_t capSid = surface_id;
            uint32_t capAx = confirm_ax_id;
            UIAction *confAct = [UIAction actionWithTitle:confTitleStr
                                                    image:[UIImage systemImageNamed:symStr]
                                               identifier:nil
                                                  handler:^(__kindof UIAction *act) {
                (void)act;
                BKIOSCanvasView *m = weakMaster;
                if (![m canvasForSurfaceId:capSid]) return;
                BkWindowSlot *sl = bk_slot_get(m.bkHandle);
                if (sl) {
                    BkEvent ev = {0};
                    ev.kind = BK_EV_AX_PRESS;
                    ev.a = capAx;
                    ev.d = capSid;
                    ev.timestamp_s = CACurrentMediaTime();
                    bk_slot_push_event(sl, ev);
                }
                [m requestDisplayLinkWake:YES];
            }];
            UIBarButtonItem *confItem = [[UIBarButtonItem alloc] initWithPrimaryAction:confAct];
            confItem.accessibilityLabel = confTitleStr;
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
            if (@available(iOS 26.0, *)) {
                confItem.style = UIBarButtonItemStyleProminent;
            }
#endif
            svc.bkFormHeaderConfirmItem = confItem;
            svc.navigationItem.rightBarButtonItem = confItem;
        }

        svc.bkFormHeaderConfirmItem.enabled = en;
        svc.bkFormHeaderTitle = titleStr;
        svc.bkFormHeaderConfirmSym = symStr;
        svc.bkFormHeaderConfirmTitle = confTitleStr;
        svc.bkFormHeaderCloseAxId = close_ax_id;
        svc.bkFormHeaderConfirmAxId = confirm_ax_id;
        svc.bkFormHeaderConfirmEnabled = en;
        svc.bkFormHeaderTintArgb = tint_argb;
        return 1u;
    }
}

uint32_t bk_zoom_active_source_id(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        return [[slot->canvas activeSurfaceCanvas] activeZoomSourceId];
    }
    return 0u;
}

void bk_zoom_update_source_rect(uint64_t handle, uint32_t source_id,
                                float x, float y, float w, float h,
                                float corner_radius, uint32_t visible) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [[slot->canvas activeSurfaceCanvas] updateOutgoingZoomSourceId:source_id
                                                                  rect:CGRectMake(x, y, w, h)
                                                          cornerRadius:(CGFloat)corner_radius
                                                               visible:(visible != 0u)];
    }
}

void bk_zoom_set_alignment_rect(uint64_t handle, float x, float y, float w, float h) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [[slot->canvas activeSurfaceCanvas] setIncomingZoomAlignmentRect:CGRectMake(x, y, w, h)];
    }
}

void bk_context_menu_regions_sync(uint64_t handle,
                                  const BkContextMenuRegion *regions, size_t region_count,
                                  const BkContextMenuItem *items, size_t item_count,
                                  const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        [cv syncContextMenuRegions:regions count:region_count
                             items:items itemCount:item_count
                           strings:strings stringsLen:strings_len];
    }
}

uint32_t bk_context_menu_lifted_id(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        return [cv liftedMenuRegionId];
    }
    return 0u;
}

void bk_surface_layout_margins(uint64_t handle, float *out_leading, float *out_trailing) {
    float lead = 16.0f;
    float trail = 16.0f;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        UIViewController *vc = (cv && cv.isSubSurface) ? cv.bkOwnerVC : slot->canvas.bkRootViewController;
        if (vc) {
            NSDirectionalEdgeInsets dm = vc.systemMinimumLayoutMargins;
            if (dm.leading > 1.0) lead = (float)dm.leading;
            if (dm.trailing > 1.0) trail = (float)dm.trailing;
        }
        // A view's own margins include its safe area, which the caller adds itself.
        if (cv) {
            BOOL rtl = cv.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
            UIEdgeInsets sa = cv.safeAreaInsets;
            NSDirectionalEdgeInsets own = cv.directionalLayoutMargins;
            if (lead <= 16.0f) lead = fmaxf(lead, (float)(own.leading - (rtl ? sa.right : sa.left)));
            if (trail <= 16.0f) trail = fmaxf(trail, (float)(own.trailing - (rtl ? sa.left : sa.right)));

            // On iPhone Duo (iOS 27.1+ vertical side bar), safeAreaInsets on the vertical bar's
            // edge already includes the full card margin (~60-80pt), unlike a landscape iPhone's
            // symmetric camera area (sa.left == sa.right) or a detail column beside a split sidebar.
            uint32_t vbe = [cv currentVerticalBarEdge];
            if (vbe != BK_VERTICAL_BAR_UNSPECIFIED && fabs(sa.left - sa.right) > 1.0) {
                CGFloat saLead = rtl ? sa.right : sa.left;
                CGFloat saTrail = rtl ? sa.left : sa.right;
                BOOL besideSplitSidebar = bk_canvas_in_expanded_split_secondary(cv);
                if (vbe == BK_VERTICAL_BAR_LEADING && saLead > 40.0 && !besideSplitSidebar) {
                    lead = 0.0f;
                } else if (vbe == BK_VERTICAL_BAR_TRAILING && saTrail > 40.0) {
                    trail = 0.0f;
                }
            }
        }
    }
    if (out_leading) *out_leading = lead;
    if (out_trailing) *out_trailing = trail;
}

static uint32_t bk_pack_uicolor(UIColor *c, UITraitCollection *tc) {
    if (!c) return 0xFF0088FFu;
    UIColor *res = tc ? [c resolvedColorWithTraitCollection:tc] : c;
    CGFloat r = 0, g = 0, b = 0, a = 1;
    if (![res getRed:&r green:&g blue:&b alpha:&a]) {
        CGFloat w = 0;
        if ([res getWhite:&w alpha:&a]) { r = w; g = w; b = w; }
    }
    uint32_t ua = (uint32_t)llround(fmax(0.0, fmin(1.0, a)) * 255.0);
    uint32_t ur = (uint32_t)llround(fmax(0.0, fmin(1.0, r)) * 255.0);
    uint32_t ug = (uint32_t)llround(fmax(0.0, fmin(1.0, g)) * 255.0);
    uint32_t ub = (uint32_t)llround(fmax(0.0, fmin(1.0, b)) * 255.0);
    return (ua << 24) | (ur << 16) | (ug << 8) | ub;
}

void bk_get_system_colors(uint64_t handle, uint32_t is_light, uint32_t high_contrast, BkSystemColors *out_colors) {
    if (!out_colors) return;
    @autoreleasepool {
        BkWindowSlot *slot = bk_slot_get(handle);
        BKIOSCanvasView *activeCanvas = (slot && slot->canvas) ? [slot->canvas activeSurfaceCanvas] : nil;
        UITraitCollection *base = activeCanvas
            ? activeCanvas.traitCollection
            : [UITraitCollection currentTraitCollection];
        UIUserInterfaceStyle style = is_light ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
        UIAccessibilityContrast contrast = high_contrast ? UIAccessibilityContrastHigh : UIAccessibilityContrastNormal;
        UITraitCollection *tc = [base traitCollectionByModifyingTraits:^(id<UIMutableTraits> mt) {
            mt.userInterfaceStyle = style;
            mt.accessibilityContrast = contrast;
        }];
        UIColor *groupedPageBg = nil;
        UIColor *groupedCardBg = nil;
        bk_resolve_grouped_colors(activeCanvas, tc, is_light != 0u, &groupedPageBg, &groupedCardBg);
        out_colors->blue = bk_pack_uicolor([UIColor systemBlueColor], tc);
        out_colors->red = bk_pack_uicolor([UIColor systemRedColor], tc);
        out_colors->orange = bk_pack_uicolor([UIColor systemOrangeColor], tc);
        out_colors->yellow = bk_pack_uicolor([UIColor systemYellowColor], tc);
        out_colors->green = bk_pack_uicolor([UIColor systemGreenColor], tc);
        out_colors->mint = bk_pack_uicolor([UIColor systemMintColor], tc);
        out_colors->teal = bk_pack_uicolor([UIColor systemTealColor], tc);
        out_colors->cyan = bk_pack_uicolor([UIColor systemCyanColor], tc);
        out_colors->indigo = bk_pack_uicolor([UIColor systemIndigoColor], tc);
        out_colors->purple = bk_pack_uicolor([UIColor systemPurpleColor], tc);
        out_colors->pink = bk_pack_uicolor([UIColor systemPinkColor], tc);
        out_colors->brown = bk_pack_uicolor([UIColor systemBrownColor], tc);
        out_colors->gray = bk_pack_uicolor([UIColor systemGrayColor], tc);
        out_colors->gray2 = bk_pack_uicolor([UIColor systemGray2Color], tc);
        out_colors->gray3 = bk_pack_uicolor([UIColor systemGray3Color], tc);
        out_colors->gray4 = bk_pack_uicolor([UIColor systemGray4Color], tc);
        out_colors->gray5 = bk_pack_uicolor([UIColor systemGray5Color], tc);
        out_colors->gray6 = bk_pack_uicolor([UIColor systemGray6Color], tc);
        out_colors->label = bk_pack_uicolor([UIColor labelColor], tc);
        out_colors->secondary_label = bk_pack_uicolor([UIColor secondaryLabelColor], tc);
        out_colors->tertiary_label = bk_pack_uicolor([UIColor tertiaryLabelColor], tc);
        out_colors->bg = bk_pack_uicolor([UIColor systemBackgroundColor], tc);
        out_colors->secondary_bg = bk_pack_uicolor([UIColor secondarySystemBackgroundColor], tc);
        out_colors->grouped_bg = bk_pack_uicolor(groupedPageBg, nil);
        out_colors->secondary_grouped_bg = bk_pack_uicolor(groupedCardBg, nil);
        out_colors->separator = bk_pack_uicolor([UIColor separatorColor], tc);
        UIColor *tintCol = (activeCanvas && activeCanvas.tintColor) ? activeCanvas.tintColor : [UIColor systemBlueColor];
        out_colors->selected_content_bg = bk_pack_uicolor(tintCol, tc);
        out_colors->unemphasized_selected_bg = bk_pack_uicolor([UIColor systemFillColor], tc);
        out_colors->alternating_row_bg = bk_pack_uicolor([UIColor secondarySystemBackgroundColor], tc);
        out_colors->selected_control_text = out_colors->label;
        out_colors->alternate_selected_control_text = 0xFFFFFFFFu;
        out_colors->quinary_label = bk_pack_uicolor([UIColor tertiarySystemFillColor], tc);
    }
}


uint32_t bk_mac_popover_sync(uint64_t handle, uint32_t popover_id, uint32_t open,
                             float anchor_x, float anchor_y, float anchor_w, float anchor_h,
                             float content_w, float content_h,
                             uint32_t preferred_edge, uint32_t flags,
                             BkSurfaceInfo *out_info) {
    (void)handle; (void)popover_id; (void)open;
    (void)anchor_x; (void)anchor_y; (void)anchor_w; (void)anchor_h;
    (void)content_w; (void)content_h; (void)preferred_edge; (void)flags;
    if (out_info) memset(out_info, 0, sizeof(BkSurfaceInfo));
    return 0u;
}

uint32_t bk_mac_sheet_sync(uint64_t handle, uint32_t sheet_id, uint32_t open, float form_h,
                           const uint8_t *title, size_t title_len,
                           const uint8_t *confirm, size_t confirm_len, uint32_t flags,
                           BkSurfaceInfo *out_info) {
    (void)handle; (void)sheet_id; (void)open; (void)form_h;
    (void)title; (void)title_len; (void)confirm; (void)confirm_len; (void)flags;
    if (out_info) memset(out_info, 0, sizeof(BkSurfaceInfo));
    return 0u;
}

void bk_mac_toolbar_sync(uint64_t handle,
                         const BkMacToolbarConfig *cfg,
                         const BkMacToolbarItem *items, size_t item_count,
                         const BkContextMenuItem *menu_items, size_t menu_item_count,
                         const uint8_t *strings, size_t strings_len) {
    (void)handle; (void)cfg; (void)items; (void)item_count;
    (void)menu_items; (void)menu_item_count; (void)strings; (void)strings_len;
}

void bk_mac_toolbar_layout(uint64_t handle, BkMacToolbarLayout *out_layout) {
    (void)handle;
    if (out_layout) memset(out_layout, 0, sizeof(BkMacToolbarLayout));
}

uint32_t bk_mac_toolbar_poll_item(uint64_t handle, uint32_t item_id, double *out_value) {
    (void)handle; (void)item_id;
    if (out_value) *out_value = 0.0;
    return 0u;
}

uint32_t bk_mac_toolbar_poll_search(uint64_t handle, uint32_t item_id,
                                    uint32_t *out_flags, uint8_t *out_buf, size_t cap) {
    (void)handle; (void)item_id; (void)out_buf; (void)cap;
    if (out_flags) *out_flags = 0u;
    return 0u;
}

void bk_mac_toolbar_set_search_focus(uint64_t handle, uint32_t item_id, uint32_t focused) {
    (void)handle; (void)item_id; (void)focused;
}

void bk_mac_split_sync(uint64_t handle, const BkMacSplitConfig *cfg,
                       const uint8_t *strings, size_t strings_len) {
    (void)handle; (void)cfg; (void)strings; (void)strings_len;
}

void bk_mac_split_layout(uint64_t handle, BkMacSplitLayout *out_layout) {
    (void)handle;
    if (out_layout) memset(out_layout, 0, sizeof(BkMacSplitLayout));
}

void bk_mac_sidebar_sync(uint64_t handle,
                         const BkMacSidebarConfig *cfg,
                         const BkMacSidebarItem *items, size_t item_count,
                         const BkContextMenuItem *menu_items, size_t menu_item_count,
                         const uint8_t *strings, size_t strings_len) {
    (void)handle; (void)cfg; (void)items; (void)item_count;
    (void)menu_items; (void)menu_item_count; (void)strings; (void)strings_len;
}

void bk_mac_sidebar_poll(uint64_t handle, BkMacSidebarPoll *out_poll) {
    (void)handle;
    if (out_poll) memset(out_poll, 0, sizeof(BkMacSidebarPoll));
}

void bk_mac_page_keys(uint64_t handle, uint32_t scroll_id) { (void)handle; (void)scroll_id; }
void bk_mac_keys_move(uint64_t handle, uint32_t to) { (void)handle; (void)to; }
void bk_mac_split_toggle_sidebar(uint64_t handle) { (void)handle; }
void bk_mac_split_toggle_inspector(uint64_t handle) { (void)handle; }
void bk_mac_split_set_open(uint64_t handle, int32_t sidebar_open, int32_t inspector_open, uint32_t animated) {
    (void)handle; (void)sidebar_open; (void)inspector_open; (void)animated;
}

void bk_native_swipe_rows_sync(uint64_t handle,
                               const BkNativeSwipeRow *rows, size_t row_count,
                               const BkNativeSwipeAction *actions, size_t action_count,
                               const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    [cv syncNativeSwipeRows:rows count:row_count actions:actions actionCount:action_count strings:strings stringsLen:strings_len];
}

uint32_t bk_native_swipe_poll(uint64_t handle, uint32_t row_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return 0u;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    return [cv pollNativeSwipeAction:row_id];
}

uint32_t bk_native_swipe_is_held(uint64_t handle, uint32_t row_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return 0u;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    return [cv isNativeSwipeRowHeld:row_id] ? 1u : 0u;
}

void bk_native_reorder_sync(uint64_t handle, const BkNativeReorderRow *rows, size_t count) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    [cv syncNativeReorderRows:rows count:count];
}

uint32_t bk_mac_begin_row_reorder_drag(uint64_t handle, uint32_t col_id_hash, uint32_t from_index, uint32_t lifted_count,
                                       const BkReorderArea *area, size_t area_count,
                                       const BkReorderDragRow *rows, size_t row_count,
                                       const BkFrameHeader *hdr,
                                       const BkUIInstance *ui, size_t ui_count,
                                       const BkCardInstance *cards, size_t card_count,
                                       const BkGlyphInstance *glyphs, size_t glyph_count) {
    (void)handle; (void)col_id_hash; (void)from_index; (void)lifted_count; (void)area; (void)area_count; (void)rows; (void)row_count;
    (void)hdr; (void)ui; (void)ui_count; (void)cards; (void)card_count; (void)glyphs; (void)glyph_count;
    return 0u;
}

void bk_mac_track_row_reorder_drag(uint64_t handle, const BkReorderArea *area, size_t area_count) {
    (void)handle; (void)area; (void)area_count;
}

void bk_mac_set_reorder_edges(uint64_t handle, uint32_t first, const double *edges, size_t count) {
    (void)handle; (void)first; (void)edges; (void)count;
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
    [slot->canvas requestDisplayLinkWake:YES];
    [slot->canvas runBackgroundTick];
}
