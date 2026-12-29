
// ----------------------------------------------------------------------------
// BKIOSCanvasView (CAMetalLayer + Multi-Touch + IME + ProMotion CADisplayLink)
// ----------------------------------------------------------------------------

@interface BKIOSCanvasView () <UITextFieldDelegate, UITextViewDelegate, UIScrollViewDelegate, UIGestureRecognizerDelegate, UIPointerInteractionDelegate, UIContextMenuInteractionDelegate, UIEditMenuInteractionDelegate> {
    CAMetalLayer *_metalLayer;
    CADisplayLink *_displayLink;
    uint64_t _appHandle;
    BOOL _appOpened;
    BOOL _inTick;
    BOOL _inPreTransitionDraw;
    CGRect _bkGivenRoom; // the part of this surface that the app was last told it can fill
    BOOL _suspended;
    BOOL _gpuActive;
    BOOL _onDemand;
    CFTimeInterval _pressureUntil;
    dispatch_source_t _pressureSource;
    UIVisualEffectView *_glassContainer;
    BOOL _reclaimedBackgroundDrawables;
    BOOL _wakeAsked;  // a frame was asked for and no tick has begun since
    int _failedPresents;
    BOOL _reclaimedIdle;
    uint64_t _idlePurgeGen;

    BkTrackedTouch _touches[BK_MAX_TOUCHES];
    int _touchCount;
    double _lastTickTime;
    uint32_t _nextTouchId;
    uint32_t _primaryTouchId;
    BOOL _horizPanActive;
    uint32_t _horizPanTouchId;
    CGPoint _horizPanLastPt;
    BOOL _hasPendingTap;
    CGPoint _pendingTapPt;
    BOOL _pinchActive;
    CGFloat _lastPinchScale;

    // Behind-canvas native UIGlassEffect / UIVisualEffectView pool
    UIView *_materialHost;
    NSMutableDictionary<NSNumber *, UIVisualEffectView *> *_glassViews;

    // Above-canvas hosted native UIScrollView pool (below _controlHost & _textFieldHost)
    BKIOSPassThroughView *_scrollHost;
    NSMutableDictionary<NSNumber *, BKIOSHostedScrollEntry *> *_hostedScrolls;
    NSMutableDictionary<NSNumber *, BKIOSSwipeRowModel *> *_swipeRowsById;
    NSMutableDictionary<NSNumber *, NSMutableArray<BKIOSSwipeRowModel *> *> *_swipeRowsByScroll;
    NSMutableDictionary<NSNumber *, BKIOSSwipeRowModel *> *_reorderRowsById;
    NSMutableDictionary<NSNumber *, NSMutableArray<BKIOSSwipeRowModel *> *> *_reorderRowsByScroll;
    BOOL _lastSwipeIsLight;
    NSMutableDictionary<NSNumber *, NSArray<NSArray<BKIOSSwipeActionModel *> *> *> *_swipeActionSets;
    NSMutableDictionary<NSNumber *, NSNumber *> *_pendingSwipeActions;
    uint64_t _lastSwipeAxHash;
    uint64_t _lastSwipeBtnAxHash;
    __weak UIScrollView *_primaryEdgeScroll;
    __weak BKIOSHostedScrollEntry *_textPanScrollEntry;
    CGPoint _textPanScrollStartOffset;

    // Above-canvas hosted native UIControl pool (UISwitch, UISlider, UISegmentedControl, UIStepper)
    BKIOSPassThroughView *_controlHost;
    NSMutableDictionary<NSNumber *, BKIOSHostedControlEntry *> *_hostedControls;
    NSMutableArray<BKIOSHostedSwitch *> *_recycledSwitches;
    NSMutableArray<BKIOSHostedSlider *> *_recycledSliders;
    NSMutableArray<BKIOSHostedSegmentedControl *> *_recycledSegmented;
    NSMutableArray<BKIOSHostedStepper *> *_recycledSteppers;
    NSMutableArray<BKIOSHostedMenuButton *> *_recycledMenuButtons;

    // Hosted native UIContextMenuInteraction regions with lifted Metal previews (PR D)
    UIEditMenuInteraction *_bkEditMenu;
    BkEditMenuRegion _bkEditRegion;
    UIMenu *_bkEditExtra;
    BKIOSPassThroughView *_contextMenuHost;
    BkContextMenuRegion *_ctxMenuRegions;
    size_t _ctxMenuRegionCount;
    BkContextMenuItem *_ctxMenuItems;
    size_t _ctxMenuItemCount;
    uint8_t *_ctxMenuStrings;
    size_t _ctxMenuStringsLen;
    uint64_t _lastCtxMenuHash;
    uint32_t _liftedMenuRegionId;
    uint32_t _liftedPrimaryActionId;
    CGRect _liftedMenuRect;
    CGFloat _liftedCornerRadius;
    UIUserInterfaceStyle _liftedMenuStyle;
    UIView *_liftedPreviewView;
    UIEdgeInsets _liftedMargin; // of the plate around the region
    UIView *_liftedMaskView;

    // Last presented scene cache (populated ONLY when _ctxMenuRegionCount > 0 for pixel-exact lifted previews)
    BOOL _hasLastScene;
    BkFrameHeader _lastHdr;
    BkUIInstance *_lastUI;
    size_t _lastUICount;
    size_t _lastUICap;
    BkCardInstance *_lastCards;
    size_t _lastCardCount;
    size_t _lastCardCap;
    BkGlyphInstance *_lastGlyphs;
    size_t _lastGlyphCount;
    size_t _lastGlyphCap;
    BkCutoutUniforms *_lastCutouts;
    size_t _lastCutoutCount;
    size_t _lastCutoutCap;

    // Hosted native UINavigationBar & UITabBarController manager (PR B + PR G multi-surface)
    BKIOSHostedBarsManager *_hostedBars;
    BOOL _bkIsReparenting;
    __weak UIViewController *_bkRootViewController;

    // Multi-surface state (PR G: one BKIOSCanvasView per nav page & per UISheetPresentationController)
    BOOL _isSubSurface;
    UIView *_rowPress;          // the grey of the row under the finger, or of the row whose page is on top of this one
    uint32_t _rowPressId;
    uint32_t _rowPressTurn;     // which use of it this is: an older one's animation leaves it alone
    uint32_t _bkSurfaceId;
    __weak BKIOSCanvasView *_masterCanvas;
    __weak UIViewController *_bkOwnerVC;
    BOOL _bkNeedsDraw;
    BOOL _turning;              // the root canvas, while any of its pages changes size
    CGFloat _expectedTop;       // the room the bars will take in a page that is not in the window yet
    BOOL _liveResize;           // the window is turning: the page is drawn at the size UIKit's animation gives it now
    CGSize _liveResizeFrom;
    UIEdgeInsets _liveResizeFromInsets;
    CGFloat _bkKeyboardHeightPt;
    double _keyboardWakeUntil;
    UIPointerInteraction *_pointerInteraction;
    uint32_t _focusedNodeId;
    uint32_t _focusedSurfaceId;
    uint32_t _activeSurfaceId;
    uint32_t _nextSurfaceId;
    NSMutableDictionary<NSNumber *, BKIOSCanvasView *> *_subSurfaces;
    NSMutableDictionary<NSNumber *, BKIOSHostedSheetVC *> *_hostedSheets;
    NSMutableArray<BKIOSHostedSheetVC *> *_closingSheets;

    // Outgoing UIKit zoom transition state for this surface (push, sheet & full-screen cover)
    uint32_t _activeZoomSourceId;
    NSMutableArray<BKIOSZoomHandle *> *_outgoingZooms;

    // Above-canvas hosted native UITextField / UITextView pool
    BKIOSPassThroughView *_textFieldHost;
    NSMutableDictionary<NSNumber *, BKIOSHostedTextEntry *> *_hostedTextFields;
    uint32_t _pendingFocusFieldId;
    UIPanGestureRecognizer *_textScrollPan;
    UILongPressGestureRecognizer *_textSelectPress; // selects in drawn text
    BOOL _textPanActive;
    uint32_t _textPanTouchId;
    CGPoint _textPanLastPt;

    // Deferred hidden UITextField for legacy software keyboard + IME
    UITextField *_hiddenInput;
    BOOL _wantsKeyboard;
    BOOL _suppressInputCallback;
    BOOL _hadMarkedText;

    // Lazy VoiceOver A11y cache
    BkAxNode *_axNodes;
    size_t _axNodeCount;
    uint8_t *_axStrings;
    size_t _axStringsLen;
    NSArray *_axCache;
    NSMutableDictionary<NSNumber *, BKIOSA11yElement *> *_axById;
    NSMutableDictionary<NSNumber *, BKIOSFocusItem *> *_focusById;
    NSArray<UIAccessibilityCustomRotor *> *_bkRotors;
    BOOL _axDirty;
    uint32_t _axFollowId; // what VoiceOver is on, while the page scrolls to it
    NSString *_axFollowLabel;
    CGFloat _axFollowY; // where its middle will be then
    uint32_t _axBuilds;
    uint32_t _lastVerticalBarEdge;
    uint64_t _lastRegionsHash;
    BOOL _tileHitAxStale;
    BOOL _tiledBgOnly;
    BOOL _tilesDropped;
    CGSize _tiledLastBoundsSz;
    CGFloat _tiledLastScale;
    BOOL _hasCachedPageBg;
    UIUserInterfaceStyle _cachedPageBgStyle;
    UIAccessibilityContrast _cachedPageBgContrast;
    UIUserInterfaceLevel _cachedPageBgLevel;
    BOOL _cachedPageBgOpaque;
}
@property (nonatomic) uint64_t bkCommandHash;
@property (nonatomic, copy) NSArray<UIMenu *> *bkCommandMenus;
@property (nonatomic, copy) NSSet *bkCommandIDs;
@property (nonatomic) uint32_t bkPresentedEditId;
@property (nonatomic, assign) BOOL bkIsReparenting;
@property (nonatomic, weak) UIViewController *bkRootViewController;
@property (nonatomic, assign) BOOL isSubSurface;
@property (nonatomic, weak) BKIOSCanvasView *masterCanvas;
@property (nonatomic, weak) UIViewController *bkOwnerVC;
@property (nonatomic, assign) BOOL bkNeedsDraw;
@property (nonatomic, assign) BOOL bkOutOfSight;  // covered by another page since it was drawn
@property (nonatomic, assign) BOOL bkHasPresentedFrame;
/// The window's own light or dark, contrast and scale. This view's traits only repeat the style it was given last.
@property (nonatomic, readonly) UITraitCollection *bkSystemTraits;
- (void)bkSystemAppearanceChanged;
/// The page shows tiles over a plain colour, and its Metal layer rests.
@property (nonatomic, readonly) BOOL bkTiledBgOnly;
- (void)redrawDroppedTiles;
- (void)redrawSynchronouslyBeforeTransition;
- (void)adoptPageStyle:(BOOL)light;
- (void)setTiledBgOnly:(BOOL)active scrollId:(uint32_t)scrollId color:(UIColor *)bg;
@property (nonatomic, assign) CGFloat bkKeyboardHeightPt;
@property (nonatomic, assign) uint32_t pendingFocusFieldId;
- (BOOL)allowsBlur;
- (void)discardGlass;
- (void)updatePowerPolicy;
- (void)handleMemoryPressure;
- (BOOL)sampleKeyboardGuide;
- (BOOL)sampleKeyboardGuides;
- (BOOL)bkInterceptHardwareKeyCode:(UIKeyboardHIDUsage)keyCode modifiers:(UIKeyModifierFlags)mods;
@end

static NSString *bk_hosted_str(const uint8_t *strings, size_t stringsLen, uint32_t off, uint32_t len) {
    if (!strings || len == 0 || (size_t)off + (size_t)len > stringsLen) return @"";
    NSString *s = [[NSString alloc] initWithBytes:(strings + off) length:len encoding:NSUTF8StringEncoding];
    return s ?: @"";
}

static uint64_t bk_hash_bytes_acc(uint64_t h, const void *data, size_t len) {
    const uint8_t *p = (const uint8_t *)data;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint64_t)p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static const NSUInteger BKMostTabs = 5u; // UIKit shows as many without its More list in every width

@implementation BKIOSHostedBarsManager

- (instancetype)initWithCanvas:(BKIOSCanvasView *)canvas rootVC:(UIViewController *)rootVC {
    self = [super init];
    if (!self) return nil;
    _canvasView = canvas;
    _rootVC = rootVC;
    _tabSlotVCs = [NSMutableArray array];
    return self;
}

- (BKIOSHostedTabSlotVC *)activeTabSlotVC {
    if (_tabEnabled) {
        if (_currentSelectedTab < _tabSlotVCs.count) {
            return _tabSlotVCs[_currentSelectedTab];
        }
        if (_tabController && [_tabController.selectedViewController isKindOfClass:[BKIOSHostedTabSlotVC class]]) {
            return (BKIOSHostedTabSlotVC *)_tabController.selectedViewController;
        }
    }
    return nil;
}

- (UINavigationController *)activeNavController {
    if (_multiSurface && _tabEnabled) {
        BKIOSHostedTabSlotVC *slotVC = [self activeTabSlotVC];
        if (slotVC && slotVC.bkTabNavController) return slotVC.bkTabNavController;
    }
    return _navController;
}

- (UIViewController *)activeContentViewController {
    UINavigationController *nav = [self activeNavController];
    if (_navEnabled && nav && nav.topViewController) {
        return nav.topViewController;
    }
    if (_tabEnabled && _tabController && _tabController.selectedViewController) {
        return _tabController.selectedViewController;
    }
    return _rootVC;
}

- (BKIOSNavPageViewController *)makeNavPageAtLevel:(uint32_t)level multiSurface:(BOOL)multiSurface {
    BKIOSNavPageViewController *pvc = [[BKIOSNavPageViewController alloc] init];
    pvc.bkLevelIndex = level;
    pvc.bkCanvasView = self.canvasView;
    pvc.bkMultiSurface = multiSurface;
    if (multiSurface && self.canvasView) {
        pvc.bkSurfaceCanvas = [self.canvasView createSubSurfaceForOwnerVC:pvc];
    }
    return pvc;
}

- (UINavigationController *)makeNavControllerMultiSurface:(BOOL)multiSurface {
    BKIOSNavPageViewController *rootPage = [self makeNavPageAtLevel:0u multiSurface:multiSurface];
    BKIOSNavigationController *nav = [[BKIOSNavigationController alloc] initWithRootViewController:rootPage];
    nav.bkOwnerToken = _tabEnabled ? [self activeTabSlotVC].bkTabToken : _rootTabToken;
    nav.delegate = self;
    nav.view.backgroundColor = multiSurface ? [UIColor systemBackgroundColor] : [UIColor clearColor];
    nav.interactivePopGestureRecognizer.enabled = YES;
    if (multiSurface) {
        nav.interactivePopGestureRecognizer.delegate = self;
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
        if (@available(iOS 26.0, *)) {
            if (nav.interactiveContentPopGestureRecognizer) {
                nav.interactiveContentPopGestureRecognizer.enabled = YES;
                nav.interactiveContentPopGestureRecognizer.delegate = self;
            }
        }
#endif
    }
    return nav;
}

/// All but a sheet's are made above.
static BKIOSNavigationController *bk_own(UINavigationController *nav) { return (BKIOSNavigationController *)nav; }
/// YES while a finger drags the top page away, and while it comes back after that was given up. Its page is off the stack then.
static BOOL bk_nav_is_undecided(UINavigationController *nav) {
    id<UIViewControllerTransitionCoordinator> tc = nav.transitionCoordinator;
    return tc.isInteractive || tc.isCancelled;
}

/// YES while a new page slides or zooms in: the one it came from is still below it.
static BOOL bk_nav_opens_page(UINavigationController *nav) {
    UIViewController *from = [nav.transitionCoordinator viewControllerForKey:UITransitionContextFromViewControllerKey];
    return from && [nav.viewControllers containsObject:from];
}

static void bk_apply_nav_user_interface_style(UINavigationController *nav, UIUserInterfaceStyle st) {
    if (!nav) return;
    BOOL changed = NO;
    if (nav.overrideUserInterfaceStyle != st) {
        nav.overrideUserInterfaceStyle = st;
        changed = YES;
    }
    if (nav.navigationBar.overrideUserInterfaceStyle != st) {
        nav.navigationBar.overrideUserInterfaceStyle = st;
        changed = YES;
    }
    for (UIViewController *vc in nav.viewControllers) {
        if ([vc isKindOfClass:[BKIOSNavPageViewController class]] && vc.overrideUserInterfaceStyle != st) {
            vc.overrideUserInterfaceStyle = st;
            changed = YES;
        }
    }
    if (changed) {
        [nav.navigationBar setNeedsLayout];
    }
}

- (void)applyNavAppearance:(UINavigationController *)nav cfg:(const BkHostedBarsConfig *)cfg {
    if (!nav || !cfg) return;
    BOOL prefLarge = (cfg->nav_flags & BK_HNAV_PREFERS_LARGE) != 0u;
    if (nav.navigationBar.prefersLargeTitles != prefLarge) {
        nav.navigationBar.prefersLargeTitles = prefLarge;
    }
    BOOL navHidden = (cfg->nav_flags & BK_HNAV_HIDDEN) != 0u;
    if (nav.navigationBarHidden != navHidden) {
        [nav setNavigationBarHidden:navHidden animated:NO];
    }
    BOOL isLight = (cfg->nav_flags & BK_HNAV_LIGHT_MODE) != 0u;
    UIUserInterfaceStyle st = isLight ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    bk_apply_nav_user_interface_style(nav, st);
    if ((cfg->nav_flags & BK_HNAV_HAS_TINT) != 0u) {
        nav.navigationBar.tintColor = [UIColor colorWithRed:cfg->nav_tint_r green:cfg->nav_tint_g blue:cfg->nav_tint_b alpha:cfg->nav_tint_a];
    } else {
        nav.navigationBar.tintColor = nil;
    }
}

/// The whole parent, less the sidebar for the tab controller beside it.
- (CGRect)roomOf:(UIViewController *)child in:(UIViewController *)parent {
    CGRect r = parent.view.bounds;
    if (child != _tabController || _sidebarWidth <= 0.0) return r;
    BOOL rtl = parent.view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    return CGRectMake(rtl ? 0.0 : _sidebarWidth, 0.0, fmax(0.0, r.size.width - _sidebarWidth), r.size.height);
}

- (void)attachChildVC:(UIViewController *)child toParent:(UIViewController *)parent {
    if (!child || !parent) return;
    if (child.parentViewController == parent) {
        child.view.frame = [self roomOf:child in:parent];
        return;
    }
    if (child.parentViewController) {
        [child willMoveToParentViewController:nil];
        [child.view removeFromSuperview];
        [child removeFromParentViewController];
    }
    [parent addChildViewController:child];
    child.view.frame = [self roomOf:child in:parent];
    child.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [parent.view addSubview:child.view];
    [child didMoveToParentViewController:parent];
}

- (void)detachChildVC:(UIViewController *)child {
    if (!child || !child.parentViewController) return;
    [child willMoveToParentViewController:nil];
    [child.view removeFromSuperview];
    [child removeFromParentViewController];
}

- (BOOL)hasAnySplitHolder {
    if (_rootSplitHolder) return YES;
    for (BKIOSHostedTabSlotVC *slotVC in _tabSlotVCs) {
        if (slotVC.bkSplitHolder) return YES;
    }
    return NO;
}

- (void)reattachCanvasToActiveContainer {
    BKIOSCanvasView *canvas = self.canvasView;
    if (!canvas) return;
    if (_interactivePopActive) return;

    // In multi-surface or split mode, each page VC owns its own BKIOSCanvasView! Keep master pinned quietly in rootVC.
    if (_multiSurface || [self hasAnySplitHolder]) {
        if (_rootVC && canvas.superview != _rootVC.view) {
            canvas.bkIsReparenting = YES;
            canvas.frame = _rootVC.view.bounds;
            canvas.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [_rootVC.view insertSubview:canvas atIndex:0];
            canvas.bkIsReparenting = NO;
        }
        return;
    }

    UIViewController *targetVC = [self activeContentViewController];
    if (!targetVC) return;

    // Ensure navController is embedded inside the currently selected tab slot when both are enabled
    if (_tabEnabled && _navEnabled && _tabController && _navController) {
        UIViewController *selSlot = _tabController.selectedViewController;
        if (selSlot && _navController.parentViewController != selSlot) {
            canvas.bkIsReparenting = YES;
            [self attachChildVC:_navController toParent:selSlot];
            canvas.bkIsReparenting = NO;
        }
    }

    // During an undecided swipe the live canvas belongs to the page under the finger.
    if (bk_nav_is_undecided(_navController)) return;
    if (canvas.superview != targetVC.view) {
        // On a UIKit-initiated Back the outgoing page can still be sliding offscreen.
        UIViewController *from = [_navController.transitionCoordinator viewControllerForKey:UITransitionContextFromViewControllerKey];
        if ([from isKindOfClass:BKIOSNavPageViewController.class]) [(BKIOSNavPageViewController *)from preserveCanvas:canvas];
        if ([targetVC isKindOfClass:BKIOSNavPageViewController.class]) {
            BKIOSNavPageViewController *page = (BKIOSNavPageViewController *)targetVC;
            [page.bkSnapshot removeFromSuperview];
            page.bkSnapshot = nil;
        }
        canvas.bkIsReparenting = YES;
        canvas.frame = targetVC.view.bounds;
        canvas.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [targetVC.view insertSubview:canvas atIndex:0];
        canvas.bkIsReparenting = NO;
        [canvas safeAreaInsetsDidChange];
    }
}

- (void)emitNavAction:(uint32_t)actionId kind:(uint32_t)kind column:(uint32_t)column surfaceId:(uint32_t)surfaceId owner:(uint32_t)token {
    BKIOSCanvasView *c = self.canvasView;
    if (!c) return;
    BkWindowSlot *slot = bk_slot_get(c.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_HOSTED_NAV_ACTION;
    ev.mods = token;
    ev.a = actionId;
    ev.b = kind;
    ev.c = column;
    ev.d = surfaceId;
    ev.timestamp_s = CACurrentMediaTime();
    bk_slot_push_event(slot, ev);
    [c requestDisplayLinkWake:YES];
}

- (void)emitNavAction:(uint32_t)actionId kind:(uint32_t)kind surfaceId:(uint32_t)surfaceId {
    [self emitNavAction:actionId kind:kind column:0u surfaceId:surfaceId owner:0u];
}

- (void)emitNavAction:(uint32_t)actionId kind:(uint32_t)kind {
    [self emitNavAction:actionId kind:kind surfaceId:0u];
}

- (void)emitTabSelected:(BKIOSHostedTabSlotVC *)tab reselected:(BOOL)reselected {
    BKIOSCanvasView *c = self.canvasView;
    if (!c) return;
    BkWindowSlot *slot = bk_slot_get(c.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_HOSTED_TAB_SELECTED;
    ev.mods = tab.bkTabToken;
    ev.a = tab.bkTabIndex;
    ev.b = (tab.bkIsSearch ? BK_HTAB_EV_IS_SEARCH : 0u) | (reselected ? BK_HTAB_EV_RESELECTED : 0u);
    ev.timestamp_s = CACurrentMediaTime();
    bk_slot_push_event(slot, ev);
    [c requestDisplayLinkWake:YES];
}

- (void)emitSearchEvent:(uint32_t)evKind text:(NSString *)text active:(BOOL)active {
    BKIOSCanvasView *c = self.canvasView;
    if (!c) return;
    BkWindowSlot *slot = bk_slot_get(c.bkHandle);
    if (!slot) return;
    NSString *s = text ?: @"";
    if (evKind == BK_EV_HOSTED_SEARCH_CHANGED && _hasEmittedSearch &&
        active == _lastSearchActive && [s isEqualToString:(_lastSearchText ?: @"")]) {
        return;
    }
    if (evKind == BK_EV_HOSTED_SEARCH_CHANGED) {
        _hasEmittedSearch = YES;
        _lastSearchText = [s copy];
        _lastSearchActive = active;
        _searchRev = bk_next_text_rev();
    } else if (_searchRev == 0u) {
        _searchRev = bk_next_text_rev();
    }
    NSData *utf8 = [s dataUsingEncoding:NSUTF8StringEncoding];
    BkEvent ev = {0};
    ev.kind = evKind;
    ev.a = active ? 1u : 0u;
    ev.c = _searchRev;
    ev.timestamp_s = CACurrentMediaTime();
    if (utf8.length > 0) {
        ev.text_off = bk_slot_push_text(slot, (const uint8_t *)utf8.bytes, (uint32_t)utf8.length, &ev.text_len);
    }
    bk_slot_push_event(slot, ev);
    [c requestDisplayLinkWake:YES];
}

- (void)syncSearchControllerOnPage:(BKIOSNavPageViewController *)vc
                             level:(const BkHostedNavLevel *)lv
                               cfg:(const BkHostedBarsConfig *)cfg
                           strings:(const uint8_t *)strings
                        stringsLen:(size_t)stringsLen
                 anyExplicitSearch:(BOOL)anyExplicitSearch
                      isFirstLevel:(BOOL)isFirstLevel {
    if (!vc || !lv || !cfg) return;
    BOOL wantSearch = ((lv->pad & BK_HNAV_LV_SEARCHABLE) != 0u) ||
                      (!anyExplicitSearch && isFirstLevel && ((cfg->nav_flags & BK_HNAV_HAS_SEARCH) != 0u));
    if (!wantSearch) {
        if (vc.navigationItem.searchController != nil) {
            vc.navigationItem.searchController = nil;
        }
        vc.bkSearchController = nil;
        return;
    }
    UISearchController *sc = vc.bkSearchController;
    if (!sc) {
        vc.definesPresentationContext = YES;
        sc = [[UISearchController alloc] initWithSearchResultsController:nil];
        sc.obscuresBackgroundDuringPresentation = NO;
        if (@available(iOS 26.0, *)) {
            sc.hidesNavigationBarDuringPresentation = NO;
            vc.navigationItem.preferredSearchBarPlacement = UINavigationItemSearchBarPlacementIntegrated;
            vc.navigationItem.searchBarPlacementAllowsToolbarIntegration = YES;
            vc.navigationItem.searchBarPlacementAllowsExternalIntegration = YES;
        }
        sc.automaticallyShowsCancelButton = YES;
        sc.searchResultsUpdater = self;
        sc.delegate = self;
        sc.searchBar.delegate = self;
        vc.bkSearchController = sc;
    }
    // iOS 26 regression [839339]: attaching navigationItem.searchController on more than one
    // tab makes the other tab's field non-interactive. Retain the controller on the page, but
    // attach it only while this page is the active tab's visible page.
    if ([self pageShouldOwnSearchAttachment:vc]) {
        if (vc.navigationItem.searchController != sc) vc.navigationItem.searchController = sc;
    } else if (vc.navigationItem.searchController == sc) {
        vc.navigationItem.searchController = nil;
    }

    BOOL hidesOnScroll = (cfg->nav_flags & BK_HNAV_SEARCH_HIDES_ON_SCROLL) != 0u;
    if (vc.navigationItem.hidesSearchBarWhenScrolling != hidesOnScroll) {
        vc.navigationItem.hidesSearchBarWhenScrolling = hidesOnScroll;
    }
    BOOL isLight = (cfg->nav_flags & BK_HNAV_LIGHT_MODE) != 0u;
    UIUserInterfaceStyle uiStyle = isLight ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    if (sc.overrideUserInterfaceStyle != uiStyle) {
        sc.overrideUserInterfaceStyle = uiStyle;
    }
    if (cfg->search_ph_len == 0) {
        if (![sc.searchBar.placeholder isEqualToString:@"Search"]) {
            sc.searchBar.placeholder = @"Search";
        }
    } else if ((size_t)cfg->search_ph_off + (size_t)cfg->search_ph_len <= stringsLen) {
        NSString *curPh = sc.searchBar.placeholder ?: @"";
        if (curPh.length != cfg->search_ph_len ||
            memcmp(curPh.UTF8String ?: "", strings + cfg->search_ph_off, cfg->search_ph_len) != 0) {
            NSString *ph = bk_hosted_str(strings, stringsLen, cfg->search_ph_off, cfg->search_ph_len);
            sc.searchBar.placeholder = ph.length > 0 ? ph : @"Search";
        }
    }
    NSString *q = bk_hosted_str(strings, stringsLen, cfg->search_text_off, cfg->search_text_len);
    NSString *curSearch = sc.searchBar.text ?: @"";
    BOOL hasMarked = (sc.searchBar.searchTextField.markedTextRange != nil);
    BOOL forceSearch = (cfg->nav_flags & BK_HNAV_SEARCH_FORCE_TEXT) != 0u;
    uint32_t appSearchRev = cfg->search_rev & BK_NTF_POLL_REV_MASK;
    BOOL searchFocused = sc.searchBar.searchTextField.isFirstResponder;
    BOOL shouldWriteSearch = bk_should_apply_app_text(NO, forceSearch, hasMarked, searchFocused,
                                                      appSearchRev, _searchRev, q, curSearch);
    if (shouldWriteSearch) {
        vc.bkSuppressSearchEvent = YES;
        bk_set_uitextinput_preserving_caret(sc.searchBar.searchTextField, curSearch, q, ^(NSString *t) {
            sc.searchBar.text = t;
        });
        _lastSearchText = [q copy];
        vc.bkSuppressSearchEvent = NO;
    }
    if ((cfg->nav_flags & BK_HNAV_SEARCH_ACTIVE) != 0u && !sc.isActive) {
        UISearchController *actSc = sc;
        bk_after_frame(^{
            if (!actSc.isActive) {
                actSc.active = YES;
            }
        });
    }
}

// UISearchResultsUpdating & UISearchBarDelegate & UISearchControllerDelegate
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    UINavigationController *nav = [self activeNavController];
    for (UIViewController *vc in nav.viewControllers) {
        if ([vc isKindOfClass:[BKIOSNavPageViewController class]]) {
            BKIOSNavPageViewController *pvc = (BKIOSNavPageViewController *)vc;
            if (pvc.bkSearchController == searchController && pvc.bkSuppressSearchEvent) return;
        }
    }
    BKIOSSplitHolder *sh = [self activeSplitHolder];
    if (sh && sh.primaryNav) {
        for (UIViewController *vc in sh.primaryNav.viewControllers) {
            if ([vc isKindOfClass:[BKIOSNavPageViewController class]]) {
                BKIOSNavPageViewController *pvc = (BKIOSNavPageViewController *)vc;
                if (pvc.bkSearchController == searchController && pvc.bkSuppressSearchEvent) return;
            }
        }
    }
    [self emitSearchEvent:BK_EV_HOSTED_SEARCH_CHANGED
                     text:(searchController.searchBar.text ?: @"")
                   active:searchController.isActive];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [self emitSearchEvent:BK_EV_HOSTED_SEARCH_SUBMITTED text:(searchBar.text ?: @"") active:YES];
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    // Canonical cancel is emitted once from didDismissSearchController (empty text, inactive).
    (void)searchBar;
    [self.canvasView requestDisplayLinkWake:YES];
}

- (void)willDismissSearchController:(UISearchController *)searchController {
    (void)searchController;
    [self.canvasView requestDisplayLinkWake:YES];
}

- (void)didDismissSearchController:(UISearchController *)searchController {
    (void)searchController;
    // Single canonical cancel event: empty text, inactive. Never resurrect stale query text.
    [self emitSearchEvent:BK_EV_HOSTED_SEARCH_CHANGED text:@"" active:NO];
}

/// Only the active tab's visible page may own `navigationItem.searchController`.
- (BOOL)pageShouldOwnSearchAttachment:(BKIOSNavPageViewController *)vc {
    if (!vc) return NO;
    UINavigationController *nav = vc.navigationController;
    if (!nav) return NO;
    BKIOSSplitHolder *h = [self activeSplitHolder];
    if (h) {
        if (nav == h.primaryNav) {
            return vc == nav.topViewController && (!h.splitVC.isCollapsed || !h.lastShowSecondary);
        }
        if (nav == h.secondaryNav) return NO;
    }
    UINavigationController *activeNav = [self activeNavController];
    if (!activeNav || nav != activeNav) return NO;
    if (_tabEnabled && _tabController && _currentSelectedTab < _tabSlotVCs.count) {
        BKIOSHostedTabSlotVC *sel = _tabSlotVCs[_currentSelectedTab];
        UINavigationController *slotNav = sel.bkTabNavController ?: _navController;
        if (slotNav && slotNav != nav) return NO;
    }
    return vc == nav.topViewController;
}

- (void)reattachActiveSearchController {
    NSMutableArray<UINavigationController *> *navs = [NSMutableArray array];
    if (_navController) [navs addObject:_navController];
    for (BKIOSHostedTabSlotVC *slot in _tabSlotVCs) {
        if (slot.bkTabNavController && ![navs containsObject:slot.bkTabNavController]) [navs addObject:slot.bkTabNavController];
    }
    if (_rootSplitHolder) {
        if (_rootSplitHolder.primaryNav && ![navs containsObject:_rootSplitHolder.primaryNav]) [navs addObject:_rootSplitHolder.primaryNav];
        if (_rootSplitHolder.secondaryNav && ![navs containsObject:_rootSplitHolder.secondaryNav]) [navs addObject:_rootSplitHolder.secondaryNav];
    }
    for (BKIOSHostedTabSlotVC *slot in _tabSlotVCs) {
        BKIOSSplitHolder *sh = slot.bkSplitHolder;
        if (!sh) continue;
        if (sh.primaryNav && ![navs containsObject:sh.primaryNav]) [navs addObject:sh.primaryNav];
        if (sh.secondaryNav && ![navs containsObject:sh.secondaryNav]) [navs addObject:sh.secondaryNav];
    }
    for (UINavigationController *nav in navs) {
        for (UIViewController *vc in nav.viewControllers) {
            if (![vc isKindOfClass:[BKIOSNavPageViewController class]]) continue;
            BKIOSNavPageViewController *pvc = (BKIOSNavPageViewController *)vc;
            UISearchController *sc = pvc.bkSearchController;
            if (!sc) continue;
            BOOL own = [self pageShouldOwnSearchAttachment:pvc];
            if (own) {
                if (pvc.navigationItem.searchController != sc) pvc.navigationItem.searchController = sc;
            } else if (pvc.navigationItem.searchController == sc) {
                pvc.navigationItem.searchController = nil;
            }
        }
        if (@available(iOS 26.0, *)) {
            BOOL hide = nav.topViewController.navigationItem.searchController == nil;
            if (nav.toolbarHidden != hide) [nav setToolbarHidden:hide animated:NO];
            if (!hide) nav.toolbar.accessibilityElementsHidden = NO;
        }
    }
}

static UIMenu *bk_build_uimenu_range(const BkContextMenuItem *items, size_t count, size_t *ioIdx,
                                     NSString *menuTitle, UIImage *menuImage,
                                     const uint8_t *strings, size_t stringsLen,
                                     void (^onPick)(uint32_t itemId)) {
    NSMutableArray<UIMenuElement *> *topElements = [NSMutableArray array];
    NSMutableArray<UIMenuElement *> *curGroup = [NSMutableArray array];

    while (*ioIdx < count) {
        const BkContextMenuItem *it = &items[*ioIdx];
        (*ioIdx)++;
        if ((it->flags & 64u) != 0u) {
            break; // End current submenu
        }
        if ((it->flags & 1u) != 0u) {
            if (curGroup.count > 0) {
                [topElements addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:[curGroup copy]]];
                [curGroup removeAllObjects];
            }
            continue;
        }
        NSString *raw = bk_hosted_str(strings, stringsLen, it->title_off, it->title_len);
        NSString *title = raw;
        NSString *sym = nil;
        if ((it->flags & 16u) != 0u) {
            NSRange tabR = [raw rangeOfString:@"\t"];
            if (tabR.location != NSNotFound) {
                title = [raw substringToIndex:tabR.location];
                sym = [raw substringFromIndex:tabR.location + 1];
            }
        }
        UIImage *img = (sym.length > 0) ? [UIImage systemImageNamed:sym] : nil;
        if ((it->flags & 32u) != 0u) {
            UIMenu *sub = bk_build_uimenu_range(items, count, ioIdx, title ?: @"", img, strings, stringsLen, onPick);
            [curGroup addObject:sub];
            continue;
        }
        uint32_t itemId = it->item_id;
        UIAction *act = [UIAction actionWithTitle:(title ?: @"") image:img identifier:nil handler:^(__kindof UIAction *a) {
            (void)a;
            if (onPick) onPick(itemId);
        }];
        if ((it->flags & 4u) != 0u) act.state = UIMenuElementStateOn;
        UIMenuElementAttributes attrs = 0;
        if ((it->flags & 2u) != 0u) attrs |= UIMenuElementAttributesDisabled;
        if ((it->flags & 8u) != 0u) attrs |= UIMenuElementAttributesDestructive;
        act.attributes = attrs;
        [curGroup addObject:act];
    }
    if (curGroup.count > 0) {
        if (topElements.count > 0) {
            [topElements addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:[curGroup copy]]];
        } else {
            [topElements addObjectsFromArray:curGroup];
        }
    }
    return [UIMenu menuWithTitle:(menuTitle ?: @"") image:menuImage identifier:nil options:0 children:topElements];
}

- (UIMenu *)buildMenuFromItems:(const BkContextMenuItem *)items
                         count:(size_t)count
                       strings:(const uint8_t *)strings
                    stringsLen:(size_t)stringsLen
                     surfaceId:(uint32_t)surfaceId {
    __weak typeof(self) weakSelf = self;
    size_t idx = 0;
    return bk_build_uimenu_range(items, count, &idx, @"", nil, strings, stringsLen, ^(uint32_t itemId) {
        [weakSelf emitNavAction:itemId kind:1u surfaceId:surfaceId];
    });
}

/// The tabs of a page, in place of its title in the bar (`Page.tabs`). nil when the level has none.
- (UISegmentedControl *)tabsForNavItem:(UINavigationItem *)ni button:(const BkHostedBarButton *)b
                              menuItems:(const BkContextMenuItem *)items menuItemCount:(size_t)itemCount
                                strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen
                              surfaceId:(uint32_t)surfaceId {
    if (!b || b->menu_count == 0u || (size_t)b->menu_off + (size_t)b->menu_count > itemCount) return nil;
    items += b->menu_off;
    uint64_t key = bk_hash_bytes_acc(14695981039346656037ULL, &surfaceId, sizeof(surfaceId));
    NSInteger chosen = UISegmentedControlNoSegment;
    for (uint32_t i = 0; i < b->menu_count; i++) {
        if ((items[i].flags & 4u) != 0u) chosen = (NSInteger)i;
        uint32_t shape[2] = { items[i].item_id, items[i].title_len };
        key = bk_hash_bytes_acc(key, shape, sizeof(shape));
        if ((size_t)items[i].title_off + items[i].title_len <= stringsLen) key = bk_hash_bytes_acc(key, strings + items[i].title_off, items[i].title_len);
    }
    BKIOSNavTabs *tabs = [ni.titleView isKindOfClass:BKIOSNavTabs.class] ? (BKIOSNavTabs *)ni.titleView : nil;
    if (!tabs || tabs.bkKey != key) {
        tabs = [[BKIOSNavTabs alloc] init];
        NSMutableArray<NSNumber *> *ids = [NSMutableArray arrayWithCapacity:b->menu_count];
        for (uint32_t i = 0; i < b->menu_count; i++) {
            // "Files\tfolder", as in a menu
            NSArray<NSString *> *face = [bk_hosted_str(strings, stringsLen, items[i].title_off, items[i].title_len) componentsSeparatedByString:@"\t"];
            NSString *name = face.firstObject ?: @"";
            UIImage *img = (items[i].flags & 16u) != 0u && face.count > 1u ? [[UIImage systemImageNamed:face[1]] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] : nil;
            img.accessibilityLabel = name;
            if (img) [tabs insertSegmentWithImage:img atIndex:i animated:NO];
            else [tabs insertSegmentWithTitle:name atIndex:i animated:NO];
            [ids addObject:@(items[i].item_id)];
        }
        __weak typeof(self) weakSelf = self;
        [tabs addAction:[UIAction actionWithHandler:^(__kindof UIAction *a) {
            BKIOSNavTabs *from = [a.sender isKindOfClass:BKIOSNavTabs.class] ? a.sender : nil;
            BKIOSHostedBarsManager *me = weakSelf;
            BkWindowSlot *slot = me ? bk_slot_get(me.canvasView.bkHandle) : NULL;
            NSInteger at = from.selectedSegmentIndex;
            if (!slot || at < 0 || (NSUInteger)at >= ids.count) return;
            [me emitNavAction:ids[(NSUInteger)at].unsignedIntValue kind:1u surfaceId:surfaceId];
            from.bkPickEvent = slot->ev_pushed;
        }] forControlEvents:UIControlEventValueChanged];
        tabs.bkKey = key;
    }
    // The app hasn't heard of the last pick yet, so what it says is older
    if (tabs.selectedSegmentIndex != chosen && !bk_event_is_unread(bk_slot_get(self.canvasView.bkHandle), tabs.bkPickEvent)) tabs.selectedSegmentIndex = chosen;
    return tabs;
}

- (void)configureNavItem:(UINavigationItem *)ni
               hashInOut:(uint64_t *)hashInOut
                   level:(const BkHostedNavLevel *)lv
                 buttons:(const BkHostedBarButton *)buttons buttonCount:(size_t)btnCount
               menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
                 strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen
               surfaceId:(uint32_t)surfaceId {
    // Hash content and lengths ONLY (never string-arena offsets!) so changing any title length
    // never invalidates unrelated levels or needlessly rebuilds UIBarButtonItems.
    uint64_t h = 14695981039346656037ULL;
    const BkHostedBarButton *tabsButton = NULL;
    uint32_t lvShape[5] = { lv->title_len, lv->subtitle_len, lv->back_title_len, lv->large_title_mode, lv->btn_count };
    h = bk_hash_bytes_acc(h, lvShape, sizeof(lvShape));
    if (lv->title_len > 0 && (size_t)lv->title_off + lv->title_len <= stringsLen)
        h = bk_hash_bytes_acc(h, strings + lv->title_off, lv->title_len);
    if (lv->subtitle_len > 0 && (size_t)lv->subtitle_off + lv->subtitle_len <= stringsLen)
        h = bk_hash_bytes_acc(h, strings + lv->subtitle_off, lv->subtitle_len);
    if (lv->back_title_len > 0 && (size_t)lv->back_title_off + lv->back_title_len <= stringsLen)
        h = bk_hash_bytes_acc(h, strings + lv->back_title_off, lv->back_title_len);
    for (uint32_t i = 0; i < lv->btn_count; i++) {
        size_t bi = (size_t)lv->btn_off + (size_t)i;
        if (bi >= btnCount) break;
        const BkHostedBarButton *b = &buttons[bi];
        if ((b->flags & BK_HNAV_BTN_TABS) != 0u) {
            tabsButton = b; // they are kept in step on their own, so a pick doesn't make the whole bar anew
            continue;
        }
        uint32_t bShape[5] = { b->action_id, b->flags, b->title_len, b->symbol_len, b->menu_count };
        h = bk_hash_bytes_acc(h, bShape, sizeof(bShape));
        float bTint[4] = { b->tint_r, b->tint_g, b->tint_b, b->tint_a };
        h = bk_hash_bytes_acc(h, bTint, sizeof(bTint));
        if (b->title_len > 0 && (size_t)b->title_off + b->title_len <= stringsLen)
            h = bk_hash_bytes_acc(h, strings + b->title_off, b->title_len);
        if (b->symbol_len > 0 && (size_t)b->symbol_off + b->symbol_len <= stringsLen)
            h = bk_hash_bytes_acc(h, strings + b->symbol_off, b->symbol_len);
        for (uint32_t m = 0; m < b->menu_count; m++) {
            size_t mi = (size_t)b->menu_off + (size_t)m;
            if (mi >= menuItemCount) break;
            uint32_t mShape[3] = { menuItems[mi].item_id, menuItems[mi].flags, menuItems[mi].title_len };
            h = bk_hash_bytes_acc(h, mShape, sizeof(mShape));
            if (menuItems[mi].title_len > 0 && (size_t)menuItems[mi].title_off + menuItems[mi].title_len <= stringsLen)
                h = bk_hash_bytes_acc(h, strings + menuItems[mi].title_off, menuItems[mi].title_len);
        }
    }
    UISegmentedControl *tabs = [self tabsForNavItem:ni button:tabsButton menuItems:menuItems menuItemCount:menuItemCount
                                            strings:strings stringsLen:stringsLen surfaceId:surfaceId];
    if (ni.titleView != tabs) ni.titleView = tabs;
    if (hashInOut && *hashInOut == h) return;
    if (hashInOut) *hashInOut = h;

    ni.title = bk_hosted_str(strings, stringsLen, lv->title_off, lv->title_len);
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) {
        NSString *sub = bk_hosted_str(strings, stringsLen, lv->subtitle_off, lv->subtitle_len);
        ni.subtitle = (sub.length > 0) ? sub : nil;
    }
#endif
    NSString *bt = bk_hosted_str(strings, stringsLen, lv->back_title_off, lv->back_title_len);
    if (bt.length > 0) {
        ni.backButtonTitle = bt;
        ni.backButtonDisplayMode = UINavigationItemBackButtonDisplayModeDefault;
    } else {
        ni.backButtonTitle = nil;
        ni.backButtonDisplayMode = UINavigationItemBackButtonDisplayModeMinimal;
    }

    if (lv->large_title_mode == BK_HNAV_LARGE_ALWAYS) {
        ni.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    } else if (lv->large_title_mode == BK_HNAV_LARGE_NEVER) {
        ni.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    } else {
        ni.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAutomatic;
    }

    NSMutableArray<UIBarButtonItem *> *leftItems = [NSMutableArray array];
    NSMutableArray<UIBarButtonItem *> *rightItems = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;

    for (uint32_t i = 0; i < lv->btn_count; i++) {
        size_t bi = (size_t)lv->btn_off + (size_t)i;
        if (bi >= btnCount) break;
        const BkHostedBarButton *b = &buttons[bi];
        if (b == tabsButton) continue;
        NSString *bTitle = bk_hosted_str(strings, stringsLen, b->title_off, b->title_len);
        NSString *bSym = bk_hosted_str(strings, stringsLen, b->symbol_off, b->symbol_len);
        UIImage *img = (bSym.length > 0) ? [UIImage systemImageNamed:bSym] : nil;

        UIBarButtonItem *item = nil;
        if ((b->flags & BK_HNAV_BTN_HAS_MENU) != 0u && b->menu_count > 0 &&
            (size_t)b->menu_off + (size_t)b->menu_count <= menuItemCount) {
            UIMenu *menu = [self buildMenuFromItems:(menuItems + b->menu_off) count:b->menu_count strings:strings stringsLen:stringsLen surfaceId:surfaceId];
            if (img) {
                item = [[UIBarButtonItem alloc] initWithImage:img menu:menu];
                if (bTitle.length > 0) item.accessibilityLabel = bTitle;
            } else {
                item = [[UIBarButtonItem alloc] initWithTitle:(bTitle.length > 0 ? bTitle : @"Menu") menu:menu];
            }
        } else {
            uint32_t actId = b->action_id;
            UIAction *act = [UIAction actionWithTitle:(bTitle.length > 0 ? bTitle : @"") image:img identifier:nil handler:^(__kindof UIAction *a) {
                (void)a;
                [weakSelf emitNavAction:actId kind:0u surfaceId:surfaceId];
            }];
            item = [[UIBarButtonItem alloc] initWithPrimaryAction:act];
            if (img && bTitle.length > 0) {
                item.accessibilityLabel = bTitle;
            }
        }
        if (!item.title.length) item.title = bTitle.length ? bTitle : (img.accessibilityLabel ?: (bSym.length ? bSym : @"Action"));
        if ((b->flags & BK_HNAV_BTN_HAS_TINT) != 0u) {
            item.tintColor = [UIColor colorWithRed:b->tint_r green:b->tint_g blue:b->tint_b alpha:b->tint_a];
        }
        if ((b->flags & BK_HNAV_BTN_DISABLED) != 0u) {
            item.enabled = NO;
        }
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
        if (@available(iOS 26.0, *)) {
            if ((b->flags & BK_HNAV_BTN_PROMINENT) != 0u) {
                item.style = UIBarButtonItemStyleProminent;
            }
        }
#endif
        if ((b->flags & BK_HNAV_BTN_TRAILING) != 0u) {
            [rightItems addObject:item];
        } else {
            [leftItems addObject:item];
        }
    }

    ni.leftItemsSupplementBackButton = (leftItems.count > 0);
    ni.leftBarButtonItems = leftItems.count > 0 ? leftItems : nil;
    // UIKit places rightBarButtonItems right-to-left; reverse so Blood's left-to-right order matches visually!
    if (rightItems.count > 1) {
        ni.rightBarButtonItems = [[rightItems reverseObjectEnumerator] allObjects];
    } else {
        ni.rightBarButtonItems = rightItems.count > 0 ? rightItems : nil;
    }
}

- (void)configureNavPage:(BKIOSNavPageViewController *)vc
                   level:(const BkHostedNavLevel *)lv
                 buttons:(const BkHostedBarButton *)buttons buttonCount:(size_t)btnCount
               menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
                 strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    uint64_t h = vc.bkLastNavHash;
    uint32_t sid = vc.bkSurfaceCanvas ? vc.bkSurfaceCanvas.bkSurfaceId : 0u;
    [self configureNavItem:vc.navigationItem
                 hashInOut:&h
                     level:lv
                   buttons:buttons buttonCount:btnCount
                 menuItems:menuItems menuItemCount:menuItemCount
                   strings:strings stringsLen:stringsLen
                 surfaceId:sid];
    vc.bkLastNavHash = h;
    vc.bkLargeTitleMode = lv->large_title_mode;
}

- (void)syncSheetNavBar:(BKIOSHostedSheetVC *)svc
                    cfg:(const BkHostedBarsConfig *)cfg
                 levels:(const BkHostedNavLevel *)levels levelCount:(size_t)levelCount
                buttons:(const BkHostedBarButton *)buttons buttonCount:(size_t)btnCount
              menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
                strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    if (!svc || !svc.bkSheetNav || !cfg) return;
    UINavigationController *nav = svc.bkSheetNav;
    BOOL wantNav = (cfg->nav_flags & BK_HNAV_ENABLED) != 0u && levelCount > 0;
    BOOL navHidden = !wantNav || ((cfg->nav_flags & BK_HNAV_HIDDEN) != 0u);
    svc.bkHasNavBar = wantNav && !navHidden;
    if (nav.navigationBarHidden != navHidden) {
        [nav setNavigationBarHidden:navHidden animated:NO];
    }
    if (!wantNav) return;
    [self applyNavAppearance:nav cfg:cfg];
    uint64_t h = svc.bkLastNavHash;
    uint32_t sid = svc.bkSurfaceCanvas ? svc.bkSurfaceCanvas.bkSurfaceId : 0u;
    [self configureNavItem:svc.navigationItem
                 hashInOut:&h
                     level:&levels[0]
                   buttons:buttons buttonCount:btnCount
                 menuItems:menuItems menuItemCount:menuItemCount
                   strings:strings stringsLen:stringsLen
                 surfaceId:sid];
    svc.bkLastNavHash = h;
}
