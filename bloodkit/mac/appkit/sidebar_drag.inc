// Part of `@implementation BKMacHostedSidebarManager`: dragging rows and cards.
//
// A dragged row leaves the list, and a dashed slot takes its place. The slot is a row of the outline view (or a place of
// the grid) that follows the pointer, so AppKit moves the neighbours. What the slot stands between when the button is let go
// is the move. The app hears of it once and answers with its new order; until then the sidebar already shows it.

- (BOOL)canDrag:(BKMacSidebarNode *)node {
    return _movesOn && !_dragged && bk_sidebar_is_row(node) && (node.flags & BK_MSBL_IFLAG_DRAGGABLE) != 0u && !node.disabled;
}

- (NSMutableArray<BKMacSidebarNode *> *)listOf:(BKSidebarItem *)parent { return parent ? parent.children : _roots; }

/// Changes rows together, sliding unless the system asks for less motion.
- (void)changeRows:(BOOL)animated by:(void (^)(void))work {
    BOOL slides = animated && !bk_reduce_motion_enabled() && _outlineView.window;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        bk_sidebar_pace(ctx, slides);
        [self->_outlineView beginUpdates];
        work();
        [self->_outlineView endUpdates];
    }];
}

/// How `v` looks now, to fade out where it was.
static NSImageView *bk_sidebar_photo(NSView *v, NSRect r) {
    CGFloat k = v.window.backingScaleFactor > 0.0 ? v.window.backingScaleFactor : 2.0;
    size_t w = (size_t)ceil(r.size.width * k), h = (size_t)ceil(r.size.height * k);
    if (w < 1u || h < 1u || !v.layer) return nil;
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8u, 0u, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(rgb);
    if (!c) return nil;
    CGContextScaleCTM(c, k, k);
    if (v.isFlipped) {
        CGContextTranslateCTM(c, 0.0, r.size.height);
        CGContextScaleCTM(c, 1.0, -1.0);
    }
    [v.layer renderInContext:c];
    CGImageRef picture = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    if (!picture) return nil;
    NSImageView *photo = [[NSImageView alloc] initWithFrame:r];
    photo.imageScaling = NSImageScaleNone;
    photo.image = [[NSImage alloc] initWithCGImage:picture size:r.size];
    photo.accessibilityElement = NO;
    photo.cell.accessibilityElement = NO;
    CGImageRelease(picture);
    return photo;
}

/// Rebuilds the list in `work`. What stays slides from where it was. `leaving` fade out there, and what is new fades in, also
/// a card that was a row. `landed` was in the place of the slot.
- (void)slideThrough:(void (^)(void))work leaving:(NSSet<BKMacSidebarNode *> *)leaving landed:(BKMacSidebarNode *)landed {
    if (bk_reduce_motion_enabled() || !_outlineView.window) {
        work();
        return;
    }
    NSMapTable<BKMacSidebarNode *, NSValue *> *rows = [NSMapTable strongToStrongObjectsMapTable], *cards = [NSMapTable strongToStrongObjectsMapTable];
    NSMutableArray<NSImageView *> *gone = [NSMutableArray array];
    BKMacSidebarNode *pins = _pinsNode;
    __block NSImageView *pinsGone = nil;
    [self eachSeen:^(BKMacSidebarNode *n, NSView *v, BOOL isCard) {
        NSRect r = [self->_outlineView convertRect:v.bounds fromView:v];
        [isCard ? cards : rows setObject:[NSValue valueWithRect:r] forKey:n];
        if (landed && n == self->_slotNode) [rows setObject:[NSValue valueWithRect:r] forKey:landed];
        if (n != pins && ![leaving containsObject:n]) return;
        NSImageView *photo = bk_sidebar_photo(v, r);
        if (n == pins) pinsGone = photo;
        else if (photo) [gone addObject:photo];
    }];
    work();
    [_outlineView layoutSubtreeIfNeeded];
    if (rows.count == 0u) return;
    if (pins && !_pinsNode && pinsGone) [gone setArray:[[gone filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSImageView *p, NSDictionary *d) {
        (void)d;
        return !NSContainsRect(pinsGone.frame, p.frame); // the cards are on it already
    }]] arrayByAddingObject:pinsGone]];
    for (NSImageView *p in gone) [_outlineView addSubview:p positioned:NSWindowBelow relativeTo:nil];
    CAMediaTimingFunction *curve = [CAMediaTimingFunction functionWithControlPoints:0.22f :1.0f :0.36f :1.0f];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.1; // before the rows come over it
        for (NSImageView *p in gone) p.animator.alphaValue = 0.0;
    } completionHandler:^{
        for (NSImageView *p in gone) [p removeFromSuperview];
    }];
    [self eachSeen:^(BKMacSidebarNode *n, NSView *v, BOOL isCard) {
        NSValue *old = [isCard ? cards : rows objectForKey:n];
        NSRect now = [self->_outlineView convertRect:v.bounds fromView:v];
        CGFloat x = NSMinX(old.rectValue) - NSMinX(now), y = NSMinY(old.rectValue) - NSMinY(now);
        if (old && hypot(x, y) < 0.5) return;
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:old ? @"transform" : @"opacity"];
        a.fromValue = old ? [NSValue valueWithCATransform3D:CATransform3DMakeTranslation(x, y, 0.0)] : @0.0;
        a.duration = 0.26;
        a.timingFunction = old ? curve : [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [bk_land_layer(v) addAnimation:a forKey:@"bk.slide"];
    }];
}

/// Every row and card that has a view.
- (void)eachSeen:(void (^)(BKMacSidebarNode *n, NSView *v, BOOL isCard))see {
    [_outlineView enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rv, NSInteger row) {
        BKMacSidebarNode *n = row >= 0 && row < self->_outlineView.numberOfRows ? [self->_outlineView itemAtRow:row] : nil;
        if ([n isKindOfClass:BKMacSidebarNode.class]) see(n, rv, NO);
    }];
    if (_pinsNode && _grid.window) for (BKMacSidebarCardView *c in _grid.cards) if (!c.hidden) see(c.node, c, YES);
}

/// No card is left: their row goes, and the list slides up.
- (void)closePins {
    if (!_pinsNode) return;
    NSUInteger at = [_roots indexOfObjectIdenticalTo:_pinsNode];
    _pinsNode = nil;
    if (at == NSNotFound) return;
    [_roots removeObjectAtIndex:at];
    if (!_homeParent && _homeCard < 0 && _homeIndex > at) _homeIndex--;
    [self changeRows:YES by:^{
        [self->_outlineView removeItemsAtIndexes:[NSIndexSet indexSetWithIndex:at] inParent:nil withAnimation:NSTableViewAnimationEffectFade];
    }];
}

- (void)fitGrid {
    NSInteger row = _pinsNode ? [_outlineView rowForItem:_pinsNode] : -1;
    if (row < 0 || fabs([_outlineView rectOfRow:row].size.height - [_grid heightNow]) < 0.5) return;
    [_outlineView noteHeightOfRowsWithIndexesChanged:[NSIndexSet indexSetWithIndex:(NSUInteger)row]];
}

/// Takes the slot out of the list, or puts it at `index` of `parent`, counted without it.
- (void)putSlot:(BOOL)shown in:(BKMacSidebarNode *)parent at:(NSUInteger)index caption:(NSString *)caption animated:(BOOL)animated {
    BKMacSidebarNode *from = _slotNode.parent;
    NSMutableArray *old = _slotShown ? [self listOf:from] : nil;
    NSUInteger was = old ? [old indexOfObjectIdenticalTo:_slotNode] : NSNotFound;
    BOOL hint = caption.length > 0u;
    if (shown && was != NSNotFound && from == parent && was == index) {
        // Only its words change
    } else {
        NSTableViewAnimationOptions fade = animated && !bk_reduce_motion_enabled() ? NSTableViewAnimationEffectFade : NSTableViewAnimationEffectNone;
        if (was != NSNotFound) [old removeObjectAtIndex:was];
        NSMutableArray *next = shown ? [self listOf:parent] : nil;
        if (next) {
            index = MIN(index, next.count);
            [next insertObject:_slotNode atIndex:index];
        }
        _slotNode.parent = shown ? parent : nil;
        if (shown && parent && ![_outlineView isItemExpanded:parent]) [_outlineView expandItem:parent];
        [self changeRows:animated by:^{
            if (was != NSNotFound && next) {
                [self->_outlineView moveItemAtIndex:(NSInteger)was inParent:from toIndex:(NSInteger)index inParent:parent];
            } else if (was != NSNotFound) {
                [self->_outlineView removeItemsAtIndexes:[NSIndexSet indexSetWithIndex:was] inParent:from withAnimation:fade];
            } else if (next) {
                [self->_outlineView insertItemsAtIndexes:[NSIndexSet indexSetWithIndex:index] inParent:parent withAnimation:fade];
            }
            [self fitGrid];
        }];
        _slotShown = shown;
    }
    _slotNode.label = caption;
    NSInteger row = shown ? [_outlineView rowForItem:_slotNode] : -1;
    if (row < 0) return;
    BKMacSidebarSlotRowView *rv = (BKMacSidebarSlotRowView *)[_outlineView rowViewAtRow:row makeIfNecessary:YES];
    if (![rv isKindOfClass:BKMacSidebarSlotRowView.class]) return;
    rv.slot.caption = caption;
    rv.slot.look = hint ? BKSidebarSlotHint : BKSidebarSlotGap;
}

- (void)putGridSlot:(NSInteger)index animated:(BOOL)animated {
    if (_grid.slotIndex == index) return;
    _grid.slotIndex = index;
    BOOL slides = animated && !bk_reduce_motion_enabled();
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        bk_sidebar_pace(ctx, slides);
        [self->_grid arrange:slides];
        [self fitGrid];
    }];
}

- (void)putRingOn:(BKMacSidebarNode *)node {
    if (_into == node) return;
    _into = node;
    NSInteger row = node ? [_outlineView rowForItem:node] : -1;
    if (row < 0) {
        [_ring removeFromSuperview];
        _ring = nil;
    } else {
        if (!_ring) {
            _ring = [[BKMacSidebarSlotView alloc] initWithFrame:NSZeroRect];
            _ring.look = BKSidebarSlotRing;
        }
        // In the row, so that it goes where the row goes
        NSTableRowView *rv = [_outlineView rowViewAtRow:row makeIfNecessary:YES];
        [rv addSubview:_ring];
        _ring.frame = NSInsetRect(rv.bounds, BKSidebarInset, 1.0);
    }
    // The gap stays where it is, or the row under the pointer would move away. It fades, for the row is the target now
    NSInteger slotRow = _slotShown ? [_outlineView rowForItem:_slotNode] : -1;
    if (slotRow >= 0) [_outlineView rowViewAtRow:slotRow makeIfNecessary:YES].alphaValue = node ? 0.35 : 1.0;
}

/// No row but the one that is dragged is out of the cards.
- (BOOL)listIsEmpty { return bk_sidebar_count_rows(_roots) == 0u; }

/// Where a card is dropped while the list has no rows: under its heading, or at the end.
- (BKMacSidebarNode *)emptyListParent {
    for (BKMacSidebarNode *n in _roots) if (n.kind == BK_MSBL_ITEM_SECTION && !bk_sidebar_is_pinned(n)) return n;
    return nil;
}

/// The dragged row or card leaves its place, and the slot stands there. `grab` says where in it the pointer is, from 0 to 1.
- (void)beginMoveOf:(BKMacSidebarNode *)node grab:(NSPoint)grab {
    if (![self canDrag:node]) return;
    [_landed stop];
    _landed = nil;
    _dragged = node;
    _grab = grab;
    _grown = NO;
    _trailCount = 0u;
    _suppressSelection = _suppressExpand = YES;
    _homeCard = _cardsOn ? (NSInteger)[_cards indexOfObjectIdenticalTo:node] : -1;
    if (_homeCard == NSNotFound) _homeCard = -1;
    _homeParent = node.parent;
    _homeIndex = 0u;
    _asCard = _inGrid = _homeCard >= 0;
    _grid.dragging = YES;
    if (_inGrid) {
        _grid.draggedId = node.itemId;
        _grid.slotIndex = _homeCard;
        [_grid arrange:NO];
        [self showHintIfListIsEmpty];
    } else {
        NSMutableArray *list = [self listOf:_homeParent];
        NSUInteger at = [list indexOfObjectIdenticalTo:node];
        _homeIndex = at;
        if (at != NSNotFound) {
            [list removeObjectAtIndex:at];
            [self changeRows:NO by:^{
                [self->_outlineView removeItemsAtIndexes:[NSIndexSet indexSetWithIndex:at] inParent:self->_homeParent withAnimation:NSTableViewAnimationEffectNone];
            }];
            [self putSlot:YES in:_homeParent at:at caption:nil animated:NO];
        }
        if (_cardsOn && !_pinsNode) {
            // The first card needs a place to go to
            _pinsNode = [self makePinsNode];
            [_roots insertObject:_pinsNode atIndex:0u];
            if (!_homeParent) _homeIndex++;
            [_grid arrange:NO];
            [self changeRows:YES by:^{
                [self->_outlineView insertItemsAtIndexes:[NSIndexSet indexSetWithIndex:0u] inParent:nil withAnimation:NSTableViewAnimationEffectFade];
            }];
        } else if (_cardsOn) {
            [_grid arrange:NO];
        }
    }
    _suppressSelection = _suppressExpand = NO;
}

- (void)showHintIfListIsEmpty {
    if (![self listIsEmpty]) {
        [self putSlot:NO in:nil at:0u caption:nil animated:YES];
        return;
    }
    BKMacSidebarNode *under = [self emptyListParent];
    [self putSlot:YES in:under at:under ? 0u : _roots.count caption:_unpinLabel animated:YES];
}

- (BkSidebarMove)moveIn:(BKMacSidebarNode *)parent at:(NSUInteger)index {
    // The rows as they are without the slot
    NSMutableArray *list = _slotShown ? [self listOf:_slotNode.parent] : nil;
    NSUInteger was = list ? [list indexOfObjectIdenticalTo:_slotNode] : NSNotFound;
    if (was != NSNotFound) [list removeObjectAtIndex:was];
    BkSidebarMove m = bk_sidebar_move_to(_dragged, _roots, parent, index);
    if (was != NSNotFound) [list insertObject:_slotNode atIndex:was];
    return m;
}

- (void)goToList:(BKMacSidebarNode *)parent at:(NSUInteger)index {
    BkSidebarMove m = [self moveIn:parent at:index];
    if (m.kind == BK_MSBL_MOVE_NONE) return;
    _inGrid = NO;
    [self putRingOn:nil];
    if (_cardsOn) [self putGridSlot:-1 animated:YES];
    [self putSlot:YES in:parent at:index caption:_cardsOn && m.kind == BK_MSBL_MOVE_UNPIN ? _unpinLabel : nil animated:YES];
    [self showPreviewAsCard:NO];
}

/// Follows the pointer, at `p` in the window. NO when there is nothing to drop on.
- (BOOL)moveTo:(NSPoint)p {
    if (!_dragged || _landing) return NO;
    double *seen = _trail[_trailCount++ % 12u];
    seen[0] = CACurrentMediaTime();
    seen[1] = p.x;
    seen[2] = p.y;
    if (!_grown && [self isSeen]) {
        // It was picked up as it lay there, and grows into the hand
        _grown = YES;
        [self giveSessionPreview];
    }
    _suppressSelection = _suppressExpand = YES;
    BKMacSidebarNode *into = _into, *parent = _slotNode.parent;
    BOOL grid = _inGrid;
    NSUInteger at = grid ? (NSUInteger)_grid.slotIndex : [self slotIndex];
    BOOL ok = [self followTo:[_outlineView convertPoint:p fromView:nil]];
    _suppressSelection = _suppressExpand = NO;
    // A trackpad ticks as the row snaps to another place, in the frame that shows it there
    BOOL same = into == _into && grid == _inGrid && (_into || (_inGrid ? at == (NSUInteger)_grid.slotIndex : parent == _slotNode.parent && at == [self slotIndex]));
    if (ok && !same) {
        [NSHapticFeedbackManager.defaultPerformer performFeedbackPattern:NSHapticFeedbackPatternAlignment
                                                         performanceTime:NSHapticFeedbackPerformanceTimeDrawCompleted];
    }
    return ok;
}

- (NSUInteger)slotIndex { return _slotShown ? [[self listOf:_slotNode.parent] indexOfObjectIdenticalTo:_slotNode] : NSNotFound; }

/// Whether `v` has passed `edge`. A hand is never quite still, so from where the row is already it takes some points more to
/// leave: `is` says on which side of the edge that is, 1 past it, -1 before it, and 0 for neither.
static BOOL bk_sidebar_past(CGFloat v, CGFloat edge, int is) { return v >= edge - (CGFloat)is * BK_DRAG_HYSTERESIS; }

- (BOOL)followTo:(NSPoint)p {
    NSInteger pins = _pinsNode ? [_outlineView rowForItem:_pinsNode] : -1;
    if (pins >= 0 && !bk_sidebar_past(p.y, NSMaxY([_outlineView rectOfRow:pins]), _inGrid ? -1 : 0)) {
        [self putRingOn:nil];
        NSPoint q = [_grid convertPoint:p fromView:_outlineView];
        NSRect here = _inGrid && _grid.slotIndex >= 0 ? NSInsetRect([_grid frameOfPlace:(NSUInteger)_grid.slotIndex], -BKSidebarCardGap * 0.5 - BK_DRAG_HYSTERESIS, -BKSidebarCardGap * 0.5 - BK_DRAG_HYSTERESIS) : NSZeroRect;
        _inGrid = YES;
        if (!NSPointInRect(q, here)) [self putGridSlot:[_grid placeAtPoint:q] animated:YES];
        [self showHintIfListIsEmpty];
        [self showPreviewAsCard:YES];
        return YES;
    }
    // A pointer beside the rows, but in the sidebar, is on them
    NSInteger row = [_outlineView rowAtPoint:NSMakePoint(NSMidX(_outlineView.bounds), p.y)];
    BKMacSidebarNode *on = row >= 0 ? [_outlineView itemAtRow:row] : nil;
    if (on == _slotNode && on) {
        [self goToList:_slotNode.parent at:[[self listOf:_slotNode.parent] indexOfObjectIdenticalTo:_slotNode]];
        return YES;
    }
    if (!on) {
        // Below all rows: the end of the list, in its last group
        BKMacSidebarNode *last = _roots.lastObject;
        if (last == _slotNode) last = _roots.count > 1u ? _roots[_roots.count - 2u] : nil;
        BKMacSidebarNode *group = last.kind == BK_MSBL_ITEM_SECTION && !bk_sidebar_is_pinned(last) ? last : nil;
        NSUInteger n = [self listOf:group].count - (_slotShown && _slotNode.parent == group ? 1u : 0u);
        [self goToList:group at:n];
        return YES;
    }
    if (on.kind == BK_MSBL_ITEM_SECTION) {
        [self goToList:on at:0u];
        return YES;
    }
    NSRect r = [_outlineView rectOfRow:row];
    CGFloat h = r.size.height, down = p.y - NSMinY(r);
    // The ring holds on too, but leaves half of the quarter above and below it to the places beside the row
    CGFloat ring = h * 0.25 - (_into == on ? fmin(BK_DRAG_HYSTERESIS, h * 0.125) : 0.0);
    if (down >= ring && down <= h - ring && bk_sidebar_can_nest(_dragged, on)) {
        _inGrid = NO;
        if (_cardsOn) [self putGridSlot:-1 animated:YES];
        [self putRingOn:on];
        [self showPreviewAsCard:NO];
        return YES;
    }
    BKMacSidebarNode *parent = on.parent;
    NSUInteger at = [self indexWithoutSlot:on];
    int side = 0; // where the gap is already, above this row or below it
    if (_slotShown && !_into && !_inGrid && _slotNode.parent == parent) {
        NSUInteger gap = [self slotIndex];
        side = gap == at ? -1 : gap == at + 1u ? 1 : 0;
    }
    if (bk_sidebar_past(down, h * 0.5, side)) {
        at++;
        if (bk_sidebar_is_folder(on) && on.children.count > 0u && [_outlineView isItemExpanded:on]) {
            parent = on; // just below an open folder is its first row
            at = 0u;
        } else {
            // At the end of a folder the pointer left of its rows means below the folder
            while (bk_sidebar_is_folder(parent) && at == [self listOf:parent].count - (_slotShown && _slotNode.parent == parent ? 1u : 0u) &&
                   p.x < NSMinX([_outlineView frameOfCellAtColumn:0 row:row]) - 2.0) {
                at = [self indexWithoutSlot:parent] + 1u;
                parent = parent.parent;
            }
        }
    }
    [self goToList:parent at:at];
    return YES;
}

- (NSUInteger)indexWithoutSlot:(BKMacSidebarNode *)node {
    NSArray *list = [self listOf:node.parent];
    NSUInteger at = [list indexOfObjectIdenticalTo:node];
    if (_slotShown && _slotNode.parent == node.parent && [list indexOfObjectIdenticalTo:_slotNode] < at) at--;
    return at;
}

/// The drag goes on outside of the sidebar. The gap is again where the row came from.
- (void)leaveMove {
    if (!_dragged || _landing) return;
    _suppressSelection = _suppressExpand = YES;
    [self putRingOn:nil];
    _inGrid = _homeCard >= 0;
    if (_inGrid) {
        [self putGridSlot:_homeCard animated:YES];
        [self showHintIfListIsEmpty];
    } else {
        if (_cardsOn) [self putGridSlot:-1 animated:YES];
        [self putSlot:YES in:_homeParent at:_homeIndex caption:nil animated:YES];
    }
    [self showPreviewAsCard:_inGrid];
    _suppressSelection = _suppressExpand = NO;
}

/// What letting go here does. Nothing when it is back where it was.
- (BkSidebarMove)moveNow {
    if (_into) return (BkSidebarMove){BK_MSBL_MOVE_INTO, _into.itemId, 0u};
    if (_inGrid) return _grid.slotIndex != _homeCard ? (BkSidebarMove){BK_MSBL_MOVE_PIN, 0u, (uint32_t)MAX(0, _grid.slotIndex)} : (BkSidebarMove){BK_MSBL_MOVE_NONE, 0u, 0u};
    if (_slotShown) {
        BKMacSidebarNode *parent = _slotNode.parent;
        NSUInteger at = [[self listOf:parent] indexOfObjectIdenticalTo:_slotNode];
        if (_homeCard >= 0 || parent != _homeParent || at != _homeIndex) return [self moveIn:parent at:at];
    }
    return (BkSidebarMove){BK_MSBL_MOVE_NONE, 0u, 0u};
}

/// For the app to read in its next frame.
- (void)tell:(BkSidebarMove)m { [_moves addObject:@[@(_dragged.itemId), @(m.kind), @(m.target), @(m.index)]]; }

/// The button was let go in the sidebar. NO when nothing can be dropped there.
- (BOOL)dropMove {
    BKMacSidebarNode *node = _dragged;
    if (!node) return NO;
    BKMacSidebarNode *parent = _homeParent;
    NSUInteger at = _homeIndex;
    if (!_into && !_inGrid && _slotShown) {
        parent = _slotNode.parent;
        at = [[self listOf:parent] indexOfObjectIdenticalTo:_slotNode];
    }
    BkSidebarMove m = [self moveNow];
    if (m.kind == BK_MSBL_MOVE_NONE) {
        [self endMove];
        return YES; // back in its place
    }
    BKMacSidebarNode *into = _into;
    BOOL home = NO;
    [self putBackWithoutNode];
    if (m.kind == BK_MSBL_MOVE_INTO && into && !bk_sidebar_is_folder(into)) {
        // The app makes the folder. Until it has, the row stays where it was
        home = YES;
        parent = _homeParent;
        at = _homeIndex;
        if (_homeCard >= 0) [_cards insertObject:node atIndex:(NSUInteger)_homeCard];
        else [[self listOf:parent] insertObject:node atIndex:MIN(at, [self listOf:parent].count)];
    } else {
        node.flags &= ~BK_MSBL_IFLAG_PINNED;
        if (into) {
            parent = into;
            at = into.children.count;
        }
        if (m.kind == BK_MSBL_MOVE_PIN) node.flags |= BK_MSBL_IFLAG_PINNED;
        if (m.kind == BK_MSBL_MOVE_PIN && _cardsOn) {
            [_cards insertObject:node atIndex:MIN((NSUInteger)m.index, _cards.count)];
            node.parent = nil;
            node.parentId = 0u;
        } else {
            NSMutableArray *list = [self listOf:parent];
            [list insertObject:node atIndex:MIN(at, list.count)];
            node.parent = parent;
            node.parentId = parent.itemId;
        }
    }
    if (!_told) [self tell:m];
    [self finishMove:home];
    return YES;
}

/// Without slot, ring and the dragged row, ready for the row to go in somewhere.
- (void)putBackWithoutNode {
    _shown = [self rowsShown];
    _suppressSelection = _suppressExpand = YES;
    [self putRingOn:nil];
    _gapParent = _slotShown ? _slotNode.parent : nil;
    _gapIndex = _slotShown ? [[self listOf:_gapParent] indexOfObjectIdenticalTo:_slotNode] : NSNotFound;
    if (_slotShown) {
        [[self listOf:_slotNode.parent] removeObjectIdenticalTo:_slotNode];
        _slotNode.parent = nil;
        _slotShown = NO;
    }
    [_cards removeObjectIdenticalTo:_dragged];
}

/// The rows as the model has them, those in closed folders left out.
static void bk_sidebar_seen_rows(NSOutlineView *ov, NSArray<BKMacSidebarNode *> *list, NSMutableArray *out) {
    for (BKMacSidebarNode *n in list) {
        [out addObject:n];
        if (n.children.count > 0u && [ov isItemExpanded:n]) bk_sidebar_seen_rows(ov, n.children, out);
    }
}

/// Only the slot goes and only the dragged row comes, so what is beside them stands still, also while it still slides. NO
/// when the list isn't as the model has it then.
- (BOOL)swapSlotFor:(BKMacSidebarNode *)node {
    BOOL listed = ![_cards containsObject:node];
    BKMacSidebarNode *closed = listed && node.parent && ![_outlineView isItemExpanded:node.parent] ? node.parent : nil;
    NSUInteger at = listed ? [[self listOf:node.parent] indexOfObjectIdenticalTo:node] : NSNotFound;
    if ((listed && at == NSNotFound) || (_gapIndex == NSNotFound && !listed && !_grid.superview)) return NO;
    [self changeRows:NO by:^{
        if (self->_gapIndex != NSNotFound) {
            [self->_outlineView removeItemsAtIndexes:[NSIndexSet indexSetWithIndex:self->_gapIndex] inParent:self->_gapParent withAnimation:NSTableViewAnimationEffectNone];
        }
        if (listed && !closed) [self->_outlineView insertItemsAtIndexes:[NSIndexSet indexSetWithIndex:at] inParent:node.parent withAnimation:NSTableViewAnimationEffectNone];
        [self fitGrid];
    }];
    if (closed) [_outlineView reloadItem:closed reloadChildren:YES]; // it may be the first in there
    else if (listed) [self openRows:@[node]];
    NSMutableArray *rows = [NSMutableArray array];
    bk_sidebar_seen_rows(_outlineView, _roots, rows);
    if ((NSInteger)rows.count != _outlineView.numberOfRows) return NO;
    for (NSUInteger i = 0u; i < rows.count; i++) if ([_outlineView itemAtRow:(NSInteger)i] != rows[i]) return NO;
    return YES;
}

/// The row comes where the slot was, below its picture. `slides` when it isn't where that went: then it goes back to its old
/// place, and the others make room for it.
- (void)finishMove:(BOOL)slides {
    [_stage leave];
    _stage = nil;
    BKMacSidebarNode *node = _dragged;
    _dragged = nil;
    _told = NO;
    _homeParent = nil;
    _homeCard = -1;
    _inGrid = NO;
    void (^cards)(void) = ^{
        self->_grid.dragging = NO;
        self->_grid.draggedId = 0u;
        self->_grid.slotIndex = -1;
        [self->_grid setNodes:self->_cards animated:NO];
    };
    BOOL closes = _pinsNode && _cards.count == 0u, swapped = NO;
    if (!closes) cards();
    if (!closes && !slides && (_cards.count == 0u || _pinsNode)) {
        _suppressSelection = _suppressExpand = YES;
        swapped = [self swapSlotFor:node];
        _suppressSelection = _suppressExpand = NO;
        if (!swapped) _shown = nil; // some rows may have changed already, so the list is built anew
    }
    if (!swapped) {
        void (^rows)(BOOL) = ^(BOOL animated) {
            if (closes) cards();
            if (self->_cardsOn) [self placePinsNode];
            [self showRowsFrom:self->_shown anew:nil animated:animated];
        };
        if (slides) rows(YES);
        else [self slideThrough:^{ rows(NO); } leaving:nil landed:node];
    }
    _shown = nil;
    [self applySelectionId:_liveSelectedId];
    [self invalidateSyncCache];
    [self pushEvent:BK_EV_WAKE a:0u b:0u c:0u]; // what the app said in the meantime, and the move, are read now
}

/// The drag is over. Whatever was not dropped goes back.
- (void)endMove {
    _session = nil;
    if (!_dragged || _landing) return;
    BKMacSidebarNode *node = _dragged;
    [self putBackWithoutNode];
    if (_homeCard >= 0) {
        [_cards insertObject:node atIndex:MIN((NSUInteger)_homeCard, _cards.count)];
    } else {
        NSMutableArray *list = [self listOf:_homeParent];
        [list insertObject:node atIndex:MIN(_homeIndex, list.count)];
    }
    [self finishMove:NO];
}

// --- The picture under the pointer ---

static NSImage *bk_sidebar_drawn(NSSize size, CGFloat scale, NSAppearance *look, void (^draw)(NSRect r)) {
    NSInteger w = (NSInteger)ceil(size.width * scale), h = (NSInteger)ceil(size.height * scale);
    if (w < 1 || h < 1) return nil;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4
        hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep = [rep bitmapImageRepByRetaggingWithColorSpace:NSColorSpace.sRGBColorSpace] ?: rep;
    rep.size = size;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [look performAsCurrentDrawingAppearance:^{ draw(NSMakeRect(0.0, 0.0, size.width, size.height)); }];
    [NSGraphicsContext restoreGraphicsState];
    NSImage *img = [[NSImage alloc] initWithSize:size];
    [img addRepresentation:rep];
    return img;
}

/// The name of a card in two lines. NSString breaks a short name into other lines than the text field on the card does.
static void bk_sidebar_draw_card_name(NSString *name, NSFont *font, NSColor *color, NSRect r) {
    NSTextStorage *text = [[NSTextStorage alloc] initWithString:name attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: color }];
    NSLayoutManager *lines = [NSLayoutManager new];
    NSTextContainer *room = [[NSTextContainer alloc] initWithSize:NSMakeSize(r.size.width, 1000.0)];
    room.lineFragmentPadding = 0.0;
    room.maximumNumberOfLines = 2u;
    room.lineBreakMode = NSLineBreakByTruncatingTail;
    [lines addTextContainer:room];
    [text addLayoutManager:lines];
    NSGraphicsContext *up = NSGraphicsContext.currentContext;
    [NSGraphicsContext saveGraphicsState];
    CGContextTranslateCTM(up.CGContext, NSMinX(r), NSMaxY(r));
    CGContextScaleCTM(up.CGContext, 1.0, -1.0);
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:up.CGContext flipped:YES];
    [lines drawGlyphsForGlyphRange:[lines glyphRangeForTextContainer:room] atPoint:NSZeroPoint];
    NSGraphicsContext.currentContext = up;
    [NSGraphicsContext restoreGraphicsState];
}

/// What a row or card in the hand lies on.
static NSColor *bk_sidebar_held_fill(BOOL filled, BOOL dark) {
    return filled ? NSColor.controlAccentColor : dark ? [NSColor colorWithWhite:0.25 alpha:1.0] : NSColor.whiteColor;
}

static NSDraggingImageComponent *bk_sidebar_part(NSDraggingImageComponentKey key, NSImage *img, NSRect frame) {
    NSDraggingImageComponent *c = [NSDraggingImageComponent draggingImageComponentWithKey:key];
    c.contents = img;
    c.frame = frame;
    return c;
}

/// The dragged row as it lies under the pointer, wide as in the list or small as a card. Both have the same parts, so
/// AppKit moves each part from its old place to the new one when the shape changes.
/// In a row its symbol and name are where they will be in the place below it.
- (NSArray<NSDraggingImageComponent *> *)previewParts:(BOOL)asCard size:(NSSize)size {
    BKMacSidebarNode *n = _dragged;
    NSAppearance *look = _outlineView.effectiveAppearance;
    CGFloat scale = _outlineView.window.backingScaleFactor > 0.0 ? _outlineView.window.backingScaleFactor : 2.0;
    BOOL dark = bk_is_dark(look), filled = n.itemId == _liveSelectedId, rtl = _outlineView.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft;
    NSColor *ink = filled ? NSColor.whiteColor : NSColor.labelColor;
    NSColor *iconInk = bk_sidebar_icon_ink(n, filled);
    const CGFloat room = 14.0; // for the shadow
    NSImage *back = bk_sidebar_drawn(NSMakeSize(size.width + 2.0 * room, size.height + 2.0 * room), scale, look, ^(NSRect r) {
        NSShadow *shadow = [NSShadow new];
        shadow.shadowColor = [NSColor colorWithWhite:0.0 alpha:dark ? 0.55 : 0.28];
        shadow.shadowBlurRadius = 9.0;
        shadow.shadowOffset = NSMakeSize(0.0, -3.0);
        CGFloat rad = asCard ? BKSidebarCardRadius : BKSidebarRowRadius;
        NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, room, room) xRadius:rad yRadius:rad];
        [NSGraphicsContext saveGraphicsState];
        [shadow set];
        [bk_sidebar_held_fill(filled, dark) setFill];
        [shape fill];
        [NSGraphicsContext restoreGraphicsState];
    });
    NSMutableArray *parts = [NSMutableArray arrayWithObject:bk_sidebar_part(@"bk.back", back, NSMakeRect(-room, -room, size.width + 2.0 * room, size.height + 2.0 * room))];
    CGFloat pad = asCard ? 11.0 : 9.0, upper = size.height - BKSidebarCardIconMid;
    NSRect (^at)(CGFloat, CGFloat, NSSize) = ^(CGFloat x, CGFloat midY, NSSize s) {
        return NSMakeRect(rtl ? size.width - x - s.width : x, midY - s.height * 0.5, s.width, s.height);
    };
    CGFloat iconEnd = pad;
    BOOL bold = NO;
    if (@available(macOS 27.0, *)) bold = filled; // as its row
    BOOL works = bk_sidebar_works(n);
    NSImage *symbol = works ? nil : bk_sidebar_symbol(n, 15.0);
    if (works) {
        NSSize s = NSMakeSize(16.0, 16.0);
        NSImage *img = bk_sidebar_drawn(s, scale, look, ^(NSRect r) { [BKPulseGridView drawStillIn:r color:iconInk]; });
        [parts addObject:bk_sidebar_part(NSDraggingImageComponentIconKey, img, at(asCard ? pad : _lead + 4.5, asCard ? upper : size.height * 0.5, s))];
        iconEnd = asCard ? pad : _lead + 30.0;
    } else if (symbol) {
        NSSize s = symbol.size;
        NSImage *img = bk_sidebar_drawn(s, scale, look, ^(NSRect r) {
            [symbol drawInRect:r];
            if (symbol.template) {
                [iconInk set];
                NSRectFillUsingOperation(r, NSCompositingOperationSourceIn);
            }
        });
        // In a row symbols share a column, and are centred in it
        CGFloat x = asCard ? pad : _lead + (25.0 - s.width) * 0.5;
        [parts addObject:bk_sidebar_part(NSDraggingImageComponentIconKey, img, at(x, asCard ? upper : size.height * 0.5, s))];
        iconEnd = asCard ? pad : _lead + 30.0;
    } else if (!asCard) {
        iconEnd = _lead + 6.0;
    }
    NSImage *(^text)(NSString *, NSFont *, NSColor *, CGFloat, BOOL) = ^NSImage *(NSString *str, NSFont *font, NSColor *color, CGFloat most, BOOL wraps) {
        NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
        para.lineBreakMode = wraps ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingTail;
        NSDictionary *attrs = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: para };
        NSSize s = [str sizeWithAttributes:attrs];
        // As wide as on the card, or it would break into other lines
        s = wraps ? NSMakeSize(most, bk_sidebar_card_name_size(str, font, most, NULL).height) : NSMakeSize(ceil(fmin(s.width, most)), ceil(s.height));
        return s.width < 1.0 ? nil : bk_sidebar_drawn(s, scale, look, ^(NSRect r) {
            if (wraps) bk_sidebar_draw_card_name(str, font, color, r);
            else [str drawWithRect:r options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine attributes:attrs context:nil];
        });
    };
    BOOL zero = asCard && (n.flags & BK_MSBL_IFLAG_COUNTS) != 0u;
    NSString *badge = n.badge.length > 0u ? n.badge : zero ? @"0" : @"";
    CGFloat countW = 0.0;
    if (badge.length > 0u) {
        NSFont *font = bk_sidebar_badge_font(asCard ? BKSidebarCardBadgeFont : BKSidebarBadgeFont);
        NSSize s = bk_sidebar_badge_size(badge, font);
        NSImage *img = bk_sidebar_drawn(s, scale, look, ^(NSRect r) {
            bk_sidebar_draw_badge(badge, font, asCard || filled ? ink : NSColor.secondaryLabelColor, filled, r);
        });
        countW = s.width + 6.0;
        if (img) [parts addObject:bk_sidebar_part(@"bk.count", img, at(size.width - (asCard ? 9.0 : pad) - s.width, asCard ? upper : size.height * 0.5, s))];
    }
    NSImage *name = text(n.label ?: @"", asCard ? [NSFont systemFontOfSize:BKSidebarCardFont weight:NSFontWeightSemibold] : [NSFont systemFontOfSize:13.0 weight:bold ? NSFontWeightSemibold : NSFontWeightRegular], ink,
                         asCard ? size.width - 20.0 : size.width - iconEnd - pad - countW, asCard);
    if (name) [parts addObject:bk_sidebar_part(NSDraggingImageComponentLabelKey, name, at(iconEnd, asCard ? BKSidebarCardNameEnd + name.size.height * 0.5 : size.height * 0.5, name.size))];
    return parts;
}

- (NSSize)previewSize:(BOOL)asCard {
    if (asCard && _grid.bounds.size.width > 40.0) return [_grid frameOfPlace:0u].size;
    CGFloat w = fmax(60.0, _outlineView.bounds.size.width - 2.0 * BKSidebarInset);
    return asCard ? NSMakeSize(floor((w - BKSidebarCardGap) * 0.5), BKSidebarCardHeight) : NSMakeSize(w, fmax(20.0, _outlineView.rowHeight - 2.0));
}

/// `mouse` and the result in coordinates that go up, as those of the screen do.
- (NSRect)previewFrame:(BOOL)asCard mouse:(NSPoint)mouse {
    NSSize s = [self previewSize:asCard];
    if (_grown) s = NSMakeSize(s.width * bk_drag_grow(), s.height * bk_drag_grow());
    return NSMakeRect(mouse.x - _grab.x * s.width, mouse.y - _grab.y * s.height, s.width, s.height);
}

- (void)giveSessionPreview {
    NSDraggingSession *session = _session;
    if (!session || !_dragged) return;
    BOOL asCard = _asCard;
    NSRect frame = [self previewFrame:asCard mouse:session.draggingLocation];
    NSArray<NSDraggingImageComponent *> *parts = [self previewParts:asCard size:[self previewSize:asCard]];
    CGFloat k = _grown ? bk_drag_grow() : 1.0;
    for (NSDraggingImageComponent *c in parts) c.frame = NSMakeRect(c.frame.origin.x * k, c.frame.origin.y * k, c.frame.size.width * k, c.frame.size.height * k);
    [session enumerateDraggingItemsWithOptions:0 forView:nil classes:@[NSPasteboardItem.class] searchOptions:@{}
                                    usingBlock:^(NSDraggingItem *item, NSInteger idx, BOOL *stop) {
        (void)idx;
        (void)stop;
        item.draggingFrame = frame;
        item.imageComponentsProvider = ^{ return parts; };
    }];
}

- (void)showPreviewAsCard:(BOOL)asCard {
    asCard = asCard && _cardsOn;
    CGFloat lead = asCard || _into || !_slotShown ? _lead : [self leadOf:_slotNode];
    if (_asCard == asCard && fabs(_lead - lead) < 0.5) return;
    if (_asCard != asCard) _shapeAt = CACurrentMediaTime();
    _asCard = asCard;
    _lead = lead;
    [self giveSessionPreview];
}

/// How far the symbol of a row is from the edge of its pill.
- (CGFloat)leadOf:(BKMacSidebarNode *)node {
    NSInteger row = node ? [_outlineView rowForItem:node] : -1;
    if (row < 0) return 15.0;
    NSRect cell = [_outlineView frameOfCellAtColumn:0 row:row];
    BOOL rtl = _outlineView.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft;
    return fmax(0.0, (rtl ? NSMaxX(_outlineView.bounds) - NSMaxX(cell) : NSMinX(cell)) - BKSidebarInset);
}

- (void)sessionBegan:(NSDraggingSession *)session {
    _session = session;
    _lead = [self leadOf:_slotShown && !_asCard ? _slotNode : nil];
    _shapeAt = 0.0;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_dragged && !self->_landing && !self->_stage && [self isSeen]) self->_stage = [[BKSidebarStage alloc] initAbove:self->_outlineView.window];
    });
    session.animatesToStartingPositionsOnCancelOrFail = YES;
    session.draggingFormation = NSDraggingFormationNone;
    [self giveSessionPreview];
}

static NSPasteboardItem *bk_sidebar_pasteboard_item(BKMacSidebarNode *node) {
    NSPasteboardItem *item = [NSPasteboardItem new];
    [item setString:[NSString stringWithFormat:@"%u", node.itemId] forType:BKSidebarItemType];
    return item;
}

/// Where `p` of the window lies in `r` of `view`, from 0 to 1, up.
static NSPoint bk_sidebar_grab(NSView *view, NSRect r, NSPoint p) {
    NSRect up = [view convertRect:r toView:nil];
    return NSMakePoint(fmin(1.0, fmax(0.0, (p.x - NSMinX(up)) / fmax(1.0, up.size.width))), fmin(1.0, fmax(0.0, (p.y - NSMinY(up)) / fmax(1.0, up.size.height))));
}

- (void)cardDragged:(BKMacSidebarCardView *)card from:(NSEvent *)down event:(NSEvent *)event {
    (void)event;
    BKMacSidebarNode *node = card.node;
    if (![self canDrag:node]) return;
    NSPoint grab = bk_sidebar_grab(card, card.bounds, down.locationInWindow);
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:bk_sidebar_pasteboard_item(node)];
    [self beginMoveOf:node grab:grab];
    NSArray *parts = [self previewParts:YES size:card.bounds.size];
    item.draggingFrame = card.bounds;
    item.imageComponentsProvider = ^{ return parts; };
    [self sessionBegan:[card beginDraggingSessionWithItems:@[item] event:down source:self]];
}

// NSDraggingSource, for the cards
- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)session;
    return context == NSDraggingContextWithinApplication ? NSDragOperationMove : NSDragOperationNone;
}
- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)p operation:(NSDragOperation)operation {
    (void)session; (void)p; (void)operation;
    [self endMove];
}

// NSOutlineView is the source for rows
- (id<NSPasteboardWriting>)outlineView:(NSOutlineView *)outlineView pasteboardWriterForItem:(id)item {
    (void)outlineView;
    [self landNow]; // the one before may still be on its way
    return [item isKindOfClass:BKMacSidebarNode.class] && [self canDrag:item] ? bk_sidebar_pasteboard_item(item) : nil;
}
- (void)outlineView:(NSOutlineView *)outlineView draggingSession:(NSDraggingSession *)session willBeginAtPoint:(NSPoint)p forItems:(NSArray *)items {
    BKMacSidebarNode *node = items.firstObject;
    if (![node isKindOfClass:BKMacSidebarNode.class]) return;
    NSInteger row = [outlineView rowForItem:node];
    NSPoint grab = row >= 0 ? bk_sidebar_grab(outlineView, NSInsetRect([outlineView rectOfRow:row], BKSidebarInset, 1.0), [outlineView.window convertPointFromScreen:p]) : NSMakePoint(0.5, 0.5);
    [self beginMoveOf:node grab:grab];
    [self sessionBegan:session];
}
- (void)outlineView:(NSOutlineView *)outlineView draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)p operation:(NSDragOperation)operation {
    (void)outlineView; (void)session; (void)p; (void)operation;
    [self endMove];
}

// --- What is dragged over the sidebar ---

- (BOOL)isOwnDrag:(id<NSDraggingInfo>)info {
    return _dragged && [info.draggingPasteboard availableTypeFromArray:@[BKSidebarItemType]] != nil;
}

- (BKMacSidebarCardView *)cardForFiles:(id<NSDraggingInfo>)info {
    if (!_pinsNode || !_grid.window) return nil;
    BKMacSidebarCardView *card = [_grid cardAtPoint:[_grid convertPoint:info.draggingLocation fromView:nil]];
    return card && card.node == [self nodeForDrag:info] ? card : nil;
}

/// YES when the drag is one of a row, or of files over a card. AppKit's outline view takes files over its own rows.
- (BOOL)takesDrag:(id<NSDraggingInfo>)info { return [self isOwnDrag:info] || [self cardForFiles:info] != nil; }

- (NSDragOperation)dragUpdated:(id<NSDraggingInfo>)info {
    if ([self isOwnDrag:info]) {
        [self scrollForDrag:info];
        return [self moveTo:info.draggingLocation] ? NSDragOperationMove : NSDragOperationNone;
    }
    BKMacSidebarCardView *card = [self cardForFiles:info];
    for (BKMacSidebarCardView *c in _grid.cards) c.dropTarget = c == card;
    return card ? NSDragOperationCopy : NSDragOperationNone;
}

- (void)dragLeft {
    for (BKMacSidebarCardView *c in _grid.cards) c.dropTarget = NO;
    [self leaveMove];
}

- (BOOL)dragDropped:(id<NSDraggingInfo>)info {
    if (![self isOwnDrag:info]) {
        BKMacSidebarCardView *card = [self cardForFiles:info];
        for (BKMacSidebarCardView *c in _grid.cards) c.dropTarget = NO;
        return card && [self takeFiles:info for:card.node];
    }
    info.animatesToDestination = NO;
    if (![self isSeen]) return [self dropMove];
    [self landFrom:[_outlineView.window convertPointToScreen:info.draggingLocation]];
    return YES;
}

// --- From the hand to its place, see sidebar_land.inc ---

/// Nothing grows or flies in a window that is transparent: a drop is simply done.
- (BOOL)isSeen { return _outlineView.window.alphaValue > 0.01; }

- (NSRect)onScreen:(NSRect)r { return [_outlineView.window convertRectToScreen:[_outlineView convertRect:r toView:nil]]; }

/// How fast the hand was at the end, in points a second. It stood still when nothing came for a while.
- (NSPoint)handSpeed {
    if (_trailCount < 2u) return NSZeroPoint;
    double *last = _trail[(_trailCount - 1u) % 12u], *first = last;
    if (CACurrentMediaTime() - last[0] > 0.06) return NSZeroPoint;
    for (NSUInteger back = 2u; back <= MIN(_trailCount, 12u); back++) {
        double *s = _trail[(_trailCount - back) % 12u];
        if (last[0] - s[0] > 0.08) break;
        first = s;
    }
    double dt = last[0] - first[0];
    return dt < 0.008 ? NSZeroPoint : NSMakePoint((last[1] - first[1]) / dt, (last[2] - first[2]) / dt);
}

/// The button was let go with the pointer at `mouse` of the screen, over the sidebar. The rows are already where they will
/// be. The move itself is made when the row has arrived.
- (void)landFrom:(NSPoint)mouse {
    BKMacSidebarNode *node = _dragged;
    if (!node || _landing) return;
    NSRect held = [self previewFrame:_asCard mouse:mouse];
    NSSize s = [self previewSize:_asCard];
    held = NSMakeRect(NSMidX(held) - s.width * 0.5, NSMidY(held) - s.height * 0.5, s.width, s.height);
    CGFloat lead = _lead;
    // Dropped on an open folder it goes to its end, on any other row into its symbol
    BKMacSidebarNode *into = _into;
    BOOL inside = into != nil;
    _suppressSelection = _suppressExpand = YES;
    if (bk_sidebar_is_folder(into) && into.children.count > 0u && [_outlineView isItemExpanded:into]) {
        NSUInteger end = into.children.count - (_slotShown && _slotNode.parent == into ? 1u : 0u);
        [self putSlot:YES in:into at:end caption:nil animated:YES];
        NSInteger row = [_outlineView rowForItem:_slotNode];
        [_outlineView rowViewAtRow:row makeIfNecessary:YES].alphaValue = 1.0;
        inside = !NSContainsRect(_outlineView.visibleRect, [_outlineView rectOfRow:row]);
    } else if (into) {
        [self putSlot:NO in:nil at:0u caption:nil animated:YES];
    }
    // Without a card their row closes now, so that the row flies to where its place will be
    if ((!_inGrid || into) && (!into || bk_sidebar_is_folder(into)) && (_cards.count == 0u || (_cards.count == 1u && _cards[0] == node))) [self closePins];
    _suppressSelection = _suppressExpand = NO;
    BOOL grid = _inGrid && !into;
    NSInteger row = !grid && !inside && _slotShown ? [_outlineView rowForItem:_slotNode] : -1;
    if (!grid && !inside && row < 0) {
        [self dropMove];
        return;
    }
    if (row >= 0) _lead = [self leadOf:_slotNode];
    NSRect to = grid ? [_outlineView convertRect:[_grid frameOfPlace:(NSUInteger)MAX(0, _grid.slotIndex)] fromView:_grid]
        : [_outlineView rectOfRow:inside ? [_outlineView rowForItem:into] : row];
    if (!grid) to = NSInsetRect(to, BKSidebarInset, 1.0);

    NSWindow *window = _outlineView.window;
    NSAppearance *look = _outlineView.effectiveAppearance;
    BOOL dark = bk_is_dark(look), rtl = _outlineView.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft;
    __block NSColor *fill = nil;
    [look performAsCurrentDrawingAppearance:^{ fill = [NSColor colorWithCGColor:bk_sidebar_held_fill(node.itemId == self->_liveSelectedId, dark).CGColor]; }];
    NSMutableArray *rowParts = [[self previewParts:NO size:[self previewSize:NO]] mutableCopy], *cardParts = [[self previewParts:YES size:[self previewSize:YES]] mutableCopy];
    [rowParts removeObjectAtIndex:0u]; // what they lie on is a layer
    [cardParts removeObjectAtIndex:0u];
    // AppKit takes a quarter of a second to make a row a card
    double shape = fmin(1.0, (CACurrentMediaTime() - _shapeAt) / 0.25);
    shape = bk_land_ramp(0.0, 1.0, _asCard ? shape : 1.0 - shape);
    _landing = [[BKSidebarLanding alloc] initOn:_stage ?: [[BKSidebarStage alloc] initAbove:window] fill:fill dark:dark rtl:rtl scale:window.backingScaleFactor
                                            row:rowParts size:[self previewSize:NO] card:cardParts size:[self previewSize:YES] held:held shape:shape
                                          shift:(rtl ? -1.0 : 1.0) * (lead - _lead) velocity:[self handSpeed]];
    _stage = nil; // it is the landing's now
    if (bk_reduce_motion_enabled()) {
        BKSidebarLanding *landing = _landed = _landing;
        _landing = nil;
        [self dropMove];
        if (!inside) [landing fadeAt:[self onScreen:to] asCard:grid];
        return;
    }
    double seconds;
    if (inside) {
        CGFloat x = [self leadOf:into] + 12.5;
        seconds = [_landing pullInto:[self onScreen:NSMakeRect(rtl ? NSMaxX(to) - x : NSMinX(to) + x, NSMidY(to), 0.0, 0.0)].origin];
    } else {
        seconds = [_landing pullTo:[self onScreen:to] asCard:grid];
    }
    // The app hears of it at once. Its answer waits until the row is there: `syncSidebar` takes none while one is dragged
    BkSidebarMove m = [self moveNow];
    if (m.kind != BK_MSBL_MOVE_NONE) {
        _told = YES;
        [self tell:m];
        [self pushEvent:BK_EV_WAKE a:0u b:0u c:0u];
    }
    BKSidebarLanding *landing = _landing;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self->_landing == landing) [self landNow];
    });
}

/// It is there: the real row takes the place of the slot, below its picture, and is pressed home.
- (void)landNow {
    BKSidebarLanding *landing = _landing;
    if (!landing) return;
    _landing = nil;
    _landed = landing;
    BKMacSidebarNode *node = _dragged, *into = _into;
    BOOL moved = _told; // else it is back where it was
    if (!node || !_outlineView.window) {
        [landing stop];
        [self endMove];
        return;
    }
    [self dropMove];
    [_outlineView layoutSubtreeIfNeeded];
    BKMacSidebarCardView *card = _cardsOn ? [_grid cardOf:node.itemId] : nil;
    NSInteger row = card ? -1 : [_outlineView rowForItem:node];
    if (into && (row < 0 || !bk_sidebar_is_folder(into))) row = [_outlineView rowForItem:into];
    NSView *there = card ?: row >= 0 ? [_outlineView rowViewAtRow:row makeIfNecessary:YES] : nil;
    if (!there) {
        [landing stop];
        return;
    }
    NSRect r = [_outlineView convertRect:there.bounds fromView:there];
    if (!card) r = NSInsetRect(r, BKSidebarInset, 1.0);
    __block NSColor *accent = nil;
    [_outlineView.effectiveAppearance performAsCurrentDrawingAppearance:^{ accent = [NSColor colorWithCGColor:NSColor.controlAccentColor.CGColor]; }];
    [landing settleWithRing:moved ? [self onScreen:r] : NSZeroRect radius:card ? BKSidebarCardRadius : BKSidebarRowRadius accent:accent];
    if (!moved) return;
    bk_land_press(there);
    [self giveWayTo:there at:r card:card != nil];
}

/// The rows and cards beside `there` give way for a moment, each a little less than the one before it.
- (void)giveWayTo:(NSView *)there at:(NSRect)r card:(BOOL)isCard {
    if (isCard) {
        for (BKMacSidebarCardView *c in _grid.cards) {
            if (c == there || c.hidden) continue;
            CGFloat dx = NSMinX(c.frame) - NSMinX(there.frame), dy = NSMinY(c.frame) - NSMinY(there.frame);
            if (fabs(dy) < 5.0) bk_land_give(c, dx > 0.0 ? BKLandGive : -BKLandGive, 0.0);
            else if (fabs(dx) < 5.0) bk_land_give(c, 0.0, (dy > 0.0 ? 1.8 : -1.8) * BKLandGive * pow(0.55, fabs(dy) / (BKSidebarCardHeight + BKSidebarCardGap)));
        }
    }
    CGFloat pitch = fmax(1.0, _outlineView.rowHeight + _outlineView.intercellSpacing.height);
    [_outlineView enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rv, NSInteger row) {
        (void)row;
        if (rv == there || [there isDescendantOf:rv]) return;
        BOOL below = NSMidY(rv.frame) > NSMidY(r);
        double steps = fmax(1.0, 0.5 + (below ? NSMinY(rv.frame) - NSMidY(r) : NSMidY(r) - NSMaxY(rv.frame)) / pitch);
        if (steps < 4.5) bk_land_give(rv, 0.0, (below ? 1.8 : -1.8) * BKLandGive * pow(0.55, steps));
    }];
}

/// Near the upper and lower edge the list scrolls on.
- (void)scrollForDrag:(id<NSDraggingInfo>)info {
    NSClipView *clip = _scrollView.contentView;
    NSRect seen = clip.documentVisibleRect;
    CGFloat y = [_outlineView convertPoint:info.draggingLocation fromView:nil].y, step = 0.0;
    CGFloat top = NSMinY(seen) + clip.contentInsets.top, bottom = NSMaxY(seen);
    if (y < top + 22.0) step = -9.0;
    else if (y > bottom - 22.0) step = 9.0;
    if (step == 0.0) return;
    NSRect to = clip.bounds;
    to.origin.y += step;
    to = [clip constrainBoundsRect:to];
    if (fabs(to.origin.y - clip.bounds.origin.y) < 0.5) return;
    [clip scrollToPoint:to.origin];
    [_scrollView reflectScrolledClipView:clip];
}
