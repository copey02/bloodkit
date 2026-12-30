// ----------------------------------------------------------------------------
// Hosted Native macOS NSToolbar (Real AppKit NSToolbar + NSToolbarPlatterView +
// NSSearchToolbarItem + NSMenuToolbarItem + ExtraLarge NSSegmentedControl)
// ----------------------------------------------------------------------------

@interface BKMacToolbarEntry : NSObject
@property (nonatomic, assign) uint32_t itemId;
@property (nonatomic, assign) uint32_t kind;
@property (nonatomic, copy) NSString *ident;
@property (nonatomic, strong) NSToolbarItem *toolbarItem;
@property (nonatomic, strong) NSSegmentedControl *segmentedControl;
@property (nonatomic, strong) NSLayoutConstraint *overWhole;   // tabs over the inspector: as wide as they are
@property (nonatomic, strong) NSLayoutConstraint *overWidth;   // or cut off
@property (nonatomic, assign) CGFloat buttonWidth;             // of a button over the inspector, 0 until it was shown
@property (nonatomic, assign) BOOL over;                       // it stands over the inspector and goes with its edge
@property (nonatomic, strong) NSSlider *sliderControl;
@property (nonatomic, strong) NSLayoutConstraint *sliderWidthConstraint;
@property (nonatomic, strong) NSLayoutConstraint *searchWidthConstraint;
@property (nonatomic, strong) NSToolbarItemGroup *groupItem;
@property (nonatomic, copy) NSArray<NSToolbarItem *> *groupSubitems;
@property (nonatomic, assign) uint32_t groupDisabledMask;
@property (nonatomic, strong) NSToolbarItemGroup *tabsGroup;        // the page's tabs; those over the inspector are a `segmentedControl`
@property (nonatomic, assign) BOOL tabsHavePictures;
@property (nonatomic, strong) NSButton *filledButton;               // a prominent button before macOS 26
@property (nonatomic, strong) NSSearchToolbarItem *searchItem;
@property (nonatomic, strong) NSMenuToolbarItem *menuItem;
@property (nonatomic, assign) BOOL disabled;
@property (nonatomic, assign) BOOL dirtyClicked;
@property (nonatomic, assign) BOOL dirtyChanged;
@property (nonatomic, assign) BOOL dirtySubmitted;
@property (nonatomic, assign) BOOL isFocused;
@property (nonatomic, assign) BOOL suppressing;
@property (nonatomic, assign) double suppressSyncUntil;
@property (nonatomic, assign) double liveValue;
@property (nonatomic, assign) double lastAppValue;
@property (nonatomic, copy) NSString *liveText;
@property (nonatomic, copy) NSString *lastEmittedText;
@property (nonatomic, copy) NSString *lastNativeText;
@property (nonatomic, assign) uint32_t nativeRev;
@property (nonatomic, copy) NSString *lastLabel;
@property (nonatomic, copy) NSString *lastTitle;
@property (nonatomic, copy) NSString *lastSymbol;
@property (nonatomic, copy) NSString *lastTooltip;
@property (nonatomic, copy) NSString *lastItems;
@property (nonatomic, copy) NSString *lastPlaceholder;
@property (nonatomic, copy) NSData *lastMenuBytes;
@property (nonatomic, copy) NSData *lastMenuStrBytes;
@end

@implementation BKMacToolbarEntry
@end

@implementation BKMacHostedToolbarManager {
    uint64_t _handle;
    __weak BKCanvasView *_canvas;
    NSMutableDictionary<NSString *, BKMacToolbarEntry *> *_entries;
    NSMutableDictionary<NSNumber *, BKMacToolbarEntry *> *_entriesById;
    NSMutableArray<NSToolbarItemIdentifier> *_orderedIds;
    NSArray<NSToolbarItemIdentifier> *_wantedIds;   // all that the app asked for, in the toolbar or not
    NSArray<BKMacToolbarEntry *> *_over;            // those over the inspector, from the left
    CGFloat _overFor;                               // how much of the inspector they were last placed for
    BOOL _overRests;                                // and whether that was all of it
    BOOL _active;
    BOOL _compact;
    NSArray<NSToolbarItemIdentifier> *_givenIds;    // `_wantedIds` before the person arranged them
    BOOL _autosaves;                                // their arrangement outlives the app
    BOOL _placing;                                  // we move items, not the person
    BOOL _arranging;                                // they just did, and it is yet to be kept
    NSInteger _appDisplay;                          // the last display mode that the app asked for, -1 before the first
    __weak NSToolbar *_followed;                    // whose display mode is observed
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
    _entries = [NSMutableDictionary dictionary];
    _entriesById = [NSMutableDictionary dictionary];
    _orderedIds = [NSMutableArray array];
    _appDisplay = -1;
    return self;
}

- (void)shutdown {
    [self follow:nil];
    for (BKMacToolbarEntry *e in _entries.allValues) {
        if (e.searchItem) {
            e.searchItem.searchField.delegate = nil;
            e.searchItem.searchField.target = nil;
            e.searchItem.searchField.action = nil;
        }
        if (e.segmentedControl) {
            e.segmentedControl.target = nil;
            e.segmentedControl.action = nil;
        }
        e.filledButton.target = nil;
        if (e.sliderControl) {
            e.sliderControl.target = nil;
            e.sliderControl.action = nil;
        }
        for (NSToolbarItem *sub in e.groupSubitems) {
            sub.target = nil;
            sub.action = nil;
        }
        e.toolbarItem.target = nil;
        e.toolbarItem.action = nil;
    }
    BkWindowSlot *slot = bk_slot_get(_handle);
    if (slot && slot->window && slot->window.toolbar && slot->window.toolbar.delegate == self) {
        slot->window.toolbar.delegate = nil;
    }
    _over = nil;
    [_entries removeAllObjects];
    [_entriesById removeAllObjects];
    [_orderedIds removeAllObjects];
    _active = NO;
}

- (void)invalidateSyncCache {
    _lastItemBytes = nil;
}

- (BOOL)pushEvent:(uint32_t)kind a:(uint32_t)a b:(uint32_t)b c:(uint32_t)c x:(float)x text:(NSString *)text {
    BkWindowSlot *slot = bk_slot_get(_handle);
    if (!slot) return NO;
    double ts = CACurrentMediaTime();
    BkEvent ev = {0};
    ev.kind = kind;
    ev.a = a;
    ev.b = b;
    ev.c = c;
    ev.x = x;
    ev.timestamp_s = ts;
    if (!bk_ring_set_field_text(slot, &ev, text)) return NO;
    bk_slot_push_event(slot, ev);

    BkEvent wk = {0};
    wk.kind = BK_EV_WAKE;
    wk.a = a;
    wk.timestamp_s = ts;
    bk_slot_push_event(slot, wk);
    if (_canvas) [_canvas requestDisplayLinkWake:YES];
    return YES;
}

// --- NSToolbarDelegate & NSToolbarItemValidation ---

static NSToolbarItemIdentifier const BKToolbarSidebarTrackId   = @"bk.tb.track.sidebar";
static NSToolbarItemIdentifier const BKToolbarInspectorTrackId = @"bk.tb.track.inspector";

/// Whether a button can be filled with a colour. Before macOS 26 it takes a button of our own.
static BOOL bk_toolbar_has_prominence(void) {
    if (@available(macOS 26.0, *)) return YES;
    return NO;
}

/// What tabs are called: "Files", or "sf:folder|Files" for one with a symbol.
static NSArray<NSString *> *bk_toolbar_tab_names(NSString *tabs) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *face in tabs.length > 0 ? [tabs componentsSeparatedByString:@"\t"] : @[]) {
        [names addObject:[face hasPrefix:@"sf:"] ? [[face substringFromIndex:3] componentsSeparatedByString:@"|"].lastObject : face];
    }
    return names;
}

static BOOL bk_toolbar_is_space(NSToolbarItemIdentifier ident) {
    return [ident isEqualToString:NSToolbarFlexibleSpaceItemIdentifier] || [ident isEqualToString:NSToolbarSpaceItemIdentifier];
}

/// The items that belong to the window and not to the person: what shows and hides its panes, Back, and what stands over the
/// inspector and comes and goes with it.
- (NSSet<NSToolbarItemIdentifier> *)toolbarImmovableItemIdentifiers:(NSToolbar *)toolbar {
    (void)toolbar;
    NSMutableSet<NSToolbarItemIdentifier> *fixed = [NSMutableSet setWithObjects:NSToolbarToggleSidebarItemIdentifier,
        BKToolbarSidebarTrackId, BKToolbarInspectorTrackId, nil];
    if (@available(macOS 14.0, *)) [fixed addObject:NSToolbarToggleInspectorItemIdentifier];
    for (BKMacToolbarEntry *e in _entries.allValues) if (e.over || e.toolbarItem.navigational) [fixed addObject:e.ident];
    return fixed;
}

- (void)toolbarWillAddItem:(NSNotification *)note { [self personMoved:note.object]; }
- (void)toolbarDidRemoveItem:(NSNotification *)note { [self personMoved:note.object]; }

- (NSArray<NSToolbarItemIdentifier> *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    if (toolbar.allowsUserCustomization) { // the palette shows them in this order
        NSMutableOrderedSet<NSToolbarItemIdentifier> *all = [NSMutableOrderedSet orderedSetWithArray:_givenIds ?: @[]];
        [all addObject:NSToolbarSpaceItemIdentifier];
        [all addObject:NSToolbarFlexibleSpaceItemIdentifier];
        return all.array;
    }
    NSMutableArray<NSToolbarItemIdentifier> *all = [NSMutableArray arrayWithArray:_entries.allKeys];
    [all addObject:NSToolbarFlexibleSpaceItemIdentifier];
    [all addObject:NSToolbarSpaceItemIdentifier];
    [all addObject:NSToolbarToggleSidebarItemIdentifier];
    [all addObject:BKToolbarSidebarTrackId];
    [all addObject:BKToolbarInspectorTrackId];
    if (@available(macOS 11.0, *)) {
        [all addObject:NSToolbarSidebarTrackingSeparatorItemIdentifier];
    }
    if (@available(macOS 14.0, *)) {
        [all addObject:NSToolbarInspectorTrackingSeparatorItemIdentifier];
        [all addObject:NSToolbarToggleInspectorItemIdentifier];
    }
    return all;
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    return [_orderedIds copy];
}

// --- What the person makes of the toolbar ---
//
// One toolbar serves every page of a window, so its items change as the app goes from page to page. AppKit's autosave would
// keep one list for all of them, and share it with every open window. This keeps a list for each set of items instead.

static NSString *const kToolbarArrangements = @"BloodKitToolbarArrangements";
static NSString *const kToolbarDisplay = @"BloodKitToolbarDisplayMode";
static NSNotificationName const BKToolbarArrangedNotification = @"BKToolbarArranged";

/// For the items that the app gave (`given`), what the person left of them in which order (`kept`). The last one is first.
static NSMutableArray<NSDictionary<NSString *, NSArray<NSString *> *> *> *bk_toolbar_arrangements(BOOL saved) {
    static NSMutableArray<NSDictionary<NSString *, NSArray<NSString *> *> *> *all = nil;
    if (!all) {
        all = [NSMutableArray array];
        for (id one in saved ? [NSUserDefaults.standardUserDefaults arrayForKey:kToolbarArrangements] : nil) {
            if ([one isKindOfClass:NSDictionary.class] && [one[@"given"] isKindOfClass:NSArray.class] && [one[@"kept"] isKindOfClass:NSArray.class]) [all addObject:one];
        }
    }
    return all;
}

/// `ids` as the person wants them. What the app has added since they arranged them goes where the app has it.
- (NSArray<NSToolbarItemIdentifier> *)arranged:(NSArray<NSToolbarItemIdentifier> *)ids {
    NSUInteger own = 0, most = 0;
    for (NSToolbarItemIdentifier i in ids) if (_entries[i]) own++;
    NSDictionary<NSString *, NSArray<NSString *> *> *mine = nil;
    for (NSDictionary<NSString *, NSArray<NSString *> *> *one in bk_toolbar_arrangements(_autosaves)) {
        NSUInteger same = 0;
        for (NSString *i in one[@"given"]) if (_entries[i] && [ids containsObject:i]) same++;
        if (same > most) { most = same; mine = one; }
    }
    if (most * 2u <= own) return ids; // of another page
    NSSet<NSToolbarItemIdentifier> *fixed = [self toolbarImmovableItemIdentifiers:_followed];
    NSMutableArray<NSToolbarItemIdentifier> *out = [NSMutableArray array];
    for (NSString *i in mine[@"kept"]) {
        if (bk_toolbar_is_space(i) || ([ids containsObject:i] && ![out containsObject:i])) [out addObject:i];
    }
    for (NSUInteger k = 0; k < ids.count; k++) {
        NSToolbarItemIdentifier i = ids[k];
        if (bk_toolbar_is_space(i) || [out containsObject:i] || ([mine[@"given"] containsObject:i] && ![fixed containsObject:i])) continue;
        NSUInteger at = 0;
        for (NSUInteger j = k; j-- > 0u && at == 0u;) {
            if (!bk_toolbar_is_space(ids[j]) && [out containsObject:ids[j]]) at = [out indexOfObject:ids[j]] + 1u;
        }
        [out insertObject:i atIndex:at];
    }
    return out;
}

/// AppKit says so for each item, and a drag takes one out before it puts it back.
- (void)personMoved:(NSToolbar *)tb {
    if (_placing || _arranging || !_active || tb != _followed || !tb.allowsUserCustomization) return;
    _arranging = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ [self keepArrangement:tb]; });
}

- (void)keepArrangement:(NSToolbar *)tb {
    _arranging = NO;
    if (!_active || tb.delegate != self) return;
    NSMutableArray<NSString *> *kept = [NSMutableArray array], *given = [(_givenIds ?: @[]) mutableCopy];
    for (NSToolbarItem *it in tb.items) [kept addObject:it.itemIdentifier];
    for (BKMacToolbarEntry *e in _over) if (![kept containsObject:e.ident]) [given removeObject:e.ident]; // gone with the inspector
    NSMutableArray<NSDictionary<NSString *, NSArray<NSString *> *> *> *all = bk_toolbar_arrangements(_autosaves);
    for (NSUInteger i = all.count; i-- > 0u;) if ([all[i][@"given"] isEqualToArray:given]) [all removeObjectAtIndex:i];
    [all insertObject:@{@"given": given, @"kept": kept} atIndex:0];
    if (all.count > 32u) [all removeLastObject];
    if (_autosaves) [NSUserDefaults.standardUserDefaults setObject:all forKey:kToolbarArrangements];
    [NSNotificationCenter.defaultCenter postNotificationName:BKToolbarArrangedNotification object:self];
}

/// Another window's toolbar was arranged, or this one was, or shows its names now.
- (void)onArranged:(NSNotification *)note {
    (void)note;
    [self invalidateSyncCache];
    BkWindowSlot *slot = bk_slot_get(_handle);
    if (!slot || !_canvas) return;
    bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_WAKE, .d = (uint32_t)slot->handle});
    [_canvas requestDisplayLinkWake:YES];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change context:(void *)context {
    (void)keyPath; (void)change; (void)context;
    if (_placing) return;
    if (_autosaves) [NSUserDefaults.standardUserDefaults setInteger:(NSInteger)((NSToolbar *)object).displayMode forKey:kToolbarDisplay];
    [self onArranged:nil];
}

/// Only a toolbar that people can change is worth following. nil lets go of the one before.
- (void)follow:(NSToolbar *)tb {
    if (_followed == tb) return;
    [_followed removeObserver:self forKeyPath:@"displayMode"];
    [NSNotificationCenter.defaultCenter removeObserver:self name:BKToolbarArrangedNotification object:nil];
    _followed = tb;
    if (!tb) return;
    [tb addObserver:self forKeyPath:@"displayMode" options:0 context:NULL];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(onArranged:) name:BKToolbarArrangedNotification object:nil];
    NSInteger mode = _autosaves ? [NSUserDefaults.standardUserDefaults integerForKey:kToolbarDisplay] : 0;
    if (mode > 0 && mode <= (NSInteger)NSToolbarDisplayModeLabelOnly) {
        tb.displayMode = (NSToolbarDisplayMode)mode;
        _appDisplay = -2; // theirs, until the app asks for another
    }
}

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar
     itemForItemIdentifier:(NSToolbarItemIdentifier)itemIdentifier
 willBeInsertedIntoToolbar:(BOOL)flag {
    BKMacHostedSplitManager *sm = _canvas ? (BKMacHostedSplitManager *)[_canvas performSelector:@selector(splitManager)] : nil;
    if (@available(macOS 11.0, *)) {
        if ([itemIdentifier isEqualToString:BKToolbarSidebarTrackId] ||
            [itemIdentifier isEqualToString:NSToolbarSidebarTrackingSeparatorItemIdentifier]) {
            if (sm && sm.active && sm.splitView && sm.hasSidebar) {
                return [NSTrackingSeparatorToolbarItem trackingSeparatorToolbarItemWithIdentifier:itemIdentifier
                                                                                         splitView:sm.splitView
                                                                                      dividerIndex:sm.sidebarDividerIndex];
            }
            return nil;
        }
        if ([itemIdentifier isEqualToString:BKToolbarInspectorTrackId] ||
            [itemIdentifier isEqualToString:NSToolbarInspectorTrackingSeparatorItemIdentifier]) {
            if (sm && sm.active && sm.splitView && sm.hasInspector) {
                return [NSTrackingSeparatorToolbarItem trackingSeparatorToolbarItemWithIdentifier:itemIdentifier
                                                                                         splitView:sm.splitView
                                                                                      dividerIndex:sm.inspectorDividerIndex];
            }
            return nil;
        }
    }
    BKMacToolbarEntry *e = _entries[itemIdentifier];
    // The palette shows one of its own beside that of the toolbar
    if (e && !flag && toolbar.allowsUserCustomization) return [e.toolbarItem copy];
    return e ? e.toolbarItem : nil;
}

- (void)refreshTrackingSeparators {
    BkWindowSlot *slot = bk_slot_get(_handle);
    if (!slot || !slot->window || !slot->window.toolbar) return;
    NSToolbar *tb = slot->window.toolbar;
    NSMutableArray<NSNumber *> *reinsertIndices = [NSMutableArray array];
    NSMutableArray<NSToolbarItemIdentifier> *reinsertIds = [NSMutableArray array];
    for (NSUInteger i = 0; i < tb.items.count; i++) {
        NSToolbarItemIdentifier ident = tb.items[i].itemIdentifier;
        BOOL isTrack = [ident isEqualToString:BKToolbarSidebarTrackId] ||
                       [ident isEqualToString:BKToolbarInspectorTrackId];
        if (!isTrack) {
            if (@available(macOS 11.0, *)) {
                if ([ident isEqualToString:NSToolbarSidebarTrackingSeparatorItemIdentifier]) isTrack = YES;
            }
        }
        if (!isTrack) {
            if (@available(macOS 14.0, *)) {
                if ([ident isEqualToString:NSToolbarInspectorTrackingSeparatorItemIdentifier]) isTrack = YES;
            }
        }
        if (isTrack) {
            [reinsertIndices addObject:@(i)];
            [reinsertIds addObject:ident];
        }
    }
    BKMacHostedSplitManager *sm = _canvas ? (BKMacHostedSplitManager *)[_canvas performSelector:@selector(splitManager)] : nil;
    _placing = YES;
    for (NSInteger j = (NSInteger)reinsertIndices.count - 1; j >= 0; j--) {
        [tb removeItemAtIndex:reinsertIndices[(NSUInteger)j].integerValue];
    }
    for (NSUInteger j = 0; j < reinsertIndices.count; j++) {
        NSToolbarItemIdentifier ident = reinsertIds[j];
        BOOL isSidebarTrack = [ident isEqualToString:BKToolbarSidebarTrackId];
        BOOL isInspectorTrack = [ident isEqualToString:BKToolbarInspectorTrackId];
        if (@available(macOS 11.0, *)) {
            if ([ident isEqualToString:NSToolbarSidebarTrackingSeparatorItemIdentifier]) isSidebarTrack = YES;
        }
        if (@available(macOS 14.0, *)) {
            if ([ident isEqualToString:NSToolbarInspectorTrackingSeparatorItemIdentifier]) isInspectorTrack = YES;
        }
        if (isSidebarTrack && !(sm && sm.active && sm.hasSidebar)) continue;
        if (isInspectorTrack && !(sm && sm.active && sm.hasInspector)) continue;
        NSInteger idx = reinsertIndices[j].integerValue;
        if (idx > (NSInteger)tb.items.count) idx = (NSInteger)tb.items.count;
        [tb insertItemWithItemIdentifier:ident atIndex:idx];
    }
    _placing = NO;
    [self invalidateSyncCache];
}

- (void)refreshInspectorTrackingSeparator {
    BkWindowSlot *slot = bk_slot_get(_handle);
    if (!slot || !slot->window || !slot->window.toolbar) return;
    NSToolbar *tb = slot->window.toolbar;
    BKMacHostedSplitManager *sm = _canvas ? (BKMacHostedSplitManager *)[_canvas performSelector:@selector(splitManager)] : nil;
    NSMutableArray<NSNumber *> *indices = [NSMutableArray array];
    NSMutableArray<NSToolbarItemIdentifier> *ids = [NSMutableArray array];
    for (NSUInteger i = 0; i < tb.items.count; i++) {
        NSToolbarItemIdentifier ident = tb.items[i].itemIdentifier;
        BOOL isInspectorTrack = [ident isEqualToString:BKToolbarInspectorTrackId];
        if (!isInspectorTrack) {
            if (@available(macOS 14.0, *)) {
                if ([ident isEqualToString:NSToolbarInspectorTrackingSeparatorItemIdentifier]) isInspectorTrack = YES;
            }
        }
        if (isInspectorTrack) {
            [indices addObject:@(i)];
            [ids addObject:ident];
        }
    }
    _placing = YES;
    for (NSInteger j = (NSInteger)indices.count - 1; j >= 0; j--) {
        [tb removeItemAtIndex:indices[(NSUInteger)j].integerValue];
    }
    if (sm && sm.active && sm.hasInspector) {
        for (NSUInteger j = 0; j < indices.count; j++) {
            NSInteger idx = indices[j].integerValue;
            if (idx > (NSInteger)tb.items.count) idx = (NSInteger)tb.items.count;
            [tb insertItemWithItemIdentifier:ids[j] atIndex:idx];
        }
    }
    _placing = NO;
    [self invalidateSyncCache];
}

- (BOOL)validateToolbarItem:(NSToolbarItem *)item {
    BKMacToolbarEntry *e = _entries[item.itemIdentifier];
    if (e) return !e.disabled;
    for (BKMacToolbarEntry *cand in _entries.allValues) {
        if (cand.groupSubitems) {
            NSUInteger idx = [cand.groupSubitems indexOfObjectIdenticalTo:item];
            if (idx != NSNotFound) {
                return !cand.disabled && ((cand.groupDisabledMask & (1u << idx)) == 0u);
            }
        }
    }
    return item.enabled;
}

// --- Target / Action & Overflow Handlers ---

- (void)onToolbarButtonAction:(NSToolbarItem *)sender {
    BKMacToolbarEntry *e = _entries[sender.itemIdentifier];
    if (!e || e.disabled) return;
    e.dirtyClicked = YES;
    [self invalidateSyncCache];
    [self pushEvent:BK_EV_HOSTED_NAV_ACTION a:e.itemId b:0u c:0u x:0.0f text:nil];
}

- (void)onToolbarOverflowButton:(NSMenuItem *)sender {
    BKMacToolbarEntry *e = [sender.representedObject isKindOfClass:[NSString class]] ? _entries[sender.representedObject] : nil;
    if (e) [self onToolbarButtonAction:e.toolbarItem];
}

- (void)onToolbarFilledAction:(NSButton *)sender {
    for (BKMacToolbarEntry *e in _entries.allValues) if (e.filledButton == sender) { [self onToolbarButtonAction:e.toolbarItem]; return; }
}

- (void)onToolbarTabsAction:(NSToolbarItemGroup *)sender {
    BKMacToolbarEntry *e = _entries[sender.itemIdentifier];
    NSInteger idx = sender.selectedIndex;
    if (!e || e.suppressing || e.disabled || idx < 0) return;
    e.liveValue = (double)idx;
    e.dirtyChanged = YES;
    [self invalidateSyncCache];
    [self pushEvent:BK_EV_NATIVE_CONTROL_CHANGED a:e.itemId b:BK_NCTL_KIND_SEGMENTED c:(uint32_t)idx x:(float)idx text:nil];
}

- (void)onToolbarSliderAction:(NSSlider *)sender {
    BKMacToolbarEntry *e = nil;
    for (BKMacToolbarEntry *cand in _entries.allValues) {
        if (cand.sliderControl == sender) { e = cand; break; }
    }
    if (!e || e.suppressing || e.disabled) return;
    double v = sender.doubleValue;
    e.liveValue = v;
    e.dirtyChanged = YES;
    e.suppressSyncUntil = CACurrentMediaTime() + 0.15;
    [self invalidateSyncCache];
    [self pushEvent:BK_EV_NATIVE_CONTROL_CHANGED a:e.itemId b:BK_NCTL_KIND_SLIDER c:(uint32_t)llround(v) x:(float)v text:nil];
}

- (void)onToolbarGroupSubitemAction:(NSToolbarItem *)sender {
    BKMacToolbarEntry *e = nil;
    NSUInteger subIdx = NSNotFound;
    for (BKMacToolbarEntry *cand in _entries.allValues) {
        if (cand.groupSubitems) {
            NSUInteger idx = [cand.groupSubitems indexOfObjectIdenticalTo:sender];
            if (idx != NSNotFound) { e = cand; subIdx = idx; break; }
        }
    }
    if (!e || subIdx == NSNotFound || e.disabled) return;
    if ((e.groupDisabledMask & (1u << subIdx)) != 0u) return;
    e.liveValue = (double)subIdx;
    e.dirtyClicked = YES;
    [self invalidateSyncCache];
    [self pushEvent:BK_EV_HOSTED_NAV_ACTION a:e.itemId b:0u c:(uint32_t)subIdx x:0.0f text:nil];
}

- (void)updateSegmentedOverflowMenu:(BKMacToolbarEntry *)entry labels:(NSArray<NSString *> *)parts {
    if (!entry || !entry.toolbarItem) return;
    NSMenuItem *rep = [[NSMenuItem alloc] initWithTitle:(entry.lastLabel.length > 0 ? entry.lastLabel : @"Options")
                                                 action:nil keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:rep.title];
    sub.autoenablesItems = NO;
    NSInteger selIdx = (NSInteger)llround(entry.liveValue);
    for (NSUInteger i = 0; i < parts.count; i++) {
        NSString *raw = parts[i];
        NSString *t = [raw hasPrefix:@"sf:"] ? [[raw substringFromIndex:3] componentsSeparatedByString:@"|"].lastObject : raw;
        NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:t action:@selector(onToolbarOverflowSegment:) keyEquivalent:@""];
        mi.target = self;
        mi.tag = (NSInteger)i;
        mi.representedObject = entry.ident;
        mi.enabled = !entry.disabled;
        mi.state = ((NSInteger)i == selIdx) ? NSControlStateValueOn : NSControlStateValueOff;
        [sub addItem:mi];
    }
    rep.submenu = sub;
    entry.toolbarItem.menuFormRepresentation = rep;
}

- (void)onToolbarSegmentedAction:(NSSegmentedControl *)sender {
    BKMacToolbarEntry *e = nil;
    for (BKMacToolbarEntry *cand in _entries.allValues) {
        if (cand.segmentedControl == sender) { e = cand; break; }
    }
    if (!e || e.suppressing || e.disabled) return;
    NSInteger idx = sender.selectedSegment;
    if (idx < 0) return;
    e.liveValue = (double)idx;
    e.dirtyChanged = YES;
    [self invalidateSyncCache];
    if (e.lastItems.length > 0) {
        [self updateSegmentedOverflowMenu:e labels:[e.lastItems componentsSeparatedByString:@"\t"]];
    }
    [self pushEvent:BK_EV_NATIVE_CONTROL_CHANGED a:e.itemId b:BK_NCTL_KIND_SEGMENTED c:(uint32_t)idx x:(float)idx text:nil];
}

- (void)onToolbarOverflowSegment:(NSMenuItem *)sender {
    NSString *ident = [sender.representedObject isKindOfClass:[NSString class]] ? sender.representedObject : nil;
    BKMacToolbarEntry *e = ident ? _entries[ident] : nil;
    if (!e || e.disabled || !e.segmentedControl) return;
    NSInteger idx = sender.tag;
    if (idx >= 0 && idx < e.segmentedControl.segmentCount) {
        e.suppressing = YES;
        e.segmentedControl.selectedSegment = idx;
        e.suppressing = NO;
        e.liveValue = (double)idx;
        e.dirtyChanged = YES;
        [self invalidateSyncCache];
        if (e.lastItems.length > 0) {
            [self updateSegmentedOverflowMenu:e labels:[e.lastItems componentsSeparatedByString:@"\t"]];
        }
        [self pushEvent:BK_EV_NATIVE_CONTROL_CHANGED a:e.itemId b:BK_NCTL_KIND_SEGMENTED c:(uint32_t)idx x:(float)idx text:nil];
    }
}

- (void)onToolbarMenuItemAction:(NSMenuItem *)sender {
    NSString *ident = [sender.representedObject isKindOfClass:[NSString class]] ? sender.representedObject : nil;
    BKMacToolbarEntry *e = ident ? _entries[ident] : nil;
    uint32_t mid = (uint32_t)sender.tag;
    if (e) {
        e.liveValue = (double)mid;
        e.dirtyClicked = YES;
        [self invalidateSyncCache];
    }
    [self pushEvent:BK_EV_HOSTED_NAV_ACTION a:mid b:1u c:(e ? e.itemId : 0u) x:0.0f text:nil];
}

// --- NSSearchToolbarItem / NSSearchFieldDelegate ---

- (BKMacToolbarEntry *)findSearchEntryForObject:(id)obj {
    for (BKMacToolbarEntry *e in _entries.allValues) {
        if (e.searchItem && e.searchItem.searchField == obj) return e;
    }
    return nil;
}

- (void)controlTextDidBeginEditing:(NSNotification *)obj {
    BKMacToolbarEntry *e = [self findSearchEntryForObject:obj.object];
    if (!e) return;
    if (!e.isFocused) {
        e.isFocused = YES;
        [self pushEvent:BK_EV_NATIVE_TEXT_FOCUSED a:e.itemId b:1u c:0u x:0.0f text:(e.liveText ?: @"")];
    }
}

- (void)controlTextDidEndEditing:(NSNotification *)obj {
    BKMacToolbarEntry *e = [self findSearchEntryForObject:obj.object];
    if (!e) return;
    if (e.isFocused) {
        e.isFocused = NO;
        [self pushEvent:BK_EV_NATIVE_TEXT_FOCUSED a:e.itemId b:0u c:0u x:0.0f text:(e.liveText ?: @"")];
    }
}

- (void)controlTextDidChange:(NSNotification *)obj {
    BKMacToolbarEntry *e = [self findSearchEntryForObject:obj.object];
    if (!e || e.suppressing || !e.searchItem) return;
    NSString *cur = e.searchItem.searchField.stringValue ?: @"";
    e.liveText = cur;
    e.lastNativeText = cur;
    e.nativeRev = bk_next_text_rev();
    e.dirtyChanged = YES;
    [self invalidateSyncCache];
    [self pushEvent:BK_EV_NATIVE_TEXT_CHANGED a:e.itemId b:0u c:e.nativeRev x:0.0f text:cur];
}

- (void)onToolbarSearchAction:(NSSearchField *)sender {
    BKMacToolbarEntry *e = [self findSearchEntryForObject:sender];
    if (!e || e.suppressing) return;
    NSString *cur = sender.stringValue ?: @"";
    if (![cur isEqualToString:(e.liveText ?: @"")]) {
        e.liveText = cur;
        e.lastNativeText = cur;
        e.nativeRev = bk_next_text_rev();
        e.dirtyChanged = YES;
        [self invalidateSyncCache];
        [self pushEvent:BK_EV_NATIVE_TEXT_CHANGED a:e.itemId b:0u c:e.nativeRev x:0.0f text:cur];
    }
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    BKMacToolbarEntry *e = [self findSearchEntryForObject:control];
    if (!e || !e.searchItem) return NO;
    if (commandSelector == @selector(insertNewline:)) {
        e.liveText = e.searchItem.searchField.stringValue ?: @"";
        if (e.nativeRev == 0u) e.nativeRev = bk_next_text_rev();
        if ([self pushEvent:BK_EV_NATIVE_TEXT_SUBMITTED a:e.itemId b:1u c:e.nativeRev x:0.0f text:(e.liveText ?: @"")]) {
            e.dirtySubmitted = YES;
        }
        return YES;
    }
    if (commandSelector == @selector(cancelOperation:)) {
        // Native macOS toolbar search clears query on Escape and ends search interaction!
        if ((e.searchItem.searchField.stringValue && e.searchItem.searchField.stringValue.length > 0) ||
            (e.liveText && e.liveText.length > 0)) {
            e.suppressing = YES;
            e.searchItem.searchField.stringValue = @"";
            if (textView) textView.string = @"";
            bk_forget_typing(textView);
            e.suppressing = NO;
            e.liveText = @"";
            e.lastNativeText = @"";
            e.nativeRev = bk_next_text_rev();
            e.dirtyChanged = YES;
            [self invalidateSyncCache];
            [self pushEvent:BK_EV_NATIVE_TEXT_CHANGED a:e.itemId b:0u c:e.nativeRev x:0.0f text:@""];
        }
        [e.searchItem endSearchInteraction];
        BkWindowSlot *slot = bk_slot_get(_handle);
        if (slot && slot->window && _canvas) {
            [slot->window makeFirstResponder:_canvas];
        }
        return YES;
    }
    return NO;
}

- (NSMenu *)buildMenuFromItems:(const BkContextMenuItem *)menuItems
                     menuCount:(size_t)menuCount
                       strings:(const uint8_t *)strings
                    stringsLen:(size_t)stringsLen
                     entryIdent:(NSString *)ident
                         title:(NSString *)menuTitle {
    NSMenu *rootMenu = [[NSMenu alloc] initWithTitle:(menuTitle ?: @"")];
    rootMenu.autoenablesItems = NO;
    NSMutableArray<NSMenu *> *stack = [NSMutableArray arrayWithObject:rootMenu];
    for (size_t i = 0; i < menuCount; i++) {
        const BkContextMenuItem *it = &menuItems[i];
        NSMenu *menu = stack.lastObject;
        if (it->flags & 64u) {
            if (stack.count > 1) [stack removeLastObject];
            continue;
        }
        if (it->flags & 1u) {
            [menu addItem:[NSMenuItem separatorItem]];
            continue;
        }
        NSString *t = @"";
        NSString *symName = nil;
        if (it->title_len > 0 && strings && (size_t)it->title_off + it->title_len <= stringsLen) {
            NSString *raw = [[NSString alloc] initWithBytes:strings + it->title_off length:it->title_len encoding:NSUTF8StringEncoding];
            if (raw) {
                if (it->flags & 16u) {
                    NSRange tab = [raw rangeOfString:@"\t"];
                    if (tab.location != NSNotFound) {
                        t = [raw substringToIndex:tab.location];
                        symName = [raw substringFromIndex:tab.location + 1];
                    } else {
                        t = raw;
                    }
                } else {
                    t = raw;
                }
            }
        }
        if (it->flags & 32u) {
            NSMenuItem *subItem = [[NSMenuItem alloc] initWithTitle:(t ?: @"") action:nil keyEquivalent:@""];
            if (symName.length > 0) {
                NSImage *img = [NSImage imageWithSystemSymbolName:symName accessibilityDescription:nil];
                if (img) subItem.image = img;
            }
            NSMenu *subMenu = [[NSMenu alloc] initWithTitle:(t ?: @"")];
            subMenu.autoenablesItems = NO;
            subItem.submenu = subMenu;
            [menu addItem:subItem];
            [stack addObject:subMenu];
            continue;
        }
        NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:(t ?: @"") action:@selector(onToolbarMenuItemAction:) keyEquivalent:@""];
        mi.target = self;
        mi.tag = (NSInteger)it->item_id;
        mi.representedObject = ident;
        mi.enabled = ((it->flags & 2u) == 0u);
        if (it->flags & 4u) mi.state = NSControlStateValueOn;
        if (symName.length > 0) {
            NSImage *img = [NSImage imageWithSystemSymbolName:symName accessibilityDescription:nil];
            if (img) mi.image = img;
        }
        [menu addItem:mi];
    }
    return rootMenu;
}

- (void)syncToolbar:(const BkMacToolbarConfig *)cfg
              items:(const BkMacToolbarItem *)items itemCount:(size_t)itemCount
          menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
            strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    BkWindowSlot *slot = bk_slot_get(_handle);
    if (!slot || !slot->window || slot->is_headless || !cfg) return;
    [self followInspector];

    size_t cfgBytes = sizeof(BkMacToolbarConfig);
    size_t itBytes = itemCount * sizeof(BkMacToolbarItem);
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

    NSWindow *win = slot->window;
    BOOL enabled = (cfg->flags & BK_MTB_ENABLED) != 0u;
    if (!enabled) {
        _active = NO;
        if (win.toolbar && win.toolbar.delegate == self) {
            win.toolbar.allowsUserCustomization = NO; // there is nothing in it
            while (win.toolbar.items.count > 0) {
                [win.toolbar removeItemAtIndex:(NSInteger)win.toolbar.items.count - 1];
            }
        }
        win.titleVisibility = NSWindowTitleHidden;
        win.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
        _over = nil;
        [_orderedIds removeAllObjects];
        return;
    }

    _active = YES;
    _compact = (cfg->flags & BK_MTB_COMPACT) != 0u;

    NSToolbar *tb = win.toolbar;
    if (!tb) {
        NSString *tbId = [NSString stringWithFormat:@"BloodKitUnifiedToolbar.%llu", (unsigned long long)_handle];
        tb = [[NSToolbar alloc] initWithIdentifier:tbId];
        tb.allowsUserCustomization = NO;
        tb.autosavesConfiguration = NO;
        tb.delegate = self;
        win.toolbar = tb;
    } else if (tb.delegate != self) {
        tb.allowsUserCustomization = NO;
        tb.autosavesConfiguration = NO;
        tb.delegate = self;
    }

    BOOL customizable = (cfg->flags & BK_MTB_CUSTOMIZABLE) != 0u;
    _autosaves = (cfg->flags & BK_MTB_AUTOSAVE) != 0u;
    if (tb.allowsUserCustomization != customizable) tb.allowsUserCustomization = customizable;
    [self follow:customizable ? tb : nil];
    if (@available(macOS 15.0, *)) tb.allowsDisplayModeCustomization = customizable;

    NSWindowToolbarStyle targetStyle = _compact ? NSWindowToolbarStyleUnifiedCompact : NSWindowToolbarStyleUnified;
    if ((cfg->flags & BK_MTB_STYLE_EXPANDED) != 0u) targetStyle = NSWindowToolbarStyleExpanded;
    if (win.toolbarStyle != targetStyle) win.toolbarStyle = targetStyle;

    NSWindowTitleVisibility targetVis = (cfg->flags & BK_MTB_SHOW_TITLE) ? NSWindowTitleVisible : NSWindowTitleHidden;
    if (win.titleVisibility != targetVis) win.titleVisibility = targetVis;

    NSToolbarDisplayMode targetDisp = (cfg->flags & BK_MTB_SHOW_LABELS) ? NSToolbarDisplayModeIconAndLabel : NSToolbarDisplayModeIconOnly;
    // Names or no names is the person's choice where they can change the toolbar, until the app asks for something else
    if (tb.displayMode != targetDisp && (!customizable || (_appDisplay != -2 && _appDisplay != (NSInteger)targetDisp))) {
        _placing = YES;
        tb.displayMode = targetDisp;
        _placing = NO;
    }
    _appDisplay = (NSInteger)targetDisp;
    BOOL named = tb.displayMode == NSToolbarDisplayModeIconAndLabel;

    NSString *titleStr = bk_utf8_slice(strings, stringsLen, cfg->title_off, cfg->title_len);
    NSString *subStr = bk_utf8_slice(strings, stringsLen, cfg->subtitle_off, cfg->subtitle_len);
    if (![win.title isEqualToString:titleStr]) win.title = titleStr; // an empty one too: the last page's would be wrong here
    if (@available(macOS 11.0, *)) {
        NSString *curSub = win.subtitle ?: @"";
        if (![curSub isEqualToString:subStr]) {
            win.subtitle = subStr;
        }
    }

    NSTitlebarSeparatorStyle targetSep = NSTitlebarSeparatorStyleAutomatic;
    if (cfg->separator_style == BK_MTB_SEP_NONE) targetSep = NSTitlebarSeparatorStyleNone;
    else if (cfg->separator_style == BK_MTB_SEP_LINE) targetSep = NSTitlebarSeparatorStyleLine;
    else if (cfg->separator_style == BK_MTB_SEP_SHADOW) targetSep = NSTitlebarSeparatorStyleShadow;
    if (win.titlebarSeparatorStyle != targetSep) win.titlebarSeparatorStyle = targetSep;

    NSMutableArray<NSToolbarItemIdentifier> *desiredIds = [NSMutableArray arrayWithCapacity:itemCount];
    NSMutableSet<NSToolbarItemIdentifier> *desiredCentered = [NSMutableSet set];
    NSMutableSet<NSString *> *usedCustomIdents = [NSMutableSet set];
    NSMutableArray<BKMacToolbarEntry *> *over = [NSMutableArray array];
    BOOL kindReplaced = NO;

    for (size_t i = 0; i < itemCount; i++) {
        const BkMacToolbarItem *d = &items[i];
        if (d->kind == BK_MTB_ITEM_FLEX_SPACE) {
            [desiredIds addObject:NSToolbarFlexibleSpaceItemIdentifier];
            continue;
        }
        if (d->kind == BK_MTB_ITEM_SPACE) {
            [desiredIds addObject:NSToolbarSpaceItemIdentifier];
            continue;
        }
        if (d->kind == BK_MTB_ITEM_SIDEBAR_TRACK) {
            if (@available(macOS 11.0, *)) {
                [desiredIds addObject:BKToolbarSidebarTrackId];
            }
            continue;
        }
        if (d->kind == BK_MTB_ITEM_INSPECTOR_TRACK) {
            // The inspector may still wait for a slide to end. Without it there is no divider to follow and no such item;
            // the toolbar is asked again once it is there.
            BKMacHostedSplitManager *sm = _canvas ? (BKMacHostedSplitManager *)[_canvas performSelector:@selector(splitManager)] : nil;
            if (@available(macOS 11.0, *)) {
                if (sm.active && sm.hasInspector) [desiredIds addObject:BKToolbarInspectorTrackId];
            }
            continue;
        }
        if (d->kind == BK_MTB_ITEM_TOGGLE_SIDEBAR) {
            [desiredIds addObject:NSToolbarToggleSidebarItemIdentifier];
            continue;
        }
        if (d->kind == BK_MTB_ITEM_TOGGLE_INSPECTOR) {
            if (@available(macOS 14.0, *)) {
                [desiredIds addObject:NSToolbarToggleInspectorItemIdentifier];
            }
            continue;
        }

        NSString *ident = [NSString stringWithFormat:@"bk.tb.%u", d->item_id];
        if ([usedCustomIdents containsObject:ident]) continue;
        [usedCustomIdents addObject:ident];
        [desiredIds addObject:ident];
        if ((d->flags & BK_MTB_IFLAG_CENTERED) != 0u) {
            [desiredCentered addObject:ident];
        }

        NSString *lblStr = bk_utf8_slice(strings, stringsLen, d->label_off, d->label_len);
        NSString *ttlStr = bk_utf8_slice(strings, stringsLen, d->title_off, d->title_len);
        NSString *symStr = bk_utf8_slice(strings, stringsLen, d->symbol_off, d->symbol_len);
        NSString *tipStr = bk_utf8_slice(strings, stringsLen, d->tooltip_off, d->tooltip_len);
        NSString *itsStr = bk_utf8_slice(strings, stringsLen, d->items_off, d->items_len);
        BOOL disabled = (d->flags & BK_MTB_IFLAG_DISABLED) != 0u;
        BOOL prominent = (d->flags & BK_MTB_IFLAG_PROMINENT) != 0u;
        BOOL navItem = (d->flags & BK_MTB_IFLAG_NAVIGATIONAL) != 0u;
        BOOL bordered = (d->flags & BK_MTB_IFLAG_UNBORDERED) == 0u;
        BOOL hasTint = (d->flags & BK_MTB_IFLAG_HAS_TINT) != 0u && d->tint_a > 0.01f;
        BOOL highPri = (d->flags & BK_MTB_IFLAG_HIGH_PRIORITY) != 0u;
        BOOL destructive = (d->flags & BK_MTB_IFLAG_DESTRUCTIVE) != 0u;
        BOOL filled = prominent && d->kind == BK_MTB_ITEM_BUTTON && !bk_toolbar_has_prominence();

        BKMacToolbarEntry *entry = _entries[ident];
        // A group is made for its number of tabs
        BOOL moreTabs = entry.tabsGroup && entry.tabsGroup.subitems.count != bk_toolbar_tab_names(itsStr).count;
        BOOL isOver = (d->flags & BK_MTB_IFLAG_OVER_INSPECTOR) != 0u;
        if (entry && (entry.kind != d->kind || entry.over != isOver || (entry.filledButton != nil) != filled || moreTabs)) {
            if (entry.searchItem) entry.searchItem.searchField.delegate = nil;
            [_entries removeObjectForKey:ident];
            [_entriesById removeObjectForKey:@(d->item_id)];
            entry = nil;
            kindReplaced = YES;
            // Remove old item from toolbar before reinserting new class
            _placing = YES;
            for (NSInteger r = (NSInteger)tb.items.count - 1; r >= 0; r--) {
                if ([tb.items[(NSUInteger)r].itemIdentifier isEqualToString:ident]) {
                    [tb removeItemAtIndex:r];
                }
            }
            _placing = NO;
        }

        BOOL isNew = NO;
        if (!entry) {
            isNew = YES;
            entry = [[BKMacToolbarEntry alloc] init];
            entry.itemId = d->item_id;
            entry.kind = d->kind;
            entry.ident = ident;
            entry.over = isOver;
            entry.liveValue = d->value;
            entry.lastAppValue = d->value;

            if (d->kind == BK_MTB_ITEM_SEARCH) {
                NSSearchToolbarItem *si = [[NSSearchToolbarItem alloc] initWithItemIdentifier:ident];
                si.resignsFirstResponderWithCancel = YES;
                BKMacHostedSearchField *sf = [[BKMacHostedSearchField alloc] initWithFrame:NSMakeRect(0, 0, 180, 28)];
                sf.sendsWholeSearchString = NO;
                sf.sendsSearchStringImmediately = YES;
                sf.delegate = self;
                sf.target = self;
                sf.action = @selector(onToolbarSearchAction:);
                __weak typeof(self) weakSelf = self;
                __weak BKMacToolbarEntry *weakEntry = entry;
                sf.bkOnFocus = ^{
                    BKMacHostedToolbarManager *s = weakSelf;
                    BKMacToolbarEntry *e = weakEntry;
                    if (!s || !e) return;
                    if (!e.isFocused) {
                        e.isFocused = YES;
                        [s pushEvent:BK_EV_NATIVE_TEXT_FOCUSED a:e.itemId b:1u c:0u x:0.0f text:(e.liveText ?: @"")];
                    }
                };
                si.searchField = sf;
                entry.searchItem = si;
                entry.toolbarItem = si;
            } else if (d->kind == BK_MTB_ITEM_MENU) {
                NSMenuToolbarItem *mi = [[NSMenuToolbarItem alloc] initWithItemIdentifier:ident];
                entry.menuItem = mi;
                entry.toolbarItem = mi;
            } else if (d->kind == BK_MTB_ITEM_SEGMENTED && !isOver) {
                // The page's tabs, which AppKit makes a menu where a window is too narrow for them
                NSArray<NSString *> *names = bk_toolbar_tab_names(itsStr);
                NSToolbarItemGroup *grp = [NSToolbarItemGroup groupWithItemIdentifier:ident titles:names
                                                                        selectionMode:NSToolbarItemGroupSelectionModeSelectOne
                                                                               labels:names target:self action:@selector(onToolbarTabsAction:)];
                grp.controlRepresentation = NSToolbarItemGroupControlRepresentationAutomatic;
                grp.autovalidates = NO;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270000
                if (@available(macOS 27.0, *)) grp.role = NSToolbarItemGroupRoleTabs;
#endif
                entry.tabsGroup = grp;
                entry.toolbarItem = grp;
            } else if (d->kind == BK_MTB_ITEM_SEGMENTED) {
                NSToolbarItem *ti = [[NSToolbarItem alloc] initWithItemIdentifier:ident];
                NSSegmentedControl *seg = [[NSSegmentedControl alloc] initWithFrame:NSMakeRect(0, 0, 120, 32)];
                seg.segmentStyle = NSSegmentStyleAutomatic;
                seg.trackingMode = NSSegmentSwitchTrackingSelectOne;
                if (@available(macOS 26.0, *)) {
                    seg.controlSize = NSControlSizeExtraLarge;
                }
                seg.target = self;
                seg.action = @selector(onToolbarSegmentedAction:);
                // It narrows from the right, and what no longer fits is cut off
                NSView *box = [[NSView alloc] initWithFrame:seg.frame];
                box.clipsToBounds = YES;
                box.translatesAutoresizingMaskIntoConstraints = NO;
                seg.translatesAutoresizingMaskIntoConstraints = NO;
                [box addSubview:seg];
                entry.overWidth = [box.widthAnchor constraintEqualToConstant:120.0];
                entry.overWhole = [seg.trailingAnchor constraintEqualToAnchor:box.trailingAnchor];
                [NSLayoutConstraint activateConstraints:@[
                    entry.overWhole,
                    [seg.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
                    [seg.topAnchor constraintEqualToAnchor:box.topAnchor],
                    [seg.bottomAnchor constraintEqualToAnchor:box.bottomAnchor],
                ]];
                ti.view = box;
                entry.segmentedControl = seg;
                entry.toolbarItem = ti;
            } else if (d->kind == BK_MTB_ITEM_SLIDER) {
                NSToolbarItem *ti = [[NSToolbarItem alloc] initWithItemIdentifier:ident];
                CGFloat sw = (d->preferred_w > 24.0f) ? (CGFloat)d->preferred_w : 96.0;
                NSSlider *sl = [[NSSlider alloc] initWithFrame:NSMakeRect(0, 0, sw, 22.0)];
                sl.translatesAutoresizingMaskIntoConstraints = NO;
                NSLayoutConstraint *wc = [sl.widthAnchor constraintEqualToConstant:sw];
                wc.active = YES;
                sl.continuous = YES;
                sl.controlSize = NSControlSizeRegular;
                sl.target = self;
                sl.action = @selector(onToolbarSliderAction:);
                ti.view = sl;
                entry.sliderControl = sl;
                entry.sliderWidthConstraint = wc;
                entry.toolbarItem = ti;
            } else if (d->kind == BK_MTB_ITEM_GROUP) {
                NSToolbarItemGroup *grp = [[NSToolbarItemGroup alloc] initWithItemIdentifier:ident];
                grp.autovalidates = NO;
                entry.groupItem = grp;
                entry.toolbarItem = grp;
            } else {
                NSToolbarItem *ti = [[NSToolbarItem alloc] initWithItemIdentifier:ident];
                ti.autovalidates = NO;
                ti.target = self;
                ti.action = @selector(onToolbarButtonAction:);
                if (filled) {
                    NSButton *b = [NSButton buttonWithTitle:@"" target:self action:@selector(onToolbarFilledAction:)];
                    b.bezelStyle = NSBezelStylePush; // that of a toolbar button takes no colour
                    ti.view = entry.filledButton = b;
                }
                entry.toolbarItem = ti;
            }
            _entries[ident] = entry;
            _entriesById[@(d->item_id)] = entry;
        }

        NSToolbarItem *ti = entry.toolbarItem;
        if (isOver) [over addObject:entry];
        entry.disabled = disabled;
        if (![entry.lastLabel isEqualToString:lblStr]) {
            ti.label = lblStr;
            ti.paletteLabel = lblStr;
            entry.lastLabel = lblStr;
        }
        if (![entry.lastTooltip isEqualToString:tipStr]) {
            ti.toolTip = tipStr.length > 0 ? tipStr : nil;
            entry.lastTooltip = tipStr;
        }
        if (@available(macOS 11.0, *)) {
            if (ti.navigational != navItem) ti.navigational = navItem;
        }
        NSToolbarItemVisibilityPriority wantPri = highPri ? NSToolbarItemVisibilityPriorityHigh : NSToolbarItemVisibilityPriorityStandard;
        if (ti.visibilityPriority != wantPri) ti.visibilityPriority = wantPri;

        if (filled) {
            NSButton *b = entry.filledButton;
            b.image = symStr.length > 0 ? [NSImage imageWithSystemSymbolName:symStr accessibilityDescription:nil] : nil;
            b.title = (ttlStr.length > 0 || b.image) ? ttlStr : lblStr;
            b.imagePosition = b.title.length == 0 ? NSImageOnly : (b.image ? NSImageLeading : NSNoImage);
            b.bezelColor = destructive ? NSColor.systemRedColor
                : (hasTint ? [NSColor colorWithSRGBRed:d->tint_r green:d->tint_g blue:d->tint_b alpha:d->tint_a] : NSColor.controlAccentColor);
            b.accessibilityLabel = lblStr.length > 0 ? lblStr : ttlStr;
            b.enabled = ti.enabled = !disabled;
            [b sizeToFit];
        } else if (d->kind == BK_MTB_ITEM_BUTTON || d->kind == BK_MTB_ITEM_MENU) {
            if (ti.bordered != bordered) ti.bordered = bordered;
            if (ti.enabled != !disabled) ti.enabled = !disabled;
            BOOL red = destructive && !prominent; // a prominent one is red all over
            NSString *face = red ? [symStr stringByAppendingString:@"|red"] : symStr;
            if (![entry.lastSymbol isEqualToString:face]) {
                if (symStr.length > 0) {
                    NSImage *img = [NSImage imageWithSystemSymbolName:symStr accessibilityDescription:(lblStr.length > 0 ? lblStr : ttlStr)];
                    ti.image = red ? [img imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.systemRedColor]]] : img;
                } else {
                    ti.image = nil;
                }
                entry.lastSymbol = face;
            }
            // A symbol the system doesn't have would leave an empty button
            NSString *words = (ttlStr.length > 0 || ti.image) ? ttlStr : lblStr;
            if (![entry.lastTitle isEqualToString:words]) {
                ti.title = words;
                entry.lastTitle = words;
            }
            // A button of words has them inside it already where names stand below the buttons
            NSString *below = named && [words isEqualToString:lblStr] ? @"" : lblStr;
            if (![ti.label isEqualToString:below]) {
                ti.label = below;
                if (d->kind == BK_MTB_ITEM_BUTTON) {
                    NSMenuItem *inMenu = below.length > 0 ? nil : [[NSMenuItem alloc] initWithTitle:lblStr action:@selector(onToolbarOverflowButton:) keyEquivalent:@""];
                    inMenu.target = self;
                    inMenu.representedObject = ident;
                    ti.menuFormRepresentation = inMenu; // nil for the one that AppKit makes of the label
                }
            }
            if (@available(macOS 26.0, *)) {
                NSToolbarItemStyle wantStyle = prominent ? NSToolbarItemStyleProminent : NSToolbarItemStylePlain;
                if (ti.style != wantStyle) ti.style = wantStyle;
                if (prominent && destructive) {
                    ti.backgroundTintColor = NSColor.systemRedColor;
                } else if (prominent && hasTint) {
                    ti.backgroundTintColor = [NSColor colorWithSRGBRed:d->tint_r green:d->tint_g blue:d->tint_b alpha:d->tint_a];
                } else if (ti.backgroundTintColor != nil) {
                    ti.backgroundTintColor = nil;
                }
            }
            if (d->kind == BK_MTB_ITEM_MENU && entry.menuItem) {
                BOOL showInd = (d->flags & BK_MTB_IFLAG_NO_INDICATOR) == 0u;
                if (entry.menuItem.showsIndicator != showInd) entry.menuItem.showsIndicator = showInd;
                const BkContextMenuItem *mSlice = (d->menu_count > 0 && menuItems && (size_t)d->menu_off + d->menu_count <= menuItemCount)
                    ? (menuItems + d->menu_off) : NULL;
                size_t mCount = mSlice ? (size_t)d->menu_count : 0;
                size_t mBytes = mCount * sizeof(BkContextMenuItem);
                if (isNew ||
                    !bk_bytes_match_data(entry.lastMenuBytes, mSlice, mBytes) ||
                    !bk_bytes_match_data(entry.lastMenuStrBytes, strings, stringsLen)) {
                    entry.menuItem.menu = [self buildMenuFromItems:mSlice menuCount:mCount
                                                           strings:strings stringsLen:stringsLen
                                                        entryIdent:ident
                                                             title:(lblStr.length > 0 ? lblStr : ttlStr)];
                    entry.lastMenuBytes = bk_copy_bytes_data(mSlice, mBytes);
                    entry.lastMenuStrBytes = bk_copy_bytes_data(strings, stringsLen);
                }
            }
        } else if (entry.tabsGroup) {
            NSToolbarItemGroup *grp = entry.tabsGroup;
            if (grp.enabled != !disabled) grp.enabled = !disabled;
            NSArray<NSString *> *names = bk_toolbar_tab_names(itsStr), *faces = [itsStr componentsSeparatedByString:@"\t"];
            BOOL itemsChanged = isNew || ![entry.lastItems isEqualToString:itsStr];
            if (itemsChanged) {
                BOOL pictures = NO;
                for (NSUInteger k = 0; k < names.count && k < grp.subitems.count; k++) {
                    // "sf:folder|Files": the name is for VoiceOver, the pointer and the menu
                    NSToolbarItem *tab = grp.subitems[k];
                    NSString *symbol = [faces[k] hasPrefix:@"sf:"] ? [[faces[k] substringFromIndex:3] componentsSeparatedByString:@"|"].firstObject : nil;
                    NSImage *img = symbol.length > 0 ? [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:names[k]] : nil;
                    tab.image = img;
                    tab.title = img ? @"" : names[k];
                    tab.label = tab.paletteLabel = names[k];
                    tab.toolTip = img ? names[k] : nil;
                    if (img) pictures = YES;
                }
                entry.tabsHavePictures = pictures;
                entry.lastItems = itsStr;
            }
            // Words need no name below them either
            NSString *below = named && !entry.tabsHavePictures ? @"" : lblStr;
            if (![grp.label isEqualToString:below]) grp.label = below;
            BOOL appChangedVal = isNew || itemsChanged || ((d->flags & BK_MTB_IFLAG_FORCE_VALUE) != 0u) ||
                                 (fabs(d->value - entry.lastAppValue) > 1e-6);
            entry.lastAppValue = d->value;
            if (appChangedVal && names.count > 0) {
                NSInteger wantIdx = MAX(0, MIN((NSInteger)llround(d->value), (NSInteger)names.count - 1));
                if (grp.selectedIndex != wantIdx) {
                    entry.suppressing = YES;
                    grp.selectedIndex = wantIdx;
                    entry.suppressing = NO;
                }
                entry.liveValue = (double)wantIdx;
            }
        } else if (d->kind == BK_MTB_ITEM_SEGMENTED && entry.segmentedControl) {
            NSSegmentedControl *seg = entry.segmentedControl;
            if (seg.enabled != !disabled) seg.enabled = !disabled;
            if (ti.enabled != !disabled) ti.enabled = !disabled;
            BOOL itemsChanged = isNew || ![entry.lastItems isEqualToString:itsStr];
            NSArray<NSString *> *parts = itsStr.length > 0 ? [itsStr componentsSeparatedByString:@"\t"] : @[];
            if (itemsChanged) {
                seg.segmentCount = (NSInteger)parts.count;
                for (NSUInteger si = 0; si < parts.count; si++) {
                    NSString *p = parts[si];
                    if ([p hasPrefix:@"sf:"] && p.length > 3) {
                        // "sf:folder|Files": the name is for VoiceOver and the pointer
                        NSArray<NSString *> *face = [[p substringFromIndex:3] componentsSeparatedByString:@"|"];
                        NSString *sn = face.firstObject, *named = face.lastObject;
                        NSImage *img = [NSImage imageWithSystemSymbolName:sn accessibilityDescription:named];
                        [seg setToolTip:face.count > 1u ? named : nil forSegment:(NSInteger)si];
                        [seg setImage:img forSegment:(NSInteger)si];
                        [seg setImageScaling:NSImageScaleProportionallyDown forSegment:(NSInteger)si];
                        [seg setLabel:@"" forSegment:(NSInteger)si];
                    } else {
                        [seg setImage:nil forSegment:(NSInteger)si];
                        [seg setLabel:p forSegment:(NSInteger)si];
                    }
                    if (d->preferred_w > 1.0f && parts.count > 0) {
                        [seg setWidth:(CGFloat)d->preferred_w / (CGFloat)parts.count forSegment:(NSInteger)si];
                    } else {
                        [seg setWidth:0.0 forSegment:(NSInteger)si];
                    }
                }
                [seg sizeToFit];
                entry.lastItems = itsStr;
            }
            BOOL appChangedVal = isNew || itemsChanged || ((d->flags & BK_MTB_IFLAG_FORCE_VALUE) != 0u) ||
                                 (fabs(d->value - entry.lastAppValue) > 1e-6);
            entry.lastAppValue = d->value;
            if (appChangedVal && parts.count > 0) {
                NSInteger wantIdx = (NSInteger)llround(d->value);
                if (wantIdx < 0) wantIdx = 0;
                if (wantIdx >= (NSInteger)parts.count) wantIdx = (NSInteger)parts.count - 1;
                if (seg.selectedSegment != wantIdx) {
                    entry.suppressing = YES;
                    seg.selectedSegment = wantIdx;
                    entry.suppressing = NO;
                }
                entry.liveValue = (double)wantIdx;
            }
            if (itemsChanged || appChangedVal) {
                [self updateSegmentedOverflowMenu:entry labels:parts];
            }
        } else if (d->kind == BK_MTB_ITEM_SEARCH && entry.searchItem) {
            NSSearchToolbarItem *si = entry.searchItem;
            NSSearchField *sf = si.searchField;
            if (sf.enabled != !disabled) sf.enabled = !disabled;
            if (ti.enabled != !disabled) ti.enabled = !disabled;
            CGFloat prefW = (d->preferred_w > 40.0f) ? (CGFloat)d->preferred_w : 220.0;
            if (fabs(si.preferredWidthForSearchField - prefW) > 0.5) {
                si.preferredWidthForSearchField = prefW;
            }
            // macOS 27 pays no attention to that and draws the field 325 pt wide. Below required, so
            // that a narrow window can still make it smaller.
            if (!entry.searchWidthConstraint) {
                entry.searchWidthConstraint = [sf.widthAnchor constraintEqualToConstant:prefW];
                entry.searchWidthConstraint.priority = NSLayoutPriorityDefaultHigh;
                entry.searchWidthConstraint.active = YES;
            } else if (fabs(entry.searchWidthConstraint.constant - prefW) > 0.5) {
                entry.searchWidthConstraint.constant = prefW;
            }
            NSRange tab = [itsStr rangeOfString:@"\t"];
            NSString *phStr = (tab.location != NSNotFound) ? [itsStr substringToIndex:tab.location] : itsStr;
            NSString *txtStr = (tab.location != NSNotFound) ? [itsStr substringFromIndex:tab.location + 1] : @"";
            if (isNew || ![entry.lastPlaceholder isEqualToString:phStr]) {
                sf.placeholderString = phStr;
                entry.lastPlaceholder = phStr;
            }
            if (isNew) {
                entry.suppressing = YES;
                sf.stringValue = txtStr;
                entry.suppressing = NO;
                entry.liveText = txtStr;
                entry.lastEmittedText = txtStr;
                entry.lastNativeText = txtStr;
                entry.nativeRev = 0u;
            } else {
                BOOL forceText = (d->flags & BK_MTB_IFLAG_FORCE_VALUE) != 0u;
                uint32_t appRev = d->edit_rev & BK_NTF_POLL_REV_MASK;
                NSText *editor = sf.currentEditor;
                BOOL hasMarked = ([editor isKindOfClass:[NSTextView class]] && [(NSTextView *)editor hasMarkedText]);
                NSString *curNative = (editor && editor.string) ? editor.string : (sf.stringValue ?: @"");
                BOOL shouldWrite = bk_should_apply_app_text(NO, forceText, hasMarked, entry.isFocused,
                                                            appRev, entry.nativeRev, txtStr, curNative);
                if (shouldWrite && (entry.dirtyChanged || entry.dirtySubmitted) &&
                    bk_ring_has_unread_field_rev(slot, entry.itemId, entry.nativeRev)) {
                    shouldWrite = NO;
                    [self invalidateSyncCache];
                }
                entry.lastEmittedText = txtStr;
                if (shouldWrite) {
                    entry.suppressing = YES;
                    bk_set_mac_field_preserving_caret(sf, editor, txtStr);
                    bk_forget_typing(editor);
                    entry.suppressing = NO;
                    entry.liveText = txtStr;
                    entry.lastNativeText = txtStr;
                    entry.dirtyChanged = NO;
                } else if (entry.nativeRev != 0u && appRev != entry.nativeRev && entry.dirtyChanged && _canvas) {
                    [_canvas requestDisplayLinkWake:YES];
                }
            }
        } else if (d->kind == BK_MTB_ITEM_SLIDER && entry.sliderControl) {
            NSSlider *sl = entry.sliderControl;
            if (sl.enabled != !disabled) sl.enabled = !disabled;
            if (ti.enabled != !disabled) ti.enabled = !disabled;
            if (sl.cell && ![sl.cell.accessibilityLabel isEqualToString:lblStr]) {
                sl.cell.accessibilityLabel = lblStr;
            }
            CGFloat wantW = (d->preferred_w > 24.0f) ? (CGFloat)d->preferred_w : 96.0;
            if (entry.sliderWidthConstraint && fabs(entry.sliderWidthConstraint.constant - wantW) > 0.5) {
                entry.sliderWidthConstraint.constant = wantW;
            }
            double minV = d->min_val;
            double maxV = (d->max_val > minV) ? d->max_val : (minV + 1.0);
            if (fabs(sl.minValue - minV) > 1e-6) sl.minValue = minV;
            if (fabs(sl.maxValue - maxV) > 1e-6) sl.maxValue = maxV;
            double nowT = CACurrentMediaTime();
            BOOL canSync = (nowT >= entry.suppressSyncUntil) || ((d->flags & BK_MTB_IFLAG_FORCE_VALUE) != 0u);
            BOOL appChangedVal = isNew || ((d->flags & BK_MTB_IFLAG_FORCE_VALUE) != 0u) || (fabs(d->value - entry.lastAppValue) > 1e-6);
            entry.lastAppValue = d->value;
            if (canSync && appChangedVal && fabs(sl.doubleValue - d->value) > 1e-4) {
                entry.suppressing = YES;
                sl.doubleValue = d->value;
                entry.suppressing = NO;
                entry.liveValue = d->value;
            }
        } else if (d->kind == BK_MTB_ITEM_GROUP && entry.groupItem) {
            NSToolbarItemGroup *grp = entry.groupItem;
            uint32_t dmask = d->menu_off;
            entry.groupDisabledMask = dmask;
            if (isNew || ![entry.lastItems isEqualToString:itsStr]) {
                NSArray<NSString *> *toks = itsStr.length > 0 ? [itsStr componentsSeparatedByString:@"\t"] : @[];
                NSUInteger pairCount = toks.count / 2;
                NSMutableArray<NSToolbarItem *> *subs = [NSMutableArray arrayWithCapacity:pairCount];
                for (NSUInteger k = 0; k < pairCount; k++) {
                    NSString *sym = toks[k * 2];
                    NSString *lbl = toks[k * 2 + 1];
                    NSString *subId = [NSString stringWithFormat:@"%@.s%lu", ident, (unsigned long)k];
                    NSToolbarItem *sub = [[NSToolbarItem alloc] initWithItemIdentifier:subId];
                    sub.bordered = bordered;
                    sub.autovalidates = NO;
                    sub.label = lbl.length > 0 ? lbl : sym;
                    sub.paletteLabel = sub.label;
                    sub.toolTip = sub.label;
                    if (sym.length > 0) {
                        sub.image = [NSImage imageWithSystemSymbolName:sym accessibilityDescription:sub.label];
                    } else {
                        sub.title = sub.label;
                    }
                    sub.tag = (NSInteger)k;
                    sub.target = self;
                    sub.action = @selector(onToolbarGroupSubitemAction:);
                    sub.enabled = !disabled && ((dmask & (1u << k)) == 0u);
                    [subs addObject:sub];
                }
                grp.subitems = subs;
                entry.groupSubitems = subs;
                entry.lastItems = itsStr;
            } else {
                for (NSUInteger k = 0; k < entry.groupSubitems.count; k++) {
                    BOOL wantEn = !disabled && ((dmask & (1u << k)) == 0u);
                    NSToolbarItem *sub = entry.groupSubitems[k];
                    if (sub.enabled != wantEn) sub.enabled = wantEn;
                }
            }
        }
    }

    _givenIds = [desiredIds copy];
    _wantedIds = customizable ? [self arranged:_givenIds] : _givenIds;
    [_orderedIds setArray:_wantedIds];
    _over = over.count > 0u ? over : nil;
    _overFor = -1.0;
    if (_over) [self followInspector];
    else [self showItems:_wantedIds in:tb replaced:kindReplaced];
    if (!_over) _overRests = NO;

    if (@available(macOS 13.0, *)) {
        if (![tb.centeredItemIdentifiers isEqualToSet:desiredCentered]) {
            tb.centeredItemIdentifiers = desiredCentered;
        }
    }

    // Prune stale custom entries no longer in the toolbar
    NSMutableArray<NSString *> *stale = nil;
    for (NSString *k in _entries) {
        if (![usedCustomIdents containsObject:k]) {
            if (!stale) stale = [NSMutableArray array];
            [stale addObject:k];
        }
    }
    for (NSString *k in stale) {
        BKMacToolbarEntry *old = _entries[k];
        if (old.searchItem) old.searchItem.searchField.delegate = nil;
        [_entriesById removeObjectForKey:@(old.itemId)];
        [_entries removeObjectForKey:k];
    }
}

/// Brings the toolbar's items in line with `desiredIds`.
- (void)showItems:(NSArray<NSToolbarItemIdentifier> *)desiredIds in:(NSToolbar *)tb replaced:(BOOL)replaced {
    if (_arranging || tb.customizationPaletteIsRunning) return; // the person has it in hand, and we are asked again after that
    BOOL placed = _placing;
    _placing = YES;
    // Minimal diff against tb.items so active NSSearchToolbarItem keeps focus when sibling items change!
    NSMutableArray<NSToolbarItemIdentifier> *curIds = [NSMutableArray arrayWithCapacity:tb.items.count];
    for (NSToolbarItem *it in tb.items) {
        [curIds addObject:it.itemIdentifier];
    }
    if (replaced || ![curIds isEqualToArray:desiredIds]) {
        for (NSUInteger idx = 0; idx < desiredIds.count; idx++) {
            NSToolbarItemIdentifier wantId = desiredIds[idx];
            while (idx < tb.items.count && ![tb.items[idx].itemIdentifier isEqualToString:wantId]) {
                NSToolbarItemIdentifier haveId = tb.items[idx].itemIdentifier;
                BOOL haveNeededLater = NO;
                for (NSUInteger j = idx + 1; j < desiredIds.count; j++) {
                    if ([desiredIds[j] isEqualToString:haveId]) { haveNeededLater = YES; break; }
                }
                if (haveNeededLater) {
                    // The wanted item may be here already, further on. A toolbar throws when an item
                    // that is not a space goes in twice, so one of the two has to come out first:
                    // the one in the way, unless that is the search field, which would lose the keyboard.
                    NSInteger there = NSNotFound;
                    for (NSUInteger j = idx + 1; j < tb.items.count; j++) {
                        if ([tb.items[j].itemIdentifier isEqualToString:wantId]) { there = (NSInteger)j; break; }
                    }
                    if (there != NSNotFound) {
                        if (!_entries[haveId].searchItem) {
                            [tb removeItemAtIndex:(NSInteger)idx];
                            continue;
                        }
                        [tb removeItemAtIndex:there];
                    }
                    [tb insertItemWithItemIdentifier:wantId atIndex:(NSInteger)idx];
                    break;
                }
                [tb removeItemAtIndex:(NSInteger)idx];
            }
            if (idx >= tb.items.count) {
                [tb insertItemWithItemIdentifier:wantId atIndex:(NSInteger)idx];
            }
        }
        while (tb.items.count > desiredIds.count) {
            [tb removeItemAtIndex:(NSInteger)tb.items.count - 1];
        }
    }
    _placing = placed;
}

/// The view that a toolbar shows an item in. AppKit has no public way from one to the other.
static NSView *bk_toolbar_viewer(NSView *in, NSToolbarItem *item) {
    if ([NSStringFromClass(in.class) isEqualToString:@"NSToolbarItemViewer"]) {
        return [in respondsToSelector:@selector(item)] && [(id)in performSelector:@selector(item)] == item ? in : nil;
    }
    for (NSView *v in in.subviews) {
        NSView *found = [v isKindOfClass:BKCanvasView.class] ? nil : bk_toolbar_viewer(v, item);
        if (found) return found;
    }
    return nil;
}

static NSView *bk_first_view(NSView *in, Class kind) {
    if ([in isKindOfClass:kind]) return in;
    for (NSView *v in in.subviews) {
        NSView *found = bk_first_view(v, kind);
        if (found) return found;
    }
    return nil;
}

/// What is inside the glass of an item: its button, or the tabs. nil while it isn't in the toolbar.
- (NSView *)contentOf:(BKMacToolbarEntry *)entry {
    if (entry.segmentedControl) return entry.segmentedControl;
    NSWindow *win = _canvas.window;
    return bk_toolbar_viewer(win.contentView.superview, entry.toolbarItem).subviews.firstObject;
}

/// How wide an item over the inspector is when it is whole.
- (CGFloat)wholeWidthOf:(BKMacToolbarEntry *)entry {
    if (entry.overWidth) return entry.segmentedControl.intrinsicContentSize.width;
    if (_overRests) {
        CGFloat w = [self contentOf:entry].frame.size.width;
        if (w > 1.0) entry.buttonWidth = w;
    }
    if (entry.buttonWidth > 0.0) return entry.buttonWidth;
    // It was never in a toolbar
    NSToolbarItem *ti = entry.toolbarItem;
    CGFloat words = ti.title.length > 0u ? ceil([ti.title sizeWithAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:13.0]}].width) + 24.0 : 0.0;
    return words + (ti.image ? 36.0 : 0.0) + (entry.menuItem.showsIndicator ? 7.0 : 0.0);
}

/// The items over the inspector go with its edge: as it closes they are cut off at the right and fade, and each is gone before
/// there is no more room for it. So they never stand over the page, nor make the items beside them jump. Called for each step
/// of a slide.
- (void)followInspector {
    BkWindowSlot *slot = bk_slot_get(_handle);
    NSToolbar *tb = slot ? slot->window.toolbar : nil;
    if (!_over || !_active || tb.delegate != self) return;
    BKMacHostedSplitManager *sm = _canvas ? (BKMacHostedSplitManager *)[_canvas performSelector:@selector(splitManager)] : nil;
    BOOL has = sm.active && sm.hasInspector;
    CGFloat shown = has ? sm.inspectorShown : 0.0, whole = has ? sm.inspectorWidth : 0.0;
    if (shown == _overFor) return;
    _overFor = shown;

    // Beside them: the button that hides the inspector, and the gaps
    static const CGFloat beside = 60.0, gap = 8.0, apart = 8.0, least = 36.0, spaceFrom = 44.0;
    NSMutableArray<NSToolbarItemIdentifier> *ids = [_wantedIds mutableCopy];
    // The space right of them holds the button at the window's edge. In a closed inspector it would push the page's items away.
    NSUInteger space = [ids indexOfObject:_over.lastObject.ident] + 1u;
    if (shown <= spaceFrom && space < ids.count && [ids[space] isEqualToString:NSToolbarFlexibleSpaceItemIdentifier]) [ids removeObjectAtIndex:space];

    // An open pane that is too narrow for all of them leaves it to AppKit, which puts the rest in a menu
    BOOL rests = shown > 0.0 && shown >= whole - 0.5;
    CGFloat spare[_over.count], most[_over.count], x = 0.0;
    for (NSUInteger i = 0; i < _over.count; i++) {
        BKMacToolbarEntry *e = _over[i];
        CGFloat full = [self wholeWidthOf:e], keeps = e.overWidth ? least : full;
        spare[i] = shown - beside - x - keeps;
        most[i] = whole - beside - x - keeps;
        if (e.overWidth) {
            spare[i] = fmin(spare[i], full - least);
            most[i] = fmin(most[i], full - least);
        }
        if (!rests && spare[i] < 0.0) {
            NSUInteger at = [ids indexOfObject:e.ident];
            [ids removeObjectAtIndex:at];
            if (at > 0u && [ids[at - 1u] isEqualToString:NSToolbarSpaceItemIdentifier]) [ids removeObjectAtIndex:at - 1u];
        }
        // A fixed space keeps the tabs and the first button in glass of their own
        x += full + gap + (e.overWidth ? apart : 0.0);
    }
    _overRests = rests;
    [_orderedIds setArray:ids];

    [NSAnimationContext beginGrouping];
    NSAnimationContext.currentContext.duration = 0.0;
    NSAnimationContext.currentContext.allowsImplicitAnimation = NO;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger i = 0; i < _over.count; i++) {
        BKMacToolbarEntry *e = _over[i];
        (rests ? e.overWidth : e.overWhole).active = NO;
        (rests ? e.overWhole : e.overWidth).active = YES;
        e.overWidth.constant = least + fmax(0.0, spare[i]);
    }
    [self showItems:ids in:tb replaced:NO];
    Class platter = NSClassFromString(@"NSToolbarPlatterView");
    NSView *glass = nil;
    for (NSUInteger i = 0; i < _over.count; i++) {
        if (!rests && spare[i] < 0.0) continue;
        // What it shows fades first, then the glass around it. Neither jumps where the pane has little room to spare when open.
        BOOL solid = rests || spare[i] >= most[i];
        CGFloat inner = fmax(1.0, fmin(_over[i].overWidth ? 70.0 : 28.0, most[i] - 8.0)), outer = fmax(1.0, fmin(least, most[i]));
        NSView *content = [self contentOf:_over[i]];
        content.alphaValue = solid ? 1.0 : fmin(1.0, fmax(0.0, (spare[i] - 8.0) / inner));
        for (NSView *v = content; v && v != slot->window.contentView; v = v.superview) {
            // Buttons side by side share it, and the first of them stays longest
            if (platter && [v isKindOfClass:platter] && v != glass) {
                glass = v;
                v.alphaValue = solid ? 1.0 : fmin(1.0, spare[i] / outer);
            }
            // A toolbar grows new items from nothing, which is one motion too many here
            if (!solid) [v.layer removeAllAnimations];
        }
    }
    [CATransaction commit];
    [NSAnimationContext endGrouping];
}

- (void)getLayout:(BkMacToolbarLayout *)outLayout {
    if (!outLayout) return;
    memset(outLayout, 0, sizeof(BkMacToolbarLayout));
    outLayout->active = _active ? 1u : 0u;
    BkWindowSlot *slot = bk_slot_get(_handle);
    // In full screen AppKit moves the bar to the menu bar's strip, and then nothing lies over the page.
    CGFloat barH = slot && bk_window_is_fullscreen(slot->window) ? 0.0 : (_compact ? 38.0 : 52.0);
    if (slot && slot->window && slot->window.contentView) {
        CGFloat ch = slot->window.contentView.bounds.size.height;
        CGFloat lh = slot->window.contentLayoutRect.size.height;
        if (ch > lh + 16.0) {
            barH = ch - lh;
        }
    }
    outLayout->height_pt = (float)barH;
    outLayout->content_top_y = _active ? (float)barH : 0.0f; // the page knows its own safe area
}

- (uint32_t)pollItem:(uint32_t)itemId outValue:(double *)outValue {
    if (itemId == 0u) {
        if (outValue) *outValue = _active ? 1.0 : 0.0;
        return BK_MTB_POLL_ACTIVE;
    }
    BKMacToolbarEntry *e = _entriesById[@(itemId)];
    if (!e) {
        if (outValue) *outValue = 0.0;
        return 0u;
    }
    // AppKit makes the control of a page's tabs as it shows them, and `bk look` clicks on it
    if (e.tabsGroup && !e.segmentedControl.window) {
        e.segmentedControl = (NSSegmentedControl *)bk_first_view(bk_toolbar_viewer(_canvas.window.contentView.superview, e.tabsGroup), NSSegmentedControl.class);
    }
    if (outValue) *outValue = e.liveValue;
    uint32_t fl = BK_MTB_POLL_ACTIVE;
    if (e.dirtyClicked) {
        fl |= BK_MTB_POLL_CLICKED;
        e.dirtyClicked = NO;
    }
    if (e.dirtyChanged) {
        fl |= BK_MTB_POLL_CHANGED;
        e.dirtyChanged = NO;
    }
    return fl;
}

- (uint32_t)pollSearch:(uint32_t)itemId outFlags:(uint32_t *)outFlags outBuf:(uint8_t *)outBuf cap:(size_t)cap {
    BKMacToolbarEntry *e = _entriesById[@(itemId)];
    if (!e || !e.searchItem) {
        if (outFlags) *outFlags = 0u;
        return 0u;
    }
    uint32_t fl = BK_MTB_POLL_ACTIVE;
    if (e.isFocused) fl |= BK_MTB_POLL_FOCUSED;
    if ((e.dirtyChanged || e.dirtySubmitted) &&
        bk_ring_has_unread_field_rev(bk_slot_get(_handle), itemId, e.nativeRev)) {
        if (outFlags) *outFlags = fl;
        return 0u;
    }
    if (e.dirtyChanged) fl |= BK_MTB_POLL_CHANGED;
    if (e.dirtySubmitted) fl |= BK_MTB_POLL_SUBMITTED;
    fl |= ((e.nativeRev & BK_NTF_POLL_REV_MASK) << BK_NTF_POLL_REV_SHIFT);
    if (outFlags) *outFlags = fl;
    NSString *txt = e.liveText ?: @"";
    NSData *utf8 = [txt dataUsingEncoding:NSUTF8StringEncoding];
    size_t fullLen = utf8 ? utf8.length : 0;
    if ((outBuf && cap >= fullLen) || fullLen == 0) {
        if (outBuf && cap > 0 && fullLen > 0) {
            memcpy(outBuf, utf8.bytes, fullLen);
        }
        e.dirtyChanged = NO;
        e.dirtySubmitted = NO;
    } else if (outBuf && cap > 0 && fullLen > 0) {
        memcpy(outBuf, utf8.bytes, cap);
    }
    return (uint32_t)fullLen;
}

- (NSSearchField *)searchField {
    for (BKMacToolbarEntry *e in _entriesById.allValues) if (e.searchItem) return e.searchItem.searchField;
    return nil;
}

- (BOOL)focusSearch:(BOOL)act {
    for (BKMacToolbarEntry *e in _entriesById.allValues) {
        if (!e.searchItem || !e.searchItem.isEnabled) continue;
        if (act) {
            [e.searchItem beginSearchInteraction];
            // It does nothing if the user went from the field to the page: for AppKit the search goes on.
            NSSearchField *field = e.searchItem.searchField;
            if (!field.currentEditor) [field.window makeFirstResponder:field];
        }
        return YES;
    }
    return NO;
}

- (void)setSearchFocus:(uint32_t)itemId focused:(BOOL)focused {
    BKMacToolbarEntry *e = _entriesById[@(itemId)];
    if (!e || !e.searchItem) return;
    if (focused) {
        [e.searchItem beginSearchInteraction];
    } else {
        [e.searchItem endSearchInteraction];
        BkWindowSlot *slot = bk_slot_get(_handle);
        if (slot && slot->window && _canvas) {
            [slot->window makeFirstResponder:_canvas];
        }
    }
}

@end

void bk_mac_toolbar_sync(uint64_t handle,
                         const BkMacToolbarConfig *cfg,
                         const BkMacToolbarItem *items, size_t item_count,
                         const BkContextMenuItem *menu_items, size_t menu_item_count,
                         const uint8_t *strings, size_t strings_len) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    [slot->canvas syncMacToolbar:cfg items:items itemCount:item_count
                       menuItems:menu_items menuItemCount:menu_item_count
                         strings:strings stringsLen:strings_len];
}

void bk_mac_toolbar_layout(uint64_t handle, BkMacToolbarLayout *out_layout) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) {
        if (out_layout) memset(out_layout, 0, sizeof(BkMacToolbarLayout));
        return;
    }
    [slot->canvas getMacToolbarLayout:out_layout];
}

uint32_t bk_mac_toolbar_poll_item(uint64_t handle, uint32_t item_id, double *out_value) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) {
        if (out_value) *out_value = 0.0;
        return 0u;
    }
    return [slot->canvas pollMacToolbarItem:item_id outValue:out_value];
}

uint32_t bk_mac_toolbar_poll_search(uint64_t handle, uint32_t item_id,
                                    uint32_t *out_flags, uint8_t *out_buf, size_t cap) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) {
        if (out_flags) *out_flags = 0u;
        return 0u;
    }
    return [slot->canvas pollMacToolbarSearch:item_id outFlags:out_flags outBuf:out_buf cap:cap];
}

void bk_mac_toolbar_set_search_focus(uint64_t handle, uint32_t item_id, uint32_t focused) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    [slot->canvas setMacToolbarSearchFocus:item_id focused:(focused != 0u)];
}
