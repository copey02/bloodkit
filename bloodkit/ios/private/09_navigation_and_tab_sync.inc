- (void)cancelDrivenPop {
    _interactivePopActive = NO;
    [_interactivePop cancelInteractiveTransition];
    _interactivePop = nil;
}

- (void)detachTabStack:(BKIOSHostedTabSlotVC *)tab {
    [self detachChildVC:tab.bkTabNavController];
    tab.bkTabNavController = nil;
    [tab.bkSplitHolder endSlide];
    [self detachChildVC:tab.bkSplitHolder.splitVC];
    tab.bkSplitHolder = nil;
}

/// Drives `setTabBarHidden:animated:` directly and re-asserts the target across an interactive
/// pop/push transition (iOS 26 `hidesBottomBarWhenPushed` regressions [791287]/[805740]).
- (void)applyTabBarHidden:(BOOL)hidden animated:(BOOL)animated {
    self.wantTabBarHidden = hidden;
    if (!_tabController) return;
    id<UIViewControllerTransitionCoordinator> tc = [self activeNavController].transitionCoordinator;
    if (@available(iOS 18.0, *)) {
        UITabBarController *tbc = _tabController;
        if (tbc.isTabBarHidden != hidden) {
            [tbc setTabBarHidden:hidden animated:animated];
        }
        if (tc) {
            [tc notifyWhenInteractionChangesUsingBlock:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                (void)ctx;
                if (tbc.isTabBarHidden != hidden) [tbc setTabBarHidden:hidden animated:NO];
            }];
            [tc animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                (void)ctx;
                if (tbc.isTabBarHidden != hidden) [tbc setTabBarHidden:hidden animated:NO];
            }];
        }
    } else {
        _tabController.tabBar.hidden = hidden;
    }
}

- (void)syncWithConfig:(const BkHostedBarsConfig *)cfg
                levels:(const BkHostedNavLevel *)levels levelCount:(size_t)levelCount
               buttons:(const BkHostedBarButton *)buttons buttonCount:(size_t)btnCount
             menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
                  tabs:(const BkHostedTabItem *)tabs tabCount:(size_t)tabCount
               strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    BKIOSCanvasView *canvas = self.canvasView;
    UIViewController *root = self.rootVC;
    if (!canvas || !root || !cfg) return;

    BOOL wantNav = (cfg->nav_flags & BK_HNAV_ENABLED) != 0u;
    BOOL wantTab = (cfg->tab_flags & BK_HTAB_ENABLED) != 0u && tabCount > 0;
    BOOL wantMulti = (cfg->nav_flags & BK_HNAV_MULTI_SURFACE) != 0u;
    // Once the caller leaves single-canvas mode it cannot send a finish or cancel flag.
    BOOL abandoningPop = _interactivePopActive && (!wantNav || wantMulti);
    if (abandoningPop) [self cancelDrivenPop];

    // Check the outgoing stacks before changing mode, indices or selection. The
    // split sync in this same frame must also leave the old controllers alone.
    BOOL rebuilding = !wantTab || _tabSlotVCs.count != tabCount;
    for (size_t i = 0; !rebuilding && i < tabCount; i++) {
        rebuilding = _tabSlotVCs[i].bkTabToken != tabs[i].owner_token;
    }
    uint32_t rootToken = !wantTab && tabCount == 1 ? tabs[0].owner_token : 0u;
    BOOL replacingRoot = !_tabEnabled && _rootTabToken != rootToken && (_navController || _rootSplitHolder);
    _deferredTabRebuild = (_tabController && rebuilding && [self waitForBackAcrossTabs]) ||
                          (replacingRoot && !abandoningPop && [self waitForBackBeforeReplacingStack]);
    if (_deferredTabRebuild) return;
    if (replacingRoot) {
        [self detachChildVC:_navController];
        _navController = nil;
        [_rootSplitHolder endSlide];
        [self detachChildVC:_rootSplitHolder.splitVC];
        _rootSplitHolder = nil;
    }
    _rootTabToken = rootToken;

    if (!wantNav && !wantTab) {
        // Turning hosted bars off must NEVER tear down an active root UISplitViewController —
        // only ios_split_disable (BK_ISPLIT_ENABLED == 0) owns tearing down a split view.
        if (_navEnabled || _tabEnabled) {
            if (!abandoningPop && !_tabEnabled && _navController && [self waitForBackBeforeReplacingStack]) return;
            if (!_rootSplitHolder) {
                canvas.bkIsReparenting = YES;
                canvas.frame = root.view.bounds;
                [root.view addSubview:canvas];
                canvas.bkIsReparenting = NO;
            }
            [self detachChildVC:_tabController];
            [self detachChildVC:_navController];
            for (BKIOSHostedTabSlotVC *tab in _tabSlotVCs) [self detachTabStack:tab];
            _tabController = nil;
            _navController = nil;
            _accessoryView = nil;
            [_tabSlotVCs removeAllObjects];
            _hostedTabs = nil;
            _navEnabled = NO;
            _tabEnabled = NO;
            _multiSurface = (_rootSplitHolder != nil);
            _lastTabsHash = 0;
            _lastAccessoryHash = 0;
            [canvas safeAreaInsetsDidChange];
        }
        bk_ring_bar_synced(bk_slot_get(canvas.bkHandle));
        return;
    }

    // Preserve multi-surface mode whenever any hosted UISplitViewController is active on a tab or root
    BOOL effMulti = wantMulti || [self hasAnySplitHolder];
    // If multi-surface mode flipped on/off, reset nav controllers cleanly so page canvases match!
    BOOL changedMode = effMulti != _multiSurface;
    _multiSurface = effMulti;
    if (changedMode && (_navController || _tabSlotVCs.count > 0)) {
        [self detachChildVC:_navController];
        _navController = nil;
        if (!effMulti && _tabSlotVCs.count > 0) {
            // A tabs-only sync may be followed by a split sync in the same frame. Keep the
            // original stacks attached until the split has had a chance to collect Back.
            dispatch_block_t clearStacks = ^{
                if (self.multiSurface) return;
                for (BKIOSHostedTabSlotVC *slotVC in self.tabSlotVCs) {
                    [self detachChildVC:slotVC.bkTabNavController];
                    slotVC.bkTabNavController = nil;
                }
            };
            if (wantNav || !wantTab) clearStacks();
            else if (g_in_frame_tick) bk_after_frame(clearStacks);
            else dispatch_async(dispatch_get_main_queue(), clearStacks);
        }
    }

    // 1. Setup/update UITabBarController FIRST so per-tab UINavigationControllers attach to their own tab slot!
    if (wantTab) {
        if (!_tabController) {
            _tabController = [[UITabBarController alloc] init];
            _tabController.delegate = self;
            _tabController.view.backgroundColor = [UIColor clearColor];
        }
        BOOL isLight = (cfg->tab_flags & BK_HTAB_LIGHT_MODE) != 0u;
        UIUserInterfaceStyle tabStyle = isLight ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
        if (_tabController.overrideUserInterfaceStyle != tabStyle) {
            _tabController.overrideUserInterfaceStyle = tabStyle;
        }
        if (_tabController.tabBar.overrideUserInterfaceStyle != tabStyle) {
            _tabController.tabBar.overrideUserInterfaceStyle = tabStyle;
        }
        if ((cfg->tab_flags & BK_HTAB_HAS_TINT) != 0u) {
            UIColor *tc = [UIColor colorWithRed:cfg->tab_tint_r green:cfg->tab_tint_g blue:cfg->tab_tint_b alpha:cfg->tab_tint_a];
            _tabController.view.tintColor = tc;
            _tabController.tabBar.tintColor = tc;
        } else {
            _tabController.view.tintColor = nil;
            _tabController.tabBar.tintColor = nil;
        }
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
        if (@available(iOS 26.0, *)) {
            UITabBarMinimizeBehavior mb = UITabBarMinimizeBehaviorAutomatic;
            if (cfg->tab_minimize_behavior == BK_HTAB_MIN_NEVER) mb = UITabBarMinimizeBehaviorNever;
            else if (cfg->tab_minimize_behavior == BK_HTAB_MIN_ON_SCROLL_DOWN) mb = UITabBarMinimizeBehaviorOnScrollDown;
            else if (cfg->tab_minimize_behavior == BK_HTAB_MIN_ON_SCROLL_UP) mb = UITabBarMinimizeBehaviorOnScrollUp;
            if (_tabController.tabBarMinimizeBehavior != mb) {
                _tabController.tabBarMinimizeBehavior = mb;
            }
        }
#endif

        // Hash tab definitions WITHOUT string offsets so nav title length changes never rebuild UITabs
        uint64_t th = 14695981039346656037ULL;
        for (size_t i = 0; i < tabCount; i++) {
            uint32_t shape[] = { tabs[i].tab_index, tabs[i].owner_token, tabs[i].flags, tabs[i].title_len, tabs[i].symbol_len, tabs[i].badge_len };
            th = bk_hash_bytes_acc(th, shape, sizeof(shape));
            if (tabs[i].title_len > 0 && (size_t)tabs[i].title_off + tabs[i].title_len <= stringsLen)
                th = bk_hash_bytes_acc(th, strings + tabs[i].title_off, tabs[i].title_len);
            if (tabs[i].symbol_len > 0 && (size_t)tabs[i].symbol_off + tabs[i].symbol_len <= stringsLen)
                th = bk_hash_bytes_acc(th, strings + tabs[i].symbol_off, tabs[i].symbol_len);
            if (tabs[i].badge_len > 0 && (size_t)tabs[i].badge_off + tabs[i].badge_len <= stringsLen)
                th = bk_hash_bytes_acc(th, strings + tabs[i].badge_off, tabs[i].badge_len);
        }
        // Nobody picks from a hidden bar, so UIKit only needs the tabs around the selected one. With more it would put the
        // page into its More list, with a Back button to that.
        NSUInteger front = tabCount; // tabs it always has
        BOOL oneMore = NO;           // and the selected one
        if ((cfg->tab_flags & BK_HTAB_HIDDEN) != 0u && tabCount > BKMostTabs) {
            oneMore = cfg->selected_tab >= BKMostTabs && cfg->selected_tab < tabCount;
            front = oneMore ? BKMostTabs - 1u : BKMostTabs;
            uint32_t shown = oneMore ? cfg->selected_tab : 0u;
            th = bk_hash_bytes_acc(th, &shown, sizeof(shown));
        }
        if (rebuilding || th != _lastTabsHash) {
            _suppressTabEvent = YES;
            NSArray<BKIOSHostedTabSlotVC *> *oldSlots = [_tabSlotVCs copy];
            if (rebuilding) {
                [_tabSlotVCs removeAllObjects];
                for (size_t i = 0; i < tabCount; i++) {
                    BKIOSHostedTabSlotVC *slotVC = nil;
                    // A live destination keeps its controller and UITab as it moves.
                    // Untagged low-level callers retain positional reuse on metadata changes.
                    if (tabs[i].owner_token) {
                        for (BKIOSHostedTabSlotVC *old in oldSlots) {
                            if (old.bkTabToken == tabs[i].owner_token && ![_tabSlotVCs containsObject:old]) {
                                slotVC = old;
                                break;
                            }
                        }
                    }
                    if (!slotVC) {
                        slotVC = [[BKIOSHostedTabSlotVC alloc] init];
                        slotVC.bkTabToken = tabs[i].owner_token;
                        slotVC.bkCanvasView = canvas;
                    }
                    [_tabSlotVCs addObject:slotVC];
                }
                for (BKIOSHostedTabSlotVC *old in oldSlots) {
                    if (![_tabSlotVCs containsObject:old]) [self detachTabStack:old];
                }
            }
            for (size_t i = 0; i < tabCount; i++) {
                _tabSlotVCs[i].bkTabIndex = tabs[i].tab_index;
                _tabSlotVCs[i].bkIsSearch = (tabs[i].flags & BK_HTAB_ITEM_SEARCH) != 0u;
            }
            if (@available(iOS 18.0, *)) {
                // Native opt-in until the hosted bars ABI has a sidebar field.
                BOOL sidebar = [[NSBundle.mainBundle objectForInfoDictionaryKey:@"BKTabSidebar"] boolValue];
                for (UITab *tab in _tabController.tabs) if ([tab isKindOfClass:UITabGroup.class]) sidebar = YES;
                _tabController.mode = sidebar ? UITabBarControllerModeTabSidebar : UITabBarControllerModeAutomatic;
                if (@available(iOS 27.0, *)) {
                    if (sidebar) _tabController.sidebar.preferredPlacement = UITabBarControllerSidebarPlacementSidebar;
                }
                void (^updateTabs)(void) = ^{
                    NSMutableArray<UITab *> *uiTabs = [NSMutableArray arrayWithCapacity:tabCount];
                    for (size_t i = 0; i < tabCount; i++) {
                        BKIOSHostedTabSlotVC *slotVC = self.tabSlotVCs[i];
                        BOOL isSearch = slotVC.bkIsSearch;
                        NSString *tTitle = bk_hosted_str(strings, stringsLen, tabs[i].title_off, tabs[i].title_len);
                        NSString *tSym = bk_hosted_str(strings, stringsLen, tabs[i].symbol_off, tabs[i].symbol_len);
                        NSString *tBadge = bk_hosted_str(strings, stringsLen, tabs[i].badge_off, tabs[i].badge_len);
                        UIImage *img = (tSym.length > 0) ? [UIImage systemImageNamed:tSym] : nil;
                        // Reuse existing UITab instances in place so viewController ownership never throws!
                        NSUInteger oldIndex = [oldSlots indexOfObjectIdenticalTo:slotVC];
                        UITab *ut = oldIndex < self.hostedTabs.count ? self.hostedTabs[oldIndex] : nil;
                        if (ut && [ut isKindOfClass:UISearchTab.class] == isSearch) {
                            if (!isSearch) {
                                ut.title = tTitle;
                                ut.image = img;
                            }
                            ut.badgeValue = (tBadge.length > 0) ? tBadge : nil;
                            [uiTabs addObject:ut];
                            continue;
                        }
                        ut = nil;
                        if (isSearch) {
                            UISearchTab *st = [[UISearchTab alloc] initWithViewControllerProvider:^UIViewController *(__kindof UITab *t) {
                                (void)t;
                                return slotVC;
                            }];
    #if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
                            if (@available(iOS 26.0, *)) {
                                st.automaticallyActivatesSearch = YES;
                            }
    #endif
                            ut = st;
                        } else {
                            NSString *ident = slotVC.bkTabToken ? [NSString stringWithFormat:@"bk_owner_%u", slotVC.bkTabToken]
                                                               : [NSString stringWithFormat:@"bk_tab_%u", tabs[i].tab_index];
                            ut = [[UITab alloc] initWithTitle:tTitle image:img identifier:ident viewControllerProvider:^UIViewController *(__kindof UITab *t) {
                                (void)t;
                                return slotVC;
                            }];
                        }
                        ut.badgeValue = (tBadge.length > 0) ? tBadge : nil;
                        [uiTabs addObject:ut];
                    }
                    self.hostedTabs = uiTabs;
                    NSArray<UITab *> *given = [uiTabs subarrayWithRange:NSMakeRange(0u, front)];
                    if (oneMore) given = [given arrayByAddingObject:uiTabs[cfg->selected_tab]];
                    if (![self.tabController.tabs isEqualToArray:given]) {
                        self.tabController.tabs = given;
                        // Or UIKit would show another page until the selection below
                        if (front < tabCount && cfg->selected_tab < tabCount) self.tabController.selectedTab = uiTabs[cfg->selected_tab];
                    }
                };
                if (@available(iOS 27.0, *)) [_tabController performBatchUpdates:updateTabs];
                else updateTabs();
            } else {
                for (size_t i = 0; i < tabCount; i++) {
                    BKIOSHostedTabSlotVC *slotVC = _tabSlotVCs[i];
                    NSString *tTitle = bk_hosted_str(strings, stringsLen, tabs[i].title_off, tabs[i].title_len);
                    NSString *tSym = bk_hosted_str(strings, stringsLen, tabs[i].symbol_off, tabs[i].symbol_len);
                    NSString *tBadge = bk_hosted_str(strings, stringsLen, tabs[i].badge_off, tabs[i].badge_len);
                    UIImage *img = (tSym.length > 0) ? [UIImage systemImageNamed:tSym] : nil;
                    slotVC.tabBarItem = [[UITabBarItem alloc] initWithTitle:tTitle image:img tag:(NSInteger)tabs[i].tab_index];
                    slotVC.tabBarItem.badgeValue = (tBadge.length > 0) ? tBadge : nil;
                }
                NSArray<BKIOSHostedTabSlotVC *> *given = [_tabSlotVCs subarrayWithRange:NSMakeRange(0u, front)];
                if (oneMore) given = [given arrayByAddingObject:_tabSlotVCs[cfg->selected_tab]];
                _tabController.viewControllers = given;
                if (front < tabCount && cfg->selected_tab < tabCount) _tabController.selectedViewController = _tabSlotVCs[cfg->selected_tab];
            }
            _suppressTabEvent = NO;
            for (BKIOSHostedTabSlotVC *slotVC in _tabSlotVCs) slotVC.tabBarItem.springLoaded = YES;
            _lastTabsHash = th;
        }

        // Sync programmatic selected_tab after CATransaction commit so the iOS 27 tab lens animates!
        if ((rebuilding || cfg->selected_tab != _currentSelectedTab) && cfg->selected_tab < _tabSlotVCs.count) {
            uint32_t targetTab = cfg->selected_tab;
            _currentSelectedTab = targetTab;
            UITabBarController *tbc = _tabController;
            __weak typeof(self) weakSelf = self;
            bk_after_frame(^{
                BKIOSHostedBarsManager *s = weakSelf;
                if (!s || !tbc) return;
                s.suppressTabEvent = YES;
                if (@available(iOS 18.0, *)) {
                    UITab *tab = targetTab < s.hostedTabs.count ? s.hostedTabs[targetTab] : nil;
                    if (tab && [tbc.tabs containsObject:tab]) tbc.selectedTab = tab;
                } else if (targetTab < s.tabSlotVCs.count && [tbc.viewControllers containsObject:s.tabSlotVCs[targetTab]]) {
                    tbc.selectedViewController = s.tabSlotVCs[targetTab];
                }
                s.suppressTabEvent = NO;
                [s reattachActiveSearchController];
                [s applyTabBarHidden:s.wantTabBarHidden animated:NO];
            });
        }

        BOOL tabHidden = (cfg->tab_flags & BK_HTAB_HIDDEN) != 0u;
        [self applyTabBarHidden:tabHidden animated:!bk_reduce_motion_enabled()];

        // Sync iOS 26/27 bottomAccessory (mini player above tab bar / inline when minimized!)
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
        if (@available(iOS 26.0, *)) {
            BOOL wantAcc = (cfg->tab_flags & BK_HTAB_HAS_ACCESSORY) != 0u;
            if (wantAcc) {
                if (!_accessoryView) {
                    _accessoryView = [[BKIOSAccessoryContentView alloc] initWithFrame:CGRectMake(0, 0, 320, 48)];
                    _accessoryView.bkCanvasView = canvas;
                }
                if (!_tabController.bottomAccessory) {
                    UITabBarController *tbc = _tabController;
                    UIView *accView = _accessoryView;
                    BOOL anim = !bk_reduce_motion_enabled();
                    bk_after_frame(^{
                        if (!tbc.bottomAccessory) {
                            UITabAccessory *acc = [[UITabAccessory alloc] initWithContentView:accView];
                            [tbc setBottomAccessory:acc animated:anim];
                        }
                    });
                }
                BkWindowSlot *accSlot = bk_slot_get(canvas.bkHandle);
                uint32_t texVer = (cfg->acc_tex_id != 0u && accSlot && accSlot->metal)
                    ? bk_metal_texture_version(accSlot->metal) : 0u;
                uint32_t accTintFlag = (cfg->tab_flags & BK_HTAB_HAS_ACC_TINT);
                uint64_t ah = 14695981039346656037ULL;
                ah = bk_hash_bytes_acc(ah, &cfg->acc_btn1_id, sizeof(uint32_t) * 3);
                ah = bk_hash_bytes_acc(ah, &texVer, sizeof(uint32_t));
                ah = bk_hash_bytes_acc(ah, &accTintFlag, sizeof(uint32_t));
                if (accTintFlag != 0u) {
                    ah = bk_hash_bytes_acc(ah, &cfg->acc_tint_r, sizeof(float) * 4);
                }
                if (cfg->acc_title_len > 0 && (size_t)cfg->acc_title_off + cfg->acc_title_len <= stringsLen)
                    ah = bk_hash_bytes_acc(ah, strings + cfg->acc_title_off, cfg->acc_title_len);
                if (cfg->acc_sub_len > 0 && (size_t)cfg->acc_sub_off + cfg->acc_sub_len <= stringsLen)
                    ah = bk_hash_bytes_acc(ah, strings + cfg->acc_sub_off, cfg->acc_sub_len);
                if (cfg->acc_ph_len > 0 && (size_t)cfg->acc_ph_off + cfg->acc_ph_len <= stringsLen)
                    ah = bk_hash_bytes_acc(ah, strings + cfg->acc_ph_off, cfg->acc_ph_len);
                if (cfg->acc_sym1_len > 0 && (size_t)cfg->acc_sym1_off + cfg->acc_sym1_len <= stringsLen)
                    ah = bk_hash_bytes_acc(ah, strings + cfg->acc_sym1_off, cfg->acc_sym1_len);
                if (cfg->acc_sym2_len > 0 && (size_t)cfg->acc_sym2_off + cfg->acc_sym2_len <= stringsLen)
                    ah = bk_hash_bytes_acc(ah, strings + cfg->acc_sym2_off, cfg->acc_sym2_len);
                if (ah != _lastAccessoryHash || (cfg->acc_tex_id != 0u && _accessoryView.artworkView.image == nil)) {
                    _lastAccessoryHash = ah;
                    UIColor *btnTint = (accTintFlag != 0u && cfg->acc_tint_a > 0.001f)
                        ? [UIColor colorWithRed:cfg->acc_tint_r green:cfg->acc_tint_g blue:cfg->acc_tint_b alpha:cfg->acc_tint_a]
                        : nil;
                    [_accessoryView updateTitle:bk_hosted_str(strings, stringsLen, cfg->acc_title_off, cfg->acc_title_len)
                                       subtitle:bk_hosted_str(strings, stringsLen, cfg->acc_sub_off, cfg->acc_sub_len)
                                           sym1:bk_hosted_str(strings, stringsLen, cfg->acc_sym1_off, cfg->acc_sym1_len)
                                         btn1Id:cfg->acc_btn1_id
                                           sym2:bk_hosted_str(strings, stringsLen, cfg->acc_sym2_off, cfg->acc_sym2_len)
                                         btn2Id:cfg->acc_btn2_id
                                   artworkTexId:cfg->acc_tex_id
                                    placeholder:bk_hosted_str(strings, stringsLen, cfg->acc_ph_off, cfg->acc_ph_len)
                                     buttonTint:btnTint];
                }
            } else if (_tabController.bottomAccessory) {
                UITabBarController *tbc = _tabController;
                BOOL anim = !bk_reduce_motion_enabled();
                bk_after_frame(^{
                    if (tbc.bottomAccessory) [tbc setBottomAccessory:nil animated:anim];
                });
                _lastAccessoryHash = 0;
            }
        }
#endif
    } else if (_tabController) {
        [self detachChildVC:_tabController];
        for (BKIOSHostedTabSlotVC *tab in _tabSlotVCs) [self detachTabStack:tab];
        _tabController = nil;
        _accessoryView = nil;
        [_tabSlotVCs removeAllObjects];
        _hostedTabs = nil;
        _lastTabsHash = 0;
        _lastAccessoryHash = 0;
    }

    // A message can change while its button still looks identical. A deferred rebuild above
    // leaves the old buttons and their generation in place until the next successful sync.
    bk_ring_bar_synced(bk_slot_get(canvas.bkHandle));
    _tabEnabled = wantTab;

    // 2. Setup/update active UINavigationController (per-tab in multi-surface tabbed mode so switching tabs
    //    preserves every tab's scroll views, search bar, refresh spinner, and nav stack completely intact!)
    UINavigationController *activeNav = nil;
    BKIOSHostedTabSlotVC *selSlot = nil;
    if (wantTab) {
        [self attachChildVC:_tabController toParent:root];
        if (_currentSelectedTab < _tabSlotVCs.count) {
            selSlot = _tabSlotVCs[_currentSelectedTab];
        } else if ([_tabController.selectedViewController isKindOfClass:[BKIOSHostedTabSlotVC class]]) {
            selSlot = (BKIOSHostedTabSlotVC *)_tabController.selectedViewController;
        }
    }
    BOOL folding = wantNav && [self activeSplitHolder] != nil;
    if (folding && [self waitForBackBeforeReplacingStack]) return;
    _navEnabled = wantNav;
    if (wantNav) {
        // Detach any hosted split controller on the active container when switching back to single-column nav
        if (selSlot && selSlot.bkSplitHolder) {
            [selSlot.bkSplitHolder endSlide];
            [self detachChildVC:selSlot.bkSplitHolder.splitVC];
            selSlot.bkSplitHolder = nil;
        } else if (!wantTab && _rootSplitHolder) {
            [_rootSplitHolder endSlide];
            [self detachChildVC:_rootSplitHolder.splitVC];
            _rootSplitHolder = nil;
        }
        if (wantMulti && wantTab && selSlot) {
            if (!selSlot.bkTabNavController) {
                selSlot.bkTabNavController = [self makeNavControllerMultiSurface:YES];
            }
            activeNav = selSlot.bkTabNavController;
            [self applyNavAppearance:activeNav cfg:cfg];
            [self attachChildVC:activeNav toParent:selSlot];
        } else {
            if (!_navController) {
                _navController = [self makeNavControllerMultiSurface:wantMulti];
            }
            activeNav = _navController;
            [self applyNavAppearance:activeNav cfg:cfg];
            if (wantTab && selSlot) {
                [self attachChildVC:activeNav toParent:selSlot];
            } else if (!wantTab) {
                [self attachChildVC:activeNav toParent:root];
            }
        }
    } else if (_navController) {
        [self detachChildVC:_navController];
        _navController = nil;
    }

    // 3. Sync navigation stack levels
    if (wantNav && activeNav && levelCount > 0) {
        BOOL wantCancel = NO;
        if (!wantMulti) {
            BOOL wantInteractive = (cfg->nav_flags & BK_HNAV_INTERACTIVE_POP) != 0u;
            BOOL wantFinish = (cfg->nav_flags & BK_HNAV_INTERACTIVE_FIN) != 0u;
            wantCancel = (cfg->nav_flags & BK_HNAV_INTERACTIVE_CAN) != 0u;

            if (wantInteractive && !_interactivePopActive && activeNav.viewControllers.count > 1) {
                _interactivePop = [[UIPercentDrivenInteractiveTransition alloc] init];
                _interactivePopActive = YES;
                _suppressPopEvent = YES;
                BKIOSDrivenPop *pop = [BKIOSDrivenPop new];
                pop.driver = _interactivePop;
                _navTransitioning = YES;
                __weak typeof(self) weakSelf = self;
                pop.onComplete = ^{
                    weakSelf.navTransitioning = NO;
                    [weakSelf.canvasView requestDisplayLinkWake:YES];
                };
                activeNav.delegate = pop;
                [activeNav popViewControllerAnimated:YES];
                activeNav.delegate = self;
                _suppressPopEvent = NO;
            }
            if (_interactivePopActive && _interactivePop) {
                if (wantFinish) {
                    _interactivePopActive = NO;
                    if (bk_own(activeNav).bkAppDepth > 0) bk_own(activeNav).bkAppDepth--;
                    [_interactivePop finishInteractiveTransition];
                    _interactivePop = nil;
                } else if (wantCancel || !wantInteractive) {
                    [self cancelDrivenPop];
                } else {
                    CGFloat p = fmax(0.001, fmin(0.999, (CGFloat)cfg->swipe_back_progress));
                    [_interactivePop updateInteractiveTransition:p];
                }
            }
        }

        [self tellPopsOf:activeNav];
        BOOL blocked = [self mustWait:activeNav toShow:levelCount of:activeNav.viewControllers.count];
        BOOL singleCancelGuard = !wantMulti && ((wantCancel && _navTransitioning) ||
                                                (_navTransitioning && activeNav.viewControllers.count < levelCount));
        if (!_interactivePopActive && !singleCancelGuard) {
            NSArray<UIViewController *> *curVCs = activeNav.viewControllers;
            size_t curN = curVCs.count;
            BOOL anim = !folding && !bk_reduce_motion_enabled() && curN > 0;

            // Update existing shared levels in place (titles, buttons, search controller)
            BOOL anyExplicitSearch = NO;
            for (size_t i = 0; i < levelCount; i++) {
                if ((levels[i].pad & BK_HNAV_LV_SEARCHABLE) != 0u) { anyExplicitSearch = YES; break; }
            }
            size_t shared = curN < levelCount ? curN : levelCount;
            for (size_t i = 0; i < shared; i++) {
                if ([curVCs[i] isKindOfClass:[BKIOSNavPageViewController class]]) {
                    BKIOSNavPageViewController *pvc = (BKIOSNavPageViewController *)curVCs[i];
                    [self configureNavPage:pvc
                                     level:&levels[i]
                                   buttons:buttons buttonCount:btnCount
                                 menuItems:menuItems menuItemCount:menuItemCount
                                   strings:strings stringsLen:stringsLen];
                    [self syncSearchControllerOnPage:pvc
                                               level:&levels[i]
                                                 cfg:cfg
                                             strings:strings stringsLen:stringsLen
                                   anyExplicitSearch:anyExplicitSearch
                                        isFirstLevel:(i == 0)];
                    if (pvc.bkZoomHandle && pvc.bkZoomHandle.sourceCanvas && (levels[i].pad & BK_HNAV_LV_ZOOM) != 0u) {
                        uint32_t zid = levels[i].zoom_source_id ?: (0x7A000000u | (uint32_t)i);
                        CGRect zr = CGRectMake(levels[i].zoom_x, levels[i].zoom_y, levels[i].zoom_w, levels[i].zoom_h);
                        BOOL hasAl = (levels[i].pad & BK_HNAV_LV_ZOOM_ALIGN) != 0u && levels[i].align_w > 0.5f && levels[i].align_h > 0.5f;
                        CGRect al = hasAl ? CGRectMake(levels[i].align_x, levels[i].align_y, levels[i].align_w, levels[i].align_h) : CGRectNull;
                        [pvc.bkZoomHandle.sourceCanvas syncZoomHandle:pvc.bkZoomHandle
                                                             sourceId:zid
                                                                 rect:zr
                                                         cornerRadius:levels[i].zoom_corner_radius
                                                             hasAlign:hasAl
                                                            alignRect:al
                                                      dismissDisabled:NO];
                    }
                }
            }

            // A single Metal canvas can only draw the new page. Preserve the last committed
            // contents of the old page for UIKit's slide and for a subsequent partial swipe.
            if (!blocked && !wantMulti && levelCount != curN && curN > 0) {
                BKIOSNavPageViewController *old = (BKIOSNavPageViewController *)curVCs.lastObject;
                if ([old isKindOfClass:BKIOSNavPageViewController.class]) [old preserveCanvas:self.canvasView];
            }
            if (!blocked) {
                if (levelCount > curN && !self.pendingPages) {
                    NSMutableArray<UIViewController *> *nextVCs = [curVCs mutableCopy];
                    for (size_t i = curN; i < levelCount; i++) {
                        BKIOSNavPageViewController *pvc = [self makeNavPageAtLevel:(uint32_t)i multiSurface:wantMulti];
                        [self configureNavPage:pvc level:&levels[i]
                                       buttons:buttons buttonCount:btnCount
                                     menuItems:menuItems menuItemCount:menuItemCount
                                       strings:strings stringsLen:stringsLen];
                        [self syncSearchControllerOnPage:pvc
                                                   level:&levels[i]
                                                     cfg:cfg
                                                 strings:strings stringsLen:stringsLen
                                       anyExplicitSearch:anyExplicitSearch
                                            isFirstLevel:(i == 0)];
                        if (wantMulti && (levels[i].pad & BK_HNAV_LV_ZOOM) != 0u &&
                            levels[i].zoom_w > 0.5f && levels[i].zoom_h > 0.5f) {
                            BKIOSCanvasView *srcCv = self.canvasView;
                            if (i > 0 && nextVCs.count >= i) {
                                UIViewController *prevVC = nextVCs[i - 1];
                                if ([prevVC isKindOfClass:[BKIOSNavPageViewController class]] &&
                                    ((BKIOSNavPageViewController *)prevVC).bkSurfaceCanvas) {
                                    srcCv = ((BKIOSNavPageViewController *)prevVC).bkSurfaceCanvas;
                                }
                            }
                            BKIOSZoomHandle *zh = [[BKIOSZoomHandle alloc] init];
                            zh.sourceCanvas = srcCv;
                            zh.sourceId = levels[i].zoom_source_id ?: (0x7A000000u | (uint32_t)i);
                            zh.liveRect = CGRectMake(levels[i].zoom_x, levels[i].zoom_y, levels[i].zoom_w, levels[i].zoom_h);
                            zh.lastCfgRect = zh.liveRect;
                            zh.cornerRadius = fmax(0.0, (CGFloat)levels[i].zoom_corner_radius);
                            zh.sourceVisible = YES;
                            zh.hasAlignRect = (levels[i].pad & BK_HNAV_LV_ZOOM_ALIGN) != 0u && levels[i].align_w > 0.5f && levels[i].align_h > 0.5f;
                            zh.alignRect = zh.hasAlignRect ? CGRectMake(levels[i].align_x, levels[i].align_y, levels[i].align_w, levels[i].align_h) : CGRectNull;
                            zh.dimBlur = (levels[i].pad & BK_HNAV_LV_ZOOM_DIM_BLUR) != 0u;
                            zh.dimmingAlpha = -1.0f;
                            zh.dismissDisabled = NO;
                            pvc.bkZoomHandle = zh;
                        }
                        [nextVCs addObject:pvc];
                    }
                    uint32_t targetDepth = (uint32_t)(levelCount - 1);
                    if (wantMulti) {
                        // Pre-size new pages so this frame draws frame 0 (and attaches their UIScrollView
                        // & calls ios_zoom_alignment) before UIKit pushes them right after commit!
                        for (size_t i = curN; i < levelCount; i++) {
                            nextVCs[i].view.frame = activeNav.view.bounds;
                        }
                        self.pendingPages = nextVCs;
                        UINavigationController *nav = activeNav;
                        NSArray<UIViewController *> *pushVCs = [nextVCs copy];
                        __weak typeof(self) weakSelf = self;
                        bk_after_frame(^{
                            BKIOSHostedBarsManager *s = weakSelf;
                            if (!s) return;
                            UIViewController *topPush = pushVCs.lastObject;
                            // Guarantee the pushed page draws frame 0 (presenting Metal pixels and
                            // recording ios_zoom_alignment) BEFORE UIKit starts pushViewController:
                            // even if the app called ios_hosted_bars_sync after ios_page_begin!
                            if ([topPush isKindOfClass:[BKIOSNavPageViewController class]]) {
                                BKIOSNavPageViewController *zp = (BKIOSNavPageViewController *)topPush;
                                if (zp.bkSurfaceCanvas && !zp.bkSurfaceCanvas.bkHasPresentedFrame && s.canvasView) {
                                    [s.canvasView runPreTransitionDrawPass];
                                }
                            }
                            s.pendingPages = nil;
                            s.suppressPopEvent = YES;
                            bk_own(nav).bkAppDepth = targetDepth;
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 180000
                            if (@available(iOS 18.0, *)) {
                                if ([topPush isKindOfClass:[BKIOSNavPageViewController class]]) {
                                    BKIOSNavPageViewController *zp = (BKIOSNavPageViewController *)topPush;
                                    if (zp.bkZoomHandle && zp.bkZoomHandle.sourceCanvas) {
                                        [zp.bkZoomHandle.sourceCanvas registerOutgoingZoom:zp.bkZoomHandle];
                                        zp.preferredTransition = [zp.bkZoomHandle.sourceCanvas makeZoomTransitionForHandle:zp.bkZoomHandle];
                                    }
                                }
                            }
#endif
                            if (pushVCs.count == nav.viewControllers.count + 1) {
                                [nav pushViewController:topPush animated:anim];
                            } else {
                                // UIKit puts off several pages at once when they slide in, and has fewer than the app until then, as if
                                // somebody had gone back. After a fold they were open already, so nothing has to slide.
                                [nav setViewControllers:pushVCs animated:NO];
                            }
                            s.suppressPopEvent = NO;
                            [s reattachActiveSearchController];
                        });
                    } else {
                        UINavigationController *nav = activeNav;
                        NSArray<UIViewController *> *pushVCs = [nextVCs copy];
                        __weak typeof(self) weakSelf = self;
                        bk_after_frame(^{
                            BKIOSHostedBarsManager *s = weakSelf;
                            if (!s) return;
                            s.suppressPopEvent = YES;
                            bk_own(nav).bkAppDepth = targetDepth;
                            if (anim) s.navTransitioning = YES;
                            if (pushVCs.count == nav.viewControllers.count + 1) {
                                [nav pushViewController:pushVCs.lastObject animated:anim];
                            } else {
                                [nav setViewControllers:pushVCs animated:NO];
                            }
                            [s reattachCanvasToActiveContainer];
                            s.suppressPopEvent = NO;
                            [s reattachActiveSearchController];
                        });
                    }
                } else if (levelCount < curN) {
                    uint32_t targetDepth = (uint32_t)(levelCount - 1);
                    UINavigationController *nav = activeNav;
                    UIViewController *toVC = curVCs[levelCount - 1];
                    __weak typeof(self) weakSelf = self;
                    bk_after_frame(^{
                        BKIOSHostedBarsManager *s = weakSelf;
                        if (!s) return;
                        s.suppressPopEvent = YES;
                        bk_own(nav).bkAppDepth = targetDepth;
                        if (anim && !wantMulti) s.navTransitioning = YES;
                        if ([nav.viewControllers containsObject:toVC]) {
                            [nav popToViewController:toVC animated:anim];
                            if (!wantMulti) [s reattachCanvasToActiveContainer];
                        }
                        s.suppressPopEvent = NO;
                        [s reattachActiveSearchController];
                    });
                }
            }
        }
    }

    [self reattachActiveSearchController];
    [self reattachCanvasToActiveContainer];
}

- (BKIOSHostedTabSlotVC *)tabSlotOwningNav:(UINavigationController *)nav {
    for (BKIOSHostedTabSlotVC *slotVC in _tabSlotVCs) {
        if (slotVC.bkTabNavController == nav) return slotVC;
    }
    return nil;
}

- (BKIOSSplitHolder *)splitHolderOwningNav:(UINavigationController *)nav outColumn:(uint32_t *)outCol {
    if (!nav) return nil;
    if (_rootSplitHolder) {
        if (_rootSplitHolder.primaryNav == nav) { if (outCol) *outCol = BK_ISPLIT_COL_PRIMARY; return _rootSplitHolder; }
        if (_rootSplitHolder.secondaryNav == nav) { if (outCol) *outCol = BK_ISPLIT_COL_SECONDARY; return _rootSplitHolder; }
    }
    for (BKIOSHostedTabSlotVC *slotVC in _tabSlotVCs) {
        BKIOSSplitHolder *h = slotVC.bkSplitHolder;
        if (!h) continue;
        if (h.primaryNav == nav) { if (outCol) *outCol = BK_ISPLIT_COL_PRIMARY; return h; }
        if (h.secondaryNav == nav) { if (outCol) *outCol = BK_ISPLIT_COL_SECONDARY; return h; }
    }
    return nil;
}

- (BKIOSSplitHolder *)activeSplitHolder {
    if (_tabEnabled) {
        BKIOSHostedTabSlotVC *slotVC = [self activeTabSlotVC];
        if (slotVC && slotVC.bkSplitHolder) return slotVC.bkSplitHolder;
        return nil;
    }
    return _rootSplitHolder;
}

/// As of iOS 26 UIKit takes a swipe back while the page is still on its way in.
static BOOL bk_nav_may_go_back(UINavigationController *nav) {
    if (@available(iOS 26.0, *)) return nav.viewControllers.count > 1;
    return nav.viewControllers.count > 1 && !nav.transitionCoordinator;
}

/// A swipe across the page that begins where the drawing is dragged is that drag, as on a slider. One from the screen's edge
/// always goes back.
static BOOL bk_pan_drags_canvas(UINavigationController *nav, UIGestureRecognizer *pan) {
    BKIOSNavPageViewController *page = (BKIOSNavPageViewController *)nav.topViewController;
    if (pan == nav.interactivePopGestureRecognizer || ![page isKindOfClass:BKIOSNavPageViewController.class]) return NO;
    BKIOSCanvasView *canvas = page.bkSurfaceCanvas ?: page.bkCanvasView;
    if (!canvas) return NO;
    CGPoint pt = [pan locationInView:canvas];
    if ([pan isKindOfClass:UIPanGestureRecognizer.class]) {
        CGPoint moved = [(UIPanGestureRecognizer *)pan translationInView:canvas];
        pt = CGPointMake(pt.x - moved.x, pt.y - moved.y);
    }
    return [canvas dragsAtPoint:pt];
}

// UIGestureRecognizerDelegate (native UIKit swipe-back in multi-surface mode)
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    // Allow interactive swipe-back on either column's navigation controller when split is active
    BKIOSSplitHolder *sh = [self activeSplitHolder];
    if (sh) {
        UINavigationController *navs[2] = { sh.primaryNav, sh.secondaryNav };
        for (int k = 0; k < 2; k++) {
            UINavigationController *n = navs[k];
            if (!n) continue;
            BOOL isPop = (gestureRecognizer == n.interactivePopGestureRecognizer);
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
            if (@available(iOS 26.0, *)) {
                if (gestureRecognizer == n.interactiveContentPopGestureRecognizer) isPop = YES;
            }
#endif
            if (isPop) {
                return bk_nav_may_go_back(n) && !bk_pan_drags_canvas(n, gestureRecognizer);
            }
        }
    }
    UINavigationController *nav = [self activeNavController];
    if (!nav) return NO;
    BOOL isPopGR = (gestureRecognizer == nav.interactivePopGestureRecognizer);
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) {
        if (gestureRecognizer == nav.interactiveContentPopGestureRecognizer) isPopGR = YES;
    }
#endif
    if (isPopGR) {
        return bk_nav_may_go_back(nav) && !bk_pan_drags_canvas(nav, gestureRecognizer);
    }
    return YES;
}

- (NSArray<BKIOSNavPageViewController *> *)ownPagesInNav:(UINavigationController *)nav {
    if (!nav) return @[];
    NSMutableArray<BKIOSNavPageViewController *> *out = [NSMutableArray array];
    for (UIViewController *vc in nav.viewControllers) {
        if ([vc isKindOfClass:[BKIOSNavPageViewController class]]) {
            [out addObject:(BKIOSNavPageViewController *)vc];
        }
    }
    return out;
}

/// Tells the app of the pages UIKit took away, one event for each: it takes one off its own stack for each.
- (void)tellPopsOf:(UINavigationController *)nav to:(uint32_t)depth column:(uint32_t)column surfaceId:(uint32_t)sid {
    BKIOSNavigationController *own = bk_own(nav);
    BkWindowSlot *slot = bk_slot_get(self.canvasView.bkHandle);
    while (slot && own.bkAppDepth > depth) {
        own.bkAppDepth--;
        [self emitNavAction:own.bkAppDepth kind:2u column:column surfaceId:sid owner:own.bkOwnerToken];
        own.bkPopEvent = slot->ev_pushed;
    }
}

/// The same for the pages above `nav`'s top one, if UIKit has decided it: when the finger lifts from a swipe that will finish, long
/// before the page is gone. The page below takes taps from then on, so the app must hear of the pop first, or it would take
/// away the page that such a tap opens. A swipe that may still be given up is none, and one in another tab waits for that tab.
- (void)tellPopsOf:(UINavigationController *)nav {
    if (!nav || _suppressPopEvent || _interactivePopActive || bk_nav_is_undecided(nav)) return;
    uint32_t col = 0u;
    BKIOSSplitHolder *h = [self splitHolderOwningNav:nav outColumn:&col];
    if (h ? h != [self activeSplitHolder] : nav != [self activeNavController]) return;
    [self reportPopsOf:nav column:col split:h != nil];
}

- (void)reportPopsOf:(UINavigationController *)nav column:(uint32_t)col split:(BOOL)split {
    NSArray<BKIOSNavPageViewController *> *pages = [self ownPagesInNav:nav];
    if (pages.count > 0) [self tellPopsOf:nav to:(uint32_t)(pages.count - 1) column:col surfaceId:split ? pages.lastObject.bkSurfaceCanvas.bkSurfaceId : 0u];
}

/// Whether the narrow layout has the second column's page on the list. The app hears of each page that went with it.
- (void)trackSecondaryOf:(BKIOSSplitHolder *)h {
    if (!h.splitVC.isCollapsed) {
        h.secondaryIsUp = NO;
    } else if ([h.primaryNav.viewControllers containsObject:h.secondaryNav]) {
        h.secondaryIsUp = YES;
    } else if (h.secondaryIsUp && !h.expanding && !_suppressPopEvent && !bk_nav_is_undecided(h.primaryNav)) {
        h.secondaryIsUp = NO;
        if (h.lastShowSecondary) {  // the app didn't take it away itself
            h.secondaryPopPending = YES;
            h.lastFlags &= ~BK_ISPLIT_SHOW_SECONDARY;  // a fold before this tab returns must show the list
        }
    }
}

- (void)noteSecondaryOf:(BKIOSSplitHolder *)h {
    [self trackSecondaryOf:h];
    if (h == [self activeSplitHolder]) [self tellSecondaryPopOf:h];
}

- (void)tellSecondaryPopOf:(BKIOSSplitHolder *)h {
    if (!h.secondaryPopPending) return;
    BkWindowSlot *slot = bk_slot_get(self.canvasView.bkHandle);
    if (!slot) return;
    h.secondaryPopPending = NO;
    h.lastShowSecondary = NO;
    h.secondaryPopped = YES;
    [self tellPopsOf:h.secondaryNav to:0u column:BK_ISPLIT_COL_SECONDARY surfaceId:0u];
    [self emitNavAction:0u kind:2u column:BK_ISPLIT_COL_SECONDARY surfaceId:0u owner:bk_own(h.secondaryNav).bkOwnerToken];
    bk_own(h.primaryNav).bkPopEvent = bk_own(h.secondaryNav).bkPopEvent = slot->ev_pushed;
}

- (void)tellPops {
    BKIOSSplitHolder *h = [self activeSplitHolder];
    if (h) [self noteSecondaryOf:h];
    [self tellPopsOf:h ? h.primaryNav : [self activeNavController]];
    [self tellPopsOf:h.secondaryNav];
}

/// Report committed Back before slots move or disappear. Only Blood knows
/// which owners still exist. No selection events are needed, even across polls.
- (BOOL)waitForBackAcrossTabs {
    BkWindowSlot *slot = bk_slot_get(self.canvasView.bkHandle);
    BOOL wait = NO;
    for (BKIOSHostedTabSlotVC *tab in _tabSlotVCs) {
        BKIOSSplitHolder *h = tab.bkSplitHolder;
        UINavigationController *first = h ? h.primaryNav : tab.bkTabNavController;
        UINavigationController *second = h.secondaryNav;
        if (bk_nav_is_undecided(first) || bk_nav_is_undecided(second)) {
            wait = YES;
            continue;
        }
        if (tab.bkTabToken || tab == [self activeTabSlotVC]) {
            if (h) {
                [self trackSecondaryOf:h];
                [self tellSecondaryPopOf:h];
                [self reportPopsOf:second column:BK_ISPLIT_COL_SECONDARY split:YES];
            }
            [self reportPopsOf:first column:BK_ISPLIT_COL_PRIMARY split:h != nil];
        }
        if (bk_event_is_unread(slot, bk_own(first).bkPopEvent) || bk_event_is_unread(slot, bk_own(second).bkPopEvent)) wait = YES;
    }
    return wait;
}

/// A tab can receive Back off screen and return with a different layout. Give the app
/// a tick to apply that Back before building a replacement from its previous path.
- (BOOL)waitForBackBeforeReplacingStack {
    BKIOSSplitHolder *split = [self activeSplitHolder];
    UINavigationController *first = split ? split.primaryNav : [self activeNavController];
    UINavigationController *second = split.secondaryNav;
    if (bk_nav_is_undecided(first) || bk_nav_is_undecided(second)) return YES;
    [self tellPops];
    BkWindowSlot *slot = bk_slot_get(self.canvasView.bkHandle);
    return bk_event_is_unread(slot, bk_own(first).bkPopEvent) || bk_event_is_unread(slot, bk_own(second).bkPopEvent);
}

/// UIKit may have changed the pages of `nav` or decided to. In a narrow split view the second column's page lies on the first
/// column's, and going back takes the whole column away.
- (void)pagesMovedIn:(UINavigationController *)nav {
    uint32_t col = 0u;
    BKIOSSplitHolder *h = [self splitHolderOwningNav:nav outColumn:&col];
    if (h && col == BK_ISPLIT_COL_PRIMARY) [self noteSecondaryOf:h];
    [self tellPopsOf:nav];
    [self.canvasView requestDisplayLinkWake:YES];
}

/// YES while the pages of `nav` can't be changed to `want` pages: the app has not heard yet that UIKit took one away, or UIKit
/// moves them. As of iOS 26 it takes a new page while another one still slides away, and so it opens at once. One more while a
/// page still opens it may put off, and has fewer pages than the app until then, as if somebody had gone back.
- (BOOL)mustWait:(UINavigationController *)nav toShow:(size_t)want of:(size_t)have {
    if (bk_event_is_unread(bk_slot_get(self.canvasView.bkHandle), bk_own(nav).bkPopEvent)) return YES;
    if (!nav.transitionCoordinator) return NO;
    if (@available(iOS 26.0, *)) return want <= have || bk_nav_is_undecided(nav) || bk_nav_opens_page(nav);
    return YES;
}

- (void)navigationController:(UINavigationController *)navigationController
      willShowViewController:(UIViewController *)viewController
                    animated:(BOOL)animated {
    (void)animated;
    if (!_multiSurface) _navTransitioning = animated;
    if (_tabController) {
        BOOL hidden = self.wantTabBarHidden;
        UITabBarController *tbc = _tabController;
        id<UIViewControllerTransitionCoordinator> navTc = navigationController.transitionCoordinator;
        if (@available(iOS 18.0, *)) {
            if (navTc) {
                [navTc notifyWhenInteractionChangesUsingBlock:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                    (void)ctx;
                    if (tbc.isTabBarHidden != hidden) [tbc setTabBarHidden:hidden animated:NO];
                }];
            } else if (tbc.isTabBarHidden != hidden) {
                [tbc setTabBarHidden:hidden animated:NO];
            }
        }
    }
    [self pagesMovedIn:navigationController];
    [self redrawDroppedTilesOfPage:viewController];
    id<UIViewControllerTransitionCoordinator> tc = navigationController.transitionCoordinator;
    if (!tc) return;
    [self keepRowPressInNav:navigationController through:tc];
    __weak typeof(self) weakSelf = self;
    __weak UINavigationController *weakNav = navigationController;
    UIViewController *fromVC = [tc viewControllerForKey:UITransitionContextFromViewControllerKey];
    [tc notifyWhenInteractionChangesUsingBlock:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        (void)ctx;
        [weakSelf pagesMovedIn:weakNav];
    }];
    [tc animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        BKIOSHostedBarsManager *s = weakSelf;
        UINavigationController *n = weakNav;
        if (!s || !n) return;
        if (!ctx.isCancelled && [fromVC isKindOfClass:[BKIOSNavPageViewController class]] && ![n.viewControllers containsObject:fromVC]) {
            BKIOSNavPageViewController *fp = (BKIOSNavPageViewController *)fromVC;
            if (fp.bkZoomHandle && fp.bkZoomHandle.sourceCanvas) {
                [fp.bkZoomHandle.sourceCanvas releaseOutgoingZoom:fp.bkZoomHandle];
                fp.bkZoomHandle = nil;
            }
        }
        // Keep active top page's zoom source hidden while zoomed page stays up (after push or cancelled pop!)
        UIViewController *topAfter = n.topViewController;
        if ([topAfter isKindOfClass:[BKIOSNavPageViewController class]]) {
            BKIOSNavPageViewController *tp = (BKIOSNavPageViewController *)topAfter;
            if (tp.bkZoomHandle && tp.bkZoomHandle.sourceView) {
                tp.bkZoomHandle.sourceView.alpha = 0.0;
            }
        }
        [s pagesMovedIn:n];
    }];
}

- (void)navigationController:(UINavigationController *)navigationController
       didShowViewController:(UIViewController *)viewController
                    animated:(BOOL)animated {
    (void)animated;
    // Without an animation nothing has taken the grey off the row that led away from here.
    if ([viewController isKindOfClass:[BKIOSNavPageViewController class]]) {
        [((BKIOSNavPageViewController *)viewController).bkSurfaceCanvas endRowPress:NO];
    }
    if (![self splitHolderOwningNav:navigationController outColumn:NULL]) {
        _navTransitioning = NO;
        [self reattachCanvasToActiveContainer];
    }
    [self applyTabBarHidden:self.wantTabBarHidden animated:NO];
    [self reattachActiveSearchController];
    [self pagesMovedIn:navigationController];
    [self redrawDroppedTilesOfPage:viewController];
}

/// The row that leads to a page is grey while the page is there. It loses its grey as the page goes, with a finger too.
- (void)keepRowPressInNav:(UINavigationController *)nav through:(id<UIViewControllerTransitionCoordinator>)tc {
    UIViewController *from = [tc viewControllerForKey:UITransitionContextFromViewControllerKey];
    UIViewController *to = [tc viewControllerForKey:UITransitionContextToViewControllerKey];
    BOOL push = from && [nav.viewControllers containsObject:from];
    UIViewController *list = push ? from : to;
    if ([list isKindOfClass:[BKIOSNavPageViewController class]]) {
        [((BKIOSNavPageViewController *)list).bkSurfaceCanvas rowPressForTransition:tc arriving:!push];
    }
}

- (void)redrawDroppedTilesOfPage:(UIViewController *)page {
    if ([page isKindOfClass:[BKIOSNavPageViewController class]]) {
        [((BKIOSNavPageViewController *)page).bkSurfaceCanvas redrawDroppedTiles];
    }
}

// UITabBarControllerDelegate
- (void)handleSelectedTabSlot:(UIViewController *)vc forceReselect:(BOOL)forceReselect {
    if (![vc isKindOfClass:[BKIOSHostedTabSlotVC class]]) return;
    BKIOSHostedTabSlotVC *slotVC = (BKIOSHostedTabSlotVC *)vc;
    uint32_t idx = slotVC.bkTabIndex;
    BOOL changed = (idx != _currentSelectedTab);
    BOOL reselected = !changed || forceReselect;
    // UIKit tells of one tap through several delegate methods. After the first of them the new tab is the current one.
    BOOL sameOwner = slotVC.bkTabToken == _lastTabEventToken && (slotVC.bkTabToken != 0 || idx == _lastTabEventIdx);
    if (reselected && self.tabChangedInThisTap && sameOwner) return;
    if (changed) {
        [self endAllSplitSlides];
        self.tabChangedInThisTap = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ weakSelf.tabChangedInThisTap = NO; });
    }
    _currentSelectedTab = idx;
    [self reattachCanvasToActiveContainer];
    [self reattachActiveSearchController];
    [self applyTabBarHidden:self.wantTabBarHidden animated:NO];
    if (!_suppressTabEvent) {
        double now = CACurrentMediaTime();
        // Deduplicate shouldSelectTab + didSelectTab + didSelectViewController firing in the same tap
        if (sameOwner && (now - _lastTabEventTime) < 0.04) {
            return;
        }
        _lastTabEventTime = now;
        _lastTabEventIdx = idx;
        _lastTabEventToken = slotVC.bkTabToken;
        [self emitTabSelected:slotVC reselected:reselected];
    }
    if (changed) {
        UIViewController *top = slotVC.bkTabNavController.topViewController;
        if ([top isKindOfClass:[BKIOSNavPageViewController class]]) {
            BKIOSCanvasView *pageCanvas = ((BKIOSNavPageViewController *)top).bkSurfaceCanvas;
            if (pageCanvas && pageCanvas.bkHasPresentedFrame) {
                // Draw a returning tab synchronously before UIKit commits the tab switch so
                // neither tiled nor untiled pages flash a blank or stale first frame.
                [pageCanvas redrawSynchronouslyBeforeTransition];
                if (_tabController && _tabController.view.window) {
                    [_tabController.view layoutIfNeeded];
                }
                [CATransaction flush];
            }
        } else {
            [self redrawDroppedTilesOfPage:[self activeNavController].topViewController];
        }
    }
}

- (BOOL)tabBarController:(UITabBarController *)tabBarController shouldSelectViewController:(UIViewController *)viewController {
    if (!_suppressTabEvent && viewController == tabBarController.selectedViewController) {
        [self handleSelectedTabSlot:viewController forceReselect:YES];
    }
    return YES;
}

- (void)tabBarController:(UITabBarController *)tabBarController didSelectViewController:(UIViewController *)viewController {
    (void)tabBarController;
    [self handleSelectedTabSlot:viewController forceReselect:NO];
}

#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 180000
- (BOOL)tabBarController:(UITabBarController *)tabBarController shouldSelectTab:(UITab *)tab API_AVAILABLE(ios(18.0)) {
    if (!_suppressTabEvent && tab == tabBarController.selectedTab) {
        UIViewController *vc = tab.viewController ?: tabBarController.selectedViewController;
        [self handleSelectedTabSlot:vc forceReselect:YES];
    }
    return YES;
}

- (void)tabBarController:(UITabBarController *)tabBarController didSelectTab:(UITab *)selectedTab previousTab:(UITab *)previousTab API_AVAILABLE(ios(18.0)) {
    UIViewController *vc = selectedTab.viewController ?: tabBarController.selectedViewController;
    [self handleSelectedTabSlot:vc forceReselect:(selectedTab == previousTab)];
}
#endif

- (uint32_t)fillPageInfoForLevel:(uint32_t)level outInfo:(BkSurfaceInfo *)outInfo {
    if (outInfo) memset(outInfo, 0, sizeof(BkSurfaceInfo));
    UINavigationController *nav = [self activeNavController];
    if (!_multiSurface || !_navEnabled || !nav) {
        return 0u;
    }
    BKIOSNavPageViewController *pvc = nil;
    NSArray<UIViewController *> *pages = self.pendingPages ?: nav.viewControllers;
    if (level < pages.count) {
        UIViewController *vc = pages[level];
        if ([vc isKindOfClass:[BKIOSNavPageViewController class]]) {
            pvc = (BKIOSNavPageViewController *)vc;
        }
    }
    BOOL inTrans = NO;
    id<UIViewControllerTransitionCoordinator> tc = nav.transitionCoordinator;
    if (tc) {
        UIViewController *fromVC = [tc viewControllerForKey:UITransitionContextFromViewControllerKey];
        UIViewController *toVC = [tc viewControllerForKey:UITransitionContextToViewControllerKey];
        if (!pvc && [fromVC isKindOfClass:[BKIOSNavPageViewController class]] &&
            ((BKIOSNavPageViewController *)fromVC).bkLevelIndex == level && level <= bk_own(nav).bkAppDepth) {
            pvc = (BKIOSNavPageViewController *)fromVC;
        }
        if (!pvc && [toVC isKindOfClass:[BKIOSNavPageViewController class]] &&
            ((BKIOSNavPageViewController *)toVC).bkLevelIndex == level) {
            pvc = (BKIOSNavPageViewController *)toVC;
        }
        if (pvc && (fromVC == pvc || toVC == pvc)) inTrans = YES;
    }
    if (!pvc) return 0u;
    BKIOSCanvasView *cv = pvc.bkSurfaceCanvas;
    if (!cv) return 0u;

    BOOL isTop = (pvc == nav.topViewController) || (pvc == pages.lastObject);
    BOOL visible = isTop || inTrans;
    [cv fillSurfaceInfo:outInfo visible:visible dismissed:NO detent:0u];
    return visible ? 1u : 0u;
}

- (UIView *)accessoryZoomSourceView {
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) {
        if (_tabController && _tabController.bottomAccessory && _tabController.bottomAccessory.contentView) {
            return _tabController.bottomAccessory.contentView;
        }
    }
#endif
    return _accessoryView;
}

- (void)fillLayout:(BkHostedBarsLayout *)outLayout primaryScroll:(BKIOSHostedScrollEntry *)primaryScroll {
    if (!outLayout) return;
    memset(outLayout, 0, sizeof(BkHostedBarsLayout));
    BKIOSCanvasView *canvas = self.canvasView;
    UINavigationController *nav = [self activeNavController];
    outLayout->hosted_nav_active = _navEnabled ? 1u : 0u;
    outLayout->hosted_tab_active = _tabEnabled ? 1u : 0u;
    outLayout->selected_tab = _currentSelectedTab;
    NSArray<UIViewController *> *effPages = self.pendingPages ?: nav.viewControllers;
    outLayout->nav_depth = (effPages && effPages.count > 0)
        ? (uint32_t)(effPages.count - 1) : 0u;

    if (canvas) {
        UIView *refView = canvas;
        if (_multiSurface && nav && nav.topViewController && [nav.topViewController isKindOfClass:[BKIOSNavPageViewController class]]) {
            BKIOSCanvasView *pageCV = ((BKIOSNavPageViewController *)nav.topViewController).bkSurfaceCanvas;
            if (pageCV && pageCV.window) refView = pageCV;
        } else {
            BKIOSSplitHolder *sh = [self activeSplitHolder];
            if (sh) {
                UINavigationController *pickNav = (sh.splitVC.isCollapsed && sh.lastShowSecondary) ? sh.secondaryNav : sh.primaryNav;
                NSArray<BKIOSNavPageViewController *> *own = [self ownPagesInNav:pickNav];
                BKIOSCanvasView *pageCV = own.lastObject.bkSurfaceCanvas;
                if (pageCV && pageCV.window) refView = pageCV;
            }
        }
        UIEdgeInsets sa = refView.safeAreaInsets;
        outLayout->safe_top = (float)sa.top;
        outLayout->safe_left = (float)sa.left;
        outLayout->safe_bottom = (float)sa.bottom;
        outLayout->safe_right = (float)sa.right;

        if (_navEnabled && nav && !nav.navigationBarHidden) {
            CGRect nb = [nav.navigationBar convertRect:nav.navigationBar.bounds toView:refView];
            outLayout->nav_bar_bottom_y = (float)CGRectGetMaxY(nb);
        } else {
            outLayout->nav_bar_bottom_y = (float)sa.top;
        }
        // Never latch a monotonic max restingTopInset: always report live adjustedContentInset.top or nav_bar_bottom_y!
        CGFloat liveTop = outLayout->nav_bar_bottom_y;
        if (primaryScroll && primaryScroll.usesAutoInset && primaryScroll.scrollView &&
            primaryScroll.scrollView.adjustedContentInset.top > 1.0) {
            liveTop = bk_hosted_scroll_top(primaryScroll);
        }
        outLayout->nav_resting_top_y = (float)liveTop;
        for (int li = 0; li < 4; li++) {
            outLayout->nav_level_resting_top[li] = (float)liveTop;
        }

        if (_accessoryView && _accessoryView.window) {
            CGRect ar = [_accessoryView convertRect:_accessoryView.bounds toView:refView];
            outLayout->acc_x = (float)ar.origin.x;
            outLayout->acc_y = (float)ar.origin.y;
            outLayout->acc_w = (float)ar.size.width;
            outLayout->acc_h = (float)ar.size.height;
            outLayout->acc_inline = _accessoryView.isInlineEnv ? 1u : 0u;
        }
        if (_tabEnabled && _tabController && _tabController.tabBar && !_tabController.tabBar.hidden) {
            BOOL minTab = (_accessoryView && _accessoryView.isInlineEnv) ||
                          (_tabController.tabBar.bounds.size.width > 1.0 &&
                           _tabController.tabBar.bounds.size.width < refView.bounds.size.width * 0.48 &&
                           refView.bounds.size.width < 600.0);
            outLayout->tab_minimized = minTab ? 1u : 0u;
        }
    }
}
