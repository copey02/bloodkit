// ----------------------------------------------------------------------------
// Hosted Native macOS NSPopover (Liquid Glass + Arrow + Metal Sub-Surface)
// ----------------------------------------------------------------------------

/// What a popover points at, kept on its entry: nil until it was shown, NSNull once it was torn off.
static const char kPopoverAnchor = 0;

- (void)popoverDidClose:(NSNotification *)notification {
    NSPopover *pop = (NSPopover *)notification.object;
    // Torn off, it goes on as a window of its own with the same content, and closes once more when that does
    BOOL tornOff = [notification.userInfo[NSPopoverCloseReasonKey] isEqual:NSPopoverCloseReasonDetachToWindow];
    for (BKMacPopoverEntry *pe in _popovers.allValues) {
        if (pe.popover == pop) {
            if (tornOff) {
                objc_setAssociatedObject(pe, &kPopoverAnchor, NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                break;
            }
            pe.dismissed = YES;
            BkWindowSlot *slot = bk_slot_get(self.bkHandle);
            if (slot) {
                BkEvent wk = {0};
                wk.kind = BK_EV_WAKE;
                wk.a = pe.popoverId;
                wk.timestamp_s = CACurrentMediaTime();
                bk_slot_push_event(slot, wk);
            }
            [self requestDisplayLinkWake:YES];
            break;
        }
    }
}

/// Points the popover at `rect`, wherever that moved since the last frame. One that was made before the canvas had a window
/// is shown as soon as it has one. It is shown once only: while it closes it isn't shown either, and must not come back.
- (void)aimPopover:(BKMacPopoverEntry *)pe at:(NSRect)rect edge:(NSRectEdge)edge {
    id was = objc_getAssociatedObject(pe, &kPopoverAnchor);
    if (!self.window || was == NSNull.null || (was && !pe.popover.isShown)) return;
    NSArray *now = @[[NSValue valueWithRect:rect], @(edge)];
    if ([was isEqual:now]) return;
    objc_setAssociatedObject(pe, &kPopoverAnchor, now, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (was && [was[1] isEqual:now[1]]) pe.popover.positioningRect = rect;
    else [pe.popover showRelativeToRect:rect ofView:self preferredEdge:edge];
}

- (void)bindSurface:(uint32_t)surfaceId {
    _boundSurfaceId = surfaceId;
}

- (BKCanvasView *)activeSurfaceCanvas {
    if (_boundSurfaceId != 0u) {
        BKMacPopoverEntry *pe = _popovers[@(_boundSurfaceId)];
        if (pe && pe.subCanvas) return pe.subCanvas;
        if (_sheet.subCanvas.bkSurfaceId == _boundSurfaceId) return _sheet.subCanvas;
    }
    return self;
}

- (uint32_t)syncPopover:(uint32_t)popoverId open:(BOOL)open
             anchorRect:(CGRect)anchorRect contentSize:(CGSize)contentSize
          preferredEdge:(uint32_t)preferredEdge flags:(uint32_t)flags
                outInfo:(BkSurfaceInfo *)outInfo {
    if (outInfo) memset(outInfo, 0, sizeof(BkSurfaceInfo));
    NSNumber *key = @(popoverId);
    BKMacPopoverEntry *pe = _popovers[key];

    if (!open) {
        if (pe) {
            pe.popover.delegate = nil;
            BOOL tornOff = objc_getAssociatedObject(pe, &kPopoverAnchor) == NSNull.null;
            if (pe.popover.isShown || tornOff) [pe.popover close];
            [pe.subCanvas shutdown];
            [_popovers removeObjectForKey:key];
        }
        return 0u;
    }

    if (pe && pe.dismissed) {
        pe.popover.delegate = nil;
        [pe.subCanvas shutdown];
        [_popovers removeObjectForKey:key];
        if (outInfo) {
            outInfo->surface_id = popoverId;
            outInfo->flags = BK_SURFACE_DISMISSED;
        }
        return 0u;
    }

    CGFloat cw = fmax(40.0, contentSize.width);
    CGFloat ch = fmax(40.0, contentSize.height);
    if (!pe) {
        pe = [[BKMacPopoverEntry alloc] init];
        pe.popoverId = popoverId;
        pe.lastSize = CGSizeMake(cw, ch);

        BKCanvasView *sub = [[BKCanvasView alloc] initSubSurfaceWithFrame:NSMakeRect(0, 0, cw, ch) master:self surfaceId:popoverId];
        NSViewController *vc = [[NSViewController alloc] init];
        vc.view = sub;
        NSPopover *pop = [[NSPopover alloc] init];
        pop.contentViewController = vc;
        pop.contentSize = NSMakeSize(cw, ch);
        pop.behavior = ((flags & 2u) != 0u) ? NSPopoverBehaviorSemitransient : NSPopoverBehaviorTransient;
        pop.animates = YES;
        pop.delegate = self;

        pe.subCanvas = sub;
        pe.vc = vc;
        pe.popover = pop;
        _popovers[key] = pe;

        BOOL isLight = (flags & 1u) != 0u;
        pop.appearance = [NSAppearance appearanceNamed:(isLight ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua)];
    } else {
        if (fabs(pe.lastSize.width - cw) > 0.5 || fabs(pe.lastSize.height - ch) > 0.5) {
            pe.popover.contentSize = NSMakeSize(cw, ch);
            [pe.subCanvas setFrameSize:NSMakeSize(cw, ch)]; // where it lies is up to the popover, which has an arrow
            pe.lastSize = CGSizeMake(cw, ch);
        }
        BOOL isLight = (flags & 1u) != 0u;
        NSAppearance *app = [NSAppearance appearanceNamed:(isLight ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua)];
        if (pe.popover.appearance != app) pe.popover.appearance = app;
    }
    NSRectEdge edge = preferredEdge == 0u ? NSRectEdgeMinX : preferredEdge == 1u ? NSRectEdgeMinY : preferredEdge == 2u ? NSRectEdgeMaxX : NSRectEdgeMaxY;
    [self aimPopover:pe at:anchorRect edge:edge];

    [self fitSubSurface:pe.subCanvas size:CGSizeMake(cw, ch) outInfo:outInfo];
    return 1u;
}

- (void)fitSubSurface:(BKCanvasView *)sub size:(CGSize)size outInfo:(BkSurfaceInfo *)outInfo {
    NSWindow *on = sub.window ?: self.window; // a popover can lie on another display than its window
    CGFloat scale = (on && on.backingScaleFactor > 0.5) ? on.backingScaleFactor : 2.0;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot && slot->metal && sub.metalLayer) {
        [sub fitMetalLayer];
        sub.metalLayer.contentsScale = scale;
        CGSize ds = CGSizeMake(round(size.width * scale), round(size.height * scale));
        if (!CGSizeEqualToSize(sub.metalLayer.drawableSize, ds)) {
            sub.metalLayer.drawableSize = ds;
        }
    }

    if (outInfo) {
        outInfo->surface_id = sub.bkSurfaceId;
        outInfo->flags = BK_SURFACE_VISIBLE | BK_SURFACE_NEEDS_DRAW;
        outInfo->width_pt = (float)size.width;
        outInfo->height_pt = (float)size.height;
        outInfo->backing_scale = (float)scale;
    }
}

// ----------------------------------------------------------------------------
// Hosted Native macOS Sheet (beginSheet: + Metal Sub-Surface)
// ----------------------------------------------------------------------------

// The sizes SwiftUI gives a form sheet on macOS 27.
static const CGFloat kSheetW = 470.0, kSheetTop = 48.0, kSheetBottom = 65.0, kSheetMargin = 20.0;

/// An alert or a panel on a sheet that leaves goes with it, and answers "cancelled".
static void bk_cancel_sheets_on(NSWindow *window) {
    NSWindow *child = window.attachedSheet;
    if (!child) return;
    bk_cancel_sheets_on(child);
    if ([child isKindOfClass:[NSSavePanel class]]) [(NSSavePanel *)child cancel:nil];
    else [window endSheet:child returnCode:NSModalResponseCancel];
}

- (BKMacHostedSheet *)makeSheet:(uint32_t)sheetId height:(CGFloat)h {
    BKMacHostedSheet *s = [[BKMacHostedSheet alloc] init];
    s.sheetId = sheetId;
    BKMacSheetWindow *win = [[BKMacSheetWindow alloc] initWithContentRect:NSMakeRect(0, 0, kSheetW, h)
                                                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView
                                                  backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    // The sheet draws its title itself, and the window keeps one for VoiceOver. AppKit takes the title bar off as it attaches a
    // sheet; without one to begin with, no state can show the title twice or make the window higher than its form.
    win.titleVisibility = NSWindowTitleHidden;
    win.titlebarAppearsTransparent = YES;
    win.appearance = self.window.appearance;
    s.window = win;
    __weak BKMacHostedSheet *weakSheet = s;
    win.bkOnEscape = ^{ [weakSheet press:BK_SURFACE_DISMISS_ATTEMPT]; };
    NSView *root = win.contentView;

    NSTextField *title = [NSTextField labelWithString:@""];
    title.font = [NSFont boldSystemFontOfSize:13.0];
    // AppKit blends a title bar's text with the bar, which makes it lighter than a label in both looks
    title.textColor = [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *look) {
        BOOL dark = [[look bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
        return dark ? [NSColor colorWithWhite:1.0 alpha:0.91] : [NSColor colorWithWhite:0.0 alpha:0.725];
    }];
    title.lineBreakMode = NSLineBreakByTruncatingTail;
    title.frame = NSMakeRect(46.0, h - 33.0, kSheetW - 66.0, 16.0);
    title.autoresizingMask = NSViewMinYMargin;
    s.title = title;

    NSRect mid = NSMakeRect(0, kSheetBottom, kSheetW, h - kSheetTop - kSheetBottom);
    NSVisualEffectView *back = [[NSVisualEffectView alloc] initWithFrame:mid];
    back.material = NSVisualEffectMaterialContentBackground;
    back.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    back.autoresizingMask = NSViewHeightSizable;
    // Each sheet is a surface of its own, also when two windows show the same one.
    BKCanvasView *sub = [[BKCanvasView alloc] initSubSurfaceWithFrame:mid master:self surfaceId:(uint32_t)g_next_handle++];
    sub->_inSheet = YES;
    sub.autoresizingMask = NSViewHeightSizable;
    s.subCanvas = win.bkCanvas = sub;

    // The shadow the title bar throws on the form
    BKSheetShadowView *shadow = [[BKSheetShadowView alloc] initWithFrame:NSMakeRect(0, h - kSheetTop - 3.0, kSheetW, 3.0)];
    shadow.autoresizingMask = NSViewMinYMargin;
    // Not a separator box: it draws its line a point too high
    NSBox *bottomLine = [[NSBox alloc] initWithFrame:NSMakeRect(0, kSheetBottom - 1.0, kSheetW, 1.0)];
    bottomLine.boxType = NSBoxCustom;
    bottomLine.borderWidth = 0.0;
    bottomLine.fillColor = NSColor.separatorColor;

    s.cancel = [NSButton buttonWithTitle:@"Cancel" target:s action:@selector(onCancel:)];
    s.confirm = [NSButton buttonWithTitle:@"" target:s action:@selector(onConfirm:)];
    s.cancel.lineBreakMode = s.confirm.lineBreakMode = NSLineBreakByTruncatingTail;
    for (NSView *v in @[title, back, sub, shadow, bottomLine, s.cancel, s.confirm]) [root addSubview:v];
    return s;
}

- (uint32_t)syncSheet:(uint32_t)sheetId open:(BOOL)open formHeight:(CGFloat)formH title:(NSString *)title
              confirm:(NSString *)confirm flags:(uint32_t)flags outInfo:(BkSurfaceInfo *)outInfo {
    if (outInfo) memset(outInfo, 0, sizeof(BkSurfaceInfo));
    if (_sheet && (!open || _sheet.sheetId != sheetId)) [self endSheet];
    [self showWaitingPanels];
    if (!open || !self.window) return 0u;

    CGFloat most = self.window.contentLayoutRect.size.height - 2.0 * kSheetMargin; // below the title bar and the toolbar
    CGFloat h = fmax(kSheetTop + kSheetBottom + 44.0, fmin(most, kSheetTop + ceil(formH) + kSheetBottom));
    BKMacHostedSheet *s = _sheet;
    BOOL made = !s, resized = made || fabs(s.window.contentView.frame.size.height - h) > 0.5;
    if (made) s = _sheet = [self makeSheet:sheetId height:h];
    else if (resized) [s.window setContentSize:NSMakeSize(kSheetW, h)];

    if (![s.title.stringValue isEqualToString:title]) s.title.stringValue = s.window.title = title;
    s.queueActions = (flags & BK_SHEET_QUEUE_ACTIONS) != 0u;
    s.confirm.enabled = (flags & BK_SHEET_CONFIRM_ENABLED) != 0u;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    NSColor *tint = bk_effective_tint(slot);
    if (made || (s.cancel.bezelColor != tint && ![s.cancel.bezelColor isEqual:tint])) {
        s.cancel.bezelColor = tint;
        if (@available(macOS 26.0, *)) s.cancel.tintProminence = tint ? NSTintProminenceSecondary : NSTintProminenceAutomatic;
    }
    // Red says what the button does, whatever the app's own colour is. Only the button that confirms destroys something.
    BOOL destroys = (flags & BK_SHEET_DESTRUCTIVE) != 0u;
    NSColor *confirmTint = destroys ? NSColor.systemRedColor : tint;
    if (made || (s.confirm.bezelColor != confirmTint && ![s.confirm.bezelColor isEqual:confirmTint])) s.confirm.bezelColor = confirmTint;
    if (s.confirm.hasDestructiveAction != destroys) s.confirm.hasDestructiveAction = destroys;
    BOOL noCancel = (flags & BK_SHEET_HAS_CANCEL) == 0u;
    CGFloat width = NSWidth(s.window.contentView.bounds);
    if (made || s.buttonLayoutWidth != width || s.cancel.hidden != noCancel || ![s.confirm.title isEqualToString:confirm]) {
        s.buttonLayoutWidth = width;
        s.cancel.hidden = noCancel;
        s.confirm.title = confirm;
        s.confirm.hidden = confirm.length == 0;
        CGFloat margin = fmin(kSheetMargin, width / 4);
        CGFloat gap = s.cancel.hidden || s.confirm.hidden ? 0 : fmin(8.0, width / 4);
        CGFloat available = width - 2 * margin - gap;
        CGFloat cancelW = s.cancel.hidden ? 0 : fmax(66.0, s.cancel.intrinsicContentSize.width);
        CGFloat confirmW = s.confirm.hidden ? 0 : fmax(66.0, s.confirm.intrinsicContentSize.width);
        if (cancelW + confirmW > available) {
            // Keep the shorter title at its natural width, or share equally if neither fits in half.
            cancelW = fmin(cancelW, fmax(available / 2, available - confirmW));
            confirmW = available - cancelW;
        }
        CGFloat right = width - margin;
        if (!s.confirm.hidden) s.confirm.frame = NSMakeRect(right - confirmW, 20.0, confirmW, 24.0);
        if (!s.cancel.hidden) s.cancel.frame = NSMakeRect(right - confirmW - gap - cancelW, 20.0, cancelW, 24.0);
    }

    [self fitSubSurface:s.subCanvas size:s.subCanvas.frame.size outInfo:outInfo];
    if (outInfo) outInfo->flags |= s.pressed | (resized ? BK_SURFACE_SYNC_TX : 0u);
    s.pressed = 0u;
    // Nothing is drawn in a window that is covered, and its sheet doesn't wait for that. The form comes as soon as it shows.
    if (!s.begun && [self nobodySees]) [self presentedSurface:s.subCanvas];
    return 1u;
}

- (void)presentedSurface:(BKCanvasView *)sub {
    if (_sheet.subCanvas != sub) return;
    _sheet.drawn = YES;
    [self beginSheet];
}

/// Slides the sheet in once its form has been drawn, so it never shows an empty one, and once its window can be seen:
/// a minimised or hidden window calls this again when it comes back.
- (void)beginSheet {
    BKMacHostedSheet *s = _sheet;
    if (!s.drawn || s.begun || !self.window.visible) return;
    s.begun = YES;
    for (BKMacHostedEntry *e in [s.subCanvas hostedInOrder]) {
        if (s.window.initialFirstResponder) break;
        if (![e isKindOfClass:[BKMacHostedTextEntry class]]) continue;
        s.window.initialFirstResponder = e.keyView;
        break;
    }
    [self.window beginSheet:s.window completionHandler:^(NSModalResponse resp) {
        (void)resp;
        [s.subCanvas shutdown];
    }];
    // After beginSheet:, which takes the key away from a button that already has it.
    s.confirm.keyEquivalent = @"\r";
    [self showWaitingPanels];
}

- (void)endSheet {
    BKMacHostedSheet *s = _sheet;
    _sheet = nil;
    if (s.begun) {
        bk_cancel_sheets_on(s.window);
        [self.window endSheet:s.window];
    } else {
        [s.subCanvas shutdown];
    }
}

/// Shows an alert or a panel on the sheet when the window has one: AppKit would hold it back on the window. The message
/// that asks for it may also close the sheet, so then it waits for the next frame, which knows whether the sheet stays.
- (void)showPanel:(void (^)(NSWindow *parent))show {
    if (!_waitingPanels) _waitingPanels = [NSMutableArray array];
    [_waitingPanels addObject:show];
    if (_sheet) [self requestDisplayLinkWake:YES];
    else [self showWaitingPanels];
}

- (void)showWaitingPanels {
    if (_sheet && !_sheet.begun) return;
    NSArray<void (^)(NSWindow *)> *panels = _waitingPanels;
    _waitingPanels = nil;
    for (void (^show)(NSWindow *) in panels) show(_sheet.window ?: self.window);
}
