// Mouse, Trackpad & Gesture Events
- (void)pushMouseEvent:(uint32_t)kind event:(NSEvent *)event {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || (kind == BK_EV_MOUSE_MOVE && self.window.attachedSheet)) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    BkEvent ev = {0};
    ev.kind = kind;
    ev.mods = bk_mods_from_flags(event.modifierFlags);
    // clickCount is ONLY valid on mouse down/up/dragged; reading it on NSEventTypeMouseExited raises NSInternalInconsistencyException!
    if (kind == BK_EV_MOUSE_DOWN || kind == BK_EV_MOUSE_UP || kind == BK_EV_MOUSE_DRAGGED ||
        kind == BK_EV_RIGHT_MOUSE_DOWN || kind == BK_EV_RIGHT_MOUSE_UP) {
        ev.a = (uint32_t)event.clickCount;
    } else {
        ev.a = 0u;
    }
    ev.x = (float)pt.x;
    ev.y = (float)pt.y;
    ev.d = self.bkSurfaceId;
    ev.timestamp_s = (event && event.timestamp > 0.0) ? event.timestamp : CACurrentMediaTime();
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}


- (void)mouseMoved:(NSEvent *)event     { [self pushMouseEvent:BK_EV_MOUSE_MOVE event:event]; }
- (NSMenu *)menuForEvent:(NSEvent *)event {
    if (event.type != NSEventTypeRightMouseDown &&
        !(event.type == NSEventTypeLeftMouseDown && (event.modifierFlags & NSEventModifierFlagControl))) {
        return [super menuForEvent:event];
    }
    // AppKit may ask before dispatching mouseDown:. Deliver the hit just once.
    if (_contextEvent == event) return _contextResponse;
    _contextEvent = event;
    _contextResponse = nil;
    [self settleTileHitAxIfNeeded];
    [self pushMouseEvent:BK_EV_RIGHT_MOUSE_DOWN event:event];
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot && slot->canvas && !g_live_tick_slot && !self.isStepping) {
        BKCanvasView *main = slot->canvas;
        main->_contextResponse = nil;
        main->_askingForContextMenu = YES;
        bk_invoke_live_tick(slot);
        main->_askingForContextMenu = NO;
        _contextResponse = main->_contextResponse;
        if (main != self) main->_contextResponse = nil;
    }
    return _contextResponse;
}

- (BOOL)captureContextMenu:(NSMenu *)menu {
    if (!_askingForContextMenu) return NO;
    _contextResponse = menu;
    return YES;
}

- (void)mouseDown:(NSEvent *)event {
    if (event.modifierFlags & NSEventModifierFlagControl) {
        [self rightMouseDown:event];
        return;
    }
    [self settleTileHitAxIfNeeded];
    self.lastMouseDownEvent = event;
    if (!_inSheet && !_pageAsksForKeys) [self.window makeFirstResponder:self];
    [self pushMouseEvent:BK_EV_MOUSE_DOWN event:event];
}
- (void)mouseDragged:(NSEvent *)event   { [self pushMouseEvent:BK_EV_MOUSE_DRAGGED event:event]; }
- (void)mouseUp:(NSEvent *)event {
    [self pushMouseEvent:(event.modifierFlags & NSEventModifierFlagControl) ? BK_EV_RIGHT_MOUSE_UP : BK_EV_MOUSE_UP event:event];
}
- (void)rightMouseDown:(NSEvent *)event {
    NSMenu *menu = [self menuForEvent:event];
    if (!menu) return;
    g_ctxmenu = menu;
    g_ctxmenu_window = self.bkHandle;
    [NSMenu popUpContextMenu:menu withEvent:event forView:self];
    g_ctxmenu = nil;
}
- (void)rightMouseUp:(NSEvent *)event   { [self pushMouseEvent:BK_EV_RIGHT_MOUSE_UP event:event]; }
- (void)mouseExited:(NSEvent *)event    { [self pushMouseEvent:BK_EV_MOUSE_EXITED event:event]; }

- (void)scrollWheel:(NSEvent *)event {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    BkEvent ev = {0};
    // Without a view of AppKit's to keep up with, too: the queue of drawables would show the page two refreshes later.
    _hostedMovedAt = CACurrentMediaTime();
    ev.kind = BK_EV_SCROLL;
    ev.mods = bk_mods_from_flags(event.modifierFlags);
    ev.a = (uint32_t)event.phase;
    ev.b = (uint32_t)event.momentumPhase;
    ev.c = event.hasPreciseScrollingDeltas ? 1u : 0u;
    ev.x = (float)pt.x;
    ev.y = (float)pt.y;
    float mult = event.hasPreciseScrollingDeltas ? 1.0f : 20.0f;
    ev.dx = (float)event.scrollingDeltaX * mult;
    ev.dy = (float)event.scrollingDeltaY * mult;
    ev.timestamp_s = (event && event.timestamp > 0.0) ? event.timestamp : CACurrentMediaTime();
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}


- (void)magnifyWithEvent:(NSEvent *)event {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    BkEvent ev = {0};
    ev.kind = BK_EV_MAGNIFY;
    ev.mods = bk_mods_from_flags(event.modifierFlags);
    ev.x = (float)pt.x;
    ev.y = (float)pt.y;
    ev.dy = (float)event.magnification;
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}


- (void)rotateWithEvent:(NSEvent *)event {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    BkEvent ev = {0};
    ev.kind = BK_EV_ROTATE;
    ev.mods = bk_mods_from_flags(event.modifierFlags);
    ev.x = (float)pt.x;
    ev.y = (float)pt.y;
    ev.dy = event.rotation;
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}

- (void)smartMagnifyWithEvent:(NSEvent *)event {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    BkEvent ev = {0};
    ev.kind = BK_EV_SMART_MAGNIFY;
    ev.mods = bk_mods_from_flags(event.modifierFlags);
    ev.x = (float)pt.x;
    ev.y = (float)pt.y;
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}

- (void)swipeWithEvent:(NSEvent *)event {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    BkEvent ev = {0};
    ev.kind = BK_EV_TRACKPAD_SWIPE;
    ev.mods = bk_mods_from_flags(event.modifierFlags);
    ev.x = (float)pt.x;
    ev.y = (float)pt.y;
    ev.dx = (float)event.deltaX;
    ev.dy = (float)event.deltaY;
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}


// Keyboard & NSTextInputClient (Full CJK IME + Dead Keys + Standard Edit Actions)
- (void)keyDown:(NSEvent *)event {
    // The sheet's window knows Return and Escape. Keys that a control of the page passes on are for its window too:
    // Tab there goes on from the control.
    if (_inSheet || self.window.firstResponder != self) { [super keyDown:event]; return; }
    if ([self quickLookTakesSpace:event]) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_KEY_DOWN;
    ev.mods = bk_mods_from_flags(event.modifierFlags);
    ev.a = (uint32_t)event.keyCode;
    ev.b = event.isARepeat ? 1u : 0u;
    NSString *chars = event.charactersIgnoringModifiers;
    if (chars.length > 0) {
        const char *u8 = chars.UTF8String;
        if (u8) ev.text_off = bk_slot_push_text(slot, (const uint8_t *)u8, (uint32_t)strlen(u8), &ev.text_len);
    }
    bk_slot_push_event(slot, ev);

    // Let macOS IME & responder chain interpret key events unless Cmd chord
    // A list moves its selection with Control+Up and Down too, which are a page up and down elsewhere
    BOOL ctrlArrow = (event.modifierFlags & NSEventModifierFlagControl) != 0 && (event.keyCode == 125 || event.keyCode == 126);
    if ((event.modifierFlags & NSEventModifierFlagCommand) == 0 && !(ctrlArrow && _keyScrollId != 0u)) {
        [self interpretKeyEvents:@[event]];
    }
    [self requestDisplayLinkWake:YES];
}


- (void)keyUp:(NSEvent *)event {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_KEY_UP;
    ev.mods = bk_mods_from_flags(event.modifierFlags);
    ev.a = (uint32_t)event.keyCode;
    bk_slot_push_event(slot, ev);
}

- (void)pushImeCmd:(uint32_t)cmd { [self pushImeCmd:cmd fromField:NO]; }

/// `fromField` for a key that a text field with the keyboard passed on: the page takes it as if nobody was typing.
- (void)pushImeCmd:(uint32_t)cmd fromField:(BOOL)fromField {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_IME_COMMAND;
    ev.a = cmd;
    ev.b = fromField ? 1u : 0u;
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}


- (void)copy:(id)sender {
    (void)sender;
    // Only a field that the app draws needs the app for this
    if (_drawnSelection.length > 0u && ![self drawnTextFocused]) bk_clipboard_put(_drawnSelection);
    else [self pushImeCmd:BK_IME_CMD_COPY];
}
- (void)cut:(id)sender       { (void)sender; [self pushImeCmd:BK_IME_CMD_CUT]; }
- (void)paste:(id)sender     { (void)sender; [self pushImeCmd:BK_IME_CMD_PASTE]; }
- (void)selectAll:(id)sender { (void)sender; [self pushImeCmd:BK_IME_CMD_SELECT_ALL]; }
- (void)undo:(id)sender {
    (void)sender;
    NSUndoManager *um = [self focusedUndoManagerForUndo:YES];
    if (um.canUndo) {
        [um undo];
        [self noteUndoneTyping];
        return;
    }
    [self pushImeCmd:BK_IME_CMD_UNDO];
}

- (void)redo:(id)sender {
    (void)sender;
    NSUndoManager *um = [self focusedUndoManagerForUndo:NO];
    if (um.canRedo) {
        [um redo];
        [self noteUndoneTyping];
        return;
    }
    [self pushImeCmd:BK_IME_CMD_REDO];
}

- (void)insertText:(id)string replacementRange:(NSRange)replacementRange {
    (void)replacementRange;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    NSString *s = [string isKindOfClass:[NSAttributedString class]]
        ? [(NSAttributedString *)string string]
        : (NSString *)string;
    BOOL hadMarked = (_markedText.length > 0);
    _markedText = @"";
    _markedRange = NSMakeRange(NSNotFound, 0);
    if (!s || s.length == 0) {
        if (hadMarked) {
            BkEvent clearEv = {0};
            clearEv.kind = BK_EV_IME_MARKED;
            bk_slot_push_event(slot, clearEv);
            [self requestDisplayLinkWake:YES];
        }
        return;
    }
    const char *u8 = s.UTF8String;
    if (!u8) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_IME_INSERT;
    ev.text_off = bk_slot_push_text(slot, (const uint8_t *)u8, (uint32_t)strlen(u8), &ev.text_len);
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}


- (void)setMarkedText:(id)string selectedRange:(NSRange)selectedRange replacementRange:(NSRange)replacementRange {
    (void)replacementRange;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    NSString *s = [string isKindOfClass:[NSAttributedString class]]
        ? [(NSAttributedString *)string string]
        : (NSString *)string;
    _markedText = s ? [s copy] : @"";
    _markedRange = (_markedText.length > 0) ? NSMakeRange(0, _markedText.length) : NSMakeRange(NSNotFound, 0);
    const char *u8 = _markedText.UTF8String;
    BkEvent ev = {0};
    ev.kind = BK_EV_IME_MARKED;
    ev.a = (uint32_t)selectedRange.location;
    ev.b = (uint32_t)selectedRange.length;
    if (u8 && strlen(u8) > 0) {
        ev.text_off = bk_slot_push_text(slot, (const uint8_t *)u8, (uint32_t)strlen(u8), &ev.text_len);
    }
    bk_slot_push_event(slot, ev);
    [self requestDisplayLinkWake:YES];
}


- (void)unmarkText {
    NSString *prev = _markedText;
    _markedText = @"";
    _markedRange = NSMakeRange(NSNotFound, 0);
    if (prev.length > 0) {
        BkWindowSlot *slot = bk_slot_get(self.bkHandle);
        if (slot) {
            const char *u8 = prev.UTF8String;
            if (u8 && strlen(u8) > 0) {
                BkEvent ev = {0};
                ev.kind = BK_EV_IME_INSERT;
                ev.text_off = bk_slot_push_text(slot, (const uint8_t *)u8, (uint32_t)strlen(u8), &ev.text_len);
                bk_slot_push_event(slot, ev);
            } else {
                BkEvent ev = {0};
                ev.kind = BK_EV_IME_MARKED;
                bk_slot_push_event(slot, ev);
            }
            [self requestDisplayLinkWake:YES];
        }
    }
}

// ZeroKit invariant: NEVER return NSNotFound from selectedRange (breaks CJK IMEs!)
- (NSRange)selectedRange { return NSMakeRange(0, 0); }
- (NSRange)markedRange { return _markedRange; }
- (BOOL)hasMarkedText { return _markedText.length > 0; }
- (NSArray<NSAttributedStringKey> *)validAttributesForMarkedText {
    return @[NSUnderlineStyleAttributeName, NSMarkedClauseSegmentAttributeName];
}
- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)actualRange {
    (void)range; (void)actualRange;
    return nil;
}
- (NSUInteger)characterIndexForPoint:(NSPoint)point { (void)point; return 0; }
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actualRange {
    (void)range; (void)actualRange;
    if (!self.window) return NSZeroRect;
    NSRect inWin = [self convertRect:self.imeRectPt toView:nil];
    return [self.window convertRectToScreen:inWin];
}

- (void)doCommandBySelector:(SEL)selector {
    if (_inSheet) { [super doCommandBySelector:selector]; return; }
    if (selector == @selector(moveLeft:))                         { [self pushImeCmd:BK_IME_CMD_LEFT]; return; }
    if (selector == @selector(moveRight:))                        { [self pushImeCmd:BK_IME_CMD_RIGHT]; return; }
    if (selector == @selector(moveUp:))                           { [self pushImeCmd:BK_IME_CMD_UP]; return; }
    if (selector == @selector(moveDown:))                         { [self pushImeCmd:BK_IME_CMD_DOWN]; return; }
    if (selector == @selector(moveLeftAndModifySelection:))       { [self pushImeCmd:BK_IME_CMD_LEFT_SELECT]; return; }
    if (selector == @selector(moveRightAndModifySelection:))      { [self pushImeCmd:BK_IME_CMD_RIGHT_SELECT]; return; }
    if (selector == @selector(moveUpAndModifySelection:))         { [self pushImeCmd:BK_IME_CMD_UP_SELECT]; return; }
    if (selector == @selector(moveDownAndModifySelection:))       { [self pushImeCmd:BK_IME_CMD_DOWN_SELECT]; return; }
    if (selector == @selector(moveToBeginningOfLine:))            { [self pushImeCmd:BK_IME_CMD_LINE_START]; return; }
    if (selector == @selector(moveToEndOfLine:))                  { [self pushImeCmd:BK_IME_CMD_LINE_END]; return; }
    if (selector == @selector(moveToBeginningOfDocument:))        { [self pushImeCmd:BK_IME_CMD_DOC_START]; return; }
    if (selector == @selector(moveToEndOfDocument:))              { [self pushImeCmd:BK_IME_CMD_DOC_END]; return; }
    if (selector == @selector(deleteBackward:))                   { [self pushImeCmd:BK_IME_CMD_DELETE_BACKWARD]; return; }
    if (selector == @selector(deleteForward:))                    { [self pushImeCmd:BK_IME_CMD_DELETE_FORWARD]; return; }
    if (selector == @selector(insertNewline:))                    { [self pushImeCmd:BK_IME_CMD_NEWLINE]; return; }
    // Control+Tab leaves a text area, which takes Tab as a letter, and comes here from any field
    BOOL ctrlTab = selector == @selector(selectNextKeyView:) || selector == @selector(selectPreviousKeyView:);
    if (ctrlTab && self.window.firstResponder != self) { [self.window tryToPerform:selector with:nil]; return; }
    if (ctrlTab || selector == @selector(insertTab:) || selector == @selector(insertBacktab:)) {
        BOOL back = selector == @selector(insertBacktab:) || selector == @selector(selectPreviousKeyView:);
        if (self.canBecomeKeyView) [self pushImeCmd:back ? BK_IME_CMD_BACKTAB : BK_IME_CMD_TAB];
        else [self moveKeys:back ? BK_KEYS_PREVIOUS : BK_KEYS_NEXT];
        return;
    }
    if (selector == @selector(cancelOperation:))                  { [self pushImeCmd:BK_IME_CMD_ESCAPE]; return; }
    if (selector == @selector(moveWordLeft:))                     { [self pushImeCmd:BK_IME_CMD_WORD_LEFT]; return; }
    if (selector == @selector(moveWordRight:))                    { [self pushImeCmd:BK_IME_CMD_WORD_RIGHT]; return; }
    if (selector == @selector(deleteWordBackward:))               { [self pushImeCmd:BK_IME_CMD_DELETE_WORD]; return; }
    if (selector == @selector(scrollPageUp:)) {
        BKMacHostedScrollEntry *e = [self primaryScrollEntryForKeyboard];
        if (e) { e.isPaging = YES; [e.scrollView pageUp:nil]; return; }
    }
    if (selector == @selector(scrollPageDown:)) {
        BKMacHostedScrollEntry *e = [self primaryScrollEntryForKeyboard];
        if (e) { e.isPaging = YES; [e.scrollView pageDown:nil]; return; }
    }
    if (selector == @selector(scrollToBeginningOfDocument:)) {
        BKMacHostedScrollEntry *e = [self primaryScrollEntryForKeyboard];
        if (e) { [self setNativeScrollOffset:e.scrollId offsetX:e.offsetX offsetY:0.0 animated:YES]; [self entry:e goesToEdge:BK_NSV_POLL_TO_TOP]; return; }
    }
    if (selector == @selector(scrollToEndOfDocument:)) {
        BKMacHostedScrollEntry *e = [self primaryScrollEntryForKeyboard];
        if (e) {
            NSEdgeInsets ins = e.scrollView.contentInsets;
            double visH = fmax(0.0, (double)e.scrollView.contentView.bounds.size.height - (double)ins.top - (double)ins.bottom);
            double maxY = fmax(0.0, e.lastDocH - visH);
            [self setNativeScrollOffset:e.scrollId offsetX:e.offsetX offsetY:maxY animated:YES];
            [self entry:e goesToEdge:BK_NSV_POLL_TO_END];
            return;
        }
    }
}

- (void)syncReorderAxRows:(const BkNativeReorderRow *)rows count:(size_t)count {
    if (!_reorderAxMeta) _reorderAxMeta = [NSMutableDictionary dictionary];
    [_reorderAxMeta removeAllObjects];
    for (size_t i = 0; i < count; i++) {
        if (rows[i].row_id == 0u || rows[i].total_rows <= 1u) continue;
        _reorderAxMeta[@(rows[i].row_id)] = @[@(rows[i].col_id_hash), @(rows[i].row_index), @(rows[i].total_rows), @(rows[i].section_hash)];
    }
    _axDirty = YES;
    _axCache = nil;
}

- (void)clearReorderIndicator {
    _reorderDragActive = NO;
    [_reorderLineLayer removeFromSuperlayer];
    _reorderLineLayer = nil;
}

- (void)cancelReorderDragIfActive {
    BOOL wasActive = _reorderDragActive;
    uint32_t colHash = _reorderColHash;
    [self clearReorderIndicator];
    if (wasActive) {
        BkWindowSlot *sl = bk_slot_get(self.bkHandle);
        if (sl) {
            BkEvent ev = {0};
            ev.kind = BK_EV_ROW_REORDERED;
            ev.a = colHash;
            ev.b = UINT32_MAX;
            ev.c = UINT32_MAX;
            ev.d = (uint32_t)sl->handle;
            bk_slot_push_event(sl, ev);
            [self requestDisplayLinkWake:YES];
        }
    }
}

/// Scrolls the list while the drag is held near its top or bottom edge.
- (void)autoscrollReorderAt:(NSPoint)pt {
    CGRect view = CGRectMake(_reorderArea.view_x, _reorderArea.view_y, _reorderArea.view_w, _reorderArea.view_h);
    BKMacHostedScrollEntry *e = _reorderArea.scroll_id != 0u ? _hostedScrolls[@(_reorderArea.scroll_id)] : nil;
    if (!e || !CGRectContainsPoint(view, pt)) return;
    CGFloat edge = fmin(36.0, CGRectGetHeight(view) * 0.25);
    CGFloat dy = 0.0;
    if (pt.y < CGRectGetMinY(view) + edge) dy = -8.0 * (CGRectGetMinY(view) + edge - pt.y) / edge;
    else if (pt.y > CGRectGetMaxY(view) - edge) dy = 8.0 * (pt.y - CGRectGetMaxY(view) + edge) / edge;
    if (fabs(dy) <= 0.25) return;
    NSClipView *clip = e.scrollView.contentView;
    NSEdgeInsets ins = e.scrollView.contentInsets;
    CGFloat maxY = fmax(-ins.top, e.lastDocH - clip.bounds.size.height + ins.bottom);
    CGFloat y = fmax(-ins.top, fmin(maxY, clip.bounds.origin.y + dy));
    if (fabs(y - clip.bounds.origin.y) < 0.01) return;
    [clip scrollToPoint:NSMakePoint(clip.bounds.origin.x, y)];
    [e.scrollView reflectScrolledClipView:clip];
}

/// The slot between rows (0 to their number) that a drop at `pt` puts the dragged rows in, or -1 where they can't go.
/// The list may have scrolled since the frame that told where it is, so this counts from the top of what it scrolls.
- (NSInteger)reorderSlotAt:(NSPoint)pt lineY:(CGFloat *)outLineY {
    BkReorderArea a = _reorderArea;
    CGRect view = CGRectMake(a.view_x, a.view_y, a.view_w, a.view_h);
    if (!_reorderDragActive || !_reorderAreaDrawn || a.count <= 1u || a.row_h < 1.0 || !CGRectContainsPoint(view, pt)) return -1;
    BKMacHostedScrollEntry *e = a.scroll_id != 0u ? _hostedScrolls[@(a.scroll_id)] : nil;
    double offset = e ? e.scrollView.contentView.bounds.origin.y + e.scrollView.contentInsets.top : 0.0;
    double y = pt.y + offset;
    if (y < a.top || y >= a.bottom) return -1;
    NSInteger slot = (NSInteger)llround((y - a.rows_y) / a.row_h);
    slot = MAX(0, MIN(slot, (NSInteger)a.count));
    double lineY = a.rows_y + (double)slot * a.row_h - offset;
    NSUInteger edges = _reorderEdges.length / sizeof(double);
    if (edges > 0) {
        const double *at = _reorderEdges.bytes;
        NSUInteger best = 0;
        for (NSUInteger i = 1; i < edges; i++) if (fabs(at[i] - y) < fabs(at[best] - y)) best = i;
        slot = (NSInteger)(_reorderFirst + best);
        lineY = at[best] - offset;
    }
    if (outLineY) *outLineY = fmax(CGRectGetMinY(view) + 1.0, fmin(CGRectGetMaxY(view) - 1.0, lineY));
    return slot;
}

- (void)showReorderLineAt:(CGFloat)y {
    if (!_reorderLineLayer) {
        _reorderLineLayer = [CALayer layer];
        _reorderLineLayer.actions = @{
            @"position": [NSNull null], @"bounds": [NSNull null], @"hidden": [NSNull null], @"backgroundColor": [NSNull null],
        };
        _reorderLineLayer.zPosition = 90.0;
        _reorderLineLayer.cornerRadius = 1.0;
        [self.rootLayer addSublayer:_reorderLineLayer];
    }
    // As NSTableView draws it: 2 pt in the accent colour, as wide as the inset rows
    _reorderLineLayer.backgroundColor = [NSColor controlAccentColor].CGColor;
    _reorderLineLayer.frame = CGRectMake(_reorderArea.view_x + 10.0, y - 1.0, fmax(24.0, _reorderArea.view_w - 20.0), 2.0);
    _reorderLineLayer.hidden = NO;
}

- (void)trackRowReorderDragInArea:(const BkReorderArea *)area {
    if (!_reorderDragActive) return;
    _reorderAreaDrawn = area != NULL;
    if (area) _reorderArea = *area;
    else _reorderLineLayer.hidden = YES;
}

- (void)setReorderEdges:(const double *)edges count:(size_t)count first:(uint32_t)first {
    _reorderEdges = count > 1 ? [NSData dataWithBytes:edges length:count * sizeof(double)] : nil;
    _reorderFirst = first;
}

- (uint32_t)beginRowReorderDragColHash:(uint32_t)colHash fromIdx:(uint32_t)fromIdx liftedCount:(uint32_t)liftedCount
                                  area:(BkReorderArea)area
                                  rows:(const BkReorderDragRow *)rows count:(size_t)rowCount picture:(CGImageRef)picture {
    if (!self.lastMouseDownEvent || area.count <= 1u || rowCount == 0) return 0u;
    // Like NSTableView one item for each row, where it is on screen, so that they fly and stack like its rows do
    NSMutableArray<NSDraggingItem *> *items = [NSMutableArray arrayWithCapacity:rowCount];
    NSInteger leader = 0;
    for (size_t i = 0; i < rowCount; i++) {
        BkReorderDragRow row = rows[i];
        NSPasteboardItem *pbItem = [[NSPasteboardItem alloc] init];
        [pbItem setString:[NSString stringWithFormat:@"%u:%u", colHash, fromIdx] forType:BKRowReorderPasteboardType];
        NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(row.w, row.h)];
        if (picture && row.w >= 1.0f && row.h >= 1.0f) {
            CGFloat scale = (CGFloat)CGImageGetWidth(picture) / (CGFloat)row.w;
            CGImageRef part = CGImageCreateWithImageInRect(picture, CGRectMake(0.0, round((CGFloat)row.picture_y * scale), (CGFloat)CGImageGetWidth(picture), round((CGFloat)row.h * scale)));
            if (part) {
                NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:part];
                rep.size = NSMakeSize(row.w, row.h);
                [image addRepresentation:rep];
                CGImageRelease(part);
            }
        }
        NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:pbItem];
        [item setDraggingFrame:NSMakeRect(row.x, row.y, row.w, row.h) contents:image];
        if (row.pressed != 0u) leader = (NSInteger)i;
        [items addObject:item];
    }
    if (!g_row_reorder_source) g_row_reorder_source = [[BKRowReorderDragSource alloc] init];
    g_row_reorder_source.canvas = self;
    _reorderDragActive = YES;
    _reorderAreaDrawn = YES;
    _reorderArea = area;
    _reorderColHash = colHash;
    _reorderFromIdx = fromIdx;
    _reorderLiftedCount = liftedCount;
    NSDraggingSession *sess = [self beginDraggingSessionWithItems:items event:self.lastMouseDownEvent source:g_row_reorder_source];
    if (!sess) {
        [self clearReorderIndicator];
        return 0u;
    }
    sess.draggingLeaderIndex = leader;
    return 1u;
}

// File & Row Reorder Drag & Drop
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return [self draggingUpdated:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    if ([[sender draggingPasteboard] availableTypeFromArray:@[BKRowReorderPasteboardType]] == nil) return NSDragOperationCopy;
    if (!_reorderDragActive) return NSDragOperationNone; // rows of another window
    NSPoint pt = [self convertPoint:[sender draggingLocation] fromView:nil];
    [self autoscrollReorderAt:pt];
    CGFloat lineY = 0.0;
    if ([self reorderSlotAt:pt lineY:&lineY] < 0) {
        _reorderLineLayer.hidden = YES;
        return NSDragOperationNone;
    }
    [self showReorderLineAt:lineY];
    sender.numberOfValidItemsForDrop = (NSInteger)_reorderLiftedCount; // with those out of sight, which have no item
    return NSDragOperationMove;
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    (void)sender;
    _reorderLineLayer.hidden = YES;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return NO;
    NSPasteboard *pb = [sender draggingPasteboard];
    if ([pb availableTypeFromArray:@[BKRowReorderPasteboardType]] != nil && _reorderDragActive) {
        NSInteger at = [self reorderSlotAt:[self convertPoint:[sender draggingLocation] fromView:nil] lineY:NULL];
        if (at < 0) {
            [self cancelReorderDragIfActive];
            return NO;
        }
        [self clearReorderIndicator];
        BkEvent ev = {0};
        ev.kind = BK_EV_ROW_REORDERED;
        ev.a = _reorderColHash;
        ev.b = _reorderFromIdx;
        ev.c = (uint32_t)at;
        ev.d = (uint32_t)slot->handle;
        ev.mods = 0u; // the rows picked up, not just one
        bk_slot_push_event(slot, ev);
        [self requestDisplayLinkWake:YES];
        return YES;
    }
    NSArray<NSURL *> *urls = [pb readObjectsForClasses:@[[NSURL class]] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }];
    NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:urls.count];
    for (NSURL *url in urls) if (url.path.length > 0u) [paths addObject:url.path];
    if (paths.count == 0u) return NO;
    [self bkTakeFilePaths:paths];
    return YES;
}

- (void)bkTakeFilePaths:(NSArray<NSString *> *)paths { bk_queue_dropped_paths(bk_slot_get(self.bkHandle), paths, 0u); }

// ----------------------------------------------------------------------------
// Quick Look: Space shows the files of the selected rows. QuickLookUI is loaded then, and never by an app that doesn't use it.
// ----------------------------------------------------------------------------

/// The files of the selected rows that are there, in the order of the page. Their nodes' ids go into `ids`.
- (NSArray<NSURL *> *)filesOfSelection:(NSMutableArray<NSNumber *> *)ids {
    NSMutableArray<NSURL *> *files = [NSMutableArray array];
    const BkAxNote *notes = _axNotes.bytes;
    const BkContextMenuItem *items = _axNoteItems.bytes;
    for (size_t i = 0; i < _axNotes.length / sizeof(BkAxNote); i++) {
        if ((notes[i].kinds & BK_AX_NOTE_FILE) == 0u) continue;
        const BkContextMenuItem *it = &items[notes[i].first];
        NSString *path = bk_utf8_slice(_axNoteStrings.bytes, _axNoteStrings.length, it->title_off, it->title_len);
        if (!path.isAbsolutePath || ![NSFileManager.defaultManager fileExistsAtPath:path]) continue;
        [files addObject:[NSURL fileURLWithPath:path]];
        [ids addObject:@(notes[i].id)];
    }
    return files;
}

- (BOOL)quickLookTakesSpace:(NSEvent *)event {
    NSEventModifierFlags held = event.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagCommand);
    if (event.keyCode != 49 || held != 0 || event.isARepeat || _isSubSurface || _coverOpen || self.window.attachedSheet) return NO;
    if ([self drawnTextFocused] || self.hasMarkedText) return NO;
    NSMutableArray<NSNumber *> *ids = [NSMutableArray array];
    NSArray<NSURL *> *files = [self filesOfSelection:ids];
    if (files.count == 0) return NO;
    Class panels = bk_quick_look_class(YES);
    if (!panels) return NO;
    id<BKQuickLookPanel> panel = [(Class<BKQuickLookPanels>)panels sharedPreviewPanel];
    if (panel.isVisible) {
        [panel orderOut:nil];
        return YES;
    }
    _quickLookFiles = files;
    _quickLookIds = ids;
    [panel updateController];
    [panel makeKeyAndOrderFront:nil];
    return YES;
}

- (void)quickLookSelectionChanged {
    if (!_quickLookFiles) return;
    id<BKQuickLookPanel> panel = bk_quick_look_open_panel();
    if (panel.currentController != (id)self) return;
    NSMutableArray<NSNumber *> *ids = [NSMutableArray array];
    NSArray<NSURL *> *files = [self filesOfSelection:ids];
    if ([files isEqualToArray:_quickLookFiles]) { _quickLookIds = ids; return; }
    if (files.count == 0) { [panel orderOut:nil]; return; }
    _quickLookFiles = files;
    _quickLookIds = ids;
    [panel reloadData];
}

/// The panel doesn't hold on to its data source, and there is one panel for the whole app.
- (void)quickLookLetGo {
    if (!_quickLookFiles) return;
    _quickLookFiles = nil;
    _quickLookIds = nil;
    id<BKQuickLookPanel> panel = bk_quick_look_open_panel();
    if (panel.currentController != (id)self) return;
    panel.dataSource = nil;
    panel.delegate = nil;
    [panel orderOut:nil];
}

- (BOOL)acceptsPreviewPanelControl:(id)panel { (void)panel; return !_isSubSurface && _quickLookFiles.count > 0; }
- (void)beginPreviewPanelControl:(id<BKQuickLookPanel>)panel { panel.dataSource = self; panel.delegate = self; }
- (void)endPreviewPanelControl:(id<BKQuickLookPanel>)panel {
    panel.dataSource = nil;
    panel.delegate = nil;
    _quickLookFiles = nil;
    _quickLookIds = nil;
}
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(id)panel { (void)panel; return (NSInteger)_quickLookFiles.count; }
- (id)previewPanel:(id)panel previewItemAtIndex:(NSInteger)index {
    (void)panel;
    return index >= 0 && index < (NSInteger)_quickLookFiles.count ? _quickLookFiles[(NSUInteger)index] : nil;
}
/// The panel grows out of the file's row, and goes back into it.
- (NSRect)previewPanel:(id)panel sourceFrameOnScreenForPreviewItem:(id)item {
    (void)panel;
    NSUInteger at = item ? [_quickLookFiles indexOfObject:item] : NSNotFound;
    if (at == NSNotFound) return NSZeroRect;
    (void)[self accessibilityChildren];
    BKAxElement *row = _axById[_quickLookIds[at]];
    return row && CGRectIntersectsRect(row.rectPt, self.bounds) ? row.accessibilityFrame : NSZeroRect;
}
/// Up and down go through the list behind the panel, as in Finder.
- (BOOL)previewPanel:(id)panel handleEvent:(NSEvent *)event {
    (void)panel;
    if (event.type != NSEventTypeKeyDown || (event.keyCode != 125 && event.keyCode != 126)) return NO;
    [self keyDown:event];
    return YES;
}
