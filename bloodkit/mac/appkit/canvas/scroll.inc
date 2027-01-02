// Hosted Native NSScrollView Synchronization & Polling
/// Finds the scroll entry whose visible frame contains/intersects a canvas-space hosted rect.
- (BKMacHostedScrollEntry *)scrollEntryContainingCanvasRect:(CGRect)r {
    if (CGRectIsEmpty(r) || _hostedScrolls.count == 0) return nil;
    CGPoint mid = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
    BKMacHostedScrollEntry *best = nil;
    for (BKMacHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (!e.scrollView || e.scrollView.hidden) continue;
        CGRect f = e.scrollView.frame;
        if (!CGRectContainsPoint(f, mid) && !CGRectIntersectsRect(f, r)) continue;
        if (!best || e.scrollView.bkZIndex >= best.scrollView.bkZIndex) best = e;
    }
    return best;
}

// Visible fields belong to the same scroll view that mounts their clip. Tab must also
// reach fields scrolled out of sight, but only within the bounds of the document.
- (BKMacHostedScrollEntry *)scrollOwnerForRect:(CGRect)rect clip:(CGRect)clip occluded:(BOOL)occluded {
    BKMacHostedScrollEntry *owner = [self scrollEntryContainingCanvasRect:CGRectIsEmpty(clip) ? rect : clip];
    if (owner || !occluded) return owner;
    for (BKMacHostedScrollEntry *s in _hostedScrolls.allValues) {
        if (s.scrollView.hidden || !s.docView) continue;
        // Blood offsets start above the automatic toolbar inset, at the top of the scroll region.
        CGRect doc = s.scrollView.frame;
        doc.origin.y -= s.offsetY;
        NSEdgeInsets ins = s.scrollView.contentInsets;
        doc.size.height = s.lastDocH + ins.top + ins.bottom;
        if (!CGRectContainsPoint(doc, CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect)))) continue;
        if (!owner || s.scrollView.bkZIndex >= owner.scrollView.bkZIndex) owner = s;
    }
    return owner;
}

- (void)mountHostedViewsInDocViews {
    if (_hostedScrolls.count == 0 && _hostedControls.count == 0 && _hostedTexts.count == 0) return;
    // Controls
    BOOL controlOrderDirty = NO;
    for (BKMacHostedControlEntry *e in _hostedControls.allValues) {
        BKMacHostedClipContainer *clip = e.clipView;
        if (!clip) continue;
        CGRect canvasClip = CGRectIsEmpty(e.lastClip) ? e.lastRect : e.lastClip;
        BKMacHostedScrollEntry *entry = e.scrollOwner;
        if (entry.docView && CGRectIntersectsRect(entry.scrollView.frame, canvasClip)) {
            if (!entry.docView.wantsLayer) entry.docView.wantsLayer = YES;
            if (clip.superview != entry.docView) {
                clip.frame = [entry.docView convertRect:canvasClip fromView:self];
                [entry.docView addSubview:clip];
                controlOrderDirty = YES;
            } else {
                CGRect f = [entry.docView convertRect:canvasClip fromView:self];
                if (!CGRectEqualToRect(clip.frame, f)) clip.frame = f;
            }
        } else if (self.controlHost) {
            if (clip.superview != self.controlHost) {
                clip.frame = canvasClip;
                [self.controlHost addSubview:clip];
                controlOrderDirty = YES;
            } else if (!CGRectEqualToRect(clip.frame, canvasClip)) {
                clip.frame = canvasClip;
            }
        }
    }
    if (controlOrderDirty) {
        for (BKMacHostedScrollEntry *entry in _hostedScrolls.allValues) {
            if (entry.docView.subviews.count > 1) {
                [entry.docView sortSubviewsUsingFunction:bk_compare_mac_clip_views context:NULL];
            }
        }
        if (self.controlHost.subviews.count > 1) {
            [self.controlHost sortSubviewsUsingFunction:bk_compare_mac_clip_views context:NULL];
        }
    }
    // Text fields
    for (BKMacHostedTextEntry *e in _hostedTexts.allValues) {
        BKMacHostedClipContainer *clip = e.clipView;
        if (!clip) continue;
        CGRect canvasClip = CGRectIsEmpty(e.lastClip) ? e.lastRect : e.lastClip;
        BKMacHostedScrollEntry *entry = e.scrollOwner;
        if (entry.docView && CGRectIntersectsRect(entry.scrollView.frame, canvasClip)) {
            if (!entry.docView.wantsLayer) entry.docView.wantsLayer = YES;
            if (clip.superview != entry.docView) {
                clip.frame = [entry.docView convertRect:canvasClip fromView:self];
                [entry.docView addSubview:clip];
            } else {
                CGRect f = [entry.docView convertRect:canvasClip fromView:self];
                if (!CGRectEqualToRect(clip.frame, f)) clip.frame = f;
            }
        } else if (self.textHost) {
            if (clip.superview != self.textHost) {
                clip.frame = canvasClip;
                [self.textHost addSubview:clip];
            } else if (!CGRectEqualToRect(clip.frame, canvasClip)) {
                clip.frame = canvasClip;
            }
        }
    }
}

- (void)refreshEntryOffsets:(BKMacHostedScrollEntry *)entry {
    if (!entry || !entry.scrollView) return;
    NSPoint o = entry.scrollView.contentView.bounds.origin;
    NSEdgeInsets ins = entry.scrollView.contentInsets;
    entry.offsetX = (double)o.x + (double)ins.left;
    entry.offsetY = (double)o.y + (double)ins.top;
    entry.contentY = (double)entry.scrollView.frame.origin.y - (double)o.y;
}

- (void)onHostedScrollBoundsChanged:(NSNotification *)note {
    NSClipView *clip = (NSClipView *)note.object;
    if (!clip) return;
    BKMacHostedScrollEntry *entry = nil;
    for (BKMacHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.scrollView.contentView == clip) {
            entry = e;
            break;
        }
    }
    if (!entry || entry.suppressingBounds) return;
    double prevX = entry.offsetX;
    double prevY = entry.offsetY;
    double now = CACurrentMediaTime();
    [self refreshEntryOffsets:entry];
    if (fabs(entry.offsetX - prevX) <= 0.0001 && fabs(entry.offsetY - prevY) <= 0.0001) {
        return;
    }
    double dt = now - entry.lastChangeTime;
    double visH = fmax(200.0, (double)entry.scrollView.contentView.bounds.size.height);
    if (fabs(entry.offsetY - prevY) > visH * 1.5) {
        // Instant jump (e.g. scroll-to-top or scrollbar jump): do not spike velocity lookahead
        entry.velY = 0.0f;
    } else if (entry.lastChangeTime > 0.0 && dt > 0.0005 && dt < 0.2) {
        float inst = (float)((entry.offsetY - prevY) / dt);
        entry.velY = entry.velY * 0.4f + inst * 0.6f;
    } else {
        entry.velY = 0.0f;
    }
    entry.lastChangeTime = now;
    BOOL horizChanged = fabs(entry.offsetX - prevX) > 0.0001;
    if (entry.tilePool && !entry.isLiveScrolling) {
        [self scheduleTileIdleTrim];
    }
    if (entry.tilePool && horizChanged) {
        // Horizontal scroll moves the table header (drawn on BKCanvasView's Metal layer) in lockstep with
        // the 2D tiled body: emit a full wake (b=0) synchronously so the header never lags or freezes!
        _tileHitAxStale = NO;
        _tileSettleGen++;
        BkWindowSlot *slot = bk_slot_get(self.bkHandle);
        if (slot) {
            BkEvent ev = {0};
            ev.kind = BK_EV_WAKE;
            ev.a = entry.scrollId;
            ev.b = 0u;
            ev.d = (uint32_t)slot->handle;
            ev.x = (float)entry.offsetX;
            ev.y = (float)entry.offsetY;
            ev.timestamp_s = now;
            bk_slot_push_event(slot, ev);
            bk_invoke_live_tick(slot);
        }
        return;
    }
    if (entry.tilePool && !horizChanged) {
        CGFloat scale = (self.window && self.window.backingScaleFactor >= 1.0) ? self.window.backingScaleFactor : 2.0;
        CGRect visR = entry.scrollView.contentView.bounds;
        CGSize docSz = entry.docView.frame.size;
        float dirtyY0 = 0.0f, dirtyY1 = 0.0f;
        uint32_t needs = [entry.tilePool checkNeedsFillForVisibleRect:visR
                                                          contentSize:docSz
                                                                scale:scale
                                                                 velX:0.0f
                                                                 velY:entry.velY
                                                           outDirtyY0:&dirtyY0
                                                           outDirtyY1:&dirtyY1];
        _tileHitAxStale = YES;
        [self scheduleTileHitAxSettle];
        if (needs == 0u) {
            // All visible + lookahead IOSurface tiles are already mounted in docView.layer:
            // Core Animation moves them natively at 120 Hz with 0 ms Blood CPU and 0 ms Metal GPU!
            return;
        }
        BkWindowSlot *slot = bk_slot_get(self.bkHandle);
        if (slot) {
            // Push directly into slot->ev_ring WITHOUT posting a stray NSEvent wakeup to NSApp,
            // then invoke bk_invoke_live_tick synchronously -> ZERO duplicate ui_mac_run ticks!
            BkEvent ev = {0};
            ev.kind = BK_EV_WAKE;
            ev.a = entry.scrollId;
            ev.b = 1u; // tile-fill-only wake
            ev.d = (uint32_t)slot->handle;
            ev.x = (float)entry.offsetX;
            ev.y = (float)entry.offsetY;
            ev.dx = dirtyY0;
            ev.dy = dirtyY1;
            ev.timestamp_s = now;
            bk_ring_push(slot, ev);
            bk_invoke_live_tick(slot);
            return;
        }
    }
    // Hosted clips live inside docView and scroll with it; scrolling no longer needs a syncTx window.
    // A sheet or popover has no display link of its own: the window's canvas asks for its frames.
    BKCanvasView *main = _masterCanvas ?: self;
    main->_scrollDirty = YES;
    main->_lastScrollChangeTime = now;
    main->_quietDisplayLinkTicks = 0;

    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BOOL wasPaused = main->_dlPaused;
        if (wasPaused) {
            [self requestDisplayLinkWake:NO];
        }
        NSRunLoopMode mode = [NSRunLoop currentRunLoop].currentMode;
        if ([mode isEqualToString:NSEventTrackingRunLoopMode]) {
            if (now - main->_lastPresentTime >= 0.007) {
                main->_scrollDirty = NO;
                BkEvent ev = {0};
                ev.kind = BK_EV_WAKE;
                ev.a = entry.scrollId;
                ev.x = (float)entry.offsetX;
                ev.y = (float)entry.offsetY;
                ev.timestamp_s = now;
                bk_slot_push_event(slot, ev);
                bk_invoke_live_tick(slot);
            }
        } else if (wasPaused && (now - main->_lastPresentTime) >= 0.007) {
            // Immediate first-frame response when waking from idle; subsequent frames pace strictly to CADisplayLink.
            main->_scrollDirty = NO;
            BkEvent ev = {0};
            ev.kind = BK_EV_WAKE;
            ev.a = entry.scrollId;
            ev.x = (float)entry.offsetX;
            ev.y = (float)entry.offsetY;
            ev.timestamp_s = now;
            bk_slot_push_event(slot, ev);
        }
    }
}

- (void)onHostedScrollWillStartLive:(NSNotification *)note {
    NSScrollView *sv = (NSScrollView *)note.object;
    for (BKMacHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.scrollView == sv) {
            e.isLiveScrolling = YES;
            e.edgeFlag = 0u;
            [e stopAnimationAt:sv.contentView.bounds.origin];
            if (e.tilePool) {
                BOOL anyOtherTiled = NO;
                for (BKMacHostedScrollEntry *o in _hostedScrolls.allValues) {
                    if (o != e && o.tilePool && !o.isLiveScrolling) { anyOtherTiled = YES; break; }
                }
                if (!anyOtherTiled) [self disarmTileIdleTrim];
            } else {
                [self requestDisplayLinkWake:NO];
            }
            break;
        }
    }
}

- (void)disarmTileIdleTrim {
    if (_tileIdleTimer && _tileIdleTimerArmed) {
        dispatch_source_set_timer(_tileIdleTimer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
        _tileIdleTimerArmed = NO;
    }
}

- (void)cancelTileIdleTrim {
    if (_tileIdleTimer) {
        dispatch_source_cancel(_tileIdleTimer);
        _tileIdleTimer = nil;
    }
    _tileIdleTimerArmed = NO;
}

- (void)scheduleTileIdleTrim {
    BOOL anyTiled = NO;
    for (BKMacHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.tilePool) { anyTiled = YES; break; }
    }
    if (!anyTiled) {
        [self disarmTileIdleTrim];
        return;
    }
    if (!_tileIdleTimer) {
        _tileIdleTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        if (!_tileIdleTimer) return;
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(_tileIdleTimer, ^{
            BKCanvasView *strong = weakSelf;
            if (strong) [strong handleTileIdleTrimTimer];
        });
        dispatch_source_set_timer(_tileIdleTimer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
        dispatch_resume(_tileIdleTimer);
    }
    dispatch_time_t fire = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(400 * NSEC_PER_MSEC));
    dispatch_source_set_timer(_tileIdleTimer, fire, DISPATCH_TIME_FOREVER, (uint64_t)(50 * NSEC_PER_MSEC));
    _tileIdleTimerArmed = YES;
}

- (void)handleTileIdleTrimTimer {
    [self disarmTileIdleTrim];
    if (!self.window || _hostedScrolls.count == 0) return;
    if (self.inLiveResize || self.bkInLiveResize) {
        [self scheduleTileIdleTrim];
        return;
    }
    double now = CACurrentMediaTime();
    BOOL stillMoving = NO;
    for (BKMacHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (!e.tilePool || !e.scrollView || !e.docView) continue;
        if (e.isLiveScrolling) continue; // onHostedScrollDidEndLive trims once live scroll & momentum finish
        if (e.lastChangeTime > 0.0 && (now - e.lastChangeTime) < 0.25) {
            stillMoving = YES;
            continue;
        }
        e.velY = 0.0f;
        [e.tilePool trimIdleForVisibleRect:e.scrollView.contentView.bounds
                               contentSize:e.docView.frame.size];
    }
    if (stillMoving) {
        [self scheduleTileIdleTrim];
    }
}

- (void)scheduleTileHitAxSettle {
    uint64_t gen = ++_tileSettleGen;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(100 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        BKCanvasView *strong = weakSelf;
        if (!strong || strong->_tileSettleGen != gen || !strong->_tileHitAxStale) return;
        [strong settleTileHitAxIfNeeded];
    });
}

- (void)settleTileHitAxIfNeeded {
    if (!_tileHitAxStale || _settlingTileHitAx) return;
    _tileHitAxStale = NO;
    _tileSettleGen++;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    _settlingTileHitAx = YES;
    BkEvent ev = {0};
    ev.kind = BK_EV_WAKE;
    ev.a = 0u;
    ev.b = 0u; // full lightweight hit/AX settle (0 tile redraws since cgen unchanged)
    ev.d = (uint32_t)slot->handle;
    ev.timestamp_s = CACurrentMediaTime();
    bk_ring_push(slot, ev);
    bk_invoke_live_tick(slot);
    _settlingTileHitAx = NO;
}

- (void)onHostedScrollDidEndLive:(NSNotification *)note {
    NSScrollView *sv = (NSScrollView *)note.object;
    for (BKMacHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.scrollView == sv) {
            BOOL wasHeld = [e isHeld];
            e.isLiveScrolling = NO;
            e.isPaging = NO;
            if (wasHeld) [self requestDisplayLinkWake:YES];
            e.velY = 0.0f;
            if (e.tilePool) {
                [e.tilePool trimIdleForVisibleRect:e.scrollView.contentView.bounds
                                       contentSize:e.docView.frame.size];
                [self settleTileHitAxIfNeeded];
                BOOL anyOtherTiled = NO;
                for (BKMacHostedScrollEntry *o in _hostedScrolls.allValues) {
                    if (o != e && o.tilePool && !o.isLiveScrolling) { anyOtherTiled = YES; break; }
                }
                if (!anyOtherTiled) [self disarmTileIdleTrim];
            }
            break;
        }
    }
}

- (void)reclaimTiledScrollMemory:(BOOL)clearAll {
    [self disarmTileIdleTrim];
    for (BKMacHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (!e.tilePool) continue;
        if (clearAll || !e.scrollView || e.scrollView.hidden || !self.window) {
            [e.tilePool clearAll];
        } else {
            [e.tilePool trimIdleForVisibleRect:e.scrollView.contentView.bounds
                                   contentSize:e.docView.frame.size];
        }
    }
}

- (BKMacHostedScrollEntry *)primaryScrollEntryForKeyboard {
    if (_hostedScrolls.count == 0) return nil;
    BKMacHostedScrollEntry *keyed = _keyScrollId != 0u ? _hostedScrolls[@(_keyScrollId)] : nil;
    if (keyed.scrollView && !keyed.scrollView.hidden) return keyed;
    NSPoint mousePt = NSZeroPoint;
    BOOL hasMouse = NO;
    if (self.window) {
        NSPoint wp = self.window.mouseLocationOutsideOfEventStream;
        mousePt = [self convertPoint:wp fromView:nil];
        hasMouse = YES;
    }
    BKMacHostedScrollEntry *hovered = nil;
    BKMacHostedScrollEntry *largest = nil;
    CGFloat bestArea = -1.0;
    for (BKMacHostedScrollEntry *e in _hostedScrolls.allValues) {
        BKMacHostedScrollView *sv = e.scrollView;
        if (!sv || sv.hidden || sv.alphaValue < 0.01) continue;
        if (hasMouse && NSPointInRect(mousePt, sv.frame)) {
            if (!hovered || sv.bkZIndex >= hovered.scrollView.bkZIndex) {
                hovered = e;
            }
        }
        CGFloat area = sv.frame.size.width * sv.frame.size.height;
        if (area > bestArea) {
            bestArea = area;
            largest = e;
        }
    }
    return hovered ?: largest;
}

static BOOL bk_bytes_match_data(NSData *prev, const void *ptr, size_t len) {
    if (len == 0) return (prev == nil || prev.length == 0);
    if (!prev || prev.length != len || !ptr) return NO;
    return memcmp(prev.bytes, ptr, len) == 0;
}

static NSData *bk_copy_bytes_data(const void *ptr, size_t len) {
    if (!ptr || len == 0) return nil;
    return [NSData dataWithBytes:ptr length:len];
}

- (void)beginSyncTransaction {
    if (!_syncTxOpen) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _syncTxOpen = YES;
    }
}

- (void)flushSyncTransaction {
    if (_syncTxOpen) {
        _syncTxOpen = NO;
        [CATransaction commit];
    }
}

/// A view of AppKit's is on screen with the next commit, a drawable up to three refreshes later. So while views move, the
/// drawing goes out in their transaction, and for a moment longer: changing the way in the middle of a scroll costs frames.
/// During scroll, hosted clips are children of docView and move natively, so a scroll must never force syncTx.
- (BOOL)hostedMovedLately {
    double now = CACurrentMediaTime();
    if (_scrollDirty || (_lastScrollChangeTime > 0.0 && now - _lastScrollChangeTime < 0.3)) return NO;
    for (BKMacHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.isLiveScrolling) return NO;
        if (e.lastChangeTime > 0.0 && now - e.lastChangeTime < 0.3) return NO;
    }
    return now - _hostedMovedAt < 0.3;
}

- (void)syncNativeScrollRegions:(const BkNativeScrollRegion *)regions count:(size_t)regionCount
                      occluders:(const BkTextOccluder *)occluders occluderCount:(size_t)occCount {
    if (!self.scrollHost) return;
    if (!NSEqualRects(self.scrollHost.frame, self.bounds)) {
        self.scrollHost.frame = self.bounds;
    }
    BOOL upsertOnly = (regionCount > 0 && (regions[0].flags & BK_NSV_UPSERT_ONLY) != 0u);
    size_t regBytes = regionCount * sizeof(BkNativeScrollRegion);
    size_t occBytes = occCount * sizeof(BkTextOccluder);
    BOOL anySetOff = NO;
    for (size_t i = 0; i < regionCount; i++) {
        if ((regions[i].flags & BK_NSV_SET_OFFSET) != 0u) { anySetOff = YES; break; }
    }
    if (!upsertOnly) {
        _tileHitAxStale = NO;
        _tileSettleGen++;
        if (!anySetOff &&
            bk_bytes_match_data(_lastScrollBytes, regions, regBytes) &&
            bk_bytes_match_data(_lastScrollOccBytes, occluders, occBytes)) {
            return;
        }
        _lastScrollBytes = bk_copy_bytes_data(regions, regBytes);
        _lastScrollOccBytes = bk_copy_bytes_data(occluders, occBytes);
        for (BKMacHostedScrollEntry *e in _hostedScrolls.allValues) {
            e.usedThisFrame = NO;
        }
    }

    [self beginSyncTransaction];

    BOOL orderDirty = NO;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];

    for (size_t i = 0; i < regionCount; i++) {
        const BkNativeScrollRegion *r = &regions[i];
        NSNumber *key = @(r->scroll_id);
        BKMacHostedScrollEntry *entry = _hostedScrolls[key];
        BOOL isNew = NO;
        if (!entry) {
            isNew = YES;
            BKMacHostedScrollView *sv = [[BKMacHostedScrollView alloc] initWithFrame:NSMakeRect(r->x, r->y, fmaxf(1.0f, r->w), fmaxf(1.0f, r->h))];
            sv.bkScrollId = r->scroll_id;
            sv.bkZIndex = r->z_index;
            sv.drawsBackground = NO;
            sv.backgroundColor = [NSColor clearColor];
            sv.borderType = NSNoBorder;
            sv.wantsLayer = YES;
            sv.contentView.drawsBackground = NO;
            sv.contentView.postsBoundsChangedNotifications = YES;
            sv.autohidesScrollers = YES;

            BKMacHostedDocView *doc = [[BKMacHostedDocView alloc] initWithFrame:NSMakeRect(0, 0, fmax(1.0, (double)r->w), fmax(1.0, r->content_h))];
            doc.wantsLayer = YES;
            sv.documentView = doc;

            entry = [[BKMacHostedScrollEntry alloc] init];
            entry.scrollId = r->scroll_id;
            entry.scrollView = sv;
            entry.docView = doc;
            entry.lastFrame = CGRectZero;
            entry.lastDocW = -1.0;
            entry.lastDocH = -1.0;

            [self.scrollHost addSubview:sv];
            _hostedScrolls[key] = entry;
            orderDirty = YES;

            [nc addObserver:self selector:@selector(onHostedScrollBoundsChanged:)
                       name:NSViewBoundsDidChangeNotification object:sv.contentView];
            [nc addObserver:self selector:@selector(onHostedScrollWillStartLive:)
                       name:NSScrollViewWillStartLiveScrollNotification object:sv];
            [nc addObserver:self selector:@selector(onHostedScrollDidEndLive:)
                       name:NSScrollViewDidEndLiveScrollNotification object:sv];
        }
        entry.usedThisFrame = YES;
        if ((r->flags & BK_NSV_UNTILED) != 0u && entry.tilePool) {
            [entry.tilePool clearAll];
            entry.tilePool = nil;
        }
        BKMacHostedScrollView *sv = entry.scrollView;
        CGFloat lineScrollY = (r->line_scroll_y > 1.0f) ? (CGFloat)r->line_scroll_y : 28.0;
        if (fabs(sv.verticalLineScroll - lineScrollY) > 0.25) {
            sv.verticalLineScroll = lineScrollY;
        }
        if (sv.bkZIndex != r->z_index) {
            sv.bkZIndex = r->z_index;
            orderDirty = YES;
        }

        // Frame (clipped to optional clip rect if provided)
        CGRect frame = CGRectMake(r->x, r->y, fmaxf(1.0f, r->w), fmaxf(1.0f, r->h));
        if (r->clip_w > 0.5f && r->clip_h > 0.5f) {
            CGRect cr = CGRectMake(r->clip_x, r->clip_y, r->clip_w, r->clip_h);
            CGRect inter = CGRectIntersection(frame, cr);
            if (!CGRectIsNull(inter) && inter.size.width > 0.5 && inter.size.height > 0.5) {
                frame = inter;
            }
        }
        BOOL tileGeomChanged = NO;
        if (fabs(frame.origin.x - entry.lastFrame.origin.x) > 0.5 ||
            fabs(frame.origin.y - entry.lastFrame.origin.y) > 0.5 ||
            fabs(frame.size.width - entry.lastFrame.size.width) > 0.5 ||
            fabs(frame.size.height - entry.lastFrame.size.height) > 0.5) {
            sv.frame = frame;
            entry.lastFrame = frame;
            tileGeomChanged = YES;
        }

        // Occluders & visibility
        BOOL occluded = (r->flags & BK_NSV_OCCLUDED) != 0u;
        if (sv.hidden != occluded) sv.hidden = occluded;
        if (!occluded && r->occ_count > 0 && occluders && (size_t)r->occ_off + (size_t)r->occ_count <= occCount) {
            NSMutableArray<NSValue *> *arr = [NSMutableArray arrayWithCapacity:r->occ_count];
            for (uint32_t oi = 0; oi < r->occ_count; oi++) {
                const BkTextOccluder *o = &occluders[r->occ_off + oi];
                [arr addObject:[NSValue valueWithRect:NSMakeRect(o->x, o->y, o->w, o->radius_pt < 0.0f ? o->h * 0.5f : o->h)]];
            }
            sv.bkOccluders = arr;
        } else if (sv.bkOccluders.count > 0) {
            sv.bkOccluders = nil;
        }

        // Insets (explicit caller insets, or automatic unified-toolbar insets when flush with window top)
        BOOL hasExplicitInsets = (r->inset_top > 0.01f || r->inset_left > 0.01f ||
                                  r->inset_bottom > 0.01f || r->inset_right > 0.01f ||
                                  r->extra_inset_bottom > 0.01f);
        if (hasExplicitInsets) {
            if (sv.automaticallyAdjustsContentInsets) sv.automaticallyAdjustsContentInsets = NO;
            NSEdgeInsets targetIns = NSEdgeInsetsMake(r->inset_top, r->inset_left, r->inset_bottom + r->extra_inset_bottom, r->inset_right);
            NSEdgeInsets curIns = sv.contentInsets;
            if (fabs(curIns.top - targetIns.top) > 0.25 || fabs(curIns.left - targetIns.left) > 0.25 ||
                fabs(curIns.bottom - targetIns.bottom) > 0.25 || fabs(curIns.right - targetIns.right) > 0.25) {
                sv.contentInsets = targetIns;
            }
        } else if (frame.origin.y <= 1.0 && self.window && self.window.toolbar != nil &&
                   (self.window.styleMask & NSWindowStyleMaskFullSizeContentView) != 0) {
            if (!sv.automaticallyAdjustsContentInsets) sv.automaticallyAdjustsContentInsets = YES;
            if (r->top_edge_style == BK_NSV_EDGE_HARD) {
                self.window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleLine;
            } else if (r->top_edge_style == BK_NSV_EDGE_AUTO) {
                self.window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleAutomatic;
            }
        } else {
            if (sv.automaticallyAdjustsContentInsets) sv.automaticallyAdjustsContentInsets = NO;
            NSEdgeInsets curIns = sv.contentInsets;
            if (fabs(curIns.top) > 0.25 || fabs(curIns.left) > 0.25 || fabs(curIns.bottom) > 0.25 || fabs(curIns.right) > 0.25) {
                sv.contentInsets = NSEdgeInsetsZero;
            }
        }

        // Elasticity & scrollers (do not hardcode scrollerStyle so System Settings "Show scroll bars" is respected!)
        BOOL allowH = (r->flags & BK_NSV_ALLOW_H_SCROLL) != 0u;
        BOOL bounceY = (r->flags & BK_NSV_BOUNCE_Y) != 0u;
        BOOL bounceX = (r->flags & BK_NSV_BOUNCE_X) != 0u;
        NSScrollElasticity vElast = bounceY ? NSScrollElasticityAllowed : NSScrollElasticityNone;
        NSScrollElasticity hElast = (allowH && bounceX) ? NSScrollElasticityAutomatic : NSScrollElasticityNone;
        if (sv.verticalScrollElasticity != vElast) sv.verticalScrollElasticity = vElast;
        if (sv.horizontalScrollElasticity != hElast) sv.horizontalScrollElasticity = hElast;

        BOOL wantV = (r->flags & BK_NSV_SHOW_IND_Y) != 0u;
        BOOL wantH = allowH && ((r->flags & BK_NSV_SHOW_IND_X) != 0u);
        if (sv.hasVerticalScroller != wantV) sv.hasVerticalScroller = wantV;
        if (sv.hasHorizontalScroller != wantH) sv.hasHorizontalScroller = wantH;

        BOOL isLight = (r->flags & BK_NSV_LIGHT_MODE) != 0u;
        NSScrollerKnobStyle ks = isLight ? NSScrollerKnobStyleDark : NSScrollerKnobStyleLight;
        if (sv.scrollerKnobStyle != ks) sv.scrollerKnobStyle = ks;

        // Document size (double / CGFloat precision supports 100,000+ rows = 6,000,000+ pt with zero f32 stepping!)
        double docW = allowH ? fmax(r->content_w, (double)frame.size.width) : (double)frame.size.width;
        double docH = fmax(r->content_h, 0.0);
        if (fabs(docW - entry.lastDocW) > 0.5 || fabs(docH - entry.lastDocH) > 0.5) {
            entry.suppressingBounds = YES;
            entry.docView.frame = NSMakeRect(0.0, 0.0, docW, docH);
            entry.lastDocW = docW;
            entry.lastDocH = docH;
            entry.suppressingBounds = NO;
            tileGeomChanged = YES;
        }

        if (entry.animation == 0u) entry.edgeFlag = 0u;

        // Apply programmatic offset or initialize rest origin on creation
        NSEdgeInsets ins = sv.contentInsets;
        double visH = fmax(0.0, (double)sv.contentView.bounds.size.height - (double)ins.top - (double)ins.bottom);
        double maxY = fmax(0.0, docH - visH) - (double)ins.top;
        double visW = fmax(0.0, (double)sv.contentView.bounds.size.width - (double)ins.left - (double)ins.right);
        double maxX = fmax(0.0, docW - visW) - (double)ins.left;
        if (isNew) [entry drawnAtX:0.0 y:0.0];
        if ((r->flags & BK_NSV_SET_OFFSET) != 0u) {
            // A list that comes back may have fewer rows than when the app last saw it.
            double tx = fmin(fmax(0.0, r->set_offset_x) - (double)ins.left, maxX);
            double ty = fmin(fmax(0.0, r->set_offset_y) - (double)ins.top, maxY);
            BOOL anim = !isNew && ((r->flags & BK_NSV_SET_ANIMATED) != 0u);
            if (!anim) [entry drawnAtX:r->set_offset_x y:r->set_offset_y];
            if (anim) {
                [entry animateToOrigin:NSMakePoint(tx, ty) done:^{ [self requestDisplayLinkWake:YES]; }];
            } else {
                entry.suppressingBounds = YES;
                [entry putAtOrigin:NSMakePoint(tx, ty)];
                [sv.contentView scrollToPoint:NSMakePoint(tx, ty)];
                [sv reflectScrolledClipView:sv.contentView];
                entry.suppressingBounds = NO;
            }
        } else if ((r->flags & BK_NSV_SHIFT_OFFSET) != 0u) {
            NSPoint cur = sv.contentView.bounds.origin;
            entry.suppressingBounds = YES;
            [sv.contentView scrollToPoint:NSMakePoint(cur.x + r->set_offset_x, cur.y + r->set_offset_y)];
            [sv reflectScrolledClipView:sv.contentView];
            entry.suppressingBounds = NO;
        } else if (isNew) {
            if (sv.automaticallyAdjustsContentInsets) {
                [sv layoutSubtreeIfNeeded];
                ins = sv.contentInsets;
            }
            entry.suppressingBounds = YES;
            [sv.contentView scrollToPoint:NSMakePoint(-(double)ins.left, -(double)ins.top)];
            [sv reflectScrolledClipView:sv.contentView];
            entry.suppressingBounds = NO;
        } else if (!entry.isLiveScrolling) {
            // Clamp if content shrank while not actively scrolling
            NSPoint cur = sv.contentView.bounds.origin;
            BOOL needsClamp = NO;
            double nx = cur.x, ny = cur.y;
            if (ny > maxY + 0.5 && entry.velY == 0.0f) { ny = maxY; needsClamp = YES; }
            if (nx > maxX + 0.5) { nx = maxX; needsClamp = YES; }
            if (needsClamp) {
                entry.suppressingBounds = YES;
                [sv.contentView scrollToPoint:NSMakePoint(nx, ny)];
                [sv reflectScrolledClipView:sv.contentView];
                entry.suppressingBounds = NO;
            }
        }

        [self refreshEntryOffsets:entry];
        if (tileGeomChanged && entry.tilePool && !entry.isLiveScrolling) {
            [self scheduleTileIdleTrim];
        }
    }

    // Remove scroll views no longer active this frame (skipped during mid-frame BK_NSV_UPSERT_ONLY tile flushes!)
    if (!upsertOnly) {
        NSMutableArray<NSNumber *> *toRemove = nil;
        for (NSNumber *k in _hostedScrolls) {
            BKMacHostedScrollEntry *e = _hostedScrolls[k];
            if (!e.usedThisFrame) {
                if (!toRemove) toRemove = [NSMutableArray array];
                [toRemove addObject:k];
            }
        }
        for (NSNumber *k in toRemove) {
            BKMacHostedScrollEntry *e = _hostedScrolls[k];
            if (e.tilePool) [e.tilePool clearAll];
            [nc removeObserver:self name:NSViewBoundsDidChangeNotification object:e.scrollView.contentView];
            [nc removeObserver:self name:NSScrollViewWillStartLiveScrollNotification object:e.scrollView];
            [nc removeObserver:self name:NSScrollViewDidEndLiveScrollNotification object:e.scrollView];
            [e.scrollView removeFromSuperview];
            [_hostedScrolls removeObjectForKey:k];
        }
        if (toRemove.count > 0) {
            BOOL anyTiled = NO;
            for (BKMacHostedScrollEntry *e in _hostedScrolls.allValues) {
                if (e.tilePool) { anyTiled = YES; break; }
            }
            if (!anyTiled) [self disarmTileIdleTrim];
        }
    }

    if (orderDirty && self.scrollHost.subviews.count > 1) {
        [self.scrollHost sortSubviewsUsingFunction:bk_compare_mac_scroll_views context:NULL];
    }
    if (self.scrollHost.layer) self.scrollHost.layer.zPosition = 20.0;
}

/// At the end of a frame. A list that got shorter or lost room moves only now, after its rows were drawn for the old place,
/// and AppKit's notice of that is held back: the rows for the new place take one more frame. So they do when the list itself
/// was put elsewhere, such as below a banner that came.
- (void)redrawMovedLists {
    BOOL moved = NO;
    for (BKMacHostedScrollEntry *e in _hostedScrolls.allValues) {
        [self refreshEntryOffsets:e];
        if ([e takeMovedSinceDrawn]) moved = YES;
    }
    if (moved) [self requestDisplayLinkWake:YES];
}

- (uint32_t)pollNativeScrollRegion:(uint32_t)scrollId
                        outOffsetX:(double *)outOffsetX
                        outOffsetY:(double *)outOffsetY
                       outContentY:(double *)outContentY
                           outVelY:(float *)outVelY {
    BKMacHostedScrollEntry *entry = _hostedScrolls[@(scrollId)];
    if (!entry || !entry.scrollView) {
        if (outOffsetX) *outOffsetX = 0.0;
        if (outOffsetY) *outOffsetY = 0.0;
        if (outContentY) *outContentY = 0.0;
        if (outVelY) *outVelY = 0.0f;
        return 0u;
    }
    [self refreshEntryOffsets:entry];
    [entry drawnAtX:entry.offsetX y:entry.offsetY];
    [entry drawnFromY:entry.contentY];
    if (outOffsetX) *outOffsetX = entry.offsetX;
    if (outOffsetY) *outOffsetY = entry.offsetY;
    if (outContentY) *outContentY = entry.contentY;
    if (outVelY) *outVelY = entry.velY;
    uint32_t fl = BK_NSV_POLL_ACTIVE;
    if (entry.isLiveScrolling) fl |= BK_NSV_POLL_DRAGGING;
    return fl;
}

- (uint32_t)peekNativeScrollRegion:(uint32_t)scrollId outOffsetY:(double *)outOffsetY
                       outTopY:(double *)outTopY outVelY:(float *)outVelY {
    BKMacHostedScrollEntry *entry = _hostedScrolls[@(scrollId)];
    if (!entry || !entry.scrollView) return 0u;
    double top = (double)entry.scrollView.contentView.bounds.origin.y;
    if (outOffsetY) *outOffsetY = top + (double)entry.scrollView.contentInsets.top;
    if (outTopY) *outTopY = top;
    if (outVelY) *outVelY = entry.velY;
    uint32_t fl = BK_NSV_POLL_ACTIVE;
    if (entry.isLiveScrolling) fl |= BK_NSV_POLL_DRAGGING;
    if ([entry isHeld]) fl |= BK_NSV_POLL_HELD;
    fl |= entry.edgeFlag;
    return fl;
}

- (uint32_t)scrollTilesBegin:(uint32_t)scrollId
                  contentGen:(uint64_t)contentGen
                     tileWPt:(float)tileWPt
                     tileHPt:(float)tileHPt
                       flags:(uint32_t)flags
                     outReqs:(BkScrollTileRequest *)outReqs
                     maxReqs:(uint32_t)maxReqs {
    BKMacHostedScrollEntry *entry = _hostedScrolls[@(scrollId)];
    if (!entry || !entry.scrollView || !entry.docView) return 0u;
    if (!entry.docView.wantsLayer) entry.docView.wantsLayer = YES;
    CALayer *dl = entry.docView.layer;
    if (!dl) return 0u;
    dl.masksToBounds = NO;
    if (!entry.tilePool) {
        entry.tilePool = [[BKTiledScrollPool alloc] initWithContainerLayer:dl];
    } else {
        [entry.tilePool setContainerLayer:dl];
    }
    CGFloat scale = (self.window && self.window.backingScaleFactor >= 1.0) ? self.window.backingScaleFactor : 2.0;
    CGRect visR = entry.scrollView.contentView.bounds;
    CGSize docSz = entry.docView.frame.size;
    return [entry.tilePool beginPassForVisibleRect:visR
                                       contentSize:docSz
                                             scale:scale
                                              velX:0.0f
                                              velY:entry.velY
                                        contentGen:contentGen
                                           tileWPt:tileWPt
                                           tileHPt:tileHPt
                                             flags:flags
                                           outReqs:outReqs
                                           maxReqs:maxReqs];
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
    BKMacHostedScrollEntry *entry = _hostedScrolls[@(scrollId)];
    if (!entry || !entry.tilePool) return 0u;
    return [entry.tilePool commitTileWithEngine:eng
                                          tileX:tileX
                                          tileY:tileY
                                     contentGen:contentGen
                                         header:hdr
                                             ui:ui uiCount:uiCount
                                          cards:cards cardCount:cardCount
                                         glyphs:glyphs glyphCount:glyphCount
                                        cutouts:cutouts cutoutCount:cutoutCount];
}

- (void)scrollTilesInvalidateRange:(uint32_t)scrollId y0:(float)y0 y1:(float)y1 {
    BKMacHostedScrollEntry *entry = _hostedScrolls[@(scrollId)];
    if (entry && entry.tilePool) {
        [entry.tilePool invalidateRangeY0:y0 y1:y1];
    }
}

- (void)scrollTilesEnd:(uint32_t)scrollId {
    BKMacHostedScrollEntry *entry = _hostedScrolls[@(scrollId)];
    if (entry && entry.tilePool) {
        [entry.tilePool endPass];
        if (!entry.isLiveScrolling) {
            [self scheduleTileIdleTrim];
        }
    }
}

/// Notes that the user asked for the top or the end: rows whose height turns out different on the way must not move that.
- (void)entry:(BKMacHostedScrollEntry *)e goesToEdge:(uint32_t)flag {
    e.edgeFlag = flag;
}

- (void)setNativeScrollOffset:(uint32_t)scrollId offsetX:(double)ox offsetY:(double)oy animated:(BOOL)animated {
    BKMacHostedScrollEntry *entry = _hostedScrolls[@(scrollId)];
    if (!entry || !entry.scrollView) return;
    entry.edgeFlag = 0u;
    BKMacHostedScrollView *sv = entry.scrollView;
    NSEdgeInsets ins = sv.contentInsets;
    double tx = ox - (double)ins.left;
    double ty = oy - (double)ins.top;
    if (animated) {
        [entry animateToOrigin:NSMakePoint(tx, ty) done:^{ [self requestDisplayLinkWake:YES]; }];
    } else {
        entry.suppressingBounds = YES;
        [entry putAtOrigin:NSMakePoint(tx, ty)];
        [sv.contentView scrollToPoint:NSMakePoint(tx, ty)];
        [sv reflectScrolledClipView:sv.contentView];
        entry.suppressingBounds = NO;
        [self refreshEntryOffsets:entry];
    }
    if (entry.tilePool && !entry.isLiveScrolling) {
        [self scheduleTileIdleTrim];
    }
    [self requestDisplayLinkWake:YES];
}
