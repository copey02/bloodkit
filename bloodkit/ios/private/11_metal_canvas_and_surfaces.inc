
static NSDictionary<NSString *, id<CAAction>> *bk_ios_no_layer_actions(void) {
    static NSDictionary<NSString *, id<CAAction>> *d = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNull *n = [NSNull null];
        d = @{
            @"bounds": n,
            @"position": n,
            @"frame": n,
            @"contents": n,
            @"contentsScale": n,
            @"contentsGravity": n,
            @"drawableSize": n,
            @"sublayers": n,
            @"opacity": n,
            @"hidden": n,
            @"backgroundColor": n,
            @"opaque": n,
            @"zPosition": n,
        };
    });
    return d;
}

extern void bk_image_park_textures(BkMetalEngine *eng);
extern void bk_image_restore_textures(uint64_t handle, BkMetalEngine *eng);
extern void bk_image_http_set_throttled(BOOL throttled);
extern void bk_image_http_clear_caches_and_waiting(uint64_t handle);
static NSUInteger bk_foreground_canvases;

@implementation BKIOSCanvasView
- (UIEditingInteractionConfiguration)editingInteractionConfiguration {
    return UIEditingInteractionConfigurationDefault;
}


- (BOOL)canBecomeFirstResponder {
    return !_isSubSurface || _bkEditRegion.region_id != 0;
}
- (UIView *)inputView { return bk_no_keyboard(); }

- (NSUndoManager *)undoManager {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    return slot ? slot->undo_mgr : [super undoManager];
}

- (CAMetalLayer *)metalLayer {
    return _metalLayer;
}

- (void)installChildMetalLayerWithScale:(CGFloat)scale frame:(CGRect)frame engine:(BkMetalEngine *)eng {
    self.layer.masksToBounds = YES;
    CAMetalLayer *ml = [CAMetalLayer layer];
    ml.actions = bk_ios_no_layer_actions();
    ml.zPosition = 0.0;
    if (eng) {
        bk_metal_configure_layer(eng, ml);
    } else {
        ml.pixelFormat = MTLPixelFormatBGRA8Unorm;
        CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (srgb) {
            ml.colorspace = srgb;
            CGColorSpaceRelease(srgb);
        }
        ml.framebufferOnly = YES;
        ml.maximumDrawableCount = 2; // Dynamically latches 2 <-> 3 during active touch/120Hz motion (~12MB saved at rest!)
    }
    ml.opaque = YES;
    ml.contentsGravity = kCAGravityTopLeft;
    ml.masksToBounds = YES;
    ml.frame = self.bounds;
    ml.contentsScale = scale;
    if (frame.size.width >= 1.0 && frame.size.height >= 1.0) {
        ml.drawableSize = CGSizeMake(fmax(1.0, round(frame.size.width * scale)),
                                     fmax(1.0, round(frame.size.height * scale)));
    }
    _metalLayer = ml;
    [self.layer insertSublayer:ml atIndex:0];
}

/// Where the drawing goes: the size the page has on screen now, also while UIKit turns the window.
- (CGRect)liveBounds {
    CGRect b = self.bounds;
    UIEdgeInsets sa;
    CGSize now;
    if ([self liveSize:&now insets:&sa]) b.size = now;
    return b;
}

/// Where a scroll view shows its content now. While the window turns, UIKit moves the content with the bars. In a page that
/// is drawn before it is pushed, UIKit has not made room for the bars yet, and does so when the page arrives.
- (CGPoint)liveOffsetOf:(UIScrollView *)sv {
    if (_expectedTop > 0.5 && !self.window && sv.contentInsetAdjustmentBehavior != UIScrollViewContentInsetAdjustmentNever &&
        sv.adjustedContentInset.top < 0.5) {
        return CGPointMake(sv.contentOffset.x, sv.contentOffset.y - _expectedTop);
    }
    CALayer *pres = _liveResize ? sv.layer.presentationLayer : nil;
    return pres && pres.bounds.size.width > 0.5 ? pres.bounds.origin : sv.contentOffset;
}

- (CGRect)convertRect:(CGRect)rect toHostedScroll:(UIScrollView *)sv {
    CGRect r = [self convertRect:rect toView:sv];
    CGPoint live = [self liveOffsetOf:sv], model = sv.contentOffset;
    return CGRectOffset(r, live.x - model.x, live.y - model.y);
}

- (void)beginLiveResize {
    CGSize sz = self.bounds.size;
    if (!_isSubSurface) {
        _turning = YES;
        [_hostedBars setSplitTurning:YES];
    }
    if (_isSubSurface && self.window && !self.hidden && sz.width > 1.0 && sz.height > 1.0) {
        CGSize now; UIEdgeInsets sa;
        // Turned again half way: go on from where the page is now.
        if (![self liveSize:&now insets:&sa]) { now = sz; sa = self.safeAreaInsets; }
        _liveResizeFrom = now;
        _liveResizeFromInsets = sa;
        _liveResize = YES;
    }
    for (BKIOSCanvasView *sub in _subSurfaces.allValues) [sub beginLiveResize];
}

/// The screen is a frame ahead of the page while it grows, so what is behind it has the colour of the page.
- (void)showPageColorOf:(const BkUIInstance *)u frame:(const BkFrameHeader *)hdr {
    if (!_liveResize || !self.opaque) return;
    float s = fmaxf(1.0f, hdr->backing_scale);
    if (u->params0.z >= 0.5f || u->params0.x > 0.5f || u->rect.x > 1.0f || u->rect.y > 1.0f || u->fill_color.w * u->params0.w < 0.99f ||
        u->rect.z < hdr->width_pt * s - 1.5f || u->rect.w < hdr->height_pt * s - 1.5f) return;
    self.backgroundColor = [UIColor colorWithRed:u->fill_color.x green:u->fill_color.y blue:u->fill_color.z alpha:1.0];
    _hasCachedPageBg = NO;
}

- (void)endLiveResize {
    _turning = NO;
    [_hostedBars setSplitTurning:NO];
    if (_liveResize) {
        _liveResize = NO;
        _bkNeedsDraw = YES;
        [self updateSubSurfaceDrawableMetrics];
    }
    for (BKIOSCanvasView *sub in _subSurfaces.allValues) [sub endLiveResize];
}

/// The size and the insets half way through a change of size, the way UIKit moves its own cells: from where they stood to
/// where they will stand.
- (BOOL)liveSize:(CGSize *)outSize insets:(UIEdgeInsets *)outInsets {
    CALayer *pres = (_liveResize && self.window) ? self.layer.presentationLayer : nil;
    if (!pres) return NO;
    CGSize to = self.bounds.size, now = pres.bounds.size, from = _liveResizeFrom;
    if (now.width < 1.0 || now.height < 1.0) return NO;
    if (fabs(now.width - to.width) < 0.5 && fabs(now.height - to.height) < 0.5) return NO;
    CGFloat dw = to.width - from.width, dh = to.height - from.height;
    CGFloat p = fabs(dw) >= fabs(dh) ? (now.width - from.width) / dw : (now.height - from.height) / dh;
    p = fmin(1.0, fmax(0.0, p));
    UIEdgeInsets a = _liveResizeFromInsets, b = self.safeAreaInsets;
    *outSize = now;
    *outInsets = UIEdgeInsetsMake(a.top + (b.top - a.top) * p, a.left + (b.left - a.left) * p,
                                  a.bottom + (b.bottom - a.bottom) * p, a.right + (b.right - a.right) * p);
    return YES;
}

- (void)syncMetalLayerFrame {
    if (!_metalLayer) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGRect lf = [self liveBounds];
    if (!CGRectEqualToRect(_metalLayer.frame, lf)) {
        _metalLayer.frame = lf;
    }
    if (self.layer.sublayers.firstObject != _metalLayer) {
        [self.layer insertSublayer:_metalLayer atIndex:0];
    }
    [CATransaction commit];
}

- (instancetype)initWithFrame:(CGRect)frame handle:(uint64_t)handle {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _bkHandle = handle;
    _nextTouchId = 1;
    _nextSurfaceId = 1;
    _bkNeedsDraw = YES;
    _subSurfaces = [NSMutableDictionary dictionary];
    _hostedSheets = [NSMutableDictionary dictionary];
    _glassViews = [NSMutableDictionary dictionary];
    _hostedScrolls = [NSMutableDictionary dictionary];
    _swipeRowsById = [NSMutableDictionary dictionary];
    _pendingSwipeActions = [NSMutableDictionary dictionary];
    _hostedControls = [NSMutableDictionary dictionary];
    _recycledSwitches = [NSMutableArray array];
    _recycledSliders = [NSMutableArray array];
    _recycledSegmented = [NSMutableArray array];
    _recycledSteppers = [NSMutableArray array];
    _recycledMenuButtons = [NSMutableArray array];
    _hostedTextFields = [NSMutableDictionary dictionary];

    self.multipleTouchEnabled = YES;
    self.userInteractionEnabled = YES;
    self.opaque = YES;
    self.backgroundColor = [UIColor systemBackgroundColor];

    // Host CAMetalLayer as a child sublayer of a plain backing CALayer so resting surfaces can
    // hide Metal without hiding child UIKit subviews (matches macOS BKCanvasView).
    // Never reference main screen on a multi-display (Duo) device: use traits/backing slot.
    CGFloat initScale = self.traitCollection.displayScale;
    if (initScale < 1.0 && self.window.screen) initScale = self.window.screen.scale;
    if (initScale < 1.0) {
        BkWindowSlot *scaleSlot = bk_slot_get(self.bkHandle);
        if (scaleSlot && scaleSlot->backing_scale >= 1.0f) initScale = scaleSlot->backing_scale;
    }
    if (initScale < 1.0) initScale = 2.0;
    [self installChildMetalLayerWithScale:initScale frame:frame engine:NULL];

    // Keyboard tracking via the per-canvas layout guide: frame-independent across Duo Split View,
    // Stage Manager and floating/split keyboards (usesBottomSafeArea=NO -> 0 when dismissed).
    self.keyboardLayoutGuide.usesBottomSafeArea = NO;
    self.keyboardLayoutGuide.followsUndockedKeyboard = YES;
    if (@available(iOS 17.0, *)) {
        self.keyboardLayoutGuide.keyboardDismissPadding = 0.0;
    }

    // Hidden UITextField for legacy iOS software keyboard & IME (deferred while touches active)
    _hiddenInput = [[UITextField alloc] initWithFrame:CGRectMake(-1000, -1000, 1, 1)];
    _hiddenInput.autocorrectionType = UITextAutocorrectionTypeNo;
    _hiddenInput.spellCheckingType = UITextSpellCheckingTypeNo;
    _hiddenInput.isAccessibilityElement = NO;
    _hiddenInput.alpha = 0.01;
    _hiddenInput.delegate = self;
    [_hiddenInput addTarget:self action:@selector(onHiddenTextChanged:) forControlEvents:UIControlEventEditingChanged];
    [self addSubview:_hiddenInput];

    // Above-canvas pass-through container for hosted native UIScrollView regions (below _controlHost & _textFieldHost)
    _scrollHost = [[BKIOSPassThroughView alloc] initWithFrame:self.bounds];
    _scrollHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _scrollHost.backgroundColor = [UIColor clearColor];
    _scrollHost.clipsToBounds = YES;
    _scrollHost.accessibilityElementsHidden = NO;
    [self addSubview:_scrollHost];

    // Above-canvas pass-through container for hosted native UIControl views (UISwitch, UISlider, UISegmentedControl, UIStepper)
    _controlHost = [[BKIOSPassThroughView alloc] initWithFrame:self.bounds];
    _controlHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _controlHost.backgroundColor = [UIColor clearColor];
    _controlHost.clipsToBounds = YES;
    [self addSubview:_controlHost];

    // Above-canvas pass-through container for hosted native UITextField / UITextView controls
    _textFieldHost = [[BKIOSPassThroughView alloc] initWithFrame:self.bounds];
    _textFieldHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _textFieldHost.backgroundColor = [UIColor clearColor];
    _textFieldHost.clipsToBounds = YES;
    [self addSubview:_textFieldHost];

    // Top pass-through container for lifted UIContextMenuInteraction Metal previews
    _contextMenuHost = [[BKIOSPassThroughView alloc] initWithFrame:self.bounds];
    _contextMenuHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _contextMenuHost.backgroundColor = [UIColor clearColor];
    _contextMenuHost.clipsToBounds = YES;
    _contextMenuHost.accessibilityElementsHidden = YES;
    [self addSubview:_contextMenuHost];
    bk_install_drag(self);

    // Vertical scroll pass-through pan recognizer so flicking vertically across a hosted UITextField scrolls its parent list
    _textScrollPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onHostedTextScrollPan:)];
    _textScrollPan.cancelsTouchesInView = YES;
    _textScrollPan.delaysTouchesBegan = NO;
    _textScrollPan.delaysTouchesEnded = NO;
    _textScrollPan.delegate = self;
    [self addGestureRecognizer:_textScrollPan];
    [self addTextSelectPress];

    // Simultaneous Pinch recognizer (never cancels direct touches)
    UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(onPinch:)];
    pinch.cancelsTouchesInView = NO;
    pinch.delaysTouchesBegan = NO;
    pinch.delaysTouchesEnded = NO;
    pinch.delegate = self;
    [self addGestureRecognizer:pinch];

    // iPadOS pointer / Apple Pencil hover recognizer + magnetic pointer interaction + native long-press menu
    UIHoverGestureRecognizer *hover = [[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(onHover:)];
    [self addGestureRecognizer:hover];
    _pointerInteraction = [[UIPointerInteraction alloc] initWithDelegate:self];
    [self addInteraction:_pointerInteraction];
    [self addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:self]];

    // Register iOS 17+ trait observation (Display Scale, Size Classes). The view controller watches
    // light and dark: this view overrides its own style to match the page, so it stops hearing about them.
    __weak typeof(self) weakSelf = self;
    [self registerForTraitChanges:@[
        UITraitDisplayScale.class,
        UITraitHorizontalSizeClass.class,
        UITraitVerticalSizeClass.class,
    ] withHandler:^(__kindof id<UITraitEnvironment> traitEnvironment, UITraitCollection *previousCollection) {
        (void)traitEnvironment;
        BKIOSCanvasView *s = weakSelf;
        if (!s) return;
        BkWindowSlot *slot = bk_slot_get(s.bkHandle);
        if (!slot) return;
        if (s.traitCollection.displayScale != previousCollection.displayScale) {
            [s updateDrawableMetrics];
            BkEvent dev = {0};
            dev.kind = BK_EV_DPI_CHANGED;
            dev.x = slot->width_pt;
            dev.y = slot->height_pt;
            dev.dx = slot->backing_scale;
            bk_slot_push_event(slot, dev);
        }
        [s checkLayoutRegionsChanged:NO];
        [s bkSystemAppearanceChanged];
    }];

    // iOS 27.1+ iPhone Duo / Split View verticalBarEdge trait observation
    if (@available(iOS 27.1, *)) {
        NSArray<UITrait> *vbTraits = [UITraitCollection systemTraitsAffectingVerticalBarEdge];
        if (vbTraits.count > 0) {
            [self registerForTraitChanges:vbTraits withHandler:^(__kindof id<UITraitEnvironment> te, UITraitCollection *prev) {
                (void)te; (void)prev;
                BKIOSCanvasView *s = weakSelf;
                if (!s) return;
                [s checkLayoutRegionsChanged:YES];
            }];
        }
    }

    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withAction:@selector(textSizeChanged)];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(onAppDidBecomeActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [nc addObserver:self selector:@selector(onAppWillResignActive:) name:UIApplicationWillResignActiveNotification object:nil];
    [nc addObserver:self selector:@selector(onAppDidEnterBackground:) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [nc addObserver:self selector:@selector(onAppWillEnterForeground:) name:UIApplicationWillEnterForegroundNotification object:nil];
    [nc addObserver:self selector:@selector(onKeyboardWillChangeFrame:) name:UIKeyboardWillChangeFrameNotification object:nil];
    [nc addObserver:self selector:@selector(onKeyboardWillChangeFrame:) name:UIKeyboardDidChangeFrameNotification object:nil];
    [nc addObserver:self selector:@selector(onKeyboardWillHide:) name:UIKeyboardWillHideNotification object:nil];
    [nc addObserver:self selector:@selector(onA11yChanged:) name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onA11yChanged:) name:UIAccessibilityShouldDifferentiateWithoutColorDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onA11yChanged:) name:UIAccessibilityDarkerSystemColorsStatusDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onA11yChanged:) name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onA11yChanged:) name:UIContentSizeCategoryDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onSignificantTimeChanged:) name:UIApplicationSignificantTimeChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onSignificantTimeChanged:) name:NSCurrentLocaleDidChangeNotification object:nil];
    // Reading the initial state opts this process into thermal notifications.
    [self updatePowerPolicy];
    [nc addObserver:self selector:@selector(onPowerStateChanged:) name:NSProcessInfoThermalStateDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onPowerStateChanged:) name:NSProcessInfoPowerStateDidChangeNotification object:nil];
    _pressureSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
        DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, dispatch_get_main_queue());
    if (_pressureSource) {
        dispatch_source_set_event_handler(_pressureSource, ^{ [weakSelf handleMemoryPressure]; });
        dispatch_activate(_pressureSource);
    }
    bk_reduce_motion_set_system(UIAccessibilityIsReduceMotionEnabled() ? 1u : 0u);

    return self;
}

- (instancetype)initSubSurfaceWithFrame:(CGRect)frame
                                 master:(BKIOSCanvasView *)master
                              surfaceId:(uint32_t)surfaceId
                                ownerVC:(UIViewController *)ownerVC {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _isSubSurface = YES;
    _bkSurfaceId = surfaceId;
    _masterCanvas = master;
    _bkOwnerVC = ownerVC;
    _bkHandle = master.bkHandle;
    _bkNeedsDraw = YES;
    _nextTouchId = 1;
    _glassViews = [NSMutableDictionary dictionary];
    _hostedScrolls = [NSMutableDictionary dictionary];
    _swipeRowsById = [NSMutableDictionary dictionary];
    _pendingSwipeActions = [NSMutableDictionary dictionary];
    _hostedControls = [NSMutableDictionary dictionary];
    _recycledSwitches = [NSMutableArray array];
    _recycledSliders = [NSMutableArray array];
    _recycledSegmented = [NSMutableArray array];
    _recycledSteppers = [NSMutableArray array];
    _recycledMenuButtons = [NSMutableArray array];
    _hostedTextFields = [NSMutableDictionary dictionary];

    self.multipleTouchEnabled = YES;
    self.userInteractionEnabled = YES;
    self.opaque = YES;
    self.backgroundColor = [UIColor systemBackgroundColor];

    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    CGFloat subScale = master.traitCollection.displayScale;
    if (subScale < 1.0 && master.window) subScale = master.window.screen.scale;
    if (subScale < 1.0 && slot && slot->backing_scale >= 1.0f) subScale = slot->backing_scale;
    if (subScale < 1.0) subScale = 2.0;
    [self installChildMetalLayerWithScale:subScale frame:frame engine:(slot ? slot->metal : NULL)];
    self.keyboardLayoutGuide.usesBottomSafeArea = NO;
    self.keyboardLayoutGuide.followsUndockedKeyboard = YES;

    _scrollHost = [[BKIOSPassThroughView alloc] initWithFrame:self.bounds];
    _scrollHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _scrollHost.backgroundColor = [UIColor clearColor];
    _scrollHost.clipsToBounds = YES;
    _scrollHost.accessibilityElementsHidden = NO;
    [self addSubview:_scrollHost];

    _controlHost = [[BKIOSPassThroughView alloc] initWithFrame:self.bounds];
    _controlHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _controlHost.backgroundColor = [UIColor clearColor];
    _controlHost.clipsToBounds = YES;
    [self addSubview:_controlHost];

    _textFieldHost = [[BKIOSPassThroughView alloc] initWithFrame:self.bounds];
    _textFieldHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _textFieldHost.backgroundColor = [UIColor clearColor];
    _textFieldHost.clipsToBounds = YES;
    [self addSubview:_textFieldHost];

    _contextMenuHost = [[BKIOSPassThroughView alloc] initWithFrame:self.bounds];
    _contextMenuHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _contextMenuHost.backgroundColor = [UIColor clearColor];
    _contextMenuHost.clipsToBounds = YES;
    _contextMenuHost.accessibilityElementsHidden = YES;
    [self addSubview:_contextMenuHost];
    bk_install_drag(self);

    _textScrollPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onHostedTextScrollPan:)];
    _textScrollPan.cancelsTouchesInView = YES;
    _textScrollPan.delaysTouchesBegan = NO;
    _textScrollPan.delaysTouchesEnded = NO;
    _textScrollPan.delegate = self;
    [self addGestureRecognizer:_textScrollPan];
    [self addTextSelectPress];

    UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(onPinch:)];
    pinch.cancelsTouchesInView = NO;
    pinch.delaysTouchesBegan = NO;
    pinch.delaysTouchesEnded = NO;
    pinch.delegate = self;
    [self addGestureRecognizer:pinch];

    UIHoverGestureRecognizer *hover = [[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(onHover:)];
    [self addGestureRecognizer:hover];
    _pointerInteraction = [[UIPointerInteraction alloc] initWithDelegate:self];
    [self addInteraction:_pointerInteraction];
    [self addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:self]];

    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withAction:@selector(textSizeChanged)];
    return self;
}

- (BKIOSCanvasView *)createSubSurfaceForOwnerVC:(UIViewController *)ownerVC {
    uint32_t sid = _nextSurfaceId++;
    if (sid == 0u) sid = _nextSurfaceId++;
    CGRect f = self.bounds;
    if (f.size.width < 1.0 || f.size.height < 1.0) f = CGRectMake(0, 0, 393, 852);
    BKIOSCanvasView *sub = [[BKIOSCanvasView alloc] initSubSurfaceWithFrame:f master:self surfaceId:sid ownerVC:ownerVC];
    _subSurfaces[@(sid)] = sub;
    return sub;
}

- (void)unregisterSubSurface:(uint32_t)surfaceId {
    if (surfaceId == 0u) return;
    if (_activeSurfaceId == surfaceId) _activeSurfaceId = 0u;
    [_subSurfaces removeObjectForKey:@(surfaceId)];
}

- (BKIOSCanvasView *)activeSurfaceCanvas {
    if (_isSubSurface && _masterCanvas) {
        return [_masterCanvas activeSurfaceCanvas];
    }
    if (_activeSurfaceId == 0u) return self;
    return _subSurfaces[@(_activeSurfaceId)] ?: self;
}

- (BKIOSCanvasView *)canvasForSurfaceId:(uint32_t)surfaceId {
    return surfaceId == 0u ? self : _subSurfaces[@(surfaceId)];
}

- (void)bindSurfaceId:(uint32_t)surfaceId {
    _activeSurfaceId = surfaceId;
}

- (void)updateSubSurfaceDrawableMetrics {
    if (!_isSubSurface) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !slot->metal) return;
    CGFloat scale = self.traitCollection.displayScale;
    if (scale < 1.0 && self.window) scale = self.window.screen.scale;
    if (scale < 1.0 && slot->backing_scale >= 1.0f) scale = slot->backing_scale;
    if (scale < 1.0) scale = 2.0;
    CGSize sz = self.bounds.size;
    if (sz.width < 1.0 || sz.height < 1.0) return;
    if (_liveResize) {
        [self syncMetalLayerFrame];
        [self requestDisplayLinkWake:YES];
        return;
    }
    if (_tiledBgOnly) {
        [self syncMetalLayerFrame];
        if (fabs(_tiledLastBoundsSz.width - sz.width) > 0.5 ||
            fabs(_tiledLastBoundsSz.height - sz.height) > 0.5 ||
            fabs(_tiledLastScale - scale) > 0.01) {
            _tiledLastBoundsSz = sz;
            _tiledLastScale = scale;
            _bkNeedsDraw = YES;
            [self requestDisplayLinkWake:YES];
        }
        return;
    }
    CGSize wantPx = CGSizeMake(fmax(1.0, round(sz.width * scale)), fmax(1.0, round(sz.height * scale)));
    BOOL sizeDiff = (fabs(_metalLayer.drawableSize.width - wantPx.width) > 0.5 ||
                     fabs(_metalLayer.drawableSize.height - wantPx.height) > 0.5 ||
                     fabs(_metalLayer.contentsScale - scale) > 0.01);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!CGRectEqualToRect(_metalLayer.frame, self.bounds)) {
        _metalLayer.frame = self.bounds;
    }
    if (self.layer.sublayers.firstObject != _metalLayer) {
        [self.layer insertSublayer:_metalLayer atIndex:0];
    }
    if (sizeDiff) {
        bk_metal_update_layer_size(slot->metal, _metalLayer, (float)sz.width, (float)sz.height, (float)scale, NO);
    }
    [CATransaction commit];
    if (sizeDiff) {
        _bkNeedsDraw = YES;
        [self requestDisplayLinkWake:YES];
    }
}

/// UIKit leaves 35 pt above the first card of an inset grouped list that has no header, but none under a large title or
/// beside controls at the side of the page (iPhone Duo).
- (BOOL)listStartsAtBar {
    UITraitCollection *tc = (self.window || !_masterCanvas) ? self.traitCollection : _masterCanvas.traitCollection;
    if (@available(iOS 27.1, *)) {
        if (tc.verticalBarEdge != UIVerticalBarEdgeUnspecified) return YES;
    }
    if (![_bkOwnerVC isKindOfClass:[BKIOSNavPageViewController class]]) return NO;
    return ((BKIOSNavPageViewController *)_bkOwnerVC).bkLargeTitleMode == BK_HNAV_LARGE_ALWAYS &&
           tc.verticalSizeClass != UIUserInterfaceSizeClassCompact;
}

static UIEdgeInsets bk_first_page_insets(UIEdgeInsets window, BOOL landscape, BOOL hidden, BOOL large) {
    if (!hidden) window.top += landscape ? 32 : (large ? 96 : 54);
    return window;
}

- (void)fillSurfaceInfo:(BkSurfaceInfo *)outInfo visible:(BOOL)visible dismissed:(BOOL)dismissed detent:(uint32_t)detent {
    if (!outInfo) return;
    memset(outInfo, 0, sizeof(BkSurfaceInfo));
    outInfo->surface_id = _bkSurfaceId;
    uint32_t fl = 0u;
    if (visible) fl |= BK_SURFACE_VISIBLE;
    if (dismissed) fl |= BK_SURFACE_DISMISSED;
    if (_bkNeedsDraw) fl |= BK_SURFACE_NEEDS_DRAW;
    if ([self listStartsAtBar]) fl |= BK_SURFACE_TOP_FLUSH;
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) if (e.refreshControl.isRefreshing) fl |= BK_SURFACE_SPINNER;
    if (_rowPress.superview) fl |= BK_SURFACE_ROW_PRESS;
    if (_isSubSurface && !self.opaque) fl |= BK_SURFACE_CLEAR;
    outInfo->flags = fl;
    outInfo->selected_detent = detent;

    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    CGFloat scale = self.traitCollection.displayScale;
    if (scale < 1.0 && slot && slot->backing_scale >= 1.0f) scale = slot->backing_scale;
    if (scale < 1.0) scale = 2.0;
    CGSize sz = self.bounds.size;
    if ((sz.width < 1.0 || sz.height < 1.0) && slot) {
        sz = CGSizeMake(slot->width_pt, slot->height_pt);
    }
    outInfo->width_pt = (float)sz.width;
    outInfo->height_pt = (float)sz.height;
    outInfo->backing_scale = (float)scale;

    UIEdgeInsets sa = self.safeAreaInsets;
    // On frame 0 BEFORE pushViewController: or presentViewController: attaches the surface to a window,
    // compute exact inherited safe area insets (including inline/large nav bar & tab bar / accessory)
    // so frame-0 layout & ios_zoom_alignment match frame 1 with zero jump or doubled cover!
    if (_isSubSurface && !self.window && sa.top < 0.5 && sa.bottom < 0.5) {
        if ([_bkOwnerVC isKindOfClass:[BKIOSNavPageViewController class]]) {
            BKIOSNavPageViewController *pvc = (BKIOSNavPageViewController *)_bkOwnerVC;
            UINavigationController *nav = pvc.navigationController
                ?: (_masterCanvas && _masterCanvas.hostedBars ? [_masterCanvas.hostedBars activeNavController] : nil);
            if (nav && nav.view.window) {
                UIViewController *curTop = nav.topViewController;
                sa = (curTop && curTop.view.window) ? curTop.view.safeAreaInsets : nav.view.safeAreaInsets;
                CGFloat statusTop = nav.view.window.safeAreaInsets.top;
                if (nav.isNavigationBarHidden) {
                    sa.top = statusTop;
                } else if ([curTop isKindOfClass:[BKIOSNavPageViewController class]] &&
                           ((BKIOSNavPageViewController *)curTop).bkLargeTitleMode == pvc.bkLargeTitleMode &&
                           curTop.view.safeAreaInsets.top > statusTop + 20.0) {
                    sa.top = curTop.view.safeAreaInsets.top;
                } else if (pvc.bkLargeTitleMode == BK_HNAV_LARGE_NEVER || !nav.navigationBar.prefersLargeTitles) {
                    CGFloat curBarH = nav.navigationBar.bounds.size.height;
                    CGFloat inlineH = (curBarH > 20.0 && curBarH <= 62.0) ? curBarH : 44.0;
                    if (curBarH > 62.0) {
                        BOOL compactV = (nav.traitCollection.verticalSizeClass == UIUserInterfaceSizeClassCompact);
                        if (@available(iOS 26.0, *)) {
                            inlineH = compactV ? 32.0 : 54.0;
                        } else {
                            inlineH = compactV ? 32.0 : 44.0;
                        }
                    }
                    sa.top = statusTop + inlineH;
                } else {
                    CGFloat curBarH = nav.navigationBar.bounds.size.height;
                    sa.top = statusTop + fmax(curBarH, 96.0);
                }
            } else if (_masterCanvas && _masterCanvas.window) {
                UIWindow *win = _masterCanvas.window;
                sa = bk_first_page_insets(win.safeAreaInsets,
                    win.traitCollection.verticalSizeClass == UIUserInterfaceSizeClassCompact,
                    nav.navigationBarHidden, pvc.bkLargeTitleMode != BK_HNAV_LARGE_NEVER);
            }
        } else if ([_bkOwnerVC isKindOfClass:[BKIOSHostedSheetVC class]]) {
            BKIOSHostedSheetVC *svc = (BKIOSHostedSheetVC *)_bkOwnerVC;
            UIWindow *win = (_masterCanvas && _masterCanvas.window) ? _masterCanvas.window : (slot ? slot->window : nil);
            if (win) {
                UIEdgeInsets winSA = win.safeAreaInsets;
                if (svc.bkIsFullScreen) {
                    sa = winSA;
                } else {
                    sa = UIEdgeInsetsMake(0.0, 0.0, winSA.bottom, 0.0);
                }
            }
            BOOL verticalBar = NO;
            if (@available(iOS 27.1, *)) {
                verticalBar = win.traitCollection.verticalBarEdge != UIVerticalBarEdgeUnspecified ||
                              svc.bkSheetNav.traitCollection.verticalBarEdge != UIVerticalBarEdgeUnspecified;
            }
            if (svc.bkHasFormHeaderBar && !verticalBar) {
                CGFloat estBarH = 56.0;
                if (@available(iOS 26.0, *)) { estBarH = 70.0; }
                if (svc.bkIsFullScreen) {
                    // The bar of a cover stands below the status bar, and is lower than a sheet's
                    // (without one, in landscape, it keeps 24 points above it)
                    if (@available(iOS 26.0, *)) { estBarH = sa.top > 0.5 ? 54.0 : 78.0; }
                    else { estBarH = (svc.bkSheetNav.traitCollection.verticalSizeClass == UIUserInterfaceSizeClassCompact) ? 32.0 : 44.0; }
                    sa.top += estBarH;
                } else {
                    sa.top = fmax(sa.top, estBarH);
                }
            }
        }
    }
    _expectedTop = (_isSubSurface && !self.window && self.safeAreaInsets.top < 0.5) ? sa.top : 0.0;
    CGSize live;
    if (visible && [self liveSize:&live insets:&sa]) {
        outInfo->width_pt = (float)live.width;
        outInfo->height_pt = (float)live.height;
        outInfo->flags |= BK_SURFACE_SYNC_TX | BK_SURFACE_NEEDS_DRAW;
    }
    outInfo->safe_top = (float)sa.top;
    outInfo->safe_left = (float)sa.left;
    outInfo->safe_bottom = (float)sa.bottom;
    outInfo->safe_right = (float)sa.right;
    outInfo->keyboard_height_pt = (float)_bkKeyboardHeightPt;
    _bkGivenRoom = UIEdgeInsetsInsetRect((CGRect){CGPointZero, sz}, sa);
}

/// Whether the app last drew this surface with the size and the safe area that it has now.
- (BOOL)drawnWithCurrentRoom {
    CGRect now = UIEdgeInsetsInsetRect((CGRect){CGPointZero, self.bounds.size}, self.safeAreaInsets);
    return fabs(now.origin.x - _bkGivenRoom.origin.x) < 0.5 && fabs(now.origin.y - _bkGivenRoom.origin.y) < 0.5 &&
        fabs(now.size.width - _bkGivenRoom.size.width) < 0.5 && fabs(now.size.height - _bkGivenRoom.size.height) < 0.5;
}

- (BKIOSHostedBarsManager *)hostedBars {
    return _hostedBars;
}

- (uint32_t)fillPageSurfaceInfo:(uint32_t)navLevel outInfo:(BkSurfaceInfo *)outInfo {
    if (!_hostedBars) {
        if (outInfo) memset(outInfo, 0, sizeof(BkSurfaceInfo));
        return 0u;
    }
    return [_hostedBars fillPageInfoForLevel:navLevel outInfo:outInfo];
}

- (void)syncIOSSplit:(const BkIOSSplitConfig *)cfg
       primaryLevels:(const BkHostedNavLevel *)primaryLevels primaryCount:(size_t)primaryCount
     secondaryLevels:(const BkHostedNavLevel *)secondaryLevels secondaryCount:(size_t)secondaryCount
             buttons:(const BkHostedBarButton *)buttons buttonCount:(size_t)buttonCount
           menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
             strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    UIViewController *root = self.bkRootViewController;
    if (!root && [self.nextResponder isKindOfClass:[UIViewController class]]) {
        root = (UIViewController *)self.nextResponder;
    }
    if (!root) return;
    if (!_hostedBars) {
        if (!cfg || (cfg->flags & BK_ISPLIT_ENABLED) == 0u) return;
        _hostedBars = [[BKIOSHostedBarsManager alloc] initWithCanvas:self rootVC:root];
    }
    [_hostedBars syncIOSSplit:cfg
                primaryLevels:primaryLevels primaryCount:primaryCount
              secondaryLevels:secondaryLevels secondaryCount:secondaryCount
                      buttons:buttons buttonCount:buttonCount
                    menuItems:menuItems menuItemCount:menuItemCount
                      strings:strings stringsLen:stringsLen];
}

- (void)fillIOSSplitLayout:(BkIOSSplitLayout *)outLayout {
    if (!_hostedBars) {
        if (outLayout) memset(outLayout, 0, sizeof(BkIOSSplitLayout));
        return;
    }
    [_hostedBars fillIOSSplitLayout:outLayout];
}

- (uint32_t)fillIOSSplitPageInfo:(uint32_t)column navLevel:(uint32_t)navLevel outInfo:(BkSurfaceInfo *)outInfo {
    if (!_hostedBars) {
        if (outInfo) memset(outInfo, 0, sizeof(BkSurfaceInfo));
        return 0u;
    }
    uint32_t result = [_hostedBars fillIOSSplitPageInfoForColumn:column level:navLevel outInfo:outInfo];
    BKIOSSplitHolder *holder = [_hostedBars activeSplitHolder];
    BKIOSCanvasView *page = outInfo ? _subSurfaces[@(outInfo->surface_id)] : nil;
    // A column that is on screen has its real width: also for a page that is covered by another one, or about to be pushed.
    UINavigationController *nav = column == BK_ISPLIT_COL_PRIMARY ? holder.primaryNav : holder.secondaryNav;
    UIViewController *top = nav.topViewController;
    BOOL stands = nav.view.window && [top isKindOfClass:BKIOSNavPageViewController.class] &&
                  ((BKIOSNavPageViewController *)top).bkSurfaceCanvas.bkHasPresentedFrame && CGSizeEqualToSize(page.bounds.size, nav.view.bounds.size);
    // The split may already be attached while both new pages still have
    // the placeholder bounds copied from the master canvas.
    if (holder && page && !stands && (!page.window || holder.primaryPending || holder.secondaryPending ||
        (!holder.splitVC.isCollapsed && !holder.primaryNav.view.layer.presentationLayer &&
         fabs(outInfo->width_pt - self.window.bounds.size.width) < 0.5))) {
        UISplitViewController *split = holder.splitVC;
        CGFloat w = self.window.bounds.size.width;
        if (w > 1) {
            // A detached controller still reports the old columns during a transition.
            // Resolve the same width constraints without forcing layout mid-containment.
            CGFloat primary = w * (split.preferredPrimaryColumnWidthFraction > 0 ? split.preferredPrimaryColumnWidthFraction : 0.33);
            primary = MAX(primary, split.minimumPrimaryColumnWidth);
            if (split.maximumPrimaryColumnWidth > 0) primary = MIN(primary, split.maximumPrimaryColumnWidth);
            primary = MIN(primary, w - 320);
            if (primary > 0) {
                outInfo->width_pt = column == BK_ISPLIT_COL_PRIMARY ? primary : w - primary;
                BOOL left = (column == BK_ISPLIT_COL_PRIMARY) != (self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft);
                if (left) outInfo->safe_right = 0;
                else outInfo->safe_left = 0;
            }
        }
    }
    return result;
}

static BKIOSCanvasView *bk_find_canvas_in_vc(UIViewController *vc, BKIOSCanvasView *fallback) {
    UIViewController *cur = vc;
    for (int depth = 0; depth < 8 && cur; depth++) {
        if ([cur isKindOfClass:[BKIOSNavPageViewController class]]) {
            BKIOSNavPageViewController *pvc = (BKIOSNavPageViewController *)cur;
            if (pvc.bkSurfaceCanvas) return pvc.bkSurfaceCanvas;
            if (pvc.bkCanvasView) return pvc.bkCanvasView;
        }
        if ([cur isKindOfClass:[BKIOSHostedSheetVC class]]) {
            BKIOSHostedSheetVC *svc = (BKIOSHostedSheetVC *)cur;
            if (svc.bkSurfaceCanvas) return svc.bkSurfaceCanvas;
        }
        if ([cur isKindOfClass:[UISplitViewController class]]) {
            UISplitViewController *sp = (UISplitViewController *)cur;
            UIViewController *sec = [sp viewControllerForColumn:UISplitViewControllerColumnSecondary];
            UIViewController *pri = [sp viewControllerForColumn:UISplitViewControllerColumnPrimary];
            cur = sec ?: pri;
            continue;
        }
        if ([cur isKindOfClass:[UINavigationController class]]) {
            cur = ((UINavigationController *)cur).topViewController;
            continue;
        }
        if ([cur isKindOfClass:[UITabBarController class]]) {
            cur = ((UITabBarController *)cur).selectedViewController;
            continue;
        }
        if ([cur isKindOfClass:[BKIOSHostedTabSlotVC class]]) {
            BKIOSHostedTabSlotVC *slotVC = (BKIOSHostedTabSlotVC *)cur;
            if (slotVC.bkSplitHolder && slotVC.bkSplitHolder.splitVC) {
                cur = slotVC.bkSplitHolder.splitVC;
                continue;
            }
            if (slotVC.bkTabNavController) {
                cur = slotVC.bkTabNavController;
                continue;
            }
            if (slotVC.bkCanvasView) return slotVC.bkCanvasView;
        }
        break;
    }
    return fallback;
}
