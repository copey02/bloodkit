
// ----------------------------------------------------------------------------
// Hosted Two-Column UISplitViewController (Open iPhone Duo / iPad)
// ----------------------------------------------------------------------------

/// What `bk_ios_split_set_secondary_zoom` said last, in points of the window. The next sync of the split view takes it.
static struct { uint64_t handle; uint32_t sourceId; CGRect rect; CGFloat cornerRadius; } bk_split_zoom;

/// The part of a page beside the sidebar. The page itself goes on below the sidebar, and a zoom that lines up with all of it goes
/// sideways by the width of the sidebar.
static CGRect bk_split_beside_sidebar(UIViewController *page) {
    UIView *view = page.viewIfLoaded;
    if (!view.window) return CGRectNull;
    UIEdgeInsets safe = view.safeAreaInsets, screen = view.window.safeAreaInsets;
    CGFloat left = fmax(0.0, safe.left - screen.left), right = fmax(0.0, safe.right - screen.right);
    if (left + right < 1.0 || left + right >= view.bounds.size.width) return CGRectNull;
    return UIEdgeInsetsInsetRect(view.bounds, UIEdgeInsetsMake(0.0, left, 0.0, right));
}

/// Where the page on top of the second column zooms out of, on the page below it. Nil if that can't be seen, or lies in the list
/// of the first column: UIKit moves the whole page that it zooms out of, and the list would jump while it is being used.
- (BKIOSZoomHandle *)splitZoomFrom:(UIViewController *)below holder:(BKIOSSplitHolder *)holder {
    if (bk_split_zoom.handle != self.canvasView.bkHandle || CGRectIsEmpty(bk_split_zoom.rect)) return nil;
    BkIOSSplitLayout panes;
    [self fillIOSSplitLayout:&panes];
    CGFloat w = self.canvasView.bounds.size.width;
    BOOL rtl = holder.splitVC.view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat primaryX = rtl ? w - panes.primary_w : 0.0, secondaryX = rtl ? 0.0 : w - panes.secondary_w;
    CGFloat mid = CGRectGetMidX(bk_split_zoom.rect);
    if (panes.primary_visible && mid >= primaryX && mid < primaryX + panes.primary_w) return nil;
    BKIOSCanvasView *canvas = [below isKindOfClass:BKIOSNavPageViewController.class] ? ((BKIOSNavPageViewController *)below).bkSurfaceCanvas : nil;
    if (!canvas.window) return nil;
    BKIOSZoomHandle *zh = [BKIOSZoomHandle new];
    zh.sourceCanvas = canvas;
    zh.sourceId = bk_split_zoom.sourceId;
    zh.liveRect = zh.lastCfgRect = CGRectOffset(bk_split_zoom.rect, -secondaryX, 0.0);
    zh.cornerRadius = fmax(0.0, bk_split_zoom.cornerRadius);
    zh.sourceVisible = YES;
    zh.alignRect = bk_split_beside_sidebar(below);
    zh.hasAlignRect = !CGRectIsNull(zh.alignRect);
    zh.dimmingAlpha = -1.0f;
    return zh;
}

- (void)syncSplitColumnNav:(UINavigationController *)colNav
                    holder:(BKIOSSplitHolder *)holder
                    column:(uint32_t)col
                       cfg:(const BkIOSSplitConfig *)cfg
                    levels:(const BkHostedNavLevel *)levels
                levelCount:(size_t)levelCount
                   buttons:(const BkHostedBarButton *)buttons buttonCount:(size_t)btnCount
                 menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
                   strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    if (!colNav || !holder || levelCount == 0) return;

    BOOL isLight = (cfg->flags & BK_ISPLIT_LIGHT_MODE) != 0u;
    UIUserInterfaceStyle uiStyle = isLight ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    bk_apply_nav_user_interface_style(colNav, uiStyle);
    BOOL prefLarge = (col == BK_ISPLIT_COL_PRIMARY)
        ? ((cfg->flags & BK_ISPLIT_PRIMARY_PREF_LARGE) != 0u)
        : ((cfg->flags & BK_ISPLIT_SECONDARY_PREF_LARGE) != 0u);
    if (colNav.navigationBar.prefersLargeTitles != prefLarge) {
        colNav.navigationBar.prefersLargeTitles = prefLarge;
    }
    if ((cfg->flags & BK_ISPLIT_HAS_TINT) != 0u) {
        colNav.navigationBar.tintColor = [UIColor colorWithRed:cfg->tint_r green:cfg->tint_g blue:cfg->tint_b alpha:cfg->tint_a];
    } else {
        colNav.navigationBar.tintColor = nil;
    }

    // Build a small BkHostedBarsConfig view for search controller reuse on Primary column
    BkHostedBarsConfig sCfg = {0};
    if (col == BK_ISPLIT_COL_PRIMARY && (cfg->flags & BK_ISPLIT_PRIMARY_SEARCH) != 0u) {
        sCfg.nav_flags = BK_HNAV_ENABLED | BK_HNAV_HAS_SEARCH | (isLight ? BK_HNAV_LIGHT_MODE : 0u);
        // In portrait overlay mode (open Duo / iPad), SwiftUI slides the sidebar in with its search
        // field visible rather than collapsed on scroll.
        if ((cfg->flags & BK_ISPLIT_SEARCH_HIDES_SCROLL) != 0u && ![holder sidebarIsOverPage]) {
            sCfg.nav_flags |= BK_HNAV_SEARCH_HIDES_ON_SCROLL;
        }
        if ((cfg->flags & BK_ISPLIT_SEARCH_FORCE_TEXT) != 0u) sCfg.nav_flags |= BK_HNAV_SEARCH_FORCE_TEXT;
        sCfg.search_ph_off = cfg->search_ph_off;
        sCfg.search_ph_len = cfg->search_ph_len;
        sCfg.search_text_off = cfg->search_text_off;
        sCfg.search_text_len = cfg->search_text_len;
        sCfg.search_rev = cfg->search_rev;
    } else {
        sCfg.nav_flags = BK_HNAV_ENABLED | (isLight ? BK_HNAV_LIGHT_MODE : 0u);
    }

    NSArray<BKIOSNavPageViewController *> *curVCs = [self ownPagesInNav:colNav];
    size_t curN = curVCs.count;
    BOOL anim = !bk_reduce_motion_enabled() && curN > 0;
    BOOL secondaryPushedOnPrimary = (col == BK_ISPLIT_COL_PRIMARY) && holder.splitVC.isCollapsed &&
                                    [colNav.viewControllers containsObject:holder.secondaryNav];

    BOOL anyExplicitSearch = NO;
    for (size_t i = 0; i < levelCount; i++) {
        if ((levels[i].pad & BK_HNAV_LV_SEARCHABLE) != 0u) { anyExplicitSearch = YES; break; }
    }

    size_t shared = curN < levelCount ? curN : levelCount;
    for (size_t i = 0; i < shared; i++) {
        BKIOSNavPageViewController *pvc = curVCs[i];
        [self configureNavPage:pvc level:&levels[i]
                       buttons:buttons buttonCount:btnCount
                     menuItems:menuItems menuItemCount:menuItemCount
                       strings:strings stringsLen:stringsLen];
        [self syncSearchControllerOnPage:pvc level:&levels[i] cfg:&sCfg
                                 strings:strings stringsLen:stringsLen
                       anyExplicitSearch:anyExplicitSearch isFirstLevel:(i == 0)];
    }
    BOOL pushedOn = col == BK_ISPLIT_COL_SECONDARY && levelCount > 1;
    if (pushedOn && shared == levelCount && curVCs[levelCount - 1].bkZoomHandle.sourceCanvas) {
        // The page can be pulled down at any time, and goes back to where its row is by then
        BKIOSZoomHandle *known = curVCs[levelCount - 1].bkZoomHandle, *now = [self splitZoomFrom:curVCs[levelCount - 2] holder:holder];
        if (now && now.sourceCanvas == known.sourceCanvas) {
            [known.sourceCanvas syncZoomHandle:known sourceId:now.sourceId rect:now.liveRect cornerRadius:now.cornerRadius
                                      hasAlign:now.hasAlignRect alignRect:now.alignRect dismissDisabled:NO];
        }
        // The sidebar may have come or gone since the push
        if (!colNav.transitionCoordinator) {
            known.alignRect = bk_split_beside_sidebar(curVCs[levelCount - 1]);
            known.hasAlignRect = !CGRectIsNull(known.alignRect);
        }
    }

    // While collapsed and UIKit has pushed secondaryNav onto primaryNav, don't mutate primaryNav's stack.
    // UIKit adds a page to a column that itself slides only when the slide is over.
    BOOL slidesItself = col == BK_ISPLIT_COL_SECONDARY && curN > 0 && holder.splitVC.isCollapsed && holder.primaryNav.transitionCoordinator;
    [self tellPopsOf:colNav];
    if (secondaryPushedOnPrimary || slidesItself || [self mustWait:colNav toShow:levelCount of:curN]) return;

    NSArray<UIViewController *> *pend = (col == BK_ISPLIT_COL_PRIMARY) ? holder.primaryPending : holder.secondaryPending;
    if (levelCount > curN && !pend) {
        NSMutableArray<UIViewController *> *nextVCs = [curVCs mutableCopy];
        for (size_t i = curN; i < levelCount; i++) {
            BKIOSNavPageViewController *pvc = [self makeNavPageAtLevel:(uint32_t)i multiSurface:YES];
            [self configureNavPage:pvc level:&levels[i]
                           buttons:buttons buttonCount:btnCount
                         menuItems:menuItems menuItemCount:menuItemCount
                           strings:strings stringsLen:stringsLen];
            [self syncSearchControllerOnPage:pvc level:&levels[i] cfg:&sCfg
                                     strings:strings stringsLen:stringsLen
                           anyExplicitSearch:anyExplicitSearch isFirstLevel:(i == 0)];
            if (colNav.view.bounds.size.width > 1.0 && colNav.view.bounds.size.height > 1.0) {
                pvc.view.frame = colNav.view.bounds;
            }
            if (pushedOn && i == levelCount - 1) pvc.bkZoomHandle = [self splitZoomFrom:nextVCs.lastObject holder:holder];
            [nextVCs addObject:pvc];
        }
        uint32_t targetDepth = (uint32_t)(levelCount - 1);
        if (curN == 0) {
            // Initial root setup: attach synchronously so splitVC lays out frame 0 cleanly
            _suppressPopEvent = YES;
            bk_own(colNav).bkAppDepth = targetDepth;
            [colNav setViewControllers:nextVCs animated:NO];
            _suppressPopEvent = NO;
            if (colNav.viewIfLoaded.window) {
                // A new page beside the list: its first frame has the large title and the insets that go with it.
                if (prefLarge) [colNav.navigationBar sizeToFit];
                [colNav.view layoutIfNeeded];
            }
        } else {
            if (col == BK_ISPLIT_COL_PRIMARY) holder.primaryPending = nextVCs;
            else holder.secondaryPending = nextVCs;
            NSArray<UIViewController *> *pushVCs = [nextVCs copy];
            __weak typeof(self) weakSelf = self;
            __weak BKIOSSplitHolder *weakH = holder;
            __weak UINavigationController *weakNav = colNav;
            bk_after_frame(^{
                BKIOSHostedBarsManager *s = weakSelf;
                BKIOSSplitHolder *h = weakH;
                UINavigationController *n = weakNav;
                if (!s || !h || !n) return;
                UIViewController *topPush = pushVCs.lastObject;
                if ([topPush isKindOfClass:[BKIOSNavPageViewController class]]) {
                    BKIOSNavPageViewController *zp = (BKIOSNavPageViewController *)topPush;
                    if (zp.bkSurfaceCanvas && !zp.bkSurfaceCanvas.bkHasPresentedFrame && s.canvasView) {
                        [s.canvasView runPreTransitionDrawPass];
                    }
                }
                if (col == BK_ISPLIT_COL_PRIMARY) h.primaryPending = nil;
                else h.secondaryPending = nil;
                s.suppressPopEvent = YES;
                bk_own(n).bkAppDepth = targetDepth;
                if (pushVCs.count == n.viewControllers.count + 1) {
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 180000
                    if (@available(iOS 18.0, *)) {
                        BKIOSZoomHandle *zoom = [topPush isKindOfClass:BKIOSNavPageViewController.class] ? ((BKIOSNavPageViewController *)topPush).bkZoomHandle : nil;
                        if (zoom.sourceCanvas.window) {
                            [zoom.sourceCanvas registerOutgoingZoom:zoom];
                            topPush.preferredTransition = [zoom.sourceCanvas makeZoomTransitionForHandle:zoom];
                        }
                    }
#endif
                    [n pushViewController:topPush animated:anim];
                } else {
                    [n setViewControllers:pushVCs animated:NO]; // see the same in syncWithConfig
                }
                s.suppressPopEvent = NO;
            });
        }
    } else if (levelCount < curN) {
        uint32_t targetDepth = (uint32_t)(levelCount - 1);
        UIViewController *toVC = curVCs[levelCount - 1];
        __weak typeof(self) weakSelf = self;
        __weak UINavigationController *weakNav = colNav;
        bk_after_frame(^{
            BKIOSHostedBarsManager *s = weakSelf;
            UINavigationController *n = weakNav;
            if (!s || !n) return;
            s.suppressPopEvent = YES;
            bk_own(n).bkAppDepth = targetDepth;
            if ([n.viewControllers containsObject:toVC]) {
                [n popToViewController:toVC animated:anim];
            }
            s.suppressPopEvent = NO;
        });
    }
}

- (void)syncIOSSplit:(const BkIOSSplitConfig *)cfg
       primaryLevels:(const BkHostedNavLevel *)primaryLevels primaryCount:(size_t)primaryCount
     secondaryLevels:(const BkHostedNavLevel *)secondaryLevels secondaryCount:(size_t)secondaryCount
             buttons:(const BkHostedBarButton *)buttons buttonCount:(size_t)buttonCount
           menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
             strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    BKIOSCanvasView *canvas = self.canvasView;
    UIViewController *root = self.rootVC;
    if (!canvas || !root || !cfg) return;

    // A deferred tab rebuild also defers its paired split sync on the old selection.
    if (_deferredTabRebuild) return;
    BKIOSHostedTabSlotVC *selSlot = _tabEnabled ? [self activeTabSlotVC] : nil;
    UIViewController *parentVC = selSlot ?: root;
    BOOL enabled = (cfg->flags & BK_ISPLIT_ENABLED) != 0u;

    if (!enabled) {
        BKIOSSplitHolder *oldH = selSlot ? selSlot.bkSplitHolder : _rootSplitHolder;
        if (oldH) {
            if ([self waitForBackBeforeReplacingStack]) return;
            [oldH endSlide];
            [self detachChildVC:oldH.splitVC];
            if (selSlot) selSlot.bkSplitHolder = nil;
            else _rootSplitHolder = nil;
        }
        return;
    }

    _multiSurface = YES;
    // Detach any single-column nav controller on this container so UISplitViewController owns it cleanly
    if (_interactivePopActive) [self cancelDrivenPop];
    else if ([self activeNavController] && [self waitForBackBeforeReplacingStack]) return;
    if (selSlot && selSlot.bkTabNavController) {
        [self detachChildVC:selSlot.bkTabNavController];
        selSlot.bkTabNavController = nil;
    } else if (!selSlot && _navController) {
        [self detachChildVC:_navController];
        _navController = nil;
    }

    BKIOSSplitHolder *holder = selSlot ? selSlot.bkSplitHolder : _rootSplitHolder;
    BOOL newlyBuilt = NO;
    if (!holder) {
        holder = [[BKIOSSplitHolder alloc] init];
        UISplitViewController *svc = [[UISplitViewController alloc] initWithStyle:UISplitViewControllerStyleDoubleColumn];
        svc.delegate = self;
        svc.preferredDisplayMode = UISplitViewControllerDisplayModeOneBesideSecondary;
        svc.preferredSplitBehavior = UISplitViewControllerSplitBehaviorTile;
#if defined(__IPHONE_26_0) && __IPHONE_OS_VERSION_MAX_ALLOWED >= __IPHONE_26_0
        if (@available(iOS 26.0, *)) {
            // Allow OneBesideSecondary tiling at open iPhone Duo portrait widths (~669 pt = 320 + 349)
            // instead of falling back to SecondaryOnly when nested inside UITabBarController.
            svc.minimumSecondaryColumnWidth = 320.0;
        }
#endif
        svc.presentsWithGesture = YES;
        svc.view.backgroundColor = [UIColor clearColor];

        UINavigationController *pNav = [self makeNavControllerMultiSurface:YES];
        UINavigationController *sNav = [self makeNavControllerMultiSurface:YES];
        holder.splitVC = svc;
        holder.primaryNav = pNav;
        holder.secondaryNav = sNav;
        if (selSlot) selSlot.bkSplitHolder = holder;
        else _rootSplitHolder = holder;
        newlyBuilt = YES;
    }

    UISplitViewController *svc = holder.splitVC;
    // A programmatic tab switch reaches here before UIKit shows the tab. Its first frame still
    // asks for the old stack, even if the window has since unfolded.
    if (holder.secondaryPopPending) [self tellPops];
    if (holder.secondaryPopped && bk_event_is_unread(bk_slot_get(canvas.bkHandle), bk_own(holder.secondaryNav).bkPopEvent)) return;
    holder.lastFlags = cfg->flags;
    BOOL isLight = (cfg->flags & BK_ISPLIT_LIGHT_MODE) != 0u;
    UIUserInterfaceStyle uiStyle = isLight ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    if (svc.overrideUserInterfaceStyle != uiStyle) svc.overrideUserInterfaceStyle = uiStyle;
    if ((cfg->flags & BK_ISPLIT_HAS_TINT) != 0u) {
        svc.view.tintColor = [UIColor colorWithRed:cfg->tint_r green:cfg->tint_g blue:cfg->tint_b alpha:cfg->tint_a];
    } else {
        svc.view.tintColor = nil;
    }

    CGFloat frac = (cfg->primary_fraction > 0.05f && cfg->primary_fraction < 0.85f)
        ? (CGFloat)cfg->primary_fraction : UISplitViewControllerAutomaticDimension;
    CGFloat minW = (cfg->primary_min_w > 1.0f)
        ? (CGFloat)cfg->primary_min_w : UISplitViewControllerAutomaticDimension;
    CGFloat maxW = (cfg->primary_max_w > 1.0f)
        ? (CGFloat)cfg->primary_max_w : UISplitViewControllerAutomaticDimension;
    if (fabs(svc.preferredPrimaryColumnWidthFraction - frac) > 0.005) svc.preferredPrimaryColumnWidthFraction = frac;
    if (fabs(svc.minimumPrimaryColumnWidth - minW) > 0.5) svc.minimumPrimaryColumnWidth = minW;
    if (fabs(svc.maximumPrimaryColumnWidth - maxW) > 0.5) svc.maximumPrimaryColumnWidth = maxW;

    UISplitViewControllerDisplayModeButtonVisibility vis = ((cfg->flags & BK_ISPLIT_HIDE_DISPLAY_BTN) != 0u)
        ? UISplitViewControllerDisplayModeButtonVisibilityNever
        : UISplitViewControllerDisplayModeButtonVisibilityAutomatic;
    if (svc.displayModeButtonVisibility != vis) svc.displayModeButtonVisibility = vis;

    // Sync both columns' navigation stacks BEFORE attaching splitVC on initial creation so root VCs exist
    [self syncSplitColumnNav:holder.primaryNav holder:holder column:BK_ISPLIT_COL_PRIMARY
                         cfg:cfg levels:primaryLevels levelCount:primaryCount
                     buttons:buttons buttonCount:buttonCount
                   menuItems:menuItems menuItemCount:menuItemCount
                     strings:strings stringsLen:stringsLen];
    [self renewSecondaryPageOf:holder cfg:cfg];
    [self syncSplitColumnNav:holder.secondaryNav holder:holder column:BK_ISPLIT_COL_SECONDARY
                         cfg:cfg levels:secondaryLevels levelCount:secondaryCount
                     buttons:buttons buttonCount:buttonCount
                   menuItems:menuItems menuItemCount:menuItemCount
                     strings:strings stringsLen:stringsLen];

    if (newlyBuilt) {
        [svc setViewController:holder.primaryNav forColumn:UISplitViewControllerColumnPrimary];
        [svc setViewController:holder.secondaryNav forColumn:UISplitViewControllerColumnSecondary];
        // Pre-size root pages so frame 0 creates & registers their UIScrollViews BEFORE svc enters
        // the view hierarchy (so UIKit honors hidesSearchBarWhenScrolling at launch natively!).
        CGRect initBounds = parentVC.view.bounds;
        if (initBounds.size.width > 1.0 && initBounds.size.height > 1.0) {
            for (BKIOSNavPageViewController *p in [self ownPagesInNav:holder.primaryNav]) {
                p.view.frame = initBounds;
            }
            for (BKIOSNavPageViewController *p in [self ownPagesInNav:holder.secondaryNav]) {
                p.view.frame = initBounds;
            }
        }
    }

    if (_tabEnabled && _tabController) {
        [self attachChildVC:_tabController toParent:root];
    }
    if (newlyBuilt) {
        __weak typeof(self) weakSelf = self;
        __weak UISplitViewController *weakSvc = svc;
        __weak UIViewController *weakParent = parentVC;
        bk_after_frame(^{
            BKIOSHostedBarsManager *s = weakSelf;
            UISplitViewController *sv2 = weakSvc;
            UIViewController *p2 = weakParent;
            if (!s || !sv2 || !p2) return;
            [s attachChildVC:sv2 toParent:p2];
            [s.canvasView requestDisplayLinkWake:YES];
        });
    } else {
        [self attachChildVC:svc toParent:parentVC];
    }

    // Handle programmatic Primary <-> Secondary transitions in compact (collapsed) mode
    BOOL wantSec = (cfg->flags & BK_ISPLIT_SHOW_SECONDARY) != 0u;
    BOOL reveal = wantSec && (cfg->flags & BK_ISPLIT_REVEAL_SECONDARY) != 0u;
    if (svc.isCollapsed) {
        // What was popped comes back as a new page, once there is one.
        BOOL waits = [self mustWait:holder.primaryNav toShow:wantSec ? 2u : 1u of:wantSec ? 1u : 2u] || (wantSec && holder.secondaryPopped);
        if (!holder.hasLastShowSecondary || ((wantSec != holder.lastShowSecondary || reveal) && !waits)) {
            if (!wantSec && holder.hasLastShowSecondary) holder.secondaryPopped = YES;
            holder.hasLastShowSecondary = YES;
            holder.lastShowSecondary = wantSec;
            UISplitViewController *capSvc = svc;
            __weak typeof(self) weakSelf = self;
            __weak BKIOSSplitHolder *weakH = holder;
            bk_after_frame(^{
                BKIOSHostedBarsManager *s = weakSelf;
                BKIOSSplitHolder *h = weakH;
                if (!capSvc.isCollapsed) return;
                if (wantSec && s && h && s.canvasView) {
                    NSArray<BKIOSNavPageViewController *> *secPages = [s ownPagesInNav:h.secondaryNav];
                    BKIOSNavPageViewController *topSec = secPages.lastObject;
                    if (topSec && topSec.bkSurfaceCanvas && !topSec.bkSurfaceCanvas.bkHasPresentedFrame) {
                        [s.canvasView runPreTransitionDrawPass];
                    }
                }
                [capSvc showColumn:(wantSec ? UISplitViewControllerColumnSecondary : UISplitViewControllerColumnPrimary)];
                if (wantSec) [s showLargeTitleOfSecondary:h];
                if (s && h) [s noteSecondaryOf:h];
            });
        }
    } else {
        holder.hasLastShowSecondary = YES;
        holder.lastShowSecondary = wantSec;
        BOOL toggles = !reveal && (cfg->flags & BK_ISPLIT_TOGGLE_PRIMARY) != 0u;
        if (reveal || toggles) {
            __weak UISplitViewController *weakSvc = svc;
            bk_after_frame(^{
                UISplitViewControllerDisplayMode m = weakSvc.displayMode;
                if (m == UISplitViewControllerDisplayModeOneOverSecondary) [weakSvc hideColumn:UISplitViewControllerColumnPrimary];
                else if (toggles && m == UISplitViewControllerDisplayModeSecondaryOnly) [weakSvc showColumn:UISplitViewControllerColumnPrimary];
            });
        }
    }

    [self reattachCanvasToActiveContainer];
}

/// A page that is pushed on the list takes over the height of the list's bar, so over a scrolled list it would open with its
/// small title. UIKit makes the bar as high as the page wants for any other push, and here when the page is pulled down.
- (void)showLargeTitleOfSecondary:(BKIOSSplitHolder *)holder {
    UINavigationBar *bar = holder.primaryNav.navigationBar;
    BKIOSNavPageViewController *page = [self ownPagesInNav:holder.secondaryNav].lastObject;
    UIScrollView *list = [page contentScrollViewForEdge:NSDirectionalRectEdgeTop];
    if (!list || !bar.prefersLargeTitles || !holder.secondaryNav.navigationBar.prefersLargeTitles ||
        page.navigationItem.largeTitleDisplayMode == UINavigationItemLargeTitleDisplayModeNever) return;
    [holder.splitVC.view layoutIfNeeded];
    if (![holder.primaryNav.viewControllers containsObject:holder.secondaryNav] ||
        list.contentOffset.y + list.adjustedContentInset.top > 1.0) return;
    id<UIScrollViewDelegate> delegate = list.delegate;
    list.delegate = nil; // the app sees no scrolling: the page is at its top before and after
    list.contentOffset = CGPointMake(list.contentOffset.x, -list.adjustedContentInset.top - 100.0);
    [holder.splitVC.view layoutIfNeeded];
    list.contentOffset = CGPointMake(list.contentOffset.x, -list.adjustedContentInset.top);
    list.delegate = delegate;
}

/// Empties the second column when what it shows next is a new page: another one, or the same after it was popped. UIKit
/// makes a new controller then, at its top and with its large title. A kept one opens where the last page was left.
- (void)renewSecondaryPageOf:(BKIOSSplitHolder *)holder cfg:(const BkIOSSplitConfig *)cfg {
    BOOL collapsed = holder.splitVC.isCollapsed;
    if (collapsed && [holder.primaryNav.viewControllers containsObject:holder.secondaryNav]) holder.secondaryPopped = NO;
    if (!collapsed) holder.secondaryCovered = NO;
    BOOL comesBack = holder.secondaryPopped ? (!collapsed || (cfg->flags & BK_ISPLIT_SHOW_SECONDARY) != 0u)
                                            : holder.secondaryCovered && (cfg->flags & BK_ISPLIT_SHOW_SECONDARY) != 0u;
    BOOL other = cfg->secondary_page != holder.secondaryPage && holder.secondaryPage != 0u && cfg->secondary_page != 0u;
    if (comesBack || other) {
        if (bk_event_is_unread(bk_slot_get(self.canvasView.bkHandle), bk_own(holder.secondaryNav).bkPopEvent)) return;
        BOOL slides = holder.secondaryNav.transitionCoordinator || holder.primaryNav.transitionCoordinator;
        if (slides && collapsed && comesBack && !holder.secondaryPending && ![self mustWait:holder.primaryNav toShow:2u of:1u]) {
            // The old page slides away with its column. The new one gets another, as UIKit's own would.
            holder.secondaryNav = [self makeNavControllerMultiSurface:YES];
            [holder.splitVC setViewController:holder.secondaryNav forColumn:UISplitViewControllerColumnSecondary];
        } else if (slides || holder.secondaryPending) {
            return;  // a page that still slides keeps its picture. The end of the slide draws again.
        } else {
            _suppressPopEvent = YES;
            [holder.secondaryNav setViewControllers:@[] animated:NO];
            _suppressPopEvent = NO;
        }
        holder.secondaryPopped = holder.secondaryCovered = NO;
    }
    holder.secondaryPage = cfg->secondary_page;
}

- (BKIOSSplitHolder *)splitHolderForSplitVC:(UISplitViewController *)svc {
    if (!svc) return nil;
    if (_rootSplitHolder && _rootSplitHolder.splitVC == svc) return _rootSplitHolder;
    for (BKIOSHostedTabSlotVC *slotVC in _tabSlotVCs) {
        if (slotVC.bkSplitHolder && slotVC.bkSplitHolder.splitVC == svc) return slotVC.bkSplitHolder;
    }
    return nil;
}

- (BOOL)hasActiveSplitAnimation {
    BKIOSSplitHolder *holder = [self activeSplitHolder];
    if (!holder || !holder.splitVC) return NO;
    UISplitViewController *svc = holder.splitVC;
    if (svc.transitionCoordinator != nil) return YES;
    if (CACurrentMediaTime() < holder.slideAnimUntil || holder.slideLayer) return YES;
    UIView *sv = svc.view;
    if (!sv || !sv.window) return NO;
    CALayer *rootPres = sv.layer.presentationLayer ?: sv.layer;
    UINavigationController *navs[2] = { holder.primaryNav, holder.secondaryNav };
    for (int i = 0; i < 2; i++) {
        UIView *nv = navs[i].view;
        if (!nv || !nv.window) continue;
        CALayer *np = nv.layer.presentationLayer;
        if (np) {
            CGRect pr = [np convertRect:np.bounds toLayer:rootPres];
            CGRect mr = [nv.layer convertRect:nv.layer.bounds toLayer:sv.layer];
            if (fabs(pr.origin.x - mr.origin.x) > 0.5 ||
                fabs(pr.origin.y - mr.origin.y) > 0.5 ||
                fabs(pr.size.width - mr.size.width) > 0.5 ||
                fabs(pr.size.height - mr.size.height) > 0.5) {
                return YES;
            }
        }
        NSArray<BKIOSNavPageViewController *> *own = [self ownPagesInNav:navs[i]];
        BKIOSCanvasView *cv = own.lastObject.bkSurfaceCanvas;
        CALayer *cp = (cv && cv.window) ? cv.layer.presentationLayer : nil;
        if (cp) {
            if (fabs(cp.bounds.size.width - cv.bounds.size.width) > 0.5 ||
                fabs(cp.bounds.size.height - cv.bounds.size.height) > 0.5) {
                return YES;
            }
        }
    }
    return NO;
}

- (void)setSplitTurning:(BOOL)on {
    if (on) [self endAllSplitSlides];
    _rootSplitHolder.turning = on;
    for (BKIOSHostedTabSlotVC *slotVC in _tabSlotVCs) slotVC.bkSplitHolder.turning = on;
}

- (void)endAllSplitSlides {
    if (_rootSplitHolder) [_rootSplitHolder endSlide];
    for (BKIOSHostedTabSlotVC *slotVC in _tabSlotVCs) {
        if (slotVC.bkSplitHolder) [slotVC.bkSplitHolder endSlide];
    }
}

- (void)fillIOSSplitLayout:(BkIOSSplitLayout *)outLayout {
    if (!outLayout) return;
    memset(outLayout, 0, sizeof(BkIOSSplitLayout));
    BKIOSSplitHolder *holder = [self activeSplitHolder];
    if (!holder || !holder.splitVC) return;
    UISplitViewController *svc = holder.splitVC;
    BOOL collapsed = svc.isCollapsed;
    outLayout->active = 1u;
    outLayout->collapsed = collapsed ? 1u : 0u;
    if (collapsed) {
        BOOL secInPrimary = [holder.primaryNav.viewControllers containsObject:holder.secondaryNav];
        BOOL showingSec = secInPrimary || (holder.secondaryNav.view.window != nil && !holder.secondaryNav.view.hidden &&
                           holder.secondaryNav.view.bounds.size.width > 1.0);
        outLayout->primary_visible = showingSec ? 0u : 1u;
        outLayout->secondary_visible = showingSec ? 1u : 0u;
        outLayout->primary_w = showingSec ? 0.0f : (float)svc.view.bounds.size.width;
        outLayout->secondary_w = showingSec ? (float)svc.view.bounds.size.width : 0.0f;
    } else {
        CGFloat pw = (holder.primaryNav.view.bounds.size.width > 1.0) ? holder.primaryNav.view.bounds.size.width : svc.primaryColumnWidth;
        CGFloat sw = (holder.secondaryNav.view.bounds.size.width > 1.0) ? holder.secondaryNav.view.bounds.size.width : fmax(0.0, svc.view.bounds.size.width - pw);
        BOOL primaryVisible = (pw > 1.0 && svc.displayMode != UISplitViewControllerDisplayModeSecondaryOnly);
        // Track the same stepped spring offset (or presentationLayer in overlay mode) so primary_w agrees with Secondary.safe_left
        UIView *pv = holder.primaryNav.view;
        UIView *rootV = svc.view;
        if (pv && pv.window && rootV && rootV.window) {
            CGRect pModelInRoot = [pv.layer convertRect:pv.layer.bounds toLayer:rootV.layer];
            CGFloat pModelMaxX = CGRectGetMaxX(pModelInRoot);
            CGFloat steppedOff = 0.0;
            BOOL stepped = ![holder sidebarIsOverPage] &&
                           [holder stepSlideTo:self.canvasView.bkFrameTarget from:pv.layer root:rootV.layer offset:&steppedOff];
            if (stepped) {
                CGFloat livePW = fmax(0.0, pModelMaxX + steppedOff);
                pw = livePW;
                primaryVisible = (livePW > 0.5);
            } else {
                CALayer *pPres = pv.layer.presentationLayer;
                CALayer *rPres = rootV.layer.presentationLayer ?: rootV.layer;
                if (pPres && rPres) {
                    CGRect pPresInRoot = [pPres convertRect:pPres.bounds toLayer:rPres];
                    if (fabs(CGRectGetMaxX(pPresInRoot) - pModelMaxX) > 0.5) {
                        CGFloat livePW = fmax(0.0, CGRectGetMaxX(pPresInRoot));
                        pw = livePW;
                        primaryVisible = (livePW > 0.5);
                    }
                }
            }
        }
        UIView *secV = holder.secondaryNav.view;
        if (secV && secV.window && secV.layer.presentationLayer) {
            CGFloat liveSW = secV.layer.presentationLayer.bounds.size.width;
            if (fabs(liveSW - secV.bounds.size.width) > 0.5 && liveSW > 1.0) {
                sw = liveSW;
            }
        }
        outLayout->primary_visible = primaryVisible ? 1u : 0u;
        outLayout->secondary_visible = (sw > 1.0) ? 1u : 0u;
        outLayout->primary_w = (float)pw;
        outLayout->secondary_w = (float)sw;
    }
}

- (uint32_t)fillIOSSplitPageInfoForColumn:(uint32_t)column level:(uint32_t)level outInfo:(BkSurfaceInfo *)outInfo {
    if (outInfo) memset(outInfo, 0, sizeof(BkSurfaceInfo));
    BKIOSSplitHolder *holder = [self activeSplitHolder];
    if (!holder || !holder.splitVC) return 0u;
    UINavigationController *colNav = (column == BK_ISPLIT_COL_PRIMARY) ? holder.primaryNav : holder.secondaryNav;
    NSArray<UIViewController *> *pages = (column == BK_ISPLIT_COL_PRIMARY)
        ? (holder.primaryPending ?: [self ownPagesInNav:colNav])
        : (holder.secondaryPending ?: [self ownPagesInNav:colNav]);
    if (!colNav || !pages || pages.count == 0) return 0u;

    BKIOSNavPageViewController *pvc = nil;
    if (level < pages.count && [pages[level] isKindOfClass:[BKIOSNavPageViewController class]]) {
        pvc = (BKIOSNavPageViewController *)pages[level];
    }
    BOOL inTrans = NO;
    id<UIViewControllerTransitionCoordinator> tc = colNav.transitionCoordinator;
    if (tc) {
        UIViewController *fromVC = [tc viewControllerForKey:UITransitionContextFromViewControllerKey];
        UIViewController *toVC = [tc viewControllerForKey:UITransitionContextToViewControllerKey];
        if (!pvc && [fromVC isKindOfClass:[BKIOSNavPageViewController class]] && ((BKIOSNavPageViewController *)fromVC).bkLevelIndex == level &&
            level <= bk_own(colNav).bkAppDepth) {
            pvc = (BKIOSNavPageViewController *)fromVC;
        }
        if (!pvc && [toVC isKindOfClass:[BKIOSNavPageViewController class]] && ((BKIOSNavPageViewController *)toVC).bkLevelIndex == level) {
            pvc = (BKIOSNavPageViewController *)toVC;
        }
        if (pvc && (fromVC == pvc || toVC == pvc)) inTrans = YES;
    }
    if (!pvc || !pvc.bkSurfaceCanvas) return 0u;

    UISplitViewController *svc = holder.splitVC;
    BOOL colVisible = YES;
    if (svc.isCollapsed) {
        BOOL compactTrans = (holder.primaryNav.transitionCoordinator != nil);
        BOOL secInPrimary = [holder.primaryNav.viewControllers containsObject:holder.secondaryNav];
        BOOL secOnScreen = secInPrimary || (holder.secondaryNav.view.window != nil && !holder.secondaryNav.view.hidden);
        if (compactTrans) {
            colVisible = YES;
        } else {
            colVisible = (column == BK_ISPLIT_COL_SECONDARY) ? (secOnScreen || holder.lastShowSecondary) : (!secOnScreen || !holder.lastShowSecondary);
        }
    } else if (column == BK_ISPLIT_COL_PRIMARY && svc.displayMode == UISplitViewControllerDisplayModeSecondaryOnly &&
               svc.view.window != nil) {
        // Keep Primary visible while it is still sliding offscreen or being pre-drawn right before sliding in
        BOOL stillOnScreen = (CACurrentMediaTime() < holder.forcePrimaryVisibleUntil);
        UIView *pv = holder.primaryNav.view;
        UIView *rv = svc.view;
        if (!stillOnScreen && pv && pv.window && rv && rv.window && pv.layer.presentationLayer) {
            CALayer *rp = rv.layer.presentationLayer ?: rv.layer;
            CGRect pr = [pv.layer.presentationLayer convertRect:pv.layer.presentationLayer.bounds toLayer:rp];
            if (CGRectGetMaxX(pr) > 0.5) stillOnScreen = YES;
        }
        colVisible = stillOnScreen;
    }

    BOOL isTop = (pvc == pages.lastObject);
    BOOL visible = colVisible && (isTop || inTrans);
    BKIOSCanvasView *cv = pvc.bkSurfaceCanvas;
    [cv fillSurfaceInfo:outInfo visible:visible dismissed:NO detent:0u];

    if (visible && outInfo && !svc.isCollapsed) {
        // 1. Live presentationLayer bounds for either column (fold, unfold, rotation, or tiled resize)
        CALayer *cvPres = cv.window ? cv.layer.presentationLayer : nil;
        if (cvPres && (fabs(cvPres.bounds.size.width - cv.bounds.size.width) > 0.5 ||
                       fabs(cvPres.bounds.size.height - cv.bounds.size.height) > 0.5)) {
            if (cvPres.bounds.size.width > 1.0 && cvPres.bounds.size.height > 1.0) {
                outInfo->width_pt = (float)cvPres.bounds.size.width;
                outInfo->height_pt = (float)cvPres.bounds.size.height;
                outInfo->flags |= BK_SURFACE_SYNC_TX;
            }
        }
        // 2. Live sidebar trailing edge during iOS 26/27 floating/tiled sidebar show & hide slides:
        //    UIKit jumps secondary.safeAreaInsets.left to the final value on frame 0 while primaryNav slides.
        //    Derive live safe_left directly from primaryNav's presentationLayer so secondary content tracks
        //    the sliding sidebar 1:1 in the exact same CATransaction!
        // A sidebar that slides over the page (an open iPhone Duo in portrait) leaves the page where it is.
        if (column == BK_ISPLIT_COL_SECONDARY && ![holder sidebarIsOverPage]) {
            UIView *pv = holder.primaryNav.view;
            CALayer *pPres = (pv && pv.window) ? pv.layer.presentationLayer : nil;
            // Seen from the column, not from the page: a page that slides in or out moves, and the sidebar does not.
            CALayer *sLayer = colNav.view.layer;
            CALayer *sPres = sLayer.presentationLayer ?: sLayer;
            if (pPres && sPres && cv.window) {
                CGRect pPresInSec = [pPres convertRect:pPres.bounds toLayer:sPres];
                CGRect pModelInSec = [pv.layer convertRect:pv.layer.bounds toLayer:sLayer];
                CGFloat pPresMaxX = CGRectGetMaxX(pPresInSec);
                CGFloat pModelMaxX = CGRectGetMaxX(pModelInSec);
                if (svc.displayMode != UISplitViewControllerDisplayModeSecondaryOnly &&
                    pModelMaxX > 1.0 && outInfo->safe_left >= (float)pModelMaxX) {
                    holder.sidebarExtraGap = (CGFloat)outInfo->safe_left - pModelMaxX;
                }
                CGFloat off = 0.0;
                if ([holder stepSlideTo:self.canvasView.bkFrameTarget from:pv.layer root:svc.view.layer offset:&off]) pPresMaxX = pModelMaxX + off;
                if (fabs(pPresMaxX - pModelMaxX) > 0.5 && pPresInSec.size.width > 1.0) {
                    CGFloat baseLeft = cv.window.safeAreaInsets.left;
                    CGFloat frac = fmax(0.0, fmin(1.0, pPresMaxX / pPresInSec.size.width));
                    CGFloat liveSidebarEdge = fmax(0.0, pPresMaxX) + holder.sidebarExtraGap * frac;
                    outInfo->safe_left = (float)fmax(baseLeft, liveSidebarEdge);
                    outInfo->flags |= BK_SURFACE_SYNC_TX;
                }
            }
        }
    }
    return visible ? 1u : 0u;
}

// UISplitViewControllerDelegate
- (UISplitViewControllerColumn)splitViewController:(UISplitViewController *)svc
         topColumnForCollapsingToProposedTopColumn:(UISplitViewControllerColumn)proposedTopColumn {
    (void)proposedTopColumn;
    BKIOSSplitHolder *holder = [self splitHolderForSplitVC:svc] ?: [self activeSplitHolder];
    if (holder && holder.splitVC == svc) {
        return ((holder.lastFlags & BK_ISPLIT_SHOW_SECONDARY) != 0u)
            ? UISplitViewControllerColumnSecondary
            : UISplitViewControllerColumnPrimary;
    }
    return UISplitViewControllerColumnPrimary;
}

- (void)splitViewControllerDidCollapse:(UISplitViewController *)svc {
    BKIOSSplitHolder *h = [self splitHolderForSplitVC:svc];
    if (h) {
        h.secondaryIsUp = [h.primaryNav.viewControllers containsObject:h.secondaryNav];
        h.secondaryCovered = (h.lastFlags & BK_ISPLIT_SHOW_SECONDARY) == 0u &&
            [self ownPagesInNav:h.secondaryNav].lastObject.bkSurfaceCanvas.bkHasPresentedFrame;
        [h endSlide];
        h.slideAnimUntil = CACurrentMediaTime() + 0.15;
    }
    if (self.canvasView) [self.canvasView requestDisplayLinkWake:YES];
}

- (UISplitViewControllerDisplayMode)splitViewController:(UISplitViewController *)svc
    displayModeForExpandingToProposedDisplayMode:(UISplitViewControllerDisplayMode)mode {
    [self splitHolderForSplitVC:svc].expanding = YES;
    return mode;
}
- (void)splitViewControllerDidExpand:(UISplitViewController *)svc {
    BKIOSSplitHolder *h = [self splitHolderForSplitVC:svc];
    if (h) {
        h.secondaryIsUp = NO;
        h.expanding = NO;
        [h endSlide];
        h.slideAnimUntil = CACurrentMediaTime() + 0.15;
    }
    if (self.canvasView) [self.canvasView requestDisplayLinkWake:YES];
}

/// Holds the column in the same commit that starts its slide, so UIKit doesn't get a head start on our next frame.
/// Never draw to a CAMetalLayer from a run loop observer that runs before the CoreAnimation commit:
/// no drawable may be free yet, causing nextDrawable to block for its 1 s timeout.
- (void)catchSlideOfHolder:(BKIOSSplitHolder *)h {
    if (!h) return;
    __weak typeof(self) weakSelf = self;
    __weak BKIOSSplitHolder *weakH = h;
    const CFIndex beforeCoreAnimationCommits = 1999000;
    CFRunLoopObserverRef o = CFRunLoopObserverCreateWithHandler(NULL, kCFRunLoopBeforeWaiting | kCFRunLoopExit, false, beforeCoreAnimationCommits, ^(CFRunLoopObserverRef ob, CFRunLoopActivity act) {
        (void)ob; (void)act;
        BKIOSHostedBarsManager *s = weakSelf;
        BKIOSSplitHolder *hh = weakH;
        if (!s || !hh || !hh.splitVC.view.window) return;
        if ([hh sidebarIsOverPage]) {
            return;
        }
        CGFloat off = 0.0;
        if (![hh stepSlideTo:CACurrentMediaTime() from:hh.primaryNav.view.layer root:hh.splitVC.view.layer offset:&off]) return;
        [s ownPagesInNav:hh.secondaryNav].lastObject.bkSurfaceCanvas.metalLayer.presentsWithTransaction = YES;
    });
    CFRunLoopAddObserver(CFRunLoopGetMain(), o, kCFRunLoopCommonModes);
    CFRelease(o);
}

- (void)splitViewController:(UISplitViewController *)svc willShowColumn:(UISplitViewControllerColumn)column {
    BKIOSSplitHolder *h = [self splitHolderForSplitVC:svc];
    BOOL showingPrimary = (column == UISplitViewControllerColumnPrimary);
    if (h) {
        h.slideAnimUntil = CACurrentMediaTime() + 0.15;
        if (showingPrimary) h.forcePrimaryVisibleUntil = CACurrentMediaTime() + 0.10;
    }
    if (showingPrimary && h && self.canvasView && [h sidebarIsOverPage]) {
        // Draw fresh overlay-width primary pixels before UIKit commits frame 0 of the slide-in,
        // preventing a 1-frame sliver of the prior (e.g. landscape) drawing.
        [self.canvasView runPreTransitionDrawPass];
    }
    if (self.canvasView) [self.canvasView requestDisplayLinkWake:YES];
    [self catchSlideOfHolder:h];
}

- (void)splitViewController:(UISplitViewController *)svc willHideColumn:(UISplitViewControllerColumn)column {
    (void)column;
    BKIOSSplitHolder *h = [self splitHolderForSplitVC:svc];
    if (h) h.slideAnimUntil = CACurrentMediaTime() + 0.15;
    if (self.canvasView) [self.canvasView requestDisplayLinkWake:YES];
    [self catchSlideOfHolder:h];
}

@end

void bk_ios_split_set_secondary_zoom(uint64_t handle, const uint8_t *source_id, size_t source_len,
                                     float x, float y, float w, float h, float corner_radius) {
    // The same number as `fnv1a_u32` gives, by which a row says where it is while its page is open
    uint32_t hash = 2166136261u;
    for (size_t i = 0; i < source_len; i++) hash = (hash ^ source_id[i]) * 16777619u;
    bk_split_zoom.handle = handle;
    bk_split_zoom.sourceId = source_len ? hash : 0u;
    bk_split_zoom.rect = source_len && w > 0.5f && h > 0.5f ? CGRectMake(x, y, w, h) : CGRectZero;
    bk_split_zoom.cornerRadius = corner_radius;
}
