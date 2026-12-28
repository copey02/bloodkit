
- (uint32_t)scrollTilesBegin:(uint32_t)scrollId
                  contentGen:(uint64_t)contentGen
                     tileWPt:(float)tileWPt
                     tileHPt:(float)tileHPt
                       flags:(uint32_t)flags
                     outReqs:(BkScrollTileRequest *)outReqs
                     maxReqs:(uint32_t)maxReqs {
    BKIOSHostedScrollEntry *e = _hostedScrolls[@(scrollId)];
    if (!e || !e.scrollView) return 0u;
    BKIOSHostedScrollView *sv = e.scrollView;
    if (!e.tileContainer) {
        UIView *tc = [[UIView alloc] initWithFrame:CGRectMake(0, 0, fmax(1.0, sv.contentSize.width), fmax(1.0, sv.contentSize.height))];
        tc.backgroundColor = [UIColor clearColor];
        tc.opaque = NO;
        tc.userInteractionEnabled = NO;
        tc.isAccessibilityElement = NO;
        tc.accessibilityElementsHidden = YES;
        tc.clipsToBounds = NO;
        [sv insertSubview:tc atIndex:0];
        e.tileContainer = tc;
    } else {
        CGRect wantF = CGRectMake(0, 0, fmax(1.0, sv.contentSize.width), fmax(1.0, sv.contentSize.height));
        if (fabs(e.tileContainer.frame.size.width - wantF.size.width) > 0.5 ||
            fabs(e.tileContainer.frame.size.height - wantF.size.height) > 0.5) {
            e.tileContainer.frame = wantF;
        }
    }
    if (!e.tilePool) {
        e.tilePool = [[BKTiledScrollPool alloc] initWithContainerLayer:e.tileContainer.layer];
        e.tilePool.spreadsPrefetch = YES;
    } else {
        [e.tilePool setContainerLayer:e.tileContainer.layer];
    }
    // A page that is about to come back is not in the window yet.
    CGFloat sc = self.window ? self.window.screen.scale : (_masterCanvas ? _masterCanvas.traitCollection.displayScale : 0.0);
    if (sc < 1.0) sc = 2.0;
    CGRect visR = CGRectMake(sv.contentOffset.x, sv.contentOffset.y, sv.bounds.size.width, sv.bounds.size.height);
    double from = bk_scroll_log_tiles_from();
    uint32_t n = [e.tilePool beginPassForVisibleRect:visR
                                         contentSize:sv.contentSize
                                               scale:sc
                                                velX:0.0f
                                                velY:e.velocityY
                                          contentGen:contentGen
                                             tileWPt:tileWPt
                                             tileHPt:tileHPt
                                               flags:flags
                                             outReqs:outReqs
                                             maxReqs:maxReqs];
    bk_scroll_log_tiles_to(from);
    return n;
}

- (uint32_t)scrollTileCommit:(uint32_t)scrollId
                      engine:(BkMetalEngine *)eng
                       tileX:(int32_t)tileX
                       tileY:(int32_t)tileY
                  contentGen:(uint64_t)contentGen
                      header:(const BkFrameHeader *)hdr
                          ui:(const BkUIInstance *)ui uiCount:(size_t)uiCount
                       cards:(const BkCardInstance *)cards cardCount:(size_t)cardCount
                      glyphs:(const BkGlyphInstance *)glyphs glyphCount:(size_t)glyphCount
                     cutouts:(const BkCutoutUniforms *)cutouts cutoutCount:(size_t)cutoutCount {
    BKIOSHostedScrollEntry *e = _hostedScrolls[@(scrollId)];
    if (!e || !e.tilePool) return 0u;
    double from = bk_scroll_log_tiles_from();
    uint32_t ok = [e.tilePool commitTileWithEngine:eng
                                             tileX:tileX
                                             tileY:tileY
                                        contentGen:contentGen
                                            header:hdr
                                                ui:ui uiCount:uiCount
                                             cards:cards cardCount:cardCount
                                            glyphs:glyphs glyphCount:glyphCount
                                           cutouts:cutouts cutoutCount:cutoutCount];
    bk_scroll_log_tiles_to(from);
    return ok;
}

- (void)scrollTilesInvalidateRange:(uint32_t)scrollId y0:(float)y0 y1:(float)y1 {
    BKIOSHostedScrollEntry *e = _hostedScrolls[@(scrollId)];
    if (e && e.tilePool) [e.tilePool invalidateRangeY0:y0 y1:y1];
}

- (void)scrollTilesEnd:(uint32_t)scrollId {
    BKIOSHostedScrollEntry *e = _hostedScrolls[@(scrollId)];
    double from = bk_scroll_log_tiles_from();
    if (e && e.tilePool) [e.tilePool endPass];
    bk_scroll_log_tiles_to(from);
}

- (BOOL)bkTiledBgOnly { return _tiledBgOnly; }

/// Keeps UIKit's idea of light and dark in step with the page just drawn, so hold menus, the bars, the status
/// bar and UIScrollEdgeEffect match it from its first frame, even on a dark page in a light app.
- (void)adoptPageStyle:(BOOL)light {
    UIUserInterfaceStyle style = light ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    if (self.overrideUserInterfaceStyle != style) self.overrideUserInterfaceStyle = style;
    if (!_tiledBgOnly && self.opaque) {
        UITraitCollection *baseTC = self.traitCollection;
        UIAccessibilityContrast contrast = baseTC.accessibilityContrast;
        UIUserInterfaceLevel level = baseTC.userInterfaceLevel;
        if (!_hasCachedPageBg ||
            _cachedPageBgStyle != style ||
            _cachedPageBgContrast != contrast ||
            _cachedPageBgLevel != level ||
            !_cachedPageBgOpaque) {
            // Resolve against self.traitCollection with style replaced so elevated sheet levels
            // (dark sheet = 28,28,30) and High Contrast are preserved, as a concrete sRGB color
            // so the plain backing CALayer matches tiled mode on Catalyst split sidebars.
            UITraitCollection *tc = [baseTC traitCollectionByModifyingTraits:^(id<UIMutableTraits> mutableTraits) {
                mutableTraits.userInterfaceStyle = style;
            }];
            CGFloat r = light ? 1.0 : 0.0, g = light ? 1.0 : 0.0, b = light ? 1.0 : 0.0, a = 1.0;
            [[[UIColor systemBackgroundColor] resolvedColorWithTraitCollection:tc] getRed:&r green:&g blue:&b alpha:&a];
            self.backgroundColor = [UIColor colorWithRed:r green:g blue:b alpha:a];
            _hasCachedPageBg = YES;
            _cachedPageBgStyle = style;
            _cachedPageBgContrast = contrast;
            _cachedPageBgLevel = level;
            _cachedPageBgOpaque = YES;
        }
    }
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    uint32_t wantSB = light ? 2u : 1u;
    if (slot && slot->status_bar_style == 0u && slot->inferred_status_bar_style != wantSB) {
        slot->inferred_status_bar_style = wantSB;
        [slot->window.rootViewController setNeedsStatusBarAppearanceUpdate];
    }
    if (_isSubSurface && [_bkOwnerVC isKindOfClass:[BKIOSNavPageViewController class]]) {
        BKIOSNavPageViewController *page = (BKIOSNavPageViewController *)_bkOwnerVC;
        if (page.overrideUserInterfaceStyle != style) page.overrideUserInterfaceStyle = style;
        UINavigationController *nav = page.navigationController;
        if (nav && nav.topViewController == page) bk_apply_nav_user_interface_style(nav, style);
    }
}

- (void)setTiledBgOnly:(BOOL)active scrollId:(uint32_t)scrollId color:(UIColor *)bg {
    if (active) {
        _tiledBgOnly = YES;
        _tilesDropped = NO;
        _hasCachedPageBg = NO;
        _tiledLastBoundsSz = self.bounds.size;
        BkWindowSlot *slot = bk_slot_get(self.bkHandle);
        CGFloat sc = self.traitCollection.displayScale;
        if (sc < 1.0 && self.window) sc = self.window.screen.scale;
        if (sc < 1.0 && slot) sc = (slot->backing_scale >= 1.0f ? slot->backing_scale : 2.0);
        if (sc < 1.0) sc = 2.0;
        _tiledLastScale = sc;
        if (bg) {
            self.backgroundColor = bg;
            CGFloat rr = 0.0, gg = 0.0, bb = 0.0, aa = 1.0;
            [bg getRed:&rr green:&gg blue:&bb alpha:&aa];
            [self adoptPageStyle:(rr * 0.299 + gg * 0.587 + bb * 0.114) > 0.5];
        }
        // What the page drew before the tiles covered it is gone: its glass, and the frame hold menus lift rows from.
        [self syncGlassRegions:NULL count:0];
        _hasLastScene = NO;
        self.bkNeedsDraw = NO;
        self.bkHasPresentedFrame = YES;
        if (slot) bk_metal_rest_layer(slot->metal, self.metalLayer, bg.CGColor);
        BKIOSHostedScrollEntry *e = (scrollId != 0u) ? _hostedScrolls[@(scrollId)] : nil;
        if (e && e.scrollView && bg) {
            CGFloat alpha = 1.0;
            [bg getRed:NULL green:NULL blue:NULL alpha:&alpha];
            e.scrollView.backgroundColor = bg;
            e.scrollView.opaque = (alpha >= 0.999);
        }
    } else if (_tiledBgOnly) {
        _tiledBgOnly = NO;
        _tilesDropped = NO;
        _hasCachedPageBg = NO;
        self.backgroundColor = self.opaque ? [UIColor systemBackgroundColor] : [UIColor clearColor];
        for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
            if (e.scrollView) {
                e.scrollView.backgroundColor = [UIColor clearColor];
                e.scrollView.opaque = NO;
            }
        }
    }
}

- (void)setNativeScrollOffset:(uint32_t)scrollId offsetX:(double)ox offsetY:(double)oy animated:(BOOL)animated {
    BKIOSHostedScrollEntry *e = _hostedScrolls[@(scrollId)];
    if (!e || !e.scrollView) return;
    BKIOSHostedScrollView *sv = e.scrollView;
    double baseL = e.usesAutoInset ? (double)sv.adjustedContentInset.left : (double)sv.contentInset.left;
    // The top of a page that loads is where its spinner shows
    double baseT = oy <= 0.0 ? -(double)bk_hosted_scroll_top_offset(e) : (double)bk_hosted_scroll_top(e);
    CGPoint targetPt = CGPointMake((CGFloat)(ox - baseL), (CGFloat)(oy - baseT));
    e.goesToTop = animated && oy <= 0.0 && fabs(sv.contentOffset.y - targetPt.y) > 0.5;
    if (animated) {
        BKIOSHostedScrollView *animSv = sv;
        __weak typeof(self) weakSelf = self;
        e.pendingScrollAnimUntil = CACurrentMediaTime() + 0.65;
        bk_scroll_log_begin(scrollId, self.metalLayer, self.window, e.tilePool ? sv : nil);
        bk_after_frame(^{
            [animSv setContentOffset:targetPt animated:YES];
            [weakSelf requestDisplayLinkWake:YES];
        });
    } else {
        e.lastOffsetY = oy; // a jump is no speed
        sv.contentOffset = targetPt;
        e.pendingScrollAnimUntil = CACurrentMediaTime() + 0.12;
    }
    e.lastOffsetY = oy;
    e.lastOffsetTime = CACurrentMediaTime();
    [self requestDisplayLinkWake:YES];
}

- (void)syncHostedBars:(const BkHostedBarsConfig *)cfg
                levels:(const BkHostedNavLevel *)levels levelCount:(size_t)levelCount
               buttons:(const BkHostedBarButton *)buttons buttonCount:(size_t)buttonCount
             menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
                  tabs:(const BkHostedTabItem *)tabs tabCount:(size_t)tabCount
               strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    if (!cfg) return;
    UIViewController *root = self.bkRootViewController;
    if (!root && [self.nextResponder isKindOfClass:[UIViewController class]]) {
        root = (UIViewController *)self.nextResponder;
    }
    if (!root) return;
    if (!_hostedBars) {
        BOOL wantAny = ((cfg->nav_flags & BK_HNAV_ENABLED) != 0u) || ((cfg->tab_flags & BK_HTAB_ENABLED) != 0u);
        if (!wantAny && !(tabCount == 1 && tabs[0].owner_token)) return;
        _hostedBars = [[BKIOSHostedBarsManager alloc] initWithCanvas:self rootVC:root];
    }
    [_hostedBars syncWithConfig:cfg
                         levels:levels levelCount:levelCount
                        buttons:buttons buttonCount:buttonCount
                      menuItems:menuItems menuItemCount:menuItemCount
                           tabs:tabs tabCount:tabCount
                        strings:strings stringsLen:stringsLen];
    bk_notice_sync(bk_slot_get(self.bkHandle));
}

- (void)syncSheetHostedBars:(BKIOSHostedSheetVC *)svc
                        cfg:(const BkHostedBarsConfig *)cfg
                     levels:(const BkHostedNavLevel *)levels levelCount:(size_t)levelCount
                    buttons:(const BkHostedBarButton *)buttons buttonCount:(size_t)buttonCount
                  menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
                    strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    if (!svc || !cfg) return;
    UIViewController *root = self.bkRootViewController;
    if (!root && [self.nextResponder isKindOfClass:[UIViewController class]]) {
        root = (UIViewController *)self.nextResponder;
    }
    if (!_hostedBars && root) {
        _hostedBars = [[BKIOSHostedBarsManager alloc] initWithCanvas:self rootVC:root];
    }
    [_hostedBars syncSheetNavBar:svc
                             cfg:cfg
                          levels:levels levelCount:levelCount
                         buttons:buttons buttonCount:buttonCount
                       menuItems:menuItems menuItemCount:menuItemCount
                         strings:strings stringsLen:stringsLen];
}

- (void)getHostedBarsLayout:(BkHostedBarsLayout *)outLayout {
    if (!outLayout) return;
    BKIOSCanvasView *active = [self activeSurfaceCanvas];
    if (active && active.isSubSurface && [active.bkOwnerVC isKindOfClass:[BKIOSHostedSheetVC class]]) {
        BKIOSHostedSheetVC *svc = (BKIOSHostedSheetVC *)active.bkOwnerVC;
        memset(outLayout, 0, sizeof(BkHostedBarsLayout));
        UIEdgeInsets sa = active.safeAreaInsets;
        outLayout->safe_top = (float)sa.top;
        outLayout->safe_left = (float)sa.left;
        outLayout->safe_bottom = (float)sa.bottom;
        outLayout->safe_right = (float)sa.right;
        outLayout->hosted_nav_active = svc.bkHasNavBar ? 1u : 0u;
        float navB = (float)sa.top;
        if (svc.bkHasNavBar && svc.bkSheetNav && !svc.bkSheetNav.navigationBarHidden) {
            float bh = (float)svc.bkSheetNav.navigationBar.frame.size.height;
            if (bh > navB) navB = bh;
        }
        outLayout->nav_bar_bottom_y = navB;
        outLayout->nav_resting_top_y = navB;
        return;
    }
    BKIOSHostedScrollEntry *primary = _primaryEdgeScroll ? [self hostedScrollEntryForScrollView:_primaryEdgeScroll] : nil;
    if (_hostedBars) {
        [_hostedBars fillLayout:outLayout primaryScroll:primary];
    } else {
        memset(outLayout, 0, sizeof(BkHostedBarsLayout));
        UIEdgeInsets sa = self.safeAreaInsets;
        outLayout->safe_top = (float)sa.top;
        outLayout->safe_left = (float)sa.left;
        outLayout->safe_bottom = (float)sa.bottom;
        outLayout->safe_right = (float)sa.right;
        outLayout->nav_bar_bottom_y = (float)sa.top;
        outLayout->nav_resting_top_y = (float)sa.top;
    }
}
