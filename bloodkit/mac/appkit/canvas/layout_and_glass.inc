// Layout, Live Resize & Cursor Rects (4pt resize-edge inset from Rune!)
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    // The pointer that crosses a window in the background wakes nothing. A popover or a panel need not have the keyboard.
    BOOL panel = _isSubSurface || [self.window isKindOfClass:[NSPanel class]];
    NSTrackingAreaOptions active = panel ? NSTrackingActiveInActiveApp : NSTrackingActiveInKeyWindow;
    if (self.window.styleMask & NSWindowStyleMaskNonactivatingPanel) active = NSTrackingActiveAlways; // its app is never in front
    _trackingArea = [[NSTrackingArea alloc] initWithRect:self.bounds
                                                 options:(NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | active | NSTrackingInVisibleRect)
                                                   owner:self
                                                userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (void)resetCursorRects {
    [super resetCursorRects];
    // Rune invariant: inset by 4pt so AppKit's NSThemeFrame resize edges are never clobbered!
    NSRect safe = NSInsetRect(self.bounds, 4.0, 4.0);
    if (safe.size.width <= 0 || safe.size.height <= 0) return;
    NSCursor *c = [NSCursor arrowCursor];
    switch (self.currentCursor) {
        case BK_CURSOR_POINTER:     c = [NSCursor pointingHandCursor]; break;
        case BK_CURSOR_IBEAM:       c = [NSCursor IBeamCursor]; break;
        case BK_CURSOR_RESIZE_EW:   c = [NSCursor resizeLeftRightCursor]; break;
        case BK_CURSOR_RESIZE_NS:   c = [NSCursor resizeUpDownCursor]; break;
        case BK_CURSOR_OPEN_HAND:   c = [NSCursor openHandCursor]; break;
        case BK_CURSOR_CLOSED_HAND: c = [NSCursor closedHandCursor]; break;
        default: break;
    }
    [self addCursorRect:safe cursor:c];
}

- (void)viewWillStartLiveResize {
    [super viewWillStartLiveResize];
    self.bkInLiveResize = YES;
    [self disarmTileIdleTrim];
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        bk_warn_if_no_live_tick(slot, "live window resize");
        [self fitDrawableToSlot:slot];
    }
}

- (void)viewDidEndLiveResize {
    [super viewDidEndLiveResize];
    self.bkInLiveResize = NO;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    [self fitDrawableToSlot:slot];
    [self scheduleTileIdleTrim];
}

- (void)fitMetalLayer {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    bk_metal_fit_layer(slot ? slot->metal : NULL, self.metalLayer, self.bounds);
}

/// Gives the window's Metal layer the size of the window. Not while the window is hidden: its buffers were handed back, and
/// `bkUpdateVisibilityForWindow:` asks for new ones once it shows.
- (void)fitDrawableToSlot:(BkWindowSlot *)slot {
    if (!slot || !slot->metal || (_hiddenWindow && !_isSubSurface)) return;
    bk_metal_update_drawable_size(slot->metal, slot->width_pt, slot->height_pt, slot->backing_scale, self.bkInLiveResize);
}

- (void)bkSyncGeometryWithWindow {
    if (!self.window) return;
    CGFloat scale = self.window.backingScaleFactor;
    if (scale < 0.5) scale = 1.0;
    NSSize curSize = self.bounds.size;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self fitMetalLayer];
    if (_fullBehindGlassView) {
        _fullBehindGlassView.frame = self.bounds;
    }
    if (self.materialHost && !NSEqualRects(self.materialHost.frame, self.bounds)) self.materialHost.frame = self.bounds;
    if (self.scrollHost && !NSEqualRects(self.scrollHost.frame, self.bounds)) self.scrollHost.frame = self.bounds;
    if (self.controlHost && !NSEqualRects(self.controlHost.frame, self.bounds)) self.controlHost.frame = self.bounds;
    if (self.textHost && !NSEqualRects(self.textHost.frame, self.bounds)) self.textHost.frame = self.bounds;
    if (_accessoryBarView && !_accessoryBarView.hidden) {
        [_accessoryBarView repositionInCanvasBounds:self.bounds];
    }
    if (_coverHeaderView && !_coverHeaderView.hidden) {
        [_coverHeaderView repositionInCanvasBounds:self.bounds];
    }
    [CATransaction commit];
    if (_isSubSurface) return; // the size below is the window's

    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        slot->width_pt = (float)curSize.width;
        slot->height_pt = (float)curSize.height;
        slot->backing_scale = (float)scale;
        [self fitDrawableToSlot:slot];
        bk_report_scale(slot);
        BkEvent ev = {0};
        ev.kind = BK_EV_RESIZE;
        ev.x = (float)curSize.width;
        ev.y = (float)curSize.height;
        ev.dx = (float)scale;
        ev.d = (uint32_t)slot->handle;
        bk_slot_push_event(slot, ev);
        [self requestDisplayLinkWake:YES];
        if (self.bkInLiveResize) {
            bk_invoke_live_tick(slot);
        }
    }
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.window) {
        if (!_isSubSurface) {
            _displayLinkDuration = 0.0;
            [self setupDisplayLink];
        }
        [self bkSyncGeometryWithWindow];
    }
}

- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    [self tintChanged];  // another display shows the accent colour differently
    if (self.window) {
        [self bkSyncGeometryWithWindow];
    }
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self fitMetalLayer];
    if (_fullBehindGlassView) {
        _fullBehindGlassView.frame = self.bounds;
    }
    if (self.materialHost && !NSEqualRects(self.materialHost.frame, self.bounds)) self.materialHost.frame = self.bounds;
    if (self.scrollHost && !NSEqualRects(self.scrollHost.frame, self.bounds)) self.scrollHost.frame = self.bounds;
    if (self.controlHost && !NSEqualRects(self.controlHost.frame, self.bounds)) self.controlHost.frame = self.bounds;
    if (self.textHost && !NSEqualRects(self.textHost.frame, self.bounds)) self.textHost.frame = self.bounds;
    if (_accessoryBarView && !_accessoryBarView.hidden) {
        [_accessoryBarView repositionInCanvasBounds:self.bounds];
    }
    if (_coverHeaderView && !_coverHeaderView.hidden) {
        [_coverHeaderView repositionInCanvasBounds:self.bounds];
    }
    [CATransaction commit];

    // Do NOT assume scale=2.0 or emit a resize before attached to a window (fixes 1x display double-size!)
    if (!self.window) return;
    [self bkSyncGeometryWithWindow];
}

/// The glass behind the whole window says which settings it was made under. Those of the regions say it on their entry.
static const char kGlassPrefs = 0;
static BOOL bk_glass_is_stale(NSView *full, uint32_t prefs) {
    return full && [(NSNumber *)objc_getAssociatedObject(full, &kGlassPrefs) unsignedIntValue] != prefs;
}

// Behind-Window Desktop Glass & Per-Region NSGlassEffectView Pool
- (void)setBehindWindowMode:(uint32_t)mode {
    _behindMode = mode;
    NSWindow *win = self.window;
    BOOL transparent = (mode != BK_BACKDROP_OPAQUE) || (_glassPool.count > 0);
    self.metalLayer.opaque = !transparent;
    if (win) {
        win.opaque = !transparent;
        win.backgroundColor = transparent ? [NSColor clearColor] : [NSColor windowBackgroundColor];
    }
    if (mode == BK_BACKDROP_SYSTEM_DESKTOP_GLASS) {
        uint32_t prefs = bk_glass_prefs();
        if (bk_glass_is_stale(_fullBehindGlassView, prefs)) {
            [_fullBehindGlassView removeFromSuperview];
            _fullBehindGlassView = nil;
        }
        if (!_fullBehindGlassView) {
            _fullBehindGlassView = bk_make_glass_subview_with_prefs(0, prefs);
            objc_setAssociatedObject(_fullBehindGlassView, &kGlassPrefs, @(prefs), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            _fullBehindGlassView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            _fullBehindGlassView.frame = self.bounds;
            [self.materialHost addSubview:_fullBehindGlassView positioned:NSWindowBelow relativeTo:nil];
        }
        _fullBehindGlassView.hidden = NO;
        _fullBehindGlassView.alphaValue = 1.0;
    } else if (_fullBehindGlassView) {
        // Hidden too: glass at alpha 0 still samples what lies behind it
        _fullBehindGlassView.alphaValue = 0.0;
        _fullBehindGlassView.hidden = YES;
    }
}

- (void)syncGlassRegions:(const BkGlassRegion *)regions count:(size_t)count {
    // Turning on Reduce Transparency or Increase Contrast sends a frame, and that frame gets views of the right kind
    uint32_t prefs = _glassPool.count > 0 || count > 0 || _fullBehindGlassView ? bk_glass_prefs() : 0u;
    if (_behindMode == BK_BACKDROP_SYSTEM_DESKTOP_GLASS && bk_glass_is_stale(_fullBehindGlassView, prefs)) [self setBehindWindowMode:_behindMode];
    for (NSUInteger i = _glassPool.count; i-- > 0;) {
        BKGlassPoolEntry *e = _glassPool[i];
        e.usedThisFrame = NO;
        if (e.prefs == prefs) continue;
        [e.view removeFromSuperview];
        [_glassPool removeObjectAtIndex:i];
    }
    BOOL anyActive = (count > 0);
    if (anyActive || _behindMode != BK_BACKDROP_OPAQUE) {
        if (self.metalLayer.opaque) {
            self.metalLayer.opaque = NO;
            self.window.opaque = NO;
            self.window.backgroundColor = [NSColor clearColor];
        }
    }

    for (size_t i = 0; i < count; i++) {
        const BkGlassRegion *r = &regions[i];
        BKGlassPoolEntry *found = nil;
        for (BKGlassPoolEntry *e in _glassPool) {
            if (e.regionId == r->id && e.style == r->style) {
                found = e;
                break;
            }
        }
        if (!found) {
            found = [[BKGlassPoolEntry alloc] init];
            found.regionId = r->id;
            found.style = r->style;
            found.prefs = prefs;
            found.view = bk_make_glass_subview_with_prefs(r->style, prefs);
            found.lastFrame = CGRectZero;
            found.lastRadius = -1.0f;
            found.lastAlpha = 0.0f;
            [self.materialHost addSubview:found.view];
            [_glassPool addObject:found];
        }
        found.usedThisFrame = YES;
        CGRect f = CGRectMake(r->x, r->y, r->w, r->h);
        // Dirty-check to avoid NSGlassEffectView's 0.8-2ms internal SwiftUI relayout on steady frames!
        if (!CGRectEqualToRect(found.lastFrame, f)) {
            found.view.frame = f;
            found.lastFrame = f;
        }
        if (fabsf(found.lastRadius - r->radius_pt) > 0.05f) {
            bk_apply_glass_radius(found.view, r->radius_pt);
            found.lastRadius = r->radius_pt;
        }
        if (fabsf(found.lastAlpha - r->alpha) > 0.002f) {
            found.view.alphaValue = r->alpha;
            found.lastAlpha = r->alpha;
            found.view.hidden = r->alpha <= 0.001f;
        }
        NSColor *pendingTint = _glassTints[@(r->id)];
        if (pendingTint) {
            SEL sel = NSSelectorFromString(@"setTintColor:");
            if ([found.view respondsToSelector:sel]) {
                NSColor *col = (pendingTint == (id)[NSNull null]) ? nil : pendingTint;
                ((void (*)(id, SEL, id))objc_msgSend)(found.view, sel, col);
            }
        }
    }

    for (BKGlassPoolEntry *e in _glassPool) {
        if (!e.usedThisFrame && e.lastAlpha > 0.001f) {
            e.view.alphaValue = 0.0;
            e.view.hidden = YES;
            e.lastAlpha = 0.0f;
        }
    }
    // Re-assert z-ordering: materialHost (0) < metalLayer (10) < scrollHost (20) < controlHost (30) < textHost (35) < player bar (40) < cover header (45)
    self.metalLayer.zPosition = 10.0;
    self.materialHost.layer.zPosition = 0.0;
    if (self.scrollHost.layer) self.scrollHost.layer.zPosition = 20.0;
    if (self.controlHost.layer) self.controlHost.layer.zPosition = 30.0;
    if (self.textHost.layer) self.textHost.layer.zPosition = 35.0;
    _accessoryBarView.layer.zPosition = BK_Z_PLAYER_BAR;
    _coverHeaderView.layer.zPosition = BK_Z_COVER_HEADER;
}
