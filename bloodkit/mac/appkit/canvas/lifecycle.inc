- (instancetype)initWithFrame:(NSRect)frame handle:(uint64_t)handle {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.bkHandle = handle;
    self.wantsLayer = YES;
    _glassPool = [NSMutableArray array];
    _glassTints = [NSMutableDictionary dictionary];
    _hostedScrolls = [NSMutableDictionary dictionary];
    _hostedControls = [NSMutableDictionary dictionary];
    _hostedTexts = [NSMutableDictionary dictionary];
    _popovers = [NSMutableDictionary dictionary];
    _markedText = @"";
    _markedRange = NSMakeRange(NSNotFound, 0);
    _dlPaused = YES;
    _lastTickTime = CACurrentMediaTime();

    NSDictionary *noActions = @{
        @"bounds": [NSNull null],
        @"position": [NSNull null],
        @"frame": [NSNull null],
        @"contentsScale": [NSNull null],
        @"sublayers": [NSNull null],
        @"opacity": [NSNull null],
        @"hidden": [NSNull null],
    };

    self.rootLayer = [CALayer layer];
    self.rootLayer.actions = noActions;
    self.layer = self.rootLayer;

    // Rune-style behind-metal NSGlassEffectView host at zPosition = 0
    self.materialHost = [[BKMaterialHostView alloc] initWithFrame:self.bounds];
    self.materialHost.wantsLayer = YES;
    self.materialHost.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.materialHost.layer.zPosition = 0.0;
    [self addSubview:self.materialHost];

    // Metal 3.1 CAMetalLayer at zPosition = 10
    self.metalLayer = [CAMetalLayer layer];
    self.metalLayer.actions = noActions;
    self.metalLayer.contentsGravity = kCAGravityTopLeft;
    self.metalLayer.frame = self.bounds;
    self.metalLayer.zPosition = 10.0;
    self.metalLayer.opaque = YES;
    [self.rootLayer addSublayer:self.metalLayer];

    // Hosted native NSScrollView overlay at zPosition = 20 (above Metal for crisp native NSScrollers)
    self.scrollHost = [[BKMacScrollHostView alloc] initWithFrame:self.bounds];
    self.scrollHost.wantsLayer = YES;
    self.scrollHost.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.scrollHost.layer.zPosition = 20.0;
    [self addSubview:self.scrollHost];

    // Hosted native AppKit controls at zPosition = 30 (NSSwitch, NSSlider, NSSegmentedControl, NSPopUpButton, NSButton Glass)
    self.controlHost = [[BKMacControlHostView alloc] initWithFrame:self.bounds];
    self.controlHost.wantsLayer = YES;
    self.controlHost.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.controlHost.layer.zPosition = 30.0;
    [self addSubview:self.controlHost];

    // Hosted native NSSearchField / NSTextField at zPosition = 35
    self.textHost = [[BKMacTextHostView alloc] initWithFrame:self.bounds];
    self.textHost.wantsLayer = YES;
    self.textHost.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.textHost.layer.zPosition = 35.0;
    [self addSubview:self.textHost];

    [self registerForDraggedTypes:@[NSPasteboardTypeFileURL, BKRowReorderPasteboardType]];
    [self setupDisplayLink];
    return self;
}

- (instancetype)initSubSurfaceWithFrame:(NSRect)frame master:(BKCanvasView *)master surfaceId:(uint32_t)surfaceId {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _isSubSurface = YES;
    _masterCanvas = master;
    self.bkHandle = master.bkHandle;
    self.bkSurfaceId = surfaceId;
    self.wantsLayer = YES;
    _glassPool = [NSMutableArray array];
    _glassTints = [NSMutableDictionary dictionary];
    _hostedScrolls = [NSMutableDictionary dictionary];
    _hostedControls = [NSMutableDictionary dictionary];
    _hostedTexts = [NSMutableDictionary dictionary];
    _popovers = [NSMutableDictionary dictionary];
    _markedText = @"";
    _markedRange = NSMakeRange(NSNotFound, 0);

    NSDictionary *noActions = @{
        @"bounds": [NSNull null], @"position": [NSNull null], @"frame": [NSNull null],
        @"contentsScale": [NSNull null], @"sublayers": [NSNull null], @"opacity": [NSNull null], @"hidden": [NSNull null],
    };
    self.rootLayer = [CALayer layer];
    self.rootLayer.actions = noActions;
    // A sheet's buttons stand below its page. The Metal layer waits outside of the page while it is covered (`letPeek:`).
    self.rootLayer.masksToBounds = YES;
    self.layer = self.rootLayer;

    self.metalLayer = [CAMetalLayer layer];
    self.metalLayer.actions = noActions;
    self.metalLayer.contentsGravity = kCAGravityTopLeft;
    self.metalLayer.frame = self.bounds;
    self.metalLayer.zPosition = 10.0;
    self.metalLayer.opaque = NO; // Transparent so NSPopover's macOS 27 Liquid Glass shines through!
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot && slot->metal) {
        bk_metal_configure_layer(slot->metal, self.metalLayer);
        self.metalLayer.opaque = NO;
    }
    [self.rootLayer addSublayer:self.metalLayer];

    self.scrollHost = [[BKMacScrollHostView alloc] initWithFrame:self.bounds];
    self.scrollHost.wantsLayer = YES;
    self.scrollHost.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.scrollHost.layer.zPosition = 20.0;
    [self addSubview:self.scrollHost];

    self.controlHost = [[BKMacControlHostView alloc] initWithFrame:self.bounds];
    self.controlHost.wantsLayer = YES;
    self.controlHost.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.controlHost.layer.zPosition = 30.0;
    [self addSubview:self.controlHost];

    self.textHost = [[BKMacTextHostView alloc] initWithFrame:self.bounds];
    self.textHost.wantsLayer = YES;
    self.textHost.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.textHost.layer.zPosition = 35.0;
    [self addSubview:self.textHost];
    [self registerForDraggedTypes:@[NSPasteboardTypeFileURL, BKRowReorderPasteboardType]];
    return self;
}

- (void)shutdown {
    [self flushSyncTransaction]; // a window closed before its frame was presented would hold up every other window's layers
    if (_isSubSurface) {
        BkWindowSlot *slot = bk_slot_get(self.bkHandle);
        if (slot) bk_metal_forget_layer(slot->metal, self.metalLayer);
    }
    if (_displayLink) {
        [_displayLink invalidate];
        _displayLink = nil;
    }
    _dlPaused = YES;
    _pacingHold = NO;
    _presentedInRefresh = NO;
    _releasingFromDeadline = NO;
    _presentedFromDeadline = NO;
    [self cancelPacingDeadline];
    _lastStepDraw = 0.0;
    if (_stepLayer) {
        _stepLayer.canvas = nil;
        [_stepLayer removeFromSuperlayer];
        _stepLayer = nil;
    }
    if (_hostedScrolls.count > 0) {
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        for (BKMacHostedScrollEntry *e in _hostedScrolls.allValues) {
            [nc removeObserver:self name:NSViewBoundsDidChangeNotification object:e.scrollView.contentView];
            [nc removeObserver:self name:NSScrollViewWillStartLiveScrollNotification object:e.scrollView];
            [nc removeObserver:self name:NSScrollViewDidEndLiveScrollNotification object:e.scrollView];
            [e.scrollView removeFromSuperview];
        }
        [_hostedScrolls removeAllObjects];
    }
    if (_hostedControls.count > 0) {
        for (BKMacHostedControlEntry *e in _hostedControls.allValues) {
            [e.clipView removeFromSuperview];
        }
        [_hostedControls removeAllObjects];
    }
    if (_hostedTexts.count > 0) {
        for (BKMacHostedTextEntry *e in _hostedTexts.allValues) {
            e.field.delegate = nil;
            e.textView.delegate = nil;
            [e.clipView removeFromSuperview];
        }
        [_hostedTexts removeAllObjects];
    }
    if (_popovers.count > 0) {
        for (BKMacPopoverEntry *pe in _popovers.allValues) {
            pe.popover.delegate = nil;
            [pe.popover close];
            [pe.subCanvas shutdown];
        }
        [_popovers removeAllObjects];
    }
    _waitingPanels = nil;
    [self endSheet];
    if (_sidebarMgr) {
        [_sidebarMgr shutdown];
        _sidebarMgr = nil;
    }
    if (_toolbarMgr) {
        [_toolbarMgr shutdown];
        _toolbarMgr = nil;
    }
    if (_splitMgr) {
        [_splitMgr shutdown];
        _splitMgr = nil;
    }
    if (_coverEscMonitor) {
        [NSEvent removeMonitor:_coverEscMonitor];
        _coverEscMonitor = nil;
    }
    if (_coverHeaderView) {
        [_coverHeaderView removeFromSuperview];
        _coverHeaderView = nil;
    }
    _coverOpen = NO;
    if (_accessoryBarView) {
        [_accessoryBarView removeFromSuperview];
        _accessoryBarView = nil;
    }
    _accessoryWantedVisible = NO;
    _tileHitAxStale = NO;
    _tileSettleGen++;
    [self cancelTileIdleTrim];
    [self quickLookLetGo];
    if (!_isSubSurface) bk_palette_close_with(self.bkHandle);
}

- (void)dealloc {
    [self shutdown];
    free(_axNodes);
    free(_axStrings);
}

// AppKit gives the keyboard to any view that is clicked and takes it. The page takes it only if the click hits a list.
- (BOOL)acceptsFirstResponder { return !_inSheet && (!_pageAsksForKeys || NSApp.currentEvent.type != NSEventTypeLeftMouseDown); }
// Tab stops at the page for its list, and for its buttons only if the system's keyboard navigation is on.
- (BOOL)canBecomeKeyView { return [super canBecomeKeyView] && (!_pageAsksForKeys || _keyScrollId != 0u || NSApp.fullKeyboardAccessEnabled); }
- (BOOL)becomeFirstResponder {
    [self pushKeysMoved:YES];
    return YES;
}
- (BOOL)resignFirstResponder {
    [self pushKeysMoved:NO];
    return YES;
}

- (void)pushKeysMoved:(BOOL)toPage {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || _isSubSurface) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_KEYS_MOVED;
    ev.a = toPage ? 1u : 0u;
    NSSelectionDirection dir = self.window.keyViewSelectionDirection;
    ev.b = dir == NSSelectingNext ? 1u : (dir == NSSelectingPrevious ? 2u : 0u);
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}

- (void)setPageKeyScrollId:(uint32_t)scrollId {
    _pageAsksForKeys = YES;
    _keyScrollId = scrollId;
}

// The view that has the keyboard: for a field that is being edited the field, not the editor it borrows from the window.
- (NSView *)viewWithKeys {
    NSResponder *r = self.window.firstResponder;
    if ([r isKindOfClass:[NSTextView class]] && ((NSTextView *)r).isFieldEditor) r = (NSResponder *)((NSTextView *)r).delegate;
    return [r isKindOfClass:[NSView class]] ? (NSView *)r : nil;
}

- (void)giveKeysTo:(NSView *)view {
    if (view && view != [self viewWithKeys] && view.window == self.window && (view == self || view.acceptsFirstResponder)) {
        [self.window makeFirstResponder:view];
    }
}

/// Gives a view the keyboard back. A field selects all of its text when it gets it, and the next key would replace it.
- (void)giveKeysBackTo:(NSView *)view selection:(NSRange)sel {
    [self giveKeysTo:view];
    NSText *editor = bk_editor_of(view);
    if (editor && NSMaxRange(sel) <= editor.string.length) editor.selectedRange = sel;
}

- (void)moveKeys:(uint32_t)to {
    NSWindow *win = self.window;
    if (!win) return;
    [self linkKeyViews];
    switch (to) {
        case BK_KEYS_TO_PAGE:  [self giveKeysTo:self]; break;
        case BK_KEYS_NEXT:     [win selectKeyViewFollowingView:self]; break;
        case BK_KEYS_PREVIOUS: [win selectKeyViewPrecedingView:self]; break;
        default: break;
    }
    [self revealControlWithKeys];
}

// Apple's windows open with the keyboard in the first view that takes it, which is the sidebar where there is one.
- (void)takeFirstKeys {
    if (_pageAsksForKeys && _sidebarMgr.active && !_splitMgr.sidebarCollapsed) [_sidebarMgr takeKeys];
    else [self.window makeFirstResponder:self];
}

// The window comes forward. An app's sidebar or field that has the keyboard keeps it.
- (void)keepKeysOnFocus {
    if (!_pageAsksForKeys || !self.window.firstResponder || self.window.firstResponder == self.window) {
        [self.window makeFirstResponder:self];
    }
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
- (NSView *)hitTest:(NSPoint)point {
    if (!_coverOpen && _splitMgr && _splitMgr.active) {
        NSPoint localPt = [self convertPoint:point fromView:self.superview];
        if ([_splitMgr isPointOnDivider:localPt]) {
            return nil;
        }
        if (_sidebarMgr && _sidebarMgr.active && [_sidebarMgr isPointInSidebarOutline:localPt]) {
            return nil;
        }
    }
    return [super hitTest:point];
}
- (BKMacHostedSplitManager *)splitManager { return _splitMgr; }
- (BKMacHostedSidebarManager *)sidebarManager { return _sidebarMgr; }
