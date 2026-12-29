// Strictly Lazy VoiceOver NSAccessibility Projection
- (void)updateA11yNodes:(const BkAxNode *)nodes count:(size_t)count strings:(const uint8_t *)strings len:(size_t)len {
    free(_axNodes); _axNodes = NULL; _axCount = 0;
    free(_axStrings); _axStrings = NULL; _axStringsLen = 0;
    if (count > 0 && nodes) {
        _axNodes = (BkAxNode *)malloc(count * sizeof(BkAxNode));
        if (_axNodes) {
            memcpy(_axNodes, nodes, count * sizeof(BkAxNode));
            _axCount = count;
        }
    }
    if (len > 0 && strings) {
        _axStrings = (uint8_t *)malloc(len);
        if (_axStrings) {
            memcpy(_axStrings, strings, len);
            _axStringsLen = len;
        }
    }
    _axDirty = YES;
    _axCache = nil;

    uint32_t focusedId = 0;
    for (size_t i = 0; i < _axCount; i++) {
        if ((_axNodes[i].flags & 4u) != 0u) {
            focusedId = _axNodes[i].id;
            break;
        }
    }
    if (focusedId != _lastFocusedAxId) {
        _lastFocusedAxId = focusedId;
        NSAccessibilityPostNotification(self, NSAccessibilityFocusedUIElementChangedNotification);
        if (self.window) {
            NSAccessibilityPostNotification(self.window, NSAccessibilityFocusedUIElementChangedNotification);
        }
    }
}

- (uint32_t)axBuildCount { return _axBuildCount; }

/// Notes for the whole window, its sheet and popovers too: their elements look here.
- (void)noteAx:(const BkContextMenuItem *)items count:(size_t)count strings:(const uint8_t *)strings len:(size_t)len {
    NSMutableData *notes = [NSMutableData data];
    BkAxNote row = {0};
    for (size_t i = 0; i <= count; i++) {
        uint32_t kind = i < count ? items[i].flags & 0xFFFF0000u : BK_AX_NOTE_ROW;
        if (kind == 0u) { row.count++; continue; }
        if (row.count > 0u) [notes appendBytes:&row length:sizeof(row)];
        row = (BkAxNote){0};
        if (i == count) break;
        if (kind == BK_AX_NOTE_ROW) { row = (BkAxNote){.id = items[i].item_id, .first = (uint32_t)i + 1u}; continue; }
        // A file's name is the item's own title
        BkAxNote note = {.id = items[i].item_id, .first = (uint32_t)i, .count = 0u, .kinds = kind};
        [notes appendBytes:&note length:sizeof(note)];
    }
    _axNotes = notes;
    _axNoteItems = [NSData dataWithBytes:items length:count * sizeof(BkContextMenuItem)];
    _axNoteStrings = strings && len ? [NSData dataWithBytes:strings length:len] : [NSData data];
    NSMutableArray<BKCanvasView *> *canvases = [NSMutableArray arrayWithObject:self];
    if (_sheet.subCanvas) [canvases addObject:_sheet.subCanvas];
    for (BKMacPopoverEntry *p in _popovers.allValues) if (p.subCanvas) [canvases addObject:p.subCanvas];
    for (BKCanvasView *c in canvases) {
        c->_axDirty = YES;
        c->_axCache = nil;
    }
    [self quickLookSelectionChanged];
}

- (const BkAxNote *)axNoteFor:(uint32_t)nodeId {
    const BkAxNote *notes = _axNotes.bytes, *found = NULL;
    for (size_t i = 0; i < _axNotes.length / sizeof(BkAxNote); i++) {
        if (notes[i].id != nodeId || (notes[i].kinds & BK_AX_NOTE_FILE) != 0u) continue;
        if (!found || notes[i].kinds != 0u) found = &notes[i];
    }
    return found;
}

/// The rotors that find something on the page now. VoiceOver would say "No items" for the others.
- (NSArray<NSAccessibilityCustomRotor *> *)axRotors {
    if (!_axRotors) {
        _axRotors = @[
            [[NSAccessibilityCustomRotor alloc] initWithRotorType:NSAccessibilityCustomRotorTypeHeading itemSearchDelegate:(id)self],
            [[NSAccessibilityCustomRotor alloc] initWithRotorType:NSAccessibilityCustomRotorTypeLink itemSearchDelegate:(id)self],
            [[NSAccessibilityCustomRotor alloc] initWithLabel:@"Errors" itemSearchDelegate:(id)self],
        ];
    }
    NSArray *children = [self accessibilityChildren];
    NSMutableArray<NSAccessibilityCustomRotor *> *found = [NSMutableArray arrayWithCapacity:_axRotors.count];
    for (NSAccessibilityCustomRotor *r in _axRotors) {
        for (id child in children) if ([self rotor:r finds:child]) { [found addObject:r]; break; }
    }
    return found;
}

- (NSArray<NSAccessibilityCustomRotor *> *)accessibilityCustomRotors { return [self axRotors]; }

- (BOOL)rotor:(NSAccessibilityCustomRotor *)rotor finds:(id)child {
    if (![child isKindOfClass:[BKAxElement class]]) return NO;
    BKAxElement *el = child;
    if (rotor.type == NSAccessibilityCustomRotorTypeHeading) return el.bkRole == 16u;
    if (rotor.type == NSAccessibilityCustomRotorTypeLink) return el.bkRole == 17u || (el.bkKinds & BK_AX_NOTE_LINK) != 0u;
    return (el.bkKinds & BK_AX_NOTE_ERROR) != 0u;
}

- (NSAccessibilityCustomRotorItemResult *)rotor:(NSAccessibilityCustomRotor *)rotor
                      resultForSearchParameters:(NSAccessibilityCustomRotorSearchParameters *)params {
    NSArray *children = [self accessibilityChildren];
    BOOL back = params.searchDirection == NSAccessibilityCustomRotorSearchDirectionPrevious;
    id from = params.currentItem.targetElement;
    NSUInteger at = from ? [children indexOfObjectIdenticalTo:from] : NSNotFound;
    NSInteger n = (NSInteger)children.count, step = back ? -1 : 1;
    for (NSInteger i = at != NSNotFound ? (NSInteger)at + step : back ? n - 1 : 0; i >= 0 && i < n; i += step) {
        BKAxElement *el = children[(NSUInteger)i];
        if (![self rotor:rotor finds:el]) continue;
        if (params.filterString.length > 0 && ![el.bkLabel localizedCaseInsensitiveContainsString:params.filterString]) continue;
        return [[NSAccessibilityCustomRotorItemResult alloc] initWithTargetElement:(id)el];
    }
    return nil;
}

- (id)accessibilityFocusedUIElement {
    if (self.window) {
        NSResponder *fr = self.window.firstResponder;
        if ([fr isKindOfClass:[NSTextView class]]) {
            id del = [(NSTextView *)fr delegate];
            if ([del isKindOfClass:[NSTextField class]] && [(NSView *)del isDescendantOf:self.textHost]) {
                return del;
            }
        }
        if ([fr isKindOfClass:[NSView class]] && ([(NSView *)fr isDescendantOf:self.controlHost] || [(NSView *)fr isDescendantOf:self.textHost])) {
            return fr;
        }
    }
    NSArray *els = [self accessibilityChildren];
    for (id item in els) {
        if ([item isKindOfClass:[BKAxElement class]] && (((BKAxElement *)item).bkFlags & 4u) != 0u) {
            return item;
        }
    }
    return [super accessibilityFocusedUIElement];
}

- (id)accessibilityHitTest:(NSPoint)point {
    if (!self.window) return [super accessibilityHitTest:point];
    NSPoint winPt = [self.window convertPointFromScreen:point];
    NSPoint localPt = [self convertPoint:winPt fromView:nil];
    if (!NSPointInRect(localPt, self.bounds)) return nil;

    if (self.noticeView && NSPointInRect(localPt, self.noticeView.frame)) {
        return [self.noticeView accessibilityHitTest:point];
    }
    NSView *over = [self viewOverPage];
    if (over && NSPointInRect(localPt, over.frame)) {
        id hit = [over accessibilityHitTest:point];
        if (hit) return NSAccessibilityUnignoredDescendant(hit) ?: hit;
    }

    // Check hosted native AppKit text fields & controls first (they sit above Metal)
    for (BKMacHostedTextEntry *te in _hostedTexts.allValues) {
        if (!te.clipView.hidden && NSPointInRect(localPt, te.clipView.frame)) {
            id hit = [te.view accessibilityHitTest:point];
            if (hit) return NSAccessibilityUnignoredDescendant(hit) ?: hit;
        }
    }
    for (BKMacHostedControlEntry *ce in _hostedControls.allValues) {
        NSView *cv = ce.view;
        if (cv && !ce.clipView.hidden && NSPointInRect(localPt, ce.clipView.frame)) {
            id hit = [cv accessibilityHitTest:point];
            if (hit) return NSAccessibilityUnignoredDescendant(hit) ?: hit;
        }
    }

    NSArray *kids = [self accessibilityChildren];
    BKAxElement *best = nil;
    int32_t bestZ = INT32_MIN;
    for (id item in kids) {
        if (![item isKindOfClass:[BKAxElement class]]) continue;
        BKAxElement *el = (BKAxElement *)item;
        if (CGRectContainsPoint(el.rectPt, localPt)) {
            // Exact match with BloodKit ctx_hit_test: highest z wins, later-drawn wins ties
            if (!best || el.bkZ >= bestZ) {
                best = el;
                bestZ = el.bkZ;
            }
        }
    }
    return best ? best : self;
}

- (NSArray *)accessibilityChildren {
    [self settleTileHitAxIfNeeded];
    if (_axDirty || !_axCache) {
        _axDirty = NO;
        _axBuildCount++;
        NSMutableArray<BKAxElement *> *arr = [NSMutableArray arrayWithCapacity:_axCount];
        NSMutableDictionary<NSNumber *, BKAxElement *> *byId = [NSMutableDictionary dictionaryWithCapacity:_axCount];
        BKCanvasView *noted = _masterCanvas ?: self;
        for (size_t i = 0; i < _axCount; i++) {
            const BkAxNode *n = &_axNodes[i];
            uint64_t key = n->id;
            while (byId[@(key)]) key += 1ull << 32; // texts may share an id
            BKAxElement *el = _axById[@(key)] ?: [[BKAxElement alloc] init];
            byId[@(key)] = el;
            el.canvas = self;
            el.accessibilityParent = self;
            el.rectPt = CGRectMake(n->x, n->y, n->w, n->h);
            el.bkId = n->id;
            el.bkRole = n->role;
            el.bkFlags = n->flags;
            el.bkZ = n->z_index;
            if (n->label_len > 0 && (size_t)n->label_off + n->label_len <= _axStringsLen) {
                el.bkLabel = [[NSString alloc] initWithBytes:_axStrings + n->label_off length:n->label_len encoding:NSUTF8StringEncoding];
            } else {
                el.bkLabel = @"";
            }
            if (n->val_len > 0 && (size_t)n->val_off + n->val_len <= _axStringsLen) {
                el.bkValue = [[NSString alloc] initWithBytes:_axStrings + n->val_off length:n->val_len encoding:NSUTF8StringEncoding];
            } else {
                el.bkValue = @"";
            }
            NSMutableArray<NSAccessibilityCustomAction *> *acts = [NSMutableArray array];
            const BkAxNote *note = [noted axNoteFor:n->id];
            el.bkKinds = note ? note->kinds : 0u;
            const BkContextMenuItem *items = noted->_axNoteItems.bytes;
            for (uint32_t k = 0; note && k < note->count; k++) {
                const BkContextMenuItem *it = &items[note->first + k];
                NSString *title = bk_utf8_slice(noted->_axNoteStrings.bytes, noted->_axNoteStrings.length, it->title_off, it->title_len);
                if (title.length == 0 || (it->flags & 2u) != 0u) continue;
                uint32_t action = it->item_id;
                __weak typeof(self) weakSelf = self;
                [acts addObject:[[NSAccessibilityCustomAction alloc] initWithName:title handler:^BOOL{
                    BKCanvasView *cv = weakSelf;
                    BkWindowSlot *sl = cv ? bk_slot_get(cv.bkHandle) : NULL;
                    if (!sl) return NO;
                    bk_slot_push_event(sl, (BkEvent){.kind = BK_EV_MENU_ACTION, .a = action, .d = (uint32_t)sl->handle});
                    [cv requestDisplayLinkWake:YES];
                    return YES;
                }]];
            }
            NSArray<NSNumber *> *rmeta = _reorderAxMeta[@(n->id)];
            if (rmeta.count >= 3) {
                uint32_t rCol = rmeta[0].unsignedIntValue;
                uint32_t rIdx = rmeta[1].unsignedIntValue;
                uint32_t rTot = rmeta[2].unsignedIntValue;
                uint32_t rSec = rmeta.count >= 4 ? rmeta[3].unsignedIntValue : 0u;
                uint32_t rRow = n->id;
                __weak typeof(self) weakSelf = self;
                if (rIdx > 0u) {
                    [acts addObject:[[NSAccessibilityCustomAction alloc] initWithName:@"Move Up" handler:^BOOL{
                        BKCanvasView *cv = weakSelf;
                        BkWindowSlot *sl = cv ? bk_slot_get(cv.bkHandle) : NULL;
                        if (!sl) return NO;
                        BkEvent ev = {0};
                        ev.kind = BK_EV_ROW_REORDERED;
                        ev.a = rCol; ev.b = rIdx; ev.c = rIdx - 1u; ev.d = (uint32_t)sl->handle;
                        ev.mods = 1u; // this row only, selected or not
                        ev.text_off = rSec;
                        ev.text_len = rRow;
                        bk_slot_push_event(sl, ev);
                        [cv requestDisplayLinkWake:YES];
                        return YES;
                    }]];
                }
                if (rIdx + 1u < rTot) {
                    [acts addObject:[[NSAccessibilityCustomAction alloc] initWithName:@"Move Down" handler:^BOOL{
                        BKCanvasView *cv = weakSelf;
                        BkWindowSlot *sl = cv ? bk_slot_get(cv.bkHandle) : NULL;
                        if (!sl) return NO;
                        BkEvent ev = {0};
                        ev.kind = BK_EV_ROW_REORDERED;
                        ev.a = rCol; ev.b = rIdx; ev.c = rIdx + 2u; ev.d = (uint32_t)sl->handle;
                        ev.mods = 1u; // this row only, selected or not
                        ev.text_off = rSec;
                        ev.text_len = rRow;
                        bk_slot_push_event(sl, ev);
                        [cv requestDisplayLinkWake:YES];
                        return YES;
                    }]];
                }
            }
            el.bkCustomActions = acts;
            [arr addObject:el];
        }
        _axCache = arr;
        _axById = byId;
    }
    NSView *over = [self viewOverPage];
    // Where BloodKit drew a stand-in for a hosted control or field, VoiceOver gets the real one, so it reads in page order.
    NSMutableArray *all = [NSMutableArray arrayWithCapacity:_axCache.count];
    NSMutableArray<BKMacHostedEntry *> *left = [NSMutableArray array];
    for (BKMacHostedEntry *e in [self hostedInOrder]) if (!e.clipView.hidden) [left addObject:e];
    for (BKAxElement *el in _axCache) {
        if ((el.bkFlags & BK_AX_FLAG_NATIVE_HOSTED) == 0u) {
            [all addObject:el];
            continue;
        }
        for (BKMacHostedEntry *e in left) {
            if (e.hostedId != el.bkId && !CGRectContainsPoint(e.lastRect, CGPointMake(CGRectGetMidX(el.rectPt), CGRectGetMidY(el.rectPt)))) continue;
            [all addObjectsFromArray:NSAccessibilityUnignoredChildrenForOnlyChild(e.view)];
            [left removeObject:e];
            break;
        }
    }
    // No stand-in: scrolled out of sight, above or below what is drawn.
    NSUInteger above = 0;
    for (BKMacHostedEntry *e in left) {
        NSArray *views = NSAccessibilityUnignoredChildrenForOnlyChild(e.view);
        if (CGRectGetMaxY(e.lastRect) > 0.0) { [all addObjectsFromArray:views]; continue; }
        [all insertObjects:views atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(above, views.count)]];
        above += views.count;
    }
    if (over) {
        NSArray *els = NSAccessibilityUnignoredChildrenForOnlyChild(over);
        // A cover's header comes before the page, the player bar after it
        [all insertObjects:els atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(over == _coverHeaderView ? 0 : all.count, els.count)]];
    }
    if (self.noticeView) [all addObjectsFromArray:NSAccessibilityUnignoredChildrenForOnlyChild(self.noticeView)];
    return all;
}

/// The cover's header or the player bar, whichever lies over the page now.
- (NSView *)viewOverPage {
    if (_coverOpen && _coverHeaderView && !_coverHeaderView.hidden) return _coverHeaderView;
    return _accessoryBarView && !_accessoryBarView.hidden ? _accessoryBarView : nil;
}

/// Puts a view in front of the page. Clicks go to the last subview, but pixels to the highest layer, whichever came first.
- (void)bringForward:(NSView *)view zPosition:(CGFloat)z {
    if (view.superview != self) {
        NSView *notice = self.noticeView;
        [self addSubview:view positioned:notice ? NSWindowBelow : NSWindowAbove relativeTo:notice];
    }
    view.layer.zPosition = z;
}

- (BKMacAccessoryBarView *)macAccessoryBar {
    if (!_accessoryBarView) _accessoryBarView = [[BKMacAccessoryBarView alloc] initWithHandle:self.bkHandle];
    return _accessoryBarView;
}

- (void)syncMacAccessory:(const BkMacAccessoryConfig *)cfg
                 strings:(const uint8_t *)strings
              stringsLen:(size_t)stringsLen {
    if (!cfg || !cfg->visible) {
        _accessoryWantedVisible = NO;
        if (_accessoryBarView) _accessoryBarView.hidden = YES;
        return;
    }
    _accessoryWantedVisible = YES;
    (void)[self macAccessoryBar];
    [self bringForward:_accessoryBarView zPosition:BK_Z_PLAYER_BAR];
    [_accessoryBarView syncConfig:cfg strings:strings stringsLen:stringsLen canvasBounds:self.bounds];
    _accessoryBarView.hidden = _coverOpen;
}

- (void)syncMacCover:(const BkMacCoverConfig *)cfg
             strings:(const uint8_t *)strings
          stringsLen:(size_t)stringsLen {
    BOOL wantOpen = (cfg && cfg->open != 0u);
    NSWindow *win = self.window;
    if (wantOpen) {
        NSString *title = @"";
        if (cfg->title_len > 0 && strings && (size_t)cfg->title_off + (size_t)cfg->title_len <= stringsLen) {
            NSString *s = [[NSString alloc] initWithBytes:strings + cfg->title_off length:cfg->title_len encoding:NSUTF8StringEncoding];
            if (s && s.length > 0) title = s;
        }
        BOOL lightMode = (cfg->flags & 1u) != 0u;
        if (!_coverOpen) {
            _coverOpen = YES;
            if (win && win.toolbar) {
                _coverSavedToolbarVisible = win.toolbar.visible;
                win.toolbar.visible = NO;
            } else {
                _coverSavedToolbarVisible = NO;
            }
            // The cover has a title of its own.
            if (win) {
                _coverSavedTitleVisibility = win.titleVisibility;
                win.titleVisibility = NSWindowTitleHidden;
            }
            if (_splitMgr && _splitMgr.splitView) {
                _splitMgr.splitView.hidden = YES;
            }
            if (_accessoryBarView) _accessoryBarView.hidden = YES;
            if (win) [win makeFirstResponder:self];
            if (!_coverEscMonitor) {
                __weak typeof(self) weakSelf = self;
                _coverEscMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                                                         handler:^NSEvent * _Nullable(NSEvent *ev) {
                    BKCanvasView *strong = weakSelf;
                    if (!strong || !strong->_coverOpen) return ev;
                    // Escape in a sheet over the cover is the sheet's
                    if (ev.window == strong.window && !strong.window.attachedSheet && ev.keyCode == 53) {
                        // With an input method's text not yet accepted, Escape is for that
                        NSResponder *fr = strong.window.firstResponder;
                        if ([fr isKindOfClass:[NSTextView class]] && ((NSTextView *)fr).hasMarkedText) return ev;
                        BkWindowSlot *slot = bk_slot_get(strong.bkHandle);
                        if (slot) {
                            BkEvent bev = {0};
                            bev.kind = BK_EV_COVER_DISMISSED;
                            bev.d = (uint32_t)slot->handle;
                            bev.timestamp_s = CACurrentMediaTime();
                            bk_slot_push_event(slot, bev);
                            [strong requestDisplayLinkWake:YES];
                        }
                        return nil;
                    }
                    return ev;
                }];
            }
        }
        if (!_coverHeaderView) _coverHeaderView = [[BKMacCoverHeaderView alloc] initWithHandle:self.bkHandle];
        [self bringForward:_coverHeaderView zPosition:BK_Z_COVER_HEADER];
        _coverHeaderView.hidden = NO;
        [_coverHeaderView syncTitle:title lightMode:lightMode canvasBounds:self.bounds];
    } else if (_coverOpen) {
        _coverOpen = NO;
        if (_coverEscMonitor) {
            [NSEvent removeMonitor:_coverEscMonitor];
            _coverEscMonitor = nil;
        }
        if (_coverHeaderView) _coverHeaderView.hidden = YES;
        if (_splitMgr && _splitMgr.splitView) {
            _splitMgr.splitView.hidden = NO;
        }
        if (win && win.toolbar) {
            win.toolbar.visible = _coverSavedToolbarVisible;
        }
        if (win) win.titleVisibility = _coverSavedTitleVisibility;
        if (_accessoryBarView) {
            _accessoryBarView.hidden = !_accessoryWantedVisible;
        }
    }
}
