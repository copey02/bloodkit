
// ----------------------------------------------------------------------------
// Frame Pacing, Idle Suspend & Memory Reclamation
// ----------------------------------------------------------------------------

- (void)syncRenderForTransition {
    [self sampleKeyboardGuides];
    if (_suspended || _inTick || !_appOpened || !bk_ios_app_tick) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    [self layoutIfNeeded];
    [self updateDrawableMetrics];
    for (BKIOSCanvasView *sub in _subSurfaces.allValues) {
        if (!sub.window) continue;
        [sub layoutIfNeeded];
        [sub updateSubSurfaceDrawableMetrics];
    }
    BOOL prevForce = slot->force_sync_present;
    slot->force_sync_present = YES;
    [self runBloodTick:CACurrentMediaTime()];
    slot->force_sync_present = prevForce;
}

/// Runs an app that plays sound in the background so that it starts the next song and follows the buttons on the lock
/// screen. Nobody sees it and iOS allows no GPU work there, so nothing is drawn. The first frame back in the foreground shows
/// what changed. Without the background mode "audio" iOS gives the app no time for this, and it waits.
/// Returns whether the audio tick handled the wake, including a tick already queued.
- (BOOL)runBackgroundTick {
    if (_isSubSurface) return [_masterCanvas runBackgroundTick];
    return [self runBackgroundTickWithTurnsLeft:0];
}

- (BOOL)runBackgroundTickWithTurnsLeft:(unsigned)turnsLeft {
    if (!_suspended || !_reclaimedBackgroundDrawables || _inTick) return NO;
    if (![[NSBundle.mainBundle objectForInfoDictionaryKey:@"UIBackgroundModes"] containsObject:@"audio"]) return NO;
    uint64_t handle = self.bkHandle;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || slot->canvas != self || !_appOpened) return NO;
    // Only an external wake sizes the budget. Allow one extra turn for a
    // command arriving during a tick, even after 256 full 64-event polls.
    if (!turnsLeft) {
        uint32_t waiting = (slot->ev_head + slot->ev_cap - slot->ev_tail) % slot->ev_cap;
        unsigned turns = (waiting + 63u) / 64u + 1u;
        if (slot->background_turns_pending) {
            // The scheduled block will pick up this wake's backlog too.
            slot->background_turns_pending = MAX(slot->background_turns_pending, turns);
            return YES;
        }
        turnsLeft = MAX(33u, turns);
    }
    uint64_t polled = slot->ev_polled;
    bk_ask_background_time();
    _suspended = NO;
    BOOL previous = g_in_background_tick;
    g_in_background_tick = YES;
    [self runBloodTick:CACurrentMediaTime() backgroundAudio:YES];
    g_in_background_tick = previous;
    if (!_reclaimedBackgroundDrawables) return YES; // Resumed during the tick.
    _suspended = YES;
    _displayLink.paused = YES;

    // Only a poll counts as progress. Overflow also moves the tail, and a real
    // poll can be followed by enough new events to fill the ring again.
    if (slot->handle != handle || slot->canvas != self) return YES;
    if (turnsLeft == 1 || slot->ev_polled == polled || slot->ev_tail == slot->ev_head) return YES;
    slot->background_turns_pending = turnsLeft - 1;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        BkWindowSlot *live = bk_slot_get(handle);
        if (!live) return;
        unsigned remaining = live->background_turns_pending;
        live->background_turns_pending = 0;
        BKIOSCanvasView *canvas = weakSelf;
        if (live->canvas == canvas && live->ev_tail != live->ev_head) {
            [canvas runBackgroundTickWithTurnsLeft:remaining];
        }
    });
    return YES;
}

/// Something was handed to this window from another thread: a worker's messages, a timer, a wake. For as long as iOS lets an
/// app run in the background it takes those, also one that plays no sound. That one sees that it is suspended
/// (`bk_window_is_suspended`) and stops before it would draw. Should it draw all the same, nothing reaches the GPU.
- (void)runBackgroundTickForNews {
    if (_isSubSurface) { [_masterCanvas runBackgroundTickForNews]; return; }
    if ([self runBackgroundTick]) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || slot->ev_head == slot->ev_tail) return; // it was read
    [self runUndrawnTick];
}

/// One tick of a suspended app. The app sees that it is suspended and draws nothing.
- (void)runUndrawnTick {
    if (!_suspended || _inTick || _inPreTransitionDraw || !_appOpened || !bk_ios_app_tick) return;
    _inTick = YES;
    g_in_background_tick = YES;
    (void)bk_ios_app_tick(_appHandle, self.bkHandle, [self frameTime:CACurrentMediaTime()]);
    g_in_background_tick = NO;
    _inTick = NO;
}

/// Lets a suspended app read everything up to event `number` before this returns, in order and without drawing. A tick may
/// read only 64 events, and the turns of an app that plays sound would leave the rest for later. Asks iOS for no time.
/// Returns whether the event was read. An app that stops reading ends it.
- (BOOL)deliverEventsThrough:(uint64_t)number {
    uint64_t handle = self.bkHandle;
    BkWindowSlot *slot = bk_slot_get(handle);
    while (bk_event_is_unread(slot, number)) {
        uint64_t polled = slot->ev_polled;
        [self runUndrawnTick];
        slot = bk_slot_get(handle);
        if (slot && slot->ev_polled == polled) return NO;
    }
    return slot != NULL;
}

- (double)frameTime:(double)now {
    // Immediate layout and tile passes may precede the last predicted presentation.
    _lastTickTime = fmax(now, _lastTickTime);
    bk_ios_session_anchor(_lastTickTime);
    return _lastTickTime - g_ios_session_t0;
}

/// Exact overlap of a keyboard rect (already in the canvas's own coordinate space) with the
/// canvas: the intersection **height**, never `maxY - minY`. A floating/undocked keyboard
/// away from this canvas yields 0 pt instead of a bogus screen-bottom push.
static CGFloat bk_ios_keyboard_overlap_height(CGRect viewBounds, CGRect keyboardRect) {
    if (CGRectIsNull(viewBounds) || CGRectIsNull(keyboardRect)) return 0.0;
    CGRect inter = CGRectIntersection(viewBounds, keyboardRect);
    if (CGRectIsNull(inter) || inter.size.width < 0.5 || inter.size.height <= 0.5) return 0.0;
    return fmax(0.0, CGRectGetHeight(inter));
}

CGFloat bk_r2_ios_keyboard_overlap(CGRect viewBounds, CGRect keyboardRect) {
    return bk_ios_keyboard_overlap_height(viewBounds, keyboardRect);
}

/// Samples this canvas's `UIKeyboardLayoutGuide` (in its own coordinate space). Returns YES if changed.
- (BOOL)sampleKeyboardGuide {
    if (!self.window) return NO;
    CGRect guide = self.keyboardLayoutGuide.layoutFrame;
    CGFloat overlap = bk_ios_keyboard_overlap_height(self.bounds, guide);
    if (fabs(overlap - _bkKeyboardHeightPt) < 0.5) return NO;
    _bkKeyboardHeightPt = overlap;
    return YES;
}

/// Samples master + all sub-surface canvases. Per-canvas overlap tracks the real keyboard during
/// show/hide/interactive-dismiss/fold frames with no screen-space notification math.
- (BOOL)sampleKeyboardGuides {
    BOOL changed = [self sampleKeyboardGuide];
    for (BKIOSCanvasView *sub in _subSurfaces.allValues) {
        if ([sub sampleKeyboardGuide]) changed = YES;
    }
    if (!changed) return NO;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        float newH = (float)_bkKeyboardHeightPt;
        BOOL slotChanged = fabsf(slot->keyboard_height_pt - newH) >= 0.5f;
        slot->keyboard_height_pt = newH;
        if (slotChanged) {
            BkEvent ev = {0};
            ev.kind = BK_EV_KEYBOARD_CHANGED;
            ev.x = newH;
            ev.a = newH > 1.0f ? 1u : 0u;
            bk_slot_push_event(slot, ev);
        }
    }
    [self requestDisplayLinkWake:YES];
    return YES;
}

- (void)runBloodTick:(double)now {
    [self runBloodTick:now backgroundAudio:NO];
}

- (void)runBloodTick:(double)now backgroundAudio:(BOOL)backgroundAudio {
    if (_suspended || _inTick || !_appOpened || !bk_ios_app_tick) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || slot->width_pt < 1.0f || slot->height_pt < 1.0f) return;

    _inTick = YES;
    g_in_frame_tick = YES;
    _wakeAsked = NO;  // this frame answers everything asked for until now
    // Per-canvas keyboard guide is the single source of truth; sample before the app tick.
    [self sampleKeyboardGuides];
    uint64_t polled = slot->ev_polled;
    double tickStart = CACurrentMediaTime();
    bk_scroll_log_begin_tick(slot->metal, tickStart);
    // Wrap the entire tick (native text sync + Metal present) in one atomic CATransaction so
    // hosted UITextField/UITextView frames commit in the exact same vsync as [drawable present]!
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    slot->background_tick_active = backgroundAudio;
    uint32_t req = bk_ios_app_tick(_appHandle, self.bkHandle, [self frameTime:now]);
    slot->background_tick_active = NO;
    [CATransaction commit];
    bk_scroll_log_end_tick(slot->metal, CACurrentMediaTime());
    g_in_frame_tick = NO;
    // Drain UIKit animations queued during the frame right after CATransaction commit so
    // pushes, pops, sheets, detent changes, animated scrolls, and switch toggles animate natively!
    if (g_after_frame.count > 0) {
        NSArray<dispatch_block_t> *after = [g_after_frame copy];
        [g_after_frame removeAllObjects];
        for (dispatch_block_t b in after) {
            b();
        }
    }
    _inTick = NO;

    BOOL wantsFrame = (req & BK_IOS_REQ_WANTS_FRAME) != 0;
    BOOL wantsKb = (req & BK_IOS_REQ_WANTS_KEYBOARD) != 0;
    if (wantsKb != _wantsKeyboard) {
        [self setKeyboardVisible:wantsKb keyboardType:0 returnKeyType:0];
    }
    BOOL kbSettling = CACurrentMediaTime() < _keyboardWakeUntil;

    // A push that changes the safe area, or a field that takes the keyboard, can ask for the next frame while this one is
    // drawn. Pausing now would leave that change waiting for the next touch. (An app that reads no events gets no more ticks.)
    BOOL queued = slot->ev_head != slot->ev_tail && slot->ev_polled != polled;
    if ((wantsFrame && !_onDemand) || _wakeAsked || queued || kbSettling || [self hasMovingSwipeRow] ||
        _turning || (_hostedBars && [_hostedBars hasActiveSplitAnimation])) {
        _reclaimedIdle = NO;
        _idlePurgeGen++;
        _displayLink.paused = NO;
        if (self.metalLayer.maximumDrawableCount != 3) {
            self.metalLayer.maximumDrawableCount = 3;
        }
    } else {
        // Nothing is animating: pause CADisplayLink immediately so discrete state changes draw
        // 1 frame instead of spinning at 120 fps for 0.75 s! Keep the 0.75 s delay only for
        // dropping maximumDrawableCount and marking ring buffers volatile.
        _displayLink.paused = YES;
        if (!_reclaimedIdle) {
            uint64_t gen = ++_idlePurgeGen;
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.75 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                BKIOSCanvasView *s = weakSelf;
                if (!s || s->_idlePurgeGen != gen || !s->_displayLink.paused || s->_suspended || s->_reclaimedIdle) return;
                if (s.metalLayer.maximumDrawableCount != 2) {
                    s.metalLayer.maximumDrawableCount = 2;
                }
                BkWindowSlot *sl = bk_slot_get(s.bkHandle);
                if (sl && sl->metal) {
                    bk_metal_set_volatile(sl->metal, YES);
                    s->_reclaimedIdle = YES;
                }
            });
        }
    }
}

- (BOOL)isSuspended {
    return _suspended;
}

- (void)runPreTransitionDrawPass {
    if (_suspended || _inPreTransitionDraw || !_appOpened || !bk_ios_app_tick) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || slot->width_pt < 1.0f || slot->height_pt < 1.0f) return;
    _inPreTransitionDraw = YES;
    BOOL prevInFrame = g_in_frame_tick;
    g_in_frame_tick = YES;
    [self sampleKeyboardGuides];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    uint32_t req = bk_ios_app_tick(_appHandle, self.bkHandle, [self frameTime:CACurrentMediaTime()]);
    [CATransaction commit];
    g_in_frame_tick = prevInFrame;
    if (g_after_frame.count > 0) {
        NSArray<dispatch_block_t> *after = [g_after_frame copy];
        [g_after_frame removeAllObjects];
        for (dispatch_block_t b in after) b();
    }
    _inPreTransitionDraw = NO;
    if ((req & BK_IOS_REQ_WANTS_FRAME) != 0u) {
        [self requestDisplayLinkWake:YES];
    }
}

- (void)settleTileHitAxIfNeeded {
    if (!_tileHitAxStale || g_in_frame_tick || _inTick || _inPreTransitionDraw) return;
    _tileHitAxStale = NO;
    BKIOSCanvasView *master = _isSubSurface ? _masterCanvas : self;
    if (master) [master runPreTransitionDrawPass];
}

- (void)runTileFillPassForScrollId:(uint32_t)scrollId dirtyY0:(float)dirtyY0 dirtyY1:(float)dirtyY1 {
    if (_suspended || _inTick || _inPreTransitionDraw || !_appOpened || !bk_ios_app_tick) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || slot->width_pt < 1.0f || slot->height_pt < 1.0f) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_WAKE;
    ev.a = scrollId;
    ev.b = 1u;
    ev.dx = dirtyY0;
    ev.dy = dirtyY1;
    bk_slot_push_event(slot, ev);

    _inTick = YES;
    g_in_frame_tick = YES;
    double tickStart = CACurrentMediaTime();
    bk_scroll_log_begin_tick(slot->metal, tickStart);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    uint32_t req = bk_ios_app_tick(_appHandle, self.bkHandle, [self frameTime:tickStart]);
    [CATransaction commit];
    bk_scroll_log_end_tick(slot->metal, CACurrentMediaTime());
    g_in_frame_tick = NO;
    if (g_after_frame.count > 0) {
        NSArray<dispatch_block_t> *after = [g_after_frame copy];
        [g_after_frame removeAllObjects];
        for (dispatch_block_t b in after) b();
    }
    _inTick = NO;
    if ((req & BK_IOS_REQ_WANTS_FRAME) != 0u) {
        [self requestDisplayLinkWake:YES];
    }
}

/// Frees every tile nobody can see. A page under another one or in another tab gives up all of its own, and is
/// drawn again right before it comes back (see redrawDroppedTiles). What is on screen stays: iOS takes its
/// picture for the app switcher after the app has gone to the background.
- (void)reclaimTiledScrollMemory {
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (!e.tilePool) continue;
        BKIOSHostedScrollView *sv = e.scrollView;
        if (!self.window || self.hidden || !sv || sv.hidden) {
            [e.tilePool clearAll];
            _tilesDropped = _tiledBgOnly;
        } else {
            CGRect visR = CGRectMake(sv.contentOffset.x, sv.contentOffset.y,
                                     sv.bounds.size.width, sv.bounds.size.height);
            [e.tilePool trimIdleForVisibleRect:visR contentSize:sv.contentSize];
        }
    }
    if (!_isSubSurface && _subSurfaces.count > 0) {
        for (BKIOSCanvasView *sub in _subSurfaces.allValues) {
            [sub reclaimTiledScrollMemory];
        }
    }
}

/// Call when a page is about to come back, before UIKit shows it: an empty page would flash otherwise, or one that still
/// shows what was true when it was covered (light, after a change to dark).
- (void)redrawDroppedTiles {
    BKIOSCanvasView *master = _isSubSurface ? _masterCanvas : self;
    if (!master || g_in_frame_tick || master->_inTick || master->_inPreTransitionDraw) return;
    if (!_bkOutOfSight && !_tilesDropped && (_tiledBgOnly || !_bkNeedsDraw)) return;
    _bkOutOfSight = NO;
    _bkNeedsDraw = YES;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    BOOL prevForce = slot ? slot->force_sync_present : NO;
    if (slot && !_tiledBgOnly) slot->force_sync_present = YES;
    [master runPreTransitionDrawPass];
    if (slot && !_tiledBgOnly) slot->force_sync_present = prevForce;
}

/// Synchronously draws this page before UIKit commits a tab change so neither tiled nor untiled
/// pages flash a blank or stale first frame.
- (void)redrawSynchronouslyBeforeTransition {
    BKIOSCanvasView *master = _isSubSurface ? _masterCanvas : self;
    if (!master || g_in_frame_tick || master->_inTick || master->_inPreTransitionDraw) return;
    _bkNeedsDraw = YES;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    BOOL prevForce = slot ? slot->force_sync_present : NO;
    if (slot) slot->force_sync_present = YES;
    [master runPreTransitionDrawPass];
    if (slot) slot->force_sync_present = prevForce;
}

/// Draws and commits the finished first frame synchronously with `presentsWithTransaction`
/// inside `scene:willConnectToSession:` so UIKit fades the launch screen directly into the
/// settled app (final scale, bars, safe areas, and status bar style) with zero black or oversized flash.
- (void)renderSynchronousLaunchFrame {
    if (_isSubSurface || !self.window) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !slot->metal) return;

    _suspended = NO;
    _reclaimedBackgroundDrawables = NO;
    slot->window = self.window;
    if (slot->pending_appearance == 1) {
        self.window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    } else if (slot->pending_appearance == 2) {
        self.window.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
    }

    [self.window layoutIfNeeded];
    [self updateDrawableMetrics];
    [self checkLayoutRegionsChanged:NO];

    if (!_appOpened && bk_ios_app_open) {
        _appHandle = bk_ios_app_open(self.bkHandle);
        _appOpened = YES;
    }
    if (!_appOpened || !bk_ios_app_tick) return;

    BOOL prevForce = slot->force_sync_present;
    slot->force_sync_present = YES;

    BOOL hadHostedBars = (_hostedBars != nil);
    NSUInteger prevSubs = _subSurfaces.count;
    [self runBloodTick:CACurrentMediaTime()];

    // If pass 1 attached hosted UITabBarController / UINavigationController / UISplitViewController
    // or created page sub-surfaces, lay them out immediately so UIKit populates exact safe areas & bounds,
    // then run a second synchronous pass so the committed first frame is 100% settled!
    [self.window layoutIfNeeded];
    [self updateDrawableMetrics];
    for (BKIOSCanvasView *sub in _subSurfaces.allValues) {
        [sub updateSubSurfaceDrawableMetrics];
    }
    if ((!hadHostedBars && _hostedBars != nil) || _subSurfaces.count > prevSubs) {
        [self checkLayoutRegionsChanged:NO];
        [self runBloodTick:CACurrentMediaTime()];
    }

    slot->force_sync_present = prevForce;
    if (self.window.rootViewController) {
        [self.window.rootViewController setNeedsStatusBarAppearanceUpdate];
    }
    [self requestDisplayLinkWake:YES];
}

/// Restores full-resolution drawables and synchronously presents a fresh frame with
/// `presentsWithTransaction` when returning from background so the first foreground commit is crisp.
- (void)renderSynchronousResumeFrame {
    if (_isSubSurface) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    if (!_suspended && !_reclaimedBackgroundDrawables) return;

    bk_end_background_time();
    [self setSceneGPUActive:YES];
    [self updatePowerPolicy];
    // The app hears that it is back while it still draws nothing. From here on even a layout pass can show a frame.
    _suspended = YES;
    BkEvent ev = {0};
    ev.kind = BK_EV_LIFECYCLE;
    ev.a = 3;
    bk_slot_push_event(slot, ev);
    [self deliverEventsThrough:slot->ev_pushed];
    slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    _suspended = NO;
    _reclaimedBackgroundDrawables = NO;
    bk_image_restore_textures(self.bkHandle, slot->metal);
    if (self.window) {
        slot->window = self.window;
        [self.window layoutIfNeeded];
    }
    [self updateDrawableMetrics];
    for (BKIOSCanvasView *sub in _subSurfaces.allValues) {
        [sub updateSubSurfaceDrawableMetrics];
        sub.bkNeedsDraw = YES;
    }
    BkEvent aev = {0};
    aev.kind = BK_EV_APPEARANCE_CHANGED;
    aev.b = (self.bkSystemTraits.userInterfaceStyle == UIUserInterfaceStyleDark) ? 1u : 0u;
    bk_slot_push_event(slot, aev);

    if (_appOpened && bk_ios_app_tick && slot->metal) {
        BOOL prevForce = slot->force_sync_present;
        slot->force_sync_present = YES;
        [self runBloodTick:CACurrentMediaTime()];
        slot->force_sync_present = prevForce;
    }
    [self requestDisplayLinkWake:YES];
}

/// When the frame being drawn is due on screen.
- (double)bkFrameTarget { return fmax(_displayLink.targetTimestamp, CACurrentMediaTime()); }

- (void)onDisplayLink:(CADisplayLink *)link {
    if (_suspended) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    bk_scroll_log_note_display_link(link.timestamp, link.targetTimestamp);
    [self tickHostedSwipeRows];
    double now = link.targetTimestamp;
    if (!isfinite(now) || now <= link.timestamp) now = CACurrentMediaTime();
    BkEvent ev = {0};
    ev.kind = BK_EV_FRAME_TICK;
    ev.dy = (float)now;
    bk_slot_push_event(slot, ev);
    [self runBloodTick:now];
}

- (void)requestDisplayLinkWake:(BOOL)immediate {
    if (_isSubSurface && _masterCanvas) {
        [_masterCanvas requestDisplayLinkWake:immediate];
        return;
    }
    (void)immediate;
    _wakeAsked = YES;
    _reclaimedIdle = NO;
    _idlePurgeGen++;
    if (_suspended) return;
    // Unpause CADisplayLink so the next vsync tick renders once (avoids extra synchronous present per touch event)
    _displayLink.paused = NO;
}

- (void)setDisplayLinkPaused:(BOOL)paused {
    if (!paused) {
        [self requestDisplayLinkWake:YES];
        return;
    }
    // Inside a tick the end of the tick decides. Outside, a frame that was asked for comes first.
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (_inTick || _wakeAsked || (slot && slot->ev_head != slot->ev_tail)) return;
    _displayLink.paused = YES;
}

/// The system had no drawable to give. The frame is still owed, so it is asked for again, a few times at most.
- (void)notePresent:(BOOL)ok {
    if (_isSubSurface && _masterCanvas) {
        if (!ok) self.bkNeedsDraw = YES;
        [_masterCanvas notePresent:ok];
        return;
    }
    if (ok) {
        _failedPresents = 0;
    } else if (self.window && !_suspended && ++_failedPresents <= 3) {
        [self requestDisplayLinkWake:YES];
    }
}

- (BOOL)isDisplayLinkPaused {
    return _displayLink ? _displayLink.paused : YES;
}

// ----------------------------------------------------------------------------
// Lifecycle, Keyboard & Accessibility Notifications
// ----------------------------------------------------------------------------

- (BOOL)sceneStillBackgrounded {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    UIWindowScene *scene = slot ? slot->window.windowScene : nil;
    return scene && scene.activationState == UISceneActivationStateBackground;
}

- (void)onAppDidBecomeActive:(NSNotification *)note {
    (void)note;
    if ([self sceneStillBackgrounded]) return;
    if (_reclaimedBackgroundDrawables) [self renderSynchronousResumeFrame];
    _suspended = NO;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        [self updateDrawableMetrics];
        for (BKIOSCanvasView *sub in _subSurfaces.allValues) {
            [sub updateSubSurfaceDrawableMetrics];
        }
        BkEvent ev = {0};
        ev.kind = BK_EV_LIFECYCLE;
        ev.a = 0;
        bk_slot_push_event(slot, ev);
        BkEvent aev = {0};
        aev.kind = BK_EV_APPEARANCE_CHANGED;
        aev.b = (self.bkSystemTraits.userInterfaceStyle == UIUserInterfaceStyleDark) ? 1u : 0u;
        bk_slot_push_event(slot, aev);
    }
    [self requestDisplayLinkWake:YES];
}

- (UITraitCollection *)bkSystemTraits {
    BKIOSCanvasView *root = _isSubSurface ? _masterCanvas : self;
    UIViewController *vc = root.bkRootViewController;
    return vc ? vc.traitCollection : (root.superview ? root.superview.traitCollection : self.traitCollection);
}

- (void)bkSystemAppearanceChanged {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_APPEARANCE_CHANGED;
    ev.b = (self.bkSystemTraits.userInterfaceStyle == UIUserInterfaceStyleDark) ? 1u : 0u;
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}

- (void)cancelActiveReorderAndContextMenus {
    [self cleanupLiftedContextMenuPreview];
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.swipeHost) {
            [e.swipeHost endReorderSnapshotMode];
        }
    }
    for (BKIOSCanvasView *sub in _subSurfaces.allValues) {
        [sub cancelActiveReorderAndContextMenus];
    }
}

- (void)onAppWillResignActive:(NSNotification *)note {
    (void)note;
    [self cancelActiveReorderAndContextMenus];
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_LIFECYCLE;
        ev.a = 1;
        bk_slot_push_event(slot, ev);
        [self requestDisplayLinkWake:YES];
    }
}

- (void)onAppDidEnterBackground:(NSNotification *)note {
    (void)note;
    if (_reclaimedBackgroundDrawables) return;
    [self cancelActiveReorderAndContextMenus];
    _suspended = YES;
    _displayLink.paused = YES;
    [_hostedBars endAllSplitSlides];
    _touchCount = 0;
    _primaryTouchId = 0;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_LIFECYCLE;
        ev.a = 2;
        bk_slot_push_event(slot, ev);
        // The display link is paused. Let Blood evict pictures and cancel requests
        // synchronously, before draining the command buffers that own their textures.
        bk_slot_push_event(slot, (BkEvent){ .kind = BK_EV_MEMORY_WARNING });
        [self deliverEventsThrough:slot->ev_pushed];
        slot = bk_slot_get(self.bkHandle);
        if (!slot) return;
        _reclaimedBackgroundDrawables = YES;
        [self discardGlass];
        if (slot->metal) {
            // Reclaim iOS GPU surfaces immediately so Jetsam keeps our background footprint tiny
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            self.metalLayer.drawableSize = CGSizeMake(1.0, 1.0);
            for (BKIOSCanvasView *sub in _subSurfaces.allValues) {
                sub.metalLayer.drawableSize = CGSizeMake(1.0, 1.0);
                sub.bkNeedsDraw = YES;
            }
            [CATransaction commit];
            [self reclaimTiledScrollMemory];
            bk_metal_reclaim_memory(slot->metal);
            bk_image_park_textures(slot->metal);
        }
        bk_image_http_clear_caches_and_waiting(self.bkHandle);
        [self setSceneGPUActive:NO];
        // Something came while it did, such as a button of the lock screen. An app that plays sound goes on with that.
        slot = bk_slot_get(self.bkHandle);
        if (slot && slot->ev_head != slot->ev_tail) [self runBackgroundTick];
    }
}

- (void)onAppWillEnterForeground:(NSNotification *)note {
    (void)note;
    if (![self sceneStillBackgrounded]) [self renderSynchronousResumeFrame];
}

- (void)onPowerStateChanged:(NSNotification *)note {
    (void)note;
    if (NSThread.isMainThread) [self updatePowerPolicy];
    else dispatch_async(dispatch_get_main_queue(), ^{ [self updatePowerPolicy]; });
}

- (void)handleMemoryPressure {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || CACurrentMediaTime() < _pressureUntil) return;
    _pressureUntil = CACurrentMediaTime() + 0.5;
    [self discardGlass];
    [self reclaimTiledScrollMemory];
    if (slot->metal) bk_metal_reclaim_memory(slot->metal);
    bk_image_http_clear_caches_and_waiting(self.bkHandle);
    bk_slot_push_event(slot, (BkEvent){ .kind = BK_EV_MEMORY_WARNING });
    if (_suspended) [self deliverEventsThrough:slot->ev_pushed];
    else [self requestDisplayLinkWake:YES];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
        [weakSelf requestDisplayLinkWake:YES];
    });
}

- (void)onSignificantTimeChanged:(NSNotification *)note {
    (void)note;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_SIGNIFICANT_TIME_CHANGE;
        ev.timestamp_s = CACurrentMediaTime();
        bk_slot_push_event(slot, ev);
    }
    [self requestDisplayLinkWake:YES];
}

- (void)onA11yChanged:(NSNotification *)note {
    (void)note;
    bk_reduce_motion_set_system(UIAccessibilityIsReduceMotionEnabled() ? 1u : 0u);
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_APPEARANCE_CHANGED;
    ev.b = (self.bkSystemTraits.userInterfaceStyle == UIUserInterfaceStyleDark) ? 1u : 0u;
    ev.c = UIAccessibilityIsReduceTransparencyEnabled() ? 1u : 0u;
    // Rows and their selection cues may be resident in a scroll tile.
    // A preference wake must schedule a full frame even while idle.
    _bkNeedsDraw = YES;
    for (BKIOSCanvasView *page in _subSurfaces.allValues) page.bkNeedsDraw = YES;
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}

- (void)textSizeChanged {
    // The navigation bar may get the new text size after this view.
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf fitSearchBarToTextSize]; });
}

/// When the text size changes, UIKit gives an open search field another height but leaves the navigation bar and the page's
/// inset as they are: larger text is squeezed into the old bar, and smaller text stands in a bar that is too high.
- (void)fitSearchBarToTextSize {
    if (!_isSubSurface && _hostedBars.multiSurface) return; // each page has a canvas that does this
    UIViewController *page = _isSubSurface ? _bkOwnerVC : [_hostedBars activeContentViewController];
    UINavigationController *nav = page.navigationController;
    UISearchController *search = page.navigationItem.searchController;
    if (!search || search.isActive || nav.topViewController != page || nav.navigationBarHidden || !nav.viewIfLoaded.window) return;
    UINavigationBar *bar = nav.navigationBar;
    UIScrollView *list = _primaryEdgeScroll;
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.scrollView == list && e.openBarHasSearch) e.openBar = [bar sizeThatFits:bar.bounds.size].height;
    }
    // A page that is scrolled down stays where it is: UIKit opens its bar to the right height on the way up. A field that is
    // hidden at the top, as on iPhone until the page is pulled down, stays hidden.
    if (list && list.contentOffset.y + list.adjustedContentInset.top > 1.0) return;
    if (search.searchBar.bounds.size.height <= 1.0) return;
    [bar sizeToFit];
    [nav.view setNeedsLayout];
    [nav.view layoutIfNeeded];
}

/// Whether the cursor is in the search field of one of the pages.
- (BOOL)searchHasKeyboard {
    for (BKIOSCanvasView *sub in _subSurfaces.allValues) {
        if (sub.bkOwnerVC.navigationItem.searchController.searchBar.searchTextField.isFirstResponder) return YES;
    }
    return NO;
}

- (void)onKeyboardWillChangeFrame:(NSNotification *)note {
    (void)note;
    // Wake-only: the per-canvas UIKeyboardLayoutGuide is sampled every tick (exact through
    // interactive dismissal, floating/split keyboards, Duo folds & Stage Manager offsets).
    _keyboardWakeUntil = CACurrentMediaTime() + 0.4;
    [self requestDisplayLinkWake:YES];
}

- (void)onKeyboardWillHide:(NSNotification *)note {
    (void)note;
    // Never zero early on WillHide: interactive dismissal is still on screen until the guide
    // reports 0; sampling tracks it continuously and handles cancelled dismissals.
    _keyboardWakeUntil = CACurrentMediaTime() + 0.4;
    [self requestDisplayLinkWake:YES];
}

// ----------------------------------------------------------------------------
// Behind-Canvas Native UIGlassEffect (iOS 26+) / UIVisualEffectView Pool
// ----------------------------------------------------------------------------
// A view stays in the pool under its key until its glass has gone. A region that comes back before that gets the same view
// again: two of them on top of each other would blur the page twice.

/// The accessibility settings that decide what stands in for glass: bit 0 Reduce Transparency, bit 1 Increase Contrast. They are
/// part of a view's key, so that turning one on or off makes new views.
static uint32_t bk_ios_glass_prefs(void) {
    return (UIAccessibilityIsReduceTransparencyEnabled() ? 1u : 0u) | (UIAccessibilityDarkerSystemColorsEnabled() ? 2u : 0u);
}
static NSNumber *bk_ios_glass_key(const BkGlassRegion *r, uint32_t prefs) {
    return @((uint64_t)r->id | ((uint64_t)(r->style & 0xFFFFu) << 32) | ((uint64_t)prefs << 48));
}

- (void)setBehindWindowMode:(uint32_t)mode {
    BOOL opaque = (mode == BK_BACKDROP_OPAQUE);
    self.opaque = opaque;
    self.backgroundColor = opaque ? [UIColor systemBackgroundColor] : [UIColor clearColor];
    self.metalLayer.opaque = opaque;
    _hasCachedPageBg = NO;
}

- (void)discardGlass {
    for (UIVisualEffectView *view in _glassViews.allValues) [view removeFromSuperview];
    [_glassViews removeAllObjects];
    [_glassContainer removeFromSuperview];
    _glassContainer = nil;
    for (BKIOSCanvasView *sub in _subSurfaces.allValues) [sub discardGlass];
}

- (BOOL)allowsBlur {
    BKIOSCanvasView *master = _isSubSurface ? _masterCanvas : self;
    return master && !master->_onDemand && !master->_suspended && CACurrentMediaTime() >= master->_pressureUntil;
}

- (void)syncGlassRegions:(const BkGlassRegion *)regions count:(size_t)count {
    if (!_materialHost || ![self allowsBlur] || (count == 0 && _glassViews.count == 0)) return;
    uint32_t prefs = bk_ios_glass_prefs();
    for (NSNumber *key in _glassViews.allKeys) {
        if (key.unsignedLongLongValue >> 48 == prefs) continue;
        [_glassViews[key] removeFromSuperview];
        [_glassViews removeObjectForKey:key];
    }
    if (prefs != 0u) {
        [_glassContainer removeFromSuperview];
        _glassContainer = nil;
    }
    NSMutableSet<NSNumber *> *seen = [NSMutableSet setWithCapacity:count];
    for (size_t i = 0; i < count; i++) {
        const BkGlassRegion *r = &regions[i];
        if (r->alpha <= 0.001f || r->w <= 0 || r->h <= 0) continue;
        NSNumber *key = bk_ios_glass_key(r, prefs);
        [seen addObject:key];
        BKIOSGlassView *vev = (BKIOSGlassView *)_glassViews[key];
        if (!vev && prefs != 0u) {
            vev = [[BKIOSGlassView alloc] initWithEffect:nil];
            vev.userInteractionEnabled = NO;
            [vev showSolidWithTint:nil];
            [_materialHost addSubview:vev];
            _glassViews[key] = vev;
        } else if (!vev) {
            UIView *host = _materialHost;
            UIVisualEffect *fx = nil;
            if (@available(iOS 26.0, *)) {
                if (r->style <= 1) {
                    if (!_glassContainer) {
                        UIGlassContainerEffect *container = [UIGlassContainerEffect new];
                        container.spacing = 12;
                        _glassContainer = [[UIVisualEffectView alloc] initWithEffect:container];
                        _glassContainer.frame = host.bounds;
                        _glassContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                        [host addSubview:_glassContainer];
                    }
                    host = _glassContainer.contentView;
                    fx = [UIGlassEffect effectWithStyle:r->style ? UIGlassEffectStyleClear : UIGlassEffectStyleRegular];
                }
            }
            if (!fx) fx = [UIBlurEffect effectWithStyle:r->style == 2 ? UIBlurEffectStyleSystemMaterial : UIBlurEffectStyleSystemUltraThinMaterial];
            vev = [[BKIOSGlassView alloc] initWithEffect:nil];
            vev.userInteractionEnabled = NO;
            vev.glass = fx;
            [host addSubview:vev];
            _glassViews[key] = vev;
            [vev setGone:NO then:nil];
        } else if (vev.gone) {
            [vev setGone:NO then:nil];
        }
        if (fabs(vev.alpha - r->alpha) > 0.002) vev.alpha = r->alpha;
        vev.frame = CGRectMake(r->x, r->y, r->w, r->h);
        if (!vev.glass) {
            vev.layer.cornerRadius = fmin(fmax(0.0, r->radius_pt), fmin(r->w, r->h) * 0.5);
        } else if (@available(iOS 26.0, *)) {
            vev.cornerConfiguration = r->radius_pt >= fmin(r->w, r->h) * 0.5
                ? UICornerConfiguration.capsuleConfiguration
                : [UICornerConfiguration configurationWithUniformRadius:[UICornerRadius fixedRadius:fmax(0, r->radius_pt)]];
        } else {
            vev.clipsToBounds = YES;
            vev.layer.cornerRadius = r->radius_pt;
            vev.layer.cornerCurve = kCACornerCurveContinuous;
        }
    }
    __weak typeof(self) weakSelf = self;
    (void)bk_reconcile_dict(_glassViews, seen, ^BOOL(id key, id value) {
        BKIOSGlassView *view = value;
        if (view.gone) return NO;
        if (!view.glass) {
            [view removeFromSuperview];
            return YES;
        }
        __weak BKIOSGlassView *weakView = view;
        [view setGone:YES then:^{
            BKIOSGlassView *old = weakView;
            BKIOSCanvasView *me = weakSelf;
            [old removeFromSuperview];
            if (me && old && me->_glassViews[key] == old) [me->_glassViews removeObjectForKey:key];
        }];
        return NO;
    });
}

- (void)setGlassRegionTint:(uint32_t)regionId r:(float)r g:(float)g b:(float)b a:(float)a interactive:(BOOL)interactive {
    for (NSNumber *k in _glassViews) {
        if ((uint32_t)(k.unsignedLongLongValue & 0xFFFFFFFFULL) != regionId) continue;
        BKIOSGlassView *vev = (BKIOSGlassView *)_glassViews[k];
        if (!vev.glass) [vev showSolidWithTint:a > 0.001f ? [UIColor colorWithRed:r green:g blue:b alpha:a] : nil];
        if (!vev.effect) continue;
        UIVisualEffect *fx = vev.effect;
        SEL tintSel = NSSelectorFromString(@"setTintColor:");
        if ([fx respondsToSelector:tintSel]) {
            UIColor *col = (a > 0.001f) ? [UIColor colorWithRed:r green:g blue:b alpha:a] : nil;
            ((void (*)(id, SEL, id))objc_msgSend)(fx, tintSel, col);
        }
        SEL intSel = NSSelectorFromString(@"setInteractive:");
        if ([fx respondsToSelector:intSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(fx, intSel, interactive);
        }
        vev.effect = fx;
        vev.glass = fx;
    }
}
