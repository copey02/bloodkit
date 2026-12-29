
// ----------------------------------------------------------------------------
// Hosted Native UIScrollView Management & UIScrollViewDelegate
// ----------------------------------------------------------------------------

// Touch changes and scrollViewDidScroll: wake us directly. Only a held swipe row needs polling.
- (BOOL)hasMovingSwipeRow {
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.scrollView && !e.scrollView.hidden && [e.swipeHost heldRowMoves]) return YES;
    }
    for (BKIOSCanvasView *sub in _subSurfaces.allValues) {
        if (sub.window && [sub hasMovingSwipeRow]) return YES;
    }
    return NO;
}

- (BKIOSHostedScrollEntry *)hostedScrollEntryForScrollView:(UIScrollView *)sv {
    if (![sv isKindOfClass:[BKIOSHostedScrollView class]]) return nil;
    uint32_t sid = ((BKIOSHostedScrollView *)sv).bkScrollId;
    return _hostedScrolls[@(sid)];
}

- (BKIOSHostedScrollEntry *)hostedScrollEntryAtCanvasPoint:(CGPoint)pt {
    BKIOSHostedScrollEntry *best = nil;
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.occluded || e.scrollView.hidden || !e.scrollView.userInteractionEnabled) continue;
        CGRect clipInCanvas = e.clipView.frame;
        if (!CGRectContainsPoint(clipInCanvas, pt)) continue;
        if (!best || e.zIndex >= best.zIndex) best = e;
    }
    return best;
}

/// Finds the active hosted UIScrollView enclosing `rectInCanvas` at a compatible z-layer so hosted
/// controls & text fields can mount inside it (receiving native UIScrollEdgeEffect blur under nav/tab
/// bars AND native UIKit pan/momentum/sheet-handoff scrolling when dragged!).
- (BKIOSHostedScrollView *)containingHostedScrollForRect:(CGRect)rectInCanvas zIndex:(int32_t)zIndex {
    if (CGRectIsEmpty(rectInCanvas)) return nil;
    CGPoint mid = CGPointMake(CGRectGetMidX(rectInCanvas), CGRectGetMidY(rectInCanvas));
    BKIOSHostedScrollEntry *best = nil;
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.occluded || !e.scrollView || e.scrollView.hidden || !e.scrollView.userInteractionEnabled) continue;
        // Skip scroll views belonging to a lower modal layer (zIndex differs by a hit_layer_base step >= 100)
        if (zIndex - e.zIndex >= 80) continue;
        CGRect clipInCanvas = e.clipView.frame;
        if (!CGRectContainsPoint(clipInCanvas, mid) && !CGRectIntersectsRect(clipInCanvas, rectInCanvas)) continue;
        if (!best || e.zIndex >= best.zIndex) best = e;
    }
    return best ? best.scrollView : nil;
}

static void bk_mount_wrapper_in_container(UIView *wrapper, UIView *container, BKIOSHostedScrollView *hostSV) {
    if (!wrapper || !container) return;
    if (hostSV && container == hostSV) {
        if (wrapper.superview != hostSV) {
            UIView *anchor = hostSV.bkSwipeCollectionView ?: hostSV.bkTouchForwardView;
            if (anchor && anchor.superview == hostSV) {
                [hostSV insertSubview:wrapper aboveSubview:anchor];
            } else {
                [hostSV insertSubview:wrapper atIndex:0];
            }
        }
    } else if (wrapper.superview != container) {
        [container addSubview:wrapper];
    }
}

/// Three fingers of VoiceOver. UIKit scrolls the views a row lies in, but the rows here are only drawn, and the scroll view
/// lies over them. As in a table view, the gesture moves by what is visible, and at the top it pulls to refresh.
- (BOOL)scrollForVoiceOverAt:(CGPoint)pt direction:(UIAccessibilityScrollDirection)direction {
    BOOL up = direction == UIAccessibilityScrollDirectionUp || direction == UIAccessibilityScrollDirectionPrevious;
    if (!up && direction != UIAccessibilityScrollDirectionDown && direction != UIAccessibilityScrollDirectionNext) return NO;
    // A row just out of sight counts too.
    CGRect b = CGRectInset(self.bounds, 1.0, 1.0);
    pt = CGPointMake(fmin(fmax(pt.x, CGRectGetMinX(b)), CGRectGetMaxX(b)), fmin(fmax(pt.y, CGRectGetMinY(b)), CGRectGetMaxY(b)));
    BKIOSHostedScrollEntry *e = [self hostedScrollEntryAtCanvasPoint:pt];
    if (!e) return NO;
    BKIOSHostedScrollView *sv = e.scrollView;
    UIEdgeInsets in = sv.adjustedContentInset;
    CGFloat top = -in.top, end = fmax(top, sv.contentSize.height - sv.bounds.size.height + in.bottom), now = sv.contentOffset.y;
    if (up && now <= top + 1.0) {
        UIRefreshControl *rc = e.refreshControl;
        if (!rc || rc.isRefreshing) return NO;
        [rc beginRefreshing];
        e.voiceOverPulls = YES;
        [sv setContentOffset:CGPointMake(sv.contentOffset.x, top - rc.bounds.size.height) animated:YES];
        [rc sendActionsForControlEvents:UIControlEventValueChanged];
        UIAccessibilityPostNotification(UIAccessibilityPageScrolledNotification, rc.accessibilityLabel);
        return YES;
    }
    CGFloat page = fmax(44.0, sv.bounds.size.height - in.top - in.bottom), to = fmin(end, fmax(top, up ? now - page : now + page));
    if (fabs(to - now) < 1.0) return NO;
    e.voiceOverScrolls = YES;
    [sv setContentOffset:CGPointMake(sv.contentOffset.x, to) animated:YES];
    return YES;
}

- (void)onHostedRefreshTriggered:(UIRefreshControl *)rc {
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.refreshControl == rc) {
            e.dirtyRefreshTriggered = YES;
            e.refreshBeganAt = CACurrentMediaTime();
            e.refreshEndPending = NO;
            e.scrollView.bkRefreshBeganAt = e.refreshBeganAt;
            [self requestDisplayLinkWake:YES];
            break;
        }
    }
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    BKIOSHostedScrollEntry *e = [self hostedScrollEntryForScrollView:scrollView];
    if (e) {
        double now = CACurrentMediaTime();
        double baseT = (double)bk_hosted_scroll_top(e);
        double normY = (double)scrollView.contentOffset.y + baseT;
        double dt = now - e.lastOffsetTime;
        double visH = fmax(200.0, (double)scrollView.bounds.size.height);
        if (fabs(normY - e.lastOffsetY) > visH * 1.5) {
            e.velocityY = 0.0f;
        } else if (dt > 0.001 && dt < 0.25) {
            float inst = (float)((normY - e.lastOffsetY) / dt);
            e.velocityY = e.velocityY * 0.65f + inst * 0.35f;
        } else if (dt >= 0.25) {
            e.velocityY = 0.0f;
        }
        e.lastOffsetY = normY;
        e.lastOffsetTime = now;

        if (e.tilePool) {
            // If scrollView width changed mid-scroll (e.g. iPhone rotation), skip tile-only fast path and force full redraw!
            if (e.tilePool.tileWidthPt > 1.0f && fabs((double)scrollView.bounds.size.width - (double)e.tilePool.tileWidthPt) > 1.5) {
                [self requestDisplayLinkWake:YES];
                return;
            }
            CGFloat sc = (self.window && self.window.screen.scale >= 1.0) ? self.window.screen.scale : 2.0;
            CGRect visR = CGRectMake(scrollView.contentOffset.x, scrollView.contentOffset.y,
                                     scrollView.bounds.size.width, scrollView.bounds.size.height);
            float dirtyY0 = 0.0f, dirtyY1 = 0.0f;
            uint32_t needs = [e.tilePool checkNeedsFillForVisibleRect:visR
                                                          contentSize:scrollView.contentSize
                                                                scale:sc
                                                                 velX:0.0f
                                                                 velY:e.velocityY
                                                           outDirtyY0:&dirtyY0
                                                           outDirtyY1:&dirtyY1];
            if (needs == 0u) {
                // All visible + lookahead IOSurface tiles are already live inside UIScrollView:
                // Core Animation moves them in the same commit at locked 120 Hz with 0 ms Blood CPU!
                _tileHitAxStale = YES;
                bk_scroll_log_record_tile_miss(0u);
                return;
            }
            if (!g_in_frame_tick) {
                _tileHitAxStale = YES;
                BKIOSCanvasView *master = _isSubSurface ? _masterCanvas : self;
                if (master) {
                    [master runTileFillPassForScrollId:e.scrollId dirtyY0:dirtyY0 dirtyY1:dirtyY1];
                    return;
                }
            }
            return;
        }
    }
    // Per-frame silhouette sampling tracks interactive keyboard dismissal / floating keyboards.
    if (_hostedBars == nil || _wantsKeyboard || [self hasFocusedHostedTextInput]) [self sampleKeyboardGuide];
    [self requestDisplayLinkWake:YES];
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    _axFollowId = 0u; // the finger decides now where the page is
    [self endRowPress:NO];
    BKIOSHostedScrollEntry *e = [self hostedScrollEntryForScrollView:scrollView];
    if (e) {
        e.goesToTop = NO;
        e.pendingScrollAnimUntil = 0.0;
        bk_scroll_log_begin(e.scrollId, self.metalLayer, self.window, e.tilePool ? scrollView : nil);
        if (e.tilePool) return;
    }
    [self requestDisplayLinkWake:YES];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    BKIOSHostedScrollEntry *e = [self hostedScrollEntryForScrollView:scrollView];
    if (!decelerate) {
        if (e) {
            e.velocityY = 0.0f;
            if (e.tilePool) {
                CGRect visR = CGRectMake(scrollView.contentOffset.x, scrollView.contentOffset.y,
                                         scrollView.bounds.size.width, scrollView.bounds.size.height);
                [e.tilePool trimIdleForVisibleRect:visR contentSize:scrollView.contentSize];
                bk_scroll_log_schedule_finish(e.scrollId, self.window);
                if (_tileHitAxStale && !g_in_frame_tick) {
                    [self settleTileHitAxIfNeeded];
                }
                return;
            }
            bk_scroll_log_schedule_finish(e.scrollId, self.window);
        }
        [self requestDisplayLinkWake:YES];
    } else if (!e || !e.tilePool) {
        [self requestDisplayLinkWake:YES];
    }
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    BKIOSHostedScrollEntry *e = [self hostedScrollEntryForScrollView:scrollView];
    if (e) {
        e.velocityY = 0.0f;
        if (e.tilePool) {
            CGRect visR = CGRectMake(scrollView.contentOffset.x, scrollView.contentOffset.y,
                                     scrollView.bounds.size.width, scrollView.bounds.size.height);
            [e.tilePool trimIdleForVisibleRect:visR contentSize:scrollView.contentSize];
            bk_scroll_log_schedule_finish(e.scrollId, self.window);
            if (_tileHitAxStale && !g_in_frame_tick) {
                [self settleTileHitAxIfNeeded];
            }
            return;
        }
        bk_scroll_log_schedule_finish(e.scrollId, self.window);
    }
    [self requestDisplayLinkWake:YES];
}

- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)scrollView {
    BKIOSHostedScrollEntry *e = [self hostedScrollEntryForScrollView:scrollView];
    if (e.voiceOverScrolls) {
        e.voiceOverScrolls = NO;
        bk_after_frame(^{ UIAccessibilityPostNotification(UIAccessibilityPageScrolledNotification, nil); });
    }
    if (e) {
        e.velocityY = 0.0f;
        e.pendingScrollAnimUntil = 0.0;
        // An answer to VoiceOver's pull that came on the way to the spinner took its room away, but not the scroll there.
        CGFloat top = -scrollView.adjustedContentInset.top;
        BOOL pulled = e.voiceOverPulls;
        e.voiceOverPulls = NO;
        if (pulled && !e.refreshControl.isRefreshing && !scrollView.isTracking && scrollView.contentOffset.y < top - 1.0) {
            [scrollView setContentOffset:CGPointMake(scrollView.contentOffset.x, top) animated:YES];
        } else if (e.goesToTop && !scrollView.isTracking && fabs(scrollView.contentOffset.y - top) > 0.5) {
            // The bar now stands otherwise than when the page last rested at its top.
            e.openBar = bk_hosted_scroll_bar_height(scrollView);
            e.openBarHasSearch = bk_hosted_scroll_shows_search(scrollView);
            [scrollView setContentOffset:CGPointMake(scrollView.contentOffset.x, top) animated:YES];
        }
        e.goesToTop = NO;
        if (e.tilePool) {
            CGRect visR = CGRectMake(scrollView.contentOffset.x, scrollView.contentOffset.y,
                                     scrollView.bounds.size.width, scrollView.bounds.size.height);
            [e.tilePool trimIdleForVisibleRect:visR contentSize:scrollView.contentSize];
            bk_scroll_log_schedule_finish(e.scrollId, self.window);
            if (_tileHitAxStale && !g_in_frame_tick) {
                [self settleTileHitAxIfNeeded];
            }
            return;
        }
        bk_scroll_log_schedule_finish(e.scrollId, self.window);
    }
    [self requestDisplayLinkWake:YES];
}

- (BOOL)scrollViewShouldScrollToTop:(UIScrollView *)scrollView {
    BKIOSHostedScrollEntry *e = [self hostedScrollEntryForScrollView:scrollView];
    if (e) {
        e.goesToTop = fabs(scrollView.contentOffset.y + scrollView.adjustedContentInset.top) > 0.5;
        bk_scroll_log_begin(e.scrollId, self.metalLayer, self.window, e.tilePool ? scrollView : nil);
    }
    return YES;
}

- (void)scrollViewDidScrollToTop:(UIScrollView *)scrollView {
    BKIOSHostedScrollEntry *e = [self hostedScrollEntryForScrollView:scrollView];
    if (e) {
        e.dirtyScrolledToTop = YES;
        e.goesToTop = NO;
        e.velocityY = 0.0f;
        if (e.tilePool) {
            CGRect visR = CGRectMake(scrollView.contentOffset.x, scrollView.contentOffset.y,
                                     scrollView.bounds.size.width, scrollView.bounds.size.height);
            [e.tilePool trimIdleForVisibleRect:visR contentSize:scrollView.contentSize];
        }
        bk_scroll_log_schedule_finish(e.scrollId, self.window);
    }
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_STATUS_BAR_TAP;
        bk_slot_push_event(slot, ev);
    }
    [self requestDisplayLinkWake:YES];
}

static UIScrollViewKeyboardDismissMode bk_kb_dismiss_mode(uint32_t m) {
    if (m == BK_NSV_KB_DISMISS_ON_DRAG) return UIScrollViewKeyboardDismissModeOnDrag;
    if (m == BK_NSV_KB_DISMISS_INTERACTIVE) return UIScrollViewKeyboardDismissModeInteractive;
    return UIScrollViewKeyboardDismissModeNone;
}

#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
static void bk_apply_scroll_edge_style(UIScrollEdgeEffect *edge, uint32_t style) API_AVAILABLE(ios(26.0)) {
    if (!edge) return;
    if (style == BK_NSV_EDGE_NONE) {
        edge.hidden = YES;
    } else {
        edge.hidden = NO;
        if (style == BK_NSV_EDGE_SOFT) {
            edge.style = [UIScrollEdgeEffectStyle softStyle];
        } else if (style == BK_NSV_EDGE_HARD) {
            edge.style = [UIScrollEdgeEffectStyle hardStyle];
        } else {
            edge.style = [UIScrollEdgeEffectStyle automaticStyle];
        }
    }
}
#endif

/// Scrolls the field with the cursor clear of a keyboard that came up or grew. UIKit moves a field into view when it
/// gets the focus, which is before the keyboard's room is there, and not again.
- (void)revealFocusedFieldInScroll:(BKIOSHostedScrollEntry *)entry {
    BKIOSHostedScrollView *sv = entry.scrollView;
    if (sv.isDragging) return;
    UIView *field = nil;
    for (BKIOSHostedTextEntry *t in _hostedTextFields.allValues) {
        if (t.controlIsFirstResponder && [t.wrapper isDescendantOfView:sv]) field = t.controlView;
    }
    if (!field) return;
    entry.pendingScrollAnimUntil = CACurrentMediaTime() + 0.65;
    __weak typeof(self) weakSelf = self;
    bk_after_frame(^{
        if (!field.isFirstResponder || ![field isDescendantOfView:sv]) return;
        CGRect r = field.bounds;
        if ([field isKindOfClass:[UITextView class]]) {  // may be taller than the room that is left
            UITextView *tv = (UITextView *)field;
            if (tv.selectedTextRange) r = CGRectIntersection([tv caretRectForPosition:tv.selectedTextRange.end], tv.bounds);
            if (CGRectIsNull(r)) r = field.bounds;
        }
        [sv scrollRectToVisible:CGRectInset([field convertRect:r toView:sv], 0.0, -10.0) animated:YES];
        [weakSelf requestDisplayLinkWake:YES];
    });
}

/// A page that can be pulled may change what it shows while it loads: no rows and then a list, or another list. The scroll
/// view with the spinner stays then, and the new content takes it over. One that has scrolled away from its top goes, and
/// gives the navigation bar its room back first.
- (BKIOSHostedScrollEntry *)takeOverRefreshingScrollFor:(const BkNativeScrollRegion *)r among:(const BkNativeScrollRegion *)regions
                                                  count:(size_t)count {
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        BOOL stays = !e.refreshControl;
        for (size_t i = 0; i < count && !stays; i++) stays = regions[i].scroll_id == e.scrollId;
        CGRect f = e.clipView.frame;
        if (stays || fabs(f.origin.x - r->x) > 0.5 || fabs(f.origin.y - r->y) > 0.5 || fabs(f.size.width - r->w) > 0.5) continue;
        BKIOSHostedScrollView *sv = e.scrollView;
        if ((r->flags & BK_NSV_REFRESH_CTRL) == 0u || sv.contentOffset.y > 1.0 - sv.adjustedContentInset.top) {
            [e.refreshControl endRefreshing];
            sv.refreshControl = nil;
            e.refreshControl = nil;
            continue;
        }
        [self emptyHostedScroll:e];
        [_hostedScrolls removeObjectForKey:@(e.scrollId)];
        e.scrollId = r->scroll_id;
        sv.bkScrollId = r->scroll_id;
        e.velocityY = 0.0f;
        _hostedScrolls[@(r->scroll_id)] = e;
        return e;
    }
    return nil;
}

- (void)emptyHostedScroll:(BKIOSHostedScrollEntry *)e {
    if (e.tilePool) [e.tilePool clearAll];
    e.tilePool = nil;
    [e.tileContainer removeFromSuperview];
    e.tileContainer = nil;
    [e.swipeHost teardown];
    e.swipeHost = nil;
}

/// Tells the author once, a second after the first list, that BKTiledScroll does nothing in this app. In the simulator only.
static void bk_tell_ignored_tiles(void) {
#if TARGET_OS_SIMULATOR || TARGET_OS_MACCATALYST
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *warn = getenv("BK_DEV_WARN");
        if (warn && strcmp(warn, "0") == 0) return;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (bk_tiled_scroll_is_ignored())
                fputs("[BloodKit] Warning: BKTiledScroll has no effect here. Only lists of the declarative layer are drawn in tiles.\n", stderr);
        });
    });
#endif
}

- (void)syncNativeScrollRegions:(const BkNativeScrollRegion *)regions count:(size_t)regionCount
                      occluders:(const BkTextOccluder *)occluders occluderCount:(size_t)occCount {
    if (!_scrollHost) return;
    BOOL upsertOnly = (regionCount > 0 && (regions[0].flags & BK_NSV_UPSERT_ONLY) != 0u);
    if (!upsertOnly) _tileHitAxStale = NO;

    NSMutableSet<NSNumber *> *seen = [NSMutableSet setWithCapacity:regionCount];
    NSMutableArray<BKIOSHostedScrollEntry *> *ordered = [NSMutableArray arrayWithCapacity:regionCount];
    BKIOSHostedScrollEntry *primaryScrollToTop = nil;
    BKIOSHostedScrollEntry *primaryEdgeEntry = nil;

    for (size_t i = 0; i < regionCount; i++) {
        const BkNativeScrollRegion *r = &regions[i];
        if (r->scroll_id == 0u) continue;
        NSNumber *key = @(r->scroll_id);
        [seen addObject:key];

        BKIOSHostedScrollEntry *entry = _hostedScrolls[key];
        BOOL isNew = NO, tookOver = NO;
        if (!entry) tookOver = (entry = [self takeOverRefreshingScrollFor:r among:regions count:regionCount]) != nil;
        if (!entry) {
            isNew = YES;
            entry = [[BKIOSHostedScrollEntry alloc] init];
            entry.scrollId = r->scroll_id;
            entry.clipView = [[BKIOSPassThroughView alloc] initWithFrame:CGRectZero];
            entry.clipView.backgroundColor = [UIColor clearColor];
            entry.clipView.clipsToBounds = YES;
            entry.clipView.accessibilityElementsHidden = NO;

            BKIOSHostedScrollView *sv = [[BKIOSHostedScrollView alloc] initWithFrame:CGRectZero];
            sv.bkScrollId = r->scroll_id;
            sv.bkCanvasView = self;
            sv.delegate = self;
            entry.scrollView = sv;
            [entry.clipView addSubview:sv];
            [_scrollHost addSubview:entry.clipView];
            _hostedScrolls[key] = entry;
            bk_tell_ignored_tiles();
        }

        BKIOSHostedScrollView *sv = entry.scrollView;
        entry.zIndex = r->z_index;
        sv.bkZ = r->z_index;
        BOOL isOccluded = (r->flags & BK_NSV_OCCLUDED) != 0u;
        BOOL isLight = (r->flags & BK_NSV_LIGHT_MODE) != 0u;
        BOOL wantBounceY = (r->flags & BK_NSV_BOUNCE_Y) != 0u;
        BOOL wantBounceX = (r->flags & BK_NSV_BOUNCE_X) != 0u;
        BOOL wantIndY = (r->flags & BK_NSV_SHOW_IND_Y) != 0u;
        BOOL wantIndX = (r->flags & BK_NSV_SHOW_IND_X) != 0u;
        BOOL wantPaging = (r->flags & BK_NSV_PAGING) != 0u;
        BOOL wantRefresh = (r->flags & BK_NSV_REFRESH_CTRL) != 0u;
        BOOL isRefreshing = (r->flags & BK_NSV_REFRESHING) != 0u;
        BOOL wantScrollsToTop = (r->flags & BK_NSV_SCROLLS_TO_TOP) != 0u;
        BOOL allowH = (r->flags & BK_NSV_ALLOW_H_SCROLL) != 0u || wantBounceX || (r->content_w > (double)r->w + 1.0);

        entry.occluded = isOccluded;
        sv.bkOccluded = isOccluded;
        sv.bkAllowsHorizontal = allowH;
        entry.wantsEdgeEffect = (r->top_edge_style != BK_NSV_EDGE_NONE ||
                                 r->left_edge_style != BK_NSV_EDGE_NONE ||
                                 r->bottom_edge_style != BK_NSV_EDGE_NONE ||
                                 r->right_edge_style != BK_NSV_EDGE_NONE);

        // Compute clipped host frame & inner scroll frame
        CGRect rawRect = CGRectMake(r->x, r->y, fmaxf(0.0f, r->w), fmaxf(0.0f, r->h));
        CGRect clipRect = rawRect;
        if (r->clip_w > 0.5f && r->clip_h > 0.5f) {
            CGRect cr = CGRectMake(r->clip_x, r->clip_y, r->clip_w, r->clip_h);
            clipRect = CGRectIntersection(rawRect, cr);
            if (CGRectIsNull(clipRect)) clipRect = CGRectZero;
        }
        BOOL visible = !CGRectIsEmpty(clipRect) && rawRect.size.width > 1.0 && rawRect.size.height > 1.0;

        // Apply contentSize & contentInset BEFORE frame so UIKit never spuriously clamps contentOffset to 0!
        CGSize targetCS = CGSizeMake(fmax(0.0, r->content_w), fmax(0.0, r->content_h));
        entry.latestRequestedContentH = (double)targetCS.height;
        BOOL deferShrink = (entry.swipeHost && [entry.swipeHost isDeferringScrollContentShrink] &&
                            targetCS.height < sv.contentSize.height - 0.25);
        if (!deferShrink &&
            (fabs(sv.contentSize.width - targetCS.width) > 0.25 || fabs(sv.contentSize.height - targetCS.height) > 0.25)) {
            // On a turned phone the content and the frame both get shorter. The frame goes first, or UIKit finds that the short
            // content fits the tall frame and scrolls to the top.
            if (!isNew && visible && targetCS.height < sv.contentSize.height && rawRect.size.height < sv.frame.size.height - 0.1) {
                CGRect low = sv.frame;
                low.size.height = rawRect.size.height;
                sv.frame = low;
            }
            sv.contentSize = targetCS;
        }

        UIEdgeInsets targetInset = UIEdgeInsetsMake(r->inset_top, r->inset_left, r->inset_bottom, r->inset_right);
        CGFloat extraBot = fmaxf(0.0f, r->extra_inset_bottom);
        entry.rawOriginY = (double)rawRect.origin.y;

        BOOL inHostedBars = _isSubSurface
            ? (_bkOwnerVC && ([_bkOwnerVC isKindOfClass:[BKIOSNavPageViewController class]] ||
                              ([_bkOwnerVC isKindOfClass:[BKIOSHostedSheetVC class]] && ((BKIOSHostedSheetVC *)_bkOwnerVC).bkHasNavBar) ||
                              _bkOwnerVC.navigationController != nil || _bkOwnerVC.tabBarController != nil))
            : (_hostedBars && (_hostedBars.navEnabled || _hostedBars.tabEnabled));
        BOOL useAutoInset = inHostedBars && (r->inset_top <= 0.1f && r->inset_bottom <= 0.1f);

        if ((r->flags & BK_NSV_UNTILED) != 0u && entry.tilePool) {
            [entry.tilePool clearAll];
            entry.tilePool = nil;
            [entry.tileContainer removeFromSuperview];
            entry.tileContainer = nil;
        }

        // Capture prior effective offset ONLY for explicit auto<->manual mode transitions
        BOOL prevAutoInset = entry.usesAutoInset;
        CGFloat prevBaseL = sv.adjustedContentInset.left;
        CGFloat prevBaseT = sv.adjustedContentInset.top;
        double prevNormX = isNew
            ? ((r->flags & BK_NSV_SET_OFFSET) ? r->set_offset_x : 0.0)
            : ((double)sv.contentOffset.x + (double)prevBaseL);
        double prevNormY = isNew
            ? ((r->flags & BK_NSV_SET_OFFSET) ? r->set_offset_y : 0.0)
            : ((double)sv.contentOffset.y + (double)prevBaseT);

        entry.usesAutoInset = useAutoInset;
        BOOL modeSwitched = (!isNew && prevAutoInset != useAutoInset);
        CGFloat prevExtraBot = entry.extraInsetBottom;
        entry.extraInsetBottom = extraBot;
        UIEdgeInsets own = useAutoInset ? UIEdgeInsetsMake(0.0, 0.0, extraBot, 0.0)
            : UIEdgeInsetsMake(targetInset.top, targetInset.left, targetInset.bottom + extraBot, targetInset.right);
        UIEdgeInsets oldOwn = entry.ownInsets;
        BOOL ownChanged = (fabs(oldOwn.top - own.top) > 0.1 || fabs(oldOwn.left - own.left) > 0.1 ||
                           fabs(oldOwn.bottom - own.bottom) > 0.1 || fabs(oldOwn.right - own.right) > 0.1);

        if (useAutoInset) {
            if (sv.contentInsetAdjustmentBehavior != UIScrollViewContentInsetAdjustmentAutomatic) {
                sv.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAutomatic;
            }
            if (ownChanged || modeSwitched) {
                bk_hosted_scroll_set_own_insets(entry, own);
                sv.verticalScrollIndicatorInsets = own;
                sv.horizontalScrollIndicatorInsets = UIEdgeInsetsZero;
            }
            if (modeSwitched) {
                [sv layoutIfNeeded];
                CGFloat curL = sv.adjustedContentInset.left;
                CGFloat curT = sv.adjustedContentInset.top;
                double restoreY = fmax(0.0, prevNormY);
                if (!sv.isDragging && !sv.isDecelerating) {
                    sv.contentOffset = CGPointMake((CGFloat)(prevNormX - curL), (CGFloat)(restoreY - curT));
                }
            } else if (isNew && (r->flags & BK_NSV_SET_OFFSET) == 0u) {
                UIViewController *ownerVC = _isSubSurface ? _bkOwnerVC : (_hostedBars ? [_hostedBars activeContentViewController] : nil);
                BOOL hidesSearch = (ownerVC && ownerVC.navigationItem.searchController != nil &&
                                    ownerVC.navigationItem.hidesSearchBarWhenScrolling);
                if (!hidesSearch) {
                    [sv layoutIfNeeded];
                    CGFloat adjTop = sv.adjustedContentInset.top;
                    if (adjTop > 0.5) {
                        sv.contentOffset = CGPointMake(-sv.adjustedContentInset.left, -adjTop);
                    }
                }
            }
        } else {
            if (sv.contentInsetAdjustmentBehavior != UIScrollViewContentInsetAdjustmentNever) {
                sv.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
            }
            if (isNew || modeSwitched || ownChanged) {
                double restoreY = modeSwitched ? fmax(0.0, prevNormY) : prevNormY;
                bk_hosted_scroll_set_own_insets(entry, own);
                sv.verticalScrollIndicatorInsets = UIEdgeInsetsMake(own.top, 0.0, own.bottom, 0.0);
                sv.horizontalScrollIndicatorInsets = UIEdgeInsetsMake(0.0, own.left, 0.0, own.right);
                if (!sv.isDragging && !sv.isDecelerating) {
                    UIEdgeInsets all = sv.contentInset;
                    sv.contentOffset = CGPointMake((CGFloat)(prevNormX - all.left), (CGFloat)(restoreY - all.top));
                }
            }
        }

        if (visible) {
            entry.clipView.hidden = NO;
            sv.hidden = NO;
            BOOL interact = !isOccluded;
            entry.clipView.userInteractionEnabled = interact;
            sv.userInteractionEnabled = interact;
            if (fabs(entry.clipView.frame.origin.x - clipRect.origin.x) > 0.1 ||
                fabs(entry.clipView.frame.origin.y - clipRect.origin.y) > 0.1 ||
                fabs(entry.clipView.frame.size.width - clipRect.size.width) > 0.1 ||
                fabs(entry.clipView.frame.size.height - clipRect.size.height) > 0.1) {
                entry.clipView.frame = clipRect;
            }
            CGRect innerFrame = CGRectMake(rawRect.origin.x - clipRect.origin.x,
                                           rawRect.origin.y - clipRect.origin.y,
                                           rawRect.size.width, rawRect.size.height);
            if (fabs(sv.frame.origin.x - innerFrame.origin.x) > 0.1 ||
                fabs(sv.frame.origin.y - innerFrame.origin.y) > 0.1 ||
                fabs(sv.frame.size.width - innerFrame.size.width) > 0.1 ||
                fabs(sv.frame.size.height - innerFrame.size.height) > 0.1) {
                sv.frame = innerFrame;
            }
        } else {
            entry.clipView.hidden = YES;
            sv.hidden = YES;
            entry.clipView.userInteractionEnabled = NO;
            sv.userInteractionEnabled = NO;
        }

        if (visible && extraBot > prevExtraBot + 0.5) [self revealFocusedFieldInScroll:entry];

        sv.alwaysBounceVertical = wantBounceY;
        sv.alwaysBounceHorizontal = wantBounceX;
        sv.bounces = (wantBounceY || wantBounceX);
        sv.showsVerticalScrollIndicator = wantIndY;
        sv.showsHorizontalScrollIndicator = wantIndX;
        sv.pagingEnabled = wantPaging;
        sv.keyboardDismissMode = bk_kb_dismiss_mode(r->kb_dismiss_mode);
        sv.indicatorStyle = isLight ? UIScrollViewIndicatorStyleBlack : UIScrollViewIndicatorStyleWhite;
        sv.overrideUserInterfaceStyle = isLight ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;

        // Native UIRefreshControl lifecycle: 450 ms minimum dwell + deferred offscreen beginRefreshing.
        entry.loads = wantRefresh && isRefreshing;
        sv.bkRefreshLoads = entry.loads;
        if (wantRefresh && !entry.refreshControl) {
            UIRefreshControl *rc = [[UIRefreshControl alloc] init];
            [rc addTarget:self action:@selector(onHostedRefreshTriggered:) forControlEvents:UIControlEventValueChanged];
            entry.refreshControl = rc;
            sv.refreshControl = rc;
        }
        UIRefreshControl *rc = entry.refreshControl;
        if (rc && !wantRefresh) {
            entry.refreshControl = nil;
            sv.bkRefreshLoads = NO;
            sv.bkRefreshBeginPending = NO;
            bk_after_frame(^{ [sv bkEndRefreshing:rc]; if (sv.refreshControl == rc) sv.refreshControl = nil; });
        } else if (rc) {
            if (entry.loads && !rc.isRefreshing) {
                // Offscreen programmatic beginRefreshing is dropped by iOS 17+; defer until onscreen.
                if (sv.window && sv.superview && sv.bounds.size.height > 1.0) {
                    sv.bkRefreshBeginPending = NO;
                    if (!entry.dirtyRefreshTriggered) {
                        __weak BKIOSHostedScrollView *weakSV = sv;
                        __weak UIRefreshControl *weakRC = rc;
                        dispatch_async(dispatch_get_main_queue(), ^{
                            BKIOSHostedScrollView *s = weakSV;
                            UIRefreshControl *r = weakRC;
                            if (!s || !r || !s.bkRefreshLoads || r.isRefreshing) return;
                            if (!s.window || s.superview == nil || s.bounds.size.height <= 1.0) {
                                s.bkRefreshBeginPending = YES;
                                return;
                            }
                            [r beginRefreshing];
                            s.bkRefreshBeganAt = CACurrentMediaTime();
                        });
                    }
                } else {
                    sv.bkRefreshBeginPending = YES;
                }
            } else if (!entry.loads && rc.isRefreshing) {
                double began = sv.bkRefreshBeganAt > 0.0 ? sv.bkRefreshBeganAt : entry.refreshBeganAt;
                double elapsed = CACurrentMediaTime() - began;
                if (began <= 0.0 || elapsed >= 0.45) {
                    bk_after_frame(^{ if (!sv.bkRefreshLoads && rc.isRefreshing) [sv bkEndRefreshing:rc]; });
                } else {
                    // Hold the spinner for the remainder of the 450 ms floor instead of flashing one frame.
                    entry.refreshEndPending = YES;
                    __weak BKIOSHostedScrollView *weakSV = sv;
                    __weak UIRefreshControl *weakRC = rc;
                    int64_t remainNs = (int64_t)((0.45 - elapsed) * NSEC_PER_SEC);
                    if (remainNs < 0) remainNs = 0;
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, remainNs), dispatch_get_main_queue(), ^{
                        BKIOSHostedScrollView *s = weakSV;
                        UIRefreshControl *r = weakRC;
                        if (s && r && s.refreshControl == r && !s.bkRefreshLoads && r.isRefreshing) {
                            [s bkEndRefreshing:r];
                        }
                    });
                }
            } else if (entry.loads && rc.isRefreshing) {
                if (sv.bkRefreshBeganAt <= 0.0) sv.bkRefreshBeganAt = CACurrentMediaTime();
                entry.refreshEndPending = NO;
                entry.refreshBeganAt = sv.bkRefreshBeganAt;
            }
        }

        // Native iOS 26/27 UIScrollEdgeEffect (per-edge automatic/soft/hard/hidden)
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
        if (@available(iOS 26.0, *)) {
            bk_apply_scroll_edge_style(sv.topEdgeEffect, r->top_edge_style);
            bk_apply_scroll_edge_style(sv.leftEdgeEffect, r->left_edge_style);
            bk_apply_scroll_edge_style(sv.bottomEdgeEffect, r->bottom_edge_style);
            bk_apply_scroll_edge_style(sv.rightEdgeEffect, r->right_edge_style);
        }
#endif

        // Higher-z chrome occluders so taps on nav bar / tab bar / floating bars fall through cleanly
        if (occluders && r->occ_count > 0 && (size_t)r->occ_off + (size_t)r->occ_count <= occCount) {
            [sv bkSetOccluders:(occluders + r->occ_off) count:r->occ_count];
        } else {
            [sv bkSetOccluders:NULL count:0];
        }

        // Programmatic scroll request from Blood (scroll to top, scroll to row, speed test, or initial offset)
        if ((r->flags & BK_NSV_SET_OFFSET) != 0u) {
            // A replacement surface must land at the carried offset before
            // its first visible frame, even during a fold transition.
            BOOL anim = !isNew && !tookOver && (r->flags & BK_NSV_SET_ANIMATED) != 0u;
            CGFloat baseL = useAutoInset ? sv.adjustedContentInset.left : targetInset.left;
            CGFloat baseT = useAutoInset ? bk_hosted_scroll_top(entry) : targetInset.top;
            CGFloat baseB = useAutoInset ? sv.adjustedContentInset.bottom : (targetInset.bottom + extraBot);
            double desiredY = r->set_offset_y;
            // Content that comes back into view may have become shorter than the place it was left at.
            if ((isNew || tookOver) && !anim && sv.contentSize.height > 1.0) {
                double visH = fmax(0.0, sv.bounds.size.height - baseT - baseB);
                double maxY = fmax(0.0, sv.contentSize.height - visH);
                if (desiredY > maxY) desiredY = maxY;
                if (desiredY < 0.0) desiredY = 0.0;
            }
            // The top of a page that loads is where its spinner shows
            if (desiredY <= 0.0) baseT = -bk_hosted_scroll_top_offset(entry);
            CGPoint targetPt = CGPointMake((CGFloat)(r->set_offset_x - baseL),
                                           (CGFloat)(desiredY - baseT));
            entry.goesToTop = anim && desiredY <= 0.0 && fabs(sv.contentOffset.y - targetPt.y) > 0.5;
            if (anim) {
                BKIOSHostedScrollView *animSv = sv;
                __weak typeof(self) weakSelf = self;
                entry.pendingScrollAnimUntil = CACurrentMediaTime() + 0.65;
                bk_after_frame(^{
                    [animSv setContentOffset:targetPt animated:YES];
                    [weakSelf requestDisplayLinkWake:YES];
                });
            } else {
                sv.contentOffset = targetPt;
                entry.pendingScrollAnimUntil = CACurrentMediaTime() + 0.12;
            }
            entry.lastOffsetY = desiredY;
            entry.lastOffsetTime = CACurrentMediaTime();
            [self requestDisplayLinkWake:YES];
        } else if ((r->flags & BK_NSV_SHIFT_OFFSET) != 0u) {
            CGFloat baseT = useAutoInset ? bk_hosted_scroll_top(entry) : targetInset.top;
            CGPoint cur = sv.contentOffset;
            CGPoint shifted = CGPointMake(cur.x + (CGFloat)r->set_offset_x,
                                          cur.y + (CGFloat)r->set_offset_y);
            sv.contentOffset = shifted;
            entry.lastOffsetY = (double)shifted.y + (double)baseT;
            entry.lastOffsetTime = CACurrentMediaTime();
            entry.pendingScrollAnimUntil = CACurrentMediaTime() + 0.12;
            [self requestDisplayLinkWake:YES];
        }

        if (visible) bk_hosted_scroll_note_open_top(entry);
        if (visible && !isOccluded && wantScrollsToTop) {
            if (!primaryScrollToTop || entry.zIndex >= primaryScrollToTop.zIndex) {
                primaryScrollToTop = entry;
            }
        }
        if (visible && !isOccluded && entry.wantsEdgeEffect) {
            if (!primaryEdgeEntry || entry.zIndex >= primaryEdgeEntry.zIndex) {
                primaryEdgeEntry = entry;
            }
        }
        [ordered addObject:entry];
    }

    // Enforce exclusive scrollsToTop across all hosted scroll views + VC sentinel
    for (BKIOSHostedScrollEntry *e in ordered) {
        e.scrollView.scrollsToTop = (e == primaryScrollToTop);
    }

    // Sort clipViews in _scrollHost by zIndex (higher z on top, e.g. sheet scroll above list scroll)
    [ordered sortUsingComparator:^NSComparisonResult(BKIOSHostedScrollEntry *a, BKIOSHostedScrollEntry *b) {
        if (a.zIndex < b.zIndex) return NSOrderedAscending;
        if (a.zIndex > b.zIndex) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    // The clip views already at the top of _scrollHost in this order need no move. Bring-to-front is O(n) in the
    // hosted views and touches Core Animation's layer order, so only reorder when it would change anything.
    NSArray<UIView *> *subviews = _scrollHost.subviews;
    NSUInteger n = ordered.count, total = subviews.count;
    BOOL inOrder = total >= n;
    for (NSUInteger i = 0; inOrder && i < n; i++) {
        if (subviews[total - n + i] != ordered[i].clipView) inOrder = NO;
    }
    if (!inOrder) {
        for (BKIOSHostedScrollEntry *e in ordered) {
            [_scrollHost bringSubviewToFront:e.clipView];
        }
    }

    // Remove scroll views no longer emitted in this frame (skipped during mid-frame BK_NSV_UPSERT_ONLY tile flushes!)
    if (!upsertOnly) {
        NSArray<NSNumber *> *allKeys = [_hostedScrolls.allKeys copy];
        for (NSNumber *k in allKeys) {
            if (![seen containsObject:k]) {
                BKIOSHostedScrollEntry *e = _hostedScrolls[k];
                [self emptyHostedScroll:e];
                e.scrollView.delegate = nil;
                [e.clipView removeFromSuperview];
                [_hostedScrolls removeObjectForKey:k];
            }
        }
    }

    // Bind contentScrollView on THIS surface's owning VC (and selected tab slot VC if front page!)
    UIViewController *root = _isSubSurface ? _bkOwnerVC : self.bkRootViewController;
    if (!root && [self.nextResponder isKindOfClass:[UIViewController class]]) {
        root = (UIViewController *)self.nextResponder;
    }
    if (!_isSubSurface && root && [root respondsToSelector:@selector(scrollToTopSentinel)]) {
        UIScrollView *sentinel = [root valueForKey:@"scrollToTopSentinel"];
        if ([sentinel isKindOfClass:[UIScrollView class]]) {
            sentinel.scrollsToTop = (primaryScrollToTop == nil);
        }
    }
    UIViewController *contentVC = _isSubSurface
        ? _bkOwnerVC
        : ((_hostedBars && (_hostedBars.navEnabled || _hostedBars.tabEnabled))
            ? [_hostedBars activeContentViewController]
            : root);
    if (contentVC && !upsertOnly) {
        UIScrollView *desiredEdge = primaryEdgeEntry ? primaryEdgeEntry.scrollView : nil;
        if (_primaryEdgeScroll != desiredEdge || [contentVC contentScrollViewForEdge:NSDirectionalRectEdgeTop] != desiredEdge) {
            _primaryEdgeScroll = desiredEdge;
            [contentVC setContentScrollView:desiredEdge forEdge:NSDirectionalRectEdgeAll];
        }
        if (@available(iOS 26.0, *)) {
            BKIOSHostedBarsManager *bars = _isSubSurface ? _masterCanvas.hostedBars : _hostedBars;
            UIView *chrome = bars.accessoryView;
            if (chrome && [bars activeContentViewController] == contentVC) {
                UIScrollEdgeElementContainerInteraction *binding = nil;
                for (id<UIInteraction> interaction in chrome.interactions) {
                    if ([interaction isKindOfClass:UIScrollEdgeElementContainerInteraction.class]) binding = (id)interaction;
                }
                if (!binding && desiredEdge) {
                    binding = [UIScrollEdgeElementContainerInteraction new];
                    binding.edge = UIRectEdgeBottom;
                    [chrome addInteraction:binding];
                }
                binding.scrollView = desiredEdge;
            }
        }
        // Propagate to the owning tab slot VC (including through UISplitViewController) so tabBarMinimizeBehavior
        // & UITabAccessory inline collapse trigger cleanly!
        if (_isSubSurface) {
            UINavigationController *nav = contentVC.navigationController;
            if (nav && nav.topViewController == contentVC) {
                UIViewController *anc = nav.parentViewController;
                while (anc && ![anc isKindOfClass:[BKIOSHostedTabSlotVC class]]) {
                    anc = anc.parentViewController;
                }
                if ([anc isKindOfClass:[BKIOSHostedTabSlotVC class]]) {
                    if ([anc contentScrollViewForEdge:NSDirectionalRectEdgeBottom] != desiredEdge) {
                        [anc setContentScrollView:desiredEdge forEdge:NSDirectionalRectEdgeAll];
                    }
                }
            }
        } else if (_hostedBars && _hostedBars.tabEnabled && _hostedBars.navEnabled && _hostedBars.tabController) {
            UIViewController *selSlot = _hostedBars.tabController.selectedViewController;
            if (selSlot && selSlot != contentVC && [selSlot contentScrollViewForEdge:NSDirectionalRectEdgeBottom] != desiredEdge) {
                [selSlot setContentScrollView:desiredEdge forEdge:NSDirectionalRectEdgeAll];
            }
        }
    }
}

- (UIScrollView *)bkEdgeScroll { return _primaryEdgeScroll; }

- (uint32_t)pollNativeScrollRegion:(uint32_t)scrollId
                        outOffsetX:(double *)outOffsetX
                        outOffsetY:(double *)outOffsetY
                       outContentY:(double *)outContentY
                           outVelY:(float *)outVelY {
    BKIOSHostedScrollEntry *e = _hostedScrolls[@(scrollId)];
    if (!e || !e.scrollView) {
        if (outOffsetX) *outOffsetX = 0.0;
        if (outOffsetY) *outOffsetY = 0.0;
        if (outContentY) *outContentY = 0.0;
        if (outVelY) *outVelY = 0.0f;
        return 0u;
    }
    BKIOSHostedScrollView *sv = e.scrollView;
    double baseL = e.usesAutoInset ? (double)sv.adjustedContentInset.left : (double)sv.contentInset.left;
    double baseT = (double)bk_hosted_scroll_top(e);
    double normY = (double)sv.contentOffset.y + baseT;
    if (outOffsetX) *outOffsetX = (double)sv.contentOffset.x + baseL;
    if (outOffsetY) *outOffsetY = normY;
    // Exact screen Y of content 0.0: always rawOriginY - contentOffset.y regardless of nav bar, search field, or refresh spinner!
    if (outContentY) *outContentY = e.rawOriginY - (double)[self liveOffsetOf:sv].y;
    if (outVelY) *outVelY = e.velocityY;
    bk_scroll_log_record_sample(scrollId, normY, sv.isDragging, sv.isDecelerating);

    uint32_t fl = BK_NSV_POLL_ACTIVE;
    if (sv.isDragging) fl |= BK_NSV_POLL_DRAGGING;
    if (sv.isDecelerating) fl |= BK_NSV_POLL_DECELERATING;
    if (sv.isTracking) fl |= BK_NSV_POLL_TRACKING;
    if (e.dirtyRefreshTriggered) {
        fl |= BK_NSV_POLL_REFRESH_TRIGGERED;
        e.dirtyRefreshTriggered = NO;
    }
    if (e.refreshControl && e.refreshControl.isRefreshing) fl |= BK_NSV_POLL_REFRESHING;
    if (e.dirtyScrolledToTop) {
        fl |= BK_NSV_POLL_SCROLLED_TO_TOP;
        e.dirtyScrolledToTop = NO;
    }
    return fl;
}

- (uint32_t)peekNativeScrollRegion:(uint32_t)scrollId outOffsetY:(double *)outOffsetY
                       outTopY:(double *)outTopY outVelY:(float *)outVelY {
    BKIOSHostedScrollEntry *e = _hostedScrolls[@(scrollId)];
    if (!e || !e.scrollView) return 0u;
    BKIOSHostedScrollView *sv = e.scrollView;
    double top = (double)sv.contentOffset.y;
    if (outOffsetY) *outOffsetY = top + (double)bk_hosted_scroll_top(e);
    if (outTopY) *outTopY = top;
    if (outVelY) *outVelY = e.velocityY;
    uint32_t fl = BK_NSV_POLL_ACTIVE;
    if (sv.isDragging) fl |= BK_NSV_POLL_DRAGGING;
    if (sv.isDecelerating) fl |= BK_NSV_POLL_DECELERATING;
    if (e.goesToTop) fl |= BK_NSV_POLL_TO_TOP;
    if (e.swipeHost && [e.swipeHost hasHeldRow]) fl |= BK_NSV_POLL_HELD;
    return fl;
}

- (CGFloat)barSlackForScroll:(uint32_t)scrollId {
    BKIOSHostedScrollEntry *e = _hostedScrolls[@(scrollId)];
    UIViewController *vc = self.bkOwnerVC ?: bk_view_owning_vc(self);
    UINavigationController *nav = vc.navigationController;
    if (!e.usesAutoInset || !nav || nav.navigationBarHidden || !nav.navigationBar.prefersLargeTitles) return 0.0;
    UINavigationItem *item = nav.topViewController.navigationItem;
    if (item.largeTitleDisplayMode == UINavigationItemLargeTitleDisplayModeNever) return 0.0;
    static UINavigationBar *plain; // as low as a bar gets
    if (!plain) plain = [UINavigationBar new];
    CGFloat low = plain.intrinsicContentSize.height, slack = nav.navigationBar.bounds.size.height - low;
    // A search field that has a line to itself and stays
    UISearchBar *search = item.searchController.searchBar;
    if (search && !item.hidesSearchBarWhenScrolling && [search isDescendantOfView:nav.navigationBar]) {
        CGRect r = [search convertRect:search.bounds toView:nav.navigationBar];
        if (CGRectGetMinY(r) >= low - 1.0) slack -= r.size.height;
    }
    return MAX(slack, 0.0);
}
