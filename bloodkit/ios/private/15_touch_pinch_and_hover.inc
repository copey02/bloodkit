
// ----------------------------------------------------------------------------
// Multi-Touch, Pinch & Hover Routing
// ----------------------------------------------------------------------------

/// How far a finger may stray from where it came down and still tap. The row under it stays grey for exactly as long.
static const CGFloat BKTouchSlop = 14.0;

- (int)findTouchIndex:(UITouch *)touch {
    void *ptr = (__bridge void *)touch;
    for (int i = 0; i < _touchCount; i++) {
        if (_touches[i].touch_ptr == ptr) return i;
    }
    return -1;
}

- (void)removeTouchAt:(int)idx {
    if (idx < 0 || idx >= _touchCount) return;
    uint32_t removedId = _touches[idx].touch_id;
    for (int i = idx; i + 1 < _touchCount; i++) {
        _touches[i] = _touches[i + 1];
    }
    _touchCount--;
    if (removedId == _primaryTouchId) {
        // Never promote a secondary finger mid-gesture; wait until all touches lift for a fresh primary!
        _primaryTouchId = 0;
    }
}

- (void)syncDeferredKeyboard {
    if (_touchCount > 0) return;
    if ([self hasFocusedHostedTextInput]) return;
    if (_wantsKeyboard && !_hiddenInput.isFirstResponder) {
        _suppressInputCallback = YES;
        _hiddenInput.text = @" ";
        _suppressInputCallback = NO;
        [_hiddenInput becomeFirstResponder];
    } else if (!_wantsKeyboard && _hiddenInput.isFirstResponder) {
        [_hiddenInput resignFirstResponder];
    }
}

- (BOOL)bkHorizPanActive {
    return _horizPanActive;
}

- (void)hostedScrollHorizontalPanBeganAt:(CGPoint)startPt startTime:(double)startTs current:(CGPoint)curPt time:(double)ts {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    _horizPanActive = YES;
    if (_primaryTouchId == 0) {
        uint32_t tid = _nextTouchId++;
        if (tid == 0) tid = _nextTouchId++;
        _primaryTouchId = tid;
        _horizPanTouchId = tid;
        _horizPanLastPt = startPt;

        BkEvent tev = {0};
        tev.kind = BK_EV_TOUCH_BEGAN;
        tev.a = tid;
        tev.b = 1u;
        tev.x = (float)startPt.x;
        tev.y = (float)startPt.y;
        tev.dy = (float)startTs;
        tev.c = 1u;
        tev.d = _bkSurfaceId;
        tev.timestamp_s = startTs;
        bk_slot_push_event(slot, tev);

        BkEvent mev = {0};
        mev.kind = BK_EV_MOUSE_DOWN;
        mev.a = 1u;
        mev.x = (float)startPt.x;
        mev.y = (float)startPt.y;
        mev.d = _bkSurfaceId;
        mev.timestamp_s = startTs;
        bk_slot_push_event(slot, mev);
    } else {
        // Canvas already received touchesBegan (e.g. user paused >150ms before swiping): take over seamlessly
        _horizPanTouchId = _primaryTouchId;
        _horizPanLastPt = startPt;
        _touchCount = 0;
    }
    [self hostedScrollHorizontalPanMovedTo:curPt time:ts];
}

- (void)hostedScrollHorizontalPanMovedTo:(CGPoint)curPt time:(double)ts {
    if (!_horizPanActive) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    CGFloat dx = curPt.x - _horizPanLastPt.x;
    CGFloat dy = curPt.y - _horizPanLastPt.y;
    _horizPanLastPt = curPt;

    BkEvent tev = {0};
    tev.kind = BK_EV_TOUCH_MOVED;
    tev.a = _horizPanTouchId;
    tev.x = (float)curPt.x;
    tev.y = (float)curPt.y;
    tev.dx = (float)dx;
    tev.dy = (float)dy;
    tev.c = 1u;
    tev.d = _bkSurfaceId;
    tev.timestamp_s = ts;
    bk_slot_push_event(slot, tev);

    BkEvent mev = {0};
    mev.kind = BK_EV_MOUSE_DRAGGED;
    mev.x = (float)curPt.x;
    mev.y = (float)curPt.y;
    mev.dx = (float)dx;
    mev.dy = (float)dy;
    mev.d = _bkSurfaceId;
    mev.timestamp_s = ts;
    bk_slot_push_event(slot, mev);

    [self requestDisplayLinkWake:YES];
}

- (void)hostedScrollHorizontalPanEndedAt:(CGPoint)curPt cancelled:(BOOL)cancelled time:(double)ts {
    if (!_horizPanActive) return;
    // Deliver the exact final touch-up location & timestamp before TOUCH_ENDED / MOUSE_UP so swipe physics
    // never miss the final ~4pt / ~15ms between the last UIPan Changed callback and UITouch lift-off!
    if (!cancelled && (fabs(curPt.x - _horizPanLastPt.x) > 0.01 || fabs(curPt.y - _horizPanLastPt.y) > 0.01)) {
        [self hostedScrollHorizontalPanMovedTo:curPt time:ts];
    }
    _horizPanActive = NO;
    uint32_t tid = _horizPanTouchId;
    _horizPanTouchId = 0;
    if (_primaryTouchId == tid) _primaryTouchId = 0;
    _touchCount = 0;
    _hasPendingTap = NO;

    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;

    BkEvent tev = {0};
    tev.kind = cancelled ? BK_EV_TOUCH_CANCELLED : BK_EV_TOUCH_ENDED;
    tev.a = tid;
    tev.b = 1u;
    tev.x = (float)curPt.x;
    tev.y = (float)curPt.y;
    tev.c = 1u;
    tev.d = _bkSurfaceId;
    tev.timestamp_s = ts;
    bk_slot_push_event(slot, tev);

    BkEvent mev = {0};
    mev.kind = cancelled ? BK_EV_MOUSE_EXITED : BK_EV_MOUSE_UP;
    mev.a = 1u;
    mev.x = (float)curPt.x;
    mev.y = (float)curPt.y;
    mev.d = _bkSurfaceId;
    mev.timestamp_s = ts;
    bk_slot_push_event(slot, mev);

    [self requestDisplayLinkWake:YES];
}

/// Where a row is, and which of its corners are the card's. The rows next to it say that: they touch it. A form's row says
/// it itself, as the one next to it may be a text, which is no row here.
- (const BkAxNode *)rowNodeWithId:(uint32_t)rowId orAtCanvasPoint:(CGPoint)pt corners:(CACornerMask *)corners {
    const BkAxNode *best = NULL;
    for (size_t i = 0; i < _axNodeCount; i++) {
        const BkAxNode *n = &_axNodes[i];
        if (rowId != 0u) {
            if (n->id == rowId && (n->flags & BK_AX_FLAG_PRESS_ROW) != 0u) { best = n; break; }
            continue;
        }
        if ((n->flags & BK_AX_FLAG_NATIVE_HOSTED) != 0u || n->role == 0u || n->role == 12u || n->role == 13u || n->role == 16u) continue; // a group, a list, a text, a heading
        if (!CGRectContainsPoint(CGRectMake(n->x, n->y, n->w, n->h), pt)) continue;
        if (!best || n->z_index >= best->z_index) best = n;
    }
    // The topmost control at the point: a button in a row is not the row
    if (!best || (best->flags & BK_AX_FLAG_PRESS_ROW) == 0u || (best->flags & BK_AX_FLAG_DISABLED) != 0u) return NULL;
    CACornerMask c = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    for (size_t i = 0; i < _axNodeCount; i++) {
        const BkAxNode *n = &_axNodes[i];
        if (n == best || fabsf(n->x - best->x) > 0.5f || fabsf(n->w - best->w) > 0.5f) continue;
        if (fabsf(n->y + n->h - best->y) < 1.0f) c &= ~(CACornerMask)(kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner);
        if (fabsf(best->y + best->h - n->y) < 1.0f) c &= ~(CACornerMask)(kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner);
    }
    if ((best->flags & BK_AX_FLAG_ROW_ABOVE) != 0u) c &= ~(CACornerMask)(kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner);
    if ((best->flags & BK_AX_FLAG_ROW_BELOW) != 0u) c &= ~(CACornerMask)(kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner);
    *corners = c;
    return best;
}

- (void)placeRowPress:(const BkAxNode *)row corners:(CACornerMask)corners {
    UIView *list = _rowPress.superview;
    if (!list) return;
    CGRect f = [self convertRect:CGRectMake(row->x, row->y, row->w, row->h) toView:list];
    if (!CGRectEqualToRect(_rowPress.frame, f)) _rowPress.frame = f;
    _rowPress.layer.maskedCorners = corners;
}

/// The grey of the row under the finger, as a cell of UIKit's has it: at once, over the whole row.
- (void)showRowPressAtCanvasPoint:(CGPoint)pt {
    BKIOSHostedScrollEntry *se = [self hostedScrollEntryAtCanvasPoint:pt];
    if (!se || !se.scrollView || se.scrollView.hidden || !(_isSubSurface || se.tilePool)) return;
    CACornerMask corners = 0;
    const BkAxNode *row = [self rowNodeWithId:0u orAtCanvasPoint:pt corners:&corners];
    if (!row) return;
    [UIView performWithoutAnimation:^{
        [self endRowPress:NO];
        if (!self->_rowPress) {
            UIView *v = [[UIView alloc] initWithFrame:CGRectZero];
            v.userInteractionEnabled = NO;
            v.accessibilityElementsHidden = YES;
            v.layer.cornerRadius = 26.0;
            v.layer.cornerCurve = kCACornerCurveContinuous;
            // It lies over the row, so it is what makes a card's color systemGray4, the color of a pressed cell
            v.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
                return tc.userInterfaceStyle == UIUserInterfaceStyleDark
                    ? [UIColor colorWithWhite:1.0 alpha:0.132]
                    : [UIColor colorWithRed:0.1 green:0.1 blue:0.2 alpha:0.2];
            }];
            self->_rowPress = v;
        }
        if (se.tileContainer) [se.scrollView insertSubview:self->_rowPress aboveSubview:se.tileContainer];
        else [se.scrollView insertSubview:self->_rowPress atIndex:0];
        self->_rowPressId = row->id;
        [self placeRowPress:row corners:corners];
        self->_rowPress.alpha = 1.0;
        // With a context menu the row is already on its way up from the page, and the finger rests on that picture of it.
        if (self->_liftedPreviewView && CGRectContainsPoint(self->_liftedMenuRect, pt)) {
            UIView *v = [[UIView alloc] initWithFrame:self->_liftedPreviewView.bounds];
            v.backgroundColor = self->_rowPress.backgroundColor;
            [self->_liftedPreviewView addSubview:v];
        }
    }];
}

/// The finger is gone, or it scrolls or swipes instead.
- (void)endRowPress:(BOOL)animated {
    if (!_rowPress.superview) return;
    uint32_t turn = ++_rowPressTurn;
    if (!animated) {
        for (UIView *v in _liftedPreviewView.subviews) [v removeFromSuperview];
        [_rowPress.layer removeAllAnimations];
        [_rowPress removeFromSuperview];
        _rowPressId = 0u;
        return;
    }
    // Time for the app to answer the tap: when it pushes a page, the row stays grey under it. The page is there after some
    // 100 ms. A grey that has begun to go by then comes back with a jump.
    [UIView animateWithDuration:0.15 delay:0.12 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^{
        self->_rowPress.alpha = 0.0;
    } completion:^(BOOL finished) {
        if (finished && self->_rowPressTurn == turn) [self endRowPress:NO];
    }];
}

/// A page is pushed over this one (`arriving` NO), or this one comes back, and with it the row that led away loses its grey.
- (void)rowPressForTransition:(id<UIViewControllerTransitionCoordinator>)tc arriving:(BOOL)arriving {
    if (!_rowPress.superview) return;
    uint32_t turn = ++_rowPressTurn;
    [UIView performWithoutAnimation:^{
        [self->_rowPress.layer removeAllAnimations];
        self->_rowPress.alpha = 1.0;
    }];
    if (!arriving) return;
    // The list may have changed, or have another width, since
    CACornerMask corners = 0;
    const BkAxNode *row = [self rowNodeWithId:_rowPressId orAtCanvasPoint:CGPointZero corners:&corners];
    if (!row) { [self endRowPress:NO]; return; }
    [UIView performWithoutAnimation:^{ [self placeRowPress:row corners:corners]; }];
    [tc animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        (void)ctx;
        self->_rowPress.alpha = 0.0;
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        if (self->_rowPressTurn != turn) return;
        if (ctx.isCancelled) self->_rowPress.alpha = 1.0;
        else [self endRowPress:NO];
    }];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    [(_masterCanvas ?: self).hostedBars tellPops];
    [self settleTileHitAxIfNeeded];
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    for (UITouch *t in touches) {
        CGPoint pt = [t locationInView:self];
        uint32_t tid = _nextTouchId++;
        if (tid == 0) tid = _nextTouchId++;
        if (_touchCount < BK_MAX_TOUCHES) {
            _touches[_touchCount].touch_ptr = (__bridge void *)t;
            _touches[_touchCount].touch_id = tid;
            _touches[_touchCount].down_pt = pt;
            _touches[_touchCount].last_pt = pt;
            _touchCount++;
        }
        BOOL isPrimary = (_primaryTouchId == 0);
        if (isPrimary) {
            _primaryTouchId = tid;
            [self showRowPressAtCanvasPoint:pt];
        }

        double ts = (t.timestamp > 0.0) ? t.timestamp : CACurrentMediaTime();

        BkEvent tev = {0};
        tev.kind = BK_EV_TOUCH_BEGAN;
        tev.a = tid;
        tev.b = (uint32_t)t.tapCount;
        tev.x = (float)pt.x;
        tev.y = (float)pt.y;
        tev.dx = (t.maximumPossibleForce > 0.0) ? (float)(t.force / t.maximumPossibleForce) : 0.0f;
        tev.dy = (float)ts;
        tev.c = isPrimary ? 1u : 0u;
        tev.d = _bkSurfaceId;
        tev.timestamp_s = ts;
        bk_slot_push_event(slot, tev);

        if (isPrimary) {
            BkEvent mev = {0};
            mev.kind = BK_EV_MOUSE_DOWN;
            mev.a = (uint32_t)t.tapCount;
            mev.x = (float)pt.x;
            mev.y = (float)pt.y;
            mev.d = _bkSurfaceId;
            mev.timestamp_s = ts;
            bk_slot_push_event(slot, mev);
        }
    }
    [self requestDisplayLinkWake:YES];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    for (UITouch *t in touches) {
        int idx = [self findTouchIndex:t];
        if (idx < 0) continue;
        uint32_t tid = _touches[idx].touch_id;
        BOOL isPrimary = (tid == _primaryTouchId);
        NSArray<UITouch *> *samples = event ? [event coalescedTouchesForTouch:t] : nil;
        if (!samples || samples.count == 0) samples = @[t];

        for (UITouch *sample in samples) {
            CGPoint pt = [sample locationInView:self];
            CGFloat dx = pt.x - _touches[idx].last_pt.x;
            CGFloat dy = pt.y - _touches[idx].last_pt.y;
            _touches[idx].last_pt = pt;
            double ts = (sample.timestamp > 0.0) ? sample.timestamp : CACurrentMediaTime();

            BkEvent tev = {0};
            tev.kind = BK_EV_TOUCH_MOVED;
            tev.a = tid;
            tev.x = (float)pt.x;
            tev.y = (float)pt.y;
            tev.dx = (float)dx;
            tev.dy = (float)dy;
            tev.c = isPrimary ? 1u : 0u;
            tev.d = _bkSurfaceId;
            tev.timestamp_s = ts;
            bk_slot_push_event(slot, tev);

            if (isPrimary) {
                CGFloat ddx = pt.x - _touches[idx].down_pt.x;
                CGFloat ddy = pt.y - _touches[idx].down_pt.y;
                if (ddx * ddx + ddy * ddy > BKTouchSlop * BKTouchSlop) {
                    [self endRowPress:NO];
                }
                BkEvent mev = {0};
                mev.kind = BK_EV_MOUSE_DRAGGED;
                mev.x = (float)pt.x;
                mev.y = (float)pt.y;
                mev.dx = (float)dx;
                mev.dy = (float)dy;
                mev.d = _bkSurfaceId;
                mev.timestamp_s = ts;
                bk_slot_push_event(slot, mev);
            }
        }
    }
    [self requestDisplayLinkWake:YES];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    for (UITouch *t in touches) {
        int idx = [self findTouchIndex:t];
        CGPoint pt = [t locationInView:self];
        CGPoint downPt = (idx >= 0) ? _touches[idx].down_pt : pt;
        uint32_t tid = (idx >= 0) ? _touches[idx].touch_id : 0;
        BOOL isPrimary = (tid != 0 && tid == _primaryTouchId);
        if (idx >= 0) [self removeTouchAt:idx];
        double ts = (t.timestamp > 0.0) ? t.timestamp : CACurrentMediaTime();

        BkEvent tev = {0};
        tev.kind = BK_EV_TOUCH_ENDED;
        tev.a = tid;
        tev.b = (uint32_t)t.tapCount;
        tev.x = (float)pt.x;
        tev.y = (float)pt.y;
        tev.c = isPrimary ? 1u : 0u;
        tev.d = _bkSurfaceId;
        tev.timestamp_s = ts;
        bk_slot_push_event(slot, tev);

        if (isPrimary) {
            CGFloat dx = pt.x - downPt.x;
            CGFloat dy = pt.y - downPt.y;
            if (dx * dx + dy * dy <= BKTouchSlop * BKTouchSlop) {
                _pendingTapPt = pt;
                _hasPendingTap = YES;
                [self endRowPress:YES];
            } else {
                [self endRowPress:NO];
            }
            BkEvent mev = {0};
            mev.kind = BK_EV_MOUSE_UP;
            mev.a = (uint32_t)t.tapCount;
            mev.x = (float)pt.x;
            mev.y = (float)pt.y;
            mev.d = _bkSurfaceId;
            mev.timestamp_s = ts;
            bk_slot_push_event(slot, mev);
        }
    }
    [self syncDeferredKeyboard];
    [self requestDisplayLinkWake:YES];
}

- (uint32_t)consumeCompletedTap:(float *)outX outY:(float *)outY {
    if (!_hasPendingTap) {
        if (outX) *outX = 0.0f;
        if (outY) *outY = 0.0f;
        return 0u;
    }
    _hasPendingTap = NO;
    if (outX) *outX = (float)_pendingTapPt.x;
    if (outY) *outY = (float)_pendingTapPt.y;
    return 1u;
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    for (UITouch *t in touches) {
        int idx = [self findTouchIndex:t];
        CGPoint pt = [t locationInView:self];
        uint32_t tid = (idx >= 0) ? _touches[idx].touch_id : 0;
        BOOL isPrimary = (tid != 0 && tid == _primaryTouchId);
        if (idx >= 0) [self removeTouchAt:idx];
        double ts = (t.timestamp > 0.0) ? t.timestamp : CACurrentMediaTime();

        BkEvent tev = {0};
        tev.kind = BK_EV_TOUCH_CANCELLED;
        tev.a = tid;
        tev.x = (float)pt.x;
        tev.y = (float)pt.y;
        tev.c = isPrimary ? 1u : 0u;
        tev.d = _bkSurfaceId;
        tev.timestamp_s = ts;
        bk_slot_push_event(slot, tev);
        if (isPrimary) {
            _hasPendingTap = NO;
            [self endRowPress:NO];
            BkEvent mev = {0};
            mev.kind = BK_EV_MOUSE_EXITED;
            mev.x = (float)pt.x;
            mev.y = (float)pt.y;
            mev.d = _bkSurfaceId;
            mev.timestamp_s = ts;
            bk_slot_push_event(slot, mev);
        }
    }
    [self syncDeferredKeyboard];
    [self requestDisplayLinkWake:YES];
}

- (void)onPinch:(UIPinchGestureRecognizer *)gr {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    CGPoint center = [gr locationInView:self];
    BkEvent ev = {0};
    ev.kind = BK_EV_PINCH;
    ev.x = (float)center.x;
    ev.y = (float)center.y;
    ev.d = _bkSurfaceId;
    if (gr.state == UIGestureRecognizerStateBegan) {
        _pinchActive = YES;
        _lastPinchScale = fmax(0.05, gr.scale);
        ev.a = 0;
        ev.dx = 0.0f;
        ev.dy = (float)_lastPinchScale;
    } else if (gr.state == UIGestureRecognizerStateChanged) {
        CGFloat cur = fmax(0.05, gr.scale);
        CGFloat ratio = cur / fmax(0.05, _lastPinchScale);
        _lastPinchScale = cur;
        float logDelta = log2f((float)ratio);
        ev.a = 1;
        ev.dx = fmaxf(-0.45f, fminf(0.45f, logDelta / 1.55f));
        ev.dy = (float)cur;
    } else {
        _pinchActive = NO;
        _lastPinchScale = 1.0;
        ev.a = 2;
        ev.dx = 0.0f;
        ev.dy = 1.0f;
    }
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}

- (void)onHover:(UIHoverGestureRecognizer *)gr {
    if (_touchCount > 0) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    if (gr.state == UIGestureRecognizerStateEnded || gr.state == UIGestureRecognizerStateCancelled) {
        ev.kind = BK_EV_MOUSE_EXITED;
    } else {
        CGPoint pt = [gr locationInView:self];
        ev.kind = BK_EV_MOUSE_MOVE;
        ev.x = (float)pt.x;
        ev.y = (float)pt.y;
    }
    ev.d = _bkSurfaceId;
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}

static BOOL bk_pointer_role_is_interactive(uint32_t role) {
    return (role >= 1u && role <= 10u) || role == 15u;
}

- (const BkAxNode *)pointerNodeAtPoint:(CGPoint)pt {
    const BkAxNode *best = NULL;
    for (size_t i = 0; i < _axNodeCount; i++) {
        const BkAxNode *n = &_axNodes[i];
        if ((n->flags & 1u) != 0u) continue; // disabled
        if ((n->flags & 8u) != 0u) continue; // native hosted controls keep their own pointer effects
        BOOL inText = n->role == BK_AX_ROLE_LINK && (n->flags & BK_AX_FLAG_PRESS_ROW) == 0u; // a link in a text
        if (!inText && !bk_pointer_role_is_interactive(n->role)) continue;
        if (n->w <= 0.5f || n->h <= 0.5f) continue;
        CGRect r = CGRectMake(n->x, n->y, n->w, n->h);
        if (n->role != 15u) r = CGRectInset(r, -12.0, -12.0);
        if (!CGRectContainsPoint(r, pt)) continue;
        if (!best || n->z_index >= best->z_index) best = n;
    }
    return best;
}

- (UIPointerRegion *)pointerInteraction:(UIPointerInteraction *)interaction
                   regionForRequest:(UIPointerRegionRequest *)request
                      defaultRegion:(UIPointerRegion *)defaultRegion {
    (void)interaction; (void)defaultRegion;
    if (_touchCount > 0) return nil;
    if (_axNodeCount == 0 || !request) return nil;
    const BkAxNode *n = [self pointerNodeAtPoint:request.location];
    if (!n) return nil;
    CGRect r = CGRectMake(n->x, n->y, n->w, n->h);
    if (n->role != 15u) r = CGRectInset(r, -12.0, -12.0);
    r = CGRectIntersection(r, self.bounds);
    if (CGRectIsNull(r) || r.size.width < 1.0 || r.size.height < 1.0) return nil;
    return [UIPointerRegion regionWithRect:r identifier:@(n->id)];
}

- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction styleForRegion:(UIPointerRegion *)region {
    (void)interaction; (void)region;
    // Explicit system pointer everywhere: blank canvas never receives an automatic whole-view effect.
    return [UIPointerStyle systemPointerStyle];
}

UIPointerRegion *bk_r2_pointer_region_for_point(BKIOSCanvasView *cv, CGPoint pt) {
    if (!cv || !cv.window) return nil;
    const BkAxNode *n = [cv pointerNodeAtPoint:pt];
    if (!n) return nil;
    CGRect r = CGRectMake(n->x, n->y, n->w, n->h);
    if (n->role != 15u) r = CGRectInset(r, -12.0, -12.0);
    r = CGRectIntersection(r, cv.bounds);
    if (CGRectIsNull(r) || r.size.width < 1.0 || r.size.height < 1.0) return nil;
    return [UIPointerRegion regionWithRect:r identifier:@(n->id)];
}
