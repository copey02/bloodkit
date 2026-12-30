
// Main thread only. Metal's mipmap gate is shared by all connected scenes.
- (void)setSceneGPUActive:(BOOL)active {
    if (_isSubSurface || _gpuActive == active) return;
    _gpuActive = active;
    if (active) {
        if (bk_foreground_canvases++ == 0) bk_metal_allow_gpu(YES);
    } else if (--bk_foreground_canvases == 0) {
        bk_metal_allow_gpu(NO);
    }
}

static void bk_ios_release_scopes(uint64_t handle);

- (void)shutdown {
    if (!_isSubSurface) bk_ios_release_scopes(self.bkHandle);
    [self setSceneGPUActive:NO];
    if (_pressureSource) dispatch_source_cancel(_pressureSource);
    _pressureSource = nil;
    [_materialHost removeFromSuperview];
    _idlePurgeGen++;
    _suspended = YES;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_displayLink invalidate];
    _displayLink = nil;
    [self syncNativeScrollRegions:NULL count:0 occluders:NULL occluderCount:0];
    [self syncNativeControls:NULL count:0 occluders:NULL occluderCount:0 strings:NULL stringsLen:0];
    if (_appOpened && bk_ios_app_close) {
        bk_ios_app_close(_appHandle);
        _appOpened = NO;
        _appHandle = 0;
    }
}

- (void)dealloc {
    [self shutdown];
    free(_axNodes);
    free(_axStrings);
    free(_ctxMenuRegions);
    free(_ctxMenuItems);
    free(_ctxMenuStrings);
    free(_lastUI);
    free(_lastCards);
    free(_lastGlyphs);
    free(_lastCutouts);
}

- (void)addTextSelectPress {
    _textSelectPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onTextSelectPress:)];
    _textSelectPress.minimumPressDuration = 0.4;
    _textSelectPress.delegate = self;
    [self addGestureRecognizer:_textSelectPress];
}

/// Drawn text is at `pt`, and no button over it. A link in the text is a part of it.
- (BOOL)selectableTextAtPoint:(CGPoint)pt {
    BOOL text = NO;
    for (size_t i = 0; i < _axNodeCount; i++) {
        const BkAxNode *n = &_axNodes[i];
        if (!CGRectContainsPoint(CGRectMake(n->x, n->y, n->w, n->h), pt)) continue;
        if (n->flags & BK_AX_FLAG_SELECTABLE) text = YES;
        else if ((n->flags & BK_AX_FLAG_NATIVE_HOSTED) != 0u || (n->role >= 1u && n->role <= 10u)) return NO;
    }
    return text;
}

/// Whether a finger at `pt` drags something in the drawing (`cv.drag_region`), and not a button on top of that.
- (BOOL)dragsAtPoint:(CGPoint)pt {
    BOOL drags = NO;
    for (size_t i = 0; i < _axNodeCount; i++) {
        const BkAxNode *n = &_axNodes[i];
        if (!CGRectContainsPoint(CGRectMake(n->x, n->y, n->w, n->h), pt)) continue;
        if (n->flags & BK_AX_FLAG_DRAGS) drags = YES;
        else if (n->role == 1u) drags = NO;
    }
    return drags;
}

- (void)onTextSelectPress:(UILongPressGestureRecognizer *)gr {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    CGPoint pt = [gr locationInView:self];
    BkEvent ev = { .kind = BK_EV_TEXT_SELECT, .x = (float)pt.x, .y = (float)pt.y, .d = _bkSurfaceId, .timestamp_s = CACurrentMediaTime() };
    if (gr.state == UIGestureRecognizerStateBegan) ev.a = 1u;
    else if (gr.state == UIGestureRecognizerStateChanged) ev.a = 2u;
    else if (gr.state == UIGestureRecognizerStateEnded || gr.state == UIGestureRecognizerStateCancelled) ev.a = 3u;
    else return;
    // A generator that lives on: one made just now is gone before the Taptic Engine wakes
    if (ev.a == 1u) bk_haptic(self.bkHandle, BK_HAPTIC_LEVEL);
    // As when text of UIKit's is selected, a field that is typed in gives the keyboard up, or no menu would open. Not while the
    // finger is down: the page moves along with the keyboard.
    if (ev.a == 3u && [self hasEditingResponder]) [self.window endEditing:YES];
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gr {
    if (gr == _textSelectPress) return [self selectableTextAtPoint:[gr locationInView:self]];
    if (gr == _textScrollPan) {
        CGPoint loc = [_textScrollPan locationInView:self];
        UIView *hit = [_textFieldHost hitTest:[self convertPoint:loc toView:_textFieldHost] withEvent:nil];
        if (!hit && _controlHost) {
            UIView *chit = [_controlHost hitTest:[self convertPoint:loc toView:_controlHost] withEvent:nil];
            if (chit) {
                // Allow vertical scrolling starting on a UISwitch or UISegmentedControl,
                // NEVER hijack UISlider or UIStepper which track finger drags even on vertical drift!
                UIView *w = chit;
                BOOL allowScroll = NO;
                while (w && w != _controlHost) {
                    if ([w isKindOfClass:[BKIOSHostedSlider class]] || [w isKindOfClass:[BKIOSHostedStepper class]]) {
                        return NO;
                    }
                    if ([w isKindOfClass:[BKIOSHostedSwitch class]] ||
                        [w isKindOfClass:[BKIOSHostedSegmentedControl class]] ||
                        [w isKindOfClass:[BKIOSHostedMenuButton class]] ||
                        [w isKindOfClass:[BKIOSHostedButton class]]) {
                        allowScroll = YES;
                        break;
                    }
                    w = w.superview;
                }
                if (!allowScroll) return NO;
                hit = chit;
            }
        }
        if (!hit) return NO; // Bare canvas touches go directly through touchesBegan/Moved/Ended
        // Allow multiline UITextView to scroll its own overflow text when focused
        UIView *walk = hit;
        while (walk && walk != _textFieldHost) {
            if ([walk isKindOfClass:[BKIOSHostedTextView class]]) {
                BKIOSHostedTextView *tv = (BKIOSHostedTextView *)walk;
                if (tv.isFirstResponder && tv.contentSize.height > tv.bounds.size.height + 2.0) {
                    return NO;
                }
                break;
            }
            walk = walk.superview;
        }
        CGPoint vel = [_textScrollPan velocityInView:self];
        CGPoint tr = [_textScrollPan translationInView:self];
        return (fabs(vel.y) > fabs(vel.x) * 1.15 && fabs(tr.y) > 4.0);
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b {
    if (a == _textScrollPan || b == _textScrollPan || a == _textSelectPress || b == _textSelectPress) {
        return NO;
    }
    return YES;
}

- (void)onHostedTextScrollPan:(UIPanGestureRecognizer *)gr {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    CGPoint pt = [gr locationInView:self];
    double ts = CACurrentMediaTime();
    if (gr.state == UIGestureRecognizerStateBegan) {
        CGPoint tr = [gr translationInView:self];
        CGPoint startPt = CGPointMake(pt.x - tr.x, pt.y - tr.y);
        BKIOSHostedScrollEntry *se = [self hostedScrollEntryAtCanvasPoint:startPt];
        if (se && se.scrollView) {
            _textPanScrollEntry = se;
            _textPanScrollStartOffset = se.scrollView.contentOffset;
            _textPanActive = NO;
            CGPoint nextOff = CGPointMake(_textPanScrollStartOffset.x, _textPanScrollStartOffset.y - tr.y);
            se.scrollView.contentOffset = nextOff;
            [self requestDisplayLinkWake:YES];
            return;
        }
        _textPanScrollEntry = nil;
        _textPanActive = YES;
        _textPanTouchId = _nextTouchId++;
        if (_textPanTouchId == 0) _textPanTouchId = _nextTouchId++;
        _textPanLastPt = startPt;

        BkEvent tev = {0};
        tev.kind = BK_EV_TOUCH_BEGAN;
        tev.a = _textPanTouchId;
        tev.b = 1u;
        tev.x = (float)startPt.x;
        tev.y = (float)startPt.y;
        tev.c = 1u;
        tev.timestamp_s = ts - 0.008;
        bk_slot_push_event(slot, tev);

        BkEvent mev = {0};
        mev.kind = BK_EV_MOUSE_DOWN;
        mev.a = 1u;
        mev.x = (float)startPt.x;
        mev.y = (float)startPt.y;
        mev.d = _bkSurfaceId;
        mev.timestamp_s = ts - 0.008;
        bk_slot_push_event(slot, mev);

        CGFloat dx = pt.x - startPt.x;
        CGFloat dy = pt.y - startPt.y;
        _textPanLastPt = pt;
        BkEvent mtev = {0};
        mtev.kind = BK_EV_TOUCH_MOVED;
        mtev.a = _textPanTouchId;
        mtev.x = (float)pt.x;
        mtev.y = (float)pt.y;
        mtev.dx = (float)dx;
        mtev.dy = (float)dy;
        mtev.c = 1u;
        mtev.d = _bkSurfaceId;
        mtev.timestamp_s = ts;
        bk_slot_push_event(slot, mtev);

        BkEvent mmev = {0};
        mmev.kind = BK_EV_MOUSE_DRAGGED;
        mmev.x = (float)pt.x;
        mmev.y = (float)pt.y;
        mmev.dx = (float)dx;
        mmev.dy = (float)dy;
        mmev.d = _bkSurfaceId;
        mmev.timestamp_s = ts;
        bk_slot_push_event(slot, mmev);
    } else if (_textPanScrollEntry) {
        BKIOSHostedScrollEntry *se = _textPanScrollEntry;
        BKIOSHostedScrollView *sv = se.scrollView;
        if (sv) {
            CGPoint tr = [gr translationInView:self];
            CGFloat minY = -sv.adjustedContentInset.top;
            CGFloat maxY = fmax(minY, sv.contentSize.height - sv.bounds.size.height + sv.adjustedContentInset.bottom);
            if (gr.state == UIGestureRecognizerStateChanged) {
                CGFloat rawY = _textPanScrollStartOffset.y - tr.y;
                CGFloat y = rawY;
                if (rawY < minY) {
                    CGFloat d = minY - rawY;
                    CGFloat dim = fmax(1.0, sv.bounds.size.height);
                    y = minY - (d * dim * 0.55) / (dim + 0.55 * d);
                } else if (rawY > maxY) {
                    CGFloat d = rawY - maxY;
                    CGFloat dim = fmax(1.0, sv.bounds.size.height);
                    y = maxY + (d * dim * 0.55) / (dim + 0.55 * d);
                }
                sv.contentOffset = CGPointMake(_textPanScrollStartOffset.x, y);
            } else {
                CGFloat curY = sv.contentOffset.y;
                CGFloat clamped = fmin(maxY, fmax(minY, curY));
                if (fabs(clamped - curY) > 0.5) {
                    [sv setContentOffset:CGPointMake(_textPanScrollStartOffset.x, clamped) animated:YES];
                }
                _textPanScrollEntry = nil;
            }
        } else {
            _textPanScrollEntry = nil;
        }
    } else if (gr.state == UIGestureRecognizerStateChanged && _textPanActive) {
        CGFloat dx = pt.x - _textPanLastPt.x;
        CGFloat dy = pt.y - _textPanLastPt.y;
        _textPanLastPt = pt;

        BkEvent tev = {0};
        tev.kind = BK_EV_TOUCH_MOVED;
        tev.a = _textPanTouchId;
        tev.x = (float)pt.x;
        tev.y = (float)pt.y;
        tev.dx = (float)dx;
        tev.dy = (float)dy;
        tev.c = 1u;
        tev.d = _bkSurfaceId;
        tev.timestamp_s = ts;
        bk_slot_push_event(slot, tev);

        BkEvent mev = {0};
        mev.kind = BK_EV_MOUSE_DRAGGED;
        mev.x = (float)pt.x;
        mev.y = (float)pt.y;
        mev.dx = (float)dx;
        mev.dy = (float)dy;
        mev.d = _bkSurfaceId;
        mev.timestamp_s = ts;
        bk_slot_push_event(slot, mev);
    } else if (_textPanActive) {
        _textPanActive = NO;
        BkEvent tev = {0};
        tev.kind = (gr.state == UIGestureRecognizerStateCancelled) ? BK_EV_TOUCH_CANCELLED : BK_EV_TOUCH_ENDED;
        tev.a = _textPanTouchId;
        tev.x = (float)pt.x;
        tev.y = (float)pt.y;
        tev.c = 1u;
        tev.d = _bkSurfaceId;
        tev.timestamp_s = ts;
        bk_slot_push_event(slot, tev);

        BkEvent mev = {0};
        mev.kind = BK_EV_MOUSE_UP;
        mev.x = (float)pt.x;
        mev.y = (float)pt.y;
        mev.d = _bkSurfaceId;
        mev.timestamp_s = ts;
        bk_slot_push_event(slot, mev);
    }
    [self requestDisplayLinkWake:YES];
}

- (void)didMoveToSuperview {
    [super didMoveToSuperview];
    [_materialHost removeFromSuperview];
    if (!self.superview) return;
    if (!_materialHost) {
        _materialHost = [[UIView alloc] initWithFrame:self.frame];
        _materialHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _materialHost.userInteractionEnabled = NO;
    }
    _materialHost.frame = self.frame;
    [self.superview insertSubview:_materialHost belowSubview:self];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (_isSubSurface) {
        if (self.window) {
            [self updateSubSurfaceDrawableMetrics];
            uint32_t pid = _pendingFocusFieldId ?: (_masterCanvas ? _masterCanvas.pendingFocusFieldId : 0u);
            if (pid != 0u) {
                BKIOSHostedTextEntry *entry = _hostedTextFields[@(pid)];
                if (entry && !entry.occluded && entry.controlView.window) {
                    _pendingFocusFieldId = 0u;
                    if (_masterCanvas && _masterCanvas.pendingFocusFieldId == pid) {
                        _masterCanvas.pendingFocusFieldId = 0u;
                    }
                    UIView *ctrl = entry.controlView;
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (ctrl.window && !ctrl.isFirstResponder) {
                            [ctrl becomeFirstResponder];
                        }
                    });
                }
            }
            [self requestDisplayLinkWake:YES];
        }
        return;
    }
    if (_bkIsReparenting && (!self.window || _displayLink)) return;
    // UIKit removes the root view from the window while a full-screen cover hides it.
    // The cover (and any normal sheet presented over it) is driven by this canvas's CADisplayLink,
    // so keep the link alive unless the app enters the background (handled by onAppDidEnterBackground:).
    if (!self.window && _displayLink) {
        for (BKIOSHostedSheetVC *svc in _hostedSheets.allValues) {
            if (svc.bkIsFullScreen && !svc.userDismissed) return;
        }
    }
    [_displayLink invalidate];
    _displayLink = nil;

    if (!self.window) {
        _suspended = YES;
        [_hostedBars endAllSplitSlides];
        return;
    }

    _suspended = _reclaimedBackgroundDrawables;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        slot->window = self.window;
        if (slot->pending_appearance == 1) {
            self.window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        } else if (slot->pending_appearance == 2) {
            self.window.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
        }
    }
    [self updateDrawableMetrics];
    // A full-screen cover chose the status bar's colour while this view was out of the window.
    [self.window.rootViewController setNeedsStatusBarAppearanceUpdate];

    _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(onDisplayLink:)];
    if (!_reclaimedBackgroundDrawables) [self setSceneGPUActive:YES];
    [self updatePowerPolicy];
    [_displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];

    if (!_appOpened && bk_ios_app_open) {
        _appHandle = bk_ios_app_open(self.bkHandle);
        _appOpened = YES;
    }
    [self requestDisplayLinkWake:YES];
}

static CAFrameRateRange bk_power_range(NSInteger screenHz, NSProcessInfoThermalState state, BOOL lowPower) {
    float hz = screenHz > 0 ? (float)screenHz : 60;
    BOOL hot = state >= NSProcessInfoThermalStateSerious;
    BOOL save = lowPower || state >= NSProcessInfoThermalStateFair;
    float max = fminf(hz, hot ? 30 : save ? 60 : 120);
    return CAFrameRateRangeMake(fminf(max, hot ? 15 : save ? 30 : 80), max, max);
}

- (void)applyPowerState:(NSProcessInfoThermalState)state lowPower:(BOOL)lowPower screenHz:(NSInteger)hz {
    _displayLink.preferredFrameRateRange = bk_power_range(hz, state, lowPower);
    bk_image_http_set_throttled(state >= NSProcessInfoThermalStateSerious);
    BOOL critical = state == NSProcessInfoThermalStateCritical;
    if (critical == _onDemand) return;
    _onDemand = critical;
    if (critical) [self discardGlass];
    [self requestDisplayLinkWake:YES];
}

- (void)updatePowerPolicy {
    NSProcessInfo *process = NSProcessInfo.processInfo;
    [self applyPowerState:process.thermalState lowPower:process.lowPowerModeEnabled
                 screenHz:self.window.screen.maximumFramesPerSecond];
}

// UIKit removes the root from its window for a full-screen cover. Its bounds
// and traits can then stay frozen until dismissal. Sheet detents and split
// columns have their own sizes, so use the original window while detached.
- (UIView *)windowLayoutView {
    if (self.window || _isSubSurface || _bkIsReparenting) return self;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    return slot && slot->canvas == self && slot->window ? slot->window : self;
}

static void bk_update_window_insets(BkWindowSlot *slot, UIEdgeInsets sa) {
    BkEdgeInsets insets = { (float)sa.top, (float)sa.left, (float)sa.bottom, (float)sa.right };
    if (slot->safe_area.top == insets.top && slot->safe_area.left == insets.left &&
        slot->safe_area.bottom == insets.bottom && slot->safe_area.right == insets.right) return;
    slot->safe_area = insets;
    BkEvent ev = { .kind = BK_EV_SAFE_AREA_CHANGED, .x = insets.top, .y = insets.left,
                   .dx = insets.bottom, .dy = insets.right };
    bk_slot_push_event(slot, ev);
}

- (void)updateDrawableMetrics {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    UIView *view = self.windowLayoutView;
    CGFloat scale = view.traitCollection.displayScale;
    if (scale < 1.0) scale = view.window.screen.scale;
    if (scale < 1.0) scale = slot->backing_scale >= 1.0f ? slot->backing_scale : 2.0;
    CGSize sz = view.bounds.size;
    if (sz.width < 1.0 || sz.height < 1.0) return;

    // Compare at the precision of the event. Consecutive half-point changes
    // would otherwise advance the slot without ever reaching the app.
    BOOL changed = (slot->width_pt != (float)sz.width || slot->height_pt != (float)sz.height ||
                    slot->backing_scale != (float)scale);
    slot->width_pt = (float)sz.width;
    slot->height_pt = (float)sz.height;
    slot->backing_scale = (float)scale;

    if (changed) {
        BkEvent ev = { .kind = BK_EV_RESIZE, .x = slot->width_pt, .y = slot->height_pt, .dx = slot->backing_scale };
        bk_slot_push_event(slot, ev);
    }
    bk_update_window_insets(slot, view.safeAreaInsets);
    if (view != self) return; // The hidden layer gets its own size when the root returns.

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (_metalLayer && !CGRectEqualToRect(_metalLayer.frame, self.bounds)) {
        _metalLayer.frame = self.bounds;
    }
    if (_metalLayer && self.layer.sublayers.firstObject != _metalLayer) {
        [self.layer insertSublayer:_metalLayer atIndex:0];
    }
    if (slot->metal && !_tiledBgOnly) {
        bk_metal_update_drawable_size(slot->metal, slot->width_pt, slot->height_pt, slot->backing_scale, NO);
    }
    [CATransaction commit];
}

- (uint32_t)currentVerticalBarEdge {
    if (@available(iOS 27.1, *)) {
        UIVerticalBarEdge edge = self.windowLayoutView.traitCollection.verticalBarEdge;
        if (edge == UIVerticalBarEdgeLeading) return BK_VERTICAL_BAR_LEADING;
        if (edge == UIVerticalBarEdgeTrailing) return BK_VERTICAL_BAR_TRAILING;
    }
    return BK_VERTICAL_BAR_UNSPECIFIED;
}

static CGRect bk_surface_reserved_rect(UIView *windowLayout, UIView *target, CGRect rect) {
    if (!target.window || target == windowLayout) return rect;
    return [windowLayout convertRect:rect toView:target];
}

- (uint32_t)copyReservedRegionsOfKind:(uint32_t)kind outRects:(BkRect *)outRects maxRects:(size_t)maxRects {
    if (@available(iOS 27.1, *)) {
        UIViewReservedRegionKind *rk = (kind == BK_RESERVED_REGION_DIVISION)
            ? [UIViewReservedRegionKind divisionRegionKind]
            : [UIViewReservedRegionKind occlusionRegionKind];
        NSArray<UIViewReservedRegion *> *regions = [self.windowLayoutView reservedRegionsOfKind:rk options:UIViewReservedRegionQueryOptionsIncludeInactive];
        uint32_t written = 0;
        for (UIViewReservedRegion *reg in regions) {
            // An inactive division can still guide column parity. Occlusions
            // only take layout space while they actually cover content.
            if (!reg.active && kind != BK_RESERVED_REGION_DIVISION) continue;
            CGRect f = bk_surface_reserved_rect(self.windowLayoutView, [self activeSurfaceCanvas], reg.frame);
            if (f.size.width <= 0.0 || f.size.height <= 0.0) continue;
            if (outRects && (size_t)written < maxRects) {
                outRects[written] = (BkRect){ (float)f.origin.x, (float)f.origin.y, (float)f.size.width, (float)f.size.height };
            }
            written++;
            if (outRects && (size_t)written >= maxRects) break;
        }
        return written;
    }
    (void)kind; (void)outRects; (void)maxRects;
    return 0u;
}

- (void)checkLayoutRegionsChanged:(BOOL)forceEmit {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    uint32_t edge = [self currentVerticalBarEdge];
    BkRect occ[16];
    BkRect div[16];
    uint32_t occN = [self copyReservedRegionsOfKind:BK_RESERVED_REGION_OCCLUSION outRects:occ maxRects:16];
    uint32_t divN = [self copyReservedRegionsOfKind:BK_RESERVED_REGION_DIVISION outRects:div maxRects:16];

    uint64_t h = 14695981039346656037ULL ^ ((uint64_t)edge << 32) ^ ((uint64_t)occN << 16) ^ (uint64_t)divN;
    for (uint32_t i = 0; i < occN; i++) {
        uint32_t bits[4];
        memcpy(bits, &occ[i], sizeof(bits));
        for (int k = 0; k < 4; k++) { h ^= bits[k]; h *= 1099511628211ULL; }
    }
    for (uint32_t i = 0; i < divN; i++) {
        uint32_t bits[4];
        memcpy(bits, &div[i], sizeof(bits));
        for (int k = 0; k < 4; k++) { h ^= bits[k]; h *= 1099511628211ULL; }
    }
    if (forceEmit || edge != _lastVerticalBarEdge || h != _lastRegionsHash) {
        _lastVerticalBarEdge = edge;
        _lastRegionsHash = h;
        BkEvent ev = {0};
        ev.kind = BK_EV_LAYOUT_REGIONS_CHANGED;
        ev.a = edge;
        ev.b = occN;
        ev.c = divN;
        bk_slot_push_event(slot, ev);
        [self requestDisplayLinkWake:YES];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (_materialHost) _materialHost.frame = self.frame;
    [self syncMetalLayerFrame];
    [self sampleKeyboardGuide];
    if (_isSubSurface) {
        [self updateSubSurfaceDrawableMetrics];
        [self requestDisplayLinkWake:YES];
        return;
    }
    if (!_suspended) {
        [self updateDrawableMetrics];
        [self checkLayoutRegionsChanged:NO];
        [self requestDisplayLinkWake:YES];
    }
}

- (void)safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
    if (_isSubSurface) {
        _bkNeedsDraw = YES;
        [self requestDisplayLinkWake:YES];
        return;
    }
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    bk_update_window_insets(slot, self.windowLayoutView.safeAreaInsets);
    [self checkLayoutRegionsChanged:NO];
    [self requestDisplayLinkWake:YES];
}
