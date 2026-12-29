- (void)syncMacToolbar:(const BkMacToolbarConfig *)cfg
                 items:(const BkMacToolbarItem *)items itemCount:(size_t)itemCount
             menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
               strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    if (_isSubSurface) return;
    if (!_toolbarMgr) {
        _toolbarMgr = [[BKMacHostedToolbarManager alloc] initWithHandle:self.bkHandle canvas:self];
    }
    [_toolbarMgr syncToolbar:cfg items:items itemCount:itemCount
                   menuItems:menuItems menuItemCount:menuItemCount
                     strings:strings stringsLen:stringsLen];
}

- (void)getMacToolbarLayout:(BkMacToolbarLayout *)outLayout {
    if (!outLayout) return;
    if (_toolbarMgr) {
        [_toolbarMgr getLayout:outLayout];
    } else {
        memset(outLayout, 0, sizeof(BkMacToolbarLayout));
    }
}

- (uint32_t)pollMacToolbarItem:(uint32_t)itemId outValue:(double *)outValue {
    if (!_toolbarMgr) {
        if (outValue) *outValue = 0.0;
        return 0u;
    }
    return [_toolbarMgr pollItem:itemId outValue:outValue];
}

- (uint32_t)pollMacToolbarSearch:(uint32_t)itemId outFlags:(uint32_t *)outFlags outBuf:(uint8_t *)outBuf cap:(size_t)cap {
    if (!_toolbarMgr) {
        if (outFlags) *outFlags = 0u;
        return 0u;
    }
    return [_toolbarMgr pollSearch:itemId outFlags:outFlags outBuf:outBuf cap:cap];
}

- (void)setMacToolbarSearchFocus:(uint32_t)itemId focused:(BOOL)focused {
    if (_toolbarMgr) {
        [_toolbarMgr setSearchFocus:itemId focused:focused];
    }
}

- (void)syncMacSplit:(const BkMacSplitConfig *)cfg strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    if (_isSubSurface) return;
    if (!_splitMgr) {
        _splitMgr = [[BKMacHostedSplitManager alloc] initWithHandle:self.bkHandle canvas:self];
    }
    BOOL wasActive = _splitMgr.active;
    BOOL hadSidebar = _splitMgr.hasSidebar;
    BOOL hadInspector = _splitMgr.hasInspector;
    NSSplitView *oldSplitView = _splitMgr.splitView;
    NSView *hadKeys = _pageAsksForKeys ? [self viewWithKeys] : nil;
    NSText *editor = bk_editor_of(hadKeys);
    NSRange sel = editor ? editor.selectedRange : NSMakeRange(0, 0);
    [_splitMgr syncSplit:cfg strings:strings stringsLen:stringsLen];
    if (_toolbarMgr) {
        if (_splitMgr.active != wasActive || _splitMgr.hasSidebar != hadSidebar || _splitMgr.splitView != oldSplitView) {
            [_toolbarMgr refreshTrackingSeparators];
        } else if (_splitMgr.hasInspector != hadInspector) {
            [_toolbarMgr refreshInspectorTrackingSeparator];
        }
    }
    if (_sidebarMgr) {
        [_sidebarMgr reattachToSplitManager];
    }
    // Another page can need other panes. Building them anew takes the views out of the window, and the keyboard from the sidebar.
    if (hadKeys != [self viewWithKeys]) [self giveKeysBackTo:hadKeys selection:sel];
}

- (void)syncMacSidebar:(const BkMacSidebarConfig *)cfg
                 items:(const BkMacSidebarItem *)items itemCount:(size_t)itemCount
             menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
               strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    if (_isSubSurface) return;
    if (!_sidebarMgr) {
        _sidebarMgr = [[BKMacHostedSidebarManager alloc] initWithHandle:self.bkHandle canvas:self];
    }
    [_sidebarMgr syncSidebar:cfg items:items itemCount:itemCount
                   menuItems:menuItems menuItemCount:menuItemCount
                     strings:strings stringsLen:stringsLen];
}

- (void)pollMacSidebar:(BkMacSidebarPoll *)outPoll {
    if (!outPoll) return;
    if (_sidebarMgr) {
        [_sidebarMgr poll:outPoll];
    } else {
        memset(outPoll, 0, sizeof(BkMacSidebarPoll));
    }
}

- (void)getMacSplitLayout:(BkMacSplitLayout *)outLayout {
    if (!outLayout) return;
    if (_splitMgr) {
        [_splitMgr readLayout:outLayout];
    } else {
        memset(outLayout, 0, sizeof(BkMacSplitLayout));
    }
}

- (void)toggleMacSplitSidebar {
    if (_splitMgr) [_splitMgr toggleSidebar];
}

- (void)toggleMacSplitInspector {
    if (_splitMgr) [_splitMgr toggleInspector];
}

- (void)setMacSplitOpenSidebar:(int32_t)sidebarOpen inspector:(int32_t)inspectorOpen animated:(BOOL)animated {
    if (_splitMgr) [_splitMgr setOpenSidebar:sidebarOpen inspector:inspectorOpen animated:animated];
}

- (BOOL)isSplitViewMoving {
    return _splitMgr ? [_splitMgr movedLately] : NO;
}

- (NSUndoManager *)undoManager {
    BkWindowSlot *slot = _inSheet ? NULL : bk_slot_get(self.bkHandle);
    return slot ? slot->undo_mgr : [super undoManager];
}

- (BOOL)drawnTextFocused { return _imeRectPt.size.width > 0.5 && _imeRectPt.size.height > 0.5; }

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    SEL act = item.action;
    if (act == @selector(undo:) || act == @selector(redo:)) {
        BOOL isUndo = (act == @selector(undo:));
        NSUndoManager *um = [self focusedUndoManagerForUndo:isUndo];
        if (um) {
            BOOL can = isUndo ? um.canUndo : um.canRedo;
            if ([(id)item isKindOfClass:[NSMenuItem class]]) {
                NSMenuItem *mi = (NSMenuItem *)item;
                // A field's own undo manager has no title when nothing is left, and NSMenuItem throws on nil
                mi.title = (isUndo ? um.undoMenuItemTitle : um.redoMenuItemTitle) ?: (isUndo ? @"Undo" : @"Redo");
            }
            return can;
        }
        if ([(id)item isKindOfClass:[NSMenuItem class]]) {
            NSMenuItem *mi = (NSMenuItem *)item;
            mi.title = isUndo ? @"Undo" : @"Redo";
        }
        return [self drawnTextFocused];
    }
    // The app draws the text these work on. Rows can only be copied.
    if (act == @selector(cut:) || act == @selector(paste:)) return [self drawnTextFocused];
    if (act == @selector(copy:)) return [self drawnTextFocused] || [self selectedRowsText].length > 0;
    return act && [self respondsToSelector:act];
}

- (void)setGlassRegionTint:(uint32_t)regionId r:(float)r g:(float)g b:(float)b a:(float)a interactive:(BOOL)interactive {
    (void)interactive;
    NSColor *col = (a > 0.001f) ? [NSColor colorWithSRGBRed:r green:g blue:b alpha:a] : nil;
    _glassTints[@(regionId)] = col ? (id)col : (id)[NSNull null];
    for (BKGlassPoolEntry *e in _glassPool) {
        if (e.regionId != regionId || !e.view) continue;
        SEL sel = NSSelectorFromString(@"setTintColor:");
        if ([e.view respondsToSelector:sel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(e.view, sel, col);
        }
    }
}
