// ----------------------------------------------------------------------------
// Hosted Native macOS 27 AppKit Controls (NSSwitch, NSSlider, NSSegmentedControl,
// NSStepper, NSPopUpButton, NSButton Glass/Push, NSGlassEffectContainerView)
// ----------------------------------------------------------------------------

/// White, or near black on a fill too bright for it. The page has already made the fill of an app's own tint dark enough for
/// white where that suits its colour (`ui_filled_pair`), so only yellow, mint, green and pale ones get dark ink.
static NSColor *bk_ink_on(NSColor *fill) {
    NSColor *c = [fill colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (!c) return NSColor.whiteColor;
    CGFloat luma = 0.2126 * bk_srgb_to_linear(c.redComponent) + 0.7152 * bk_srgb_to_linear(c.greenComponent) + 0.0722 * bk_srgb_to_linear(c.blueComponent);
    // Contrast with white 1.05 / (luma + 0.05), and with #111113, whose luminance is 0.0056
    CGFloat onWhite = 1.05 / (luma + 0.05), onDark = (luma + 0.05) / 0.0556;
    return onWhite >= 4.5 || onWhite >= onDark ? NSColor.whiteColor : [NSColor colorWithSRGBRed:0x11 / 255.0 green:0x11 / 255.0 blue:0x13 / 255.0 alpha:1.0];
}

/// A button's symbol in one ink. A button with a bezel ignores `contentTintColor` for its image.
static NSImage *bk_inked_symbol(NSImage *symbol, NSColor *ink) {
    if (!symbol || !ink) return symbol;
    NSImage *inked = [NSImage imageWithSize:symbol.size flipped:NO drawingHandler:^BOOL(NSRect r) {
        [symbol drawInRect:r];
        [ink set];
        NSRectFillUsingOperation(r, NSCompositingOperationSourceIn);
        return YES;
    }];
    inked.alignmentRect = symbol.alignmentRect;
    inked.accessibilityDescription = symbol.accessibilityDescription;
    return inked;
}

/// The symbol with `gap` more points between it and the title, which AppKit sets close to it.
static NSImage *bk_spaced_symbol(NSImage *symbol, CGFloat gap, BOOL rtl) {
    if (!symbol) return symbol;
    NSSize size = symbol.size;
    NSImage *spaced = [NSImage imageWithSize:NSMakeSize(size.width + gap, size.height) flipped:NO drawingHandler:^BOOL(NSRect r) {
        [symbol drawInRect:NSMakeRect(NSMinX(r) + (rtl ? gap : 0.0), NSMinY(r), size.width, size.height)];
        return YES;
    }];
    spaced.template = symbol.isTemplate;
    spaced.accessibilityDescription = symbol.accessibilityDescription;
    return spaced;
}

- (void)pushSyntheticClickAt:(CGPoint)pt {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    double ts = CACurrentMediaTime();
    BkEvent dn = {0};
    dn.kind = BK_EV_MOUSE_DOWN;
    dn.a = 1u;
    dn.x = (float)pt.x;
    dn.y = (float)pt.y;
    dn.d = self.bkSurfaceId;
    dn.timestamp_s = ts;
    bk_slot_push_event(slot, dn);

    BkEvent up = {0};
    up.kind = BK_EV_MOUSE_UP;
    up.a = 1u;
    up.x = (float)pt.x;
    up.y = (float)pt.y;
    up.d = self.bkSurfaceId;
    up.timestamp_s = ts;
    bk_slot_push_event(slot, up);
    [self requestDisplayLinkWake:YES];
}

- (void)pushControlChangedEvent:(BKMacHostedControlEntry *)entry intVal:(uint32_t)iv floatVal:(double)fv tracking:(BOOL)trk {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    double ts = CACurrentMediaTime();
    BkEvent ev = {0};
    ev.kind = BK_EV_NATIVE_CONTROL_CHANGED;
    ev.a = entry.controlId;
    ev.b = entry.kind;
    ev.c = iv;
    ev.d = self.bkSurfaceId;
    bk_set_control_value(&ev, fv);
    ev.y = trk ? 1.0f : 0.0f;
    ev.timestamp_s = ts;
    entry.queuedChange = bk_push_control_change(slot, ev, (entry.flags & BK_NCTL_EVENT_DRIVEN) != 0);

    BkEvent wk = {0};
    wk.kind = BK_EV_WAKE;
    wk.a = entry.controlId;
    wk.d = self.bkSurfaceId;
    wk.timestamp_s = ts;
    bk_slot_push_event(slot, wk);
    [self requestDisplayLinkWake:YES];
}

static uint32_t bk_pack_nscolor(NSColor *c);

static NSColor *bk_unpack_nscolor(uint32_t argb) {
    CGFloat a = (CGFloat)((argb >> 24) & 0xFFu) / 255.0;
    CGFloat r = (CGFloat)((argb >> 16) & 0xFFu) / 255.0;
    CGFloat g = (CGFloat)((argb >> 8) & 0xFFu) / 255.0;
    CGFloat b = (CGFloat)(argb & 0xFFu) / 255.0;
    return [NSColor colorWithSRGBRed:r green:g blue:b alpha:a];
}

- (void)onHostedControlAction:(NSControl *)sender {
    BKMacHostedControlEntry *entry = nil;
    for (BKMacHostedControlEntry *e in _hostedControls.allValues) {
        if (e.control == sender) {
            entry = e;
            break;
        }
    }
    if (!entry) return;
    double now = CACurrentMediaTime();
    BOOL synth = (entry.flags & BK_NCTL_SYNTH_CLICK) != 0u;
    CGRect r = entry.lastRect;

    if (entry.kind == BK_NCTL_KIND_SWITCH && [sender isKindOfClass:[NSSwitch class]]) {
        NSSwitch *sw = (NSSwitch *)sender;
        double nv = (sw.state == NSControlStateValueOn) ? 1.0 : 0.0;
        entry.liveValue = nv;
        entry.dirtyChanged = YES;
        entry.suppressSyncUntil = now + 0.16;
        [self pushControlChangedEvent:entry intVal:(uint32_t)(nv > 0.5 ? 1u : 0u) floatVal:(float)nv tracking:NO];
        if (synth) {
            [self pushSyntheticClickAt:CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r))];
        }
    } else if (entry.kind == BK_NCTL_KIND_SLIDER && [sender isKindOfClass:[NSSlider class]]) {
        NSSlider *sl = (NSSlider *)sender;
        double nv = sl.doubleValue;
        entry.liveValue = nv;
        entry.dirtyChanged = YES;
        NSEvent *curEv = [NSApp currentEvent];
        NSEventType et = curEv ? curEv.type : NSEventTypeLeftMouseUp;
        BOOL isDown = (et == NSEventTypeLeftMouseDown);
        BOOL isDrag = (et == NSEventTypeLeftMouseDragged);
        BOOL isUp   = (et == NSEventTypeLeftMouseUp);
        BOOL wasTrk = entry.isTracking;
        BKMacFormSlider *formSlider = [sl isKindOfClass:BKMacFormSlider.class] ? (id)sl : nil;
        entry.isTracking = formSlider ? formSlider.trackingMouse : (isDown || isDrag);
        BOOL ended = formSlider && !entry.isTracking;
        if (isUp || ended) entry.suppressSyncUntil = now + 0.08;
        [self pushControlChangedEvent:entry intVal:(ended ? 1u : 0u) floatVal:(float)nv tracking:entry.isTracking];

        if (synth) {
            double span = entry.maxVal - entry.minVal;
            double norm = (span > 1e-6) ? fmax(0.0, fmin(1.0, (nv - entry.minVal) / span)) : 0.0;
            // Exact match to BloodKit's slider track formula: (x - r.x - 14.0) / (r.w - 28.0)
            CGFloat trackW = fmax(1.0, r.size.width - 28.0);
            CGFloat sx = r.origin.x + 14.0 + (CGFloat)norm * trackW;
            CGFloat sy = CGRectGetMidY(r);
            BkWindowSlot *slot = bk_slot_get(self.bkHandle);
            if (slot) {
                if (isDown || (!wasTrk && isDrag)) {
                    BkEvent dn = {0};
                    dn.kind = BK_EV_MOUSE_DOWN; dn.a = 1u; dn.x = (float)sx; dn.y = (float)sy;
                    dn.d = self.bkSurfaceId; dn.timestamp_s = now;
                    bk_slot_push_event(slot, dn);
                }
                if (isDrag || (!isDown && !isUp)) {
                    BkEvent mv = {0};
                    mv.kind = BK_EV_MOUSE_DRAGGED; mv.x = (float)sx; mv.y = (float)sy;
                    mv.d = self.bkSurfaceId; mv.timestamp_s = now;
                    bk_slot_push_event(slot, mv);
                }
                if (isUp) {
                    if (!wasTrk) {
                        BkEvent dn = {0};
                        dn.kind = BK_EV_MOUSE_DOWN; dn.a = 1u; dn.x = (float)sx; dn.y = (float)sy;
                        dn.d = self.bkSurfaceId; dn.timestamp_s = now;
                        bk_slot_push_event(slot, dn);
                    }
                    BkEvent up = {0};
                    up.kind = BK_EV_MOUSE_UP; up.a = 1u; up.x = (float)sx; up.y = (float)sy;
                    up.d = self.bkSurfaceId; up.timestamp_s = now;
                    bk_slot_push_event(slot, up);
                }
                NSRunLoopMode mode = [NSRunLoop currentRunLoop].currentMode;
                if ([mode isEqualToString:NSEventTrackingRunLoopMode]) {
                    bk_invoke_live_tick(slot);
                }
            }
        }
    } else if (entry.kind == BK_NCTL_KIND_SEGMENTED && [sender isKindOfClass:[NSSegmentedControl class]]) {
        NSSegmentedControl *seg = (NSSegmentedControl *)sender;
        NSInteger idx = seg.selectedSegment;
        if (idx < 0) idx = 0;
        entry.liveValue = (double)idx;
        entry.dirtyChanged = YES;
        entry.suppressSyncUntil = now + 0.14;
        [self pushControlChangedEvent:entry intVal:(uint32_t)idx floatVal:(float)idx tracking:NO];
        if (synth && seg.segmentCount > 0) {
            CGFloat sw = r.size.width / (CGFloat)seg.segmentCount;
            CGFloat sx = r.origin.x + ((CGFloat)idx + 0.5) * sw;
            [self pushSyntheticClickAt:CGPointMake(sx, CGRectGetMidY(r))];
        }
    } else if (entry.kind == BK_NCTL_KIND_STEPPER && [sender isKindOfClass:[NSStepper class]]) {
        NSStepper *stp = (NSStepper *)sender;
        double nv = stp.doubleValue;
        BOOL isInc = (nv >= entry.prevStepperVal);
        entry.prevStepperVal = nv;
        entry.liveValue = nv;
        entry.dirtyChanged = YES;
        entry.suppressSyncUntil = now + 0.08;
        [self pushControlChangedEvent:entry intVal:(isInc ? 1u : 0u) floatVal:nv tracking:NO];
        if (synth) {
            CGFloat sy = isInc ? (r.origin.y + r.size.height * 0.25) : (r.origin.y + r.size.height * 0.75);
            [self pushSyntheticClickAt:CGPointMake(CGRectGetMidX(r), sy)];
        }
    } else if (entry.kind == BK_NCTL_KIND_MENU_BUTTON && [sender isKindOfClass:[NSPopUpButton class]]) {
        NSPopUpButton *pu = (NSPopUpButton *)sender;
        NSInteger idx = pu.indexOfSelectedItem;
        if (idx < 0) idx = 0;
        entry.liveValue = (double)idx;
        entry.dirtyChanged = YES;
        entry.suppressSyncUntil = now + 0.10;
        [self pushControlChangedEvent:entry intVal:(uint32_t)idx floatVal:(float)idx tracking:NO];
    } else if (entry.kind == BK_NCTL_KIND_BUTTON && [sender isKindOfClass:[NSButton class]]) {
        entry.liveValue = entry.liveValue + 1.0;
        entry.dirtyChanged = YES;
        [self pushControlChangedEvent:entry intVal:1u floatVal:1.0f tracking:NO];
        if (synth) {
            [self pushSyntheticClickAt:CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r))];
        }
    } else if (entry.kind == BK_NCTL_KIND_DATE_PICKER && [sender isKindOfClass:[NSDatePicker class]]) {
        NSDatePicker *dp = (NSDatePicker *)sender;
        double ts = dp.dateValue ? dp.dateValue.timeIntervalSince1970 : 0.0;
        entry.liveValue = ts;
        entry.dirtyChanged = YES;
        entry.suppressSyncUntil = now + 0.10;
        [self pushControlChangedEvent:entry intVal:0u floatVal:entry.liveValue tracking:NO];
    } else if (entry.kind == BK_NCTL_KIND_COLOR_WELL && [sender isKindOfClass:[NSColorWell class]]) {
        NSColorWell *cw = (NSColorWell *)sender;
        uint32_t argb = bk_pack_nscolor(cw.color);
        entry.liveValue = (double)argb;
        entry.dirtyChanged = YES;
        entry.suppressSyncUntil = now + 0.10;
        [self pushControlChangedEvent:entry intVal:argb floatVal:argb tracking:NO];
    }
}

- (void)syncNativeControls:(const BkNativeControl *)controls count:(size_t)controlCount
                 occluders:(const BkTextOccluder *)occluders occluderCount:(size_t)occCount
                   strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    if (!self.controlHost) return;
    if (!NSEqualRects(self.controlHost.frame, self.bounds)) {
        self.controlHost.frame = self.bounds;
    }
    double now = CACurrentMediaTime();
    BOOL anySuppress = NO;
    for (BKMacHostedControlEntry *e in _hostedControls.allValues) {
        if (e.isTracking || e.queuedChange || (e.suppressSyncUntil > 0.0 && now < e.suppressSyncUntil)) {
            anySuppress = YES;
            break;
        }
    }
    size_t ctlBytes = controlCount * sizeof(BkNativeControl);
    size_t occBytes = occCount * sizeof(BkTextOccluder);
    // A tint change invalidates the cached bytes. Empty bytes must still remove the last control.
    if (!anySuppress && !_hadCtrlSuppress && (controlCount || !_hostedControls.count) &&
        bk_bytes_match_data(_lastCtrlBytes, controls, ctlBytes) &&
        bk_bytes_match_data(_lastCtrlOccBytes, occluders, occBytes) &&
        bk_bytes_match_data(_lastCtrlStrBytes, strings, stringsLen)) {
        return;
    }
    _hadCtrlSuppress = anySuppress;
    _lastCtrlBytes = bk_copy_bytes_data(controls, ctlBytes);
    _lastCtrlOccBytes = bk_copy_bytes_data(occluders, occBytes);
    _lastCtrlStrBytes = bk_copy_bytes_data(strings, stringsLen);

    for (BKMacHostedControlEntry *e in _hostedControls.allValues) {
        e.usedThisFrame = NO;
    }

    [self beginSyncTransaction];
    _hostedMovedAt = CACurrentMediaTime();

    BOOL orderDirty = NO;
    BkWindowSlot *tintSlot = bk_slot_get(self.bkHandle);
    NSColor *appTint = tintSlot ? tintSlot->tint : nil;

    for (size_t i = 0; i < controlCount; i++) {
        const BkNativeControl *c = &controls[i];
        BOOL explicitTint = (c->flags & BK_NCTL_HAS_TINT) != 0u && c->tint_a > 0.01f;
        NSColor *tint = explicitTint
            ? [NSColor colorWithSRGBRed:c->tint_r green:c->tint_g blue:c->tint_b alpha:c->tint_a] : appTint;
        NSNumber *key = @(c->control_id);
        BKMacHostedControlEntry *entry = _hostedControls[key];

        NSString *lblStr = (c->label_len > 0 && strings && (size_t)c->label_off + (size_t)c->label_len <= stringsLen)
            ? [[NSString alloc] initWithBytes:strings + c->label_off length:c->label_len encoding:NSUTF8StringEncoding]
            : @"";
        NSString *itemsStr = (c->items_len > 0 && strings && (size_t)c->items_off + (size_t)c->items_len <= stringsLen)
            ? [[NSString alloc] initWithBytes:strings + c->items_off length:c->items_len encoding:NSUTF8StringEncoding]
            : @"";

        // Recreate if kind, glass-wrapper topology or slider class changed for the same ID
        BOOL wantGlassWrap = (c->kind == BK_NCTL_KIND_SEGMENTED) && ((c->flags & BK_NCTL_STYLE_GLASS) != 0u);
        if (entry && (entry.kind != c->kind ||
                      ((c->kind == BK_NCTL_KIND_SEGMENTED) &&
                       ((entry.flags & BK_NCTL_STYLE_GLASS) != (c->flags & BK_NCTL_STYLE_GLASS))) ||
                      ((c->kind == BK_NCTL_KIND_SLIDER) &&
                       ((entry.flags & BK_NCTL_EVENT_DRIVEN) != (c->flags & BK_NCTL_EVENT_DRIVEN))))) {
            [self dropControlEntry:entry];
            entry = nil;
        }

        if (!entry) {
            entry = [[BKMacHostedControlEntry alloc] init];
            entry.controlId = c->control_id;
            entry.kind = c->kind;
            entry.flags = c->flags;
            entry.liveValue = c->value;
            entry.minVal = c->min_val;
            entry.maxVal = c->max_val;
            entry.lastRect = CGRectZero;
            entry.lastClip = CGRectZero;

            BKMacHostedClipContainer *clip = [[BKMacHostedClipContainer alloc] initWithFrame:NSMakeRect(c->x, c->y, fmaxf(1.0f, c->w), fmaxf(1.0f, c->h))];
            clip.wantsLayer = YES;
            clip.bkZIndex = c->z_index;
            entry.clipView = clip;

            NSControl *ctrl = nil;
            NSView *container = nil;

            if (c->kind == BK_NCTL_KIND_SWITCH) {
                NSSwitch *sw = [[NSSwitch alloc] initWithFrame:NSMakeRect(0, 0, fmaxf(36.0f, c->w), fmaxf(16.0f, c->h))];
                sw.wantsLayer = YES;
                if (sw.layer) sw.layer.masksToBounds = NO;
                ctrl = sw;
                container = sw;
            } else if (c->kind == BK_NCTL_KIND_SLIDER) {
                Class sliderClass = (c->flags & BK_NCTL_EVENT_DRIVEN) ? BKMacFormSlider.class : NSSlider.class;
                NSSlider *sl = [sliderClass sliderWithValue:c->value minValue:c->min_val maxValue:(c->max_val > c->min_val ? c->max_val : c->min_val + 1.0)
                                                  target:self action:@selector(onHostedControlAction:)];
                sl.continuous = YES;
                sl.wantsLayer = YES;
                if (sl.layer) sl.layer.masksToBounds = NO;
                ctrl = sl;
                container = sl;
            } else if (c->kind == BK_NCTL_KIND_SEGMENTED) {
                NSSegmentedControl *seg = [[NSSegmentedControl alloc] initWithFrame:NSMakeRect(0, 0, fmaxf(20.0f, c->w), fmaxf(20.0f, c->h))];
                seg.trackingMode = NSSegmentSwitchTrackingSelectOne;
                seg.segmentDistribution = NSSegmentDistributionFillEqually;
                seg.wantsLayer = YES;
                ctrl = seg;
                if (wantGlassWrap) {
                    if (@available(macOS 26.0, *)) {
                        NSGlassEffectView *gv = [[NSGlassEffectView alloc] initWithFrame:NSMakeRect(0, 0, fmaxf(20.0f, c->w), fmaxf(20.0f, c->h))];
                        gv.style = NSGlassEffectViewStyleRegular;
                        gv.cornerRadius = (CGFloat)c->h * 0.5;
                        if (@available(macOS 27.0, *)) {
                            gv.effectIsInteractive = YES;
                        }
                        gv.contentView = seg;
                        container = gv;
                    } else {
                        container = seg;
                    }
                } else {
                    container = seg;
                }
            } else if (c->kind == BK_NCTL_KIND_STEPPER) {
                NSStepper *stp = [[NSStepper alloc] initWithFrame:NSMakeRect(0, 0, fmaxf(17.0f, c->w), fmaxf(20.0f, c->h))];
                stp.wantsLayer = YES;
                ctrl = stp;
                container = stp;
            } else if (c->kind == BK_NCTL_KIND_MENU_BUTTON) {
                BKMacHostedPopUpButton *pu = [[BKMacHostedPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, fmaxf(32.0f, c->w), fmaxf(20.0f, c->h)) pullsDown:NO];
                pu.wantsLayer = YES;
                __weak typeof(self) weakSelf = self;
                __weak BKMacHostedControlEntry *weakEntry = entry;
                pu.bkSynthClickHandler = ^{
                    BKCanvasView *s = weakSelf;
                    BKMacHostedControlEntry *e = weakEntry;
                    if (!s || !e) return;
                    [s pushControlChangedEvent:e intVal:0u floatVal:0.0f tracking:NO];
                    [s pushSyntheticClickAt:CGPointMake(CGRectGetMidX(e.lastRect), CGRectGetMidY(e.lastRect))];
                };
                ctrl = pu;
                container = pu;
            } else if (c->kind == BK_NCTL_KIND_BUTTON) {
                NSButton *btn = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, fmaxf(20.0f, c->w), fmaxf(20.0f, c->h))];
                btn.buttonType = NSButtonTypeMomentaryPushIn;
                btn.wantsLayer = YES;
                if (btn.layer) btn.layer.masksToBounds = NO;
                ctrl = btn;
                container = btn;
            } else if (c->kind == BK_NCTL_KIND_GLASS_GROUP) {
                if (@available(macOS 26.0, *)) {
                    NSGlassEffectView *gv = [[NSGlassEffectView alloc] initWithFrame:NSMakeRect(0, 0, fmaxf(1.0f, c->w), fmaxf(1.0f, c->h))];
                    gv.style = NSGlassEffectViewStyleRegular;
                    gv.cornerRadius = (CGFloat)c->h * 0.5;
                    if (@available(macOS 27.0, *)) {
                        gv.effectIsInteractive = YES;
                    }
                    container = gv;
                } else {
                    container = [[NSView alloc] initWithFrame:NSZeroRect];
                }
            } else if (c->kind == BK_NCTL_KIND_DATE_PICKER) {
                NSDatePicker *dp = [[NSDatePicker alloc] initWithFrame:NSMakeRect(0, 0, fmaxf(80.0f, c->w), fmaxf(24.0f, c->h))];
                dp.wantsLayer = YES;
                dp.bezeled = YES;
                dp.bordered = NO;
                dp.drawsBackground = NO;
                dp.presentsCalendarOverlay = YES;
                ctrl = dp;
                container = dp;
            } else if (c->kind == BK_NCTL_KIND_COLOR_WELL) {
                NSColorWell *cw = [[NSColorWell alloc] initWithFrame:NSMakeRect(0, 0, fmaxf(32.0f, c->w), fmaxf(22.0f, c->h))];
                cw.wantsLayer = YES;
                ctrl = cw;
                container = cw;
            } else if (c->kind == BK_NCTL_KIND_SPINNER) {
                BKMacHostedSpinner *sp = [[BKMacHostedSpinner alloc] initWithFrame:NSMakeRect(0, 0, fmaxf(16.0f, c->w), fmaxf(16.0f, c->h))];
                sp.style = NSProgressIndicatorStyleSpinning;
                sp.controlSize = NSControlSizeSmall;
                sp.indeterminate = YES;
                container = sp;
            } else if (c->kind == BK_NCTL_KIND_PULSE_GRID) {
                BKPulseGridView *pg = [[BKPulseGridView alloc] initWithFrame:NSMakeRect(0, 0, fmaxf(16.0f, c->w), fmaxf(16.0f, c->h))];
                container = pg;
            }

            if (ctrl) {
                ctrl.target = self;
                ctrl.action = @selector(onHostedControlAction:);
            }
            entry.control = ctrl;
            entry.containerView = container;
            if (container) {
                [clip addSubview:container];
            }
            [self.controlHost addSubview:clip];
            _hostedControls[key] = entry;
            orderDirty = YES;
        }

        entry.usedThisFrame = YES;
        entry.flags = c->flags;
        entry.minVal = c->min_val;
        entry.maxVal = c->max_val;
        BKMacHostedClipContainer *clip = entry.clipView;
        if (clip.bkZIndex != c->z_index) {
            clip.bkZIndex = c->z_index;
            orderDirty = YES;
        }

        BOOL occluded = (c->flags & BK_NCTL_OCCLUDED) != 0u;
        // Tab goes to a control that is only scrolled out of sight too, see the text fields
        CGRect controlRect = CGRectMake(c->x, c->y, c->w, c->h);
        CGRect controlClip = CGRectMake(c->clip_x, c->clip_y, c->clip_w, c->clip_h);
        entry.scrollOwner = [self scrollOwnerForRect:controlRect clip:controlClip occluded:occluded];
        BOOL scrolledAway = occluded && NSApp.fullKeyboardAccessEnabled && entry.scrollOwner &&
                            !CGRectIntersectsRect(entry.scrollOwner.scrollView.frame, controlRect);
        if (clip.hidden != (occluded && !scrolledAway)) clip.hidden = occluded && !scrolledAway;

        // Occluders
        if (!occluded && c->occ_count > 0 && occluders && (size_t)c->occ_off + (size_t)c->occ_count <= occCount) {
            NSMutableArray<NSValue *> *arr = [NSMutableArray arrayWithCapacity:c->occ_count];
            for (uint32_t oi = 0; oi < c->occ_count; oi++) {
                const BkTextOccluder *o = &occluders[c->occ_off + oi];
                [arr addObject:[NSValue valueWithRect:NSMakeRect(o->x, o->y, o->w, o->radius_pt < 0.0f ? o->h * 0.5f : o->h)]];
            }
            clip.bkOccluders = arr;
        } else if (clip.bkOccluders.count > 0) {
            clip.bkOccluders = nil;
        }

        // Geometry: pixel-align clip container & control on backing grid (fixes 1x .5pt blur on pop-up titles!)
        CGRect rawRect = CGRectMake(c->x, c->y, fmaxf(1.0f, c->w), fmaxf(1.0f, c->h));
        CGRect rawClip = (c->clip_w > 0.5f && c->clip_h > 0.5f)
            ? CGRectMake(c->clip_x, c->clip_y, c->clip_w, c->clip_h)
            : (scrolledAway ? CGRectMake(c->x, c->y, 0.0, 0.0) : rawRect);
        CGRect rect = [self backingAlignedRect:rawRect options:NSAlignAllEdgesNearest];
        CGRect clipR = [self backingAlignedRect:[self clipBelowSettingsTitleBar:rawClip] options:NSAlignAllEdgesNearest];
        BOOL isClippedTight = (clipR.origin.x > rect.origin.x + 0.5 || clipR.origin.y > rect.origin.y + 0.5 ||
                               CGRectGetMaxX(clipR) < CGRectGetMaxX(rect) - 0.5 || CGRectGetMaxY(clipR) < CGRectGetMaxY(rect) - 0.5);
        // A tinted switch's filter works on the clip: cut at its edge, or the picture lands a pixel off
        if (clip.layer) clip.layer.masksToBounds = isClippedTight || (tint && c->kind == BK_NCTL_KIND_SWITCH);

        if (!CGRectEqualToRect(entry.lastRect, rect) || !CGRectEqualToRect(entry.lastClip, clipR)) {
            clip.frame = clipR;
            CGFloat lx = rect.origin.x - clipR.origin.x;
            CGFloat ly = rect.origin.y - clipR.origin.y;
            CGFloat lw = rect.size.width;
            CGFloat lh = rect.size.height;
            if (c->kind == BK_NCTL_KIND_SLIDER) {
                // Keep slider vertically centered with room for the 29x17 dragged glass thumb
                CGFloat sh = fmax(lh, 22.0);
                CGRect sr = [self backingAlignedRect:NSMakeRect(lx, ly + (lh - sh) * 0.5, lw, sh) options:NSAlignAllEdgesNearest];
                entry.containerView.frame = sr;
            } else {
                entry.containerView.frame = NSMakeRect(lx, ly, lw, lh);
            }
            if (entry.control && entry.control != entry.containerView) {
                entry.control.frame = entry.containerView.bounds;
            }
            entry.lastRect = rect;
            entry.lastClip = clipR;
        }
        BOOL cuts = !occluded && c->occ_count > 0 && occluders && (size_t)c->occ_off + (size_t)c->occ_count <= occCount;
        [clip bkCutOut:(cuts ? occluders + c->occ_off : NULL) count:(cuts ? c->occ_count : 0u) origin:clipR.origin];

        // Appearance, enabled state, accessibility label
        BOOL isLight = (c->flags & BK_NCTL_LIGHT_MODE) != 0u;
        NSAppearance *app = [NSAppearance appearanceNamed:(isLight ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua)];
        if (entry.containerView.appearance != app) {
            entry.containerView.appearance = app;
        }

        BOOL disabled = (c->flags & BK_NCTL_DISABLED) != 0u;
        if (entry.control) {
            if (entry.control.enabled == disabled) entry.control.enabled = !disabled;
            if (![entry.lastLabel isEqualToString:lblStr]) {
                // Set accessibilityLabel on the cell for cell-backed NSControls (NSSlider, NSSegmentedControl,
                // NSPopUpButton, NSStepper, NSButton) and on the control itself for cell-less controls (NSSwitch).
                // Keep entry.control.accessibilityLabel untouched so macOS 27 AXUIElement preserves the cell name.
                if (entry.control.cell) {
                    entry.control.cell.accessibilityLabel = lblStr;
                } else {
                    entry.control.accessibilityLabel = lblStr;
                }
                entry.lastLabel = lblStr;
            }
        }

        BOOL bound = (c->flags & BK_NCTL_EVENT_DRIVEN) != 0;
        BOOL delivered = entry.queuedChange && !entry.isTracking && !(c->flags & BK_NCTL_DEFER_VALUE) &&
            !bk_ring_has_unread_control(tintSlot, self.bkSurfaceId, c);
        if (delivered) {
            // The action can reset the binding to the last value we drew.
            entry.queuedChange = entry.dirtyChanged = NO;
            entry.suppressSyncUntil = 0;
        }
        BOOL canSyncVal = !entry.isTracking && !entry.queuedChange &&
            (now >= entry.suppressSyncUntil || (c->flags & BK_NCTL_FORCE_VALUE) != 0u);
        BOOL small = (c->flags & BK_NCTL_STYLE_SMALL) != 0u;

        if (c->kind == BK_NCTL_KIND_SWITCH && [entry.control isKindOfClass:[NSSwitch class]]) {
            NSSwitch *sw = (NSSwitch *)entry.control;
            // SwiftUI macOS 27 grouped form switch is NSControlSizeMini (36x16pt); Regular is 54x24pt
            NSControlSize cs = (small || rect.size.height <= 18.0) ? NSControlSizeMini : NSControlSizeRegular;
            if (sw.controlSize != cs) sw.controlSize = cs;
            if (canSyncVal) {
                NSControlStateValue want = (c->value > 0.5) ? NSControlStateValueOn : NSControlStateValueOff;
                if (sw.state != want) sw.state = want;
                entry.liveValue = c->value;
            }
            bk_tint_switch(entry, tint);
        } else if (c->kind == BK_NCTL_KIND_SLIDER && [entry.control isKindOfClass:[NSSlider class]]) {
            NSSlider *sl = (NSSlider *)entry.control;
            NSControlSize cs = small ? NSControlSizeSmall : NSControlSizeRegular;
            if (sl.controlSize != cs) sl.controlSize = cs;
            if (sl.trackFillColor != tint && ![sl.trackFillColor isEqual:tint]) sl.trackFillColor = tint;
            if (fabs(sl.minValue - c->min_val) > 1e-6) sl.minValue = c->min_val;
            double maxv = (c->max_val > c->min_val) ? c->max_val : (c->min_val + 1.0);
            if (fabs(sl.maxValue - maxv) > 1e-6) sl.maxValue = maxv;
            NSInteger ticks = (c->step_val > 1.5) ? (NSInteger)llround(c->step_val) : 0;
            if (sl.numberOfTickMarks != ticks) {
                sl.numberOfTickMarks = ticks;
                sl.allowsTickMarkValuesOnly = (ticks > 0);
            }
            if (canSyncVal && fabs(sl.doubleValue - c->value) > (bound ? 0.0 : 1e-4)) {
                sl.doubleValue = c->value;
                entry.liveValue = c->value;
            }
        } else if (c->kind == BK_NCTL_KIND_SEGMENTED && [entry.control isKindOfClass:[NSSegmentedControl class]]) {
            NSSegmentedControl *seg = (NSSegmentedControl *)entry.control;
            BOOL isCapsule = ((c->flags & (BK_NCTL_STYLE_GLASS | BK_NCTL_STYLE_CAPSULE)) != 0u);
            NSSegmentStyle ss = isCapsule ? NSSegmentStyleCapsule : NSSegmentStyleAutomatic;
            if (seg.segmentStyle != ss) seg.segmentStyle = ss;
            if (seg.selectedSegmentBezelColor != tint && ![seg.selectedSegmentBezelColor isEqual:tint]) seg.selectedSegmentBezelColor = tint;
            if (@available(macOS 26.0, *)) {
                NSControlBorderShape bs = isCapsule ? NSControlBorderShapeCapsule : NSControlBorderShapeRoundedRectangle;
                if (seg.borderShape != bs) seg.borderShape = bs;
                NSControlSize cs = small ? NSControlSizeSmall : isCapsule
                    ? ((rect.size.height >= 32.0) ? NSControlSizeExtraLarge : NSControlSizeLarge)
                    : ((rect.size.height <= 20.0) ? NSControlSizeSmall : NSControlSizeRegular);
                if (seg.controlSize != cs) seg.controlSize = cs;
            }
            if (wantGlassWrap && [entry.containerView isKindOfClass:NSClassFromString(@"NSGlassEffectView")]) {
                if (@available(macOS 26.0, *)) {
                    NSGlassEffectView *gv = (NSGlassEffectView *)entry.containerView;
                    CGFloat rad = rect.size.height * 0.5;
                    if (fabs(gv.cornerRadius - rad) > 0.25) gv.cornerRadius = rad;
                }
            }
            if (![entry.lastItems isEqualToString:itemsStr]) {
                NSArray<NSString *> *parts = itemsStr.length > 0 ? [itemsStr componentsSeparatedByString:@"\t"] : @[];
                seg.segmentCount = (NSInteger)parts.count;
                for (NSUInteger si = 0; si < parts.count; si++) {
                    NSString *tok = parts[si];
                    if ([tok hasPrefix:@"sym:"]) {
                        NSString *sname = [tok substringFromIndex:4];
                        [seg setImage:[NSImage imageWithSystemSymbolName:sname accessibilityDescription:sname] forSegment:(NSInteger)si];
                        [seg setLabel:@"" forSegment:(NSInteger)si];
                    } else {
                        [seg setLabel:tok forSegment:(NSInteger)si];
                        [seg setImage:nil forSegment:(NSInteger)si];
                    }
                }
                entry.lastItems = itemsStr;
            }
            if (canSyncVal || entry.queuedChange) {
                NSInteger want = (NSInteger)llround(entry.queuedChange ? entry.liveValue : c->value);
                if (want >= 0 && want < seg.segmentCount && seg.selectedSegment != want) {
                    seg.selectedSegment = want;
                    entry.liveValue = (double)want;
                }
            }
        } else if (c->kind == BK_NCTL_KIND_STEPPER && [entry.control isKindOfClass:[NSStepper class]]) {
            NSStepper *stp = (NSStepper *)entry.control;
            NSControlSize cs = (small || rect.size.height <= 20.0) ? NSControlSizeSmall : NSControlSizeRegular;
            if (stp.controlSize != cs) stp.controlSize = cs;
            if ((c->flags & BK_NCTL_SYNTH_CLICK) != 0u) {
                stp.minValue = -1e9;
                stp.maxValue = 1e9;
                stp.increment = 1.0;
                stp.valueWraps = NO;
            } else {
                stp.minValue = c->min_val;
                stp.maxValue = (c->max_val > c->min_val) ? c->max_val : (c->min_val + 1.0);
                stp.increment = (isfinite(c->step_val) && c->step_val > 0.0) ? c->step_val : 1.0;
                stp.valueWraps = (c->flags & BK_NCTL_WRAP) != 0u;
                if (canSyncVal && fabs(stp.doubleValue - c->value) > (bound ? 0.0 : 1e-4)) {
                    stp.doubleValue = c->value;
                    entry.prevStepperVal = c->value;
                    entry.liveValue = c->value;
                }
            }
        } else if (c->kind == BK_NCTL_KIND_MENU_BUTTON && [entry.control isKindOfClass:[BKMacHostedPopUpButton class]]) {
            BKMacHostedPopUpButton *pu = (BKMacHostedPopUpButton *)entry.control;
            BOOL hasMenu = (itemsStr.length > 0 && [itemsStr containsString:@"\t"]) || ((c->flags & BK_NCTL_SYNTH_CLICK) == 0u);
            BOOL formStyle = (c->flags & BK_NCTL_STYLE_SUBTLE) != 0u;
            pu.bkHasBuiltInMenu = hasMenu;
            if (pu.bkFormStyle != formStyle || pu.bkIsLight != isLight || pu.bkTint != tint) {
                pu.bkTint = tint;
                pu.bkFormStyle = formStyle;
                pu.bkIsLight = isLight;
                pu.bordered = !formStyle;
                if ([pu.cell isKindOfClass:[NSPopUpButtonCell class]]) {
                    ((NSPopUpButtonCell *)pu.cell).alignment = formStyle ? NSTextAlignmentRight : NSTextAlignmentNatural;
                }
                [pu setNeedsDisplay:YES];
            }
            NSControlSize cs = (small || rect.size.height <= 20.0) ? NSControlSizeSmall : NSControlSizeRegular;
            if (pu.controlSize != cs) pu.controlSize = cs;
            if (![entry.lastItems isEqualToString:itemsStr]) {
                [pu removeAllItems];
                NSArray<NSString *> *parts = itemsStr.length > 0 ? [itemsStr componentsSeparatedByString:@"\t"] : @[lblStr ?: @""];
                [pu addItemsWithTitles:parts];
                entry.lastItems = itemsStr;
            }
            if (hasMenu && (canSyncVal || entry.queuedChange)) {
                NSInteger want = (NSInteger)llround(entry.queuedChange ? entry.liveValue : c->value);
                if (want >= 0 && want < pu.numberOfItems && pu.indexOfSelectedItem != want) {
                    [pu selectItemAtIndex:want];
                    entry.liveValue = (double)want;
                }
            } else if (!hasMenu && pu.numberOfItems > 0 && pu.indexOfSelectedItem != 0) {
                [pu selectItemAtIndex:0];
            }
        } else if (c->kind == BK_NCTL_KIND_BUTTON && [entry.control isKindOfClass:[NSButton class]]) {
            NSButton *btn = (NSButton *)entry.control;
            BOOL isGlass = (c->flags & BK_NCTL_STYLE_GLASS) != 0u;
            BOOL isProm  = (c->flags & BK_NCTL_STYLE_PROMINENT) != 0u;
            BOOL isDest  = (c->flags & BK_NCTL_STYLE_DESTRUCTIVE) != 0u;
            BOOL isSubt  = (c->flags & BK_NCTL_STYLE_SUBTLE) != 0u;
            BOOL isCirc  = (c->flags & BK_NCTL_STYLE_CIRCLE) != 0u;
            BOOL isCap   = (c->flags & BK_NCTL_STYLE_CAPSULE) != 0u;
            NSArray<NSString *> *parts = [itemsStr componentsSeparatedByString:@"\t"];
            // A third part marks a button in a row. Only a prominent one there has the app's colour; the others are plain.
            BOOL isPlain = parts.count > 2 && !isProm && !explicitTint;
            // Play and Shuffle in the header of an album: a page's main buttons, 36 points high
            BOOL isLarge = parts.count > 3 && [parts[3] isEqualToString:@"large"];
            NSColor *fill = isPlain ? nil : tint;
            // In a window at the back AppKit draws a prominent button grey, with its own ink
            BOOL isKey = self.window.isKeyWindow;
            if (isProm && appTint && !explicitTint && c->tint_a > 0.01f) {
                // The page has made the app's tint as dark as white ink needs, which it only sends with the window in front
                fill = isKey ? [NSColor colorWithSRGBRed:c->tint_r green:c->tint_g blue:c->tint_b alpha:c->tint_a] : btn.bezelColor ?: tint;
            }
            NSColor *ink = isProm && fill && isKey && !disabled ? bk_ink_on(fill) : nil;
            NSControlSize oldSize = btn.controlSize;

            if (isSubt) {
                btn.bordered = NO;
                btn.bezelStyle = NSBezelStyleAccessoryBarAction;
                btn.controlSize = small ? NSControlSizeSmall : NSControlSizeRegular;
            } else {
                btn.bordered = YES;
                if (isGlass) {
                    if (@available(macOS 26.0, *)) {
                        btn.bezelStyle = NSBezelStyleGlass;
                        btn.controlSize = small ? NSControlSizeSmall : (rect.size.height >= 32.0) ? NSControlSizeExtraLarge : NSControlSizeLarge;
                    } else {
                        btn.bezelStyle = NSBezelStyleToolbar;
                        btn.controlSize = small ? NSControlSizeSmall : NSControlSizeRegular;
                    }
                } else {
                    btn.bezelStyle = NSBezelStylePush;
                    btn.controlSize = (small || rect.size.height <= 20.0) ? NSControlSizeSmall : (isLarge || (isProm && isCap && rect.size.height >= 28.0)) ? NSControlSizeLarge : NSControlSizeRegular;
                    if (@available(macOS 26.0, *)) {
                        if (isLarge) btn.controlSize = NSControlSizeExtraLarge;
                    }
                }
            }
            if (@available(macOS 26.0, *)) {
                // AppKit can keep the same button as the page changes its style. Restore both defaults too.
                btn.borderShape = isSubt ? NSControlBorderShapeAutomatic :
                    isCirc && (isGlass || isLarge) ? NSControlBorderShapeCircle :
                    // At this size the automatic shape is a capsule, and unlike the explicit one it stays 36 points high with a larger font
                    isGlass || (isCap && !isLarge) ? NSControlBorderShapeCapsule : NSControlBorderShapeAutomatic;
                btn.tintProminence = isProm ? NSTintProminencePrimary :
                    !isGlass && !isSubt && fill ? NSTintProminenceSecondary : NSTintProminenceAutomatic;
            }
            if (@available(macOS 11.0, *)) {
                btn.hasDestructiveAction = isDest;
            }
            if (fill && (explicitTint || isProm || (!isGlass && !isSubt))) {
                btn.bezelColor = fill;
            } else if (isProm) {
                btn.bezelColor = [NSColor controlAccentColor];
            } else {
                btn.bezelColor = nil;
            }

            CGFloat pt = (isGlass || isLarge || (isSubt && rect.size.height >= 30.0)) ? 15.0 : 13.0;
            BOOL newFont = isLarge != entry.largeButton;
            if (newFont) {
                entry.largeButton = isLarge;
                btn.font = isLarge ? [NSFont systemFontOfSize:15.0 weight:NSFontWeightSemibold] : [NSFont systemFontOfSize:NSFont.systemFontSize];
            }
            NSString *title = parts.firstObject ?: @"";
            BOOL newItems = entry.buttonSymbolSize != pt || ![entry.lastItems isEqualToString:itemsStr];
            BOOL newInk = btn.contentTintColor != ink && ![btn.contentTintColor isEqual:ink];
            if (newItems || newInk) {
                entry.buttonSymbolSize = pt;
                NSString *sym   = (parts.count > 1) ? parts[1] : @"";
                btn.toolTip = parts.count > 2 && parts[2].length > 0 ? parts[2] : nil;
                if (parts.count > 2 && !isLarge) {
                    bk_set_row_button_image(btn, sym, title.length > 0);
                } else if (sym.length > 0) {
                    NSImage *img = [NSImage imageWithSystemSymbolName:sym accessibilityDescription:(lblStr.length > 0 ? lblStr : title)];
                    if (@available(macOS 12.0, *)) {
                        NSImageSymbolConfiguration *scfg = [NSImageSymbolConfiguration configurationWithPointSize:pt weight:isLarge ? NSFontWeightSemibold : NSFontWeightMedium];
                        NSImage *cfgImg = [img imageWithSymbolConfiguration:scfg];
                        if (cfgImg) img = cfgImg;
                    }
                    btn.image = isLarge && title.length > 0 ? bk_spaced_symbol(img, 3.0, btn.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft) : img;
                    btn.imagePosition = (title.length > 0) ? NSImageLeading : NSImageOnly;
                    btn.imageHugsTitle = YES;
                } else {
                    btn.image = nil;
                    btn.imagePosition = NSNoImage;
                }
                btn.image = bk_inked_symbol(btn.image, ink);
                entry.lastItems = itemsStr;
            }
            if (newItems || newInk || newFont || btn.controlSize != oldSize) {
                btn.contentTintColor = ink;
                btn.title = title;  // in AppKit's own font and ink
                if (ink && title.length > 0) {
                    NSMutableAttributedString *inked = [btn.attributedTitle mutableCopy];
                    [inked addAttribute:NSForegroundColorAttributeName value:ink range:NSMakeRange(0, inked.length)];
                    btn.attributedTitle = inked;
                }
            }
        } else if (c->kind == BK_NCTL_KIND_GLASS_GROUP) {
            if (@available(macOS 26.0, *)) {
                if ([entry.containerView isKindOfClass:[NSGlassEffectView class]]) {
                    NSGlassEffectView *gv = (NSGlassEffectView *)entry.containerView;
                    CGFloat rad = rect.size.height * 0.5;
                    if (fabs(gv.cornerRadius - rad) > 0.25) gv.cornerRadius = rad;
                }
            }
        } else if (c->kind == BK_NCTL_KIND_DATE_PICKER && [entry.control isKindOfClass:[NSDatePicker class]]) {
            NSDatePicker *dp = (NSDatePicker *)entry.control;
            NSControlSize cs = small ? NSControlSizeSmall : NSControlSizeRegular;
            if (dp.controlSize != cs) {
                dp.controlSize = cs;
                entry.lastRect = CGRectZero;
            }
            BOOL graphical = (c->flags & BK_NCTL_STYLE_SUBTLE) != 0u;
            NSDatePickerStyle wantStyle = graphical ? NSDatePickerStyleClockAndCalendar : NSDatePickerStyleTextFieldAndStepper;
            if (dp.datePickerStyle != wantStyle) {
                dp.datePickerStyle = wantStyle;
                entry.lastRect = CGRectZero;
            }
            int mode = (int)llround(c->step_val);
            NSDatePickerElementFlags els = (mode == 1)
                ? NSDatePickerElementFlagYearMonthDay
                : (mode == 2)
                    ? NSDatePickerElementFlagHourMinute
                    : (NSDatePickerElementFlagYearMonthDay | NSDatePickerElementFlagHourMinute);
            if (dp.datePickerElements != els) {
                dp.datePickerElements = els;
                entry.lastRect = CGRectZero;
            }
            dp.minDate = (c->min_val > 1.0) ? [NSDate dateWithTimeIntervalSince1970:c->min_val] : nil;
            dp.maxDate = (c->max_val > 1.0) ? [NSDate dateWithTimeIntervalSince1970:c->max_val] : nil;
            if (canSyncVal) {
                double curTs = dp.dateValue ? dp.dateValue.timeIntervalSince1970 : 0.0;
                if (fabs(curTs - c->value) > (bound ? 0.0 : 0.5)) {
                    dp.dateValue = [NSDate dateWithTimeIntervalSince1970:c->value];
                    entry.liveValue = c->value;
                }
            }
            // Fit textual NSDatePicker to AppKit's exact intrinsic fittingSize so the stepper is never squashed
            if (!graphical) {
                NSSize fit = dp.fittingSize;
                if (fit.width > 20.0 && fit.height > 14.0) {
                    CGFloat lx = rect.origin.x - clipR.origin.x;
                    CGFloat ly = rect.origin.y - clipR.origin.y;
                    CGFloat lw = rect.size.width;
                    CGFloat lh = rect.size.height;
                    CGFloat dw = fmin(lw, fit.width);
                    CGFloat dh = fit.height;
                    CGRect target = [self backingAlignedRect:NSMakeRect(lx + (lw - dw), ly + (lh - dh) * 0.5, dw, dh) options:NSAlignAllEdgesNearest];
                    if (!CGRectEqualToRect(dp.frame, target)) {
                        dp.frame = target;
                    }
                }
            }
        } else if (c->kind == BK_NCTL_KIND_SPINNER) {
            if (![entry.containerView isKindOfClass:[BKMacHostedSpinner class]]) continue;
            BKMacHostedSpinner *sp = (BKMacHostedSpinner *)entry.containerView;
            if (sp.bkSpins == occluded) {
                sp.bkSpins = !occluded;
                if (occluded) [sp stopAnimation:nil];
                else [sp startAnimation:nil];
            }
            if (![entry.lastLabel isEqualToString:lblStr]) {
                sp.accessibilityLabel = lblStr;
                entry.lastLabel = lblStr;
            }
        } else if (c->kind == BK_NCTL_KIND_PULSE_GRID) {
            if (![entry.containerView isKindOfClass:[BKPulseGridView class]]) continue;
            BKPulseGridView *pg = (BKPulseGridView *)entry.containerView;
            if (![entry.lastLabel isEqualToString:lblStr]) {
                entry.lastLabel = lblStr;
                pg.accessibilityLabel = lblStr.length > 0u ? lblStr : @"Working";
            }
            if (pg.bkOccluded != occluded) pg.bkOccluded = occluded;
            [pg bkRefreshAnimationState];
        } else if (c->kind == BK_NCTL_KIND_COLOR_WELL && [entry.control isKindOfClass:[NSColorWell class]]) {
            NSColorWell *cw = (NSColorWell *)entry.control;
            if (@available(macOS 14.0, *)) {
                cw.supportsAlpha = (c->flags & BK_NCTL_CONTINUOUS) != 0u;
            }
            if (canSyncVal) {
                uint32_t wantArgb = (uint32_t)llround(fmax(0.0, c->value));
                uint32_t curArgb = bk_pack_nscolor(cw.color);
                if (curArgb != wantArgb) {
                    cw.color = bk_unpack_nscolor(wantArgb);
                    entry.liveValue = (double)wantArgb;
                }
            }
        }
    }

    // Remove unused controls
    NSMutableArray<NSNumber *> *toRemove = nil;
    for (NSNumber *k in _hostedControls) {
        if (!_hostedControls[k].usedThisFrame) {
            if (!toRemove) toRemove = [NSMutableArray array];
            [toRemove addObject:k];
        }
    }
    for (NSNumber *k in toRemove) [self dropControlEntry:_hostedControls[k]];

    if (orderDirty && self.controlHost.subviews.count > 1) {
        [self.controlHost sortSubviewsUsingFunction:bk_compare_mac_clip_views context:NULL];
    }
    if (self.controlHost.layer) self.controlHost.layer.zPosition = 30.0;
}

/// A Settings page scrolls under its title bar, which blurs what is drawn but lies below the hosted controls: they end at its edge
- (CGRect)clipBelowSettingsTitleBar:(CGRect)clip {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || slot->style_mode != BK_WIN_SETTINGS || !self.window) return clip;
    CGFloat top = self.bounds.size.height - self.window.contentLayoutRect.size.height;
    if (clip.origin.y >= top) return clip;
    return CGRectMake(clip.origin.x, top, clip.size.width, fmax(0.0, CGRectGetMaxY(clip) - top));
}

- (void)tintChanged {
    _lastCtrlBytes = nil;
    [_sheet.subCanvas tintChanged];
    for (BKMacPopoverEntry *p in _popovers.allValues) [p.subCanvas tintChanged];
    for (BKMacHostedControlEntry *e in _hostedControls.allValues) {
        if ([e.control isKindOfClass:[BKMacHostedPopUpButton class]]) e.control.needsDisplay = YES;  // draws its own colours
    }
}

- (uint32_t)pollNativeControl:(uint32_t)controlId outValue:(double *)outValue {
    if (controlId == 0u) {
        // Capability probe: live macOS AppKit host supports hosted native controls!
        if (outValue) *outValue = 1.0;
        return BK_NCTL_POLL_ACTIVE;
    }
    BKMacHostedControlEntry *e = _hostedControls[@(controlId)];
    if (!e) {
        if (outValue) *outValue = 0.0;
        return 0u;
    }
    if (outValue) *outValue = e.liveValue;
    uint32_t fl = BK_NCTL_POLL_ACTIVE;
    if (e.dirtyChanged && !e.queuedChange) {
        fl |= BK_NCTL_POLL_CHANGED;
        e.dirtyChanged = NO;
    }
    if (e.isTracking) fl |= BK_NCTL_POLL_TRACKING;
    return fl;
}
