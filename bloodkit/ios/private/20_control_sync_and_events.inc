
// ----------------------------------------------------------------------------
// Hosted Native iOS Controls Sync, Recycling & Events (PR #43)
// ----------------------------------------------------------------------------

static uint32_t bk_pack_uicolor(UIColor *c, UITraitCollection *tc);
static UIColor *bk_ink_on(UIColor *fill);
static UIFeedbackGenerator *bk_ios_feedback_generator(uint32_t pattern);

// The controls that click from one value to the next. A switch, a slider and a date picker have haptics of UIKit's own.
static BOOL bk_control_clicks(uint32_t kind) {
    return kind == BK_NCTL_KIND_SEGMENTED || kind == BK_NCTL_KIND_STEPPER;
}

// Two increments below a thousandth can still be different on a reused stepper.
static uint64_t bk_control_range_bits(double value) {
    uint64_t bits;
    memcpy(&bits, &value, sizeof bits);
    return bits;
}

static UIColor *bk_unpack_uicolor(uint32_t argb) {
    CGFloat a = (CGFloat)((argb >> 24) & 0xFFu) / 255.0;
    CGFloat r = (CGFloat)((argb >> 16) & 0xFFu) / 255.0;
    CGFloat g = (CGFloat)((argb >> 8) & 0xFFu) / 255.0;
    CGFloat b = (CGFloat)(argb & 0xFFu) / 255.0;
    return [UIColor colorWithRed:r green:g blue:b alpha:a];
}

static double bk_read_control_value(UIControl *ctrl, uint32_t kind) {
    if (kind == BK_NCTL_KIND_SWITCH && [ctrl isKindOfClass:[UISwitch class]]) {
        return ((UISwitch *)ctrl).isOn ? 1.0 : 0.0;
    }
    if (kind == BK_NCTL_KIND_SLIDER && [ctrl isKindOfClass:[UISlider class]]) {
        return (double)((UISlider *)ctrl).value;
    }
    if (kind == BK_NCTL_KIND_SEGMENTED && [ctrl isKindOfClass:[UISegmentedControl class]]) {
        NSInteger idx = ((UISegmentedControl *)ctrl).selectedSegmentIndex;
        return (idx >= 0) ? (double)idx : 0.0;
    }
    if (kind == BK_NCTL_KIND_STEPPER && [ctrl isKindOfClass:[UIStepper class]]) {
        return ((UIStepper *)ctrl).value;
    }
    if (kind == BK_NCTL_KIND_DATE_PICKER && [ctrl isKindOfClass:[UIDatePicker class]]) {
        NSDate *d = ((UIDatePicker *)ctrl).date;
        return d ? d.timeIntervalSince1970 : 0.0;
    }
    return 0.0;
}

static CGPoint bk_synth_control_point(BKIOSHostedControlEntry *entry) {
    CGRect r = entry.rawRect;
    CGFloat cy = CGRectGetMidY(r);
    if (entry.kind == BK_NCTL_KIND_SLIDER && [entry.controlView isKindOfClass:[UISlider class]]) {
        UISlider *sl = (UISlider *)entry.controlView;
        double span = (double)sl.maximumValue - (double)sl.minimumValue;
        double t = (span > 1e-6) ? (((double)sl.value - (double)sl.minimumValue) / span) : 0.0;
        if (t < 0.0) t = 0.0;
        if (t > 1.0) t = 1.0;
        return CGPointMake(r.origin.x + (CGFloat)t * r.size.width, cy);
    }
    return CGPointMake(CGRectGetMidX(r), cy);
}

- (void)onHostedControlTouchDown:(UIControl<BKIOSHostedControlProtocol> *)ctrl {
    BKIOSHostedControlEntry *entry = _hostedControls[@(ctrl.bkControlId)];
    if (!entry) return;
    entry.pendingSliderRepeat = NO;
    entry.isTracking = YES;
    if (bk_control_clicks(entry.kind)) [bk_ios_feedback_generator(BK_HAPTIC_LEVEL) prepare];
    if (entry.synthClick && entry.kind == BK_NCTL_KIND_SLIDER) {
        BkWindowSlot *slot = bk_slot_get(self.bkHandle);
        if (slot) {
            CGPoint pt = bk_synth_control_point(entry);
            BkEvent ev = {0};
            ev.kind = BK_EV_MOUSE_DOWN;
            ev.a = 1u;
            ev.x = (float)pt.x;
            ev.y = (float)pt.y;
            ev.d = _bkSurfaceId;
            ev.timestamp_s = CACurrentMediaTime();
            bk_slot_push_event(slot, ev);
        }
    }
    [self requestDisplayLinkWake:YES];
}

- (void)onHostedControlValueChanged:(UIControl<BKIOSHostedControlProtocol> *)ctrl {
    [self hostedControl:ctrl ended:NO];
}

- (void)hostedControl:(UIControl<BKIOSHostedControlProtocol> *)ctrl ended:(BOOL)ended {
    BKIOSHostedControlEntry *entry = _hostedControls[@(ctrl.bkControlId)];
    if (!entry) return;
    uint32_t argb = 0;
    double val;
    if (entry.kind == BK_NCTL_KIND_COLOR_WELL && [ctrl isKindOfClass:[UIColorWell class]]) {
        UIColor *col = ((UIColorWell *)ctrl).selectedColor;
        argb = bk_pack_uicolor(col ?: [UIColor clearColor], ctrl.traitCollection);
        val = (double)argb;
    } else {
        val = bk_read_control_value(ctrl, entry.kind);
    }
    // UIKit can repeat the final valueChanged synchronously after touch-up.
    if (entry.pendingSliderRepeat) {
        entry.pendingSliderRepeat = NO;
        if (!ended && val == entry.liveValue) return;
    }
    // UIKit only calls this for a person's own change, with the new value on screen already
    if (bk_control_clicks(entry.kind) && val != entry.liveValue) bk_haptic(self.bkHandle, BK_HAPTIC_LEVEL);
    entry.liveValue = val;
    entry.dirtyChanged = YES;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        double now = CACurrentMediaTime();
        BkEvent ev = {0};
        ev.kind = BK_EV_NATIVE_CONTROL_CHANGED;
        ev.a = entry.controlId;
        ev.b = entry.kind;
        ev.d = _bkSurfaceId;
        bk_set_control_value(&ev, val);
        if (entry.kind == BK_NCTL_KIND_SLIDER) {
            ev.c = !entry.isTracking ? 1u : 0u;
        } else if (entry.kind == BK_NCTL_KIND_SWITCH) {
            ev.c = (val > 0.5) ? 1u : 0u;
        } else if (entry.kind == BK_NCTL_KIND_SEGMENTED || entry.kind == BK_NCTL_KIND_STEPPER) {
            ev.c = (val >= 0.0 && val <= UINT32_MAX) ? (uint32_t)llround(val) : 0u;
        } else if (entry.kind == BK_NCTL_KIND_COLOR_WELL) {
            ev.c = argb;
        }
        ev.timestamp_s = now;
        entry.queuedChange = bk_push_control_change(slot, ev, entry.eventDriven);

        // Legacy immutable-arg callers (ios_switch / ios_slider): synthesize matching pointer event
        // so existing apps' click/drag handlers update without requiring API changes!
        if (entry.synthClick) {
            CGPoint pt = bk_synth_control_point(entry);
            if (entry.kind == BK_NCTL_KIND_SLIDER) {
                BkEvent mev = {0};
                mev.kind = BK_EV_MOUSE_DRAGGED;
                mev.x = (float)pt.x;
                mev.y = (float)pt.y;
                mev.d = _bkSurfaceId;
                mev.timestamp_s = now;
                bk_slot_push_event(slot, mev);
            } else {
                BkEvent md = {0};
                md.kind = BK_EV_MOUSE_DOWN;
                md.a = 1u;
                md.x = (float)pt.x;
                md.y = (float)pt.y;
                md.d = _bkSurfaceId;
                md.timestamp_s = now;
                bk_slot_push_event(slot, md);
                BkEvent mu = {0};
                mu.kind = BK_EV_MOUSE_UP;
                mu.a = 1u;
                mu.x = (float)pt.x;
                mu.y = (float)pt.y;
                mu.d = _bkSurfaceId;
                mu.timestamp_s = now;
                bk_slot_push_event(slot, mu);
            }
        }
    }
    [self requestDisplayLinkWake:YES];
}

- (void)onHostedControlTouchEnd:(UIControl<BKIOSHostedControlProtocol> *)ctrl {
    BKIOSHostedControlEntry *entry = _hostedControls[@(ctrl.bkControlId)];
    if (!entry) return;
    BOOL wasTracking = entry.isTracking;
    entry.isTracking = NO;
    if (wasTracking && entry.eventDriven && entry.kind == BK_NCTL_KIND_SLIDER) {
        [self hostedControl:ctrl ended:YES];
        entry.pendingSliderRepeat = YES;
        dispatch_async(dispatch_get_main_queue(), ^{ entry.pendingSliderRepeat = NO; });
    }
    if (wasTracking && entry.synthClick && entry.kind == BK_NCTL_KIND_SLIDER) {
        BkWindowSlot *slot = bk_slot_get(self.bkHandle);
        if (slot) {
            CGPoint pt = bk_synth_control_point(entry);
            BkEvent ev = {0};
            ev.kind = BK_EV_MOUSE_UP;
            ev.a = 1u;
            ev.x = (float)pt.x;
            ev.y = (float)pt.y;
            ev.d = _bkSurfaceId;
            ev.timestamp_s = CACurrentMediaTime();
            bk_slot_push_event(slot, ev);
        }
    }
    [self requestDisplayLinkWake:YES];
}

- (UIControl<BKIOSHostedControlProtocol> *)dequeueHostedControlOfKind:(uint32_t)kind {
    UIControl<BKIOSHostedControlProtocol> *ctrl = nil;
    if (kind == BK_NCTL_KIND_SWITCH) {
        if (_recycledSwitches.count > 0) {
            ctrl = _recycledSwitches.lastObject;
            [_recycledSwitches removeLastObject];
        } else {
            ctrl = [[BKIOSHostedSwitch alloc] initWithFrame:CGRectZero];
        }
    } else if (kind == BK_NCTL_KIND_SLIDER) {
        if (_recycledSliders.count > 0) {
            ctrl = _recycledSliders.lastObject;
            [_recycledSliders removeLastObject];
        } else {
            ctrl = [[BKIOSHostedSlider alloc] initWithFrame:CGRectZero];
        }
    } else if (kind == BK_NCTL_KIND_SEGMENTED) {
        if (_recycledSegmented.count > 0) {
            ctrl = _recycledSegmented.lastObject;
            [_recycledSegmented removeLastObject];
        } else {
            ctrl = [[BKIOSHostedSegmentedControl alloc] initWithFrame:CGRectZero];
        }
    } else if (kind == BK_NCTL_KIND_STEPPER) {
        if (_recycledSteppers.count > 0) {
            ctrl = _recycledSteppers.lastObject;
            [_recycledSteppers removeLastObject];
        } else {
            ctrl = [[BKIOSHostedStepper alloc] initWithFrame:CGRectZero];
        }
    } else if (kind == BK_NCTL_KIND_MENU_BUTTON) {
        if (_recycledMenuButtons.count > 0) {
            ctrl = _recycledMenuButtons.lastObject;
            [_recycledMenuButtons removeLastObject];
        } else {
            BKIOSHostedMenuButton *mb = [BKIOSHostedMenuButton buttonWithType:UIButtonTypeSystem];
            mb.showsMenuAsPrimaryAction = YES;
            ctrl = mb;
        }
    } else if (kind == BK_NCTL_KIND_BUTTON) {
        ctrl = [BKIOSHostedButton buttonWithType:UIButtonTypeSystem];
        [ctrl addTarget:self action:@selector(onHostedControlValueChanged:) forControlEvents:UIControlEventTouchUpInside];
        return ctrl;
    } else if (kind == BK_NCTL_KIND_DATE_PICKER) {
        BKIOSHostedDatePicker *dp = [[BKIOSHostedDatePicker alloc] initWithFrame:CGRectZero];
        dp.preferredDatePickerStyle = UIDatePickerStyleCompact;
        ctrl = dp;
    } else if (kind == BK_NCTL_KIND_COLOR_WELL) {
        BKIOSHostedColorWell *cw = [[BKIOSHostedColorWell alloc] initWithFrame:CGRectZero];
        ctrl = cw;
    } else if (kind == BK_NCTL_KIND_SPINNER) {
        return [[BKIOSHostedSpinner alloc] initWithFrame:CGRectZero];
    }
    if (ctrl) {
        [ctrl removeTarget:self action:NULL forControlEvents:UIControlEventAllEvents];
        if (kind != BK_NCTL_KIND_MENU_BUTTON) {
            [ctrl addTarget:self action:@selector(onHostedControlValueChanged:) forControlEvents:UIControlEventValueChanged];
            if (kind != BK_NCTL_KIND_DATE_PICKER && kind != BK_NCTL_KIND_COLOR_WELL) {
                [ctrl addTarget:self action:@selector(onHostedControlTouchDown:) forControlEvents:UIControlEventTouchDown];
                [ctrl addTarget:self action:@selector(onHostedControlTouchEnd:)
                         forControlEvents:(UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel)];
            }
        }
    }
    return ctrl;
}

- (void)configureHostedMenuButton:(BKIOSHostedMenuButton *)btn
                            entry:(BKIOSHostedControlEntry *)entry
                          options:(NSArray<NSString *> *)options
                      selectedIdx:(NSInteger)selIdx
                         tintCol:(UIColor *)tintCol {
    if (!btn || !entry) return;
    NSString *selTitle = (selIdx >= 0 && (NSUInteger)selIdx < options.count)
        ? options[(NSUInteger)selIdx]
        : (options.count > 0 ? options[0] : @"");

    UIButtonConfiguration *bcfg = [UIButtonConfiguration plainButtonConfiguration];
    bcfg.title = selTitle;
    bcfg.baseForegroundColor = tintCol ?: [UIColor secondaryLabelColor];
    bcfg.contentInsets = NSDirectionalEdgeInsetsZero;
    bcfg.imagePlacement = NSDirectionalRectEdgeTrailing;
    bcfg.imagePadding = 4.0;
    UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:13.0
                                                                                         weight:UIImageSymbolWeightSemibold
                                                                                          scale:UIImageSymbolScaleSmall];
    bcfg.image = [UIImage systemImageNamed:@"chevron.up.chevron.down" withConfiguration:symCfg];
    bcfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *incoming) {
        NSMutableDictionary *d = [incoming mutableCopy];
        d[NSFontAttributeName] = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        return d;
    };
    btn.configuration = bcfg;
    btn.accessibilityValue = selTitle;

    NSMutableArray<UIAction *> *acts = [NSMutableArray arrayWithCapacity:options.count];
    __weak typeof(self) weakSelf = self;
    __weak BKIOSHostedControlEntry *weakEntry = entry;
    __weak BKIOSHostedMenuButton *weakBtn = btn;
    UIColor *savedTint = tintCol;
    for (NSUInteger i = 0; i < options.count; i++) {
        NSString *opt = options[i];
        NSUInteger pickedIdx = i;
        UIAction *act = [UIAction actionWithTitle:opt image:nil identifier:nil handler:^(__kindof UIAction *a) {
            (void)a;
            BKIOSCanvasView *s = weakSelf;
            BKIOSHostedControlEntry *e = weakEntry;
            BKIOSHostedMenuButton *b = weakBtn;
            if (!s || !e || !b) return;
            e.liveValue = (double)pickedIdx;
            e.dirtyChanged = YES;
            [s configureHostedMenuButton:b entry:e options:e.menuOptions selectedIdx:(NSInteger)pickedIdx tintCol:savedTint];
            BkWindowSlot *sl = bk_slot_get(s.bkHandle);
            if (sl) {
                BkEvent ev = {0};
                ev.kind = BK_EV_NATIVE_CONTROL_CHANGED;
                ev.a = e.controlId;
                ev.b = e.kind;
                ev.c = (uint32_t)pickedIdx;
                ev.d = s.bkSurfaceId;
                ev.x = (float)pickedIdx;
                ev.timestamp_s = CACurrentMediaTime();
                e.queuedChange = bk_push_control_change(sl, ev, e.eventDriven);
            }
            [s requestDisplayLinkWake:YES];
        }];
        act.state = ((NSInteger)i == selIdx) ? UIMenuElementStateOn : UIMenuElementStateOff;
        [acts addObject:act];
    }
    btn.menu = [UIMenu menuWithTitle:@"" children:acts];
    btn.showsMenuAsPrimaryAction = YES;
}

- (void)recycleHostedControlEntry:(BKIOSHostedControlEntry *)entry {
    if (!entry) return;
    [entry.wrapper removeFromSuperview];
    UIControl<BKIOSHostedControlProtocol> *ctrl = entry.controlView;
    if (!ctrl) return;
    [ctrl removeTarget:self action:NULL forControlEvents:UIControlEventAllEvents];
    [ctrl removeFromSuperview];
    ctrl.bkControlId = 0;
    ctrl.bkOccluded = YES;
    ctrl.bkVisibleRectInCanvas = CGRectZero;
    ctrl.enabled = YES;
    ctrl.accessibilityLabel = nil;
    ctrl.accessibilityValue = nil;
    if ([ctrl conformsToProtocol:@protocol(BKIOSRowControl)]) ((id<BKIOSRowControl>)ctrl).bkAxRow = CGRectZero;
    if (entry.kind == BK_NCTL_KIND_SWITCH && [ctrl isKindOfClass:[BKIOSHostedSwitch class]]) {
        ((BKIOSHostedSwitch *)ctrl).onTintColor = nil;
        if (_recycledSwitches.count < 16) [_recycledSwitches addObject:(BKIOSHostedSwitch *)ctrl];
    } else if (entry.kind == BK_NCTL_KIND_SLIDER && [ctrl isKindOfClass:[BKIOSHostedSlider class]]) {
        BKIOSHostedSlider *sl = (BKIOSHostedSlider *)ctrl;
        sl.minimumTrackTintColor = nil;
        sl.tintColor = nil;
        if (_recycledSliders.count < 16) [_recycledSliders addObject:sl];
    } else if (entry.kind == BK_NCTL_KIND_SEGMENTED && [ctrl isKindOfClass:[BKIOSHostedSegmentedControl class]]) {
        BKIOSHostedSegmentedControl *seg = (BKIOSHostedSegmentedControl *)ctrl;
        seg.selectedSegmentTintColor = nil;
        seg.tintColor = nil;
        if (_recycledSegmented.count < 16) [_recycledSegmented addObject:seg];
    } else if (entry.kind == BK_NCTL_KIND_STEPPER && [ctrl isKindOfClass:[BKIOSHostedStepper class]]) {
        BKIOSHostedStepper *st = (BKIOSHostedStepper *)ctrl;
        st.tintColor = nil;
        if (_recycledSteppers.count < 16) [_recycledSteppers addObject:st];
    } else if (entry.kind == BK_NCTL_KIND_MENU_BUTTON && [ctrl isKindOfClass:[BKIOSHostedMenuButton class]]) {
        BKIOSHostedMenuButton *mb = (BKIOSHostedMenuButton *)ctrl;
        mb.menu = nil;
        mb.tintColor = nil;
        if (_recycledMenuButtons.count < 16) [_recycledMenuButtons addObject:mb];
    }
}

static UIDatePickerMode bk_date_picker_mode(double v) {
    int mode = (int)llround(v);
    return mode == 1 ? UIDatePickerModeDate : mode == 2 ? UIDatePickerModeTime : UIDatePickerModeDateAndTime;
}

- (void)syncNativeControls:(const BkNativeControl *)controls count:(size_t)controlCount
                 occluders:(const BkTextOccluder *)occluders occluderCount:(size_t)occCount
                   strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    if (!_controlHost) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    CGFloat scale = self.traitCollection.displayScale;
    if (scale < 1.0) scale = 2.0;
    BOOL axChanged = NO;
    BkWindowSlot *winSlot = bk_slot_get(self.bkHandle);
    UIColor *winTint = winSlot ? winSlot->tint : nil;
    uint32_t winTintKey = 0u;
    if (winTint) {
        CGFloat wr = 0.0, wg = 0.0, wb = 0.0, wa = 0.0;
        if ([winTint getRed:&wr green:&wg blue:&wb alpha:&wa]) {
            winTintKey = (uint32_t)llround(wr * 255.0) | ((uint32_t)llround(wg * 255.0) << 8) |
                         ((uint32_t)llround(wb * 255.0) << 16) | ((uint32_t)llround(wa * 255.0) << 24);
        }
    }
    NSMutableSet<NSNumber *> *seen = [NSMutableSet setWithCapacity:controlCount];

    for (size_t i = 0; i < controlCount; i++) {
        const BkNativeControl *c = &controls[i];
        BOOL supportedIOSKind = (c->kind >= BK_NCTL_KIND_SWITCH && c->kind <= BK_NCTL_KIND_BUTTON) ||
                                c->kind == BK_NCTL_KIND_DATE_PICKER ||
                                c->kind == BK_NCTL_KIND_COLOR_WELL ||
                                c->kind == BK_NCTL_KIND_SPINNER;
        if (!supportedIOSKind) continue;
        NSNumber *key = @(c->control_id);
        [seen addObject:key];

        BOOL wantDisabled = (c->flags & BK_NCTL_DISABLED) != 0u;
        BOOL isLight = (c->flags & BK_NCTL_LIGHT_MODE) != 0u;
        BOOL flagOccluded = (c->flags & BK_NCTL_OCCLUDED) != 0u;
        BOOL hasTint = (c->flags & BK_NCTL_HAS_TINT) != 0u;
        BOOL forceVal = (c->flags & BK_NCTL_FORCE_VALUE) != 0u;
        BOOL synthClick = (c->flags & BK_NCTL_SYNTH_CLICK) != 0u;
        BOOL continuous = (c->flags & BK_NCTL_CONTINUOUS) != 0u;
        BOOL wraps = (c->flags & BK_NCTL_WRAP) != 0u;

        NSString *lblText = bk_slice_nsstring(strings, stringsLen, c->label_off, c->label_len);

        BKIOSHostedControlEntry *entry = _hostedControls[key];
        if (entry && entry.kind != c->kind) {
            [self recycleHostedControlEntry:entry];
            [_hostedControls removeObjectForKey:key];
            entry = nil;
            axChanged = YES;
        }
        BOOL isNew = NO;
        if (!entry) {
            UIControl<BKIOSHostedControlProtocol> *ctrl = [self dequeueHostedControlOfKind:c->kind];
            if (!ctrl) continue;
            isNew = YES;
            ctrl.bkControlId = c->control_id;
            entry = [[BKIOSHostedControlEntry alloc] init];
            entry.controlId = c->control_id;
            entry.kind = c->kind;
            entry.controlView = ctrl;
            entry.wrapper = [[BKIOSHostedTextWrapper alloc] initWithFrame:CGRectZero];
            entry.wrapper.bkPassThroughEmpty = YES;
            [entry.wrapper addSubview:ctrl];
            [_controlHost addSubview:entry.wrapper];
            _hostedControls[key] = entry;
            axChanged = YES;
        }

        entry.synthClick = synthClick;
        entry.eventDriven = (c->flags & BK_NCTL_EVENT_DRIVEN) != 0;
        BOOL delivered = entry.queuedChange && !entry.isTracking && !(c->flags & BK_NCTL_DEFER_VALUE) &&
            !bk_ring_has_unread_control(winSlot, self.bkSurfaceId, c);
        if (delivered) entry.queuedChange = entry.dirtyChanged = NO;
        entry.zIndex = c->z_index;
        entry.rawRect = CGRectMake(c->x, c->y, fmaxf(0.0f, c->w), fmaxf(0.0f, c->h));

        // Update segmented / menu-button items BEFORE geometry/value so option count is always valid
        BOOL menuItemsChanged = NO;
        if (c->kind == BK_NCTL_KIND_SEGMENTED && [entry.controlView isKindOfClass:[BKIOSHostedSegmentedControl class]]) {
            uint64_t ih = 14695981039346656037ULL ^ (uint64_t)c->items_len;
            if (c->items_len > 0 && (size_t)c->items_off + c->items_len <= stringsLen) {
                ih = bk_hash_bytes_acc(ih, strings + c->items_off, c->items_len);
            }
            if (isNew || ih != entry.lastItemsHash) {
                entry.lastItemsHash = ih;
                BKIOSHostedSegmentedControl *seg = (BKIOSHostedSegmentedControl *)entry.controlView;
                NSString *joined = bk_slice_nsstring(strings, stringsLen, c->items_off, c->items_len);
                NSArray<NSString *> *parts = (joined.length > 0) ? [joined componentsSeparatedByString:@"\t"] : @[];
                [seg removeAllSegments];
                for (NSUInteger si = 0; si < parts.count; si++) {
                    [seg insertSegmentWithTitle:parts[si] atIndex:si animated:NO];
                }
                NSInteger selected = (NSInteger)llround(entry.liveValue);
                if (entry.queuedChange && selected >= 0 && (NSUInteger)selected < parts.count) {
                    seg.selectedSegmentIndex = selected;
                }
            }
        } else if (c->kind == BK_NCTL_KIND_MENU_BUTTON && [entry.controlView isKindOfClass:[BKIOSHostedMenuButton class]]) {
            uint64_t ih = 14695981039346656037ULL ^ (uint64_t)c->items_len;
            if (c->items_len > 0 && (size_t)c->items_off + c->items_len <= stringsLen) {
                ih = bk_hash_bytes_acc(ih, strings + c->items_off, c->items_len);
            }
            if (isNew || ih != entry.lastItemsHash) {
                entry.lastItemsHash = ih;
                NSString *joined = bk_slice_nsstring(strings, stringsLen, c->items_off, c->items_len);
                entry.menuOptions = (joined.length > 0) ? [joined componentsSeparatedByString:@"\t"] : @[];
                menuItemsChanged = YES;
            }
        } else if (c->kind == BK_NCTL_KIND_DATE_PICKER && (c->flags & (BK_NCTL_FIT_LEADING | BK_NCTL_FIT_TRAILING)) != 0u) {
            // The size it asks for depends on what it shows
            BKIOSHostedDatePicker *dp = (BKIOSHostedDatePicker *)entry.controlView;
            UIDatePickerMode m = bk_date_picker_mode(c->step_val);
            if (dp.datePickerMode != m) dp.datePickerMode = m;
            if ((isNew || (!entry.isTracking && !entry.dirtyChanged)) &&
                fabs(dp.date.timeIntervalSince1970 - c->value) > (entry.eventDriven ? 0.0 : 0.5)) {
                [dp setDate:[NSDate dateWithTimeIntervalSince1970:c->value] animated:NO];
            }
        }

        // Compute actual UIControl frame (using intrinsic size for UISwitch & UIStepper)
        UIControl<BKIOSHostedControlProtocol> *ctrl = entry.controlView;
        CGRect ctrlRect = entry.rawRect;
        if (c->kind == BK_NCTL_KIND_SWITCH) {
            CGSize intr = [ctrl sizeThatFits:CGSizeZero];
            if (intr.width < 10.0) intr = CGSizeMake(63.0, 28.0);
            ctrlRect = CGRectMake(
                (CGFloat)c->x + ((CGFloat)c->w - intr.width) * 0.5,
                (CGFloat)c->y + ((CGFloat)c->h - intr.height) * 0.5,
                intr.width, intr.height
            );
        } else if (c->kind == BK_NCTL_KIND_STEPPER) {
            CGSize intr = [ctrl sizeThatFits:CGSizeZero];
            if (intr.width < 10.0) intr = CGSizeMake(94.0, 32.0);
            ctrlRect = CGRectMake(
                (CGFloat)c->x + ((CGFloat)c->w - intr.width) * 0.5,
                (CGFloat)c->y + ((CGFloat)c->h - intr.height) * 0.5,
                intr.width, intr.height
            );
        } else if (c->kind == BK_NCTL_KIND_SLIDER) {
            CGFloat sh = fmax(28.0, (CGFloat)c->h);
            CGFloat sy = (CGFloat)c->y + ((CGFloat)c->h - sh) * 0.5;
            ctrlRect = CGRectMake((CGFloat)c->x, sy, fmax(1.0, (CGFloat)c->w), sh);
        } else if (c->kind == BK_NCTL_KIND_SPINNER) {
            // As big as the app asked for: it is not held to a finger's size.
        } else if (c->kind != BK_NCTL_KIND_MENU_BUTTON && (c->flags & (BK_NCTL_FIT_LEADING | BK_NCTL_FIT_TRAILING)) != 0u) {
            CGSize intr = [ctrl sizeThatFits:CGSizeZero];
            CGFloat fw = intr.width > 10.0 ? fmin(intr.width, (CGFloat)c->w) : (CGFloat)c->w;
            CGFloat fh = intr.height > 10.0 ? fmin(intr.height, (CGFloat)c->h) : (CGFloat)c->h;
            CGFloat fx = (c->flags & BK_NCTL_FIT_LEADING) != 0u ? (CGFloat)c->x : (CGFloat)c->x + (CGFloat)c->w - fw;
            ctrlRect = CGRectMake(fx, (CGFloat)c->y + ((CGFloat)c->h - fh) * 0.5, fw, fh);
        } else {
            ctrlRect = CGRectMake((CGFloat)c->x, (CGFloat)c->y, fmax(1.0, (CGFloat)c->w), fmax(24.0, (CGFloat)c->h));
        }

        CGRect clipRect = (c->clip_w > 0.0f && c->clip_h > 0.0f)
            ? CGRectMake(c->clip_x, c->clip_y, c->clip_w, c->clip_h)
            : [self liveBounds];
        CGRect visRect = CGRectIntersection(clipRect, [self liveBounds]);
        BOOL isOccluded = flagOccluded || CGRectIsNull(visRect) || visRect.size.width <= 0.5 || visRect.size.height <= 0.5;

        if (entry.occluded != isOccluded) axChanged = YES;
        entry.occluded = isOccluded;

        if (isOccluded) {
            entry.visibleRectInCanvas = CGRectZero;
            entry.wrapper.hidden = YES;
            entry.wrapper.userInteractionEnabled = NO;
            entry.wrapper.accessibilityElementsHidden = YES;
            [entry.wrapper applyOccluders:NULL count:0 origin:CGPointZero scale:scale];
        } else {
            CGFloat vx = round(visRect.origin.x * scale) / scale;
            CGFloat vy = round(visRect.origin.y * scale) / scale;
            CGFloat vw = round((visRect.origin.x + visRect.size.width) * scale) / scale - vx;
            CGFloat vh = round((visRect.origin.y + visRect.size.height) * scale) / scale - vy;
            CGRect snappedVis = CGRectMake(vx, vy, fmax(0.0, vw), fmax(0.0, vh));
            CGFloat fx = round(ctrlRect.origin.x * scale) / scale;
            CGFloat fy = round(ctrlRect.origin.y * scale) / scale;
            CGRect localCtrl = CGRectMake(fx - vx, fy - vy, ctrlRect.size.width, ctrlRect.size.height);

            CGRect effVis = CGRectIntersection(ctrlRect, snappedVis);
            entry.visibleRectInCanvas = CGRectIsNull(effVis) ? CGRectZero : effVis;
            entry.wrapper.hidden = NO;
            entry.wrapper.userInteractionEnabled = !wantDisabled;
            entry.wrapper.accessibilityElementsHidden = NO;
            BKIOSHostedScrollView *hostSV = [self containingHostedScrollForRect:(CGRectIsEmpty(entry.visibleRectInCanvas) ? snappedVis : entry.visibleRectInCanvas) zIndex:c->z_index];
            UIView *targetParent = hostSV ? (UIView *)hostSV : (UIView *)_controlHost;
            bk_mount_wrapper_in_container(entry.wrapper, targetParent, hostSV);
            CGRect targetFrame = hostSV ? [self convertRect:snappedVis toHostedScroll:hostSV] : snappedVis;
            if (!CGRectEqualToRect(entry.wrapper.frame, targetFrame)) {
                entry.wrapper.frame = targetFrame;
            }
            if (!CGRectEqualToRect(ctrl.frame, localCtrl)) {
                ctrl.frame = localCtrl;
            }
            const BkTextOccluder *cOccs = (occluders && c->occ_count > 0 && (size_t)c->occ_off + c->occ_count <= occCount)
                ? (occluders + c->occ_off) : NULL;
            [entry.wrapper applyOccluders:cOccs count:cOccs ? c->occ_count : 0u origin:snappedVis.origin scale:scale];
        }

        ctrl.bkZ = c->z_index;
        ctrl.bkVisibleRectInCanvas = entry.visibleRectInCanvas;
        ctrl.bkOccluded = isOccluded;

        // Style & range sync (hashed so scrolling frames do zero UIColor/trait allocations)
        NSString *itemsText = c->kind == BK_NCTL_KIND_BUTTON ? bk_slice_nsstring(strings, stringsLen, c->items_off, c->items_len) : nil;
        uint64_t sh = 14695981039346656037ULL;
        uint64_t svals[9] = {
            c->flags & ~(BK_NCTL_FORCE_VALUE | BK_NCTL_OCCLUDED | BK_NCTL_SYNTH_CLICK),
            c->kind,
            (uint32_t)llroundf(c->tint_r * 255.0f) | ((uint32_t)llroundf(c->tint_g * 255.0f) << 8) |
                ((uint32_t)llroundf(c->tint_b * 255.0f) << 16) | ((uint32_t)llroundf(c->tint_a * 255.0f) << 24),
            bk_control_range_bits(c->min_val),
            bk_control_range_bits(c->max_val),
            bk_control_range_bits(c->step_val),
            (uint32_t)lblText.hash ^ (uint32_t)itemsText.hash,
            isLight ? 1u : 0u,
            (c->kind == BK_NCTL_KIND_SWITCH && !hasTint) ? winTintKey : 0u
        };
        for (int k = 0; k < 9; k++) { sh = (sh ^ svals[k]) * 1099511628211ULL; }

        BOOL styleUpdated = (isNew || sh != entry.lastStyleHash);
        UIColor *menuTintCol = hasTint ? [UIColor colorWithRed:c->tint_r green:c->tint_g blue:c->tint_b alpha:c->tint_a] : nil;
        if (styleUpdated) {
            entry.lastStyleHash = sh;
            UIUserInterfaceStyle uiStyle = isLight ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
            UIColor *tintCol = menuTintCol;
            ctrl.overrideUserInterfaceStyle = uiStyle;
            ctrl.enabled = !wantDisabled;
            ctrl.accessibilityLabel = (lblText.length > 0) ? lblText : nil;

            if (c->kind == BK_NCTL_KIND_SWITCH) {
                BKIOSHostedSwitch *sw = (BKIOSHostedSwitch *)ctrl;
                sw.onTintColor = tintCol ?: winTint;
            } else if (c->kind == BK_NCTL_KIND_SLIDER) {
                BKIOSHostedSlider *sl = (BKIOSHostedSlider *)ctrl;
                float minV = (float)c->min_val;
                float maxV = (c->max_val > c->min_val + 1e-6) ? (float)c->max_val : (minV + 1.0f);
                sl.minimumValue = minV;
                sl.maximumValue = maxV;
                sl.continuous = continuous;
                sl.minimumTrackTintColor = tintCol;
                sl.tintColor = tintCol;
            } else if (c->kind == BK_NCTL_KIND_SEGMENTED) {
                BKIOSHostedSegmentedControl *seg = (BKIOSHostedSegmentedControl *)ctrl;
                seg.tintColor = tintCol;
            } else if (c->kind == BK_NCTL_KIND_STEPPER) {
                BKIOSHostedStepper *st = (BKIOSHostedStepper *)ctrl;
                double minV = c->min_val;
                double maxV = (c->max_val >= minV) ? c->max_val : minV;
                st.minimumValue = minV;
                st.maximumValue = maxV;
                st.stepValue = (isfinite(c->step_val) && c->step_val > 0.0) ? c->step_val : 1.0;
                st.continuous = continuous;
                st.wraps = wraps;
                st.tintColor = tintCol;
            } else if (c->kind == BK_NCTL_KIND_MENU_BUTTON) {
                BKIOSHostedMenuButton *mb = (BKIOSHostedMenuButton *)ctrl;
                mb.contentHorizontalAlignment = (c->flags & BK_NCTL_FIT_LEADING) != 0u
                    ? UIControlContentHorizontalAlignmentLeading : UIControlContentHorizontalAlignmentTrailing;
                NSInteger curSel = entry.dirtyChanged ? (NSInteger)llround(entry.liveValue) : (NSInteger)llround(c->value);
                [self configureHostedMenuButton:mb entry:entry options:entry.menuOptions selectedIdx:curSel tintCol:tintCol];
            } else if (c->kind == BK_NCTL_KIND_BUTTON) {
                NSArray<NSString *> *parts = [itemsText componentsSeparatedByString:@"\t"];
                if (parts.count > 2) {
                    BKIOSHostedButton *rb = (BKIOSHostedButton *)ctrl;
                    UIButtonConfiguration *rcfg = bk_row_button_configuration(parts[0], parts[1], (c->flags & BK_NCTL_STYLE_PROMINENT) != 0u, parts.count > 3,
                        (c->flags & BK_NCTL_STYLE_DESTRUCTIVE) != 0u ? UIColor.systemRedColor : [UIColor colorWithRed:c->tint_r green:c->tint_g blue:c->tint_b alpha:c->tint_a]);
                    if (parts.count > 3 && [parts[3] isEqualToString:@"large"]) {
                        // In a page's header: as high as its row makes it, and a circle without a title
                        rcfg.buttonSize = UIButtonConfigurationSizeLarge;
                        UIFont *semibold = [UIFontMetrics.defaultMetrics scaledFontForFont:[UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold]];
                        rcfg.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithFont:semibold scale:UIImageSymbolScaleMedium];
                        rcfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *in) {
                            NSMutableDictionary<NSAttributedStringKey, id> *out = [in mutableCopy];
                            // Made anew each time, as the text size can change while the button is there
                            out[NSFontAttributeName] = [UIFontMetrics.defaultMetrics scaledFontForFont:[UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold]];
                            return out;
                        };
                        if (!rcfg.title) rcfg.contentInsets = NSDirectionalEdgeInsetsZero;
                    }
                    rb.configuration = rcfg;
                    rb.toolTip = parts[2].length > 0 ? parts[2] : nil;
                } else {
                UIButtonConfiguration *bcfg = (c->flags & BK_NCTL_STYLE_PROMINENT) != 0u
                    ? [UIButtonConfiguration filledButtonConfiguration] : [UIButtonConfiguration grayButtonConfiguration];
                bcfg.buttonSize = UIButtonConfigurationSizeLarge;
                bcfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
                bcfg.title = parts.firstObject;
                bcfg.image = (parts.count > 1 && parts[1].length > 0) ? [UIImage systemImageNamed:parts[1]] : nil;
                bcfg.imagePadding = 8.0;
                bcfg.baseBackgroundColor = tintCol;
                if ((c->flags & BK_NCTL_STYLE_PROMINENT) != 0u && c->tint_a > 0.01f) {
                    // The page has made the app's tint as dark as white ink needs
                    bcfg.baseBackgroundColor = [UIColor colorWithRed:c->tint_r green:c->tint_g blue:c->tint_b alpha:c->tint_a];
                    if (!wantDisabled) bcfg.baseForegroundColor = bk_ink_on(bcfg.baseBackgroundColor);
                }
                ((BKIOSHostedButton *)ctrl).configuration = bcfg;
                }
            } else if (c->kind == BK_NCTL_KIND_DATE_PICKER) {
                BKIOSHostedDatePicker *dp = (BKIOSHostedDatePicker *)ctrl;
                UIDatePickerMode m = bk_date_picker_mode(c->step_val);
                if (dp.datePickerMode != m) dp.datePickerMode = m;
                UIDatePickerStyle ps = ((c->flags & BK_NCTL_STYLE_SUBTLE) != 0u) ? UIDatePickerStyleInline
                                     : ((c->flags & BK_NCTL_STYLE_CAPSULE) != 0u) ? UIDatePickerStyleWheels
                                     : UIDatePickerStyleCompact;
                if (dp.preferredDatePickerStyle != ps) dp.preferredDatePickerStyle = ps;
                dp.minimumDate = (c->min_val > 1.0) ? [NSDate dateWithTimeIntervalSince1970:c->min_val] : nil;
                dp.maximumDate = (c->max_val > 1.0) ? [NSDate dateWithTimeIntervalSince1970:c->max_val] : nil;
                dp.tintColor = tintCol;
            } else if (c->kind == BK_NCTL_KIND_COLOR_WELL) {
                BKIOSHostedColorWell *cw = (BKIOSHostedColorWell *)ctrl;
                cw.supportsAlpha = continuous;
                if (lblText.length > 0) cw.title = lblText;
            }
        }

        if (c->kind == BK_NCTL_KIND_MENU_BUTTON || c->kind == BK_NCTL_KIND_BUTTON) {
            // Its row was measured for the text size of this moment
            CGFloat pt = [UIFont preferredFontForTextStyle:UIFontTextStyleBody].pointSize;
            if (entry.menuFontPt != pt) {
                entry.menuFontPt = pt;
                [(UIButton *)ctrl setNeedsUpdateConfiguration];
            }
        }

        // Value sync: never fight active user tracking or unpolled user changes!
        BOOL appChanged = isNew || delivered || (forceVal && !entry.queuedChange) ||
            (!entry.isTracking && !entry.dirtyChanged &&
             fabs(c->value - entry.lastAppValue) > (entry.eventDriven ? 0.0 : 0.0005));
        if (appChanged || (c->kind == BK_NCTL_KIND_MENU_BUTTON && menuItemsChanged && !styleUpdated)) {
            BOOL anim = !isNew && !delivered && !entry.dirtyChanged && !bk_reduce_motion_enabled();
            if (c->kind == BK_NCTL_KIND_SWITCH) {
                BKIOSHostedSwitch *sw = (BKIOSHostedSwitch *)ctrl;
                BOOL wantOn = (c->value > 0.5);
                if (isNew || sw.isOn != wantOn) {
                    if (anim) {
                        entry.lastAppValue = c->value; // bk_after_frame may run immediately
                        bk_after_frame(^{
                            if (self->_hostedControls[key] == entry &&
                                !entry.dirtyChanged && (entry.lastAppValue > 0.5) == wantOn && sw.isOn != wantOn) {
                                [sw setOn:wantOn animated:YES];
                            }
                        });
                    } else {
                        [sw setOn:wantOn animated:NO];
                    }
                }
            } else if (c->kind == BK_NCTL_KIND_SLIDER) {
                BKIOSHostedSlider *sl = (BKIOSHostedSlider *)ctrl;
                float v = (float)c->value;
                if (isNew || fabsf(sl.value - v) > (entry.eventDriven ? 0.0f : 0.0005f)) {
                    [sl setValue:v animated:NO];
                }
            } else if (c->kind == BK_NCTL_KIND_SEGMENTED) {
                BKIOSHostedSegmentedControl *seg = (BKIOSHostedSegmentedControl *)ctrl;
                NSInteger idx = (NSInteger)llround(c->value);
                if (idx >= 0 && (NSUInteger)idx < seg.numberOfSegments) {
                    if (seg.selectedSegmentIndex != idx) seg.selectedSegmentIndex = idx;
                } else if (seg.numberOfSegments > 0) {
                    seg.selectedSegmentIndex = UISegmentedControlNoSegment;
                }
            } else if (c->kind == BK_NCTL_KIND_STEPPER) {
                BKIOSHostedStepper *st = (BKIOSHostedStepper *)ctrl;
                if (isNew || fabs(st.value - c->value) > (entry.eventDriven ? 0.0 : 0.0005)) {
                    st.value = c->value;
                }
            } else if (c->kind == BK_NCTL_KIND_MENU_BUTTON) {
                BKIOSHostedMenuButton *mb = (BKIOSHostedMenuButton *)ctrl;
                NSInteger idx = entry.dirtyChanged ? (NSInteger)llround(entry.liveValue) : (NSInteger)llround(c->value);
                [self configureHostedMenuButton:mb entry:entry options:entry.menuOptions selectedIdx:idx tintCol:menuTintCol];
            } else if (c->kind == BK_NCTL_KIND_DATE_PICKER) {
                BKIOSHostedDatePicker *dp = (BKIOSHostedDatePicker *)ctrl;
                double curTs = dp.date ? dp.date.timeIntervalSince1970 : 0.0;
                if (isNew || fabs(curTs - c->value) > (entry.eventDriven ? 0.0 : 0.5)) {
                    [dp setDate:[NSDate dateWithTimeIntervalSince1970:c->value] animated:NO];
                }
            } else if (c->kind == BK_NCTL_KIND_COLOR_WELL) {
                BKIOSHostedColorWell *cw = (BKIOSHostedColorWell *)ctrl;
                uint32_t wantArgb = (uint32_t)llround(fmax(0.0, c->value));
                uint32_t curArgb = cw.selectedColor ? bk_pack_uicolor(cw.selectedColor, cw.traitCollection) : 0u;
                if (isNew || curArgb != wantArgb) {
                    cw.selectedColor = bk_unpack_uicolor(wantArgb);
                }
            }
            if (appChanged) {
                entry.liveValue = c->value;
                entry.lastAppValue = c->value;
                entry.dirtyChanged = NO;
            }
        } else if (!entry.isTracking && !entry.dirtyChanged) {
            entry.lastAppValue = c->value;
        }
    }

    // Z-order active hosted controls so modal/sheet controls always sit above page controls
    if (_hostedControls.count > 1) {
        NSArray<BKIOSHostedControlEntry *> *ordered = [_hostedControls.allValues sortedArrayUsingComparator:^NSComparisonResult(BKIOSHostedControlEntry *a, BKIOSHostedControlEntry *b) {
            if (a.zIndex < b.zIndex) return NSOrderedAscending;
            if (a.zIndex > b.zIndex) return NSOrderedDescending;
            return NSOrderedSame;
        }];
        for (BKIOSHostedControlEntry *e in ordered) {
            [_controlHost bringSubviewToFront:e.wrapper];
        }
    }

    // Recycle controls no longer emitted this frame (e.g. scrolled off-screen)
    if (bk_reconcile_dict(_hostedControls, seen, ^BOOL(id key, id value) {
        (void)key;
        [self recycleHostedControlEntry:(BKIOSHostedControlEntry *)value];
        return YES;
    })) axChanged = YES;

    if (axChanged) {
        _axDirty = YES;
        _axCache = nil;
    }

    [CATransaction commit];
}

- (uint32_t)pollNativeControl:(uint32_t)controlId outValue:(double *)outValue {
    BKIOSHostedControlEntry *entry = _hostedControls[@(controlId)];
    if (!entry) {
        if (outValue) *outValue = 0.0;
        return 0u;
    }
    uint32_t fl = BK_NCTL_POLL_ACTIVE;
    if (entry.dirtyChanged && !entry.queuedChange) {
        fl |= BK_NCTL_POLL_CHANGED;
        entry.dirtyChanged = NO;
        // The app hears of the change while it draws. What it drew above this control still shows the old value.
        [self requestDisplayLinkWake:YES];
    }
    if (entry.isTracking) fl |= BK_NCTL_POLL_TRACKING;
    if (outValue) *outValue = entry.liveValue;
    return fl;
}

/// Hardware key interception: Command shortcuts and Space/Return activation of a focused
/// Metal row only. Tab, Shift+Tab, arrows, Escape, Backspace/Delete flow to UIFocusSystem and
/// the responder chain so iPad keyboard navigation works.
- (BOOL)bkInterceptHardwareKeyCode:(UIKeyboardHIDUsage)keyCode modifiers:(UIKeyModifierFlags)mods {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return NO;
    BOOL hasCmd = (mods & UIKeyModifierCommand) != 0;
    BOOL hasShift = (mods & UIKeyModifierShift) != 0;
    if (!hasCmd) {
        if ((keyCode == UIKeyboardHIDUsageKeyboardSpacebar || keyCode == UIKeyboardHIDUsageKeyboardReturnOrEnter) &&
            _focusedNodeId != 0u) {
            BkEvent ev = {0};
            ev.kind = BK_EV_AX_PRESS;
            ev.a = _focusedNodeId;
            ev.d = _focusedSurfaceId ? _focusedSurfaceId : self.bkSurfaceId;
            bk_slot_push_event(slot, ev);
            [self requestDisplayLinkWake:YES];
            return YES;
        }
        return NO; // Tab / arrows / Escape / Delete go to UIFocusSystem & UIResponder
    }
    uint32_t cmd = BK_IME_CMD_NONE;
    if (keyCode == UIKeyboardHIDUsageKeyboardC) cmd = BK_IME_CMD_COPY;
    else if (keyCode == UIKeyboardHIDUsageKeyboardV) cmd = BK_IME_CMD_PASTE;
    else if (keyCode == UIKeyboardHIDUsageKeyboardX) cmd = BK_IME_CMD_CUT;
    else if (keyCode == UIKeyboardHIDUsageKeyboardA) cmd = BK_IME_CMD_SELECT_ALL;
    else if (keyCode == UIKeyboardHIDUsageKeyboardZ) cmd = hasShift ? BK_IME_CMD_REDO : BK_IME_CMD_UNDO;
    else if (keyCode == UIKeyboardHIDUsageKeyboardLeftArrow) cmd = BK_IME_CMD_LINE_START;
    else if (keyCode == UIKeyboardHIDUsageKeyboardRightArrow) cmd = BK_IME_CMD_LINE_END;
    else if (keyCode == UIKeyboardHIDUsageKeyboardUpArrow) cmd = BK_IME_CMD_DOC_START;
    else if (keyCode == UIKeyboardHIDUsageKeyboardDownArrow) cmd = BK_IME_CMD_DOC_END;
    if (cmd == BK_IME_CMD_NONE) return NO;
    BkEvent ev = {0};
    ev.kind = BK_EV_IME_COMMAND;
    ev.a = cmd;
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
    return YES;
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    // Let hosted native UITextField / UITextView handle all hardware keyboard typing/editing/shortcuts natively!
    if ([self hasFocusedHostedTextInput]) {
        [super pressesBegan:presses withEvent:event];
        return;
    }
    // Do not intercept hardware Return/Arrows/Escape while CJK IME marked text is active!
    if (_hiddenInput && _hiddenInput.markedTextRange != nil) {
        [super pressesBegan:presses withEvent:event];
        return;
    }
    UIKey *key = presses.anyObject.key;
    // UIKit dispatches the main menu commands. Keep only row activation
    // and the four caret movements on the raw HID path.
    if (key && (key.modifierFlags & UIKeyModifierCommand) &&
        (key.keyCode < UIKeyboardHIDUsageKeyboardRightArrow || key.keyCode > UIKeyboardHIDUsageKeyboardUpArrow)) {
        [super pressesBegan:presses withEvent:event];
        return;
    }
    if (key && [self bkInterceptHardwareKeyCode:key.keyCode modifiers:key.modifierFlags]) return;
    [super pressesBegan:presses withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    [super pressesEnded:presses withEvent:event];
}

- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    [super pressesCancelled:presses withEvent:event];
}
