// AppKit Services
void bk_set_cursor(uint64_t handle, uint32_t cursor_kind) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return;
    if (slot->canvas.currentCursor != cursor_kind) {
        slot->canvas.currentCursor = cursor_kind;
        [slot->window invalidateCursorRectsForView:slot->canvas];
    }
}

void bk_haptic(uint64_t handle, uint32_t pattern) {
    (void)handle;
    NSHapticFeedbackPattern p = NSHapticFeedbackPatternGeneric;
    if (pattern == BK_HAPTIC_ALIGNMENT) p = NSHapticFeedbackPatternAlignment;
    else if (pattern == BK_HAPTIC_LEVEL || pattern == BK_HAPTIC_SUCCESS || pattern == BK_HAPTIC_WARNING) {
        p = NSHapticFeedbackPatternLevelChange;
    }
    // The app speaks before its frame is drawn. What snaps into place on the screen is felt in that frame, the rest at once
    BOOL drawn = pattern == BK_HAPTIC_ALIGNMENT;
    [[NSHapticFeedbackManager defaultPerformer] performFeedbackPattern:p
                                                       performanceTime:drawn ? NSHapticFeedbackPerformanceTimeDrawCompleted : NSHapticFeedbackPerformanceTimeNow];
}

void bk_haptic_prepare(uint64_t handle, uint32_t pattern) {
    (void)handle; (void)pattern;
}

void bk_clipboard_set_text(const uint8_t *text, size_t text_len) {
    @autoreleasepool {
        NSString *s = text ? [[NSString alloc] initWithBytes:text length:text_len encoding:NSUTF8StringEncoding] : @"";
        bk_clipboard_put(s);
    }
}

static void bk_clipboard_put(NSString *s) {
    if (bk_clipboard_is_own()) { bk_own_clipboard_put(s); return; }
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    if (s) [pb setString:s forType:NSPasteboardTypeString];
}

static NSString *bk_clipboard_string(void) {
    if (bk_clipboard_is_own()) return bk_own_clipboard_string();
    return [[NSPasteboard generalPasteboard] stringForType:NSPasteboardTypeString];
}

void bk_set_ime_rect(uint64_t handle, float x_pt, float y_pt, float w_pt, float h_pt) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        slot->canvas.imeRectPt = CGRectMake(x_pt, y_pt, w_pt, h_pt);
    }
}

void bk_set_a11y_nodes(uint64_t handle,
                       const BkAxNode *nodes, size_t node_count,
                       const uint8_t *strings, size_t strings_len) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [[slot->canvas activeSurfaceCanvas] updateA11yNodes:nodes count:node_count strings:strings len:strings_len];
    }
}

// ----------------------------------------------------------------------------
// Services, Shortcuts and Writing Tools: the text of the selected rows goes out, and what comes back goes where the user types.
// Hosted fields are AppKit's own and do this by themselves.
// ----------------------------------------------------------------------------

static BOOL bk_is_plain_text_type(NSPasteboardType type) {
    return [type isEqualToString:NSPasteboardTypeString] || [type isEqualToString:@"NSStringPboardType"];
}

static void bk_register_services(void) {
    [NSApp registerServicesMenuSendTypes:@[NSPasteboardTypeString] returnTypes:@[NSPasteboardTypeString]];
}

@implementation BKCanvasView (Services)
/// What Copy and the services get: the text selected in the page, or else its selected rows, a line for each, as VoiceOver
/// reads them.
- (NSString *)selectedRowsText {
    if (_drawnSelection.length > 0) return _drawnSelection;
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (size_t i = 0; i < _axCount; i++) {
        const BkAxNode *n = &_axNodes[i];
        BOOL row = n->role == 15u || (n->flags & BK_AX_FLAG_ROW) != 0u;
        if (!row || !(n->flags & BK_AX_FLAG_SELECTED) || !n->label_len || (size_t)n->label_off + n->label_len > _axStringsLen) continue;
        NSString *label = [[NSString alloc] initWithBytes:_axStrings + n->label_off length:n->label_len encoding:NSUTF8StringEncoding];
        if (label.length > 0) [lines addObject:label];
    }
    return [lines componentsJoinedByString:@"\n"];
}

/// AppKit asks this for each service while a menu opens.
- (id)validRequestorForSendType:(NSPasteboardType)sendType returnType:(NSPasteboardType)returnType {
    BOOL gives = !sendType || (bk_is_plain_text_type(sendType) && [self selectedRowsText].length > 0);
    BOOL takes = !returnType || (bk_is_plain_text_type(returnType) && [self drawnTextFocused]);
    if ((sendType || returnType) && gives && takes) return self;
    return [super validRequestorForSendType:sendType returnType:returnType];
}

- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)pboard types:(NSArray<NSPasteboardType> *)types {
    NSString *text = [self selectedRowsText];
    if (text.length == 0) return NO;
    for (NSPasteboardType type in types) {
        if (!bk_is_plain_text_type(type)) continue;
        [pboard clearContents];
        return [pboard setString:text forType:NSPasteboardTypeString];
    }
    return NO;
}

- (BOOL)readSelectionFromPasteboard:(NSPasteboard *)pboard {
    NSString *text = [pboard stringForType:NSPasteboardTypeString];
    if (text.length == 0 || ![self drawnTextFocused]) return NO;
    [self insertText:text replacementRange:NSMakeRange(NSNotFound, 0)];
    return YES;
}
@end

void bk_canvas_selection(uint64_t handle, const uint8_t *text, size_t text_len) {
    @autoreleasepool {
        BkWindowSlot *slot = bk_slot_get(handle);
        if (!slot || !slot->canvas) return;
        // A sheet and the window behind it each have a canvas, and only one of them the selection
        NSString *selection = text && text_len ? [[NSString alloc] initWithBytes:text length:text_len encoding:NSUTF8StringEncoding] : nil;
        BKCanvasView *active = [slot->canvas activeSurfaceCanvas], *page = active ?: slot->canvas;
        BOOL more = page->_drawnSelection.length > 0u;
        slot->canvas->_drawnSelection = selection;
        if (active) active->_drawnSelection = selection;
        if (selection.length == 0u) return;
        // Text that streams in can change what is selected while the person types elsewhere. That leaves the keyboard alone.
        BOOL hasKeys = page.window.firstResponder == page;
        if (more && !hasKeys) return;
        [page takeKeysForSelection];
    }
}

// Native AppKit Menu Bar & Context Menus

static NSMutableDictionary<NSNumber *, NSNumber *> *g_pending_flags = nil; // item id -> 1 greyed, 2 checked
static NSMutableString *g_pending_symbols = nil;
static NSMenu *g_pending_services_menu = nil;
enum { BK_MENU_CUSTOMIZE_TOOLBAR = 0x41000008u }; // UI_MENU_CUSTOMIZE_TOOLBAR
static NSString *g_bar_structure = nil; // of the installed menu bar as it was made; AppKit adds items of its own to it

/// What a menu consists of, without what changes while the app runs: checks and greyed items.
static void bk_menu_structure(NSMenu *menu, NSMutableString *out) {
    for (NSMenuItem *it in menu.itemArray) {
        [out appendFormat:@"%@\x1f%@\x1f%ld\x1f%@\x1f%lx\x1f%d\x1e", it.isSeparatorItem ? @"-" : it.title, it.action ? NSStringFromSelector(it.action) : @"",
            (long)it.tag, it.keyEquivalent, (unsigned long)it.keyEquivalentModifierMask, it.isAlternate];
        if (!it.submenu) continue;
        [out appendString:@"{"];
        bk_menu_structure(it.submenu, out);
        [out appendString:@"}"];
    }
}

static void bk_menu_each_item(NSMenu *menu, void (NS_NOESCAPE ^visit)(NSMenuItem *item, NSMenu *menu)) {
    for (NSMenuItem *it in menu.itemArray) {
        visit(it, menu);
        if (it.submenu) bk_menu_each_item(it.submenu, visit);
    }
}

static void bk_menu_flags_apply(BkWindowSlot *slot) {
    NSDictionary<NSNumber *, NSNumber *> *flags = slot ? slot->canvas.menuFlags : nil;
    if (flags.count == 0) return;
    bk_menu_each_item(NSApp.mainMenu, ^(NSMenuItem *it, NSMenu *menu) {
        (void)menu;
        if (it.action != @selector(onMenuItem:)) return;
        NSNumber *f = flags[@((uint32_t)it.tag)];
        if (!f) return;
        BOOL on = (f.unsignedIntValue & 1u) == 0u;
        NSControlStateValue state = (f.unsignedIntValue & 2u) != 0u ? NSControlStateValueOn : NSControlStateValueOff;
        if (it.enabled != on) it.enabled = on;
        if (it.state != state) it.state = state;
        it.representedObject = @(on); // for validateMenuItem:
    });
}

@interface BKMacHostedToolbarManager (Find) // toolbar.inc
- (BOOL)focusSearch:(BOOL)act;
@end

@interface BKMacHostedSidebarManager (Drops) // sidebar.inc
- (BOOL)hasNewSelection;
@end

@implementation BKCanvasView (Commands)
- (BOOL)sidebarHasNewSelection { return [_sidebarMgr hasNewSelection]; }
- (BOOL)coverIsOpen { return _coverOpen; }
- (void)toolbarFollowsInspector { [_toolbarMgr followInspector]; }
- (BOOL)focusToolbarSearch:(BOOL)act { return [_toolbarMgr focusSearch:act]; }
@end

/// Typing in a field of AppKit's, in one that the app draws, or into an input method.
static BOOL bk_menu_is_typing(BkWindowSlot *slot) {
    NSResponder *r = (NSApp.keyWindow ?: (slot ? slot->window : nil)).firstResponder;
    if ([r isKindOfClass:NSTextView.class]) return ((NSTextView *)r).isEditable || ((NSTextView *)r).hasMarkedText;
    if ([r isKindOfClass:BKCanvasView.class]) return [(BKCanvasView *)r drawnTextFocused] || [(BKCanvasView *)r hasMarkedText];
    return NO;
}

static BOOL bk_menu_find(BkWindowSlot *slot, NSMenuItem *item, BOOL act) {
    NSResponder *r = (NSApp.keyWindow ?: (slot ? slot->window : nil)).firstResponder;
    if ([r isKindOfClass:NSTextView.class] && ((NSTextView *)r).usesFindBar) {
        if (!act) return [(NSTextView *)r validateUserInterfaceItem:item];
        [(NSTextView *)r performTextFinderAction:item];
        return YES;
    }
    if (!slot || slot->window.attachedSheet || [slot->canvas coverIsOpen]) return NO;
    // A Find item that yielded its shortcut to the app must not focus the toolbar.
    return item.keyEquivalent.length && [slot->canvas focusToolbarSearch:act];
}

// ----------------------------------------------------------------------------
// The command palette (Cmd+K): everything the menu bar of the app can do, found by a few letters of its name
// ----------------------------------------------------------------------------

/// `ui_fuzzy_match` of ui_palette.blood in C, held to the same scores by the tests of both.
/// Returns INT32_MIN for no match. `at` takes the matched bytes of the title, one for each letter of the query, up to 256.
int32_t bk_palette_score(const char *query, size_t queryLen, const char *title, size_t m, uint32_t *at, size_t *atCount) {
    enum { NONE = -1000000000, FLOOR = -500000000 };
    uint8_t q[256];
    size_t n = 0;
    if (atCount) *atCount = 0;
#define BK_FOLD(c) ((uint8_t)((c) >= 'A' && (c) <= 'Z' ? (c) + 32 : (c)))
    for (size_t i = 0; i < queryLen; i++) {
        if (query[i] == ' ' || query[i] == '\t') continue;
        if (n == 256) return INT32_MIN;
        q[n++] = BK_FOLD((uint8_t)query[i]);
    }
    if (n == 0 || n > m || m > 256) return INT32_MIN;
    const uint8_t *t = (const uint8_t *)title;
    size_t k = 0;
    for (size_t j = 0; j < m && k < n; j++) if (BK_FOLD(t[j]) == q[k]) k++;
    if (k < n) return INT32_MIN;
    int32_t bonus[256];
    for (size_t j = 0; j < m; j++) {
        uint8_t p = j ? t[j - 1] : 0;
        bonus[j] = j == 0 ? 1200 : p == '/' ? 900 : p == ' ' || p == '\t' || p == '-' || p == '_' ? 800 : p == '.' ? 600
                 : t[j] >= 'A' && t[j] <= 'Z' && p >= 'a' && p <= 'z' ? 700 : 0;
    }
    int32_t *ends = malloc(2 * n * m * sizeof(int32_t)), *best = ends ? ends + n * m : NULL;
    if (!ends) return INT32_MIN;
    for (size_t i = 0; i < n; i++) {
        int32_t gap = i + 1 == n ? 5 : 10, run = NONE;
        for (size_t j = 0; j < m; j++) {
            int32_t here = NONE;
            if (q[i] == BK_FOLD(t[j])) {
                if (i == 0) here = bonus[j] - (int32_t)j * 5;
                else if (j > 0) {
                    size_t before = (i - 1) * m + j - 1;
                    if (best[before] > FLOOR) here = best[before] + bonus[j];
                    if (ends[before] > FLOOR && ends[before] + 1000 > here) here = ends[before] + 1000;
                }
            }
            if (run > FLOOR) run -= gap;
            if (here > run) run = here;
            ends[i * m + j] = here;
            best[i * m + j] = run;
        }
    }
#undef BK_FOLD
    int32_t score = best[n * m - 1];
    if (score > FLOOR && at && atCount) {
        size_t j = m;
        BOOL joined = NO;
        for (size_t i = n; i > 0; i--) {
            while (j > 0) {
                j--;
                size_t cell = (i - 1) * m + j;
                if (ends[cell] <= FLOOR || !(joined || ends[cell] == best[cell])) continue;
                joined = i > 1 && j > 0 && ends[cell - m - 1] > FLOOR && best[cell] == ends[cell - m - 1] + 1000;
                at[i - 1] = (uint32_t)j;
                break;
            }
        }
        *atCount = n;
    }
    free(ends);
    return score > FLOOR ? score : INT32_MIN;
}

static const CGFloat BK_PALETTE_W = 560.0, BK_PALETTE_FIELD_H = 52.0, BK_PALETTE_ROW_H = 30.0;
static const NSInteger BK_PALETTE_ROWS = 10;

@interface BKPaletteCommand : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *place; // the menu it is in
@property (nonatomic, copy) NSString *keys;  // such as ⇧⌘N
@property (nonatomic, assign) uint32_t tag;
@property (nonatomic, assign) int32_t score;
@property (nonatomic, copy) NSIndexSet *hits; // the letters of the title that matched
@end
@implementation BKPaletteCommand
@end

/// The table never has the keyboard, the field above it does. Its chosen row is still the one Return runs.
@interface BKPaletteRowView : NSTableRowView
@end
@implementation BKPaletteRowView
- (BOOL)isEmphasized { return YES; }
@end

@interface BKMacPalettePanel : NSPanel <NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate>
@property (nonatomic, assign) uint64_t bkHandle;
@property (nonatomic, strong) NSSearchField *field;
@property (nonatomic, strong) NSTableView *table;
@property (nonatomic, copy) NSArray<BKPaletteCommand *> *commands; // all of them, in the menu bar's order
@property (nonatomic, copy) NSArray<BKPaletteCommand *> *shown;
- (void)refilter;
- (void)runSelected;
@end

static BKMacPalettePanel *g_palette = nil;

static NSString *bk_menu_keys_text(NSMenuItem *it) {
    if (it.keyEquivalent.length == 0) return @"";
    NSMutableString *s = [NSMutableString string];
    NSEventModifierFlags m = it.keyEquivalentModifierMask;
    if (m & NSEventModifierFlagControl) [s appendString:@"⌃"];
    if (m & NSEventModifierFlagOption) [s appendString:@"⌥"];
    if (m & NSEventModifierFlagShift) [s appendString:@"⇧"];
    if (m & NSEventModifierFlagCommand) [s appendString:@"⌘"];
    unichar c = [it.keyEquivalent characterAtIndex:0];
    NSString *named = c == NSUpArrowFunctionKey ? @"↑" : c == NSDownArrowFunctionKey ? @"↓" : c == NSLeftArrowFunctionKey ? @"←"
                    : c == NSRightArrowFunctionKey ? @"→" : c == '\r' ? @"↩" : c == '\t' ? @"⇥" : c == 0x1b ? @"⎋" : c == ' ' ? @"Space"
                    : c == NSBackspaceCharacter ? @"⌫" : c == NSDeleteFunctionKey ? @"⌦"
                    : c >= NSF1FunctionKey && c <= NSF35FunctionKey ? [NSString stringWithFormat:@"F%d", c - NSF1FunctionKey + 1] : nil;
    [s appendString:named ?: it.keyEquivalent.uppercaseString];
    return s;
}

@implementation BKMacPalettePanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }

- (instancetype)initForSlot:(BkWindowSlot *)slot {
    self = [super initWithContentRect:NSMakeRect(0, 0, BK_PALETTE_W, BK_PALETTE_FIELD_H) styleMask:NSWindowStyleMaskBorderless
                              backing:NSBackingStoreBuffered defer:YES];
    if (!self) return nil;
    _bkHandle = slot->handle;
    self.releasedWhenClosed = NO;
    self.hidesOnDeactivate = NO; // it closes when it is no longer the key window
    self.opaque = NO;
    self.backgroundColor = NSColor.clearColor;
    self.hasShadow = YES;
    self.animationBehavior = NSWindowAnimationBehaviorNone;
    self.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorMoveToActiveSpace;
    self.appearance = slot->window.appearance;
    self.title = @"Command Palette";
    self.accessibilitySubrole = NSAccessibilityDialogSubrole;
    self.delegate = self;

    NSView *content = self.contentView;
    NSView *glass = bk_make_glass_subview(0u);
    glass.frame = content.bounds;
    glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    glass.hidden = NO;
    glass.alphaValue = 1.0;
    bk_apply_glass_radius(glass, 16.0f);
    [content addSubview:glass];

    _field = [[NSSearchField alloc] initWithFrame:NSMakeRect(12.0, 10.0, BK_PALETTE_W - 24.0, 32.0)];
    _field.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    _field.font = [NSFont systemFontOfSize:16.0];
    _field.controlSize = NSControlSizeLarge;
    _field.focusRingType = NSFocusRingTypeNone; // the only field, and it always has the keyboard
    _field.placeholderString = @"Search commands";
    _field.accessibilityLabel = @"Command Palette";
    _field.delegate = self;
    [content addSubview:_field];

    _table = [[NSTableView alloc] initWithFrame:NSZeroRect];
    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"command"];
    col.resizingMask = NSTableColumnAutoresizingMask;
    [_table addTableColumn:col];
    _table.headerView = nil;
    _table.rowHeight = BK_PALETTE_ROW_H;
    _table.intercellSpacing = NSZeroSize;
    _table.style = NSTableViewStyleInset;
    _table.backgroundColor = NSColor.clearColor;
    _table.refusesFirstResponder = YES;
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.action = @selector(runSelected);
    _table.accessibilityLabel = @"Commands";
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.documentView = _table;
    [content addSubview:scroll];

    NSMutableArray<BKPaletteCommand *> *all = [NSMutableArray array];
    bk_menu_each_item(NSApp.mainMenu, ^(NSMenuItem *it, NSMenu *menu) {
        // By what the app turned off only: whether the user is typing has nothing to do with it here
        if (it.action != @selector(onMenuItem:) || it.target != g_menu_target || (uint32_t)it.tag == BK_MENU_PALETTE ||
            [it.representedObject isEqual:@NO] || it.title.length == 0) return;
        BKPaletteCommand *c = [[BKPaletteCommand alloc] init];
        c.title = it.title;
        c.place = menu.title;
        c.keys = bk_menu_keys_text(it);
        c.tag = (uint32_t)it.tag;
        [all addObject:c];
    });
    self.commands = all;
    [self refilter];
    return self;
}

- (void)refilter {
    NSData *q = [_field.stringValue dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    BOOL all = [_field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length == 0;
    NSMutableArray<BKPaletteCommand *> *found = [NSMutableArray array];
    for (BKPaletteCommand *c in self.commands) {
        c.hits = nil;
        c.score = 0;
        if (!all) {
            const char *t = c.title.UTF8String ?: "";
            uint32_t at[256];
            size_t n = 0;
            c.score = bk_palette_score(q.bytes, q.length, t, strlen(t), at, &n);
            if (c.score == INT32_MIN) continue;
            NSMutableIndexSet *hits = [NSMutableIndexSet indexSet];
            for (size_t i = 0; i < n; i++) {
                NSString *before = [[NSString alloc] initWithBytes:t length:at[i] encoding:NSUTF8StringEncoding];
                if (before && before.length < c.title.length) [hits addIndex:before.length];
            }
            c.hits = hits;
        }
        [found addObject:c];
    }
    if (!all) {
        // The sort is stable, so equals stay in the menu bar's order
        [found sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(BKPaletteCommand *a, BKPaletteCommand *b) {
            if (a.score != b.score) return a.score > b.score ? NSOrderedAscending : NSOrderedDescending;
            NSUInteger al = [a.title lengthOfBytesUsingEncoding:NSUTF8StringEncoding], bl = [b.title lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
            return al == bl ? NSOrderedSame : al < bl ? NSOrderedAscending : NSOrderedDescending;
        }];
    }
    self.shown = found;
    [_table reloadData];
    if (found.count > 0) {
        [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        [_table scrollRowToVisible:0];
    }
    [self layoutPanel];
}

/// Under the title bar of its window, as high as the commands it shows. The top stays where it is while they change.
- (void)layoutPanel {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    NSRect win = slot->window.frame;
    CGFloat w = fmin(BK_PALETTE_W, fmax(320.0, win.size.width - 40.0));
    NSInteger rows = MIN((NSInteger)self.shown.count, BK_PALETTE_ROWS);
    CGFloat list = rows > 0 ? (CGFloat)rows * BK_PALETTE_ROW_H + 20.0 : 0.0, h = BK_PALETTE_FIELD_H + list;
    CGFloat top = NSMaxY(win) - fmax(64.0, win.size.height * 0.16);
    [self setFrame:NSMakeRect(floor(NSMidX(win) - w * 0.5), floor(top - h), w, h) display:YES];
    _field.frame = NSMakeRect(12.0, h - 42.0, w - 24.0, 32.0);
    NSScrollView *scroll = _table.enclosingScrollView;
    scroll.hidden = rows == 0;
    scroll.frame = NSMakeRect(0.0, 0.0, w, list);
    [_table sizeLastColumnToFit];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { (void)tableView; return (NSInteger)self.shown.count; }
- (NSTableRowView *)tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row {
    (void)tableView; (void)row;
    return [[BKPaletteRowView alloc] init];
}
- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    (void)tableView; (void)column;
    BKPaletteCommand *c = self.shown[(NSUInteger)row];
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:c.title
        attributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:13.0], NSForegroundColorAttributeName: NSColor.labelColor }];
    [c.hits enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        (void)stop;
        [text addAttribute:NSFontAttributeName value:[NSFont systemFontOfSize:13.0 weight:NSFontWeightBold]
                     range:[c.title rangeOfComposedCharacterSequenceAtIndex:i]];
    }];
    NSTableCellView *cell = [[NSTableCellView alloc] init];
    NSTextField *title = [NSTextField labelWithAttributedString:text];
    title.lineBreakMode = NSLineBreakByTruncatingTail;
    NSTextField *place = [NSTextField labelWithString:c.keys.length > 0 ? [NSString stringWithFormat:@"%@   %@", c.place, c.keys] : c.place];
    place.font = [NSFont systemFontOfSize:12.0];
    place.textColor = NSColor.secondaryLabelColor;
    [title setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    for (NSTextField *f in @[title, place]) {
        f.translatesAutoresizingMaskIntoConstraints = NO;
        [cell addSubview:f];
        [f.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor].active = YES;
    }
    cell.textField = title;
    [NSLayoutConstraint activateConstraints:@[
        [title.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:6.0],
        [place.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-6.0],
        [place.leadingAnchor constraintGreaterThanOrEqualToAnchor:title.trailingAnchor constant:12.0],
    ]];
    return cell;
}

- (void)controlTextDidChange:(NSNotification *)note {
    (void)note;
    NSTextView *editor = (NSTextView *)_field.currentEditor;
    if (editor.hasMarkedText) return; // not yet what the user means
    [self refilter];
}

- (void)moveBy:(NSInteger)step {
    NSInteger n = (NSInteger)self.shown.count;
    if (n == 0) return;
    NSInteger row = MAX(0, MIN(n - 1, _table.selectedRow + step));
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
    [_table scrollRowToVisible:row];
    // VoiceOver stays in the field, so it is told
    NSAccessibilityPostNotificationWithUserInfo(self, NSAccessibilityAnnouncementRequestedNotification,
        @{ NSAccessibilityAnnouncementKey: self.shown[(NSUInteger)row].title, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh) });
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command {
    (void)control;
    if (textView.hasMarkedText) return NO; // the input method's own candidates, Return and Escape
    if (command == @selector(moveDown:)) { [self moveBy:1]; return YES; }
    if (command == @selector(moveUp:)) { [self moveBy:-1]; return YES; }
    if (command == @selector(scrollPageDown:) || command == @selector(pageDown:)) { [self moveBy:BK_PALETTE_ROWS]; return YES; }
    if (command == @selector(scrollPageUp:) || command == @selector(pageUp:)) { [self moveBy:-BK_PALETTE_ROWS]; return YES; }
    if (command == @selector(insertNewline:)) { [self runSelected]; return YES; }
    if (command == @selector(cancelOperation:)) {
        if (_field.stringValue.length == 0) { bk_palette_close(); return YES; }
        _field.stringValue = @"";
        [self refilter];
        return YES;
    }
    return NO;
}

- (void)runSelected {
    NSInteger row = _table.selectedRow;
    if (row < 0 || row >= (NSInteger)self.shown.count) return;
    uint32_t tag = self.shown[(NSUInteger)row].tag;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    bk_palette_close();
    if (!slot) return;
    bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_MENU_ACTION, .a = tag});
    [slot->canvas requestDisplayLinkWake:YES];
}

- (void)windowDidResignKey:(NSNotification *)note { (void)note; if (g_palette == self) bk_palette_close(); }
@end

static uint64_t bk_palette_owner(NSWindow *window) { return g_palette && window == g_palette ? g_palette.bkHandle : 0; }

/// Whether there was one to close.
static BOOL bk_palette_close(void) {
    BKMacPalettePanel *p = g_palette;
    if (!p) return NO;
    g_palette = nil; // before the window gives up the keyboard, which closes it too
    BOOL wasKey = p.isKeyWindow;
    NSWindow *parent = p.parentWindow;
    [parent removeChildWindow:p];
    [p orderOut:nil];
    if (wasKey) [parent makeKeyWindow];
    return YES;
}

static void bk_palette_close_with(uint64_t handle) { if (g_palette.bkHandle == handle) bk_palette_close(); }

static void bk_palette_toggle(BkWindowSlot *slot) {
    if (bk_palette_close()) return;
    if (!slot || !slot->window || slot->is_headless || slot->window.attachedSheet || [slot->canvas coverIsOpen]) return;
    BKMacPalettePanel *p = g_palette = [[BKMacPalettePanel alloc] initForSlot:slot];
    [slot->window addChildWindow:p ordered:NSWindowAbove];
    [p makeKeyAndOrderFront:nil];
    [p makeFirstResponder:p.field];
}

void bk_menu_bar_begin(void) {
    if (!g_menu_target) g_menu_target = [[BKMenuTarget alloc] init];
    g_pending_bar = [[NSMenu alloc] initWithTitle:@"MainMenu"];
    g_pending_menu_count = 0;
    g_pending_windows_menu = nil;
    g_pending_help_menu = nil;
    g_pending_flags = [NSMutableDictionary dictionary];
    g_pending_symbols = [NSMutableString string];
}

static NSString *bk_bundle_app_name(void) {
    NSBundle *b = [NSBundle mainBundle];
    NSString *disp = [b objectForInfoDictionaryKey:@"CFBundleDisplayName"];
    if ([disp isKindOfClass:[NSString class]] && disp.length > 0) return disp;
    NSString *bn = [b objectForInfoDictionaryKey:@"CFBundleName"];
    if ([bn isKindOfClass:[NSString class]] && bn.length > 0) return bn;
    NSString *pn = [[NSProcessInfo processInfo] processName];
    return (pn && pn.length > 0) ? pn : @"App";
}

@interface BKAboutTarget : NSObject
@end
@implementation BKAboutTarget
/// The standard panel, which finds the name, the version, the icon and the copyright in the Info.plist. The credits of
/// `bk.json` (`mac.credits`) are there too, and AppKit would only look for them in a file.
- (void)onAbout:(id)sender {
    (void)sender;
    NSMutableDictionary<NSAboutPanelOptionKey, id> *options = [NSMutableDictionary dictionary];
    NSString *credits = [NSBundle.mainBundle objectForInfoDictionaryKey:@"BKCredits"];
    if ([credits isKindOfClass:[NSString class]] && credits.length > 0) {
        NSMutableParagraphStyle *centered = [[NSMutableParagraphStyle alloc] init];
        centered.alignment = NSTextAlignmentCenter;
        options[NSAboutPanelOptionCredits] = [[NSAttributedString alloc] initWithString:credits attributes:@{
            NSFontAttributeName: [NSFont systemFontOfSize:NSFont.smallSystemFontSize],
            NSForegroundColorAttributeName: NSColor.labelColor,
            NSParagraphStyleAttributeName: centered,
        }];
    }
    [NSApp orderFrontStandardAboutPanelWithOptions:options];
}
@end

static BKAboutTarget *bk_about_target(void) {
    static BKAboutTarget *target = nil;
    if (!target) target = [[BKAboutTarget alloc] init];
    return target;
}

uint32_t bk_menu_bar_add_standard_app_menu(const uint8_t *app_name, size_t app_name_len,
                                           uint32_t has_settings, uint32_t settings_id, uint32_t quit_id) {
    if (!g_pending_bar || g_pending_menu_count >= BK_MAX_MENUS) return UINT32_MAX;
    NSString *name = (app_name && app_name_len > 0)
        ? [[NSString alloc] initWithBytes:app_name length:app_name_len encoding:NSUTF8StringEncoding]
        : bk_bundle_app_name();
    NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:name action:nil keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:name];
    top.submenu = sub;
    [g_pending_bar addItem:top];
    uint32_t idx = g_pending_menu_count++;
    g_pending_submenus[idx] = sub;

    NSMenuItem *aboutItem = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"About %@", name]
                                                       action:@selector(onAbout:)
                                                keyEquivalent:@""];
    aboutItem.target = bk_about_target();
    [sub addItem:aboutItem];
    [sub addItem:[NSMenuItem separatorItem]];

    if (has_settings != 0u) {
        NSMenuItem *settingsItem = [[NSMenuItem alloc] initWithTitle:@"Settings…"
                                                              action:@selector(onMenuItem:)
                                                       keyEquivalent:@","];
        settingsItem.tag = (NSInteger)settings_id;
        settingsItem.target = g_menu_target;
        settingsItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
        [sub addItem:settingsItem];
        [sub addItem:[NSMenuItem separatorItem]];
    }

    NSMenuItem *servicesItem = [[NSMenuItem alloc] initWithTitle:@"Services" action:nil keyEquivalent:@""];
    NSMenu *servicesMenu = [[NSMenu alloc] initWithTitle:@"Services"];
    servicesItem.submenu = servicesMenu;
    [sub addItem:servicesItem];
    g_pending_services_menu = servicesMenu;
    [sub addItem:[NSMenuItem separatorItem]];

    NSMenuItem *hideItem = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"Hide %@", name]
                                                      action:@selector(hide:)
                                               keyEquivalent:@"h"];
    hideItem.target = NSApp;
    hideItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:hideItem];

    NSMenuItem *hideOthers = [[NSMenuItem alloc] initWithTitle:@"Hide Others"
                                                        action:@selector(hideOtherApplications:)
                                                 keyEquivalent:@"h"];
    hideOthers.target = NSApp;
    hideOthers.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    [sub addItem:hideOthers];

    NSMenuItem *showAll = [[NSMenuItem alloc] initWithTitle:@"Show All"
                                                     action:@selector(unhideAllApplications:)
                                              keyEquivalent:@""];
    showAll.target = NSApp;
    [sub addItem:showAll];
    [sub addItem:[NSMenuItem separatorItem]];

    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"Quit %@", name]
                                                      action:@selector(onMenuItem:)
                                               keyEquivalent:@"q"];
    quitItem.tag = (NSInteger)quit_id;
    quitItem.target = g_menu_target;
    quitItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:quitItem];
    return idx;
}

uint32_t bk_menu_bar_add_menu(const uint8_t *title, size_t title_len) {
    if (!g_pending_bar || g_pending_menu_count >= BK_MAX_MENUS) return UINT32_MAX;
    NSString *t = title ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding] : @"Menu";
    NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:t action:nil keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:t];
    top.submenu = sub;
    [g_pending_bar addItem:top];
    uint32_t idx = g_pending_menu_count++;
    g_pending_submenus[idx] = sub;
    return idx;
}

static NSString *bk_normalize_menu_key_equiv(const uint8_t *key_equiv, size_t key_len, uint32_t mods) {
    if (!key_equiv || key_len == 0) return @"";
    NSString *k = [[NSString alloc] initWithBytes:key_equiv length:key_len encoding:NSUTF8StringEncoding];
    if (!k || k.length == 0) return @"";
    // AppKit matches Shift-Cmd-G against "G", even with Shift in the modifier mask.
    if (k.length == 1) return (mods & BK_MOD_SHIFT) ? k.uppercaseString : k;
    NSString *lo = [k lowercaseString];
    if ([lo isEqualToString:@"backspace"]) { unichar c = NSBackspaceCharacter; return [NSString stringWithCharacters:&c length:1]; }
    if ([lo isEqualToString:@"delete"] || [lo isEqualToString:@"del"]) { unichar c = NSDeleteFunctionKey; return [NSString stringWithCharacters:&c length:1]; }
    if ([lo isEqualToString:@"return"] || [lo isEqualToString:@"enter"]) return @"\r";
    if ([lo isEqualToString:@"escape"] || [lo isEqualToString:@"esc"]) return @"\x1b";
    if ([lo isEqualToString:@"tab"]) return @"\t";
    if ([lo isEqualToString:@"space"]) return @" ";
    if ([lo isEqualToString:@"up"]) { unichar c = NSUpArrowFunctionKey; return [NSString stringWithCharacters:&c length:1]; }
    if ([lo isEqualToString:@"down"]) { unichar c = NSDownArrowFunctionKey; return [NSString stringWithCharacters:&c length:1]; }
    if ([lo isEqualToString:@"left"]) { unichar c = NSLeftArrowFunctionKey; return [NSString stringWithCharacters:&c length:1]; }
    if ([lo isEqualToString:@"right"]) { unichar c = NSRightArrowFunctionKey; return [NSString stringWithCharacters:&c length:1]; }
    return k;
}

void bk_menu_bar_add_item(uint32_t menu_idx, uint32_t item_id,
                          const uint8_t *title, size_t title_len,
                          const uint8_t *key_equiv, size_t key_len,
                          uint32_t mods) {
    if (menu_idx >= g_pending_menu_count || !g_pending_submenus[menu_idx]) return;
    NSString *t = title ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding] : @"";
    NSString *k = bk_normalize_menu_key_equiv(key_equiv, key_len, mods);
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:t action:@selector(onMenuItem:) keyEquivalent:k];
    item.tag = (NSInteger)item_id;
    item.target = g_menu_target;
    if (item_id == BK_MENU_CUSTOMIZE_TOOLBAR) { // the window in front does it, and greys it out without a toolbar to change
        item.action = @selector(runToolbarCustomizationPalette:);
        item.target = nil;
    }
    NSEventModifierFlags mask = 0;
    if (mods & BK_MOD_SHIFT) mask |= NSEventModifierFlagShift;
    if (mods & BK_MOD_CTRL)  mask |= NSEventModifierFlagControl;
    if (mods & BK_MOD_ALT)   mask |= NSEventModifierFlagOption;
    if (mods & BK_MOD_CMD)   mask |= NSEventModifierFlagCommand;
    item.keyEquivalentModifierMask = mask;
    [g_pending_submenus[menu_idx] addItem:item];
}

void bk_menu_bar_add_separator(uint32_t menu_idx) {
    if (menu_idx >= g_pending_menu_count || !g_pending_submenus[menu_idx]) return;
    [g_pending_submenus[menu_idx] addItem:[NSMenuItem separatorItem]];
}

uint32_t bk_menu_bar_add_standard_edit_menu(void) {
    if (!g_pending_bar || g_pending_menu_count >= BK_MAX_MENUS) return UINT32_MAX;
    NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:@"Edit" action:nil keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:@"Edit"];
    top.submenu = sub;
    [g_pending_bar addItem:top];
    uint32_t editIdx = g_pending_menu_count++;
    g_pending_submenus[editIdx] = sub;

    // Nil-target standard responder actions so Cmd+Z/X/C/V/A dispatch directly to firstResponder (BKCanvasView)!
    NSMenuItem *undoItem = [[NSMenuItem alloc] initWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    undoItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:undoItem];

    NSMenuItem *redoItem = [[NSMenuItem alloc] initWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"z"];
    redoItem.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [sub addItem:redoItem];

    [sub addItem:[NSMenuItem separatorItem]];

    NSMenuItem *cutItem = [[NSMenuItem alloc] initWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    cutItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:cutItem];

    NSMenuItem *copyItem = [[NSMenuItem alloc] initWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    copyItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:copyItem];

    NSMenuItem *pasteItem = [[NSMenuItem alloc] initWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    pasteItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:pasteItem];

    [sub addItem:[NSMenuItem separatorItem]];

    NSMenuItem *selAllItem = [[NSMenuItem alloc] initWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    selAllItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:selAllItem];

    [sub addItem:[NSMenuItem separatorItem]];

    // Edit → Find (nil-target `performTextFinderAction:` validated by first responder / NSTextView UsesFindBar).
    NSMenuItem *findTop = [[NSMenuItem alloc] initWithTitle:@"Find" action:nil keyEquivalent:@""];
    NSMenu *findMenu = [[NSMenu alloc] initWithTitle:@"Find"];
    findMenu.autoenablesItems = YES;
    findTop.submenu = findMenu;
    [sub addItem:findTop];
    struct { NSString *title; NSInteger tag; NSString *key; NSEventModifierFlags mods; } findItems[] = {
        { @"Find…", 1, @"f", NSEventModifierFlagCommand },
        { @"Find and Replace…", 12, @"f", NSEventModifierFlagCommand | NSEventModifierFlagOption },
        { @"Find Next", 2, @"g", NSEventModifierFlagCommand },
        { @"Find Previous", 3, @"g", NSEventModifierFlagCommand | NSEventModifierFlagShift },
        { @"Use Selection for Find", 7, @"e", NSEventModifierFlagCommand },
    };
    for (size_t fi = 0; fi < sizeof(findItems) / sizeof(findItems[0]); fi++) {
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:findItems[fi].title
                                                    action:@selector(performTextFinderAction:)
                                             keyEquivalent:findItems[fi].key];
        it.tag = findItems[fi].tag;
        it.keyEquivalentModifierMask = findItems[fi].mods;
        if (it.tag == NSTextFinderActionShowFindInterface) it.target = g_menu_target; // a page without a find bar has a search field
        [findMenu addItem:it];
    }

    // Edit → Spelling and Grammar (first-responder actions for NSTextView).
    NSMenuItem *spellTop = [[NSMenuItem alloc] initWithTitle:@"Spelling and Grammar" action:nil keyEquivalent:@""];
    NSMenu *spellMenu = [[NSMenu alloc] initWithTitle:@"Spelling and Grammar"];
    spellMenu.autoenablesItems = YES;
    spellTop.submenu = spellMenu;
    [sub addItem:spellTop];
    NSMenuItem *spellWhileTyping = [[NSMenuItem alloc] initWithTitle:@"Check Spelling While Typing"
                                                               action:@selector(toggleContinuousSpellChecking:)
                                                        keyEquivalent:@""];
    [spellMenu addItem:spellWhileTyping];
    NSMenuItem *showSpelling = [[NSMenuItem alloc] initWithTitle:@"Show Spelling and Grammar"
                                                           action:@selector(showGuessPanel:)
                                                    keyEquivalent:@":"];
    showSpelling.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [spellMenu addItem:showSpelling];
    NSMenuItem *checkGrammar = [[NSMenuItem alloc] initWithTitle:@"Check Grammar With Spelling"
                                                           action:@selector(toggleGrammarChecking:)
                                                    keyEquivalent:@""];
    [spellMenu addItem:checkGrammar];
    return editIdx;
}

/// The Window menu of an app whose windows can be tabs. AppKit has the actions and greys them out, but adds no items.
static void bk_menu_add_tab_items(NSMenu *menu) {
    struct { NSString *title; SEL action; NSString *key; NSEventModifierFlags mods; } items[] = {
        {@"Show Previous Tab", @selector(selectPreviousTab:), @"\t", NSEventModifierFlagControl | NSEventModifierFlagShift},
        {@"Show Next Tab", @selector(selectNextTab:), @"\t", NSEventModifierFlagControl},
        {@"Show Tab Bar", @selector(toggleTabBar:), @"", 0},
        {@"Show All Tabs", @selector(toggleTabOverview:), @"\\", NSEventModifierFlagCommand | NSEventModifierFlagShift},
        {@"Move Tab to New Window", @selector(moveTabToNewWindow:), @"", 0},
        {@"Merge All Windows", @selector(mergeAllWindows:), @"", 0},
    };
    for (size_t i = 0; i < sizeof(items) / sizeof(items[0]); i++) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:items[i].title action:items[i].action keyEquivalent:items[i].key];
        if (items[i].key.length > 0) item.keyEquivalentModifierMask = items[i].mods;
        [menu addItem:item];
    }
    [menu addItem:[NSMenuItem separatorItem]];
}

/// New Tab goes below New Window. An app that has a Cmd+T of its own keeps it.
static void bk_menu_add_new_tab(void) {
    __block NSMenuItem *newWindow = nil;
    __block NSMenu *file = nil;
    __block BOOL taken = NO;
    bk_menu_each_item(g_pending_bar, ^(NSMenuItem *item, NSMenu *menu) {
        if (item.action != @selector(onMenuItem:)) return;
        if (item.tag == (NSInteger)BK_MENU_NEW_WINDOW) { newWindow = item; file = menu; }
        if (item.keyEquivalentModifierMask == NSEventModifierFlagCommand && [item.keyEquivalent isEqualToString:@"t"]) taken = YES;
    });
    if (!newWindow) return;
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"New Tab" action:@selector(newWindowForTab:) keyEquivalent:taken ? @"" : @"t"];
    [file insertItem:item atIndex:[file indexOfItem:newWindow] + 1];
}

uint32_t bk_menu_bar_add_standard_window_menu(void) {
    if (!g_pending_bar || g_pending_menu_count >= BK_MAX_MENUS) return UINT32_MAX;
    NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:@"Window" action:nil keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:@"Window"];
    top.submenu = sub;
    [g_pending_bar addItem:top];
    uint32_t winIdx = g_pending_menu_count++;
    g_pending_submenus[winIdx] = sub;
    g_pending_windows_menu = sub;

    NSMenuItem *minItem = [[NSMenuItem alloc] initWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    minItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:minItem];

    NSMenuItem *zoomItem = [[NSMenuItem alloc] initWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    [sub addItem:zoomItem];

    [sub addItem:[NSMenuItem separatorItem]];
    if (NSWindow.allowsAutomaticWindowTabbing) {
        bk_menu_add_tab_items(sub);
        bk_menu_add_new_tab();
    }

    NSMenuItem *frontItem = [[NSMenuItem alloc] initWithTitle:@"Bring All to Front" action:@selector(arrangeInFront:) keyEquivalent:@""];
    [sub addItem:frontItem];
    return winIdx;
}

uint32_t bk_menu_bar_add_standard_help_menu(const uint8_t *app_name, size_t app_name_len) {
    if (!g_pending_bar || g_pending_menu_count >= BK_MAX_MENUS) return UINT32_MAX;
    NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:@"Help" action:nil keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:@"Help"];
    top.submenu = sub;
    [g_pending_bar addItem:top];
    uint32_t helpIdx = g_pending_menu_count++;
    g_pending_submenus[helpIdx] = sub;
    g_pending_help_menu = sub;

    NSString *nameStr = (app_name && app_name_len > 0)
        ? [[NSString alloc] initWithBytes:app_name length:app_name_len encoding:NSUTF8StringEncoding]
        : bk_bundle_app_name();
    NSString *helpTitle = (nameStr && nameStr.length > 0)
        ? [NSString stringWithFormat:@"%@ Help", nameStr]
        : @"App Help";
    NSMenuItem *helpItem = [[NSMenuItem alloc] initWithTitle:helpTitle action:@selector(showHelp:) keyEquivalent:@"?"];
    helpItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sub addItem:helpItem];
    return helpIdx;
}

uint32_t bk_menu_bar_add_submenu(uint32_t parent_menu_idx, const uint8_t *title, size_t title_len) {
    if (parent_menu_idx >= g_pending_menu_count || !g_pending_submenus[parent_menu_idx] || g_pending_menu_count >= BK_MAX_MENUS) {
        return UINT32_MAX;
    }
    NSString *t = (title && title_len)
        ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding]
        : @"More";
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:t action:nil keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:t];
    sub.autoenablesItems = NO;
    item.submenu = sub;
    [g_pending_submenus[parent_menu_idx] addItem:item];
    uint32_t idx = g_pending_menu_count++;
    g_pending_submenus[idx] = sub;
    return idx;
}

void bk_menu_bar_add_item_ex(uint32_t menu_idx, uint32_t item_id,
                             const uint8_t *title, size_t title_len,
                             const uint8_t *key_equiv, size_t key_len,
                             uint32_t mods,
                             const uint8_t *symbol, size_t sym_len,
                             uint32_t flags) {
    if (!g_pending_flags) g_pending_flags = [NSMutableDictionary dictionary];
    g_pending_flags[@(item_id)] = @(flags & 3u);
    // UINT32_MAX for the menu: the item is in the bar already, and only its flags are new
    if (menu_idx >= g_pending_menu_count || !g_pending_submenus[menu_idx]) return;
    NSString *t = title ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding] : @"";
    NSString *k = bk_normalize_menu_key_equiv(key_equiv, key_len, mods);
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:t action:@selector(onMenuItem:) keyEquivalent:k];
    item.tag = (NSInteger)item_id;
    item.target = g_menu_target;
    item.enabled = ((flags & 1u) == 0u);
    item.representedObject = @(item.enabled); // for validateMenuItem:
    item.state = ((flags & 2u) != 0u) ? NSControlStateValueOn : NSControlStateValueOff;
    if (symbol && sym_len > 0) {
        NSString *sn = [[NSString alloc] initWithBytes:symbol length:sym_len encoding:NSUTF8StringEncoding];
        if (sn) item.image = [NSImage imageWithSystemSymbolName:sn accessibilityDescription:nil];
        [g_pending_symbols appendFormat:@"%u %@\n", item_id, sn ?: @""];
    }
    NSEventModifierFlags mask = 0;
    if (mods & BK_MOD_SHIFT) mask |= NSEventModifierFlagShift;
    if (mods & BK_MOD_CTRL)  mask |= NSEventModifierFlagControl;
    if (mods & BK_MOD_ALT)   mask |= NSEventModifierFlagOption;
    if (mods & BK_MOD_CMD)   mask |= NSEventModifierFlagCommand;
    item.keyEquivalentModifierMask = mask;
    // AppKit shows it in place of the item above while the keys that the two differ in are held. Without a key of its own it
    // has the one of the item above, plus Option.
    if ((flags & BK_MENU_FLAG_ALTERNATE) != 0u) {
        NSMenuItem *above = g_pending_submenus[menu_idx].itemArray.lastObject;
        if (above && !above.isSeparatorItem && (k.length == 0 || mask == above.keyEquivalentModifierMask)) {
            if (k.length == 0) item.keyEquivalent = above.keyEquivalent;
            item.keyEquivalentModifierMask = above.keyEquivalentModifierMask | NSEventModifierFlagOption;
        }
        item.alternate = YES;
    }
    [g_pending_submenus[menu_idx] addItem:item];
}

// AppKit stops at the first matching key, even when the Find item is greyed out.
// Work on the fresh bar only, so removing a shortcut restores the built-in key.
static void bk_menu_yield_find_keys(NSMenu *bar) {
    bk_menu_each_item(bar, ^(NSMenuItem *find, NSMenu *menu) {
        (void)menu;
        if (find.action != @selector(performTextFinderAction:) ||
            (find.tag != NSTextFinderActionShowFindInterface && find.tag != NSTextFinderActionNextMatch &&
             find.tag != NSTextFinderActionPreviousMatch)) return;
        bk_menu_each_item(bar, ^(NSMenuItem *item, NSMenu *parent) {
            (void)parent;
            if (item.action == @selector(onMenuItem:) && item.keyEquivalent.length &&
                item.keyEquivalentModifierMask == find.keyEquivalentModifierMask &&
                [item.keyEquivalent caseInsensitiveCompare:find.keyEquivalent] == NSOrderedSame) find.keyEquivalent = @"";
        });
    });
}

/// Puts the new menu bar up, unless it is the one that is up already: a new one closes the menu that the user has open.
/// Checks and greyed items are changed in the bar that is there.
void bk_menu_bar_finish(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && g_pending_flags) {
        NSMutableDictionary<NSNumber *, NSNumber *> *flags = g_pending_bar ? [NSMutableDictionary dictionary] : [slot->canvas.menuFlags mutableCopy];
        if (!flags) flags = [NSMutableDictionary dictionary];
        [flags addEntriesFromDictionary:g_pending_flags];
        slot->canvas.menuFlags = flags;
    }
    g_pending_flags = nil;
    if (!g_pending_bar) {
        if (slot && [g_menu_target slot] == slot) bk_menu_flags_apply(slot);
        return;
    }
    if (!g_menu_target) g_menu_target = [[BKMenuTarget alloc] init];
    g_menu_target.bkHandle = handle;
    g_menu_target.preferKeyWindow = YES;
    bk_menu_yield_find_keys(g_pending_bar);
    NSMutableString *structure = [NSMutableString stringWithString:g_pending_symbols ?: @""];
    bk_menu_structure(g_pending_bar, structure);
    if (!NSApp.mainMenu || ![structure isEqualToString:g_bar_structure ?: @""]) {
        g_bar_structure = structure;
        [NSApp setMainMenu:g_pending_bar];
        if (g_pending_services_menu) [NSApp setServicesMenu:g_pending_services_menu];
        if (g_pending_windows_menu) [NSApp setWindowsMenu:g_pending_windows_menu];
        if (g_pending_help_menu) [NSApp setHelpMenu:g_pending_help_menu];
    }
    if (slot && [g_menu_target slot] == slot) bk_menu_flags_apply(slot);
    g_pending_bar = nil;
    g_pending_services_menu = nil;
    g_pending_windows_menu = nil;
    g_pending_help_menu = nil;
    g_pending_menu_count = 0;
}

void bk_context_menu_show(uint64_t handle, float x_pt, float y_pt,
                          const BkContextMenuItem *items, size_t item_count,
                          const uint8_t *strings, size_t strings_len) {
    bk_context_menu_show_from(handle, x_pt, y_pt, 0.0f, 0.0f, items, item_count, strings, strings_len);
}

void bk_context_menu_show_from(uint64_t handle, float x_pt, float y_pt, float w_pt, float h_pt,
                               const BkContextMenuItem *items, size_t item_count,
                               const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || !items || item_count == 0) return;
    if (w_pt < 0.0f) { // no menu, see `BkAxNote`
        [slot->canvas noteAx:items count:item_count strings:strings len:strings_len];
        return;
    }
    @autoreleasepool {
        if (!g_ctxmenu_target) g_ctxmenu_target = [[BKMenuTarget alloc] init];
        g_ctxmenu_target.bkHandle = handle;
        g_ctxmenu_target.preferKeyWindow = NO;
        NSMenu *rootMenu = [[NSMenu alloc] initWithTitle:@"Context"];
        rootMenu.autoenablesItems = NO;
        rootMenu.allowsContextMenuPlugIns = YES; // Services, for what is selected
        NSMutableArray<NSMenu *> *stack = [NSMutableArray arrayWithObject:rootMenu];
        for (size_t i = 0; i < item_count; i++) {
            const BkContextMenuItem *it = &items[i];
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
            if (it->title_len > 0 && (size_t)it->title_off + it->title_len <= strings_len) {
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
                NSMenuItem *subItem = [[NSMenuItem alloc] initWithTitle:(t ? t : @"") action:nil keyEquivalent:@""];
                if (symName.length > 0) {
                    NSImage *img = [NSImage imageWithSystemSymbolName:symName accessibilityDescription:nil];
                    if (img) subItem.image = img;
                }
                NSMenu *subMenu = [[NSMenu alloc] initWithTitle:(t ? t : @"")];
                subMenu.autoenablesItems = NO;
                subItem.submenu = subMenu;
                [menu addItem:subItem];
                [stack addObject:subMenu];
                continue;
            }
            NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:(t ? t : @"") action:@selector(onMenuItem:) keyEquivalent:@""];
            mi.tag = (NSInteger)it->item_id;
            mi.target = g_ctxmenu_target;
            mi.enabled = (it->flags & 2u) == 0;
            mi.state = (it->flags & 4u) ? NSControlStateValueOn : NSControlStateValueOff;
            if (symName.length > 0) {
                NSImage *img = [NSImage imageWithSystemSymbolName:symName accessibilityDescription:nil];
                if (img) mi.image = img;
            }
            if (it->flags & 8u) {
                NSDictionary *attrs = @{ NSForegroundColorAttributeName: [NSColor systemRedColor] };
                mi.attributedTitle = [[NSAttributedString alloc] initWithString:(t ? t : @"") attributes:attrs];
            }
            [menu addItem:mi];
        }
        // Mouse requests return synchronously to AppKit. Keyboard, AX and ordinary
        // asynchronous app ticks still open the menu on the next run-loop turn.
        if (!h_pt && [slot->canvas captureContextMenu:rootMenu]) return;
        NSMenu *menu = rootMenu;
        NSPoint at = NSMakePoint(x_pt, y_pt);
        if (h_pt > 0.0f) {
            // Under what was clicked, or over it when that is in the window's lower half.
            CGFloat gap = 6.0;
            BOOL low = y_pt + h_pt * 0.5 > slot->canvas.bounds.size.height * 0.5;
            at.y = low ? y_pt - gap - menu.size.height : y_pt + h_pt + gap;
            // On its middle, as far as the window has room
            at.x = fmax(0.0, fmin(round(x_pt + (w_pt - menu.size.width) * 0.5), slot->canvas.bounds.size.width - menu.size.width));
        }
        // The app asks for the menu while it handles a click. Opened right here, the app would wait for the menu and could
        // draw nothing until it closes. A block of the main queue would hold up that queue, and with it the app's data.
        // A block of the run loop holds up those queued behind it. macOS sends its own wake-ups for input that way, and with
        // one of them stuck the menu sleeps through the mouse until something else wakes it. A timer holds up nothing.
        NSTimer *open = [NSTimer timerWithTimeInterval:0.0 repeats:NO block:^(NSTimer *timer) {
            (void)timer;
            BkWindowSlot *s = bk_slot_get(handle);
            if (!s || !s->canvas) return;
            g_ctxmenu = menu;
            g_ctxmenu_window = handle;
            [menu popUpMenuPositioningItem:nil atLocation:at inView:s->canvas];
            g_ctxmenu = nil;
        }];
        [[NSRunLoop mainRunLoop] addTimer:open forMode:NSDefaultRunLoopMode];
    }
}

uint32_t bk_open_panel(uint64_t handle,
                       const uint8_t *title, size_t title_len,
                       uint32_t allow_dirs,
                       uint8_t *out_path, size_t cap) {
    (void)handle;
    if (!out_path || cap == 0) return 0;
    @autoreleasepool {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        if (title && title_len > 0) {
            panel.title = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
        }
        panel.canChooseFiles = (allow_dirs == 0);
        panel.canChooseDirectories = (allow_dirs != 0);
        panel.allowsMultipleSelection = NO;
        if ([panel runModal] == NSModalResponseOK && panel.URL) {
            const char *p = panel.URL.path.UTF8String;
            if (!p) return 0;
            size_t len = strlen(p);
            if (len > cap) len = cap;
            memcpy(out_path, p, len);
            return (uint32_t)len;
        }
    }
    return 0;
}

uint32_t bk_save_panel(uint64_t handle,
                       const uint8_t *title, size_t title_len,
                       const uint8_t *default_name, size_t default_len,
                       uint8_t *out_path, size_t cap) {
    (void)handle;
    if (!out_path || cap == 0) return 0;
    @autoreleasepool {
        NSSavePanel *panel = [NSSavePanel savePanel];
        if (title && title_len > 0) {
            panel.title = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
        }
        if (default_name && default_len > 0) {
            panel.nameFieldStringValue = [[NSString alloc] initWithBytes:default_name length:default_len encoding:NSUTF8StringEncoding];
        }
        if ([panel runModal] == NSModalResponseOK && panel.URL) {
            const char *p = panel.URL.path.UTF8String;
            if (!p) return 0;
            size_t len = strlen(p);
            if (len > cap) len = cap;
            memcpy(out_path, p, len);
            return (uint32_t)len;
        }
    }
    return 0;
}

/// Answers a file panel: every path whole through the queue, which `App` reads, and as an event for apps that poll events
/// themselves.
static void bk_answer_panel(BkWindowSlot *slot, uint32_t request_id, NSArray<NSString *> *paths) {
    bk_async_enqueue_panel_paths(slot->handle, request_id, paths.count > 0 ? 1u : 0u, paths);
    BkEvent ev = {0};
    ev.kind = BK_EV_PANEL_RESULT;
    ev.a = paths.count > 0 ? 1u : 0u;
    ev.b = request_id;
    ev.d = (uint32_t)slot->handle;
    NSData *utf8 = [[paths componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8.length > 0) ev.text_off = bk_slot_push_text(slot, (const uint8_t *)utf8.bytes, (uint32_t)utf8.length, &ev.text_len);
    bk_slot_push_event(slot, ev);
    if (slot->canvas) [slot->canvas requestDisplayLinkWake:YES];
}

static NSArray<UTType *> *bk_parse_uttypes_csv(const uint8_t *exts_csv, size_t exts_len) {
    if (!exts_csv || exts_len == 0) return nil;
    NSString *csv = [[NSString alloc] initWithBytes:exts_csv length:exts_len encoding:NSUTF8StringEncoding];
    if (!csv || csv.length == 0) return nil;
    NSMutableArray<UTType *> *out = [NSMutableArray array];
    for (NSString *raw in [csv componentsSeparatedByString:@","]) {
        NSString *ext = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([ext hasPrefix:@"."]) ext = [ext substringFromIndex:1];
        if (ext.length == 0) continue;
        UTType *t = [UTType typeWithFilenameExtension:ext];
        if (t) [out addObject:t];
    }
    return out.count > 0 ? out : nil;
}

uint32_t bk_open_panel_types_async(uint64_t handle,
                                   uint32_t request_id,
                                   const uint8_t *title, size_t title_len,
                                   const uint8_t *exts_csv, size_t exts_len,
                                   uint32_t allow_dirs,
                                   uint32_t allow_multi) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window || slot->is_headless) return 0u;
    @autoreleasepool {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        if (title && title_len > 0) {
            NSString *t = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
            panel.title = t;
            panel.message = t;
        }
        NSArray<UTType *> *types = bk_parse_uttypes_csv(exts_csv, exts_len);
        if (types.count > 0) {
            panel.allowedContentTypes = types;
        }
        panel.canChooseFiles = (allow_dirs == 0u || allow_multi != 0u);
        panel.canChooseDirectories = (allow_dirs != 0u);
        panel.allowsMultipleSelection = (allow_multi != 0u);
        [slot->canvas showPanel:^(NSWindow *parent) { [panel beginSheetModalForWindow:parent completionHandler:^(NSModalResponse resp) {
            BkWindowSlot *sl = bk_slot_get(handle);
            if (!sl) return;
            if (resp == NSModalResponseOK && panel.URLs.count > 0) {
                NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:panel.URLs.count];
                for (NSURL *u in panel.URLs) {
                    if (u.path.length > 0) [paths addObject:u.path];
                }
                bk_answer_panel(sl, request_id, paths);
            } else {
                bk_answer_panel(sl, request_id, @[]);
            }
        }]; }];
        return 1u;
    }
}

uint32_t bk_open_panel_async(uint64_t handle,
                             uint32_t request_id,
                             const uint8_t *title, size_t title_len,
                             uint32_t allow_dirs,
                             uint32_t allow_multi) {
    return bk_open_panel_types_async(handle, request_id, title, title_len, NULL, 0, allow_dirs, allow_multi);
}
