
- (void)resolvedPageBg:(UIColor **)outPage cardBg:(UIColor **)outCard {
    BKIOSCanvasView *canvas = _canvas;
    UITraitCollection *base = canvas ? canvas.traitCollection : [UITraitCollection currentTraitCollection];
    UIUserInterfaceStyle style = _isLightMode ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    UITraitCollection *tc = [base traitCollectionByModifyingTraits:^(id<UIMutableTraits> mt) {
        mt.userInterfaceStyle = style;
    }];
    bk_resolve_grouped_colors(canvas, tc, _isLightMode, outPage, outCard);
}

- (void)holdCell:(BKIOSSwipeRowCell *)cell keepBottomSeparator:(BOOL)keepBotSep createBacking:(BOOL)createBacking {
    if (!cell || cell.holding) return;
    BKIOSCanvasView *canvas = _canvas;
    BKIOSHostedScrollView *sv = _scrollView;
    if (!canvas || !sv) return;
    NSIndexPath *ip = [_collectionView indexPathForCell:cell];
    BKIOSSwipeRowModel *rm = [self rowModelAtIndexPath:ip];
    if (!rm || ip.section < 0 || (NSUInteger)ip.section >= _sections.count) return;
    BKIOSSwipeSectionModel *sm = _sections[(NSUInteger)ip.section];

    CGRect cellInCanvas = [_collectionView convertRect:cell.frame toView:canvas];
    CGRect cellInSV = [_collectionView convertRect:cell.frame toView:sv];
    CGFloat topCrop = fmax(0.0, -cellInCanvas.origin.y);
    NSNumber *key = @(rm.rowId);
    UIImage *img = _rowPictures[key] ?: [canvas snapshotRowForegroundImageForRect:cellInCanvas keepBottomSeparator:keepBotSep];

    if (createBacking) {
        UIColor *pageBg = nil;
        UIColor *cardBg = nil;
        [self resolvedPageBg:&pageBg cardBg:&cardBg];
        UIView *bv = _backingViews[key];
        if (!bv) {
            bv = [[UIView alloc] initWithFrame:cellInSV];
            bv.userInteractionEnabled = NO;
            bv.isAccessibilityElement = NO;
            bv.overrideUserInterfaceStyle = _isLightMode ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
            bv.backgroundColor = pageBg;
            bv.opaque = YES;
            if (ip.item > 0) {
                // SwiftUI hides the separator line above a swiped row too (it belongs to the row above on the canvas).
                UIView *line = [[UIView alloc] initWithFrame:CGRectMake(0.0, -1.0, cellInSV.size.width, 1.0)];
                line.tag = 9001;
                line.userInteractionEnabled = NO;
                line.isAccessibilityElement = NO;
                line.backgroundColor = cardBg;
                line.opaque = YES;
                [bv addSubview:line];
            }
            [sv insertSubview:bv belowSubview:_collectionView];
            _backingViews[key] = bv;
        } else {
            bv.frame = cellInSV;
            bv.backgroundColor = pageBg;
            bv.opaque = YES;
            bv.hidden = NO;
            UIView *line = [bv viewWithTag:9001];
            if (ip.item > 0) {
                if (!line) {
                    line = [[UIView alloc] initWithFrame:CGRectMake(0.0, -1.0, cellInSV.size.width, 1.0)];
                    line.tag = 9001;
                    line.userInteractionEnabled = NO;
                    line.isAccessibilityElement = NO;
                    [bv addSubview:line];
                }
                line.frame = CGRectMake(0.0, -1.0, cellInSV.size.width, 1.0);
                line.backgroundColor = cardBg;
                line.opaque = YES;
                line.alpha = 1.0;
                line.hidden = NO;
            } else if (line) {
                line.hidden = YES;
            }
        }
    }

    [cell bkHoldImage:img topOffset:topCrop restMinX:sm.leadingInset];
    [_heldRowIds addObject:key];
    _collectionView.bkHasHeldRow = YES;
    sv.bkSwipeRowOpen = YES;
}

- (void)holdCell:(BKIOSSwipeRowCell *)cell {
    if (!cell || cell.holding) return;
    [self holdCell:cell keepBottomSeparator:NO createBacking:YES];
    [_canvas clearCanvasTouchesForSwipeTakeover];
    [_canvas requestDisplayLinkWake:YES];
}

/// Whether a row has a line below it once the row at `delIP` is gone.
- (BOOL)row:(NSUInteger)item ofSection:(NSUInteger)section keepsSeparatorWithout:(NSIndexPath *)delIP {
    NSUInteger last = _sections[section].rows.count - 1;
    if (section == (NSUInteger)delIP.section && last == (NSUInteger)delIP.item && last > 0) last--;
    return item < last;
}

/// A page need not be drawn below its edge, so a row that stood there, wholly or partly, may lack its picture.
/// The page has just been drawn again without the row at `delIP`, and there the others stand where they move to.
- (void)completeRowsMovingUpBy:(CGFloat)up without:(NSIndexPath *)delIP {
    BKIOSCanvasView *canvas = _canvas;
    if (!canvas) return;
    for (BKIOSSwipeRowCell *cell in _collectionView.visibleCells) {
        NSIndexPath *ip = [_collectionView indexPathForCell:cell];
        CGRect r = [_collectionView convertRect:cell.frame toView:canvas];
        if (!cell.holding || !ip || [ip compare:delIP] != NSOrderedDescending || CGRectGetMaxY(r) <= canvas.bounds.size.height) continue;
        BOOL line = [self row:(NSUInteger)ip.item ofSection:(NSUInteger)ip.section keepsSeparatorWithout:delIP];
        UIImage *img = [canvas snapshotRowForegroundImageForRect:CGRectOffset(r, 0.0, -up) keepBottomSeparator:line];
        if (!img) continue;
        cell.holding = NO;
        _rowPictures = @{@(cell.bkRowId): img};
        [self holdCell:cell keepBottomSeparator:line createBacking:NO];
    }
    _rowPictures = nil;
}

/// A swiped row hides the line above it. That line comes back while the row at `delIP` closes, as in UIKit's lists.
- (void)showLineAbove:(NSIndexPath *)delIP {
    if (delIP.item <= 0) return;
    UIView *cover = [_backingViews[@([self rowModelAtIndexPath:delIP].rowId)] viewWithTag:9001];
    if (!cover) return;
    BKIOSSwipeRowCell *above = (BKIOSSwipeRowCell *)[_collectionView cellForItemAtIndexPath:
        [NSIndexPath indexPathForItem:delIP.item - 1 inSection:delIP.section]];
    if (above.holding) {  // its picture lies over the cover
        CGSize s = above.contentView.bounds.size;
        cover.frame = CGRectMake(0.0, s.height - 1.0, s.width, 1.0);
        [above.contentView addSubview:cover];
        above.lineCover = cover;
    }
    if (bk_reduce_motion_enabled()) { cover.alpha = 0.0; return; }
    [UIView animateWithDuration:0.25 delay:0.0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ cover.alpha = 0.0; } completion:nil];
}

/// The tiles show the list without the row before the row starts to close, so the rows that move up are pictures taken
/// from the tiles before that.
- (void)takeRowPicturesForDeleteAt:(NSIndexPath *)delIP {
    BKIOSCanvasView *canvas = _canvas;
    _rowPictures = nil;
    if (![canvas bkTiledBgOnly] || !delIP) return;
    NSMutableDictionary<NSNumber *, UIImage *> *pics = [NSMutableDictionary dictionary];
    for (BKIOSSwipeRowCell *cell in _collectionView.visibleCells) {
        NSIndexPath *ip = [_collectionView indexPathForCell:cell];
        BKIOSSwipeRowModel *rm = [self rowModelAtIndexPath:ip];
        if (!rm || [ip isEqual:delIP]) continue;
        UIImage *img = [canvas snapshotRowForegroundImageForRect:[_collectionView convertRect:cell.frame toView:canvas]
                                             keepBottomSeparator:[self row:(NSUInteger)ip.item ofSection:(NSUInteger)ip.section
                                                                      keepsSeparatorWithout:delIP]];
        if (img) pics[@(rm.rowId)] = img;
    }
    _rowPictures = pics;
    _gapPictures = [self gapPicturesFrom:(NSUInteger)delIP.section];
}

/// The headers and footers above a section and each one after it, and those below the last one, as they are now.
- (NSArray<UIImageView *> *)gapPicturesFrom:(NSUInteger)section {
    BKIOSHostedScrollView *sv = _scrollView;
    CGRect seen = CGRectInset(sv.bounds, 0.0, -2.0 * _pendingDestructiveRowH);
    NSMutableArray<UIImageView *> *pics = [NSMutableArray array];
    for (NSUInteger s = section; s <= _sections.count; s++) {
        CGFloat top = s > 0 ? CGRectGetMaxY(_sections[s - 1].rows.lastObject.rectInScroll) : 0.0;
        CGFloat end = s < _sections.count ? _sections[s].rows.firstObject.rectInScroll.origin.y : sv.contentSize.height;
        CGRect gap = CGRectIntersection(CGRectMake(0.0, top, sv.bounds.size.width, fmax(0.0, end - top)), seen);
        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectIsNull(gap) ? CGRectZero : gap];  // off the screen
        if (gap.size.height >= 1.0) iv.image = [_canvas snapshotPreviewImageForRect:[sv convertRect:gap toView:_canvas]];
        iv.isAccessibilityElement = NO;
        [pics addObject:iv];
    }
    return pics;
}

/// Lays the headers and footers below the row at `delIP`, as they were, over the page, which already has them in their
/// new place. The first of them stands above the section of that row, and only goes when that section goes as a whole.
- (NSArray<UIView *> *)holdGapsBelow:(NSIndexPath *)delIP pageBg:(UIColor *)pageBg {
    NSArray<UIImageView *> *pics = _gapPictures ?: [self gapPicturesFrom:(NSUInteger)delIP.section];
    _gapPictures = nil;
    NSArray<UIImageView *> *moving = [pics subarrayWithRange:NSMakeRange(1, pics.count - 1)];
    BOOL wholeSection = _sections[(NSUInteger)delIP.section].rows.count <= 1;
    for (UIImageView *iv in wholeSection ? pics : moving) {
        UIView *ground = [[UIView alloc] initWithFrame:iv.frame];
        if (iv == pics.firstObject) {  // what stands higher up does not change
            CGFloat h = fmin(iv.frame.size.height, moving.firstObject.frame.size.height);
            ground.frame = CGRectMake(iv.frame.origin.x, CGRectGetMaxY(iv.frame) - h, iv.frame.size.width, h);
        }
        ground.backgroundColor = pageBg;
        ground.isAccessibilityElement = NO;
        [_scrollView insertSubview:ground belowSubview:_collectionView];
        [_deleteBackingViews addObject:ground];
    }
    for (UIImageView *iv in wholeSection ? pics : moving) {
        [_scrollView insertSubview:iv belowSubview:_collectionView];
        [_deleteBackingViews addObject:iv];
    }
    return pics;
}

/// What moves the rows now, for what has to keep up with them: a spring, or an even curve when a whole section goes.
- (CABasicAnimation *)motionOfRows:(NSString *)keyPath from:(CGFloat)distance {
    CABasicAnimation *a = nil;
    for (UIView *cell in _collectionView.visibleCells) {
        CAAnimation *of = [cell.layer animationForKey:@"position"];
        if (![of isKindOfClass:[CABasicAnimation class]]) continue;
        a = [of copy];
        break;
    }
    if (!a) {
        CASpringAnimation *spring = [CASpringAnimation animation];
        spring.mass = 1.0;
        spring.stiffness = 533.0;
        spring.damping = 46.2;
        spring.duration = 0.40;
        a = spring;
    }
    a.keyPath = keyPath;
    a.delegate = nil;
    a.additive = YES;
    a.fromValue = @(distance);
    a.toValue = @(0.0);
    a.fillMode = kCAFillModeBackwards;
    a.removedOnCompletion = YES;
    return a;
}

- (void)beginAnimatedDeleteAtIndexPath:(NSIndexPath *)delIP
                     requestedContentH:(double)requestedContentH
                            completion:(void (^)(BOOL))done {
    BKIOSCanvasView *canvas = _canvas;
    BKIOSHostedScrollView *sv = _scrollView;
    if (!canvas || !sv || !delIP || delIP.section < 0 || (NSUInteger)delIP.section >= _sections.count) {
        if (done) bk_after_frame(^{ done(YES); });
        [self clearAllHeldAndReload];
        return;
    }
    BKIOSSwipeSectionModel *delSec = _sections[(NSUInteger)delIP.section];
    if (delIP.item < 0 || (NSUInteger)delIP.item >= delSec.rows.count) {
        if (done) bk_after_frame(^{ done(YES); });
        [self clearAllHeldAndReload];
        return;
    }

    _closingDelete = YES;
    UIUserInterfaceStyle style = _isLightMode ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    UIColor *pageBg = nil;
    [self resolvedPageBg:&pageBg cardBg:nil];

    // Determine whether deleting this row near the bottom of the list will require scrolling back.
    CGRect delRectSV = delSec.rows[(NSUInteger)delIP.item].rectInScroll;
    UIEdgeInsets effInset = (sv.contentInsetAdjustmentBehavior == UIScrollViewContentInsetAdjustmentAutomatic)
        ? sv.adjustedContentInset : sv.contentInset;
    CGFloat newContentH = (requestedContentH > 0.0)
        ? (CGFloat)requestedContentH
        : fmax(0.0, sv.contentSize.height - delRectSV.size.height);
    CGFloat endY = fmax(-effInset.top, newContentH + effInset.bottom - sv.bounds.size.height);
    CGFloat back = sv.contentOffset.y - endY;
    BOOL needsScrollBack = (back > 0.5);
    CGFloat rowsMoveUp = sv.contentSize.height - newContentH;

    // 1. Synchronously snapshot & hold every visible row below delIP (and above delIP too when
    //    scrolling back near the end of the list!) BEFORE BkHost.present_frame replaces _lastUI/_lastCards/_lastGlyphs.
    NSUInteger startSec = needsScrollBack ? 0 : (NSUInteger)delIP.section;
    for (NSUInteger s = startSec; s < _sections.count; s++) {
        BKIOSSwipeSectionModel *sm = _sections[s];
        NSUInteger startItem = (!needsScrollBack && s == (NSUInteger)delIP.section) ? (NSUInteger)(delIP.item + 1) : 0;
        CGFloat minY = CGFLOAT_MAX;
        CGFloat maxY = -CGFLOAT_MAX;
        CGFloat minX = sm.leadingInset;
        CGFloat secW = fmax(1.0, sv.bounds.size.width - sm.leadingInset - sm.trailingInset);

        if (s == (NSUInteger)delIP.section) {
            minY = delRectSV.origin.y;
            maxY = CGRectGetMaxY(delRectSV);
            minX = delRectSV.origin.x;
            secW = delRectSV.size.width;
        }
        for (NSUInteger it = startItem; it < sm.rows.count; it++) {
            CGRect rSV = sm.rows[it].rectInScroll;
            if (rSV.origin.y < minY) minY = rSV.origin.y;
            if (CGRectGetMaxY(rSV) > maxY) maxY = CGRectGetMaxY(rSV);
            if (s == (NSUInteger)delIP.section && it == (NSUInteger)delIP.item) continue;
            NSIndexPath *ip = [NSIndexPath indexPathForItem:(NSInteger)it inSection:(NSInteger)s];
            BKIOSSwipeRowCell *cell = (BKIOSSwipeRowCell *)[_collectionView cellForItemAtIndexPath:ip];
            if (cell && !cell.holding) {
                [self holdCell:cell keepBottomSeparator:[self row:it ofSection:s keepsSeparatorWithout:delIP] createBacking:NO];
            }
        }
        if (maxY > minY) {
            UIView *dbv = [[UIView alloc] initWithFrame:CGRectMake(minX, minY, secW, (maxY - minY) + 1.0)];
            dbv.userInteractionEnabled = NO;
            dbv.isAccessibilityElement = NO;
            dbv.overrideUserInterfaceStyle = style;
            dbv.backgroundColor = pageBg;
            dbv.opaque = YES;
            [sv insertSubview:dbv belowSubview:_collectionView];
            [_deleteBackingViews addObject:dbv];
        }
    }
    _rowPictures = nil;
    NSArray<UIView *> *gaps = [self holdGapsBelow:delIP pageBg:pageBg];

    // 2. Run UIKit's native 0.4s full-red collapse & slide-up animation AFTER CATransaction commit
    //    so CoreAnimation actions are enabled!
    __weak typeof(self) weakSelf = self;
    bk_after_frame(^{
        BKIOSSwipeRowHost *hs = weakSelf;
        if (!hs) {
            if (done) done(NO);
            return;
        }
        [hs showLineAbove:delIP];
        if (!needsScrollBack) [hs completeRowsMovingUpBy:rowsMoveUp without:delIP];
        if (delIP.section < 0 || (NSUInteger)delIP.section >= hs->_sections.count) {
            hs->_closingDelete = NO;
            if (done) done(YES);
            [hs clearAllHeldAndReload];
            return;
        }
        NSMutableArray<BKIOSSwipeSectionModel *> *mutSecs = [hs->_sections mutableCopy];
        BKIOSSwipeSectionModel *curSec = mutSecs[(NSUInteger)delIP.section];
        BOOL deleteWholeSection = (curSec.rows.count <= 1);
        if (deleteWholeSection) {
            [mutSecs removeObjectAtIndex:(NSUInteger)delIP.section];
            // Its header and footer go as well, so the section after it comes further up than by the row.
            BKIOSSwipeSectionModel *next = (NSUInteger)delIP.section < mutSecs.count ? mutSecs[(NSUInteger)delIP.section] : nil;
            next.topInset = fmax(0.0, curSec.topInset + curSec.rows.firstObject.rectInScroll.size.height + next.topInset - rowsMoveUp);
        } else if (delIP.item >= 0 && (NSUInteger)delIP.item < curSec.rows.count) {
            NSMutableArray<BKIOSSwipeRowModel *> *mutRows = [curSec.rows mutableCopy];
            [mutRows removeObjectAtIndex:(NSUInteger)delIP.item];
            BKIOSSwipeSectionModel *newSec = [[BKIOSSwipeSectionModel alloc] init];
            newSec.topInset = curSec.topInset;
            newSec.leadingInset = curSec.leadingInset;
            newSec.trailingInset = curSec.trailingInset;
            newSec.rows = mutRows;
            mutSecs[(NSUInteger)delIP.section] = newSec;
        }
        hs->_sections = mutSecs;
        [hs->_collectionView performBatchUpdates:^{
            if (deleteWholeSection) {
                [hs->_collectionView deleteSections:[NSIndexSet indexSetWithIndex:(NSUInteger)delIP.section]];
            } else {
                [hs->_collectionView deleteItemsAtIndexPaths:@[delIP]];
            }
        } completion:^(BOOL finished) {
            (void)finished;
            BKIOSSwipeRowHost *s2 = weakSelf;
            if (!s2) return;
            BKIOSHostedScrollView *sv2 = s2->_scrollView;
            if (sv2) {
                [sv2.layer removeAnimationForKey:@"bk_swipe_back"];
                if (fabs(sv2.contentSize.height - newContentH) > 0.25) {
                    sv2.contentSize = CGSizeMake(sv2.contentSize.width, newContentH);
                }
            }
            s2->_closingDelete = NO;
            [s2 clearAllHeldAndReload];
            s2->_lastLayoutHash = 0ULL;
            [UIView performWithoutAnimation:^{
                [s2->_collectionView reloadData];
                [s2->_collectionView layoutIfNeeded];
            }];
            [s2.canvas requestDisplayLinkWake:YES];
        }];
        // Call done(YES) AFTER performBatchUpdates: called before, UIKit takes the red button away immediately.
        if (done) done(YES);

        [hs->_collectionView layoutIfNeeded];
        for (UIView *gap in gaps) {
            if (gap == gaps.firstObject) {
                [UIView performWithoutAnimation:^{ gap.alpha = 0.0; }];
                [gap.layer addAnimation:[hs motionOfRows:@"opacity" from:1.0] forKey:@"bk_fade"];
                continue;
            }
            [UIView performWithoutAnimation:^{ gap.frame = CGRectOffset(gap.frame, 0.0, -rowsMoveUp); }];
            [gap.layer addAnimation:[hs motionOfRows:@"position.y" from:rowsMoveUp] forKey:@"bk_move_up"];
        }

        // Near the end of a list, match UIKit's row collapse spring on bounds.origin.y so the rows
        // below stay still while rows above glide down cleanly!
        if (needsScrollBack && hs->_scrollView) {
            CABasicAnimation *motion = [hs motionOfRows:@"bounds.origin.y" from:back];
            BKIOSHostedScrollView *svNow = hs->_scrollView;
            [UIView performWithoutAnimation:^{
                svNow.contentOffset = CGPointMake(svNow.contentOffset.x, endY);
            }];
            [svNow.layer addAnimation:motion forKey:@"bk_swipe_back"];
        }
    });
}

- (void)clearAllHeldAndReload {
    for (UICollectionViewCell *uc in _collectionView.visibleCells) {
        if ([uc isKindOfClass:[BKIOSSwipeRowCell class]]) {
            [(BKIOSSwipeRowCell *)uc bkClear];
        }
    }
    for (UIView *bv in _backingViews.allValues) {
        [bv removeFromSuperview];
    }
    [_backingViews removeAllObjects];
    for (UIView *dbv in _deleteBackingViews) {
        [dbv removeFromSuperview];
    }
    [_deleteBackingViews removeAllObjects];
    [_heldRowIds removeAllObjects];
    if (_pendingDestructiveHandler) {
        void (^done)(BOOL) = _pendingDestructiveHandler;
        _pendingDestructiveHandler = nil;
        done(NO);
    }
    _pendingDestructiveRowId = 0u;
    _pendingDestructiveIndexPath = nil;
    _pendingDestructiveFrames = 0;
    _closingDelete = NO;
    _collectionView.bkHasHeldRow = _dragActive || _dragSettling;
    if (_scrollView) _scrollView.bkSwipeRowOpen = NO;
}

- (void)wireSwipeBackFailureRequirements {
    BKIOSCanvasView *canvas = _canvas;
    if (!canvas) return;
    UINavigationController *nav = [canvas bkOwningNavigationController];
    UINavigationController *outer = [nav.parentViewController isKindOfClass:[UINavigationController class]]
        ? (UINavigationController *)nav.parentViewController : nil;
    UIGestureRecognizer *popGR = (nav && nav.viewControllers.count > 1) ? nav.interactivePopGestureRecognizer : nil;
    UIGestureRecognizer *outerPopGR = (outer && outer.viewControllers.count > 1) ? outer.interactivePopGestureRecognizer : nil;
    if (!popGR && !outerPopGR) return;
    for (UIGestureRecognizer *gr in _collectionView.gestureRecognizers) {
        if ([gr isKindOfClass:[UIPanGestureRecognizer class]] && gr != _collectionView.panGestureRecognizer) {
            if (popGR) [gr requireGestureRecognizerToFail:popGR];
            if (outerPopGR) [gr requireGestureRecognizerToFail:outerPopGR];
        }
    }
}

- (void)syncRows:(NSArray<BKIOSSwipeRowModel *> *)rows isLight:(BOOL)isLight requestedContentH:(double)requestedContentH {
    BKIOSHostedScrollView *sv = _scrollView;
    if (!sv) return;
    _isLightMode = isLight;
    UIUserInterfaceStyle style = isLight ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    if (_collectionView.overrideUserInterfaceStyle != style) {
        _collectionView.overrideUserInterfaceStyle = style;
    }
    if (_backingViews.count > 0 || _deleteBackingViews.count > 0) {
        UIColor *pageBg = nil;
        UIColor *cardBg = nil;
        [self resolvedPageBg:&pageBg cardBg:&cardBg];
        for (UIView *bv in _backingViews.allValues) {
            if (bv.overrideUserInterfaceStyle != style) {
                bv.overrideUserInterfaceStyle = style;
            }
            bv.backgroundColor = pageBg;
            bv.opaque = YES;
            UIView *line = [bv viewWithTag:9001];
            if (line) {
                line.backgroundColor = cardBg;
                line.opaque = YES;
            }
        }
        for (UIView *dbv in _deleteBackingViews) {
            if (dbv.overrideUserInterfaceStyle != style) {
                dbv.overrideUserInterfaceStyle = style;
            }
            if (dbv.tag == 9002) continue;
            dbv.backgroundColor = pageBg;
            dbv.opaque = YES;
        }
    }

    if (_closingDelete) {
        _hasDeferredSync = YES;
        return;
    }

    // Resolve any pending destructive action: detect deletion whether the app uses stable row IDs
    // (rowId disappears) OR index-based row IDs (visible row count or scroll contentHeight shrinks).
    // If the app kept the row (e.g. confirmation sheet), call done(NO) after 2 frames so UIKit
    // smoothly slides the row back closed!
    if (_pendingDestructiveRowId != 0u && _pendingDestructiveHandler != nil) {
        BOOL stillPresent = NO;
        for (BKIOSSwipeRowModel *r in rows) {
            if (r.rowId == _pendingDestructiveRowId) { stillPresent = YES; break; }
        }
        double effContentH = (requestedContentH > 0.0) ? requestedContentH : (double)sv.contentSize.height;
        BOOL shrankContent = (_pendingDestructiveContentH > 1.0 &&
                              effContentH < _pendingDestructiveContentH - fmax(2.0, (double)_pendingDestructiveRowH * 0.4));
        BOOL shrankRows = (rows.count < _pendingDestructiveRowCount);
        if (!stillPresent || shrankRows || shrankContent) {
            NSIndexPath *delIP = _pendingDestructiveIndexPath;
            void (^done)(BOOL) = _pendingDestructiveHandler;
            _pendingDestructiveRowId = 0u;
            _pendingDestructiveIndexPath = nil;
            _pendingDestructiveHandler = nil;
            _pendingDestructiveFrames = 0;
            [self beginAnimatedDeleteAtIndexPath:delIP requestedContentH:requestedContentH completion:done];
            _hasDeferredSync = YES;
            return;
        }
        _pendingDestructiveFrames++;
        if (_pendingDestructiveFrames >= 2) {
            void (^done)(BOOL) = _pendingDestructiveHandler;
            _pendingDestructiveRowId = 0u;
            _pendingDestructiveIndexPath = nil;
            _pendingDestructiveHandler = nil;
            _pendingDestructiveFrames = 0;
            _rowPictures = nil;
            _gapPictures = nil;
            bk_after_frame(^{ done(NO); });
        } else {
            [_canvas requestDisplayLinkWake:YES];
        }
    }

    // A held row whose section has been scrolled out of sight is still held
    if (rows.count == 0 && _dragActive && ![self isDraggedSectionOnScreen]) {
        _hasDeferredSync = YES;
        return;
    }
    if (rows.count == 0) {
        _waitingRows = nil;
        if (_dragActive || _dragSettling) {
            [self endReorderSnapshotMode];
        }
        if (_heldRowIds.count > 0) {
            [self clearAllHeldAndReload];
        }
        if (_sections.count > 0) {
            _sections = @[];
            _lastLayoutHash = 0ULL;
            [_collectionView reloadData];
        }
        _collectionView.hidden = YES;
        sv.bkHasHostedSwipeRows = NO;
        sv.bkSwipeRowOpen = NO;
        sv.bkDragActive = NO;
        return;
    }

    _collectionView.hidden = NO;
    sv.bkHasHostedSwipeRows = YES;

    // Never move or reload cells while UIKit is actively swiping / dragging / animating a row!
    // If the dragged section disappears, drops to <= 1 row, or changes count while on screen, exit snapshot mode cleanly.
    if (_dragActive && !_dragSettling && _dragColHash != 0u && [self isDraggedSectionOnScreen]) {
        BOOL sectionStillValid = NO;
        for (BKIOSSwipeRowModel *rm in rows) {
            if (rm.reorderable && rm.colIdHash == _dragColHash && rm.sectionHash == _dragSectionHash &&
                rm.totalRows > 1u && (_dragTotalRows == 0u || rm.totalRows == _dragTotalRows)) {
                sectionStillValid = YES;
                break;
            }
        }
        if (!sectionStillValid) {
            _waitingRows = rows;
            [self endReorderSnapshotMode];
        }
    }
    if (_dragActive || _dragSettling) {
        _waitingRows = rows;
        _hasDeferredSync = YES;
        return;
    }
    if (_heldRowIds.count > 0) {
        if (_pendingDestructiveHandler || [self heldRowMoves] || [self heldRowsStandAmong:rows]) {
            _waitingRows = rows;
            _hasDeferredSync = YES;
            return;
        }
        // The list changed under a row that rests open. Its cell would lie over other rows, or below the last one.
        [self clearAllHeldAndReload];
        _sections = @[];
        _lastLayoutHash = 0ULL;
        [UIView performWithoutAnimation:^{
            [self->_collectionView reloadData];
            [self->_collectionView layoutIfNeeded];
        }];
        [_canvas invalidateAxForSwipeButtons];
        [_canvas requestDisplayLinkWake:YES];
    }
    _hasDeferredSync = NO;

    BOOL anyReorder = NO;
    BOOL anyEditGrabber = NO;
    for (BKIOSSwipeRowModel *rm in rows) {
        if (rm.reorderable) {
            anyReorder = YES;
            if (rm.editModeGrabber) anyEditGrabber = YES;
        }
    }
    _collectionView.dragInteractionEnabled = anyReorder;

    // UIKit only needs the rows once a finger comes down, and laying them out takes a few ms. While the page scrolls
    // they change every frame, so just remember them — except in edit mode where UICellAccessoryReorder must stay visible.
    // Leaving edit mode lays them out once more, which takes the grabbers away.
    _waitingRows = rows;
    if (anyEditGrabber || _showsEditGrabbers) {
        [self layOutRowsForTouch];
    }
}

/// Whether every row that is held stands where it stood when it was swiped.
- (BOOL)heldRowsStandAmong:(NSArray<BKIOSSwipeRowModel *> *)rows {
    for (BKIOSSwipeSectionModel *sm in _sections) {
        for (BKIOSSwipeRowModel *was in sm.rows) {
            if (![_heldRowIds containsObject:@(was.rowId)]) continue;
            BOOL stands = NO;
            for (BKIOSSwipeRowModel *r in rows) {
                CGRect a = r.rectInScroll, b = was.rectInScroll;
                stands = stands || (r.rowId == was.rowId && fabs(a.origin.y - b.origin.y) < 1.0 &&
                                    fabs(a.size.width - b.size.width) < 1.0 && fabs(a.size.height - b.size.height) < 1.0);
            }
            if (!stands) return NO;
        }
    }
    return YES;
}

/// Gives UIKit the rows on screen. Called when a touch looks for its view.
- (void)layOutRowsForTouch {
    BKIOSHostedScrollView *sv = _scrollView;
    NSArray<BKIOSSwipeRowModel *> *rows = _waitingRows;
    if (!sv || !rows || _closingDelete || _dragActive || _dragSettling || _heldRowIds.count > 0) return;
    _waitingRows = nil;
    _showsEditGrabbers = NO;
    for (BKIOSSwipeRowModel *r in rows) if (r.reorderable && r.editModeGrabber) _showsEditGrabbers = YES;

    NSArray<BKIOSSwipeRowModel *> *sorted = [rows sortedArrayUsingComparator:^NSComparisonResult(BKIOSSwipeRowModel *a, BKIOSSwipeRowModel *b) {
        if (a.rectInScroll.origin.y < b.rectInScroll.origin.y) return NSOrderedAscending;
        if (a.rectInScroll.origin.y > b.rectInScroll.origin.y) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    CGFloat svW = fmax(1.0, sv.bounds.size.width);
    CGFloat cvTop = sorted.firstObject.rectInScroll.origin.y;
    CGFloat cvBot = cvTop;
    for (BKIOSSwipeRowModel *r in sorted) {
        CGFloat b = CGRectGetMaxY(r.rectInScroll);
        if (b > cvBot) cvBot = b;
    }
    CGFloat cvH = fmax(1.0, cvBot - cvTop);

    // Partition visible rows into contiguous insetGrouped sections (handles variable heights,
    // multiple grouped cards with headers between them, and non-swipeable rows cleanly!)
    NSMutableArray<BKIOSSwipeSectionModel *> *newSections = [NSMutableArray array];
    NSMutableArray<BKIOSSwipeRowModel *> *curRun = [NSMutableArray array];
    CGFloat prevSectionEndY = cvTop;

    for (BKIOSSwipeRowModel *r in sorted) {
        if (curRun.count > 0) {
            BKIOSSwipeRowModel *prev = curRun.lastObject;
            BOOL sameRun = (fabs(r.rectInScroll.origin.x - prev.rectInScroll.origin.x) < 1.0 &&
                            fabs(r.rectInScroll.size.width - prev.rectInScroll.size.width) < 1.0 &&
                            fabs(r.rectInScroll.origin.y - CGRectGetMaxY(prev.rectInScroll)) < 1.5);
            if (!sameRun) {
                BKIOSSwipeRowModel *first = curRun.firstObject;
                BKIOSSwipeSectionModel *sm = [[BKIOSSwipeSectionModel alloc] init];
                sm.topInset = fmax(0.0, first.rectInScroll.origin.y - prevSectionEndY);
                sm.leadingInset = fmax(0.0, first.rectInScroll.origin.x);
                sm.trailingInset = fmax(0.0, svW - CGRectGetMaxX(first.rectInScroll));
                sm.rows = [curRun copy];
                [newSections addObject:sm];
                prevSectionEndY = CGRectGetMaxY(curRun.lastObject.rectInScroll);
                [curRun removeAllObjects];
            }
        }
        [curRun addObject:r];
    }
    if (curRun.count > 0) {
        BKIOSSwipeRowModel *first = curRun.firstObject;
        BKIOSSwipeSectionModel *sm = [[BKIOSSwipeSectionModel alloc] init];
        sm.topInset = fmax(0.0, first.rectInScroll.origin.y - prevSectionEndY);
        sm.leadingInset = fmax(0.0, first.rectInScroll.origin.x);
        sm.trailingInset = fmax(0.0, svW - CGRectGetMaxX(first.rectInScroll));
        sm.rows = [curRun copy];
        [newSections addObject:sm];
    }

    // Hash structural layout + action descriptors so steady scrolling frames do ZERO reloadData calls!
    uint64_t h = 14695981039346656037ULL ^ (uint64_t)newSections.count;
    h = (h ^ (uint64_t)llround(cvTop * 2.0)) * 1099511628211ULL;
    h = (h ^ (uint64_t)llround(svW * 2.0)) * 1099511628211ULL;
    h = (h ^ (uint64_t)llround(cvH * 2.0)) * 1099511628211ULL;
    for (BKIOSSwipeSectionModel *sm in newSections) {
        h = (h ^ (uint64_t)llround(sm.topInset * 2.0)) * 1099511628211ULL;
        h = (h ^ (uint64_t)llround(sm.leadingInset * 2.0)) * 1099511628211ULL;
        h = (h ^ (uint64_t)llround(sm.trailingInset * 2.0)) * 1099511628211ULL;
        h = (h ^ (uint64_t)sm.rows.count) * 1099511628211ULL;
        for (BKIOSSwipeRowModel *r in sm.rows) {
            h = (h ^ (uint64_t)r.rowId ^ (uint64_t)r.colIdHash ^ ((uint64_t)r.sectionHash << 32)) * 1099511628211ULL;
            h = (h ^ ((uint64_t)r.reorderable << 16) ^ ((uint64_t)r.editModeGrabber << 17) ^
                 ((uint64_t)r.isLightMode << 18) ^ ((uint64_t)r.fullLeading << 19) ^ ((uint64_t)r.fullTrailing << 20) ^
                 ((uint64_t)r.variedHeights << 21) ^ (uint64_t)r.rowIndex ^ ((uint64_t)r.totalRows << 24)) * 1099511628211ULL;
            h = (h ^ (uint64_t)llround(r.rectInScroll.size.height * 2.0)) * 1099511628211ULL;
            h = (h ^ ((uint64_t)r.leadingActions.count << 8) ^ (uint64_t)r.trailingActions.count) * 1099511628211ULL;
            for (BKIOSSwipeActionModel *am in r.leadingActions) {
                h = (h ^ (uint64_t)am.actionId ^ (uint64_t)am.title.hash ^ (uint64_t)am.symbol.hash) * 1099511628211ULL;
                h = (h ^ (uint64_t)am.color.hash ^ (uint64_t)am.destructive) * 1099511628211ULL;
            }
            for (BKIOSSwipeActionModel *am in r.trailingActions) {
                h = (h ^ (uint64_t)am.actionId ^ (uint64_t)am.title.hash ^ (uint64_t)am.symbol.hash) * 1099511628211ULL;
                h = (h ^ (uint64_t)am.color.hash ^ (uint64_t)am.destructive) * 1099511628211ULL;
            }
        }
    }

    CGRect targetFrame = CGRectMake(0.0, cvTop, svW, cvH);
    BOOL frameChanged = (fabs(_collectionView.frame.origin.y - targetFrame.origin.y) > 0.25 ||
                         fabs(_collectionView.frame.size.width - targetFrame.size.width) > 0.25 ||
                         fabs(_collectionView.frame.size.height - targetFrame.size.height) > 0.25);
    if (frameChanged) {
        _collectionView.frame = targetFrame;
    }
    if (h != _lastLayoutHash || _sections.count != newSections.count) {
        _sections = newSections;
        _lastLayoutHash = h;
        [UIView performWithoutAnimation:^{
            [self->_collectionView reloadData];
            [self->_collectionView layoutIfNeeded];
        }];
        [self wireSwipeBackFailureRequirements];
    }
}

- (BOOL)tick {
    if (_dragActive && !_dragSettling && !_closingDelete) [self stepDrag];
    if (_closingDelete) return YES;
    if (_heldRowIds.count == 0) return NO;
    double now = CACurrentMediaTime();
    if (_pendingDestructiveHandler != nil) {
        return YES;
    }

    BOOL anyStillHeld = NO;
    NSMutableSet<NSNumber *> *stillHeld = [NSMutableSet set];
    for (UICollectionViewCell *uc in _collectionView.visibleCells) {
        if (![uc isKindOfClass:[BKIOSSwipeRowCell class]]) continue;
        BKIOSSwipeRowCell *c = (BKIOSSwipeRowCell *)uc;
        if (!c.holding) continue;
        CALayer *pres = c.layer.presentationLayer;
        CGFloat curMinX = (pres ?: c.layer).frame.origin.x;
        CGFloat restX = c.bkRestMinX;
        if (c.configurationState.isSwiped || fabs(curMinX - restX) > 0.5) {
            c.left = YES;
            anyStillHeld = YES;
            [stillHeld addObject:@(c.bkRowId)];
            continue;
        }
        BOOL settled = (c.left || (now - c.holdStartTime) > 0.12) &&
                       (!pres || fabs(pres.frame.origin.x - restX) < 0.15) &&
                       (c.layer.animationKeys == nil || c.layer.animationKeys.count == 0);
        if (settled) {
            uint32_t rid = c.bkRowId;
            [c bkClear];
            UIView *bv = _backingViews[@(rid)];
            if (bv) {
                [bv removeFromSuperview];
                [_backingViews removeObjectForKey:@(rid)];
            }
            [_heldRowIds removeObject:@(rid)];
            if (_pendingDestructiveRowId == rid) _pendingDestructiveRowId = 0u;
        } else {
            anyStillHeld = YES;
            [stillHeld addObject:@(c.bkRowId)];
        }
    }

    NSArray<NSNumber *> *keys = [_heldRowIds.allObjects copy];
    for (NSNumber *k in keys) {
        if (![stillHeld containsObject:k]) {
            [_heldRowIds removeObject:k];
            UIView *bv = _backingViews[k];
            if (bv) {
                [bv removeFromSuperview];
                [_backingViews removeObjectForKey:k];
            }
        }
    }
    BOOL hadHeld = _collectionView.bkHasHeldRow;
    _collectionView.bkHasHeldRow = (_heldRowIds.count > 0 || _dragActive || _dragSettling);
    if (_scrollView) _scrollView.bkSwipeRowOpen = (_heldRowIds.count > 0);
    if (hadHeld && !_collectionView.bkHasHeldRow && _canvas) {
        [_canvas invalidateAxForSwipeButtons];
    }
    if (_heldRowIds.count == 0 && _hasDeferredSync) {
        _hasDeferredSync = NO;
        _lastLayoutHash = 0ULL;
        [_canvas requestDisplayLinkWake:YES];
    }
    return anyStillHeld;
}

- (BOOL)hasHeldRow {
    return _closingDelete || _dragActive || _dragSettling || _heldRowIds.count > 0;
}

/// Whether a held row needs frames: a finger drags it, or it opens, closes or goes away. One that rests open needs none, as
/// UIKit says when it closes. A row lifted to move it needs them until it lies in its new place.
- (BOOL)heldRowMoves {
    if (_closingDelete || _pendingDestructiveHandler || _dragActive || _dragSettling) return YES;
    if (_heldRowIds.count == 0) return NO;
    for (UIGestureRecognizer *gr in _collectionView.gestureRecognizers) {
        if (gr.state == UIGestureRecognizerStateBegan || gr.state == UIGestureRecognizerStateChanged) return YES;
    }
    for (UICollectionViewCell *uc in _collectionView.visibleCells) {
        if (![uc isKindOfClass:[BKIOSSwipeRowCell class]] || !((BKIOSSwipeRowCell *)uc).holding) continue;
        CALayer *pres = uc.layer.presentationLayer;
        if (!uc.configurationState.isSwiped || uc.layer.animationKeys.count > 0 ||
            (pres && fabs(pres.frame.origin.x - uc.layer.frame.origin.x) > 0.15)) return YES;
    }
    return NO;
}

- (BOOL)isRowHeld:(uint32_t)rowId {
    if (rowId == 0u) return _closingDelete || _dragActive || _dragSettling || _heldRowIds.count > 0;
    return _dragActive || _dragSettling || [_heldRowIds containsObject:@(rowId)];
}

- (BOOL)isDeferringScrollContentShrink {
    return _closingDelete || _pendingDestructiveHandler != nil;
}

- (void)cancelActiveSwipeGestures {
    for (UIGestureRecognizer *gr in _collectionView.gestureRecognizers) {
        if (gr.enabled && (gr.state == UIGestureRecognizerStateBegan || gr.state == UIGestureRecognizerStateChanged)) {
            gr.enabled = NO;
            gr.enabled = YES;
        }
    }
}

static void bk_collect_visible_buttons(UIView *v, NSMutableArray<UIButton *> *out) {
    if (!v || v.hidden || v.alpha < 0.05) return;
    if ([v isKindOfClass:[UIButton class]]) {
        CGRect b = v.bounds;
        if (b.size.width > 2.0 && b.size.height > 2.0) {
            [out addObject:(UIButton *)v];
        }
        return;
    }
    for (UIView *sub in v.subviews) {
        bk_collect_visible_buttons(sub, out);
    }
}

- (NSArray<UIButton *> *)revealedSwipeButtons {
    if (!_collectionView || !_collectionView.window) return @[];
    NSMutableArray<UIButton *> *btns = [NSMutableArray array];
    bk_collect_visible_buttons(_collectionView, btns);
    if (btns.count > 1 && _canvas) {
        BKIOSCanvasView *cv = _canvas;
        [btns sortUsingComparator:^NSComparisonResult(UIButton *a, UIButton *b) {
            CGRect ra = [cv convertRect:a.bounds fromView:a];
            CGRect rb = [cv convertRect:b.bounds fromView:b];
            if (fabs(CGRectGetMidY(ra) - CGRectGetMidY(rb)) > 12.0) {
                return CGRectGetMidY(ra) < CGRectGetMidY(rb) ? NSOrderedAscending : NSOrderedDescending;
            }
            if (CGRectGetMinX(ra) == CGRectGetMinX(rb)) return NSOrderedSame;
            return CGRectGetMinX(ra) < CGRectGetMinX(rb) ? NSOrderedAscending : NSOrderedDescending;
        }];
    }
    return btns;
}

- (void)teardown {
    _waitingRows = nil;
    [self endReorderSnapshotMode];
    [self clearAllHeldAndReload];
    _collectionView.dataSource = nil;
    _collectionView.delegate = nil;
    _collectionView.dragDelegate = nil;
    _collectionView.dropDelegate = nil;
    [_collectionView removeFromSuperview];
    if (_scrollView) {
        _scrollView.bkSwipeCollectionView = nil;
        _scrollView.bkBeforeTouch = nil;
        _scrollView.bkHasHostedSwipeRows = NO;
        _scrollView.bkSwipeRowOpen = NO;
        _scrollView.bkDragActive = NO;
        _scrollView.bkDragClampActive = NO;
    }
}

- (void)endReorderSnapshotMode {
    BOOL wasActive = (_dragActive || _dragSettling || _dragSourceIP != nil || _dragBackdropView != nil);
    if (!wasActive) {
        if (_scrollView) _scrollView.bkDragActive = NO;
        return;
    }
    if (_dragActive || _dragSettling) _hasDeferredSync = YES; // the rows added go again
    _dragActive = NO;
    _dragSettling = NO;
    _dragSourceIP = nil;
    _dragColHash = 0u;
    _dragSectionHash = 0u;
    _dragTotalRows = 0u;
    _ctxMenuIP = nil;
    _ctxMenuRegionId = 0u;
    _ctxMenuPrimaryActionId = 0u;
    _dragSession = nil;
    if (_scrollView) {
        _scrollView.bkDragActive = NO;
        _scrollView.bkDragClampActive = NO;
    }
    if (_dragBackdropView) {
        [_dragBackdropView removeFromSuperview];
        _dragBackdropView = nil;
    }
    for (UICollectionViewCell *uc in _collectionView.visibleCells) {
        if ([uc isKindOfClass:[BKIOSSwipeRowCell class]]) {
            BKIOSSwipeRowCell *rc = (BKIOSSwipeRowCell *)uc;
            if (![_heldRowIds containsObject:@(rc.bkRowId)]) {
                [rc bkClear];
            }
        }
    }
    _collectionView.bkHasHeldRow = (_heldRowIds.count > 0);
    [_canvas cleanupLiftedContextMenuPreview];
    if (_hasDeferredSync) {
        _hasDeferredSync = NO;
        _lastLayoutHash = 0ULL;
        if (_waitingRows.count > 0 && _heldRowIds.count == 0) {
            [self layOutRowsForTouch];
        }
        [_canvas requestDisplayLinkWake:YES];
    }
}
