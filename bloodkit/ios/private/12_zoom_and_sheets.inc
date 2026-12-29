
- (uint32_t)activeZoomSourceId {
    return _activeZoomSourceId;
}

- (void)registerOutgoingZoom:(BKIOSZoomHandle *)zh {
    if (!zh) return;
    if (!_outgoingZooms) _outgoingZooms = [NSMutableArray array];
    zh.sourceCanvas = self;
    zh.active = YES;
    if (!zh.fromAccessory && !zh.sourceView && zh.sourceVisible && !CGRectIsEmpty(zh.liveRect)) {
        BKIOSZoomSourceView *sv = [[BKIOSZoomSourceView alloc] initWithFrame:zh.liveRect];
        sv.layer.cornerRadius = zh.cornerRadius;
        sv.image = [self snapshotPreviewImageForRect:zh.liveRect];
        [self addSubview:sv];
        zh.sourceView = sv;
    }
    if (![_outgoingZooms containsObject:zh]) {
        [_outgoingZooms addObject:zh];
    }
    if (!zh.fromAccessory) {
        _activeZoomSourceId = zh.sourceId;
    }
    [self requestDisplayLinkWake:YES];
}

- (void)setIncomingZoomAlignmentRect:(CGRect)rect {
    BKIOSZoomHandle *zh = nil;
    if ([_bkOwnerVC isKindOfClass:[BKIOSNavPageViewController class]]) {
        zh = ((BKIOSNavPageViewController *)_bkOwnerVC).bkZoomHandle;
    } else if ([_bkOwnerVC isKindOfClass:[BKIOSHostedSheetVC class]]) {
        zh = ((BKIOSHostedSheetVC *)_bkOwnerVC).bkZoomHandle;
    }
    if (!zh) return;
    zh.hasLiveAlign = YES;
    zh.liveAlignRect = (rect.size.width > 0.5 && rect.size.height > 0.5) ? rect : CGRectNull;
}

- (void)updateOutgoingZoomSourceId:(uint32_t)sourceId rect:(CGRect)rect cornerRadius:(CGFloat)cr visible:(BOOL)visible {
    if (!_outgoingZooms || _outgoingZooms.count == 0 || sourceId == 0u) return;
    for (BKIOSZoomHandle *zh in _outgoingZooms) {
        if (zh.sourceId != sourceId) continue;
        zh.liveRect = rect;
        zh.cornerRadius = fmax(0.0, cr);
        zh.sourceVisible = visible && !CGRectIsEmpty(rect);
        if (zh.sourceView && zh.sourceView.superview == self && zh.sourceVisible) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            if (!CGRectEqualToRect(zh.sourceView.frame, rect)) zh.sourceView.frame = rect;
            if (fabs(zh.sourceView.layer.cornerRadius - zh.cornerRadius) > 0.1) {
                zh.sourceView.layer.cornerRadius = zh.cornerRadius;
            }
            [CATransaction commit];
        }
    }
}

- (void)syncZoomHandle:(BKIOSZoomHandle *)zh sourceId:(uint32_t)sourceId rect:(CGRect)rect cornerRadius:(CGFloat)cr
              hasAlign:(BOOL)hasAlign alignRect:(CGRect)alignRect dismissDisabled:(BOOL)dismissDisabled {
    if (!zh) return;
    BOOL idChanged = (sourceId != 0u && sourceId != zh.sourceId);
    zh.hasAlignRect = hasAlign;
    zh.alignRect = alignRect;
    zh.dismissDisabled = dismissDisabled;
    if (idChanged) {
        zh.sourceId = sourceId;
        if (_outgoingZooms.lastObject == zh) _activeZoomSourceId = sourceId;
    }
    BOOL cfgMoved = idChanged || !CGRectEqualToRect(rect, zh.lastCfgRect);
    if (cfgMoved) {
        zh.lastCfgRect = rect;
        BOOL vis = !CGRectIsEmpty(rect) && CGRectIntersectsRect(rect, self.bounds);
        zh.liveRect = rect;
        zh.cornerRadius = fmax(0.0, cr);
        zh.sourceVisible = vis;
        if (zh.sourceView && vis) {
            if (idChanged) {
                UIImage *snap = [self snapshotPreviewImageForRect:rect];
                if (snap) zh.sourceView.image = snap;
            }
            if (zh.sourceView.superview == self) {
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                if (!CGRectEqualToRect(zh.sourceView.frame, rect)) zh.sourceView.frame = rect;
                if (fabs(zh.sourceView.layer.cornerRadius - zh.cornerRadius) > 0.1) {
                    zh.sourceView.layer.cornerRadius = zh.cornerRadius;
                }
                [CATransaction commit];
            }
        }
    }
    if (idChanged) [self requestDisplayLinkWake:YES];
}

- (void)releaseOutgoingZoom:(BKIOSZoomHandle *)zh {
    if (!zh) return;
    zh.active = NO;
    if (zh.sourceView) {
        [zh.sourceView removeFromSuperview];
        zh.sourceView = nil;
    }
    [_outgoingZooms removeObject:zh];
    _activeZoomSourceId = _outgoingZooms.lastObject ? _outgoingZooms.lastObject.sourceId : 0u;
    [self requestDisplayLinkWake:YES];
}

#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 180000
- (UIViewControllerTransition *)makeZoomTransitionForHandle:(BKIOSZoomHandle *)zh API_AVAILABLE(ios(18.0)) {
    UIZoomTransitionOptions *opts = [[UIZoomTransitionOptions alloc] init];
    if (zh.dimBlur && [self allowsBlur]) {
        opts.dimmingVisualEffect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
    }
    if (zh.dimmingAlpha >= 0.0f) {
        opts.dimmingColor = [UIColor colorWithWhite:0.0 alpha:(CGFloat)zh.dimmingAlpha];
    }
    __weak BKIOSZoomHandle *weakH = zh;
    opts.interactiveDismissShouldBegin = ^BOOL(UIZoomTransitionInteractionContext *ictx) {
        BKIOSZoomHandle *h = weakH;
        if (h && h.dismissDisabled) return NO;
        return ictx.willBegin;
    };
    opts.alignmentRectProvider = ^CGRect(UIZoomTransitionAlignmentRectContext *actx) {
        (void)actx;
        BKIOSZoomHandle *h = weakH;
        if (!h) return CGRectNull;
        if (h.hasLiveAlign) {
            return CGRectIsEmpty(h.liveAlignRect) ? CGRectNull : h.liveAlignRect;
        }
        if (!h.hasAlignRect || CGRectIsEmpty(h.alignRect)) return CGRectNull;
        return h.alignRect;
    };
    return [UIViewControllerTransition zoomWithOptions:opts sourceViewProvider:^UIView *(UIZoomTransitionSourceViewProviderContext *sctx) {
        UIViewController *target = sctx.zoomedViewController;
        if ([target isKindOfClass:UINavigationController.class]) {
            target = ((UINavigationController *)target).viewControllers.firstObject;
        }
        BKIOSZoomHandle *h = weakH;
        if ([target isKindOfClass:BKIOSHostedSheetVC.class]) h = ((BKIOSHostedSheetVC *)target).bkZoomHandle;
        if ([target isKindOfClass:BKIOSNavPageViewController.class]) h = ((BKIOSNavPageViewController *)target).bkZoomHandle;
        if (!h || !h.sourceCanvas) return nil;
        if (h.fromAccessory) {
            BKIOSCanvasView *master = h.sourceCanvas.isSubSurface ? h.sourceCanvas.masterCanvas : h.sourceCanvas;
            UIView *accView = (master && master.hostedBars) ? [master.hostedBars accessoryZoomSourceView] : nil;
            if (accView && accView.window && !accView.hidden &&
                accView.bounds.size.width > 1.0 && accView.bounds.size.height > 1.0) {
                return accView;
            }
            return nil;
        }
        BKIOSCanvasView *src = h.sourceCanvas;
        if (!h.sourceVisible || CGRectIsEmpty(h.liveRect) || !CGRectIntersectsRect(h.liveRect, src.bounds)) {
            return nil;
        }
        if (!h.sourceView) {
            BKIOSZoomSourceView *sv = [[BKIOSZoomSourceView alloc] initWithFrame:h.liveRect];
            sv.layer.cornerRadius = h.cornerRadius;
            sv.image = [src snapshotPreviewImageForRect:h.liveRect];
            [src addSubview:sv];
            h.sourceView = sv;
        } else {
            if (h.sourceView.superview == nil) {
                [src addSubview:h.sourceView];
            }
            if (h.sourceView.superview == src) {
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                h.sourceView.frame = h.liveRect;
                h.sourceView.layer.cornerRadius = h.cornerRadius;
                h.sourceView.alpha = 1.0;
                [CATransaction commit];
            }
        }
        [src requestDisplayLinkWake:YES];
        return h.sourceView;
    }];
}
#endif

- (BOOL)canPresentSheet:(BKIOSHostedSheetVC *)sheet from:(UIViewController *)presenter {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    NSNumber *key = @(sheet.bkSheetId);
    if (!slot || slot->canvas != self || _hostedSheets[key] != sheet || sheet.bkSheetNav.presentingViewController) return NO;
    if (presenter.viewIfLoaded.window && !presenter.presentedViewController && !presenter.isBeingDismissed && !_closingSheets.count) return YES;

    // The presenter changed during the draw. A detached page in the registry
    // would prevent a later draw from trying again with the current presenter.
    [_hostedSheets removeObjectForKey:key];
    [self unregisterSubSurface:sheet.bkSurfaceCanvas.bkSurfaceId];
    [self requestDisplayLinkWake:YES];
    return NO;
}

// When a sheet and its cover both change, dismiss them from the top down.
// Only the outgoing pages wait here. The next draw supplies the latest plan.
- (void)dismissNextHostedSheet {
    BKIOSHostedSheetVC *sheet = _closingSheets.firstObject;
    if (!sheet) return;
    UIViewController *nav = sheet.bkSheetNav;
    __weak typeof(self) weakSelf = self;
    if (nav.isBeingPresented || nav.isBeingDismissed) {
        // A pull may yet be cancelled. UIKit can run the completion even if it
        // declines the animation, so let just one of these paths resume the queue.
        dispatch_block_t retry = ^{
            BKIOSCanvasView *master = weakSelf;
            if (master && master->_closingSheets.firstObject == sheet) [master dismissNextHostedSheet];
        };
        __block BOOL queued = NO;
        queued = [nav.transitionCoordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
            (void)ctx;
            if (queued) dispatch_async(dispatch_get_main_queue(), retry);
        }];
        if (!queued) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 60), dispatch_get_main_queue(), retry);
        return;
    }
    BKIOSZoomHandle *zoom = sheet.bkZoomHandle;
    sheet.bkZoomHandle = nil;
    dispatch_block_t done = ^{
        [sheet restoreModalHiddenView];
        if (zoom) [zoom.sourceCanvas releaseOutgoingZoom:zoom];
        BKIOSCanvasView *master = weakSelf;
        if (!master || master->_closingSheets.firstObject != sheet) return;
        bk_notice_sync(bk_slot_get(master.bkHandle));
        [master->_closingSheets removeObjectAtIndex:0];
        if (master->_closingSheets.count) [master dismissNextHostedSheet];
        else [master requestDisplayLinkWake:YES];
    };
    if (sheet.bkNowPlaying && nav.presentingViewController) {
        [sheet.bkNowPlaying closeThen:^{ [nav.presentingViewController dismissViewControllerAnimated:NO completion:done]; }];
        return;
    }
    // Asked of itself, it would only take away an alert that lies over it.
    if (nav.presentingViewController) {
        [nav.presentingViewController dismissViewControllerAnimated:!bk_reduce_motion_enabled() completion:done];
        bk_notice_sync(bk_slot_get(self.bkHandle)); // off the outgoing page before it slides away
    } else {
        done();
    }
}

- (BKIOSHostedSheetVC *)hostedSheetWithSurface:(uint32_t)surfaceId {
    for (BKIOSHostedSheetVC *s in _hostedSheets.objectEnumerator) if (s.bkSurfaceCanvas.bkSurfaceId == surfaceId) return s;
    return nil;
}

- (BOOL)isDismissingSheet:(uint32_t)sheetId {
    BKIOSHostedSheetVC *sheet = _hostedSheets[@(sheetId)];
    return !sheet.userDismissed && sheet.bkSheetNav.isBeingDismissed;
}

- (uint32_t)syncHostedSheet:(uint32_t)sheetId open:(BOOL)open cfg:(const BkHostedSheetConfig *)cfg outInfo:(BkSurfaceInfo *)outInfo {
    if (outInfo) memset(outInfo, 0, sizeof(BkSurfaceInfo));
    NSNumber *key = @(sheetId);
    BKIOSHostedSheetVC *svc = _hostedSheets[key];

    if (!open) {
        if (svc) {
            if (svc.userDismissed && outInfo) outInfo->flags = BK_SURFACE_DISMISSED;
            [_hostedSheets removeObjectForKey:key];
            if (svc.bkSurfaceCanvas) {
                [self unregisterSubSurface:svc.bkSurfaceCanvas.bkSurfaceId];
            }
            if (svc.bkSheetNav.presentingViewController) {
                if (!_closingSheets) _closingSheets = [NSMutableArray array];
                [_closingSheets addObject:svc];
                if (_closingSheets.count == 1) {
                    __weak typeof(self) weakSelf = self;
                    bk_after_frame(^{ [weakSelf dismissNextHostedSheet]; });
                }
            } else {
                [svc restoreModalHiddenView];
                if (svc.bkZoomHandle.active) [svc.bkZoomHandle.sourceCanvas releaseOutgoingZoom:svc.bkZoomHandle];
                [self requestDisplayLinkWake:YES];
            }
        }
        return 0u;
    }

    if (svc && svc.userDismissed) {
        [_hostedSheets removeObjectForKey:key];
        [svc restoreModalHiddenView];
        if (svc.bkZoomHandle && svc.bkZoomHandle.sourceCanvas) {
            [svc.bkZoomHandle.sourceCanvas releaseOutgoingZoom:svc.bkZoomHandle];
            svc.bkZoomHandle = nil;
        }
        if (svc.bkSurfaceCanvas) {
            [svc.bkSurfaceCanvas fillSurfaceInfo:outInfo visible:NO dismissed:YES detent:svc.currentDetent];
            [self unregisterSubSurface:svc.bkSurfaceCanvas.bkSurfaceId];
        } else if (outInfo) {
            outInfo->flags = BK_SURFACE_DISMISSED;
        }
        return 0u;
    }

    uint32_t flags = cfg ? cfg->flags : (BK_SHEET_DETENT_LARGE | BK_SHEET_GRABBER | BK_SHEET_SCROLL_EXPANDS);
    uint32_t wantDetent = cfg ? cfg->selected_detent : 0u;
    BOOL isLight = (flags & BK_SHEET_LIGHT_MODE) != 0u;
    BOOL disDismiss = (flags & BK_SHEET_DISMISS_DISABLED) != 0u;
    BOOL showGrabber = (flags & BK_SHEET_GRABBER) != 0u;
    BOOL scrollExpands = (flags & BK_SHEET_SCROLL_EXPANDS) != 0u;
    BOOL isFullScreen = (flags & BK_SHEET_FULL_SCREEN) != 0u;
    BOOL isPlayer = isFullScreen && (flags & BK_SHEET_NOW_PLAYING) != 0u;
    if (isPlayer) { flags &= ~(BK_SHEET_LIGHT_MODE | BK_SHEET_ZOOM); isLight = NO; }
    BOOL zoomFromAcc = (flags & BK_SHEET_ZOOM_FROM_ACCESSORY) != 0u;
    BOOL supportsZoom = isFullScreen;
    if (@available(iOS 26.0, *)) supportsZoom = YES;
    BOOL wantZoom = supportsZoom && !isPlayer && (flags & BK_SHEET_ZOOM) != 0u && cfg &&
                    (zoomFromAcc || (cfg->zoom_w > 0.5f && cfg->zoom_h > 0.5f));

    if (!svc) {
        // Dismissals and presentations both wait for the end of the frame.
        // A sheet must wait for the cover that will present it to be attached.
        if (_closingSheets.count) return 0u;
        for (BKIOSHostedSheetVC *other in _hostedSheets.objectEnumerator) {
            // Its presentation completion wakes us without drawing on every frame of the animation.
            if (!other.userDismissed && (!other.bkSheetNav.presentingViewController || other.bkSheetNav.isBeingPresented)) return 0u;
        }
        BkWindowSlot *slot = bk_slot_get(self.bkHandle);
        UIViewController *presenter = bk_top_staying_view_controller(slot);
        if (presenter.presentedViewController || presenter.isBeingPresented || presenter.isBeingDismissed) {
            [self requestDisplayLinkWake:YES];
            return 0u;
        }
        if (!presenter.view.window) return 0u;

        svc = [[BKIOSHostedSheetVC alloc] init];
        svc.bkSheetId = sheetId;
        svc.bkMasterCanvas = self;
        svc.bkIsFullScreen = isFullScreen;
        svc.bkIsPlayer = isPlayer;
        svc.bkSurfaceCanvas = [self createSubSurfaceForOwnerVC:svc];

        // Wrap in a BKIOSNavigationController (bar hidden by default) so calling ios_hosted_bars_sync
        // inside ios_sheet_begin..ios_sheet_end enables a real iOS 27 glass sheet navigation bar
        // without exposing an unused full-screen UIToolbar to accessibility.
        BKIOSNavigationController *sheetNav = [[BKIOSNavigationController alloc] initWithRootViewController:svc];
        sheetNav.navigationBarHidden = YES;
        sheetNav.toolbarHidden = YES;
        sheetNav.view.accessibilityViewIsModal = YES;
        sheetNav.modalPresentationStyle = isFullScreen ? UIModalPresentationFullScreen : UIModalPresentationPageSheet;
        if (isPlayer) {
            // The window stays under it, and shows around the player on its way
            sheetNav.modalPresentationStyle = UIModalPresentationOverFullScreen;
            sheetNav.modalPresentationCapturesStatusBarAppearance = YES;
            sheetNav.view.backgroundColor = UIColor.clearColor;
            sheetNav.view.opaque = NO;
        }
        sheetNav.modalInPresentation = disDismiss;
        sheetNav.overrideUserInterfaceStyle = isLight ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
        sheetNav.presentationController.delegate = svc;
        svc.bkSheetNav = sheetNav;
        svc.overrideUserInterfaceStyle = isLight ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;

        if (!isFullScreen) {
            UISheetPresentationController *sheet = sheetNav.sheetPresentationController;
            if (sheet) {
                sheet.delegate = svc;
                NSMutableArray<UISheetPresentationControllerDetent *> *dets = [NSMutableArray array];
                if ((flags & BK_SHEET_DETENT_MEDIUM) != 0u) [dets addObject:[UISheetPresentationControllerDetent mediumDetent]];
                if ((flags & BK_SHEET_DETENT_LARGE) != 0u || dets.count == 0) [dets addObject:[UISheetPresentationControllerDetent largeDetent]];
                sheet.detents = dets;
                if (wantDetent == 1u && (flags & BK_SHEET_DETENT_MEDIUM) != 0u) {
                    sheet.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierMedium;
                    svc.currentDetent = 1u;
                } else if (wantDetent == 2u) {
                    sheet.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierLarge;
                    svc.currentDetent = 2u;
                } else {
                    svc.currentDetent = ((flags & BK_SHEET_DETENT_MEDIUM) != 0u) ? 1u : 2u;
                }
                svc.lastAppliedDetent = wantDetent;
                sheet.prefersGrabberVisible = showGrabber;
                sheet.prefersScrollingExpandsWhenScrolledToEdge = scrollExpands;
                sheet.prefersEdgeAttachedInCompactHeight = YES;
                // Explicit page sizing: default flipped between iOS 17.4 (YES) and 18+ (NO).
                sheet.prefersPageSizing = YES;
                if (cfg && cfg->corner_radius_pt > 0.5f) {
                    sheet.preferredCornerRadius = cfg->corner_radius_pt;
                }
                BOOL hasMediumDetent = (flags & BK_SHEET_DETENT_MEDIUM) != 0u;
                svc.bkLargestUndimmedMedium = ((flags & BK_SHEET_UNDIMMED_MEDIUM) != 0u) && hasMediumDetent;
                if (svc.bkLargestUndimmedMedium) {
                    sheet.largestUndimmedDetentIdentifier = UISheetPresentationControllerDetentIdentifierMedium;
                }
            }
        } else {
            svc.currentDetent = 2u;
        }

        BKIOSZoomHandle *zh = nil;
        BKIOSCanvasView *srcCv = nil;
        if (wantZoom) {
            srcCv = zoomFromAcc ? self : bk_find_canvas_in_vc(presenter, self);
            zh = [[BKIOSZoomHandle alloc] init];
            zh.sourceCanvas = srcCv;
            zh.fromAccessory = zoomFromAcc;
            zh.sourceId = (cfg->zoom_source_id != 0u) ? cfg->zoom_source_id : (0x7B000000u ^ sheetId);
            zh.liveRect = CGRectMake(cfg->zoom_x, cfg->zoom_y, cfg->zoom_w, cfg->zoom_h);
            zh.lastCfgRect = zh.liveRect;
            zh.cornerRadius = fmax(0.0, (CGFloat)cfg->zoom_corner_radius);
            zh.sourceVisible = YES;
            zh.hasAlignRect = ((flags & BK_SHEET_ZOOM_ALIGN) != 0u) && cfg->align_w > 0.5f && cfg->align_h > 0.5f;
            zh.alignRect = zh.hasAlignRect ? CGRectMake(cfg->align_x, cfg->align_y, cfg->align_w, cfg->align_h) : CGRectNull;
            zh.dimBlur = (flags & BK_SHEET_ZOOM_DIM_BLUR) != 0u;
            zh.dimmingAlpha = cfg->dimming_alpha;
            zh.dismissDisabled = disDismiss;
            svc.bkZoomHandle = zh;
        }

        svc.lastFlags = flags;
        _hostedSheets[key] = svc;

        // Pre-size canvas before first frame so frame 0 renders immediately with zero blank flash!
        // Use live presenter window size (not detached master bounds, which may be stale if rotated while a cover is open).
        CGSize winSz = (presenter.view.window && presenter.view.window.bounds.size.width > 1.0)
            ? presenter.view.window.bounds.size
            : self.bounds.size;
        CGFloat estW = isFullScreen ? winSz.width : ((winSz.width > 640.0) ? fmin(540.0, winSz.width) : winSz.width);
        CGFloat estH = isFullScreen ? winSz.height : ((svc.currentDetent == 1u) ? (winSz.height * 0.50) : (winSz.height * 0.92));
        svc.bkSurfaceCanvas.frame = CGRectMake(0, 0, fmax(1.0, estW), fmax(1.0, estH));
        [svc.bkSurfaceCanvas updateSubSurfaceDrawableMetrics];

        BOOL anim = !isPlayer && !bk_reduce_motion_enabled();
        __weak typeof(self) weakSelf = self;
        bk_after_frame(^{
            BKIOSCanvasView *master = weakSelf;
            if ([master canPresentSheet:svc from:presenter]) {
                if (svc.bkSurfaceCanvas && (!svc.bkSurfaceCanvas.bkHasPresentedFrame || svc.bkHeaderCameLate)) {
                    svc.bkHeaderCameLate = NO;
                    [master runPreTransitionDrawPass];
                    // That draw can close the sheet or reopen its ID with a different controller.
                    if (![master canPresentSheet:svc from:presenter]) return;
                }
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 180000
                if (@available(iOS 18.0, *)) {
                    if (zh && srcCv) {
                        [srcCv registerOutgoingZoom:zh];
                        sheetNav.preferredTransition = [srcCv makeZoomTransitionForHandle:zh];
                    }
                }
#endif
                svc.bkPresenterView = presenter.view;
                BOOL isModalSheet = isFullScreen || !svc.bkLargestUndimmedMedium || svc.currentDetent > 1u;
                if (isModalSheet && presenter.view && !presenter.view.accessibilityElementsHidden) {
                    svc.bkModalHiddenView = presenter.view;
                    presenter.view.accessibilityElementsHidden = YES;
                }
                [presenter presentViewController:sheetNav animated:anim completion:^{
                    [svc updateModalAccessibilityForDetent];
                    if (isModalSheet) {
                        if (sheetNav.presentationController.containerView) {
                            sheetNav.presentationController.containerView.accessibilityViewIsModal = YES;
                        }
                        if (sheetNav.presentationController.presentedView) {
                            sheetNav.presentationController.presentedView.accessibilityViewIsModal = YES;
                        }
                        UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, svc.bkNowPlaying.firstElement ?: svc.bkSurfaceCanvas);
                    }
                    if (zh && zh.sourceView) {
                        zh.sourceView.alpha = 0.0;
                    }
                    [weakSelf requestDisplayLinkWake:YES];
                }];
                bk_notice_sync(bk_slot_get(master.bkHandle));
            }
        });
    } else {
        UINavigationController *sheetNav = svc.bkSheetNav;
        UIViewController *presented = sheetNav ?: (UIViewController *)svc;
        presented.modalInPresentation = disDismiss;
        UIUserInterfaceStyle st = isLight ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
        if (presented.overrideUserInterfaceStyle != st) presented.overrideUserInterfaceStyle = st;
        if (svc.overrideUserInterfaceStyle != st) svc.overrideUserInterfaceStyle = st;
        if (!svc.bkIsFullScreen) {
            UISheetPresentationController *sheet = presented.sheetPresentationController;
            if (sheet) {
                if (sheet.prefersGrabberVisible != showGrabber) sheet.prefersGrabberVisible = showGrabber;
                if (sheet.prefersScrollingExpandsWhenScrolledToEdge != scrollExpands) {
                    sheet.prefersScrollingExpandsWhenScrolledToEdge = scrollExpands;
                }
                if (sheet.prefersPageSizing != YES) sheet.prefersPageSizing = YES;
                BOOL forceDetent = (flags & BK_SHEET_FORCE_DETENT) != 0u;
                if (wantDetent != 0u && (forceDetent || wantDetent != svc.lastAppliedDetent)) {
                    svc.lastAppliedDetent = wantDetent;
                    UISheetPresentationControllerDetentIdentifier tid = (wantDetent == 1u)
                        ? UISheetPresentationControllerDetentIdentifierMedium
                        : UISheetPresentationControllerDetentIdentifierLarge;
                    if (![sheet.selectedDetentIdentifier isEqualToString:tid]) {
                        svc.currentDetent = wantDetent;
                        bk_after_frame(^{
                            if (![sheet.selectedDetentIdentifier isEqualToString:tid]) {
                                [sheet animateChanges:^{
                                    sheet.selectedDetentIdentifier = tid;
                                }];
                            }
                        });
                    }
                }
            }
        }
        if (svc.bkZoomHandle && svc.bkZoomHandle.sourceCanvas && cfg && (flags & BK_SHEET_ZOOM) != 0u) {
            uint32_t zid = (cfg->zoom_source_id != 0u) ? cfg->zoom_source_id : (0x7B000000u ^ sheetId);
            CGRect zr = CGRectMake(cfg->zoom_x, cfg->zoom_y, cfg->zoom_w, cfg->zoom_h);
            BOOL hasAl = ((flags & BK_SHEET_ZOOM_ALIGN) != 0u) && cfg->align_w > 0.5f && cfg->align_h > 0.5f;
            CGRect al = hasAl ? CGRectMake(cfg->align_x, cfg->align_y, cfg->align_w, cfg->align_h) : CGRectNull;
            [svc.bkZoomHandle.sourceCanvas syncZoomHandle:svc.bkZoomHandle
                                                 sourceId:zid
                                                     rect:zr
                                             cornerRadius:cfg->zoom_corner_radius
                                                 hasAlign:hasAl
                                                alignRect:al
                                          dismissDisabled:disDismiss];
        }
        svc.lastFlags = flags;
    }

    [svc.bkSurfaceCanvas fillSurfaceInfo:outInfo visible:YES dismissed:NO detent:svc.currentDetent];
    return 1u;
}
