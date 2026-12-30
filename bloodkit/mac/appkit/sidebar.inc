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

@interface BKMacSidebarNode : BKSidebarItem
@property (nonatomic, assign) BOOL expanded;
@property (nonatomic, assign) BOOL appExpanded; // what the app last said of a folder
@property (nonatomic, assign) BOOL collapsible;
@property (nonatomic, assign) BOOL disabled;
@property (nonatomic, assign) BOOL takesFiles; // BkMacSidebarItem.pad
@property (nonatomic, assign) BOOL hasTint;
@property (nonatomic, strong) NSColor *tintColor;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *symbol;
@property (nonatomic, strong) NSImage *picture;
@property (nonatomic, copy) NSString *badge;
@property (nonatomic, strong) NSArray<BKMacSidebarMenuEntry *> *menuItems;
@end
@implementation BKMacSidebarNode
@end

// Rows that are not the app's
enum { BK_MSBL_ITEM_CARDS = 100, BK_MSBL_ITEM_SLOT = 101 };
static NSPasteboardType const BKSidebarItemType = @"dev.bloodkit.sidebar-item";

#include "sidebar_views.inc"
#include "sidebar_land.inc"

@interface BKMacSourceListCellView : NSTableCellView
@property (nonatomic, strong) BKMacSidebarBadge *badgeField;
@property (nonatomic, strong) NSLayoutConstraint *textLeadingWithIcon;
@property (nonatomic, strong) NSLayoutConstraint *textLeadingNoIcon;
@property (nonatomic, strong) NSLayoutConstraint *textTrailingToBadge;
@property (nonatomic, strong) NSLayoutConstraint *textTrailingToEdge;
@property (nonatomic, strong) BKPulseGridView *pulse;
@property (nonatomic, assign) BOOL bkSemibold;
- (void)bkSetSelected:(BOOL)selected;
@end
@implementation BKMacSourceListCellView
/// The list then takes a click on any part itself. A symbol would refuse the click that brings the window to the front.
- (NSView *)hitTest:(NSPoint)point { return !self.hidden && [super hitTest:point] ? self : nil; }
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
@property (nonatomic, assign) BOOL bkTakesDrag;    // the manager has the drag, not the outline view
@end

@interface BKMacHostedSidebarManager ()
- (NSMenu *)menuForOutlineEvent:(NSEvent *)event;
- (BKMacSidebarNode *)nodeForDrag:(id<NSDraggingInfo>)info;
- (BOOL)showsNode:(BKMacSidebarNode *)node;
- (void)userPicksNode:(BKMacSidebarNode *)node;
- (BKMacSidebarNode *)springNode:(id<NSDraggingInfo>)info;
- (void)springOpen:(BKMacSidebarNode *)node;
- (BOOL)keyDownInCards:(NSEvent *)event;
- (BOOL)takesDrag:(id<NSDraggingInfo>)info;
- (NSDragOperation)dragUpdated:(id<NSDraggingInfo>)info;
- (void)dragLeft;
- (BOOL)dragDropped:(id<NSDraggingInfo>)info;
- (void)landNow;
- (BOOL)takeFiles:(id<NSDraggingInfo>)info for:(BKMacSidebarNode *)node;
@end

@implementation BKMacSourceListOutlineView
- (void)keyDown:(NSEvent *)event {
    if (![self.bkManager keyDownInCards:event]) [super keyDown:event];
}
- (void)mouseDown:(NSEvent *)event {
    [self.bkManager landNow]; // what is still on its way can be taken again
    [super mouseDown:event];
}

// A dragged row, and files over a card, are the manager's. All else is as AppKit has it
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info {
    self.bkTakesDrag = [self.bkManager takesDrag:info];
    return self.bkTakesDrag ? [self.bkManager dragUpdated:info] : [super draggingEntered:info];
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info {
    BOOL takes = [self.bkManager takesDrag:info];
    if (takes != self.bkTakesDrag) {
        if (takes) [super draggingExited:info];
        else [self.bkManager dragLeft];
        self.bkTakesDrag = takes;
        if (!takes) return [super draggingEntered:info];
    }
    return takes ? [self.bkManager dragUpdated:info] : [super draggingUpdated:info];
}
- (void)draggingExited:(id<NSDraggingInfo>)info {
    if (self.bkTakesDrag) [self.bkManager dragLeft];
    else [super draggingExited:info];
    self.bkTakesDrag = NO;
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)info { return self.bkTakesDrag || [super prepareForDragOperation:info]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    return self.bkTakesDrag ? [self.bkManager dragDropped:info] : [super performDragOperation:info];
}
- (void)concludeDragOperation:(id<NSDraggingInfo>)info {
    if (!self.bkTakesDrag) [super concludeDragOperation:info];
    self.bkTakesDrag = NO;
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    [self sizeLastColumnToFit];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    if (self.bkManager) {
        NSMenu *m = [self.bkManager menuForOutlineEvent:event];
        if (m) {
            self.menu = m; // AppKit puts its ring around the row for a menu of its own only
            return [super menuForEvent:event] ?: m;
        }
    }
    return [super menuForEvent:event];
}

// Files held over a row for a while open its page, to be dropped there, and a row held over a closed folder opens that, as
// in Finder
- (NSSpringLoadingOptions)springLoadingUpdated:(id<NSDraggingInfo>)info {
    BKMacSidebarNode *node = [self.bkManager springNode:info];
    if (node.itemId != self.bkSpringId) {
        self.bkSpringId = node.itemId;
        [info resetSpringLoading]; // the wait begins anew with each row
    }
    return node ? NSSpringLoadingEnabled : NSSpringLoadingDisabled;
}
- (NSSpringLoadingOptions)springLoadingEntered:(id<NSDraggingInfo>)info {
    BKMacSidebarNode *node = [self.bkManager springNode:info];
    self.bkSpringId = node.itemId;
    return node ? NSSpringLoadingEnabled : NSSpringLoadingDisabled;
}
- (void)springLoadingExited:(id<NSDraggingInfo>)info { (void)info; self.bkSpringId = 0u; }
- (void)springLoadingActivated:(BOOL)activated draggingInfo:(id<NSDraggingInfo>)info {
    BKMacSidebarNode *node = activated ? [self.bkManager springNode:info] : nil;
    if (node) [self.bkManager springOpen:node];
}
- (void)springLoadingHighlightChanged:(id<NSDraggingInfo>)info { (void)info; } // the outline view already marks the row
@end

@interface BKMacHostedSidebarManager () <NSDraggingSource, NSMenuDelegate>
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

    // Cards of the pinned rows, in the first row of the outline view
    BOOL _cardsOn;
    NSMutableArray<BKMacSidebarNode *> *_cards;
    BKMacSidebarPinnedGridView *_grid;
    BKMacSidebarNode *_pinsNode; // nil while there is no card

    BKMacSidebarFooterView *_footer;
    NSLayoutConstraint *_footerBottom;
    uint32_t _footerId;
    BOOL _dirtyFooter;

    // A row that is dragged, see sidebar_drag.inc
    BOOL _movesOn;
    NSString *_unpinLabel;
    BKMacSidebarNode *_dragged;
    BKMacSidebarNode *_homeParent;
    NSUInteger _homeIndex;
    NSInteger _homeCard;           // its place among the cards, -1 when it is a row
    BOOL _inGrid;                  // the pointer is on the cards
    BKMacSidebarNode *_slotNode;
    BOOL _slotShown;
    BKMacSidebarNode *_into;       // the row it would be dropped on
    BKMacSidebarSlotView *_ring;
    BOOL _asCard;                  // the picture under the pointer is a card
    double _shapeAt;               // since when
    CGFloat _lead;                 // how far its symbol is from its edge while it is a row
    BOOL _grown;
    double _trail[12][3];          // when the pointer was where, for its speed
    NSUInteger _trailCount;
    BKMacSidebarNode *_gapParent;  // where the slot was when the row went into the list
    NSUInteger _gapIndex;          // NSNotFound without one
    BKSidebarStage *_stage;        // the window it lands in, while something is dragged
    BKSidebarLanding *_landing;    // it was let go and is on its way to its place
    BKSidebarLanding *_landed;     // the last one that got there
    BOOL _told;                    // the app knows already where it goes
    NSPoint _grab;
    __weak NSDraggingSession *_session;
    NSMutableArray<NSArray<NSNumber *> *> *_moves; // item, kind, target and index of each, for the app to read

    NSMapTable<id, NSMutableArray<BKMacSidebarNode *> *> *_shown; // the list as it was before a drop, see `rowsShown`
    BOOL _rowsStale;               // the outline view has begun anew, and has to be given all rows
    uint32_t _contextId;           // the row or card whose menu is open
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
    _cards = [NSMutableArray array];
    _moves = [NSMutableArray array];
    _homeCard = -1;
    _slotNode = [[BKMacSidebarNode alloc] init];
    _slotNode.kind = BK_MSBL_ITEM_SLOT;
    return self;
}

/// An outline view that can drag rows treats clicks differently, and one with rows of different heights measures them all.
/// So AppKit hears only of what the app uses.
- (BOOL)respondsToSelector:(SEL)sel {
    if (sel == @selector(outlineView:pasteboardWriterForItem:)) return _movesOn;
    if (sel == @selector(outlineView:heightOfRowByItem:)) return _cardsOn;
    return [super respondsToSelector:sel];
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
    [_landing stop];
    [_landed stop];
    _landing = _landed = nil;
    [_stage leave];
    _stage = nil;
    _dragged = nil;
    _told = NO;
    _shown = nil;
    _contextId = 0u;
    [_footer removeFromSuperview];
    _footer = nil;
    _footerBottom = nil;
    _pinsNode = nil;
    _grid = nil;
    [_cards removeAllObjects];
    [_moves removeAllObjects];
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
        [_footer removeFromSuperview];
    }
    [self placeFooter];
}

- (void)placeFooter {
    NSView *host = _attachedHost;
    if (_footerId == 0u || !host) {
        [_footer removeFromSuperview];
        _footer = nil;
    } else {
        if (!_footer) {
            _footer = [[BKMacSidebarFooterView alloc] initWithFrame:NSZeroRect];
            _footer.translatesAutoresizingMaskIntoConstraints = NO;
            _footer.button.target = self;
            _footer.button.action = @selector(onFooter:);
        }
        if (_footer.superview != host) {
            [host addSubview:_footer];
            _footerBottom = [_footer.bottomAnchor constraintEqualToAnchor:host.bottomAnchor];
            [NSLayoutConstraint activateConstraints:@[
                [_footer.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
                [_footer.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
                _footerBottom,
            ]];
        }
        _footerBottom.constant = -(CGFloat)_bottomInset;
    }
    CGFloat below = (CGFloat)_bottomInset + (_footer ? 42.0 : 0.0);
    if (_bottomConstraint && fabs(_bottomConstraint.constant + below) > 0.5) _bottomConstraint.constant = -below;
}

- (void)onFooter:(id)sender {
    (void)sender;
    _dirtyFooter = YES;
    [self invalidateSyncCache];
    [self pushEvent:BK_EV_WAKE a:0u b:0u c:0u]; // the app polls it
}

- (BKMacSidebarNode *)makePinsNode {
    BKMacSidebarNode *n = [[BKMacSidebarNode alloc] init];
    n.kind = BK_MSBL_ITEM_CARDS;
    return n;
}

/// The row of the cards comes first, and only with a card in it.
- (void)placePinsNode {
    if (_pinsNode) [_roots removeObjectIdenticalTo:_pinsNode];
    if (_cards.count == 0u) _pinsNode = nil;
    else if (!_pinsNode) _pinsNode = [self makePinsNode];
    if (_pinsNode) [_roots insertObject:_pinsNode atIndex:0u];
}

/// AppKit asks once, when it gets its data source and its delegate, what they can do.
- (void)allowMoves:(BOOL)moves cards:(BOOL)cards {
    if (_movesOn == moves && _cardsOn == cards) return;
    _movesOn = moves;
    _cardsOn = cards;
    if (cards && !_grid) {
        _grid = [[BKMacSidebarPinnedGridView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 200.0, 100.0)];
        _grid.bkManager = self;
    }
    _suppressSelection = _suppressExpand = YES;
    _outlineView.dataSource = nil;
    _outlineView.delegate = nil;
    _outlineView.dataSource = self;
    _outlineView.delegate = self;
    _suppressSelection = _suppressExpand = NO;
    _rowsStale = YES;
    _outlineView.floatsGroupRows = !moves; // a heading that floats would lie over the places to drop on
    [_outlineView unregisterDraggedTypes]; // new types would only be added
    [_outlineView registerForDraggedTypes:moves ? @[NSPasteboardTypeFileURL, BKSidebarItemType] : @[NSPasteboardTypeFileURL]];
    [_outlineView setDraggingSourceOperationMask:moves ? NSDragOperationMove : NSDragOperationNone forLocal:YES];
    [_outlineView setDraggingSourceOperationMask:NSDragOperationNone forLocal:NO];
}

/// Shows `_roots` from scratch.
- (void)showAllRows {
    _suppressSelection = YES;
    _suppressExpand = YES;
    [_outlineView reloadData];
    [self openRows:_roots];
    _suppressExpand = NO;
    _suppressSelection = NO;
    _rowsStale = NO;
}

/// The rows as the outline view has them now: the children of each open row, and those of the list itself under NSNull.
- (NSMapTable<id, NSMutableArray<BKMacSidebarNode *> *> *)rowsShown {
    NSMapTable *out = [NSMapTable strongToStrongObjectsMapTable];
    [self noteRows:_roots of:nil in:out];
    return out;
}
- (void)noteRows:(NSArray<BKMacSidebarNode *> *)list of:(BKMacSidebarNode *)parent in:(NSMapTable *)out {
    [out setObject:[list mutableCopy] forKey:parent ?: (id)NSNull.null];
    for (BKMacSidebarNode *n in list) if ([_outlineView isItemExpanded:n]) [self noteRows:n.children of:n in:out];
}

/// NO when a row is there twice, as two of the app's have the same id.
static BOOL bk_sidebar_note_parents(NSArray<BKMacSidebarNode *> *list, id parent, NSMapTable *out) {
    for (BKMacSidebarNode *n in list) {
        if ([out objectForKey:n]) return NO;
        [out setObject:parent forKey:n];
        if (!bk_sidebar_note_parents(n.children, n, out)) return NO;
    }
    return YES;
}

/// Whether the outline view shows `list` from `row` on, and nothing else in between.
- (BOOL)shows:(NSArray<BKMacSidebarNode *> *)list from:(NSInteger *)row {
    for (BKMacSidebarNode *n in list) {
        if ([_outlineView itemAtRow:(*row)++] != n) return NO;
        if ([_outlineView isItemExpanded:n] && ![self shows:n.children from:row]) return NO;
    }
    return YES;
}

/// Shows `_roots` where `old` was: rows that stay slide to their places, the others come and go. `anew` are those of `old` that
/// can't stay, as they are another kind of row now.
- (void)showRowsFrom:(NSMapTable<id, NSMutableArray<BKMacSidebarNode *> *> *)old anew:(NSSet<BKMacSidebarNode *> *)anew animated:(BOOL)animated {
    id top = NSNull.null;
    NSMapTable<BKMacSidebarNode *, id> *was = [NSMapTable strongToStrongObjectsMapTable], *is = [NSMapTable strongToStrongObjectsMapTable];
    BOOL clear = old && !_rowsStale && _outlineView.numberOfRows > 0 && bk_sidebar_note_parents(_roots, top, is);
    for (id parent in old) {
        for (BKMacSidebarNode *n in [old objectForKey:parent]) {
            clear = clear && ![was objectForKey:n];
            [was setObject:parent forKey:n];
        }
    }
    if (!clear) {
        [self showAllRows];
        return;
    }

    // A row stays when all above it stay, where it was and where it goes, and it goes to an open one. Any other row leaves,
    // with what is in it, and comes again.
    NSMapTable<BKMacSidebarNode *, NSNumber *> *known = [NSMapTable strongToStrongObjectsMapTable];
    __block __weak BOOL (^weakStays)(id);
    BOOL (^stays)(id) = ^BOOL(id n) {
        if (n == top) return YES;
        NSNumber *k = [known objectForKey:n];
        if (k) return k.boolValue;
        [known setObject:@NO forKey:n]; // two that change places in each other
        id from = [was objectForKey:n], to = [is objectForKey:n];
        BOOL yes = from && to && ![anew containsObject:n] && [old objectForKey:to] && weakStays(from) && weakStays(to);
        [known setObject:@(yes) forKey:n];
        return yes;
    };
    weakStays = stays;
    NSUInteger kept = 0u;
    NSMapTable<BKMacSidebarNode *, NSNumber *> *opens = [NSMapTable strongToStrongObjectsMapTable];
    for (BKMacSidebarNode *n in was) {
        if (!stays(n)) continue;
        kept++;
        [opens setObject:@([_outlineView isExpandable:n]) forKey:n];
    }
    // Another list altogether is simply there
    animated = animated && kept * 2u >= MAX(was.count, is.count);

    _suppressSelection = _suppressExpand = YES;
    NSTableViewAnimationOptions fade = animated && !bk_reduce_motion_enabled() ? NSTableViewAnimationEffectFade : NSTableViewAnimationEffectNone;
    [self changeRows:animated by:^{
        [self takeOut:old of:top but:stays with:fade];
        [self putIn:self->_roots of:top now:old was:was but:stays with:fade];
        [self fitGrid];
    }];
    for (BKMacSidebarNode *n in opens) {
        if ([opens objectForKey:n].boolValue != [self outlineView:_outlineView isItemExpandable:n]) [_outlineView reloadItem:n];
    }
    [self slideFolders:_roots animated:animated];
    _suppressSelection = _suppressExpand = NO;
    NSInteger rows = 0;
    if (![self shows:_roots from:&rows] || rows != _outlineView.numberOfRows) [self showAllRows];
    else [self refreshVisibleRows];
}

- (void)takeOut:(NSMapTable<id, NSMutableArray<BKMacSidebarNode *> *> *)now of:(id)parent but:(BOOL (^)(id))stays with:(NSTableViewAnimationOptions)fade {
    NSMutableArray<BKMacSidebarNode *> *list = [now objectForKey:parent];
    for (NSUInteger i = list.count; i-- > 0u;) {
        BKMacSidebarNode *n = list[i];
        if (stays(n)) {
            [self takeOut:now of:n but:stays with:fade];
            continue;
        }
        [list removeObjectAtIndex:i];
        [_outlineView removeItemsAtIndexes:[NSIndexSet indexSetWithIndex:i] inParent:parent == NSNull.null ? nil : parent withAnimation:fade];
    }
}

/// Only rows that stay are left in `now`. From the top each is brought to its place, and new ones go in between.
- (void)putIn:(NSArray<BKMacSidebarNode *> *)list of:(id)parent now:(NSMapTable<id, NSMutableArray<BKMacSidebarNode *> *> *)now
          was:(NSMapTable<BKMacSidebarNode *, id> *)was but:(BOOL (^)(id))stays with:(NSTableViewAnimationOptions)fade {
    NSMutableArray<BKMacSidebarNode *> *here = [now objectForKey:parent];
    if (!here) return;
    id to = parent == NSNull.null ? nil : parent;
    for (NSUInteger i = 0u; i < list.count; i++) {
        BKMacSidebarNode *n = list[i];
        if (!stays(n)) {
            [here insertObject:n atIndex:i];
            [_outlineView insertItemsAtIndexes:[NSIndexSet indexSetWithIndex:i] inParent:to withAnimation:fade];
            continue;
        }
        id up = [was objectForKey:n];
        NSMutableArray<BKMacSidebarNode *> *from = [now objectForKey:up];
        NSUInteger at = [from indexOfObjectIdenticalTo:n];
        if (from != here || at != i) {
            [from removeObjectAtIndex:at];
            [here insertObject:n atIndex:i];
            [_outlineView moveItemAtIndex:(NSInteger)at inParent:up == NSNull.null ? nil : up toIndex:(NSInteger)i inParent:to];
        }
        [self putIn:n.children of:n now:now was:was but:stays with:fade];
    }
}

- (void)refreshVisibleRows {
    NSRange seen = [_outlineView rowsInRect:_outlineView.visibleRect];
    for (NSUInteger r = seen.location; r < NSMaxRange(seen); r++) {
        id item = [_outlineView itemAtRow:(NSInteger)r];
        if (![item isKindOfClass:[BKMacSidebarNode class]]) continue;
        NSView *v = [_outlineView viewAtColumn:0 row:(NSInteger)r makeIfNecessary:NO];
        if ([v isKindOfClass:[BKMacSourceListCellView class]]) [self configureCellView:(BKMacSourceListCellView *)v forNode:item];
    }
}

- (void)openRows:(NSArray<BKMacSidebarNode *> *)list {
    for (BKMacSidebarNode *n in list) {
        BOOL section = n.kind == BK_MSBL_ITEM_SECTION;
        if (!section && !bk_sidebar_is_folder(n)) continue;
        if (n.expanded || (section && !n.collapsible)) {
            [_outlineView expandItem:n];
        } else {
            [_outlineView collapseItem:n];
        }
        [self openRows:n.children];
    }
}

/// Opens and closes headings and folders as they should be. YES when one was not.
- (BOOL)slideFolders:(NSArray<BKMacSidebarNode *> *)list animated:(BOOL)animated {
    BOOL any = NO, slides = animated && !bk_reduce_motion_enabled() && _outlineView.window != nil;
    for (BKMacSidebarNode *n in list) {
        BOOL section = n.kind == BK_MSBL_ITEM_SECTION, open = n.expanded || (section && !n.collapsible);
        if ((section || bk_sidebar_is_folder(n)) && [self outlineView:_outlineView isItemExpandable:n] && [_outlineView isItemExpanded:n] != open) {
            any = YES;
            [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
                bk_sidebar_pace(ctx, slides);
                NSOutlineView *ov = slides ? self->_outlineView.animator : self->_outlineView;
                if (open) [ov expandItem:n]; else [ov collapseItem:n];
            }];
        }
        if ([self slideFolders:n.children animated:animated]) any = YES;
    }
    return any;
}

static void bk_sidebar_ids(NSArray<BKMacSidebarNode *> *list, NSMutableArray<NSNumber *> *out) {
    for (BKMacSidebarNode *n in list) {
        [out addObject:@(n.itemId)];
        bk_sidebar_ids(n.children, out);
    }
}

#include "sidebar_drag.inc"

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
    cell.badgeField.textColor = node.disabled ? [NSColor tertiaryLabelColor] : [NSColor secondaryLabelColor];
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
            cell.imageView.contentTintColor = bk_sidebar_icon_ink(node, NO);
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
    BKMacSidebarNode *target = selId != 0u ? _byId[@(selId)] : nil;
    if (selId != 0u && !bk_sidebar_is_row(target)) return;
    _grid.selectedId = selId;
    // A card, or a row in a closed folder, leaves no row selected
    NSInteger row = target ? [_outlineView rowForItem:target] : -1;
    if (row < 0) {
        if (_outlineView.selectedRow >= 0) {
            BOOL was = _suppressSelection;
            _suppressSelection = YES;
            [_outlineView deselectAll:nil];
            _suppressSelection = was;
        }
        _liveSelectedId = selId;
        return;
    }
    if (_outlineView.selectedRow != row) {
        BOOL was = _suppressSelection;
        _suppressSelection = YES;
        [_outlineView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
        _suppressSelection = was;
    }
    _liveSelectedId = selId;
}

- (void)syncSidebar:(const BkMacSidebarConfig *)cfg
              items:(const BkMacSidebarItem *)items itemCount:(size_t)itemCount
          menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
            strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    BkWindowSlot *slot = bk_slot_get(_handle);
    if (!slot || !slot->window || !slot->canvas || slot->is_headless || !cfg) return;

    // While a row is dragged, and until the app has heard where it went, its rows are older than what is seen here
    BOOL enabled = (cfg->flags & BK_MSBL_ENABLED) != 0u;
    if (enabled && _active && (_dragged || _moves.count > 0u)) return;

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

    if (!enabled) {
        [_landing stop];
        _landing = nil;
        [self endMove];
        _active = NO;
        _footer.hidden = YES;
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
    _footerId = cfg->footer_id;
    [self ensureViewsAttached];
    if (!_scrollView || !_outlineView) {
        _active = NO;
        return;
    }
    if (_scrollView.hidden) _scrollView.hidden = NO;
    if (_footer) {
        _footer.hidden = NO;
        NSString *label = bk_utf8_slice(strings, stringsLen, cfg->footer_label_off, cfg->footer_label_len);
        NSString *symbol = bk_utf8_slice(strings, stringsLen, cfg->footer_symbol_off, cfg->footer_symbol_len);
        if (![_footer.button.title isEqualToString:label]) _footer.button.title = label;
        _footer.button.accessibilityLabel = label;
        _footer.button.image = symbol.length > 0u ? [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil] : nil;
    }
    _unpinLabel = bk_utf8_slice(strings, stringsLen, cfg->unpin_off, cfg->unpin_len);
    [self allowMoves:(cfg->flags & BK_MSBL_MOVES) != 0u cards:(cfg->flags & BK_MSBL_CARDS) != 0u];
    if (_cardsOn) _grid.title = bk_utf8_slice(strings, stringsLen, cfg->pin_title_off, cfg->pin_title_len);
    BOOL keepFocus = (cfg->flags & BK_MSBL_KEEP_FOCUS) != 0u;
    if (_outlineView.refusesFirstResponder != keepFocus) _outlineView.refusesFirstResponder = keepFocus;

    NSMapTable *shown = _rowsStale || _outlineView.numberOfRows == 0 ? nil : [self rowsShown];
    NSMutableSet<BKMacSidebarNode *> *recast = [NSMutableSet set];

    // Build incoming structural order to detect structure-unchanged fast path
    NSMutableArray<NSNumber *> *oldOrder = [NSMutableArray arrayWithCapacity:_byId.count];
    if (_pinsNode) [_roots removeObjectIdenticalTo:_pinsNode];
    bk_sidebar_ids(_cards, oldOrder);
    bk_sidebar_ids(_roots, oldOrder);

    NSMutableArray<BKMacSidebarNode *> *nodes = [NSMutableArray arrayWithCapacity:itemCount];
    NSMutableDictionary<NSNumber *, BKMacSidebarNode *> *newById = [NSMutableDictionary dictionaryWithCapacity:itemCount];
    NSMutableArray<NSNumber *> *newOrder = [NSMutableArray arrayWithCapacity:itemCount];
    BOOL structureMatches = (oldOrder.count == itemCount);
    NSMutableDictionary<NSNumber *, NSImage *> *pictures = [NSMutableDictionary dictionary];

    for (size_t i = 0; i < itemCount; i++) {
        const BkMacSidebarItem *d = &items[i];
        NSNumber *key = @(d->item_id);
        BKMacSidebarNode *existing = _byId[key];
        BKMacSidebarNode *node = existing ?: [[BKMacSidebarNode alloc] init];
        const uint32_t shape = BK_MSBL_IFLAG_PINNED | BK_MSBL_IFLAG_FOLDER;
        if (!existing || node.parentId != d->parent_id || node.kind != d->kind || (node.flags & shape) != (d->flags & shape)) {
            structureMatches = NO;
        }
        if (existing && node.kind != d->kind) [recast addObject:node];
        node.flags = d->flags;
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
        } else if (bk_sidebar_is_folder(node)) {
            // The app has the last word on a folder, but not with an answer from before the person's click
            BOOL open = (d->flags & BK_MSBL_IFLAG_EXPANDED) != 0u;
            BOOL clicked = _dirtyToggled && _lastToggledId == node.itemId;
            if (!clicked && (!existing || node.appExpanded != open)) node.expanded = open;
            node.appExpanded = open;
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

        [nodes addObject:node];
        newById[key] = node;
    }

    NSMutableArray<BKMacSidebarNode *> *newCards = [NSMutableArray array];
    NSMutableArray<BKMacSidebarNode *> *newRoots = bk_sidebar_link(nodes, _cardsOn ? newCards : nil);
    bk_sidebar_ids(newCards, newOrder);
    bk_sidebar_ids(newRoots, newOrder);
    if (structureMatches && ![oldOrder isEqualToArray:newOrder]) {
        structureMatches = NO;
    }

    // A row that was pinned from its menu becomes a card, and a card a row
    NSMutableSet<BKMacSidebarNode *> *turned = [NSMutableSet set];
    if (_cardsOn && shown) {
        for (BKMacSidebarNode *n in newCards) if (_byId[@(n.itemId)] && ![_cards containsObject:n]) [turned addObject:n];
        for (BKMacSidebarNode *n in _cards) if (![newCards containsObject:n]) [turned addObject:n];
    }
    void (^take)(BOOL) = ^(BOOL slides) {
        self->_roots = newRoots;
        self->_cards = newCards;
        [self->_grid setNodes:newCards animated:slides];
        [self placePinsNode];
        self->_byId = newById;
        self->_pictures = pictures;
    };
    if (structureMatches && !_rowsStale && _outlineView.numberOfRows > 0) {
        // Structure unchanged: update visible cells in place without disturbing scroll, hover, or animations!
        take(YES);
        [self refreshVisibleRows];
        _suppressExpand = _suppressSelection = YES;
        BOOL slid = [self slideFolders:_roots animated:YES];
        _suppressExpand = _suppressSelection = NO;
        if (slid) [self applySelectionId:_liveSelectedId];
    } else if (turned.count > 0u) {
        [self slideThrough:^{
            take(NO);
            [self showRowsFrom:shown anew:recast animated:NO];
        } leaving:turned landed:nil];
    } else {
        take(YES);
        [self showRowsFrom:shown anew:recast animated:YES];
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
    if (_dirtyFooter) {
        fl |= BK_MSBL_POLL_FOOTER;
        _dirtyFooter = NO;
    }
    NSArray<NSNumber *> *move = _moves.firstObject;
    if (move) {
        fl |= BK_MSBL_POLL_MOVED;
        outPoll->moved_id = move[0].unsignedIntValue;
        outPoll->move_kind = move[1].unsignedIntValue;
        outPoll->move_target_id = move[2].unsignedIntValue;
        outPoll->move_index = move[3].unsignedIntValue;
        [_moves removeObjectAtIndex:0u];
        if (_moves.count > 0u) [self pushEvent:BK_EV_WAKE a:0u b:0u c:0u];
    }
    outPoll->flags = fl;
}

- (BOOL)isPointInSidebarOutline:(NSPoint)localPt {
    if (!_active || !_scrollView || _scrollView.hidden || !_canvas) return NO;
    BKMacHostedSplitManager *sm = (BKMacHostedSplitManager *)[_canvas performSelector:@selector(splitManager)];
    if (!sm || !sm.active || sm.sidebarCollapsed || sm.covered) return NO;
    NSRect svInCanvas = [_canvas convertRect:_scrollView.bounds fromView:_scrollView];
    return NSPointInRect(localPt, svInCanvas) || (_footer && NSPointInRect(localPt, [_canvas convertRect:_footer.bounds fromView:_footer]));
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
    return [item isKindOfClass:[BKMacSidebarNode class]] ? [self menuForNode:(BKMacSidebarNode *)item] : nil;
}

- (NSMenu *)menuForNode:(BKMacSidebarNode *)node {
    if (node.menuItems.count == 0) return nil;

    NSMenu *root = [[NSMenu alloc] initWithTitle:node.label ?: @""];
    root.autoenablesItems = NO;
    root.identifier = @(node.itemId).stringValue;
    root.delegate = self;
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

/// What a menu is of has a ring for as long as the menu is open. AppKit draws the one of a row, see `menuForEvent:`.
- (void)menuWillOpen:(NSMenu *)menu { [self setContextId:(uint32_t)menu.identifier.longLongValue]; }
- (void)menuDidClose:(NSMenu *)menu {
    if (_contextId == (uint32_t)menu.identifier.longLongValue) [self setContextId:0u];
    if (_outlineView.menu == menu) _outlineView.menu = nil;
}
- (void)setContextId:(uint32_t)itemId {
    _contextId = itemId;
    for (BKMacSidebarCardView *c in _grid.cards) c.asked = itemId != 0u && c.node.itemId == itemId;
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
        return n.kind == BK_MSBL_ITEM_SECTION ? n.children.count > 0 || _movesOn : bk_sidebar_is_folder(n) && n.children.count > 0;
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
    if (node && node == _pinsNode) node = [_grid cardAtPoint:[_grid convertPoint:info.draggingLocation fromView:nil]].node;
    if (![node isKindOfClass:[BKMacSidebarNode class]] || !bk_sidebar_is_row(node) || node.disabled || !node.takesFiles) return nil;
    return [info.draggingPasteboard canReadObjectForClasses:@[[NSURL class]] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }] ? node : nil;
}

- (BOOL)showsNode:(BKMacSidebarNode *)node { return node.itemId == _liveSelectedId; }

/// What a drag held still where it is would open.
- (BKMacSidebarNode *)springNode:(id<NSDraggingInfo>)info {
    if (_dragged) {
        NSInteger row = [_outlineView rowAtPoint:[_outlineView convertPoint:info.draggingLocation fromView:nil]];
        BKMacSidebarNode *node = row >= 0 ? [_outlineView itemAtRow:row] : nil;
        return bk_sidebar_is_folder(node) && node.children.count > 0u && ![_outlineView isItemExpanded:node] ? node : nil;
    }
    BKMacSidebarNode *node = [self nodeForDrag:info];
    return node && ![self showsNode:node] ? node : nil;
}
- (void)springOpen:(BKMacSidebarNode *)node {
    if (!_dragged) [self userPicksNode:node];
    else if (bk_reduce_motion_enabled()) [_outlineView expandItem:node];
    else [_outlineView.animator expandItem:node];
}

- (void)cardClicked:(BKMacSidebarNode *)node {
    if (node.disabled) return;
    if (!_outlineView.refusesFirstResponder) [self takeKeys]; // the arrow keys go on from here
    [self userPicksNode:node];
}

/// The arrow keys go through the cards, two in a row, and on into the list.
- (BOOL)keyDownInCards:(NSEvent *)event {
    if (_cards.count == 0u || (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl | NSEventModifierFlagShift)) != 0u) return NO;
    NSString *keys = event.charactersIgnoringModifiers;
    if (keys.length == 0u) return NO;
    unichar key = [keys characterAtIndex:0u];
    if (_outlineView.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft) {
        if (key == NSLeftArrowFunctionKey) key = NSRightArrowFunctionKey;
        else if (key == NSRightArrowFunctionKey) key = NSLeftArrowFunctionKey;
    }
    NSInteger first = 0, n = (NSInteger)_cards.count, at = NSNotFound;
    while (first < _outlineView.numberOfRows && ![self outlineView:_outlineView shouldSelectItem:[_outlineView itemAtRow:first]]) first++;
    for (NSInteger i = 0; i < n; i++) if (_cards[(NSUInteger)i].itemId == _liveSelectedId) at = i;
    if (at == NSNotFound) {
        if (key != NSUpArrowFunctionKey || _outlineView.selectedRow != first) return NO;
        at = (n - 1) / 2 * 2; // the first of the last two
    } else if (key == NSLeftArrowFunctionKey) {
        at = MAX(0, at - 1);
    } else if (key == NSRightArrowFunctionKey) {
        at = MIN(n - 1, at + 1);
    } else if (key == NSUpArrowFunctionKey) {
        at = at >= 2 ? at - 2 : at;
    } else if (key == NSDownArrowFunctionKey) {
        if (at / 2 < (n - 1) / 2) {
            at = MIN(n - 1, at + 2);
        } else if (first < _outlineView.numberOfRows) {
            [_outlineView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)first] byExtendingSelection:NO];
            [_outlineView scrollRowToVisible:first];
            return YES;
        }
    } else {
        return NO;
    }
    BKMacSidebarNode *card = _cards[(NSUInteger)at];
    if (!card.disabled) [self userPicksNode:card];
    [_outlineView scrollRowToVisible:0];
    return YES;
}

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
    return node && node.takesFiles && [self takeFiles:info for:node];
}

- (BOOL)takeFiles:(id<NSDraggingInfo>)info for:(BKMacSidebarNode *)node {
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
        return n.collapsible && (n.kind == BK_MSBL_ITEM_SECTION || bk_sidebar_is_folder(n));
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
        return bk_sidebar_is_row(n) && !n.disabled;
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
        if (bk_sidebar_is_row(n) && !n.disabled) return n.label;
    }
    return nil;
}

- (NSView *)outlineView:(NSOutlineView *)outlineView viewForTableColumn:(NSTableColumn *)tableColumn item:(id)item {
    (void)tableColumn;
    if (![item isKindOfClass:[BKMacSidebarNode class]]) return nil;
    BKMacSidebarNode *node = (BKMacSidebarNode *)item;
    if (node.kind == BK_MSBL_ITEM_CARDS || node.kind == BK_MSBL_ITEM_SLOT) return nil; // their row views draw them

    if (node.kind == BK_MSBL_ITEM_SECTION) {
        NSUserInterfaceItemIdentifier hid = @"BKSourceListHeaderCell";
        BKMacSourceListCellView *cell = [outlineView makeViewWithIdentifier:hid owner:self];
        if (!cell) {
            cell = [[BKMacSourceListCellView alloc] initWithFrame:NSMakeRect(0, 0, 200, 22)];
            cell.identifier = hid;
            NSTextField *tf = [NSTextField labelWithString:@""];
            tf.translatesAutoresizingMaskIntoConstraints = NO;
            tf.lineBreakMode = NSLineBreakByTruncatingTail;
            tf.allowsExpansionToolTips = YES;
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
        tf.allowsExpansionToolTips = YES;
        tf.maximumNumberOfLines = 1;
        [tf setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [cell addSubview:tf];
        cell.textField = tf;

        BKMacSidebarBadge *bf = [BKMacSidebarBadge badgeWithFont:BKSidebarBadgeFont];
        bf.textColor = [NSColor secondaryLabelColor];
        bf.hidden = YES;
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

- (NSTableRowView *)outlineView:(NSOutlineView *)outlineView rowViewForItem:(id)item {
    (void)outlineView;
    if (item == _slotNode) return [[BKMacSidebarSlotRowView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 200.0, 32.0)];
    if (item != _pinsNode || !item) return nil;
    BKMacSidebarPinsRowView *rv = [[BKMacSidebarPinsRowView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 200.0, 100.0)];
    rv.grid = _grid;
    [rv addSubview:_grid];
    return rv;
}

- (CGFloat)outlineView:(NSOutlineView *)outlineView heightOfRowByItem:(id)item {
    if (item && item == _pinsNode) return [_grid heightNow];
    if ([item isKindOfClass:BKMacSidebarNode.class] && ((BKMacSidebarNode *)item).kind == BK_MSBL_ITEM_SECTION) return 19.0; // as AppKit has it
    return outlineView.rowHeight;
}

- (void)outlineViewSelectionDidChange:(NSNotification *)notification {
    (void)notification;
    [_outlineView enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rowView, NSInteger row) {
        BKMacSourceListCellView *cell = [rowView viewAtColumn:0];
        id item = [self->_outlineView itemAtRow:row];
        if (![cell isKindOfClass:[BKMacSourceListCellView class]] || ![item isKindOfClass:[BKMacSidebarNode class]]) return;
        if (bk_sidebar_is_row(item)) [cell bkSetSelected:[self->_outlineView isRowSelected:row]];
    }];
    if (_suppressSelection || !_outlineView) return;
    NSInteger row = _outlineView.selectedRow;
    if (row < 0) return;
    id item = [_outlineView itemAtRow:row];
    if (![item isKindOfClass:[BKMacSidebarNode class]]) return;
    BKMacSidebarNode *node = (BKMacSidebarNode *)item;
    if (!bk_sidebar_is_row(node)) return;
    _liveSelectedId = node.itemId;
    _grid.selectedId = node.itemId;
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
    if (node.kind == BK_MSBL_ITEM_SECTION) _expandedState[@(node.itemId)] = @YES;
    _lastToggledId = node.itemId;
    _lastToggledExpanded = YES;
    _dirtyToggled = YES;
    if (!_dragged) [self applySelectionId:_liveSelectedId]; // the row of the page may be in it
    [self invalidateSyncCache];
    [self pushEvent:BK_EV_WAKE a:0u b:0u c:0u]; // the app polls it
}

- (void)outlineViewItemDidCollapse:(NSNotification *)notification {
    if (_suppressExpand) return;
    id item = notification.userInfo[@"NSObject"];
    if (![item isKindOfClass:[BKMacSidebarNode class]]) return;
    BKMacSidebarNode *node = (BKMacSidebarNode *)item;
    node.expanded = NO;
    if (node.kind == BK_MSBL_ITEM_SECTION) _expandedState[@(node.itemId)] = @NO;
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
