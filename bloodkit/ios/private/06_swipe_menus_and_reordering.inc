
#pragma mark - UICollectionViewDelegate (Hold Menu Coexistence)

- (void)populateCellForLift:(BKIOSSwipeRowCell *)cell row:(BKIOSSwipeRowModel *)rm {
    BKIOSCanvasView *cv = _canvas;
    BKIOSHostedScrollView *sv = _scrollView;
    if (!cell || !cv || !sv) return;
    CGRect cellInCanvas = [cell convertRect:cell.bounds toView:cv];
    UIImage *img = [cv snapshotRowForegroundImageForRect:cellInCanvas keepBottomSeparator:NO];
    if (!img) return;
    [UIView performWithoutAnimation:^{
        cell.picture.image = img;
        cell.bkPictureIsWhole = rm ? CGRectContainsRect(CGRectInset(sv.bounds, -1.0, -1.0), rm.rectInScroll) : YES;
        cell.picture.frame = CGRectMake(0.0, 0.0, cell.bounds.size.width, cell.bounds.size.height);
        UIBackgroundConfiguration *bg = nil;
        if (@available(iOS 18.0, *)) {
            bg = [UIBackgroundConfiguration listCellConfiguration];
        } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            bg = [UIBackgroundConfiguration listGroupedCellConfiguration];
#pragma clang diagnostic pop
        }
        cell.backgroundConfiguration = [bg updatedConfigurationForState:cell.configurationState];
        cell.automaticallyUpdatesBackgroundConfiguration = YES;
        [cell layoutIfNeeded];
    }];
}

- (UIContextMenuConfiguration *)collectionView:(UICollectionView *)collectionView
    contextMenuConfigurationForItemsAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths
                                           point:(CGPoint)point {
    if (indexPaths.count == 0) return nil;
    BKIOSCanvasView *cv = _canvas;
    if (!cv || _dragActive || _closingDelete || _heldRowIds.count > 0) return nil;
    CGPoint ptInCanvas = [collectionView convertPoint:point toView:cv];
    uint32_t regId = 0u, primId = 0u;
    UIContextMenuConfiguration *cfg = [cv rowContextMenuConfigurationAtCanvasPoint:ptInCanvas
                                                                       outRegionId:&regId
                                                                outPrimaryActionId:&primId];
    if (!cfg) return nil;
    _ctxMenuIP = indexPaths.firstObject;
    _ctxMenuRegionId = regId;
    _ctxMenuPrimaryActionId = primId;
    return cfg;
}

- (UITargetedPreview *)collectionView:(UICollectionView *)collectionView
             contextMenuConfiguration:(UIContextMenuConfiguration *)configuration
    highlightPreviewForItemAtIndexPath:(NSIndexPath *)indexPath {
    (void)configuration;
    UICollectionViewCell *uc = [collectionView cellForItemAtIndexPath:indexPath];
    if ([uc isKindOfClass:[BKIOSSwipeRowCell class]]) {
        BKIOSSwipeRowCell *cell = (BKIOSSwipeRowCell *)uc;
        [self populateCellForLift:cell row:[self rowModelAtIndexPath:indexPath]];
        UIColor *cardBg = nil;
        [self resolvedPageBg:nil cardBg:&cardBg];
        UIPreviewParameters *params = [[UIPreviewParameters alloc] init];
        params.backgroundColor = cardBg ?: [UIColor secondarySystemGroupedBackgroundColor];
        params.visiblePath = [UIBezierPath bezierPathWithRoundedRect:cell.bounds cornerRadius:12.0];
        return [[UITargetedPreview alloc] initWithView:cell parameters:params];
    }
    return nil;
}

- (UITargetedPreview *)collectionView:(UICollectionView *)collectionView
             contextMenuConfiguration:(UIContextMenuConfiguration *)configuration
    dismissalPreviewForItemAtIndexPath:(NSIndexPath *)indexPath {
    (void)configuration;
    UICollectionViewCell *uc = [collectionView cellForItemAtIndexPath:indexPath];
    if ([uc isKindOfClass:[BKIOSSwipeRowCell class]] && uc.window) {
        UIColor *cardBg = nil;
        [self resolvedPageBg:nil cardBg:&cardBg];
        UIPreviewParameters *params = [[UIPreviewParameters alloc] init];
        params.backgroundColor = cardBg ?: [UIColor secondarySystemGroupedBackgroundColor];
        params.visiblePath = [UIBezierPath bezierPathWithRoundedRect:uc.bounds cornerRadius:12.0];
        return [[UITargetedPreview alloc] initWithView:uc parameters:params];
    }
    return nil;
}

- (void)collectionView:(UICollectionView *)collectionView
    willDisplayContextMenuWithConfiguration:(UIContextMenuConfiguration *)configuration
                                   animator:(id<UIContextMenuInteractionAnimating>)animator {
    (void)collectionView; (void)configuration; (void)animator;
    [_canvas clearCanvasTouchesForSwipeTakeover];
}

- (void)collectionView:(UICollectionView *)collectionView
    willPerformPreviewActionForMenuWithConfiguration:(UIContextMenuConfiguration *)configuration
                                            animator:(id<UIContextMenuInteractionCommitAnimating>)animator {
    (void)collectionView; (void)configuration;
    [_canvas performContextMenuPrimaryAction:_ctxMenuPrimaryActionId regionId:_ctxMenuRegionId animator:animator];
}

- (void)collectionView:(UICollectionView *)collectionView
    willEndContextMenuInteractionWithConfiguration:(UIContextMenuConfiguration *)configuration
                                          animator:(id<UIContextMenuInteractionAnimating>)animator {
    (void)configuration;
    NSIndexPath *ip = _ctxMenuIP;
    _ctxMenuIP = nil;
    _ctxMenuRegionId = 0u;
    _ctxMenuPrimaryActionId = 0u;
    UICollectionViewCell *uc = ip ? [collectionView cellForItemAtIndexPath:ip] : nil;
    __weak typeof(self) weakSelf = self;
    __weak BKIOSSwipeRowCell *weakCell = [uc isKindOfClass:[BKIOSSwipeRowCell class]] ? (BKIOSSwipeRowCell *)uc : nil;
    void (^cleanup)(void) = ^{
        BKIOSSwipeRowHost *s = weakSelf;
        BKIOSSwipeRowCell *c = weakCell;
        if (s && c && !s->_dragActive && !s->_dragSettling && !s->_closingDelete && ![s->_heldRowIds containsObject:@(c.bkRowId)]) {
            [c bkClear];
        }
    };
    if (animator) {
        [animator addCompletion:cleanup];
    } else {
        cleanup();
    }
}

#pragma mark - UICollectionViewDragDelegate & UICollectionViewDropDelegate (Native Lift + Sliding Gap)

- (NSArray<UIDragItem *> *)collectionView:(UICollectionView *)collectionView
             itemsForBeginningDragSession:(id<UIDragSession>)session
                              atIndexPath:(NSIndexPath *)indexPath {
    (void)session;
    BKIOSSwipeRowModel *rm = [self rowModelAtIndexPath:indexPath];
    BKIOSCanvasView *cv = _canvas;
    BKIOSHostedScrollView *sv = _scrollView;
    if (rm && cv && !_dragActive && !_closingDelete && !_heldRowIds.count && !_ctxMenuIP) {
        UIDragItem *export = [bk_drag(cv) itemAt:[session locationInView:cv] row:rm.rowId];
        if (export) { _dragSourceIP = nil; return @[export]; }
    }
    if (!rm || !rm.reorderable || rm.totalRows <= 1u || !cv || !sv || _closingDelete || _heldRowIds.count > 0) {
        return @[];
    }
    // Prepare cell snapshot here so UIKit's native lift preview is immediately opaque (no bleed-through,
    // keeps the exact finger anchor point and native Edit-mode reorder grabber with zero horizontal shift).
    // Do NOT activate _dragActive / backdrop until dragSessionWillBegin: (balanced 1:1 with dragSessionDidEnd:).
    _dragSourceIP = indexPath;

    UICollectionViewCell *uc = [collectionView cellForItemAtIndexPath:indexPath];
    if ([uc isKindOfClass:[BKIOSSwipeRowCell class]]) {
        BKIOSSwipeRowCell *cell = (BKIOSSwipeRowCell *)uc;
        CGRect cellInCanvas = [cell convertRect:cell.bounds toView:cv];
        UIImage *draggedImg = [cv snapshotRowForegroundImageForRect:cellInCanvas keepBottomSeparator:NO];
        if (draggedImg) {
            [UIView performWithoutAnimation:^{
                cell.picture.image = draggedImg;
                cell.bkPictureIsWhole = CGRectContainsRect(CGRectInset(sv.bounds, -1.0, -1.0), rm.rectInScroll);
                cell.picture.frame = CGRectMake(0.0, 0.0, cell.bounds.size.width, cell.bounds.size.height);
                UIBackgroundConfiguration *bg = nil;
                if (@available(iOS 18.0, *)) {
                    bg = [UIBackgroundConfiguration listCellConfiguration];
                } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                    bg = [UIBackgroundConfiguration listGroupedCellConfiguration];
#pragma clang diagnostic pop
                }
                cell.backgroundConfiguration = [bg updatedConfigurationForState:cell.configurationState];
                cell.automaticallyUpdatesBackgroundConfiguration = YES;
                [cell layoutIfNeeded];
            }];
            uint64_t liftGen = ++_dragGen;
            __weak typeof(self) weakSelf = self;
            __weak BKIOSSwipeRowCell *weakCell = cell;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                BKIOSSwipeRowHost *s = weakSelf;
                BKIOSSwipeRowCell *c = weakCell;
                if (s && c && s->_dragGen == liftGen && !s->_dragActive && !s->_dragSettling && !s->_ctxMenuIP && !s->_closingDelete && s->_heldRowIds.count == 0) {
                    [c bkClear];
                }
            });
        }
    }

    // The model is localObject. Even a process-local reader needs no row identifier.
    NSItemProvider *prov = [NSItemProvider new];
    [prov registerDataRepresentationForTypeIdentifier:@"com.bloodkit.row-token"
                                          visibility:NSItemProviderRepresentationVisibilityOwnProcess
                                         loadHandler:^NSProgress *(void (^complete)(NSData *, NSError *)) {
        complete(NSData.data, nil);
        return nil;
    }];
    UIDragItem *item = [[UIDragItem alloc] initWithItemProvider:prov];
    item.localObject = rm;
    return @[item];
}

- (BOOL)collectionView:(UICollectionView *)collectionView dragSessionIsRestrictedToDraggingApplication:(id<UIDragSession>)session {
    (void)collectionView;
    return [session.items.firstObject.localObject isKindOfClass:BKIOSSwipeRowModel.class];
}

- (void)collectionView:(UICollectionView *)collectionView dragSessionWillBegin:(id<UIDragSession>)session {
    (void)collectionView;
    BKIOSCanvasView *cv = _canvas;
    BKIOSHostedScrollView *sv = _scrollView;
    NSIndexPath *indexPath = _dragSourceIP;
    if (!cv || !sv || !indexPath) return;
    // Clear any context-menu preview that UIKit prepared during the hold before transitioning to drag,
    // and stop outer UIScrollView panning immediately so the page cannot scroll under a lifted row.
    [cv cleanupLiftedContextMenuPreview];
    [cv clearCanvasTouchesForSwipeTakeover];
    sv.bkDragActive = YES;
    if (sv.panGestureRecognizer.state == UIGestureRecognizerStateBegan ||
        sv.panGestureRecognizer.state == UIGestureRecognizerStateChanged) {
        sv.panGestureRecognizer.enabled = NO;
        sv.panGestureRecognizer.enabled = YES;
    }
    BKIOSSwipeRowModel *lifted = [self rowModelAtIndexPath:indexPath];
    _dragColHash = lifted ? lifted.colIdHash : 0u;
    _dragSectionHash = lifted ? lifted.sectionHash : 0u;
    _dragTotalRows = lifted ? lifted.totalRows : 0u;
    _dragGen++;
    _dragActive = YES;
    _dragSettling = NO;
    _collectionView.bkHasHeldRow = YES;

    if (_dragBackdropView) { [_dragBackdropView removeFromSuperview]; _dragBackdropView = nil; }
    UIView *bd = [[UIView alloc] initWithFrame:[self rectInScrollOfDraggedRows]];
    bd.backgroundColor = [UIColor systemGroupedBackgroundColor];
    bd.userInteractionEnabled = NO;
    [sv insertSubview:bd belowSubview:_collectionView];
    _dragBackdropView = bd;

    _dragSession = session;
    _dragScrollTime = 0.0;
    _dragLastOffsetY = sv.contentOffset.y;
    [self updateDragScrollClamp];
    [self showDraggedSectionInCells];
    [cv requestDisplayLinkWake:YES]; // for stepDrag
}

#pragma mark - The dragged section grows with what comes on screen

/// The rows UIKit shuffles while one is held, or nil. They follow each other.
- (BKIOSSwipeSectionModel *)draggedSection {
    if (!_dragSourceIP || _dragSourceIP.section < 0 || (NSUInteger)_dragSourceIP.section >= _sections.count) return nil;
    BKIOSSwipeSectionModel *sm = _sections[(NSUInteger)_dragSourceIP.section];
    BKIOSSwipeRowModel *first = sm.rows.firstObject;
    BKIOSSwipeRowModel *last = sm.rows.lastObject;
    if (!first || !first.reorderable || first.rectInScroll.size.height < 1.0) return nil;
    if (last.colIdHash != first.colIdHash || last.sectionHash != first.sectionHash || last.rowIndex != first.rowIndex + (uint32_t)sm.rows.count - 1u) return nil;
    return sm;
}

/// Where a row of the dragged section is in what the page scrolls, as long as none has moved. Where rows differ in height
/// that is a guess for those that were not drawn yet.
- (CGRect)rectInScrollOfRow:(NSInteger)index inSection:(BKIOSSwipeSectionModel *)sm {
    BKIOSSwipeRowModel *first = sm.rows.firstObject;
    NSInteger at = index - (NSInteger)first.rowIndex;
    if (!first.variedHeights) return CGRectOffset(first.rectInScroll, 0.0, (CGFloat)at * first.rectInScroll.size.height);
    if (at >= 0 && at < (NSInteger)sm.rows.count) return sm.rows[(NSUInteger)at].rectInScroll;
    CGRect all = CGRectUnion(first.rectInScroll, sm.rows.lastObject.rectInScroll), r = first.rectInScroll;
    r.size.height = all.size.height / (CGFloat)sm.rows.count;
    r.origin.y = at < 0 ? CGRectGetMinY(all) + (CGFloat)at * r.size.height : CGRectGetMaxY(all) + (CGFloat)(at - (NSInteger)sm.rows.count) * r.size.height;
    return r;
}

/// What the page still draws of the section, and the backdrop hides behind the cells. Not its neighbours.
- (CGRect)rectInScrollOfDraggedRows {
    NSArray<BKIOSSwipeRowModel *> *rows = [self draggedSection].rows;
    return rows.count > 0 ? CGRectUnion(rows.firstObject.rectInScroll, rows.lastObject.rectInScroll) : CGRectZero;
}

- (BOOL)isDraggedSectionOnScreen {
    BKIOSSwipeSectionModel *sm = [self draggedSection];
    BKIOSHostedScrollView *sv = _scrollView;
    if (!sm || !sv) return NO;
    CGRect whole = CGRectUnion([self rectInScrollOfRow:0 inSection:sm], [self rectInScrollOfRow:(NSInteger)sm.rows.firstObject.totalRows - 1 inSection:sm]);
    return CGRectIntersectsRect(whole, sv.bounds);
}

/// Gives UIKit the section's rows that have come on screen since the lift, so that the held one can go between them.
- (void)addRowsToDraggedSection {
    BKIOSSwipeSectionModel *sm = [self draggedSection];
    BKIOSHostedScrollView *sv = _scrollView;
    if (!sm || !sv) return;
    BKIOSSwipeRowModel *first = sm.rows.firstObject;
    NSInteger section = _dragSourceIP.section;
    NSInteger lo = (NSInteger)first.rowIndex;
    NSInteger hi = lo + (NSInteger)sm.rows.count - 1;
    NSInteger newLo = lo, newHi = hi;
    CGFloat moreAbove = 0.0, moreBelow = 0.0;
    if (first.variedHeights) {
        // Only rows that were drawn have a height to give to UIKit
        for (BKIOSSwipeRowModel *rm = nil; section == 0 && newLo > 0 && (rm = [_canvas drawnReorderRow:(uint32_t)(newLo - 1) likeRow:first]); newLo--) moreAbove += rm.rectInScroll.size.height;
        for (BKIOSSwipeRowModel *rm = nil; newHi + 1 < (NSInteger)first.totalRows && (rm = [_canvas drawnReorderRow:(uint32_t)(newHi + 1) likeRow:first]); newHi++) moreBelow += rm.rectInScroll.size.height;
    } else {
        CGFloat rowH = first.rectInScroll.size.height;
        CGFloat top = [self rectInScrollOfRow:0 inSection:sm].origin.y;
        NSInteger seenLo = MAX(0, (NSInteger)floor((CGRectGetMinY(sv.bounds) - top) / rowH));
        NSInteger seenHi = MIN((NSInteger)first.totalRows - 1, (NSInteger)ceil((CGRectGetMaxY(sv.bounds) - top) / rowH) - 1);
        if (seenHi < seenLo) return;
        // After a flick with another finger this may take a few frames
        const NSInteger most = 48;
        newLo = section == 0 ? MAX(MIN(lo, seenLo), lo - most) : lo;
        newHi = MIN(MAX(hi, seenHi), hi + most);
        moreAbove = (CGFloat)(lo - newLo) * rowH;
        moreBelow = (CGFloat)(newHi - hi) * rowH;
    }
    if (newLo == lo && newHi == hi) return;

    NSMutableArray<BKIOSSwipeRowModel *> *rows = [NSMutableArray arrayWithCapacity:(NSUInteger)(newHi - newLo + 1)];
    NSMutableArray<NSIndexPath *> *added = [NSMutableArray array];
    for (NSInteger i = newLo; i <= newHi; i++) {
        if (i >= lo && i <= hi) {
            [rows addObject:sm.rows[(NSUInteger)(i - lo)]];
            continue;
        }
        BKIOSSwipeRowModel *rm = [[BKIOSSwipeRowModel alloc] init];
        rm.variedHeights = first.variedHeights;
        rm.rectInScroll = rm.variedHeights ? [_canvas drawnReorderRow:(uint32_t)i likeRow:first].rectInScroll : [self rectInScrollOfRow:i inSection:sm];
        rm.isLightMode = first.isLightMode;
        rm.reorderable = YES;
        rm.editModeGrabber = first.editModeGrabber;
        rm.colIdHash = first.colIdHash;
        rm.sectionHash = first.sectionHash;
        rm.rowIndex = (uint32_t)i;
        rm.totalRows = first.totalRows;
        rm.leadingActions = @[];
        rm.trailingActions = @[];
        [rows addObject:rm];
        [added addObject:[NSIndexPath indexPathForItem:i - newLo inSection:section]];
    }
    CGRect frame = _collectionView.frame;
    frame.origin.y -= moreAbove;
    frame.size.height += moreAbove + moreBelow;
    _dragSourceIP = [NSIndexPath indexPathForItem:_dragSourceIP.item + (lo - newLo) inSection:section];
    [UIView performWithoutAnimation:^{
        self->_collectionView.frame = frame;
        [self->_collectionView performBatchUpdates:^{
            sm.rows = rows;
            [self->_collectionView insertItemsAtIndexPaths:added];
        } completion:nil];
        [self->_collectionView layoutIfNeeded];
        self->_collectionView.contentOffset = CGPointZero;
        self->_dragBackdropView.frame = [self rectInScrollOfDraggedRows];
    }];
}

/// Draws the dragged section's rows into their cells, which then slide apart for the held one. Those far out of sight
/// give their pictures back.
- (void)showDraggedSectionInCells {
    BKIOSCanvasView *cv = _canvas;
    BKIOSHostedScrollView *sv = _scrollView;
    if (!cv || !sv || !_dragSourceIP || (NSUInteger)_dragSourceIP.section >= _sections.count) return;
    BKIOSSwipeRowModel *held = [self rowModelAtIndexPath:_dragSourceIP];
    CGRect near = CGRectInset(sv.bounds, 0.0, -2.0 * sv.bounds.size.height);
    for (UICollectionViewCell *uc in _collectionView.visibleCells) {
        if (![uc isKindOfClass:[BKIOSSwipeRowCell class]]) continue;
        BKIOSSwipeRowCell *cell = (BKIOSSwipeRowCell *)uc;
        BKIOSSwipeRowModel *rm = cell.bkRow;
        if (!rm || rm.colIdHash != held.colIdHash || rm.sectionHash != held.sectionHash) continue;
        if (!CGRectIntersectsRect(rm.rectInScroll, near)) {
            cell.picture.image = nil;
            continue;
        }
        // The page still draws the row where it was, wherever its cell has moved to. One that is coming in is drawn again
        // until all of it was there to draw
        if ((cell.picture.image && cell.bkPictureIsWhole) || !CGRectIntersectsRect(rm.rectInScroll, sv.bounds)) continue;
        UIImage *img = [cv snapshotRowForegroundImageForRect:[sv convertRect:rm.rectInScroll toView:cv] keepBottomSeparator:NO];
        if (!img) continue;
        cell.picture.image = img;
        cell.bkPictureIsWhole = CGRectContainsRect(CGRectInset(sv.bounds, -1.0, -1.0), rm.rectInScroll);
        cell.picture.frame = CGRectMake(0.0, 0.0, cell.bounds.size.width, cell.bounds.size.height);
        UIBackgroundConfiguration *bg = nil;
        if (@available(iOS 18.0, *)) {
            bg = [UIBackgroundConfiguration listCellConfiguration];
        } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            bg = [UIBackgroundConfiguration listGroupedCellConfiguration];
#pragma clang diagnostic pop
        }
        bg = [bg updatedConfigurationForState:cell.configurationState];
        cell.backgroundConfiguration = bg;
        cell.automaticallyUpdatesBackgroundConfiguration = YES;
    }
}

- (void)updateDragScrollClamp {
    BKIOSHostedScrollView *sv = _scrollView;
    if (!sv) return;
    CGFloat minY = -sv.adjustedContentInset.top;
    CGFloat maxY = fmax(minY, sv.contentSize.height - sv.bounds.size.height + sv.adjustedContentInset.bottom);
    BKIOSSwipeSectionModel *sm = [self draggedSection];
    if (sm && sm.rows.count > 0 && sm.rows.firstObject.totalRows > 0u) {
        CGRect secFirst = [self rectInScrollOfRow:0 inSection:sm];
        CGRect secLast = [self rectInScrollOfRow:(NSInteger)sm.rows.firstObject.totalRows - 1 inSection:sm];
        CGFloat secMinY = fmax(minY, CGRectGetMinY(secFirst) - sv.adjustedContentInset.top - 16.0);
        CGFloat secMaxY = fmin(maxY, CGRectGetMaxY(secLast) - sv.bounds.size.height + sv.adjustedContentInset.bottom + 16.0);
        sv.bkDragMinY = fmin(sv.contentOffset.y, fmin(maxY, secMinY));
        sv.bkDragMaxY = fmax(sv.contentOffset.y, fmax(minY, secMaxY));
        sv.bkDragClampActive = YES;
    } else {
        sv.bkDragClampActive = NO;
    }
}

/// Every frame while a row is held. The pictures come first: they are taken from the page as it was last drawn, and
/// the scrolling moves it on.
- (void)stepDrag {
    [self addRowsToDraggedSection];
    [self showDraggedSectionInCells];
    BKIOSHostedScrollView *sv = _scrollView;
    id<UIDragSession> session = _dragSession;
    double now = CACurrentMediaTime();
    double dt = _dragScrollTime > 0.0 ? fmin(now - _dragScrollTime, 1.0 / 30.0) : 0.0;
    _dragScrollTime = now;
    if (!sv || !session) return;
    [self updateDragScrollClamp];
    // If UIKit's native scroll-view drag auto-scroll already moved contentOffset since last frame,
    // let it drive at Apple's native speed (clamped by BKIOSHostedScrollView setContentOffset:);
    // otherwise drive smoothly (quadratic ease-in up to 360 pt/s, stopping at dragged section bounds).
    BOOL nativeScrolled = (fabs(sv.contentOffset.y - _dragLastOffsetY) > 0.25);
    if (!nativeScrolled) {
        CGPoint at = [session locationInView:sv];
        if (CGRectContainsPoint(sv.bounds, at)) {
            CGFloat visTop = sv.contentOffset.y + sv.adjustedContentInset.top;
            CGFloat visBot = sv.contentOffset.y + sv.bounds.size.height - sv.adjustedContentInset.bottom;
            CGFloat visH = visBot - visTop;
            if (visH > 1.0) {
                CGFloat edgeZone = fmin(72.0, visH * 0.25);
                CGFloat topEdge = visTop + edgeZone;
                CGFloat botEdge = visBot - edgeZone;
                CGFloat y = at.y;
                CGFloat dy = 0.0;
                if (y < topEdge) {
                    CGFloat t = fmin(1.0, (topEdge - y) / edgeZone);
                    dy = -(40.0 + 320.0 * t * t) * dt;
                } else if (y > botEdge) {
                    CGFloat t = fmin(1.0, (y - botEdge) / edgeZone);
                    dy = (40.0 + 320.0 * t * t) * dt;
                }
                CGFloat minY = sv.bkDragClampActive ? sv.bkDragMinY : -sv.adjustedContentInset.top;
                CGFloat maxY = sv.bkDragClampActive ? sv.bkDragMaxY : fmax(minY, sv.contentSize.height - sv.bounds.size.height + sv.adjustedContentInset.bottom);
                CGFloat nextY = fmax(minY, fmin(maxY, sv.contentOffset.y + dy));
                if (fabs(nextY - sv.contentOffset.y) > 0.01) {
                    [sv setContentOffset:CGPointMake(sv.contentOffset.x, nextY) animated:NO];
                }
            }
        }
    }
    _dragLastOffsetY = sv.contentOffset.y;
}

- (UIDragPreviewParameters *)collectionView:(UICollectionView *)collectionView
      dragPreviewParametersForItemAtIndexPath:(NSIndexPath *)indexPath {
    UICollectionViewCell *cell = [collectionView cellForItemAtIndexPath:indexPath];
    if (!cell) return nil;
    UIDragPreviewParameters *params = [[UIDragPreviewParameters alloc] init];
    params.backgroundColor = [UIColor clearColor];
    params.visiblePath = [UIBezierPath bezierPathWithRoundedRect:cell.bounds cornerRadius:12.0];
    return params;
}

- (BOOL)collectionView:(UICollectionView *)collectionView canHandleDropSession:(id<UIDropSession>)session {
    (void)collectionView;
    return (_dragActive && session.localDragSession != nil) || [bk_drag(_canvas) accepts:session];
}

- (UICollectionViewDropProposal *)collectionView:(UICollectionView *)collectionView
                            dropSessionDidUpdate:(id<UIDropSession>)session
                        withDestinationIndexPath:(NSIndexPath *)destinationIndexPath {
    (void)collectionView;
    if ([bk_drag(_canvas) accepts:session]) return [[UICollectionViewDropProposal alloc] initWithDropOperation:UIDropOperationCopy];
    if (!_dragActive || !session.localDragSession) {
        return [[UICollectionViewDropProposal alloc] initWithDropOperation:UIDropOperationCancel];
    }
    if (destinationIndexPath && _dragSourceIP && destinationIndexPath.section != _dragSourceIP.section) {
        return [[UICollectionViewDropProposal alloc] initWithDropOperation:UIDropOperationForbidden];
    }
    if (!destinationIndexPath) {
        return [[UICollectionViewDropProposal alloc] initWithDropOperation:UIDropOperationMove
                                                                    intent:UICollectionViewDropIntentUnspecified];
    }
    return [[UICollectionViewDropProposal alloc] initWithDropOperation:UIDropOperationMove
                                                                intent:UICollectionViewDropIntentInsertAtDestinationIndexPath];
}

- (void)collectionView:(UICollectionView *)collectionView performDropWithCoordinator:(id<UICollectionViewDropCoordinator>)coordinator {
    if (!coordinator.session.localDragSession) { [bk_drag(_canvas) receive:coordinator.session]; return; }
    id<UICollectionViewDropItem> dropItem = coordinator.items.firstObject;
    BKIOSSwipeSectionModel *sm = [self draggedSection];
    BKIOSSwipeRowModel *dropped = (dropItem && [dropItem.dragItem.localObject isKindOfClass:[BKIOSSwipeRowModel class]])
        ? (BKIOSSwipeRowModel *)dropItem.dragItem.localObject : nil;
    NSUInteger from = (sm && dropped) ? [sm.rows indexOfObjectIdenticalTo:dropped] : NSNotFound;
    if (from == NSNotFound && sm && dropped) {
        for (NSUInteger i = 0; i < sm.rows.count; i++) {
            BKIOSSwipeRowModel *cand = sm.rows[i];
            if (cand.colIdHash == dropped.colIdHash && cand.sectionHash == dropped.sectionHash &&
                ((dropped.rowId != 0u && cand.rowId == dropped.rowId) ||
                 (dropped.rowId == 0u && cand.rowIndex == dropped.rowIndex))) {
                from = i;
                break;
            }
        }
    }
    if (from == NSNotFound) {
        [self endReorderSnapshotMode];
        return;
    }
    NSIndexPath *srcIP = [NSIndexPath indexPathForItem:(NSInteger)from inSection:_dragSourceIP.section];
    // Where UIKit opened the gap; but if the page has scrolled on under a still finger, the row under the finger
    CGFloat y = [coordinator.session locationInView:_scrollView].y;
    NSInteger under = 0;
    while (under + 1 < (NSInteger)sm.rows.count && y >= CGRectGetMaxY(sm.rows[(NSUInteger)under].rectInScroll)) under++;
    NSIndexPath *destIP = coordinator.destinationIndexPath;
    if (!destIP || destIP.section != srcIP.section || labs((long)(destIP.item - under)) > 1) {
        destIP = [NSIndexPath indexPathForItem:under inSection:srcIP.section];
    }

    BKIOSSwipeRowModel *moved = sm.rows[(NSUInteger)srcIP.item];
    uint32_t fromIdx = moved.rowIndex;
    uint32_t toIdx = sm.rows[(NSUInteger)destIP.item].rowIndex;

    if (![srcIP isEqual:destIP]) {
        NSMutableArray<BKIOSSwipeRowModel *> *mut = [sm.rows mutableCopy];
        [mut removeObjectAtIndex:(NSUInteger)srcIP.item];
        [mut insertObject:moved atIndex:(NSUInteger)destIP.item];
        sm.rows = [mut copy];
        [collectionView performBatchUpdates:^{
            [collectionView moveItemAtIndexPath:srcIP toIndexPath:destIP];
        } completion:nil];
    }
    [coordinator dropItem:dropItem.dragItem toItemAtIndexPath:destIP];

    _dragActive = NO;
    _dragSettling = YES;
    if (fromIdx != toIdx && _canvas) {
        [_canvas emitReorderOfRow:moved toIdx:toIdx];
    }
    uint64_t settleGen = ++_dragGen;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.36 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BKIOSSwipeRowHost *s = weakSelf;
        if (s && s->_dragGen == settleGen) {
            [s endReorderSnapshotMode];
        }
    });
}

- (void)collectionView:(UICollectionView *)collectionView dragSessionDidEnd:(id<UIDragSession>)session {
    (void)collectionView; (void)session;
    if (_dragActive && !_dragSettling) {
        [self endReorderSnapshotMode];
    }
}

#pragma mark - UICollectionViewDataSource

- (NSInteger)numberOfSectionsInCollectionView:(UICollectionView *)collectionView {
    (void)collectionView;
    return (NSInteger)_sections.count;
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    (void)collectionView;
    if (section < 0 || (NSUInteger)section >= _sections.count) return 0;
    return (NSInteger)_sections[(NSUInteger)section].rows.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    BKIOSSwipeRowCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"bk_swipe_cell" forIndexPath:indexPath];
    BKIOSSwipeRowModel *rm = [self rowModelAtIndexPath:indexPath];
    cell.bkRowId = rm ? rm.rowId : 0u;
    cell.bkRow = rm;
    cell.bkRowHeight = rm ? rm.rectInScroll.size.height : 44.0;
    if (rm && rm.reorderable && rm.editModeGrabber) {
        UICellAccessoryReorder *acc = [[UICellAccessoryReorder alloc] init];
        acc.displayedState = UICellAccessoryDisplayedAlways;
        cell.accessories = @[acc];
    } else {
        cell.accessories = @[];
    }
    __weak typeof(self) weakSelf = self;
    cell.bkOnSwiped = ^(BKIOSSwipeRowCell *c) {
        [weakSelf holdCell:c];
    };
    cell.bkOnSwipeStateChanged = ^(BKIOSSwipeRowCell *c, BOOL swiped) {
        BKIOSSwipeRowHost *hs = weakSelf;
        if (!hs || hs->_closingDelete) return;
        UIView *bv = hs->_backingViews[@(c.bkRowId)];
        UIView *line = bv ? [bv viewWithTag:9001] : nil;
        if (line) {
            line.alpha = swiped ? 1.0 : 0.0;
        }
        BKIOSCanvasView *cv = hs.canvas;
        if (cv) {
            [cv invalidateAxForSwipeButtons];
            [cv requestDisplayLinkWake:YES]; // a row that closes is let go once it has
        }
    };
    return cell;
}

@end
