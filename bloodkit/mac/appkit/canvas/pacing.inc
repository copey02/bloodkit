/// How often a window may draw at most. A Mac that is too hot still gets each frame that is asked for by itself, as when
/// something was typed, but what moves by itself does so at 15 frames a second.
static float bk_link_max_fps(NSInteger screenFps, BOOL lowPower, NSProcessInfoThermalState heat) {
    float fps = screenFps >= 24 ? fminf((float)screenFps, 240.0f) : 60.0f;
    if (lowPower) fps = fminf(fps, 60.0f);
    if (heat == NSProcessInfoThermalStateSerious) fps = fminf(fps, 30.0f);
    if (heat == NSProcessInfoThermalStateCritical) fps = fminf(fps, 15.0f);
    return fps;
}

- (void)capDisplayLinkRate {
    if (@available(macOS 14.0, *)) {
        if (!_displayLink) return;
        // Someone else gave the link its rate
        if (_linkMaxFps > 0.0f && _displayLink.preferredFrameRateRange.maximum != _linkMaxFps) return;
        NSScreen *screen = self.window.screen ?: NSScreen.mainScreen;
        NSProcessInfo *info = NSProcessInfo.processInfo;
        float fps = bk_link_max_fps(screen.maximumFramesPerSecond, info.lowPowerModeEnabled, info.thermalState);
        if (fps == _linkMaxFps) return;
        _linkMaxFps = fps;
        _displayLink.preferredFrameRateRange = CAFrameRateRangeMake(fminf(60.0f, fps), fps, fps);
    }
}

- (void)setupDisplayLink {
    if (@available(macOS 14.0, *)) {
        BOOL wasPaused = _displayLink ? _displayLink.paused : YES;
        BOOL had = _displayLink != nil;
        CAFrameRateRange prevRange = _displayLink.preferredFrameRateRange;
        if (_displayLink) {
            [_displayLink invalidate];
            _displayLink = nil;
        }
        _displayLink = [self displayLinkWithTarget:self selector:@selector(onDisplayLink:)];
        if (had) _displayLink.preferredFrameRateRange = prevRange;
        else _linkMaxFps = 0.0f;
        [self capDisplayLinkRate];
        _displayLink.paused = wasPaused;
        _dlPaused = wasPaused;
        [_displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    }
}

// A covered window is still the source of the next picture during bk look mac.
static BOOL bk_window_occluded(NSWindow *window) {
    if (window.occlusionState & NSWindowOcclusionStateVisible) return NO;
    const char *force = getenv("BK_LOOK_FORCE_DRAW");
    return !force || strcmp(force, "1") != 0;
}

/// Whether nothing of this window shows. Its sheets and popovers draw with the same engine and can lie next to it, or cover
/// all of it, so they count too. Before its first frame a window isn't hidden, only not there yet.
- (BOOL)nobodySees {
    if (_isSubSurface) return _masterCanvas ? [_masterCanvas nobodySees] : NO;
    NSWindow *win = self.window;
    if (!_hiddenWindow || !win) return NO;
    if (g_displays_asleep) return YES;
    BOOL (^shows)(NSWindow *) = ^BOOL(NSWindow *w) {
        return w.visible && !w.miniaturized && !bk_window_occluded(w);
    };
    if (shows(win)) return NO;
    for (NSWindow *w in win.sheets) if (shows(w)) return NO;
    for (NSWindow *w in win.childWindows) if (shows(w)) return NO;
    for (BKMacPopoverEntry *p in _popovers.allValues) if (p.subCanvas.window && shows(p.subCanvas.window)) return NO;
    return YES;
}

/// Before a frame. Not for a window that nobody sees: that would take back all the memory macOS was offered.
- (void)wakeEngine {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot && slot->metal && ![self nobodySees]) bk_metal_set_volatile(slot->metal, NO);
}

- (void)runDisplayLink {
    if (!_dlPaused || [self nobodySees]) return;
    _dlPaused = NO;
    _lastTickTime = CACurrentMediaTime();
    _displayLink.paused = NO;
}

- (double)refreshPeriod {
    double period = 0.0;
    if (_displayLinkDuration > 0.002 && _displayLinkDuration < 0.05) {
        period = _displayLinkDuration;
    } else {
        NSScreen *scr = self.window.screen ?: NSScreen.mainScreen;
        double fps = (scr && scr.maximumFramesPerSecond >= 24 && scr.maximumFramesPerSecond <= 240)
            ? (double)scr.maximumFramesPerSecond : 60.0;
        period = 1.0 / fps;
    }
    if (@available(macOS 14.0, *)) {
        if (_displayLink && _displayLink.preferredFrameRateRange.maximum >= 24.0f) {
            double maxPeriod = 1.0 / (double)_displayLink.preferredFrameRateRange.maximum;
            if (maxPeriod > period) period = maxPeriod;
        }
    }
    return period;
}

- (void)noteScreenChanged {
    if (_isSubSurface && _masterCanvas) {
        [_masterCanvas noteScreenChanged];
        return;
    }
    _displayLinkDuration = 0.0;
    [self capDisplayLinkRate];
}

- (void)disarmPacingDeadline {
    if (_pacingDeadlineTimer && _pacingDeadlineArmed) {
        dispatch_source_set_timer(_pacingDeadlineTimer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
        _pacingDeadlineArmed = NO;
    }
}

- (void)cancelPacingDeadline {
    if (_pacingDeadlineTimer) {
        dispatch_source_cancel(_pacingDeadlineTimer);
        _pacingDeadlineTimer = nil;
    }
    _pacingDeadlineArmed = NO;
    if (_restTimer) {
        dispatch_source_cancel(_restTimer);
        _restTimer = nil;
    }
    _restTimerRuns = NO;
}

- (void)armPacingDeadlineAfter:(double)delaySec {
    if (_isSubSurface && _masterCanvas) {
        [_masterCanvas armPacingDeadlineAfter:delaySec];
        return;
    }
    if (!_pacingDeadlineTimer) {
        _pacingDeadlineTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        if (!_pacingDeadlineTimer) return;
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(_pacingDeadlineTimer, ^{
            BKCanvasView *strong = weakSelf;
            if (strong) [strong handlePacingDeadline];
        });
        dispatch_source_set_timer(_pacingDeadlineTimer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
        dispatch_resume(_pacingDeadlineTimer);
    }
    int64_t ns = (int64_t)llround(fmax(0.001, delaySec) * (double)NSEC_PER_SEC);
    dispatch_source_set_timer(_pacingDeadlineTimer,
                              dispatch_time(DISPATCH_TIME_NOW, ns),
                              DISPATCH_TIME_FOREVER,
                              500000ULL);
    _pacingDeadlineArmed = YES;
}

- (void)handlePacingDeadline {
    _pacingDeadlineArmed = NO;
    if (!_pacingHold) return;
    _pacingHold = NO;
    // Only a release after the display tick can be late. The early scroll timer spends frame two
    // in this refresh and must not give a third input the equal-rate jitter allowance.
    _releasingFromDeadline = !_presentedInRefresh && _heldEventCount == 1;
    _heldEventCount = 0;
    _lastDeadlineEventTime = _lastHeldEventTime;
    _quietDisplayLinkTicks = 0;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    double now = CACurrentMediaTime();
    BkEvent ev = {0};
    ev.kind = BK_EV_FRAME_TICK;
    ev.dx = (float)[self refreshPeriod];
    ev.dy = (float)now;
    ev.timestamp_s = now;
    bk_slot_push_event(slot, ev);
}

- (BOOL)isPacingHeld {
    if (_isSubSurface && _masterCanvas) return [_masterCanvas isPacingHeld];
    if (!_pacingHold) return NO;
    double period = [self refreshPeriod];
    if (CACurrentMediaTime() - _lastPresentTime >= period * 2.0) {
        _pacingHold = NO;
        _heldEventCount = 0;
        _presentedInRefresh = NO;
        _presentedQueuedDrawable = NO;
        _viewScrollFramesInRefresh = 0;
        _admittingScrollFrame2 = NO;
        _releasingFromDeadline = NO;
        _presentedFromDeadline = NO;
        [self disarmPacingDeadline];
        BkWindowSlot *slot = bk_slot_get(self.bkHandle);
        if (slot && slot->ev_head == slot->ev_tail) {
            BkEvent ev = {0};
            ev.kind = BK_EV_FRAME_TICK;
            ev.dx = (float)period;
            ev.dy = (float)CACurrentMediaTime();
            bk_slot_push_event(slot, ev);
        }
        return NO;
    }
    return YES;
}

- (double)inputGapForPeriod:(double)period {
    if (!_presentedInRefresh || _presentedQueuedDrawable) return 0.0;
    if (_presentedInTransaction) return period * kBKTransactionFrameGap;
    if (_presentedWithViews && _viewScrollFramesInRefresh < 2 &&
        _lastPresentDur < period * kBKViewScrollBudget) {
        return period * kBKViewScrollFrameGap;
    }
    return 0.0;
}

- (BOOL)shouldPaceInputAt:(double)now {
    if (_isSubSurface && _masterCanvas) return [_masterCanvas shouldPaceInputAt:now];
    double period = [self refreshPeriod];
    // A single late async frame can catch up on the next equal-rate input. Scrolls and transactions keep
    // their own frame gaps. A peer wake is not input, and a burst must not reuse an older event's time.
    if (_presentedFromDeadline) {
        _presentedFromDeadline = NO;
        if (_presentedInRefresh && !_presentedInTransaction && !_presentedWithViews &&
            now - _lastDeadlineEventTime >= period * 0.72) {
            [self releasePacingHold];
            return NO;
        }
    }
    // A paused display link can miss the end of a refresh, even after just one frame. Don't carry that frame
    // across an idle gap as the first of a pair. A long first draw still needs a quiet gap after it finished.
    if (_presentedInRefresh && _presentedWithViews && !_presentedQueuedDrawable &&
        (now - _viewScrollRefreshStart) >= period * 0.92 &&
        (now - _lastPresentTime) >= period * (_viewScrollFramesInRefresh >= 2 ? 0.25 : 0.72)) {
        [self releasePacingHold];
        return NO;
    }
    double gap = [self inputGapForPeriod:period];
    double since = _presentedInTransaction ? (now - _lastPresentTime) : (now - (_lastPresentTime - _lastPresentDur));
    if (gap > 0.0 && since >= gap) {
        // Clear _presentedInRefresh so the immediate requestDisplayLinkWake:YES right after bk_slot_push_event does not
        // re-arm _pacingHold; _admittingScrollFrame2 preserves _viewScrollFramesInRefresh so Frame 3 is still held.
        _admittingScrollFrame2 = !_presentedInTransaction;
        _presentedInRefresh = NO;
        if (_pacingHold) {
            _pacingHold = NO;
            _heldEventCount = 0;
            [self disarmPacingDeadline];
        }
        return NO;
    }
    return [self shouldPaceWakeAt:now];
}

- (BOOL)shouldPaceWakeAt:(double)now {
    if (_isSubSurface && _masterCanvas) return [_masterCanvas shouldPaceWakeAt:now];
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || slot->is_headless || slot->awaiting_first_present) return NO;
    if (!_displayLink || [self nobodySees]) return NO; // no refresh would end the hold
    // While AppKit draws one window, a wake it sends to another still follows that window's display link.
    if (self.bkInLiveResize || self.isStepping || (g_live_tick_slot ? g_live_tick_slot == slot : bk_in_nested_loop())) return NO;
    // Once a new refresh has started (_presentedInRefresh == NO), let a fresh event draw immediately
    // together with any held events from the previous refresh (cancelling the coalesce deadline).
    if (!_presentedInRefresh) return NO;
    double period = [self refreshPeriod];
    // Already holding events for this refresh: stay held until onDisplayLink: starts the next refresh!
    if (_pacingHold) return YES;
    // Not holding yet: absorb normal +/-3.5 ms OS jitter on equal-rate 60/120 Hz streams (>= 0.72 * period),
    // while catching faster-than-refresh bursts (e.g. 120 Hz on 60 Hz = 0.50 * period).
    if ((now - _lastPresentTime) >= period * 0.72) {
        _presentedInRefresh = NO;
        _presentedQueuedDrawable = NO;
        _viewScrollFramesInRefresh = 0;
        _presentedFromDeadline = NO;
        return NO;
    }
    return YES;
}

- (void)armPacingHoldAt:(double)now {
    if (_isSubSurface && _masterCanvas) {
        [_masterCanvas armPacingHoldAt:now];
        return;
    }
    _heldEventCount++;
    _lastHeldEventTime = now;
    [self holdUntilNextRefreshAt:now];
    double gap = [self inputGapForPeriod:[self refreshPeriod]];
    if (gap > 0.0 && !_pacingDeadlineArmed) {
        double since = _presentedInTransaction ? (now - _lastPresentTime) : (now - (_lastPresentTime - _lastPresentDur));
        [self armPacingDeadlineAfter:gap - since];
    }
}

- (void)holdUntilNextRefreshAt:(double)now {
    _pacingHold = YES;
    _lastPacedTime = now;
    _idleVolatileGen++;
    [self wakeEngine];
    [self keepDisplayLinkAwakeAt:now];
}

- (void)keepDisplayLinkAwakeAt:(double)now {
    _quietDisplayLinkTicks = 0;
    if (!_dlPaused) return;
    _dlUnpausedTime = now;
    [self runDisplayLink];
}

/// An app that animates polls without a wait and draws each time. The queue of the Metal layer holds it to one frame a refresh;
/// frames that go out with AppKit's views pass that queue, so the poll waits for the display link instead.
- (BOOL)waitsForRefresh {
    double now = CACurrentMediaTime();
    if (!_waitForRefresh || !_presentedInRefresh || !_displayLink || now - _lastPresentTime > 0.025) return NO;
    if (self.bkInLiveResize || self.isStepping || bk_in_nested_loop()) return NO;
    [self keepDisplayLinkAwakeAt:now];
    return YES;
}

- (void)armPacingHoldWakeAt:(double)now {
    if (_isSubSurface && _masterCanvas) {
        [_masterCanvas armPacingHoldWakeAt:now];
        return;
    }
    // A redraw requested by a peer carries no input. It mustn't get the single-event jitter allowance.
    [self holdUntilNextRefreshAt:now];
}

- (void)releasePacingHold {
    if (_isSubSurface && _masterCanvas) {
        [_masterCanvas releasePacingHold];
        return;
    }
    _pacingHold = NO;
    _heldEventCount = 0;
    _presentedInRefresh = NO;
    _presentedQueuedDrawable = NO;
    _viewScrollFramesInRefresh = 0;
    _admittingScrollFrame2 = NO;
    _releasingFromDeadline = NO;
    _presentedFromDeadline = NO;
    [self disarmPacingDeadline];
}

- (void)onDisplayLink:(CADisplayLink *)link {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    double now = CACurrentMediaTime();
    if (link) {
        double dur = link.targetTimestamp - link.timestamp;
        if (dur <= 0.002 || dur >= 0.05) dur = link.duration;
        if (dur > 0.002 && dur < 0.05) _displayLinkDuration = dur;
    }
    double dt = now - _lastTickTime;
    if (dt < 0.001 || dt > 0.1) dt = 1.0 / 120.0;
    // AppKit is stepping an animation and each step already draws; a second frame per refresh would run out of drawables.
    if (self.isStepping) return;
    // Unpausing CADisplayLink can fire an immediate catch-up tick within a few ms of unpausing;
    // ignore only that catch-up tick (never a real vsync after a mid-refresh deadline present).
    double curPeriod = [self refreshPeriod];
    if (_pacingHold && _presentedInRefresh &&
        (now - _dlUnpausedTime) < (curPeriod * 0.35) &&
        (now - _lastPresentTime) < (curPeriod * 0.5)) {
        _quietDisplayLinkTicks = 0;
        return;
    }
    if (_waitForRefresh && _presentedInRefresh) bk_poll_end_wait();
    _presentedInRefresh = NO;
    _presentedQueuedDrawable = NO;
    _viewScrollFramesInRefresh = 0;
    _admittingScrollFrame2 = NO;
    _releasingFromDeadline = NO;
    _presentedFromDeadline = NO;
    if (_lastStepDraw > 0.0 && !self.bkInLiveResize) {
        _lastStepDraw = 0.0;
        bk_metal_trim_step(slot->metal);
    }
    BOOL nested = bk_in_nested_loop();
    if (_wakeAfterStep) {
        // The last step came and went before this was drawn.
        _wakeAfterStep = NO;
        _scrollDirty = YES;
    }
    if (_pacingHold && _heldEventCount > 0 && !nested && !self.bkInLiveResize && !_wantsContinuousFrames && !_scrollDirty) {
        // Defer releasing held events briefly into the new refresh (~half a refresh minus draw budget):
        // equal-rate input arriving in this refresh coalesces and draws immediately (~0 ms latency),
        // while the tail of a burst draws at the deadline well before the next vsync.
        _quietDisplayLinkTicks = 0;
        if (!_pacingDeadlineArmed) {
            double period = [self refreshPeriod];
            double drawBudget = fmin(fmax(_lastDrawWorkSec * 1.5, 0.002), period * 0.45);
            double waitSec = fmax(0.0015, period * 0.5 - drawBudget);
            [self armPacingDeadlineAfter:waitSec];
        }
        return;
    }
    BOOL hadPaced = _pacingHold;
    if (hadPaced) {
        [self releasePacingHold];
    }
    if (hadPaced || _scrollDirty || _wantsContinuousFrames || (nested && [self hasQueuedWork:slot])) {
        _scrollDirty = NO;
        _quietDisplayLinkTicks = 0;
    } else {
        // Nothing scrolled and no continuous animation requested: auto-pause cleanly after 2 quiet ticks
        // instead of emitting empty 120 Hz frames for 0.65 s after scrolling stops.
        _quietDisplayLinkTicks++;
        if (_quietDisplayLinkTicks >= 2) {
            _dlPaused = YES;
            if (_displayLink) _displayLink.paused = YES;
            [self reclaimAfterRest];
        }
        return;
    }
    _lastTickTime = now;
    BkEvent ev = {0};
    ev.kind = BK_EV_FRAME_TICK;
    ev.dx = (float)dt;
    ev.dy = (float)now;
    ev.timestamp_s = now;
    bk_slot_push_event(slot, ev);
    if (nested || self.bkInLiveResize) {
        uint64_t polled = slot->ev_polled;
        bk_invoke_live_tick(slot);
        // Nothing was taken: the app itself is what waits for this loop (a panel it opened with a blocking call).
        // Asking again before something new arrives would only burn power. What the tick itself added is no sign of that.
        _nestedStuck = slot->ev_head != slot->ev_tail && slot->ev_polled == polled;
        _nestedStuckPushed = slot->ev_pushed;
    }
}

- (BOOL)hasQueuedWork:(BkWindowSlot *)slot {
    if (slot->ev_head == slot->ev_tail || slot->live_app_handle == 0) return NO;
    return !(_nestedStuck && _nestedStuckPushed == slot->ev_pushed);
}

/// A menu or panel holds up the app's loop. Lets the display link draw what is queued, one frame for each refresh at most.
- (void)drawQueuedInNestedLoop {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !_dlPaused || ![self hasQueuedWork:slot]) return;
    _quietDisplayLinkTicks = 0;
    [self runDisplayLink];
}

/// The sheet or popover draws first. Count it immediately in case the app draws only that surface. When its
/// parent follows, charge both presentations to the same frame, including the time spent between them.
- (void)recordPresentFrom:(double)start to:(double)end path:(BkPresentPath)path
                    sync:(BOOL)sync withViews:(BOOL)withViews subsurface:(BOOL)subsurface {
    BOOL queued = _presentedInRefresh && _presentedQueuedDrawable;
    if (!subsurface && _presentedSubsurface && _presentedInRefresh) {
        start = _lastPresentTime - _lastPresentDur;
        _releasingFromDeadline = _presentedFromDeadline;
        if (_presentedWithViews) {
            withViews = YES;
            _viewScrollFramesInRefresh--;
        }
    }
    // A tiled background has no drawable queue. During hand-back even an async frame can still use the
    // step surface. Keep waiting until a real drawable takes over, including apps that only set needs_redraw.
    _waitForRefresh = path != BK_PRESENT_DRAWABLE;
    [self markPresentedAt:end duration:end - start inTransaction:sync && !withViews withViews:withViews];
    _presentedSubsurface = subsurface;
    if (path == BK_PRESENT_FLAT) _presentedQueuedDrawable = queued;
    if (path == BK_PRESENT_DRAWABLE) {
        _presentedQueuedDrawable = YES;
        _presentedInTransaction = NO;
    }
}

/// `withViews`: a frame of a scroll that goes out in the transaction of AppKit's views. When cheap on the main thread,
/// allows one second input-driven frame after 0.45 refresh; otherwise paced like a Metal drawable.
- (void)markPresentedAt:(double)now duration:(double)dur inTransaction:(BOOL)inTransaction withViews:(BOOL)withViews {
    if (!_presentedInRefresh && !_admittingScrollFrame2) {
        _presentedQueuedDrawable = NO;
        _viewScrollFramesInRefresh = 0;
    }
    _admittingScrollFrame2 = NO;
    if (!inTransaction && !withViews) _presentedQueuedDrawable = YES;
    if (withViews) {
        if (_viewScrollFramesInRefresh == 0) _viewScrollRefreshStart = now - dur;
        _viewScrollFramesInRefresh++;
    }
    _presentedWithViews = withViews;
    _presentedInTransaction = inTransaction && !_presentedQueuedDrawable;
    _lastPresentTime = now;
    _lastPresentDur = dur;
    _presentedInRefresh = YES;
    _presentedFromDeadline = _releasingFromDeadline;
    _releasingFromDeadline = NO;
    if (_frameBeginTime > 0.0) {
        double d = now - _frameBeginTime;
        if (d > 0.0001 && d < 0.025) {
            _lastDrawWorkSec = (_lastDrawWorkSec > 0.0) ? (_lastDrawWorkSec * 0.7 + d * 0.3) : d;
        }
    }
}

/// Asks the app for a frame once this transaction's layout is done, so our content reaches the screen together with the
/// AppKit views that moved. Drawing any earlier would run the app in the middle of AppKit's layout.
- (void)drawInThisTransaction {
    _stepWanted = YES;
    [self drawMovedPanesInThisTransaction];
}

/// The same for panes that AppKit moved. The app may have placed them itself in the tick that is being shown, and then
/// there is nothing new to draw.
- (void)drawMovedPanesInThisTransaction {
    if (!_stepLayer) {
        _stepLayer = [BKStepLayer layer];
        _stepLayer.canvas = self;
        _stepLayer.frame = CGRectMake(0, 0, 1, 1);
        [self.layer addSublayer:_stepLayer];
    }
    [_stepLayer setNeedsDisplay];
}

- (BOOL)isStepping { return CACurrentMediaTime() - _lastStepDraw < 0.025; }

- (void)drawStep {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    BOOL wanted = _stepWanted;
    _stepWanted = NO;
    if (!wanted && ![_splitMgr panesMovedSinceRead]) return;
    if (g_live_tick_slot) {
        // The frame being drawn may have read the panes before they moved.
        [self wakeAfterStep];
        return;
    }
    if (slot->live_app_handle == 0) {
        bk_warn_if_no_live_tick(slot, "split animation step");
        [self requestDisplayLinkWake:YES];
        return;
    }
    double now = CACurrentMediaTime();
    BkEvent ev = {0};
    ev.kind = BK_EV_FRAME_TICK;
    double dt = now - _lastTickTime;
    ev.dx = (float)((dt < 0.001 || dt > 0.1) ? 1.0 / 120.0 : dt);
    ev.dy = (float)now;
    ev.timestamp_s = now;
    _lastTickTime = now;
    _lastStepDraw = now;
    _wakeAfterStep = NO;
    // This tick is drawn right here, so it must not end the app's own wait for events.
    BOOL waiting = g_poll_waiting;
    g_poll_waiting = NO;
    bk_slot_push_event(slot, ev);
    g_poll_waiting = waiting;
    bk_invoke_live_tick(slot);
}

- (void)requestDisplayLinkWake:(BOOL)immediate {
    if (_isSubSurface && _masterCanvas) {
        [_masterCanvas requestDisplayLinkWake:immediate];
        return;
    }
    _idleVolatileGen++;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    [self wakeEngine];
    // Further wakes inside a refresh that already presented wait for this window's own display link.
    if (immediate) {
        double now = CACurrentMediaTime();
        if ([self shouldPaceWakeAt:now]) {
            [self armPacingHoldWakeAt:now];
            return;
        } else if ([self isPacingHeld]) {
            [self releasePacingHold];
        }
    }
    // Discrete event / single-frame wake (`immediate == YES`): push ONE BK_EV_FRAME_TICK so
    // bk_poll_events wakes immediately for 1 frame WITHOUT unpausing CADisplayLink to 120 Hz!
    // Continuous scroll / animation wakes (`immediate == NO` or `_wantsContinuousFrames`) run the link.
    if (!immediate || _wantsContinuousFrames || _scrollDirty || self.bkInLiveResize) [self runDisplayLink];
    if (immediate && self.isStepping) {
        [self wakeAfterStep];
    } else if (immediate && slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_FRAME_TICK;
        ev.dx = 1.0f / 120.0f;
        ev.dy = (float)CACurrentMediaTime();
        bk_slot_push_event(slot, ev);
    }
    [self reclaimIfResting];
}

/// The next step is the next frame. If there is no next step, the display link draws it.
- (void)wakeAfterStep {
    _wakeAfterStep = YES;
    if (!_dlPaused) return;
    _quietDisplayLinkTicks = 0;
    [self runDisplayLink];
}

/// The app took its events and draws now, so nothing asked for before is still owed.
- (void)frameBegins {
    _wakeAfterStep = NO;
    _presentedSubsurface = NO;
    _frameBeginTime = CACurrentMediaTime();
}

/// Hands back the full-size buffers of a window that is hidden.
- (void)shrinkDrawable {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.metalLayer.drawableSize = CGSizeMake(1.0, 1.0);
    self.metalLayer.maximumDrawableCount = 2;
    [CATransaction commit];
}

/// The system had no drawable to give. The frame is still owed, so it is asked for again, a few times at most.
- (void)notePresent:(BOOL)ok {
    if (_hiddenWindow && !_isSubSurface) {
        // An app that goes on drawing gets a full buffer for each frame. Hand it back, or the window keeps what it gave up.
        [self shrinkDrawable];
        if (ok) _failedPresents = 0;
        return; // nor is a frame that failed owed to anybody
    }
    if (ok) {
        _failedPresents = 0;
        return;
    }
    // A new sheet is shown only after its first successful frame.
    BOOL waitingForReveal = _isSubSurface && !self.window.visible && _masterCanvas.window.visible;
    if (!waitingForReveal && bk_window_occluded(self.window)) return;
    if (++_failedPresents <= 3) [self requestDisplayLinkWake:YES];
}

- (void)setDisplayLinkPaused:(BOOL)paused {
    if (!paused) {
        _wantsContinuousFrames = YES;
        _quietDisplayLinkTicks = 0;
        _idleVolatileGen++;
        if (_dlPaused) {
            [self runDisplayLink];
            [self wakeEngine];
        }
        return;
    }
    _wantsContinuousFrames = NO;
    // Do not tear down the display link mid-scroll or while paced events wait for the next vsync;
    // onDisplayLink: auto-pauses cleanly after 2 quiet ticks once the burst ends.
    double now = CACurrentMediaTime();
    if (_pacingHold || _pacingDeadlineArmed || _scrollDirty || _wakeAfterStep ||
        (now - _lastScrollChangeTime) < 0.05 ||
        (now - _lastPacedTime) < 0.05) {
        return;
    }
    // An app may say in every turn of its loop that it rests. Only a frame or a wake begins the wait again, or it never ends.
    if (_dlPaused) return;
    _dlPaused = YES;
    if (_displayLink) _displayLink.paused = YES;
    [self reclaimAfterRest];
}

/// Lets the system take the GPU's memory after 0.6 s of rest. Sooner would thrash it for an app that changes ten times a second.
- (void)reclaimAfterRest {
    _idleVolatileGen++;
    _restSince = CACurrentMediaTime();
    _restTries = 0;
    if (!_restTimerRuns) [self restIn:0.6];
}

/// One timer for the window. It may fire a tenth late, so that macOS can wake the Mac once for several of them.
- (void)restIn:(double)seconds {
    if (!_restTimer) {
        _restTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        if (!_restTimer) return;
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(_restTimer, ^{ [weakSelf rest]; });
        dispatch_activate(_restTimer);
    }
    _restTimerRuns = YES;
    dispatch_source_set_timer(_restTimer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                              DISPATCH_TIME_FOREVER, (uint64_t)(seconds * 0.1 * NSEC_PER_SEC));
}

- (void)rest {
    _restTimerRuns = NO;
    if (!_dlPaused) return;
    double left = 0.6 - (CACurrentMediaTime() - _restSince);
    if (left > 0.005) { // there was another frame meanwhile
        [self restIn:left];
        return;
    }
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !slot->metal) return;
    // Not only after a step: the first frame of a window and frames with moving glass use the step surfaces too.
    if (!self.isStepping && !self.bkInLiveResize) {
        _lastStepDraw = 0.0;
        bk_metal_trim_step(slot->metal);
    }
    bk_metal_set_volatile(slot->metal, YES);
    // The window server can still hold a buffer of the last frames on a busy Mac. Look once more, much later, and no
    // further: a window at rest wakes nobody.
    if (!bk_metal_rest_buffers(slot->metal) && _restTries++ == 0) [self restIn:3.0];
}

/// A frame was shown, or asked for, while the display link rests. An app with a loop of its own may never say that it rests
/// again, and nothing else would give the memory of that frame back.
- (void)reclaimIfResting {
    if (_dlPaused) [self reclaimAfterRest];
}

- (BOOL)isDisplayLinkPaused { return _dlPaused; }

// bk look waits for a successful presentation after each change of size and appearance.
- (double)bkLastPresentTime { return _lastPresentTime; }
