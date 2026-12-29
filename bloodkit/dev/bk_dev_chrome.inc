// Part of bloodkit_dev.m, for the Mac: the window's own controls (sidebar, toolbar), which no frame draws, and the mouse of
// `bk act click` and `bk act drag`.
//
// The mouse is AppKit's own: the events go through -[NSWindow sendEvent:], which finds the view under them with hitTest: as
// for a hand on the trackpad. So a label that keeps a click for itself, or a view that covers a button, fails here too. The
// app stays behind the others: only while an event is on its way does its window say that it is the key window, for a source
// list selects nothing in another one.
//
// Everything is looked up by name, so this file links without the rest of the host. scripts/test-v080-record-and-act.sh
// notices when a name changes.

/// The parts of the host that are used here
@interface NSObject (BKDevHost)
- (NSView *)grid;
- (NSArray<NSView *> *)cards;
- (NSView *)cardOf:(uint32_t)itemId;
- (NSObject *)node;
- (NSButton *)button;
- (uint32_t)itemId;
- (uint32_t)kind;
- (uint32_t)flags;
- (uint32_t)bkSurfaceId;
- (uint64_t)bkHandle;
- (NSRect)frameOfPlace:(NSUInteger)index;
- (void)draggingSession:(id)session willBeginAtPoint:(NSPoint)p;
@end

static id dev_ivar(id of, NSString *name) {
    @try { return [of valueForKey:name]; } @catch (NSException *e) { (void)e; return nil; }
}
static BOOL dev_yes(id of, NSString *name) { return [dev_ivar(of, name) boolValue]; }
static NSNumber *dev_truth(BOOL v) { return v ? @YES : @NO; } // @(a == b) would be 1 in JSON
static NSString *dev_string(id of, NSString *name) {
    NSString *s = dev_ivar(of, name);
    return [s isKindOfClass:NSString.class] ? s : @"";
}

/// The part of `r` in `v` that shows, in the window's coordinates, which go up.
static NSRect dev_seen(NSView *v, NSRect r) {
    if (!v.window || v.isHiddenOrHasHiddenAncestor) return NSZeroRect;
    NSRect seen = NSIntersectionRect(r, v.visibleRect);
    NSScrollView *scroll = v.enclosingScrollView;
    if (scroll.documentView == v) { // what is under the toolbar doesn't show, though AppKit counts it
        NSClipView *clip = scroll.contentView;
        NSRect open = clip.documentVisibleRect;
        open.origin.y += clip.contentInsets.top;
        open.size.height -= clip.contentInsets.top + clip.contentInsets.bottom;
        seen = NSIntersectionRect(seen, open);
    }
    return NSIsEmptyRect(seen) ? NSZeroRect : [v convertRect:seen toView:nil];
}

/// Turns a rect of the window into the tree's: from the top left corner, in halves of a point.
static NSArray *dev_frame(NSView *canvas, NSRect r) {
    if (NSIsEmptyRect(r)) return @[];
    NSRect c = [canvas convertRect:r fromView:nil];
    double (^half)(double) = ^(double v) { return round(v * 2.0) / 2.0; };
    return @[ @(half(c.origin.x)), @(half(c.origin.y)), @(half(c.size.width)), @(half(c.size.height)) ];
}

static BKDevNode *dev_native(NSString *group, NSString *key, NSString *nid, NSString *role, NSString *label, BOOL enabled, NSView *view,
                             NSRect (^where)(void)) {
    BKDevNode *n = [BKDevNode new];
    n.group = group;
    n.key = [NSString stringWithFormat:@"%@/%@", group, key];
    n.json = [@{ @"ref" : @"", @"id" : nid ?: @"", @"role" : role, @"label" : label ?: @"", @"value" : @"", @"enabled" : dev_truth(enabled),
                 @"selected" : @NO, @"focused" : @NO, @"list" : @"" } mutableCopy];
    n.view = view;
    n.where = where;
    return n;
}

// --- The sidebar ---

enum { DEV_ITEM_CARDS = 100, DEV_ITEM_SLOT = 101 }; // rows that are not the app's, as in mac/appkit/sidebar.inc

static void dev_sidebar(NSView *canvas, NSDictionary<NSNumber *, NSString *> *names, NSMutableArray<BKDevNode *> *out) {
    id mgr = dev_ivar(canvas, @"sidebarMgr");
    NSOutlineView *list = dev_ivar(mgr, @"outlineView");
    if (![list isKindOfClass:NSOutlineView.class] || !list.window || list.isHiddenOrHasHiddenAncestor || list.visibleRect.size.width < 1.0) return;
    NSString *(^name)(id) = ^(NSObject *item) { return names[@([item itemId])] ?: [NSString stringWithFormat:@"%u", [item itemId]]; };
    NSView *grid = dev_ivar(mgr, @"grid");
    id pins = dev_ivar(mgr, @"pinsNode");
    if (dev_yes(mgr, @"cardsOn") && (pins || dev_yes(mgr, @"movesOn"))) {
        // Something to drag the first row to: the place is made once a drag begins
        NSString *title = dev_string(grid, @"title");
        [out addObject:dev_native(@"sidebar", @"pinned", @"nav/pinned", @"group", title.length ? title : @"Pinned", YES, grid, ^{
            return grid.superview ? dev_seen(grid, grid.bounds) : NSZeroRect;
        })];
    }
    for (NSInteger row = 0; row < list.numberOfRows; row++) {
        NSObject *item = [list itemAtRow:row];
        uint32_t kind = [item kind], itemId = [item itemId];
        if (kind == DEV_ITEM_SLOT) continue;
        if (kind == DEV_ITEM_CARDS) {
            for (NSView *card in [grid cards]) {
                NSObject *node = [card node];
                uint32_t cid = [node itemId];
                BKDevNode *n = dev_native(@"sidebar", [NSString stringWithFormat:@"%u", cid], name(node), @"card", dev_string(node, @"label"),
                                          !dev_yes(node, @"disabled"), card, ^{
                    NSView *now = [grid cardOf:cid]; // a drag can have moved it
                    return now ? dev_seen(now, now.bounds) : NSZeroRect;
                });
                n.json[@"value"] = dev_string(node, @"badge");
                n.json[@"selected"] = dev_truth(dev_yes(card, @"selected"));
                n.json[@"pinned"] = @YES;
                [out addObject:n];
            }
            continue;
        }
        BOOL section = kind == BK_MSBL_ITEM_SECTION, folds = dev_yes(item, @"collapsible") || [list isExpandable:item], open = [list isItemExpanded:item];
        NSString *key = [NSString stringWithFormat:@"%u", itemId], *title = dev_string(item, @"label");
        BKDevNode *n = dev_native(@"sidebar", key, name(item), section ? @"section" : folds ? @"folder" : @"row", title, !dev_yes(item, @"disabled"), list, ^{
            NSInteger at = [list rowForItem:item];
            return at < 0 ? NSZeroRect : dev_seen(list, [list rectOfRow:at]);
        });
        n.item = item;
        n.json[@"value"] = dev_string(item, @"badge");
        n.json[@"selected"] = dev_truth([list isRowSelected:row]);
        if (folds) n.json[@"expanded"] = dev_truth(open);
        if (([item flags] & BK_MSBL_IFLAG_PINNED) != 0u) n.json[@"pinned"] = @YES;
        [out addObject:n];
        if (section || !folds) continue;
        // A click on a folder opens its page, one on the arrow beside it opens the folder
        BKDevNode *arrow = dev_native(@"sidebar", [key stringByAppendingString:@"/disclosure"], [name(item) stringByAppendingString:@"/disclosure"],
                                      @"disclosure", @"", !dev_yes(item, @"disabled"), list, ^{
            NSInteger at = [list rowForItem:item];
            return at < 0 ? NSZeroRect : dev_seen(list, [list frameOfOutlineCellAtRow:at]);
        });
        if (NSIsEmptyRect(arrow.where())) continue;
        arrow.item = item;
        arrow.json[@"expanded"] = dev_truth(open);
        [out addObject:arrow];
    }
    NSView *footer = dev_ivar(mgr, @"footer");
    NSButton *button = [footer respondsToSelector:@selector(button)] ? [footer button] : nil;
    if (!button.window || button.isHiddenOrHasHiddenAncestor || !button.title.length) return;
    uint32_t fid = [dev_ivar(mgr, @"footerId") unsignedIntValue];
    [out addObject:dev_native(@"sidebar", @"footer", names[@(fid)] ?: @"footer", @"button", button.title, button.enabled, button, ^{ return dev_seen(button, button.bounds); })];
}

// --- The toolbar ---

/// The view that a toolbar shows an item in. AppKit has no public way from one to the other.
static NSView *dev_viewer(NSView *in, NSToolbarItem *item) {
    if ([NSStringFromClass(in.class) isEqualToString:@"NSToolbarItemViewer"]) return dev_ivar(in, @"item") == item ? in : nil;
    for (NSView *v in in.subviews) {
        NSView *found = [v isKindOfClass:NSClassFromString(@"BKCanvasView")] ? nil : dev_viewer(v, item);
        if (found) return found;
    }
    return nil;
}

/// Where segment `i` of a segmented control is. Only accessibility tells.
static NSRect dev_segment(NSSegmentedControl *seg, NSInteger i) {
    NSRect all = dev_seen(seg, seg.bounds);
    if (NSIsEmptyRect(all)) return NSZeroRect;
    NSArray *parts = seg.accessibilityChildren ?: seg.cell.accessibilityChildren;
    if ((NSInteger)parts.count == seg.segmentCount && [parts[(NSUInteger)i] respondsToSelector:@selector(accessibilityFrame)]) {
        NSRect r = [seg.window convertRectFromScreen:[(id<NSAccessibility>)parts[(NSUInteger)i] accessibilityFrame]];
        if (!NSIsEmptyRect(r)) return NSIntersectionRect(r, all);
    }
    CGFloat w = all.size.width / (CGFloat)MAX(1, seg.segmentCount); // AppKit gives equal parts to equal words
    BOOL rtl = seg.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft;
    return NSMakeRect(NSMinX(all) + w * (CGFloat)(rtl ? seg.segmentCount - 1 - i : i), NSMinY(all), w, all.size.height);
}

static void dev_toolbar(NSView *canvas, NSDictionary<NSNumber *, NSString *> *names, NSMutableArray<BKDevNode *> *out) {
    NSWindow *win = canvas.window;
    NSDictionary *entries = dev_ivar(dev_ivar(canvas, @"toolbarMgr"), @"entries");
    id split = dev_ivar(canvas, @"splitMgr");
    BOOL sideOpen = !dev_yes(dev_ivar(split, @"sidebarItem"), @"collapsed"), inspectorOpen = !dev_yes(dev_ivar(split, @"inspectorItem"), @"collapsed");
    for (NSToolbarItem *item in win.toolbar.items) {
        NSString *ident = item.itemIdentifier;
        NSView *(^viewer)(void) = ^{ return dev_viewer(win.contentView.superview, item); };
        NSRect (^place)(void) = ^{
            NSView *v = viewer(), *inside = v.subviews.firstObject ?: v;
            return inside.alphaValue < 0.05 ? NSZeroRect : dev_seen(inside, inside.bounds);
        };
        BOOL side = [ident isEqual:NSToolbarToggleSidebarItemIdentifier];
        if (side || [ident isEqual:NSToolbarToggleInspectorItemIdentifier]) {
            BKDevNode *n = dev_native(@"toolbar", ident, side ? @"toggle_sidebar" : @"toggle_inspector", @"button",
                                      side ? @"Toggle Sidebar" : @"Toggle Inspector", YES, viewer(), place);
            n.json[@"expanded"] = dev_truth(side ? sideOpen : inspectorOpen);
            [out addObject:n];
            continue;
        }
        NSObject *entry = entries[ident];
        if (!entry || (dev_yes(entry, @"over") && !inspectorOpen)) continue;
        uint32_t itemId = [entry itemId];
        NSString *nid = names[@(itemId)] ?: [NSString stringWithFormat:@"%u", itemId], *key = [NSString stringWithFormat:@"%u", itemId];
        BOOL on = !dev_yes(entry, @"disabled");
        NSSegmentedControl *seg = dev_ivar(entry, @"segmentedControl");
        if ([seg isKindOfClass:NSSegmentedControl.class]) {
            NSArray<NSString *> *faces = [dev_string(entry, @"lastItems") componentsSeparatedByString:@"\t"];
            for (NSInteger i = 0; i < seg.segmentCount; i++) {
                // "sf:symbol|Name" for one with a symbol
                NSString *face = (NSUInteger)i < faces.count ? faces[(NSUInteger)i] : [seg labelForSegment:i] ?: @"";
                NSRange bar = [face hasPrefix:@"sf:"] ? [face rangeOfString:@"|"] : NSMakeRange(NSNotFound, 0);
                NSString *label = bar.location == NSNotFound ? face : [face substringFromIndex:NSMaxRange(bar)];
                BKDevNode *n = dev_native(@"toolbar", [NSString stringWithFormat:@"%@/%ld", key, (long)i], [NSString stringWithFormat:@"%@/%@", nid, label],
                                          @"tab", label, on && seg.enabled && [seg isEnabledForSegment:i], seg, ^{ return dev_segment(seg, i); });
                n.json[@"selected"] = dev_truth(seg.selectedSegment == i);
                [out addObject:n];
            }
            continue;
        }
        NSSearchToolbarItem *find = dev_ivar(entry, @"searchItem");
        NSString *label = dev_string(entry, @"lastLabel");
        if ([find isKindOfClass:NSSearchToolbarItem.class]) {
            NSSearchField *field = find.searchField;
            BKDevNode *n = dev_native(@"toolbar", key, nid, @"searchbox", field.placeholderString, on, field, ^{ return dev_seen(field, field.bounds); });
            n.json[@"value"] = field.stringValue;
            [out addObject:n];
            continue;
        }
        [out addObject:dev_native(@"toolbar", key, nid, dev_ivar(entry, @"menuItem") ? @"combobox" : @"button",
                                  label.length ? label : item.label, on, viewer(), place)];
    }
}

/// The view that draws surface `sid` of a window: the page, or what a sheet or a popover shows.
static NSView *dev_surface_in(NSView *in, uint32_t sid) {
    if ([in isKindOfClass:NSClassFromString(@"BKCanvasView")] && [in bkSurfaceId] == sid) return in;
    for (NSView *v in in.subviews) {
        NSView *found = dev_surface_in(v, sid);
        if (found) return found;
    }
    return nil;
}

static NSView *dev_surface(BkWindowSlot *slot, uint32_t sid) {
    if (!sid || sid == (uint32_t)slot->handle) return (NSView *)slot->canvas;
    for (NSWindow *win in NSApp.windows) {
        NSView *found = win.isVisible ? dev_surface_in(win.contentView, sid) : nil;
        if (found && [found bkHandle] == slot->handle) return found;
    }
    return nil;
}

/// Cancel and the button that confirms are the sheet's own.
static NSButton *dev_button_named(NSView *in, NSString *title) {
    if ([in isKindOfClass:NSButton.class] && !in.isHiddenOrHasHiddenAncestor && [((NSButton *)in).title isEqual:title]) return (NSButton *)in;
    for (NSView *v in in.subviews) {
        NSButton *found = dev_button_named(v, title);
        if (found) return found;
    }
    return nil;
}

/// Says where what the frame drew is, for the mouse.
static void dev_place(BkWindowSlot *slot, BKDevNode *n) {
    NSArray<NSNumber *> *b = n.json[@"bounds"];
    NSView *view = dev_surface(slot, [n.route[@"d"] unsignedIntValue]);
    if (b.count == 4) {
        if (!view) return;
        NSRect r = NSMakeRect(b[0].doubleValue, b[1].doubleValue, b[2].doubleValue, b[3].doubleValue);
        n.view = view;
        n.drawn = YES;
        n.where = ^{ return view.window ? [view convertRect:r toView:nil] : NSZeroRect; };
        return;
    }
    if (![n.group isEqual:@"sheet"]) return;
    NSButton *button = dev_button_named(slot->window.attachedSheet.contentView.superview, dev_text(n.json, @"label"));
    if (!button) return;
    n.view = button;
    n.where = ^{ return dev_seen(button, button.bounds); };
}

/// Puts the window's own controls among `nodes`, and fills in where the toolbar's are.
static void dev_add_native(BkWindowSlot *slot, NSDictionary *tree, NSDictionary<NSNumber *, NSString *> *names, NSMutableArray<BKDevNode *> *nodes) {
    for (BKDevNode *n in nodes) dev_place(slot, n);
    NSView *canvas = (NSView *)slot->canvas;
    // Behind a sheet nothing can be used
    if (!canvas.window || canvas.window.attachedSheet || dev_text(tree, @"sheet").length) return;
    NSMutableArray<BKDevNode *> *native = [NSMutableArray array], *bar = [NSMutableArray array];
    dev_sidebar(canvas, names, native);
    dev_toolbar(canvas, names, bar);
    for (BKDevNode *n in native) n.json[@"bounds"] = dev_frame(canvas, n.where());
    for (BKDevNode *n in bar) {
        n.json[@"bounds"] = dev_frame(canvas, n.where());
        BKDevNode *same = nil;
        for (BKDevNode *o in nodes) if ([o.group isEqual:@"toolbar"] && !o.view && [o.json[@"id"] isEqual:n.json[@"id"]]) { same = o; break; }
        if (!same) {
            [native addObject:n];
            continue;
        }
        // The app knows it too: it stays one control, with the app's way to press it
        same.view = n.view;
        same.where = n.where;
        same.json[@"bounds"] = n.json[@"bounds"];
        [nodes removeObjectIdenticalTo:same];
        [native addObject:same];
    }
    [nodes insertObjects:native atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, native.count)]];
}

// --- The mouse ---

static NSWindow *g_front;   // says that it is the key window, while an event is on its way to it
static NSMutableArray<NSString *> *g_menu; // what the menu that a click opened has

/// Makes windows of this class say so.
static void dev_stand_in(NSWindow *win) {
    static NSMutableSet *done;
    if (!done) done = [NSMutableSet set];
    Class cls = object_getClass(win);
    if ([done containsObject:cls]) return;
    [done addObject:cls];
    for (NSString *name in @[ @"isKeyWindow", @"isMainWindow" ]) {
        SEL sel = NSSelectorFromString(name);
        BOOL (*was)(id, SEL) = (BOOL (*)(id, SEL))class_getMethodImplementation(cls, sel);
        IMP now = imp_implementationWithBlock(^BOOL(NSWindow *me) { return me == g_front || was(me, sel); });
        class_replaceMethod(cls, sel, now, "c@:");
    }
}

static NSEvent *dev_event(NSWindow *win, NSEventType type, NSPoint p, NSInteger clicks) {
    static NSInteger number = 0;
    BOOL up = type == NSEventTypeLeftMouseUp || type == NSEventTypeRightMouseUp;
    return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:CACurrentMediaTime() windowNumber:win.windowNumber
                               context:nil eventNumber:++number clickCount:clicks pressure:up ? 0.0f : 1.0f];
}

/// The view that a press at `p` goes to.
static NSView *dev_hit(NSWindow *win, NSPoint p) { return [win.contentView.superview hitTest:p]; }

/// The next event of the kind `mask` that nobody took out of the app's queue.
static NSEvent *dev_left_over(NSEventMask mask) {
    return [NSApp nextEventMatchingMask:mask untilDate:NSDate.distantPast inMode:NSEventTrackingRunLoopMode dequeue:YES];
}

/// A menu waits for the person, in front of everything. This one is only read.
static void dev_watch_menus(void) {
    static id seen;
    if (seen) return;
    seen = [NSNotificationCenter.defaultCenter addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (!g_menu) return;
        NSMenu *menu = note.object;
        for (NSMenuItem *item in menu.itemArray) {
            if (item.isSeparatorItem || item.isHidden || !item.title.length) continue;
            [g_menu addObject:item.isEnabled ? item.title : [item.title stringByAppendingString:@" (disabled)"]];
        }
        // It only goes away once it follows the mouse, which begins after this
        NSTimer *timer = [NSTimer timerWithTimeInterval:0.01 repeats:YES block:^(NSTimer *t) {
            if (g_menu) [menu cancelTrackingWithoutAnimation]; else [t invalidate];
        }];
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    }];
}

/// Clicks at `p`. What the click opened comes back in `g_menu`.
static void dev_click(NSWindow *win, NSPoint p, BOOL right, BOOL twice) {
    dev_stand_in(win);
    dev_watch_menus();
    NSEventType down = right ? NSEventTypeRightMouseDown : NSEventTypeLeftMouseDown, up = right ? NSEventTypeRightMouseUp : NSEventTypeLeftMouseUp;
    NSWindow *before = g_front;
    g_menu = [NSMutableArray array];
    for (NSInteger i = 1; i <= (twice ? 2 : 1); i++) {
        g_front = win;
        // A control that follows the mouse waits in here for the button to go up, so that has to be in the queue already
        [NSApp postEvent:dev_event(win, up, p, i) atStart:NO];
        [win sendEvent:dev_event(win, down, p, i)];
        NSEvent *left = dev_left_over(right ? NSEventMaskRightMouseUp : NSEventMaskLeftMouseUp);
        if (left) [win sendEvent:left];
        g_front = before;
    }
}

/// Scrolls the sidebar so that the row shows.
static void dev_reveal(BKDevNode *n) {
    NSOutlineView *list = (NSOutlineView *)n.view;
    if (!n.item || ![list isKindOfClass:NSOutlineView.class]) return;
    NSInteger row = [list rowForItem:n.item];
    if (row >= 0) [list scrollRowToVisible:row];
}

/// Where in the window to press for `n`, `down` of the way from its top. Returns what is wrong, or nil.
static NSString *dev_aim(BKDevNode *n, CGFloat down, NSPoint *p) {
    if (n.where && NSIsEmptyRect(n.where())) dev_reveal(n);
    NSRect r = n.where ? n.where() : NSZeroRect;
    if (NSIsEmptyRect(r)) return [NSString stringWithFormat:@"%@ shows nowhere in the window, so the mouse can't reach it", dev_say(n)];
    *p = NSMakePoint(NSMidX(r), NSMaxY(r) - r.size.height * down);
    return nil;
}

/// What keeps a press at `p` from getting to `n`, or nil.
static NSString *dev_missed(BKDevNode *n, NSPoint p, NSView *hit) {
    NSView *want = n.view;
    BOOL ok;
    if (n.item) { // of the sidebar: the list, or something in this very row
        NSOutlineView *list = (NSOutlineView *)want;
        ok = [hit isDescendantOf:list] && [list rowAtPoint:[list convertPoint:p fromView:nil]] == [list rowForItem:n.item];
    } else if (n.drawn) { // AppKit's own fields stand over the page. The frame decides about the rest
        ok = [hit isDescendantOf:want.window.contentView] && ![hit.enclosingScrollView.documentView isKindOfClass:NSOutlineView.class]
            && ![hit isKindOfClass:NSClassFromString(@"BKDevErrorView")];
    } else {
        ok = [hit isDescendantOf:want] || ([want isDescendantOf:hit] && [NSStringFromClass(hit.class) isEqual:@"NSToolbarItemViewer"]);
    }
    if (ok) return nil;
    return [NSString stringWithFormat:@"a press in the middle of %@ lands on %@ and not on it", dev_say(n), hit ? NSStringFromClass(hit.class) : @"nothing"];
}

// --- Dragging ---

/// Stands in for AppKit's drag session, which would follow the real pointer. It carries what the view put on the pasteboard
/// and tells the views under it what a session does.
@interface BKDevDrag : NSObject <NSDraggingInfo>
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) BKDevNode *from, *to;
@property (nonatomic, copy) NSPoint (^goal)(void);               // where to let go, which moves with what makes way
@property (nonatomic, assign) NSPoint start, at;
@property (nonatomic, strong) NSArray<NSDraggingItem *> *items; // nil until the view began a drag
@property (nonatomic, strong) id source;
@property (nonatomic, strong) NSPasteboard *board;
@property (nonatomic, weak) NSView *held;                       // whose gesture began the drag
@property (nonatomic, strong) NSView<NSDraggingDestination> *over;
@property (nonatomic, assign) NSDragOperation operation;
@property (nonatomic, assign) int step, rest;
@property (nonatomic, copy) void (^done)(NSString *error, NSString *what);
@property (assign) BOOL animatesToDestination, animatesToStartingPositionsOnCancelOrFail;
@property (assign) NSInteger numberOfValidItemsForDrop, draggingLeaderIndex;
@property (assign) NSDraggingFormation draggingFormation;
@end

static BKDevDrag *g_drag;
static NSDraggingSession *(*g_begin_drag)(id, SEL, NSArray *, id, id), *(*g_begin_drag_gesture)(id, SEL, NSArray *, id, id);

@implementation BKDevDrag
- (NSWindow *)draggingDestinationWindow { return self.window; }
- (NSDragOperation)draggingSourceOperationMask {
    id s = self.source;
    if (![s respondsToSelector:@selector(draggingSession:sourceOperationMaskForDraggingContext:)]) return NSDragOperationEvery;
    return [s draggingSession:(NSDraggingSession *)self sourceOperationMaskForDraggingContext:NSDraggingContextWithinApplication];
}
- (NSPoint)draggingLocation { return self.at; }
- (NSPoint)draggedImageLocation { return self.at; }
- (NSImage *)draggedImage { return nil; }
- (NSPasteboard *)draggingPasteboard { return self.board; }
- (id)draggingSource { return self.source; }
- (NSInteger)draggingSequenceNumber { return 1; }
- (NSSpringLoadingHighlight)springLoadingHighlight { return NSSpringLoadingHighlightNone; }
- (void)resetSpringLoading {}
- (void)slideDraggedImageTo:(NSPoint)p { (void)p; }
- (NSArray<NSString *> *)namesOfPromisedFilesDroppedAtDestination:(NSURL *)url { (void)url; return nil; }
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)options forView:(NSView *)view classes:(NSArray<Class> *)classes
                            searchOptions:(NSDictionary<NSPasteboardReadingOptionKey, id> *)search
                               usingBlock:(void (^)(NSDraggingItem *, NSInteger, BOOL *))block {
    (void)options; (void)view; (void)classes; (void)search;
    [self.items enumerateObjectsUsingBlock:^(NSDraggingItem *item, NSUInteger i, BOOL *stop) { block(item, (NSInteger)i, stop); }];
}

// AppKit's lists ask their session for more than its interface has. The answer to all of that is no, 0 or nothing
- (NSMethodSignature *)methodSignatureForSelector:(SEL)s {
    return [super methodSignatureForSelector:s] ?: [NSDraggingSession instanceMethodSignatureForSelector:s];
}
- (void)forwardInvocation:(NSInvocation *)call {
    NSUInteger n = call.methodSignature.methodReturnLength;
    if (n) [call setReturnValue:[NSMutableData dataWithLength:n].mutableBytes];
}

- (void)send:(NSEventType)type at:(NSPoint)p {
    g_front = self.window;
    [self.window sendEvent:dev_event(self.window, type, p, 1)];
    g_front = nil;
}

/// The view that a drag at `p` is for: the innermost one that takes what it carries.
- (NSView<NSDraggingDestination> *)destinationAt:(NSPoint)p {
    for (NSView *v = dev_hit(self.window, p); v; v = v.superview) {
        if (v.registeredDraggedTypes.count && [self.board availableTypeFromArray:v.registeredDraggedTypes]) return (NSView<NSDraggingDestination> *)v;
    }
    return nil;
}

- (void)moveTo:(NSPoint)p {
    self.at = p;
    NSView<NSDraggingDestination> *next = [self destinationAt:p];
    if (next != self.over) {
        if ([self.over respondsToSelector:@selector(draggingExited:)]) [self.over draggingExited:self];
        self.over = next;
        self.operation = [next respondsToSelector:@selector(draggingEntered:)] ? [next draggingEntered:self] : NSDragOperationNone;
    } else if ([next respondsToSelector:@selector(draggingUpdated:)]) {
        self.operation = [next draggingUpdated:self];
    }
}

- (void)letGo {
    BOOL ok = self.over && self.operation != NSDragOperationNone && [self.over prepareForDragOperation:self] && [self.over performDragOperation:self];
    if (ok && [self.over respondsToSelector:@selector(concludeDragOperation:)]) [self.over concludeDragOperation:self];
    else if (!ok && [self.over respondsToSelector:@selector(draggingExited:)]) [self.over draggingExited:self];
    NSDragOperation op = ok ? self.operation : NSDragOperationNone;
    if ([self.source respondsToSelector:@selector(draggingSession:endedAtPoint:operation:)]) {
        [self.source draggingSession:(NSDraggingSession *)self endedAtPoint:[self.window convertPointToScreen:self.at] operation:op];
    }
    [self finish:ok ? nil : [NSString stringWithFormat:@"%@ can't be dropped on %@", dev_say(self.from), dev_say(self.to)]];
}

- (void)finish:(NSString *)error {
    void (^done)(NSString *, NSString *) = self.done;
    self.done = nil;
    [self.board releaseGlobally];
    g_drag = nil;
    // A session takes the button's way up for itself, and what began it is to hear that all is over. This one has to say so
    for (NSGestureRecognizer *g in self.held.gestureRecognizers) {
        if (!g.isEnabled) continue;
        g.enabled = NO;
        g.enabled = YES;
    }
    if (self.held) [self send:NSEventTypeLeftMouseUp at:self.at];
    if (done) done(error, NSStringFromClass(self.over.class));
}

/// One move of the mouse, 60 times a second, so that what slides out of the way is seen to.
- (void)tick {
    if (!self.window.isVisible) return [self finish:@"the window closed during the drag"];
    if (!self.items) {
        // A page hears of the mouse in its next frame, and only then begins
        if (++self.step > 40) {
            [self send:NSEventTypeLeftMouseUp at:self.at];
            return [self finish:[NSString stringWithFormat:@"%@ can't be dragged", dev_say(self.from)]];
        }
        self.at = NSMakePoint(self.start.x + 6.0 + (CGFloat)(self.step % 2), self.start.y - 6.0);
        [self send:NSEventTypeLeftMouseDragged at:self.at];
        if (self.items) self.step = 0;
        return;
    }
    NSPoint end = self.goal();
    const int steps = 24;
    if (++self.step <= steps) {
        CGFloat t = (CGFloat)self.step / (CGFloat)steps, e = t * t * (3.0 - 2.0 * t);
        [self moveTo:NSMakePoint(self.start.x + (end.x - self.start.x) * e, self.start.y + (end.y - self.start.y) * e)];
        return;
    }
    self.rest = hypot(end.x - self.at.x, end.y - self.at.y) < 0.5 ? self.rest + 1 : 0;
    [self moveTo:end];
    if (self.rest >= 6 || self.step > steps + 60) [self letGo];
}
@end

/// Takes over from the session that a view would begin during `bk act drag`. Any other goes on as AppKit's own.
static NSDraggingSession *dev_take_drag(NSView *view, NSArray<NSDraggingItem *> *items, id source) {
    BKDevDrag *drag = g_drag;
    if (!drag || drag.items || view.window != drag.window) return nil;
    drag.source = source;
    drag.board = [NSPasteboard pasteboardWithUniqueName];
    [drag.board writeObjects:[items valueForKey:@"item"]];
    drag.items = items;
    // AppKit tells a list that its rows are on their way once the session exists
    if ([source isKindOfClass:NSTableView.class]) [source draggingSession:(id)drag willBeginAtPoint:[drag.window convertPointToScreen:drag.start]];
    return (NSDraggingSession *)drag;
}
static NSDraggingSession *dev_begin_drag(NSView *view, SEL cmd, NSArray<NSDraggingItem *> *items, id event, id source) {
    return dev_take_drag(view, items, source) ?: g_begin_drag(view, cmd, items, event, source);
}
static NSDraggingSession *dev_begin_drag_gesture(NSView *view, SEL cmd, NSArray<NSDraggingItem *> *items, id gesture, id source) {
    NSDraggingSession *taken = dev_take_drag(view, items, source);
    if (taken) g_drag.held = view;
    return taken ?: g_begin_drag_gesture(view, cmd, items, gesture, source);
}

/// Has every drag that a view begins come by here: from an event, or from a gesture as the tables of newer systems do.
static void dev_watch_drags(void) {
    static BOOL on;
    if (on) return;
    on = YES;
    Method event = class_getInstanceMethod(NSView.class, @selector(beginDraggingSessionWithItems:event:source:));
    g_begin_drag = (NSDraggingSession *(*)(id, SEL, NSArray *, id, id))method_setImplementation(event, (IMP)dev_begin_drag);
    Method gesture = class_getInstanceMethod(NSView.class, NSSelectorFromString(@"beginDraggingSessionWithItems:gesture:source:"));
    if (gesture) g_begin_drag_gesture = (NSDraggingSession *(*)(id, SEL, NSArray *, id, id))method_setImplementation(gesture, (IMP)dev_begin_drag_gesture);
}

/// Which place among the cards something dropped on `to` gets, or -1 if `to` is no card. On a card that is its place, and the
/// card makes way. On the heading it is the last.
static NSInteger dev_card_place(NSView *grid, BKDevNode *from, BKDevNode *to, NSString *at) {
    NSArray<NSView *> *cards = [grid cards];
    NSUInteger was = [cards indexOfObjectIdenticalTo:from.view], over = [cards indexOfObjectIdenticalTo:to.view];
    if ([to.json[@"id"] isEqual:@"nav/pinned"]) return (NSInteger)cards.count - (was != NSNotFound ? 1 : 0);
    if (over == NSNotFound) return -1;
    NSInteger without = (NSInteger)over - (was != NSNotFound && was < over ? 1 : 0);
    return [at isEqual:@"before"] ? without : [at isEqual:@"after"] ? without + 1 : (NSInteger)over;
}

/// Drags `from` to the middle of `to`, or with `at` to just "before" or "after" it.
static NSString *dev_drag(BKDevNode *from, BKDevNode *to, NSString *at, void (^done)(NSString *, NSString *)) {
    if (g_drag) return @"the app still works on another drag";
    BKDevDrag *drag = [BKDevDrag new];
    NSPoint p, q;
    NSString *error = dev_aim(from, 0.5, &p);
    if (error) return error;
    drag.window = from.view.window;
    error = dev_missed(from, p, dev_hit(drag.window, p));
    if (error) return error;
    CGFloat down = [at isEqual:@"before"] ? 0.12 : [at isEqual:@"after"] ? 0.88 : 0.5;
    BOOL heading = [to.json[@"id"] isEqual:@"nav/pinned"];
    if (!heading && (error = dev_aim(to, down, &q))) return error;
    if (to.view.window != drag.window && !heading) return [NSString stringWithFormat:@"%@ is in another window", dev_say(to)];
    NSView *grid = heading ? to.view : to.view.superview;
    NSInteger place = heading || [to.json[@"role"] isEqual:@"card"] ? dev_card_place(grid, from, to, at) : -1;
    __weak BKDevDrag *weak = drag;
    drag.goal = ^NSPoint {
        NSPoint now = weak.at;
        if (place >= 0) {
            if (!grid.superview) return now;
            // The cards' places stand still. One in a new line is there once the drag is above them
            NSRect r = [grid frameOfPlace:(NSUInteger)place], all = grid.bounds;
            return [grid convertPoint:NSMakePoint(NSMidX(r), fmin(NSMidY(r), NSMaxY(all) - 4.0)) toView:nil];
        }
        NSRect r = to.where ? to.where() : NSZeroRect;
        return NSIsEmptyRect(r) ? now : NSMakePoint(NSMidX(r), NSMaxY(r) - r.size.height * down);
    };
    dev_watch_drags();
    drag.from = from;
    drag.to = to;
    drag.start = drag.at = p;
    drag.done = done;
    g_drag = drag;
    NSWindow *win = drag.window;
    dev_stand_in(win);
    // A list follows the mouse in a loop of its own until the drag begins, so all it needs is in the queue. The button that
    // goes up at last ends that loop if no drag begins.
    for (int i = 1; i <= 2; i++) [NSApp postEvent:dev_event(win, NSEventTypeLeftMouseDragged, NSMakePoint(p.x + 4.0 * i, p.y - 4.0 * i), 1) atStart:NO];
    [NSApp postEvent:dev_event(win, NSEventTypeLeftMouseUp, NSMakePoint(p.x + 8.0, p.y - 8.0), 1) atStart:NO];
    [drag send:NSEventTypeLeftMouseDown at:p];
    for (NSEvent *e; (e = dev_left_over(NSEventMaskLeftMouseDragged));) {
        g_front = win;
        if (!drag.items) [win sendEvent:e];
        g_front = nil;
    }
    BOOL waits = dev_left_over(NSEventMaskLeftMouseUp) != nil;
    if (!drag.items && !waits) {
        [drag finish:[NSString stringWithFormat:@"%@ can't be dragged", dev_say(from)]];
        return nil;
    }
    NSTimer *timer = [NSTimer timerWithTimeInterval:1.0 / 60.0 repeats:YES block:^(NSTimer *t) {
        if (g_drag == drag) [drag tick]; else [t invalidate];
    }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    return nil;
}
