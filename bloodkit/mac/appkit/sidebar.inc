// ----------------------------------------------------------------------------
// Hosted Native macOS Sidebar Source List (View-Based NSOutlineView, .sourceList)
// Lives directly inside NSSplitViewController's sidebar item view so rows move in
// 120Hz lockstep during slides, inherit macOS 27 Liquid Glass vibrancy, inactive
// window dimming, hover-only disclosure chevrons, Sidebar Icon Size (Small/Medium/Large),
// arrow keys, type-select, VoiceOver AXOutline, and native right-click NSMenu.
// ----------------------------------------------------------------------------

@interface BKMacSidebarMenuEntry : NSObject
@property (nonatomic, assign) uint32_t itemId;
@property (nonatomic, assign) uint32_t flags;
@property (nonatomic, copy) NSString *title;
@end
@implementation BKMacSidebarMenuEntry
@end

@interface BKMacSidebarNode : NSObject
@property (nonatomic, assign) uint32_t itemId;
@property (nonatomic, assign) uint32_t parentId;
@property (nonatomic, assign) uint32_t kind; // BK_MSBL_ITEM_*
@property (nonatomic, assign) BOOL expanded;
@property (nonatomic, assign) BOOL collapsible;
@property (nonatomic, assign) BOOL disabled;
@property (nonatomic, assign) BOOL takesFiles; // BkMacSidebarItem.pad
@property (nonatomic, assign) BOOL hasTint;
@property (nonatomic, strong) NSColor *tintColor;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *symbol;
@property (nonatomic, strong) NSImage *picture;
@property (nonatomic, copy) NSString *badge;
@property (nonatomic, strong) NSMutableArray<BKMacSidebarNode *> *children;
@property (nonatomic, strong) NSArray<BKMacSidebarMenuEntry *> *menuItems;
@end
@implementation BKMacSidebarNode
- (instancetype)init {
    self = [super init];
    if (self) _children = [NSMutableArray array];
    return self;
}
@end

@interface BKMacSourceListCellView : NSTableCellView
@property (nonatomic, strong) NSTextField *badgeField;
@property (nonatomic, strong) NSLayoutConstraint *textLeadingWithIcon;
@property (nonatomic, strong) NSLayoutConstraint *textLeadingNoIcon;
@property (nonatomic, strong) NSLayoutConstraint *textTrailingToBadge;
@property (nonatomic, strong) NSLayoutConstraint *textTrailingToEdge;
@property (nonatomic, strong) BKPulseGridView *pulse;
@property (nonatomic, assign) BOOL bkSemibold;
- (void)bkSetSelected:(BOOL)selected;
@end
@implementation BKMacSourceListCellView
- (void)setBackgroundStyle:(NSBackgroundStyle)backgroundStyle {
    [super setBackgroundStyle:backgroundStyle];
    self.pulse.backgroundStyle = backgroundStyle;
}
/// macOS 27 sets the selected row semibold, but only in cells it made itself.
- (void)bkSetSelected:(BOOL)selected {
    if (@available(macOS 27.0, *)) {
        if (self.bkSemibold == selected) return;
        self.bkSemibold = selected;
        self.textField.font = [NSFont systemFontOfSize:self.textField.font.pointSize
                                                weight:selected ? NSFontWeightSemibold : NSFontWeightRegular];
    }
}
@end

@interface BKMacSourceListOutlineView : NSOutlineView <NSSpringLoadingDestination>
@property (nonatomic, weak) BKMacHostedSidebarManager *bkManager;
@property (nonatomic, assign) uint32_t bkSpringId; // the row that is about to open under the drag
@end

@interface BKMacHostedSidebarManager ()
- (NSMenu *)menuForOutlineEvent:(NSEvent *)event;
- (BKMacSidebarNode *)nodeForDrag:(id<NSDraggingInfo>)info;
- (BOOL)showsNode:(BKMacSidebarNode *)node;
- (void)userPicksNode:(BKMacSidebarNode *)node;
@end

@implementation BKMacSourceListOutlineView
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    [self sizeLastColumnToFit];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    if (self.bkManager) {
        NSMenu *m = [self.bkManager menuForOutlineEvent:event];
        if (m) return m;
    }
    return [super menuForEvent:event];
}

// Files held over a row for a while open its page, to be dropped there, as folders do in Finder
- (NSSpringLoadingOptions)springLoadingUpdated:(id<NSDraggingInfo>)info {
    BKMacSidebarNode *node = [self.bkManager nodeForDrag:info];
    if (node && [self.bkManager showsNode:node]) node = nil;
    if (node.itemId != self.bkSpringId) {
        self.bkSpringId = node.itemId;
        [info resetSpringLoading]; // the wait begins anew with each row
    }
    return node ? NSSpringLoadingEnabled : NSSpringLoadingDisabled;
}
- (NSSpringLoadingOptions)springLoadingEntered:(id<NSDraggingInfo>)info {
    BKMacSidebarNode *node = [self.bkManager nodeForDrag:info];
    if (node && [self.bkManager showsNode:node]) node = nil;
    self.bkSpringId = node.itemId;
    return node ? NSSpringLoadingEnabled : NSSpringLoadingDisabled;
}
- (void)springLoadingExited:(id<NSDraggingInfo>)info { (void)info; self.bkSpringId = 0u; }
- (void)springLoadingActivated:(BOOL)activated draggingInfo:(id<NSDraggingInfo>)info {
    BKMacSidebarNode *node = activated ? [self.bkManager nodeForDrag:info] : nil;
    if (node) [self.bkManager userPicksNode:node];
}
- (void)springLoadingHighlightChanged:(id<NSDraggingInfo>)info { (void)info; } // the outline view already marks the row
@end

@implementation BKMacHostedSidebarManager {
    uint64_t _handle;
    __weak BKCanvasView *_canvas;
    BOOL _active;
    float _bottomInset;
    NSScrollView *_scrollView;
    BKMacSourceListOutlineView *_outlineView;
    NSLayoutConstraint *_bottomConstraint;
    __weak NSView *_attachedHost;

    NSMutableArray<BKMacSidebarNode *> *_roots;
    NSMutableDictionary<NSNumber *, BKMacSidebarNode *> *_byId;
    NSMutableDictionary<NSNumber *, NSNumber *> *_expandedState;

    // Pictures of the rows, by texture id. Only those in use are kept, because ids are used again.
    NSMutableDictionary<NSNumber *, NSImage *> *_pictures;

    BOOL _suppressSelection;
    BOOL _suppressExpand;
    uint32_t _liveSelectedId;
    uint32_t _lastAppSelectedId;
    BOOL _dirtySelected;
    BOOL _dirtyToggled;
    uint32_t _lastToggledId;
    BOOL _lastToggledExpanded;
    BOOL _dirtyMenu;
    uint32_t _lastMenuItemId;
    uint32_t _lastMenuRowId;

    NSData *_lastCfgBytes;
    NSData *_lastItemBytes;
    NSData *_lastMenuBytes;
    NSData *_lastStrBytes;
}

- (instancetype)initWithHandle:(uint64_t)handle canvas:(BKCanvasView *)canvas {
    self = [super init];
    if (!self) return nil;
    _handle = handle;
    _canvas = canvas;
    _roots = [NSMutableArray array];
    _byId = [NSMutableDictionary dictionary];
    _expandedState = [NSMutableDictionary dictionary];
    _pictures = [NSMutableDictionary dictionary];
    return self;
}

- (BOOL)active { return _active; }
- (NSOutlineView *)outlineView { return _outlineView; }

- (void)invalidateSyncCache {
    _lastCfgBytes = nil;
    _lastItemBytes = nil;
    _lastMenuBytes = nil;
    _lastStrBytes = nil;
}

- (void)shutdown {
    _active = NO;
    if (_outlineView) {
        _outlineView.dataSource = nil;
        _outlineView.delegate = nil;
        _outlineView.bkManager = nil;
    }
    if (_scrollView) {
        [_scrollView removeFromSuperview];
        _scrollView = nil;
    }
    _outlineView = nil;
    _bottomConstraint = nil;
    _attachedHost = nil;
    [_roots removeAllObjects];
    [_byId removeAllObjects];
    [_expandedState removeAllObjects];
    [_pictures removeAllObjects];
    [self invalidateSyncCache];
}

// A texture as a 20 pt picture with rounded corners, the way source lists show artwork.
- (NSImage *)pictureOfTexture:(uint32_t)texId {
    BkWindowSlot *slot = bk_slot_get(_handle);
    if (!slot || !slot->metal || texId == 0u) return nil;
    CGImageRef cg = bk_metal_texture_copy_cgimage(slot->metal, texId, 512u);
    if (!cg) return nil;
    const CGFloat side = 20.0;
    NSImage *whole = [[NSImage alloc] initWithCGImage:cg size:NSZeroSize];
    CGImageRelease(cg);
    NSImage *img = [NSImage imageWithSize:NSMakeSize(side, side) flipped:NO drawingHandler:^BOOL(NSRect r) {
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:4.5 yRadius:4.5] addClip];
        CGFloat k = fmax(r.size.width / fmax(whole.size.width, 1.0), r.size.height / fmax(whole.size.height, 1.0));
        NSSize s = NSMakeSize(whole.size.width * k, whole.size.height * k);
        [whole drawInRect:NSMakeRect(NSMidX(r) - s.width * 0.5, NSMidY(r) - s.height * 0.5, s.width, s.height)
                 fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
        return YES;
    }];
    img.template = NO;
    return img;
}

- (void)pushEvent:(uint32_t)kind a:(uint32_t)a b:(uint32_t)b c:(uint32_t)c {
    BkWindowSlot *slot = bk_slot_get(_handle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = kind;
    ev.a = a;
    ev.b = b;
    ev.c = c;
    bk_slot_push_event(slot, ev);
    if (_canvas) [_canvas requestDisplayLinkWake:YES];
}

- (void)ensureViewsAttached {
    BKMacHostedSplitManager *sm = _canvas ? (BKMacHostedSplitManager *)[_canvas performSelector:@selector(splitManager)] : nil;
    NSView *host = (sm && sm.active && sm.hasSidebar) ? sm.sidebarContainerView : nil;
    if (!host) return;

    if (!_scrollView) {
        NSScrollView *sv = [[NSScrollView alloc] initWithFrame:host.bounds];
        sv.translatesAutoresizingMaskIntoConstraints = NO;
        sv.drawsBackground = NO;
        sv.borderType = NSNoBorder;
        sv.hasVerticalScroller = YES;
        sv.hasHorizontalScroller = NO;
        sv.autohidesScrollers = YES;
        sv.automaticallyAdjustsContentInsets = YES;

        BKMacSourceListOutlineView *ov = [[BKMacSourceListOutlineView alloc] initWithFrame:host.bounds];
        ov.bkManager = self;
        ov.style = NSTableViewStyleSourceList;
        ov.rowSizeStyle = NSTableViewRowSizeStyleDefault;
        ov.floatsGroupRows = YES;
        ov.headerView = nil;
        // Empty while the app shows a page no row stands for. A click beside the rows can't empty it.
        ov.allowsEmptySelection = YES;
        ov.allowsMultipleSelection = NO;
        ov.allowsTypeSelect = YES;
        ov.usesAutomaticRowHeights = NO;
        ov.backgroundColor = [NSColor clearColor];
        ov.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
        ov.indentationPerLevel = 13.0;
        ov.dataSource = self;
        ov.delegate = self;
        [ov registerForDraggedTypes:@[NSPasteboardTypeFileURL]];

        NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"BKSourceListCol"];
        col.editable = NO;
        col.resizingMask = NSTableColumnAutoresizingMask;
        [ov addTableColumn:col];
        ov.outlineTableColumn = col;

        sv.documentView = ov;
        _scrollView = sv;
        _outlineView = ov;
    }

    if (_attachedHost != host || _scrollView.superview != host) {
        if (_scrollView.superview) [_scrollView removeFromSuperview];
        [host addSubview:_scrollView];
        _bottomConstraint = [_scrollView.bottomAnchor constraintEqualToAnchor:host.bottomAnchor constant:-(CGFloat)_bottomInset];
        [NSLayoutConstraint activateConstraints:@[
            [_scrollView.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
            [_scrollView.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
            [_scrollView.topAnchor constraintEqualToAnchor:host.topAnchor],
            _bottomConstraint,
        ]];
        _attachedHost = host;
    }
}

- (void)takeKeys {
    if (_outlineView.window && _outlineView.acceptsFirstResponder) [_outlineView.window makeFirstResponder:_outlineView];
}

- (void)reattachToSplitManager {
    if (!_active) return;
    [self ensureViewsAttached];
}

- (void)configureCellView:(BKMacSourceListCellView *)cell forNode:(BKMacSidebarNode *)node {
    if (!cell || !node) return;
    if (node.kind == BK_MSBL_ITEM_SECTION) {
        if (![cell.textField.stringValue isEqualToString:(node.label ?: @"")]) {
            cell.textField.stringValue = node.label ?: @"";
        }
        return;
    }

    if (![cell.textField.stringValue isEqualToString:(node.label ?: @"")]) {
        cell.textField.stringValue = node.label ?: @"";
    }
    cell.textField.textColor = node.disabled ? [NSColor tertiaryLabelColor] : [NSColor labelColor];
    NSInteger row = [_outlineView rowForItem:node];
    [cell bkSetSelected:row >= 0 && [_outlineView isRowSelected:row]];

    BOOL hasIcon = NO;
    BOOL works = (node.kind != BK_MSBL_ITEM_SECTION) && [node.symbol isEqualToString:@"bk.working"] && !node.picture;
    if (works) {
        if (!cell.pulse) {
            BKPulseGridView *pg = [[BKPulseGridView alloc] initWithFrame:NSMakeRect(0, 0, 16.0, 16.0)];
            pg.translatesAutoresizingMaskIntoConstraints = NO;
            [cell addSubview:pg];
            [NSLayoutConstraint activateConstraints:@[
                [pg.centerXAnchor constraintEqualToAnchor:cell.imageView.centerXAnchor],
                [pg.centerYAnchor constraintEqualToAnchor:cell.imageView.centerYAnchor],
                [pg.widthAnchor constraintEqualToConstant:16.0],
                [pg.heightAnchor constraintEqualToConstant:16.0],
            ]];
            cell.pulse = pg;
        }
        cell.pulse.hidden = NO;
        cell.pulse.accessibilityLabel = node.label.length > 0u ? node.label : @"Working";
        cell.pulse.backgroundStyle = cell.backgroundStyle;
        cell.pulse.bkOccluded = NO;
        [cell.pulse bkRefreshAnimationState];
        cell.imageView.image = nil;
        cell.imageView.contentTintColor = nil;
        hasIcon = YES;
    } else {
        if (cell.pulse) {
            cell.pulse.hidden = YES;
            cell.pulse.bkOccluded = YES;
        }
        if (node.kind == BK_MSBL_ITEM_TAG) {
        NSImage *dot = [NSImage imageWithSystemSymbolName:@"circle.fill" accessibilityDescription:nil];
        if (dot) {
            NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration configurationWithPointSize:9.0 weight:NSFontWeightRegular];
            cell.imageView.image = [dot imageWithSymbolConfiguration:cfg] ?: dot;
            cell.imageView.contentTintColor = node.hasTint ? node.tintColor : [NSColor controlAccentColor];
            hasIcon = YES;
        }
    } else if (node.picture) {
        cell.imageView.image = node.picture;
        cell.imageView.contentTintColor = nil;
        hasIcon = YES;
    } else if (node.symbol.length > 0) {
        NSImage *img = [NSImage imageWithSystemSymbolName:node.symbol accessibilityDescription:nil];
        if (img) {
            cell.imageView.image = img;
            // Leaving contentTintColor = nil inherits AppKit's automatic source-list accent tint,
            // inactive-window dimming, and dark inactive selected-pill legibility!
            cell.imageView.contentTintColor = node.hasTint ? node.tintColor : nil;
            hasIcon = YES;
        }
    }
    }
    if (!hasIcon) {
        cell.imageView.image = nil;
        cell.imageView.contentTintColor = nil;
    }
    cell.imageView.hidden = !hasIcon;
    cell.textLeadingWithIcon.active = hasIcon;
    cell.textLeadingNoIcon.active = !hasIcon;

    BOOL hasBadge = (node.badge.length > 0);
    if (cell.badgeField) {
        cell.badgeField.hidden = !hasBadge;
        if (hasBadge && ![cell.badgeField.stringValue isEqualToString:node.badge]) {
            cell.badgeField.stringValue = node.badge;
        }
        cell.textTrailingToBadge.active = hasBadge;
        cell.textTrailingToEdge.active = !hasBadge;
    }
}

- (void)applySelectionId:(uint32_t)selId {
    if (!_outlineView) return;
    if (selId == 0u) {
        if (_outlineView.selectedRow >= 0) {
            _suppressSelection = YES;
            [_outlineView deselectAll:nil];
            _suppressSelection = NO;
        }
        _liveSelectedId = 0u;
        return;
    }
    BKMacSidebarNode *target = _byId[@(selId)];
    if (!target || target.kind == BK_MSBL_ITEM_SECTION) return;
    NSInteger row = [_outlineView rowForItem:target];
    if (row >= 0 && _outlineView.selectedRow != row) {
        _suppressSelection = YES;
        [_outlineView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
        _suppressSelection = NO;
    }
    _liveSelectedId = selId;
}

- (void)syncSidebar:(const BkMacSidebarConfig *)cfg
              items:(const BkMacSidebarItem *)items itemCount:(size_t)itemCount
          menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
            strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    BkWindowSlot *slot = bk_slot_get(_handle);
    if (!slot || !slot->window || !slot->canvas || slot->is_headless || !cfg) return;

    size_t cfgBytes = sizeof(BkMacSidebarConfig);
    size_t itBytes = itemCount * sizeof(BkMacSidebarItem);
    size_t mnBytes = menuItemCount * sizeof(BkContextMenuItem);
    if (bk_bytes_match_data(_lastCfgBytes, cfg, cfgBytes) &&
        bk_bytes_match_data(_lastItemBytes, items, itBytes) &&
        bk_bytes_match_data(_lastMenuBytes, menuItems, mnBytes) &&
        bk_bytes_match_data(_lastStrBytes, strings, stringsLen)) {
        return;
    }
    _lastCfgBytes = bk_copy_bytes_data(cfg, cfgBytes);
    _lastItemBytes = bk_copy_bytes_data(items, itBytes);
    _lastMenuBytes = bk_copy_bytes_data(menuItems, mnBytes);
    _lastStrBytes = bk_copy_bytes_data(strings, stringsLen);

    BOOL enabled = (cfg->flags & BK_MSBL_ENABLED) != 0u;
    if (!enabled) {
        _active = NO;
        if (_scrollView) _scrollView.hidden = YES;
        return;
    }

    BKMacHostedSplitManager *sm = _canvas ? (BKMacHostedSplitManager *)[_canvas performSelector:@selector(splitManager)] : nil;
    if (!sm || !sm.active || !sm.hasSidebar || !sm.sidebarContainerView) {
        _active = NO;
        return;
    }

    _active = YES;
    _bottomInset = (cfg->bottom_inset > 0.0f) ? cfg->bottom_inset : 0.0f;
    [self ensureViewsAttached];
    if (!_scrollView || !_outlineView) {
        _active = NO;
        return;
    }
    if (_scrollView.hidden) _scrollView.hidden = NO;
    BOOL keepFocus = (cfg->flags & BK_MSBL_KEEP_FOCUS) != 0u;
    if (_outlineView.refusesFirstResponder != keepFocus) _outlineView.refusesFirstResponder = keepFocus;
    if (_bottomConstraint && fabs(_bottomConstraint.constant - (-(CGFloat)_bottomInset)) > 0.5) {
        _bottomConstraint.constant = -(CGFloat)_bottomInset;
    }

    // Build incoming structural order to detect structure-unchanged fast path
    NSMutableArray<NSNumber *> *oldOrder = [NSMutableArray arrayWithCapacity:_byId.count];
    for (BKMacSidebarNode *r in _roots) {
        [oldOrder addObject:@(r.itemId)];
        for (BKMacSidebarNode *c in r.children) {
            [oldOrder addObject:@(c.itemId)];
        }
    }

    NSMutableArray<BKMacSidebarNode *> *newRoots = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, BKMacSidebarNode *> *newById = [NSMutableDictionary dictionaryWithCapacity:itemCount];
    NSMutableArray<NSNumber *> *newOrder = [NSMutableArray arrayWithCapacity:itemCount];
    BOOL structureMatches = (oldOrder.count == itemCount);
    NSMutableDictionary<NSNumber *, NSImage *> *pictures = [NSMutableDictionary dictionary];

    for (size_t i = 0; i < itemCount; i++) {
        const BkMacSidebarItem *d = &items[i];
        NSNumber *key = @(d->item_id);
        BKMacSidebarNode *existing = _byId[key];
        BKMacSidebarNode *node = existing ?: [[BKMacSidebarNode alloc] init];
        if (!existing || node.parentId != d->parent_id || node.kind != d->kind) {
            structureMatches = NO;
        }
        node.itemId = d->item_id;
        node.parentId = d->parent_id;
        node.kind = d->kind;
        node.collapsible = (d->flags & BK_MSBL_IFLAG_COLLAPSIBLE) != 0u;
        node.disabled = (d->flags & BK_MSBL_IFLAG_DISABLED) != 0u;
        node.takesFiles = d->pad != 0u;
        node.hasTint = (d->flags & BK_MSBL_IFLAG_HAS_TINT) != 0u && d->tint_a > 0.01f;
        node.tintColor = node.hasTint
            ? [NSColor colorWithSRGBRed:d->tint_r green:d->tint_g blue:d->tint_b alpha:d->tint_a]
            : nil;
        node.label = bk_utf8_slice(strings, stringsLen, d->label_off, d->label_len);
        node.symbol = bk_utf8_slice(strings, stringsLen, d->symbol_off, d->symbol_len);
        node.picture = nil;
        if (d->image_tex != 0u) {
            NSNumber *tex = @(d->image_tex);
            node.picture = pictures[tex] ?: _pictures[tex] ?: [self pictureOfTexture:d->image_tex];
            if (node.picture) pictures[tex] = node.picture;
        }
        node.badge = ((d->flags & BK_MSBL_IFLAG_HAS_BADGE) != 0u)
            ? bk_utf8_slice(strings, stringsLen, d->badge_off, d->badge_len)
            : @"";

        // Preserve user's live expanded/collapsed state for existing sections
        if (d->kind == BK_MSBL_ITEM_SECTION) {
            NSNumber *prevExp = _expandedState[key];
            if (prevExp) {
                node.expanded = prevExp.boolValue;
            } else {
                node.expanded = (d->flags & BK_MSBL_IFLAG_EXPANDED) != 0u;
                _expandedState[key] = @(node.expanded);
            }
        }

        // Snapshot per-item context menu slice
        if (d->menu_count > 0 && menuItems && (size_t)d->menu_off + d->menu_count <= menuItemCount) {
            NSMutableArray<BKMacSidebarMenuEntry *> *marr = [NSMutableArray arrayWithCapacity:d->menu_count];
            for (uint32_t mi = 0; mi < d->menu_count; mi++) {
                const BkContextMenuItem *cm = &menuItems[d->menu_off + mi];
                BKMacSidebarMenuEntry *me = [[BKMacSidebarMenuEntry alloc] init];
                me.itemId = cm->item_id;
                me.flags = cm->flags;
                me.title = bk_utf8_slice(strings, stringsLen, cm->title_off, cm->title_len);
                [marr addObject:me];
            }
            node.menuItems = marr;
        } else {
            node.menuItems = nil;
        }

        [node.children removeAllObjects];
        newById[key] = node;
    }

    for (size_t i = 0; i < itemCount; i++) {
        const BkMacSidebarItem *d = &items[i];
        BKMacSidebarNode *node = newById[@(d->item_id)];
        if (!node) continue;
        if (d->parent_id != 0u) {
            BKMacSidebarNode *par = newById[@(d->parent_id)];
            if (par && par.kind == BK_MSBL_ITEM_SECTION) {
                [par.children addObject:node];
                continue;
            }
        }
        [newRoots addObject:node];
    }

    for (BKMacSidebarNode *r in newRoots) {
        [newOrder addObject:@(r.itemId)];
        for (BKMacSidebarNode *c in r.children) {
            [newOrder addObject:@(c.itemId)];
        }
    }
    if (structureMatches && ![oldOrder isEqualToArray:newOrder]) {
        structureMatches = NO;
    }

    _roots = newRoots;
    _byId = newById;
    _pictures = pictures;

    if (structureMatches && _outlineView.numberOfRows > 0) {
        // Structure unchanged: update visible cells in place without disturbing scroll, hover, or animations!
        NSRange visRows = [_outlineView rowsInRect:_outlineView.visibleRect];
        for (NSUInteger r = visRows.location; r < NSMaxRange(visRows); r++) {
            id item = [_outlineView itemAtRow:(NSInteger)r];
            if (![item isKindOfClass:[BKMacSidebarNode class]]) continue;
            NSView *v = [_outlineView viewAtColumn:0 row:(NSInteger)r makeIfNecessary:NO];
            if ([v isKindOfClass:[BKMacSourceListCellView class]]) {
                [self configureCellView:(BKMacSourceListCellView *)v forNode:(BKMacSidebarNode *)item];
            }
        }
    } else {
        _suppressSelection = YES;
        _suppressExpand = YES;
        [_outlineView reloadData];
        for (BKMacSidebarNode *r in _roots) {
            if (r.kind == BK_MSBL_ITEM_SECTION) {
                if (r.expanded || !r.collapsible) {
                    [_outlineView expandItem:r];
                } else {
                    [_outlineView collapseItem:r];
                }
            }
        }
        _suppressExpand = NO;
        _suppressSelection = NO;
    }

    BOOL hasSel = (cfg->flags & BK_MSBL_HAS_SELECTION) != 0u;
    BOOL forceSel = (cfg->flags & BK_MSBL_FORCE_SELECTION) != 0u;
    BOOL appChangedSel = forceSel || (cfg->selected_id != _lastAppSelectedId) || !structureMatches;
    _lastAppSelectedId = cfg->selected_id;
    // The person may have picked another row since the app read the last one. That newer choice is on its way to the app,
    // so the app's older answer must not undo it.
    if (_dirtySelected && !forceSel && _byId[@(_liveSelectedId)]) {
        if (!structureMatches) [self applySelectionId:_liveSelectedId];
    } else if (appChangedSel) {
        _dirtySelected = NO;
        [self applySelectionId:(hasSel ? cfg->selected_id : 0u)];
    }
}

- (void)poll:(BkMacSidebarPoll *)outPoll {
    if (!outPoll) return;
    memset(outPoll, 0, sizeof(BkMacSidebarPoll));
    if (!_active) return;
    uint32_t fl = BK_MSBL_POLL_ACTIVE;
    if (_dirtySelected) {
        fl |= BK_MSBL_POLL_SELECTED;
        outPoll->selected_id = _liveSelectedId;
        _dirtySelected = NO;
        BkWindowSlot *slot = bk_slot_get(_handle);
        // Files dropped on that row were waiting for the app to go there
        if (slot && slot->pending_drops.count > 0u) [self pushEvent:BK_EV_WAKE a:0u b:0u c:0u];
    }
    if (_dirtyToggled) {
        fl |= BK_MSBL_POLL_TOGGLED;
        outPoll->toggled_id = _lastToggledId;
        outPoll->toggled_expanded = _lastToggledExpanded ? 1u : 0u;
        _dirtyToggled = NO;
    }
    if (_dirtyMenu) {
        fl |= BK_MSBL_POLL_MENU;
        outPoll->menu_item_id = _lastMenuItemId;
        outPoll->menu_row_id = _lastMenuRowId;
        _dirtyMenu = NO;
    }
    outPoll->flags = fl;
}

- (BOOL)isPointInSidebarOutline:(NSPoint)localPt {
    if (!_active || !_scrollView || _scrollView.hidden || !_canvas) return NO;
    BKMacHostedSplitManager *sm = (BKMacHostedSplitManager *)[_canvas performSelector:@selector(splitManager)];
    if (!sm || !sm.active || sm.sidebarCollapsed || sm.covered) return NO;
    NSRect svInCanvas = [_canvas convertRect:_scrollView.bounds fromView:_scrollView];
    return NSPointInRect(localPt, svInCanvas);
}

// --- Context Menu ---

- (void)onSidebarMenuItemAction:(NSMenuItem *)sender {
    uint32_t mid = (uint32_t)sender.tag;
    uint32_t rid = [sender.representedObject isKindOfClass:[NSNumber class]]
        ? ((NSNumber *)sender.representedObject).unsignedIntValue : 0u;
    _lastMenuItemId = mid;
    _lastMenuRowId = rid;
    _dirtyMenu = YES;
    [self invalidateSyncCache];
    [self pushEvent:BK_EV_MENU_ACTION a:mid b:rid c:1u];
}

- (NSMenu *)menuForOutlineEvent:(NSEvent *)event {
    if (!_outlineView || !event) return nil;
    NSPoint pt = [_outlineView convertPoint:event.locationInWindow fromView:nil];
    NSInteger row = [_outlineView rowAtPoint:pt];
    if (row < 0) return nil;
    id item = [_outlineView itemAtRow:row];
    if (![item isKindOfClass:[BKMacSidebarNode class]]) return nil;
    BKMacSidebarNode *node = (BKMacSidebarNode *)item;
    if (node.menuItems.count == 0) return nil;

    NSMenu *root = [[NSMenu alloc] initWithTitle:node.label ?: @""];
    root.autoenablesItems = NO;
    NSMutableArray<NSMenu *> *stack = [NSMutableArray arrayWithObject:root];
    for (BKMacSidebarMenuEntry *me in node.menuItems) {
        if (me.flags & 64u) {
            if (stack.count > 1) [stack removeLastObject];
            continue;
        }
        NSMenu *cur = stack.lastObject;
        if (me.flags & 1u) {
            [cur addItem:[NSMenuItem separatorItem]];
            continue;
        }
        NSString *raw = me.title ?: @"";
        NSString *t = raw;
        NSString *sym = nil;
        NSRange tab = [raw rangeOfString:@"\t"];
        if (tab.location != NSNotFound) {
            t = [raw substringToIndex:tab.location];
            sym = [raw substringFromIndex:tab.location + 1];
        }
        if (me.flags & 32u) {
            NSMenuItem *si = [[NSMenuItem alloc] initWithTitle:t action:nil keyEquivalent:@""];
            if (sym.length > 0) si.image = [NSImage imageWithSystemSymbolName:sym accessibilityDescription:nil];
            NSMenu *sub = [[NSMenu alloc] initWithTitle:t];
            sub.autoenablesItems = NO;
            si.submenu = sub;
            [cur addItem:si];
            [stack addObject:sub];
            continue;
        }
        NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:t action:@selector(onSidebarMenuItemAction:) keyEquivalent:@""];
        mi.target = self;
        mi.tag = (NSInteger)me.itemId;
        mi.representedObject = @(node.itemId);
        mi.enabled = ((me.flags & 2u) == 0u);
        if (me.flags & 4u) mi.state = NSControlStateValueOn;
        if (sym.length > 0) mi.image = [NSImage imageWithSystemSymbolName:sym accessibilityDescription:nil];
        [cur addItem:mi];
    }
    return root;
}

// --- NSOutlineViewDataSource ---

- (NSInteger)outlineView:(NSOutlineView *)outlineView numberOfChildrenOfItem:(id)item {
    (void)outlineView;
    if (!item) return (NSInteger)_roots.count;
    if ([item isKindOfClass:[BKMacSidebarNode class]]) {
        return (NSInteger)((BKMacSidebarNode *)item).children.count;
    }
    return 0;
}

- (id)outlineView:(NSOutlineView *)outlineView child:(NSInteger)index ofItem:(id)item {
    (void)outlineView;
    if (!item) return _roots[(NSUInteger)index];
    return ((BKMacSidebarNode *)item).children[(NSUInteger)index];
}

- (BOOL)outlineView:(NSOutlineView *)outlineView isItemExpandable:(id)item {
    (void)outlineView;
    if ([item isKindOfClass:[BKMacSidebarNode class]]) {
        BKMacSidebarNode *n = (BKMacSidebarNode *)item;
        return (n.kind == BK_MSBL_ITEM_SECTION) && n.children.count > 0;
    }
    return NO;
}

// --- Files dropped on a row ---

- (BOOL)hasNewSelection { return _active && _dirtySelected; }

/// The row under a drag that takes what is dragged.
- (BKMacSidebarNode *)nodeForDrag:(id<NSDraggingInfo>)info {
    if (!_active || !_outlineView) return nil;
    NSInteger row = [_outlineView rowAtPoint:[_outlineView convertPoint:info.draggingLocation fromView:nil]];
    BKMacSidebarNode *node = row >= 0 ? [_outlineView itemAtRow:row] : nil;
    if (![node isKindOfClass:[BKMacSidebarNode class]] || node.kind == BK_MSBL_ITEM_SECTION || node.disabled || !node.takesFiles) return nil;
    return [info.draggingPasteboard canReadObjectForClasses:@[[NSURL class]] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }] ? node : nil;
}

- (BOOL)showsNode:(BKMacSidebarNode *)node { return node.itemId == _liveSelectedId; }

/// As a click on it does.
- (void)userPicksNode:(BKMacSidebarNode *)node {
    if (!_byId[@(node.itemId)] || [self showsNode:node]) return;
    [self applySelectionId:node.itemId];
    _dirtySelected = YES;
    [self invalidateSyncCache];
    [self pushEvent:BK_EV_WAKE a:0u b:0u c:0u];
}

- (NSDragOperation)outlineView:(NSOutlineView *)outlineView validateDrop:(id<NSDraggingInfo>)info
                  proposedItem:(id)item proposedChildIndex:(NSInteger)index {
    (void)item; (void)index;
    BKMacSidebarNode *node = [self nodeForDrag:info];
    if (!node) return NSDragOperationNone;
    [outlineView setDropItem:node dropChildIndex:NSOutlineViewDropOnItemIndex]; // on the row, never between two
    return NSDragOperationCopy;
}

- (BOOL)outlineView:(NSOutlineView *)outlineView acceptDrop:(id<NSDraggingInfo>)info item:(id)item childIndex:(NSInteger)index {
    (void)outlineView; (void)index;
    BKMacSidebarNode *node = [item isKindOfClass:[BKMacSidebarNode class]] ? item : [self nodeForDrag:info];
    if (!node || !node.takesFiles) return NO;
    NSArray<NSURL *> *urls = [info.draggingPasteboard readObjectsForClasses:@[[NSURL class]] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }];
    NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:urls.count];
    for (NSURL *url in urls) if (url.path.length > 0u) [paths addObject:url.path];
    if (paths.count == 0u) return NO;
    [self userPicksNode:node]; // the page the files are for
    bk_queue_dropped_paths(bk_slot_get(_handle), paths, node.itemId);
    return YES;
}

// --- NSOutlineViewDelegate ---

- (BOOL)outlineView:(NSOutlineView *)outlineView isGroupItem:(id)item {
    (void)outlineView;
    if ([item isKindOfClass:[BKMacSidebarNode class]]) {
        return ((BKMacSidebarNode *)item).kind == BK_MSBL_ITEM_SECTION;
    }
    return NO;
}

- (BOOL)outlineView:(NSOutlineView *)outlineView shouldShowOutlineCellForItem:(id)item {
    (void)outlineView;
    if ([item isKindOfClass:[BKMacSidebarNode class]]) {
        BKMacSidebarNode *n = (BKMacSidebarNode *)item;
        return (n.kind == BK_MSBL_ITEM_SECTION) && n.collapsible;
    }
    return NO;
}

// NSOutlineView folds a group on a click on its heading, also when the heading shows no chevron
- (BOOL)outlineView:(NSOutlineView *)outlineView shouldCollapseItem:(id)item {
    (void)outlineView;
    return ![item isKindOfClass:[BKMacSidebarNode class]] || ((BKMacSidebarNode *)item).collapsible;
}

- (BOOL)outlineView:(NSOutlineView *)outlineView shouldSelectItem:(id)item {
    (void)outlineView;
    if ([item isKindOfClass:[BKMacSidebarNode class]]) {
        BKMacSidebarNode *n = (BKMacSidebarNode *)item;
        return (n.kind != BK_MSBL_ITEM_SECTION) && !n.disabled;
    }
    return NO;
}

- (NSIndexSet *)outlineView:(NSOutlineView *)outlineView selectionIndexesForProposedSelection:(NSIndexSet *)proposed {
    if (proposed.count == 0) return outlineView.selectedRowIndexes;
    id item = [outlineView itemAtRow:(NSInteger)proposed.firstIndex];
    return [self outlineView:outlineView shouldSelectItem:item] ? proposed : outlineView.selectedRowIndexes;
}

- (NSString *)outlineView:(NSOutlineView *)outlineView typeSelectStringForTableColumn:(NSTableColumn *)tableColumn item:(id)item {
    (void)outlineView; (void)tableColumn;
    if ([item isKindOfClass:[BKMacSidebarNode class]]) {
        BKMacSidebarNode *n = (BKMacSidebarNode *)item;
        if (n.kind != BK_MSBL_ITEM_SECTION && !n.disabled) return n.label;
    }
    return nil;
}

- (NSView *)outlineView:(NSOutlineView *)outlineView viewForTableColumn:(NSTableColumn *)tableColumn item:(id)item {
    (void)tableColumn;
    if (![item isKindOfClass:[BKMacSidebarNode class]]) return nil;
    BKMacSidebarNode *node = (BKMacSidebarNode *)item;

    if (node.kind == BK_MSBL_ITEM_SECTION) {
        NSUserInterfaceItemIdentifier hid = @"BKSourceListHeaderCell";
        BKMacSourceListCellView *cell = [outlineView makeViewWithIdentifier:hid owner:self];
        if (!cell) {
            cell = [[BKMacSourceListCellView alloc] initWithFrame:NSMakeRect(0, 0, 200, 22)];
            cell.identifier = hid;
            NSTextField *tf = [NSTextField labelWithString:@""];
            tf.translatesAutoresizingMaskIntoConstraints = NO;
            tf.lineBreakMode = NSLineBreakByTruncatingTail;
            tf.font = [NSFont systemFontOfSize:11.0 weight:NSFontWeightSemibold];
            tf.textColor = [NSColor secondaryLabelColor];
            NSAccessibilityRole headingRole = @"AXHeading";
            if (@available(macOS 26.0, *)) {
                headingRole = NSAccessibilityHeadingRole;
            }
            tf.accessibilityRole = headingRole;
            tf.cell.accessibilityRole = headingRole;
            [cell addSubview:tf];
            cell.textField = tf;
            [NSLayoutConstraint activateConstraints:@[
                [tf.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor],
                [tf.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-4.0],
                [tf.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
            ]];
        }
        [self configureCellView:cell forNode:node];
        return cell;
    }

    NSUserInterfaceItemIdentifier rid = @"BKSourceListRowCell";
    BKMacSourceListCellView *cell = [outlineView makeViewWithIdentifier:rid owner:self];
    if (!cell) {
        cell = [[BKMacSourceListCellView alloc] initWithFrame:NSMakeRect(0, 0, 200, 32)];
        cell.identifier = rid;

        NSImageView *iv = [[NSImageView alloc] initWithFrame:NSZeroRect];
        iv.translatesAutoresizingMaskIntoConstraints = NO;
        iv.imageScaling = NSImageScaleNone;
        iv.accessibilityElement = NO;
        iv.cell.accessibilityElement = NO;
        [iv setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [iv setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [cell addSubview:iv];
        cell.imageView = iv;

        NSTextField *tf = [NSTextField labelWithString:@""];
        tf.translatesAutoresizingMaskIntoConstraints = NO;
        tf.lineBreakMode = NSLineBreakByTruncatingTail;
        tf.maximumNumberOfLines = 1;
        [tf setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [cell addSubview:tf];
        cell.textField = tf;

        NSTextField *bf = [NSTextField labelWithString:@""];
        bf.translatesAutoresizingMaskIntoConstraints = NO;
        bf.alignment = NSTextAlignmentRight;
        bf.font = [NSFont monospacedDigitSystemFontOfSize:11.0 weight:NSFontWeightMedium];
        bf.textColor = [NSColor secondaryLabelColor];
        bf.hidden = YES;
        [bf setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [bf setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [cell addSubview:bf];
        cell.badgeField = bf;

        cell.textLeadingWithIcon = [tf.leadingAnchor constraintEqualToAnchor:iv.trailingAnchor constant:5.0];
        cell.textLeadingNoIcon = [tf.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:6.0];
        cell.textTrailingToBadge = [tf.trailingAnchor constraintLessThanOrEqualToAnchor:bf.leadingAnchor constant:-6.0];
        cell.textTrailingToEdge = [tf.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-4.0];

        [NSLayoutConstraint activateConstraints:@[
            [iv.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor],
            [iv.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
            [iv.widthAnchor constraintEqualToConstant:25.0],
            [tf.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
            cell.textLeadingWithIcon,
            cell.textTrailingToEdge,
            [bf.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor],
            [bf.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
        ]];
    }
    [self configureCellView:cell forNode:node];
    return cell;
}

- (void)outlineViewSelectionDidChange:(NSNotification *)notification {
    (void)notification;
    [_outlineView enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rowView, NSInteger row) {
        BKMacSourceListCellView *cell = [rowView viewAtColumn:0];
        id item = [self->_outlineView itemAtRow:row];
        if (![cell isKindOfClass:[BKMacSourceListCellView class]] || ![item isKindOfClass:[BKMacSidebarNode class]]) return;
        if (((BKMacSidebarNode *)item).kind != BK_MSBL_ITEM_SECTION) [cell bkSetSelected:[self->_outlineView isRowSelected:row]];
    }];
    if (_suppressSelection || !_outlineView) return;
    NSInteger row = _outlineView.selectedRow;
    if (row < 0) return;
    id item = [_outlineView itemAtRow:row];
    if (![item isKindOfClass:[BKMacSidebarNode class]]) return;
    BKMacSidebarNode *node = (BKMacSidebarNode *)item;
    if (node.kind == BK_MSBL_ITEM_SECTION) return;
    _liveSelectedId = node.itemId;
    _dirtySelected = YES;
    [self invalidateSyncCache];
    [self pushEvent:BK_EV_WAKE a:0u b:0u c:0u]; // the app polls it
}

- (void)outlineViewItemDidExpand:(NSNotification *)notification {
    if (_suppressExpand) return;
    id item = notification.userInfo[@"NSObject"];
    if (![item isKindOfClass:[BKMacSidebarNode class]]) return;
    BKMacSidebarNode *node = (BKMacSidebarNode *)item;
    node.expanded = YES;
    _expandedState[@(node.itemId)] = @YES;
    _lastToggledId = node.itemId;
    _lastToggledExpanded = YES;
    _dirtyToggled = YES;
    [self invalidateSyncCache];
    [self pushEvent:BK_EV_WAKE a:0u b:0u c:0u]; // the app polls it
}

- (void)outlineViewItemDidCollapse:(NSNotification *)notification {
    if (_suppressExpand) return;
    id item = notification.userInfo[@"NSObject"];
    if (![item isKindOfClass:[BKMacSidebarNode class]]) return;
    BKMacSidebarNode *node = (BKMacSidebarNode *)item;
    node.expanded = NO;
    _expandedState[@(node.itemId)] = @NO;
    _lastToggledId = node.itemId;
    _lastToggledExpanded = NO;
    _dirtyToggled = YES;
    [self invalidateSyncCache];
    [self pushEvent:BK_EV_WAKE a:0u b:0u c:0u]; // the app polls it
}

@end

void bk_mac_sidebar_sync(uint64_t handle,
                         const BkMacSidebarConfig *cfg,
                         const BkMacSidebarItem *items, size_t item_count,
                         const BkContextMenuItem *menu_items, size_t menu_item_count,
                         const uint8_t *strings, size_t strings_len) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    [slot->canvas syncMacSidebar:cfg items:items itemCount:item_count
                       menuItems:menu_items menuItemCount:menu_item_count
                         strings:strings stringsLen:strings_len];
}

void bk_mac_sidebar_poll(uint64_t handle, BkMacSidebarPoll *out_poll) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) {
        if (out_poll) memset(out_poll, 0, sizeof(BkMacSidebarPoll));
        return;
    }
    [slot->canvas pollMacSidebar:out_poll];
}
