
// ----------------------------------------------------------------------------
// Lazy Actionable iOS VoiceOver Accessibility Tree
// ----------------------------------------------------------------------------

- (void)updateA11yNodes:(const BkAxNode *)nodes count:(size_t)count strings:(const uint8_t *)strings len:(size_t)len {
    if (count > 0 && nodes) {
        _axNodes = (BkAxNode *)realloc(_axNodes, count * sizeof(BkAxNode));
        memcpy(_axNodes, nodes, count * sizeof(BkAxNode));
        _axNodeCount = count;
    } else {
        _axNodeCount = 0;
    }
    if (len > 0 && strings) {
        _axStrings = (uint8_t *)realloc(_axStrings, len);
        memcpy(_axStrings, strings, len);
        _axStringsLen = len;
    } else {
        _axStringsLen = 0;
    }
    _axDirty = YES;
    _axCache = nil;
    if (_focusById.count || _axById.count) {
        NSMutableSet *ids = [NSMutableSet set];
        for (size_t i = 0; i < _axNodeCount; ++i) [ids addObject:@(_axNodes[i].id)];
        bk_reconcile_dict(_focusById, ids, nil);
        bk_reconcile_dict(_axById, ids, nil);
    }
    if (_axFollowId != 0u) {
        // The page has moved to what VoiceOver is on. The element is a new one now, or the control itself
        uint32_t follow = _axFollowId;
        NSString *label = _axFollowLabel;
        CGFloat y = _axFollowY;
        _axFollowId = 0u;
        __weak BKIOSCanvasView *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            BKIOSCanvasView *s = weakSelf;
            id found = nil;
            CGFloat off = CGFLOAT_MAX;
            for (id item in s.accessibilityElements) {
                if ([item isKindOfClass:BKIOSA11yElement.class]) {
                    // A text's id is only its number on the page, which scrolling changes in a list: its words and place tell
                    BKIOSA11yElement *el = item;
                    CGFloat d = fabs(CGRectGetMidY(el.accessibilityFrameInContainerSpace) - y);
                    if (d < off && [(el.accessibilityLabel ?: @"") isEqualToString:label]) { found = el; off = d; }
                    continue;
                }
                uint32_t nid = [item conformsToProtocol:@protocol(BKIOSHostedControlProtocol)] ? ((id<BKIOSHostedControlProtocol>)item).bkControlId
                             : [item isKindOfClass:BKIOSHostedTextField.class] ? ((BKIOSHostedTextField *)item).bkFieldId
                             : [item isKindOfClass:BKIOSHostedTextView.class] ? ((BKIOSHostedTextView *)item).bkFieldId : 0u;
                if (nid == follow) { found = item; break; }
            }
            if (found) UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, found);
        });
    }
}

/// VoiceOver came to something on a page that is scrolled out of sight or lies under a bar or the keyboard: scrolls the
/// page until all of it is seen. A list has only the rows on the screen and a little beyond: with a high row half in
/// sight the next one wouldn't exist, and VoiceOver would stop there as if the list ended.
- (BOOL)scrollToA11yElement:(BKIOSA11yElement *)el {
    const CGFloat margin = 12.0; // from what covers the page
    CGRect r = el.accessibilityFrameInContainerSpace;
    BOOL onScreen = CGRectGetMinY(r) >= CGRectGetMinY(self.bounds) - 1.0 && CGRectGetMaxY(r) <= CGRectGetMaxY(self.bounds) + 1.0;
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        UIScrollView *sv = e.scrollView;
        if (!sv || e.occluded || sv.hidden || el.bkZ - e.zIndex >= 80) continue; // 80 and more: in a layer over the page
        CGRect c = [self convertRect:r toView:sv]; // in the points of its content
        if (!CGRectContainsRect(CGRectInset((CGRect){CGPointZero, sv.contentSize}, -1.0, -1.0), c)) continue;
        // Under bars that the app draws, what is on the screen stays where it is: it may be a title, which doesn't scroll
        if (onScreen && !el.bkStandsIn && !e.usesAutoInset) return NO;
        // A finger or its flick moves the page: that goes first
        if (sv.isTracking || sv.isDragging || sv.isDecelerating) return NO;
        CGRect seen = UIEdgeInsetsInsetRect(sv.bounds, sv.adjustedContentInset);
        if (CGRectGetHeight(c) + 2.0 * margin <= CGRectGetHeight(seen)) {
            if (CGRectGetMinY(c) >= CGRectGetMinY(seen) - 1.0 && CGRectGetMaxY(c) <= CGRectGetMaxY(seen) + 1.0) return YES;
        } else if (CGRectGetMidY(c) >= CGRectGetMinY(seen) && CGRectGetMidY(c) <= CGRectGetMaxY(seen)) return YES;
        // Something higher than the screen is there when it fills half of it
        else if (CGRectGetHeight(CGRectIntersection(c, seen)) >= CGRectGetHeight(seen) * 0.5) return YES;
        BOOL above = CGRectGetMidY(c) < CGRectGetMidY(seen) || CGRectGetHeight(c) > CGRectGetHeight(seen);
        CGFloat by = above ? CGRectGetMinY(c) - CGRectGetMinY(seen) - margin : CGRectGetMaxY(c) - CGRectGetMaxY(seen) + margin;
        UIEdgeInsets in = sv.adjustedContentInset;
        CGFloat top = -in.top, bottom = fmax(top, sv.contentSize.height + in.bottom - sv.bounds.size.height);
        CGFloat to = fmin(bottom, fmax(top, sv.contentOffset.y + by));
        if (fabs(to - sv.contentOffset.y) < 0.5) return YES;
        _axFollowId = el.bkNodeId;
        _axFollowLabel = [el.accessibilityLabel copy] ?: @"";
        _axFollowY = CGRectGetMidY(r) + sv.contentOffset.y - to;
        [sv setContentOffset:CGPointMake(sv.contentOffset.x, to) animated:NO];
        // Tiles scroll without a frame of the app, and the elements stay where they were until one is asked for
        if (_tileHitAxStale) {
            __weak BKIOSCanvasView *weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf settleTileHitAxIfNeeded]; });
        }
        return YES;
    }
    return NO;
}

- (uint32_t)axBuildCount {
    return _axBuilds;
}

- (void)invalidateAxForSwipeButtons {
    _axDirty = YES;
    _axCache = nil;
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
}

- (NSArray<UIButton *> *)collectRevealedSwipeButtons {
    if (_hostedScrolls.count == 0) return @[];
    NSMutableArray<UIButton *> *out = nil;
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (!e.swipeHost) continue;
        NSArray<UIButton *> *btns = [e.swipeHost revealedSwipeButtons];
        if (btns.count > 0) {
            if (!out) out = [NSMutableArray array];
            [out addObjectsFromArray:btns];
        }
    }
    return out ?: @[];
}

- (NSArray *)accessibilityElements {
    if (_tileHitAxStale && !g_in_frame_tick) {
        _tileHitAxStale = NO;
        BKIOSCanvasView *master = _isSubSurface ? _masterCanvas : self;
        if (master) [master runPreTransitionDrawPass];
    }
    NSArray<UIButton *> *swipeBtns = [self collectRevealedSwipeButtons];
    uint64_t btnHash = 14695981039346656037ULL;
    for (UIButton *btn in swipeBtns) {
        CGRect br = [self convertRect:btn.bounds fromView:btn];
        int32_t q[5] = {
            (int32_t)llround(br.origin.x), (int32_t)llround(br.origin.y),
            (int32_t)llround(br.size.width), (int32_t)llround(br.size.height),
            btn.enabled ? 1 : 0
        };
        btnHash = bk_hash_bytes_acc(btnHash, q, sizeof(q));
        NSString *lbl = btn.accessibilityLabel;
        if (lbl.length == 0) lbl = btn.currentTitle;
        if (lbl.length == 0) lbl = btn.titleLabel.text;
        if (lbl.length > 0) {
            NSData *u8 = [lbl dataUsingEncoding:NSUTF8StringEncoding];
            if (u8.length > 0) btnHash = bk_hash_bytes_acc(btnHash, u8.bytes, u8.length);
        }
    }
    if (!_axDirty && _axCache && btnHash == _lastSwipeBtnAxHash) return _axCache;
    _axDirty = NO;
    _lastSwipeBtnAxHash = btnHash;
    _axBuilds++;
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:_axNodeCount + swipeBtns.count];
    for (size_t i = 0; i < _axNodeCount; i++) {
        const BkAxNode *n = &_axNodes[i];
        // Native hosted UITextField / UITextView / UIControl: splice the real UIKit view directly at its reading-order slot!
        if ((n->flags & 8u) != 0u) {
            BKIOSHostedTextEntry *entry = _hostedTextFields[@(n->id)];
            BKIOSHostedControlEntry *ce = entry ? nil : _hostedControls[@(n->id)];
            UIView *view = entry ? entry.controlView : ce.controlView;
            BOOL seen = entry ? (!entry.occluded && !CGRectIsEmpty(entry.visibleRectInCanvas))
                              : (ce && !ce.occluded && !CGRectIsEmpty(ce.visibleRectInCanvas));
            BOOL row = (n->flags & BK_AX_FLAG_ROW) != 0u;
            if (seen && view) {
                if ([view conformsToProtocol:@protocol(BKIOSRowControl)]) {
                    ((id<BKIOSRowControl>)view).bkAxRow = row ? [self convertRect:CGRectMake(n->x, n->y, n->w, n->h) toView:view] : CGRectZero;
                }
                [arr addObject:view];
                if (entry.isSecret) [arr addObject:((BKIOSSecretTextView *)view).bkEye];
            } else if (row) {
                // Scrolled out of sight: this says what the control would, until VoiceOver comes to it and it scrolls in
                BKIOSA11yElement *el = [[BKIOSA11yElement alloc] initWithAccessibilityContainer:self];
                el.bkNodeId = n->id;
                el.bkZ = n->z_index;
                el.bkOrder = (NSUInteger)i;
                el.bkOwner = self;
                el.bkStandsIn = YES;
                el.accessibilityFrameInContainerSpace = CGRectMake(n->x, n->y, n->w, n->h);
                UISegmentedControl *seg = [view isKindOfClass:UISegmentedControl.class] ? (UISegmentedControl *)view : nil;
                el.accessibilityLabel = seg ? (seg.selectedSegmentIndex >= 0 ? [seg titleForSegmentAtIndex:(NSUInteger)seg.selectedSegmentIndex] : nil)
                                            : (view.accessibilityLabel ?: bk_slice_nsstring(_axStrings, _axStringsLen, n->label_off, n->label_len));
                el.accessibilityValue = view.accessibilityValue;
                el.accessibilityTraits = view.accessibilityTraits;
                // A field may have no name, as a text area under its section's title: its traits and its text say what it is
                if (entry || el.accessibilityLabel.length > 0) [arr addObject:el];
            }
            continue;
        }
        if (!_axById) _axById = [NSMutableDictionary dictionary];
        BKIOSA11yElement *el = _axById[@(n->id)];
        if (!el) _axById[@(n->id)] = el = [[BKIOSA11yElement alloc] initWithAccessibilityContainer:self];
        el.accessibilityLabel = nil;
        el.accessibilityValue = nil;
        el.accessibilityCustomActions = nil;
        el.bkNodeId = n->id;
        el.bkFlags = n->flags;
        el.bkZ = n->z_index;
        el.bkOrder = (NSUInteger)i;
        el.bkOwner = self;
        el.accessibilityFrameInContainerSpace = CGRectMake(n->x, n->y, n->w, n->h);
        if (n->label_len > 0 && (size_t)n->label_off + n->label_len <= _axStringsLen) {
            el.accessibilityLabel = [[NSString alloc] initWithBytes:_axStrings + n->label_off
                                                             length:n->label_len
                                                           encoding:NSUTF8StringEncoding];
        }
        if (n->val_len > 0 && (size_t)n->val_off + n->val_len <= _axStringsLen) {
            el.accessibilityValue = [[NSString alloc] initWithBytes:_axStrings + n->val_off
                                                             length:n->val_len
                                                           encoding:NSUTF8StringEncoding];
        }
        UIAccessibilityTraits traits = UIAccessibilityTraitNone;
        switch (n->role) {
            case 3: // AX_ROLE_SWITCH
                traits = UIAccessibilityTraitButton | UIAccessibilityTraitToggleButton;
                break;
            case 1: case 2: case 4: case 8: case 9: case 10: case 15:
                traits = UIAccessibilityTraitButton;
                break;
            case 5:
                traits = UIAccessibilityTraitAdjustable;
                break;
            case 11:
                traits = UIAccessibilityTraitUpdatesFrequently;
                break;
            case 13:
                traits = UIAccessibilityTraitStaticText;
                break;
            case BK_AX_ROLE_LINK: traits = UIAccessibilityTraitLink; break;
            case 16: // AX_ROLE_HEADING
                traits = UIAccessibilityTraitStaticText | UIAccessibilityTraitHeader;
                break;
            default:
                break;
        }
        if (n->flags & 1u) traits |= UIAccessibilityTraitNotEnabled;
        if ((n->flags & 2u) && n->role != 3u) traits |= UIAccessibilityTraitSelected;
        el.accessibilityTraits = traits;
        BKIOSSwipeRowModel *srm = _swipeRowsById[@(n->id)];
        BKIOSSwipeRowModel *rrm = _reorderRowsById[@(n->id)];
        if ((srm && (srm.leadingActions.count > 0 || srm.trailingActions.count > 0)) || (rrm && rrm.reorderable && rrm.totalRows > 1u)) {
            NSMutableArray<UIAccessibilityCustomAction *> *axActs = [NSMutableArray array];
            __weak BKIOSCanvasView *weakCanvas = self;
            if (srm) {
                for (BKIOSSwipeActionModel *am in srm.leadingActions) {
                    NSString *name = am.title.length > 0 ? am.title : (am.actionIdStr ?: @"Action");
                    uint32_t rid = srm.rowId;
                    uint32_t aid = am.actionId;
                    NSString *rStr = srm.rowIdStr;
                    NSString *aStr = am.actionIdStr;
                    [axActs addObject:[[UIAccessibilityCustomAction alloc] initWithName:name actionHandler:^BOOL(UIAccessibilityCustomAction *customAction) {
                        (void)customAction;
                        [weakCanvas emitSwipeActionForRowId:rid actionId:aid rowStr:rStr actionStr:aStr];
                        return YES;
                    }]];
                }
                for (BKIOSSwipeActionModel *am in srm.trailingActions) {
                    NSString *name = am.title.length > 0 ? am.title : (am.actionIdStr ?: @"Action");
                    uint32_t rid = srm.rowId;
                    uint32_t aid = am.actionId;
                    NSString *rStr = srm.rowIdStr;
                    NSString *aStr = am.actionIdStr;
                    [axActs addObject:[[UIAccessibilityCustomAction alloc] initWithName:name actionHandler:^BOOL(UIAccessibilityCustomAction *customAction) {
                        (void)customAction;
                        [weakCanvas emitSwipeActionForRowId:rid actionId:aid rowStr:rStr actionStr:aStr];
                        return YES;
                    }]];
                }
            }
            if (rrm && rrm.reorderable && rrm.totalRows > 1u) {
                uint32_t rIdx = rrm.rowIndex;
                uint32_t rTot = rrm.totalRows;
                if (rIdx > 0u) {
                    [axActs addObject:[[UIAccessibilityCustomAction alloc] initWithName:@"Move Up" actionHandler:^BOOL(UIAccessibilityCustomAction *customAction) {
                        (void)customAction;
                        [weakCanvas emitReorderOfRow:rrm toIdx:rIdx - 1u];
                        return YES;
                    }]];
                }
                if (rIdx + 1u < rTot) {
                    [axActs addObject:[[UIAccessibilityCustomAction alloc] initWithName:@"Move Down" actionHandler:^BOOL(UIAccessibilityCustomAction *customAction) {
                        (void)customAction;
                        [weakCanvas emitReorderOfRow:rrm toIdx:rIdx + 1u];
                        return YES;
                    }]];
                }
            }
            el.accessibilityCustomActions = axActs;
        }
        if ((n->flags & BK_AX_FLAG_HAS_MENU) && !(n->flags & BK_AX_FLAG_DISABLED)) {
            NSMutableArray *actions = [el.accessibilityCustomActions mutableCopy] ?: [NSMutableArray array];
            __weak typeof(self) weakCanvas = self;
            for (size_t j = 0; j < _ctxMenuRegionCount; j++) {
                BkContextMenuRegion region = _ctxMenuRegions[j];
                // Declarative context menu IDs append "::ctx" to the row ID.
                uint32_t contextID = n->id;
                for (const char *p = "::ctx"; *p; ++p) contextID = (contextID ^ (uint8_t)*p) * 16777619u;
                if ((region.region_id != n->id && region.region_id != contextID) || (region.flags & BK_CTXMENU_OCCLUDED)) continue;
                for (size_t k = region.item_off; k < _ctxMenuItemCount && k - region.item_off < region.item_count; k++) {
                    BkContextMenuItem item = _ctxMenuItems[k];
                    if (!item.item_id || (item.flags & (1|2|32|64))) continue;
                    NSString *label = [bk_slice_nsstring(_ctxMenuStrings, _ctxMenuStringsLen, item.title_off, item.title_len) componentsSeparatedByString:@"\t"].firstObject;
                    if (!label.length || [[actions valueForKey:@"name"] containsObject:label]) continue;
                    [actions addObject:[[UIAccessibilityCustomAction alloc] initWithName:label actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
                        (void)action;
                        BKIOSCanvasView *canvas = weakCanvas;
                        if (!canvas) return NO;
                        [canvas performContextMenuPrimaryAction:item.item_id regionId:region.region_id animator:nil];
                        return YES;
                    }]];
                }
            }
            el.accessibilityCustomActions = actions;
        }
        [arr addObject:el];
    }
    // Expose real UIKit revealed swipe action buttons (Edit, Delete, Water, etc.) in reading order
    // directly after the swiped row so VoiceOver, Voice Control, and XCTest find them by label & frame!
    if (swipeBtns.count > 0) {
        CGRect selfB = self.bounds;
        for (UIButton *btn in swipeBtns) {
            CGRect br = [self convertRect:btn.bounds fromView:btn];
            if (CGRectIsEmpty(br) || !CGRectIntersectsRect(selfB, br)) continue;
            NSString *lbl = btn.accessibilityLabel;
            if (lbl.length == 0) lbl = btn.currentTitle;
            if (lbl.length == 0) lbl = btn.titleLabel.text;
            if (lbl.length == 0) lbl = @"Action";
            BKIOSA11yElement *bel = [[BKIOSA11yElement alloc] initWithAccessibilityContainer:self];
            bel.bkOwner = self;
            bel.bkProxyButton = btn;
            bel.bkZ = 1000;
            bel.bkOrder = arr.count;
            bel.accessibilityLabel = lbl;
            bel.accessibilityFrameInContainerSpace = br;
            bel.accessibilityTraits = UIAccessibilityTraitButton | (btn.enabled ? 0 : UIAccessibilityTraitNotEnabled);

            // Insert immediately after the row occupying the same vertical band
            NSUInteger insertIdx = arr.count;
            CGFloat btnMidY = CGRectGetMidY(br);
            for (NSUInteger k = 0; k < arr.count; k++) {
                id item = arr[k];
                if ([item isKindOfClass:[BKIOSA11yElement class]]) {
                    BKIOSA11yElement *rowEl = (BKIOSA11yElement *)item;
                    if (rowEl.bkProxyButton != nil) continue;
                    CGRect rr = rowEl.accessibilityFrameInContainerSpace;
                    if (btnMidY >= CGRectGetMinY(rr) - 4.0 && btnMidY <= CGRectGetMaxY(rr) + 4.0 &&
                        rr.size.width > selfB.size.width * 0.45) {
                        insertIdx = k + 1;
                        while (insertIdx < arr.count &&
                               [arr[insertIdx] isKindOfClass:[BKIOSA11yElement class]] &&
                               ((BKIOSA11yElement *)arr[insertIdx]).bkProxyButton != nil) {
                            insertIdx++;
                        }
                        break;
                    }
                }
            }
            [arr insertObject:bel atIndex:insertIdx];
        }
    }
    // Keep natural emission/reading order (nav bar -> title -> content -> tab bar) for VoiceOver
    // swipe navigation; ALWAYS retain in _axCache so UIAccessibility elements are never deallocated
    // between AXServer IPC queries!
    _axCache = arr;
    return _axCache;
}

- (id)accessibilityHitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (!CGRectContainsPoint(self.bounds, point)) {
        return nil;
    }
    NSArray *els = self.accessibilityElements;
    id best = nil;
    int32_t bestZ = INT32_MIN;
    for (id item in els) {
        if ([item isKindOfClass:[BKIOSA11yElement class]]) {
            BKIOSA11yElement *el = (BKIOSA11yElement *)item;
            if (CGRectContainsPoint(el.accessibilityFrameInContainerSpace, point)) {
                if (!best || el.bkZ >= bestZ) {
                    bestZ = el.bkZ;
                    best = el;
                }
            }
        } else if ([item isKindOfClass:[BKIOSHostedTextField class]]) {
            BKIOSHostedTextField *hf = (BKIOSHostedTextField *)item;
            if (!hf.bkOccluded && CGRectContainsPoint(hf.bkVisibleRectInCanvas, point)) {
                BKIOSHostedTextWrapper *w = (BKIOSHostedTextWrapper *)hf.superview;
                CGPoint wpt = [self convertPoint:point toView:w];
                if (![w pointIsOccludedInWrapper:wpt] && (!best || hf.bkZ >= bestZ)) {
                    bestZ = hf.bkZ;
                    best = hf;
                }
            }
        } else if ([item isKindOfClass:[BKIOSHostedTextView class]]) {
            BKIOSHostedTextView *hv = (BKIOSHostedTextView *)item;
            if (!hv.bkOccluded && CGRectContainsPoint(hv.bkVisibleRectInCanvas, point)) {
                BKIOSHostedTextWrapper *w = (BKIOSHostedTextWrapper *)hv.superview;
                CGPoint wpt = [self convertPoint:point toView:w];
                if (![w pointIsOccludedInWrapper:wpt] && (!best || hv.bkZ >= bestZ)) {
                    bestZ = hv.bkZ;
                    best = hv;
                }
            }
        } else if ([item conformsToProtocol:@protocol(BKIOSHostedControlProtocol)]) {
            UIControl<BKIOSHostedControlProtocol> *hc = (UIControl<BKIOSHostedControlProtocol> *)item;
            CGRect axRow = [hc conformsToProtocol:@protocol(BKIOSRowControl)] ? ((id<BKIOSRowControl>)hc).bkAxRow : CGRectZero;
            if (!hc.bkOccluded && !CGRectContainsPoint(hc.bkVisibleRectInCanvas, point) && CGRectContainsPoint(axRow, [self convertPoint:point toView:hc])) {
                // The rest of its row
                if (!best || hc.bkZ >= bestZ) {
                    bestZ = hc.bkZ;
                    best = hc;
                }
            } else if (!hc.bkOccluded && CGRectContainsPoint(hc.bkVisibleRectInCanvas, point)) {
                BKIOSHostedTextWrapper *w = (BKIOSHostedTextWrapper *)hc.superview;
                CGPoint wpt = [self convertPoint:point toView:w];
                if (![w pointIsOccludedInWrapper:wpt] && (!best || hc.bkZ >= bestZ)) {
                    bestZ = hc.bkZ;
                    best = hc;
                }
            }
        }
    }
    if ([best isKindOfClass:[UIView class]]) {
        UIView *v = (UIView *)best;
        CGPoint lpt = [self convertPoint:point toView:v];
        return [v accessibilityHitTest:lpt withEvent:event] ?: v;
    }
    return best;
}

// ----------------------------------------------------------------------------
// Hosted Native UIKit Swipe Rows Sync, Tick & Action Delivery
// ----------------------------------------------------------------------------

- (BOOL)hasAnyHeldSwipeRow {
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.swipeHost && [e.swipeHost hasHeldRow]) return YES;
    }
    return NO;
}

- (void)tickHostedSwipeRows {
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.swipeHost) {
            (void)[e.swipeHost tick];
        }
    }
    if (!_isSubSurface && _subSurfaces.count > 0) {
        for (BKIOSCanvasView *sub in _subSurfaces.allValues) {
            if (sub.window) [sub tickHostedSwipeRows];
        }
    }
}

- (void)emitSwipeActionForRowId:(uint32_t)rowId
                       actionId:(uint32_t)actionId
                         rowStr:(NSString *)rowStr
                      actionStr:(NSString *)actionStr {
    if (rowId != 0u && actionId != 0u) {
        _pendingSwipeActions[@(rowId)] = @(actionId);
    }
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        NSString *combined = (rowStr.length > 0 && actionStr.length > 0)
            ? [NSString stringWithFormat:@"%@_%@", rowStr, actionStr]
            : (actionStr ?: @"");
        NSData *utf8 = [combined dataUsingEncoding:NSUTF8StringEncoding];
        BkEvent ev = {0};
        ev.kind = BK_EV_SWIPE_ACTION;
        ev.a = rowId;
        ev.b = actionId;
        if (utf8.length > 0) {
            ev.c = (uint32_t)(bk_hash_bytes_acc(2166136261ULL, utf8.bytes, utf8.length) & 0xFFFFFFFFULL);
            ev.text_off = bk_slot_push_text(slot, (const uint8_t *)utf8.bytes, (uint32_t)utf8.length, &ev.text_len);
        }
        ev.d = _bkSurfaceId;
        ev.timestamp_s = CACurrentMediaTime();
        bk_slot_push_event(slot, ev);
    }
    [self requestDisplayLinkWake:YES];
}

- (BKIOSHostedScrollEntry *)hostedScrollEntryIntersectingRect:(CGRect)rect {
    BKIOSHostedScrollEntry *best = nil;
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.occluded || e.scrollView.hidden || !e.scrollView.userInteractionEnabled) continue;
        if (!CGRectIntersectsRect(e.clipView.frame, rect)) continue;
        if (!best || e.zIndex >= best.zIndex) best = e;
    }
    return best;
}

- (void)syncNativeSwipeRows:(const BkNativeSwipeRow *)rows count:(size_t)rowCount
                    actions:(const BkNativeSwipeAction *)actions actionCount:(size_t)actionCount
                    strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    NSMutableDictionary<NSNumber *, NSMutableArray<BKIOSSwipeRowModel *> *> *byScroll = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, BKIOSSwipeRowModel *> *byRowId = [NSMutableDictionary dictionaryWithCapacity:rowCount];
    BOOL isLight = YES;
    uint64_t axHash = 14695981039346656037ULL ^ (uint64_t)rowCount;

    for (size_t i = 0; i < rowCount; i++) {
        const BkNativeSwipeRow *r = &rows[i];
        if (r->row_id == 0u || r->action_count == 0u || r->w <= 1.0f || r->h <= 1.0f) continue;
        if ((r->flags & BK_SWIPE_ROW_OCCLUDED) != 0u) continue;
        isLight = (r->flags & BK_SWIPE_ROW_LIGHT_MODE) != 0u;

        CGRect rectInCanvas = CGRectMake(r->x, r->y, r->w, r->h);
        // Only the visible part identifies the scroll view. The row model still needs the full frame.
        CGRect lookupRect = rectInCanvas;
        if (r->clip_w > 0.5f && r->clip_h > 0.5f) {
            CGRect clipR = CGRectMake(r->clip_x, r->clip_y, r->clip_w, r->clip_h);
            lookupRect = CGRectIntersection(rectInCanvas, clipR);
            if (CGRectIsNull(lookupRect) || lookupRect.size.height <= 0.5 || lookupRect.size.width <= 0.5) continue;
        }

        CGPoint center = CGPointMake(CGRectGetMidX(lookupRect), CGRectGetMidY(lookupRect));
        BKIOSHostedScrollEntry *scrollEntry = [self hostedScrollEntryAtCanvasPoint:center];
        // A partly visible row still belongs to its list when its center lies between two lists.
        if (!scrollEntry) scrollEntry = [self hostedScrollEntryIntersectingRect:lookupRect];
        if (!scrollEntry) {
            // Keep rows just below the edge ready to follow a deleted row up.
            CGRect nearRow = CGRectInset(rectInCanvas, 0.0, -(rectInCanvas.size.height + 120.0));
            scrollEntry = [self hostedScrollEntryIntersectingRect:nearRow];
        }
        if (!scrollEntry || !scrollEntry.scrollView) continue;

        size_t aEnd = (size_t)r->action_off + (size_t)r->action_count;
        if (aEnd > actionCount) aEnd = actionCount;
        // Rows of one list mostly share their actions, so make each set once and keep it.
        uint64_t setHash = 14695981039346656037ULL;
        for (size_t ai = r->action_off; ai < aEnd; ai++) {
            const BkNativeSwipeAction *a = &actions[ai];
            float rgba[4] = {a->r, a->g, a->b, a->a};
            uint32_t head[5] = {a->action_id, a->flags, a->id_str_len, a->title_len, a->symbol_len};
            setHash = bk_hash_bytes_acc(setHash, (const uint8_t *)head, sizeof head);
            setHash = bk_hash_bytes_acc(setHash, (const uint8_t *)rgba, sizeof rgba);
            if ((size_t)a->id_str_off + a->id_str_len <= stringsLen) setHash = bk_hash_bytes_acc(setHash, strings + a->id_str_off, a->id_str_len);
            if ((size_t)a->title_off + a->title_len <= stringsLen) setHash = bk_hash_bytes_acc(setHash, strings + a->title_off, a->title_len);
            if ((size_t)a->symbol_off + a->symbol_len <= stringsLen) setHash = bk_hash_bytes_acc(setHash, strings + a->symbol_off, a->symbol_len);
        }
        if (!_swipeActionSets || _swipeActionSets.count > 64) _swipeActionSets = [NSMutableDictionary dictionary];
        NSArray<NSArray<BKIOSSwipeActionModel *> *> *set = _swipeActionSets[@(setHash)];
        if (!set) {
            NSMutableArray<BKIOSSwipeActionModel *> *newLead = [NSMutableArray array];
            NSMutableArray<BKIOSSwipeActionModel *> *newTrail = [NSMutableArray array];
            for (size_t ai = r->action_off; ai < aEnd; ai++) {
                const BkNativeSwipeAction *a = &actions[ai];
                BKIOSSwipeActionModel *am = [[BKIOSSwipeActionModel alloc] init];
                am.actionId = a->action_id;
                am.actionIdStr = bk_slice_nsstring(strings, stringsLen, a->id_str_off, a->id_str_len);
                am.title = bk_slice_nsstring(strings, stringsLen, a->title_off, a->title_len);
                am.symbol = bk_slice_nsstring(strings, stringsLen, a->symbol_off, a->symbol_len);
                am.destructive = (a->flags & BK_SWIPE_ACT_DESTRUCTIVE) != 0u;
                am.leading = (a->flags & BK_SWIPE_ACT_LEADING) != 0u;
                am.hasColor = (a->flags & BK_SWIPE_ACT_HAS_COLOR) != 0u;
                if (am.hasColor) {
                    am.color = [UIColor colorWithRed:a->r green:a->g blue:a->b alpha:a->a];
                }
                if (am.leading) [newLead addObject:am];
                else [newTrail addObject:am];
            }
            set = @[[newLead copy], [newTrail copy]];
            _swipeActionSets[@(setHash)] = set;
        }
        NSArray<BKIOSSwipeActionModel *> *lead = set[0];
        NSArray<BKIOSSwipeActionModel *> *trail = set[1];
        axHash = (axHash ^ (uint64_t)r->row_id ^ setHash) * 1099511628211ULL;
        if (lead.count == 0 && trail.count == 0) continue;

        BKIOSSwipeRowModel *rm = [[BKIOSSwipeRowModel alloc] init];
        rm.rowId = r->row_id;
        rm.rowIdStr = bk_slice_nsstring(strings, stringsLen, r->id_str_off, r->id_str_len);
        rm.rectInCanvas = rectInCanvas;
        rm.rectInScroll = [self convertRect:rectInCanvas toHostedScroll:scrollEntry.scrollView];
        rm.fullLeading = (r->flags & BK_SWIPE_ROW_FULL_LEADING) != 0u;
        rm.fullTrailing = (r->flags & BK_SWIPE_ROW_FULL_TRAILING) != 0u;
        rm.isLightMode = isLight;
        rm.leadingActions = lead;
        rm.trailingActions = trail;

        byRowId[@(r->row_id)] = rm;
        NSNumber *sk = @(scrollEntry.scrollId);
        NSMutableArray<BKIOSSwipeRowModel *> *list = byScroll[sk];
        if (!list) {
            list = [NSMutableArray array];
            byScroll[sk] = list;
        }
        [list addObject:rm];
    }

    _swipeRowsById = byRowId;
    _swipeRowsByScroll = byScroll;
    _lastSwipeIsLight = isLight;
    if (axHash != _lastSwipeAxHash) {
        _lastSwipeAxHash = axHash;
        _axDirty = YES;
        _axCache = nil;
    }
    [self rebuildSwipeAndReorderHosts];
}

- (void)emitReorderOfRow:(BKIOSSwipeRowModel *)row toIdx:(uint32_t)toIdx {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !row) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_ROW_REORDERED;
    ev.a = row.colIdHash;
    ev.b = row.rowIndex;
    ev.c = toIdx;
    ev.d = _bkSurfaceId;
    ev.text_off = row.sectionHash;
    ev.text_len = row.rowId;
    ev.mods = 1u;
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}

- (void)syncNativeReorderRows:(const BkNativeReorderRow *)rows count:(size_t)rowCount {
    NSMutableDictionary<NSNumber *, NSMutableArray<BKIOSSwipeRowModel *> *> *byScroll = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, BKIOSSwipeRowModel *> *byRowId = [NSMutableDictionary dictionaryWithCapacity:rowCount];
    BOOL isLight = _lastSwipeIsLight;

    for (size_t i = 0; i < rowCount; i++) {
        const BkNativeReorderRow *r = &rows[i];
        if (r->row_id == 0u || r->w <= 1.0f || r->h <= 1.0f) continue;
        if ((r->flags & BK_REORDER_ROW_OCCLUDED) != 0u) continue;
        isLight = (r->flags & BK_REORDER_ROW_LIGHT_MODE) != 0u;
        CGRect rectInCanvas = CGRectMake(r->x, r->y, r->w, r->h);
        if (r->clip_w > 0.5f && r->clip_h > 0.5f) {
            CGRect inter = CGRectIntersection(rectInCanvas, CGRectMake(r->clip_x, r->clip_y, r->clip_w, r->clip_h));
            if (CGRectIsNull(inter) || inter.size.height <= 0.5 || inter.size.width <= 0.5) continue;
        }
        CGPoint center = CGPointMake(CGRectGetMidX(rectInCanvas), CGRectGetMidY(rectInCanvas));
        BKIOSHostedScrollEntry *scrollEntry = [self hostedScrollEntryAtCanvasPoint:center];
        if (!scrollEntry) {
            for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
                if (e.occluded || e.scrollView.hidden || !e.scrollView.userInteractionEnabled) continue;
                if (CGRectIntersectsRect(e.clipView.frame, rectInCanvas)) {
                    if (!scrollEntry || e.zIndex >= scrollEntry.zIndex) scrollEntry = e;
                }
            }
        }
        if (!scrollEntry || !scrollEntry.scrollView) continue;

        BKIOSSwipeRowModel *rm = [[BKIOSSwipeRowModel alloc] init];
        rm.rowId = r->row_id;
        rm.rowIdStr = [NSString stringWithFormat:@"%u", r->row_id];
        rm.rectInCanvas = rectInCanvas;
        rm.rectInScroll = [self convertRect:rectInCanvas toView:scrollEntry.scrollView];
        rm.isLightMode = isLight;
        rm.reorderable = YES;
        rm.editModeGrabber = (r->flags & BK_REORDER_ROW_EDIT_MODE) != 0u;
        rm.variedHeights = (r->flags & BK_REORDER_ROW_VARIED) != 0u;
        rm.colIdHash = r->col_id_hash;
        rm.sectionHash = r->section_hash;
        rm.rowIndex = r->row_index;
        rm.totalRows = r->total_rows;
        rm.leadingActions = @[];
        rm.trailingActions = @[];

        byRowId[@(r->row_id)] = rm;
        NSNumber *sk = @(scrollEntry.scrollId);
        NSMutableArray<BKIOSSwipeRowModel *> *list = byScroll[sk];
        if (!list) {
            list = [NSMutableArray array];
            byScroll[sk] = list;
        }
        [list addObject:rm];
    }

    BOOL changed = (byRowId.count != _reorderRowsById.count);
    _reorderRowsById = byRowId;
    _reorderRowsByScroll = byScroll;
    _lastSwipeIsLight = isLight;
    if (changed || byRowId.count > 0) {
        _axDirty = YES;
        _axCache = nil;
    }
    [self rebuildSwipeAndReorderHosts];
}

- (BKIOSSwipeRowModel *)drawnReorderRow:(uint32_t)index likeRow:(BKIOSSwipeRowModel *)row {
    for (NSNumber *sk in _reorderRowsByScroll) {
        for (BKIOSSwipeRowModel *rm in _reorderRowsByScroll[sk]) {
            if (rm.rowIndex == index && rm.colIdHash == row.colIdHash && rm.sectionHash == row.sectionHash) return rm;
        }
    }
    return nil;
}

- (void)rebuildSwipeAndReorderHosts {
    for (NSNumber *sk in _hostedScrolls) {
        BKIOSHostedScrollEntry *e = _hostedScrolls[sk];
        NSArray<BKIOSSwipeRowModel *> *swList = _swipeRowsByScroll[sk];
        NSArray<BKIOSSwipeRowModel *> *reList = _reorderRowsByScroll[sk];
        NSArray<BKIOSSwipeRowModel *> *merged = nil;
        if (swList.count > 0 && reList.count == 0) {
            merged = swList;
        } else if (reList.count > 0 && swList.count == 0) {
            merged = reList;
        } else if (swList.count > 0 && reList.count > 0) {
            NSMutableDictionary<NSNumber *, BKIOSSwipeRowModel *> *reMap = [NSMutableDictionary dictionaryWithCapacity:reList.count];
            for (BKIOSSwipeRowModel *rr in reList) reMap[@(rr.rowId)] = rr;
            NSMutableArray<BKIOSSwipeRowModel *> *out = [NSMutableArray arrayWithCapacity:swList.count + reList.count];
            for (BKIOSSwipeRowModel *sr in swList) {
                BKIOSSwipeRowModel *rr = reMap[@(sr.rowId)];
                if (rr) {
                    sr.reorderable = YES;
                    sr.editModeGrabber = rr.editModeGrabber;
                    sr.variedHeights = rr.variedHeights;
                    sr.colIdHash = rr.colIdHash;
                    sr.sectionHash = rr.sectionHash;
                    sr.rowIndex = rr.rowIndex;
                    sr.totalRows = rr.totalRows;
                    [reMap removeObjectForKey:@(sr.rowId)];
                }
                [out addObject:sr];
            }
            for (BKIOSSwipeRowModel *rr in reList) {
                if (reMap[@(rr.rowId)]) [out addObject:rr];
            }
            merged = out;
        }
        if (merged.count > 0) {
            if (!e.swipeHost) {
                e.swipeHost = [[BKIOSSwipeRowHost alloc] initWithCanvas:self scrollView:e.scrollView];
            }
            [e.swipeHost syncRows:merged isLight:_lastSwipeIsLight requestedContentH:e.latestRequestedContentH];
            if (bk_drag(self).regions.length) e.swipeHost.collectionView.dragInteractionEnabled = YES;
        } else if (e.swipeHost) {
            [e.swipeHost syncRows:@[] isLight:_lastSwipeIsLight requestedContentH:e.latestRequestedContentH];
        }
    }
}

// ----------------------------------------------------------------------------
// UIFocusItemContainer for Metal-drawn rows / tiles (merged with [super focusItemsInRect:])
// ----------------------------------------------------------------------------

- (void)bkFocusDidMoveToNodeId:(uint32_t)nodeId surfaceId:(uint32_t)sid focused:(BOOL)focused {
    if (focused) {
        _focusedNodeId = nodeId;
        _focusedSurfaceId = sid ? sid : _bkSurfaceId;
        _axDirty = YES;
        _axCache = nil;
    } else if (_focusedNodeId == nodeId) {
        _focusedNodeId = 0u;
        _focusedSurfaceId = 0u;
    }
    [self requestDisplayLinkWake:YES];
}

- (NSArray<UIAccessibilityCustomRotor *> *)accessibilityCustomRotors {
    if (_bkRotors) return _bkRotors;
    NSMutableArray *rotors = [NSMutableArray array];
    __weak typeof(self) weakCanvas = self;
    for (NSString *name in @[@"Headings", @"Links", @"Errors"]) {
        [rotors addObject:[[UIAccessibilityCustomRotor alloc] initWithName:name itemSearchBlock:^UIAccessibilityCustomRotorItemResult *(UIAccessibilityCustomRotorSearchPredicate *query) {
            NSArray *nodes = weakCanvas.accessibilityElements;
            NSInteger step = query.searchDirection == UIAccessibilityCustomRotorDirectionNext ? 1 : -1;
            NSInteger i = [nodes indexOfObjectIdenticalTo:query.currentItem.targetElement];
            if (i == NSNotFound) i = step > 0 ? -1 : (NSInteger)nodes.count;
            for (i += step; i >= 0 && i < (NSInteger)nodes.count; i += step) {
                BKIOSA11yElement *el = nodes[i];
                if (![el isKindOfClass:BKIOSA11yElement.class] || el.bkStandsIn) continue;
                BOOL hit = [name isEqual:@"Errors"] ? (el.bkFlags & BK_AX_FLAG_ERROR) != 0 :
                    (el.accessibilityTraits & ([name isEqual:@"Links"] ? UIAccessibilityTraitLink : UIAccessibilityTraitHeader)) != 0;
                if (hit) return [[UIAccessibilityCustomRotorItemResult alloc] initWithTargetElement:el targetRange:nil];
            }
            return nil;
        }]];
    }
    return _bkRotors = [rotors copy];
}

- (NSArray<id<UIFocusItem>> *)focusItemsInRect:(CGRect)rect {
    // Must merge UIKit's own focus items (hosted controls/text fields/buttons) with Metal rows.
    NSMutableArray<id<UIFocusItem>> *items = [NSMutableArray array];
    NSArray<id<UIFocusItem>> *superItems = [super focusItemsInRect:rect];
    if (superItems.count > 0) [items addObjectsFromArray:superItems];
    if (_axNodeCount == 0 || _axNodes == NULL) return items;
    if (_tileHitAxStale && !g_in_frame_tick) {
        _tileHitAxStale = NO;
        BKIOSCanvasView *master = _isSubSurface ? _masterCanvas : self;
        if (master) [master runPreTransitionDrawPass];
    }
    NSMutableArray<BKIOSFocusItem *> *metal = [NSMutableArray array];
    for (size_t i = 0; i < _axNodeCount; i++) {
        const BkAxNode *n = &_axNodes[i];
        if ((n->flags & 1u) != 0u) continue; // disabled
        if ((n->flags & 8u) != 0u) continue; // native hosted handled by super
        if (n->role != BK_AX_ROLE_LINK && !bk_pointer_role_is_interactive(n->role)) continue;
        if (n->w <= 0.5f || n->h <= 0.5f) continue;
        CGRect nr = CGRectMake(n->x, n->y, n->w, n->h);
        if (!CGRectIntersectsRect(nr, rect)) continue;
        if (!CGRectIntersectsRect(nr, CGRectInset(self.bounds, 0, -self.bounds.size.height))) continue;
        if (!_focusById) _focusById = [NSMutableDictionary dictionary];
        BKIOSFocusItem *it = _focusById[@(n->id)];
        if (!it) _focusById[@(n->id)] = it = [BKIOSFocusItem new];
        it.nodeId = n->id;
        it.surfaceId = _bkSurfaceId;
        it.itemFrame = nr;
        it.focusable = YES;
        it.owner = self;
        it.containerView = self;
        [metal addObject:it];
    }
    [metal sortUsingComparator:^NSComparisonResult(BKIOSFocusItem *a, BKIOSFocusItem *b) {
        if (a.itemFrame.origin.y < b.itemFrame.origin.y - 0.5) return NSOrderedAscending;
        if (a.itemFrame.origin.y > b.itemFrame.origin.y + 0.5) return NSOrderedDescending;
        if (a.itemFrame.origin.x < b.itemFrame.origin.x - 0.5) return NSOrderedAscending;
        if (a.itemFrame.origin.x > b.itemFrame.origin.x + 0.5) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    [items addObjectsFromArray:metal];
    return items;
}

- (uint32_t)pollNativeSwipeAction:(uint32_t)rowId {
    if (rowId == 0u) return 0u;
    NSNumber *key = @(rowId);
    NSNumber *act = _pendingSwipeActions[key];
    if (!act) return 0u;
    [_pendingSwipeActions removeObjectForKey:key];
    return act.unsignedIntValue;
}

- (BOOL)isNativeSwipeRowHeld:(uint32_t)rowId {
    for (BKIOSHostedScrollEntry *e in _hostedScrolls.allValues) {
        if (e.swipeHost && [e.swipeHost isRowHeld:rowId]) return YES;
    }
    return NO;
}

@end
