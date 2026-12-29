#!/usr/bin/env bash
# The Mac sidebar whose rows can be pinned, dragged and put in folders.
#   the host alone, on the views that apps get
#     (1) cards: two columns, name, count and symbol, selection, click, right click, VoiceOver, arrow keys
#     (2) a pinned section instead: its heading, and the moves in and out of it
#     (3) a row onto the cards: the dashed place, the cards that make way, the picture that becomes a card, .Pin
#     (4) a card into the list: the gap or "Drop here to unpin", the picture that becomes a row, .Unpin
#     (5) rows among rows: Before and After, and a drop that changes nothing says nothing
#     (6) folders: disclosure, a ring around the row that takes another, spring loading, .Into, and rows that don't
#     (7) rows that can't be dragged, a drag that is given up, and a sidebar without any of this
#     (8) the button at the bottom
#     (9) a card's name in two lines, and the grid that moves on cards and rows only while their places work and are seen
#     (10) a click on any part of a card or row, sent through the window, selects it
#   PinLab, a real app
#     a move reaches the app as a message, the app's answer is what the sidebar shows, and 5 seconds at rest draw nothing
# It never comes to the front, and it doesn't take the pointer: drags are driven through the calls AppKit makes.
#   ./scripts/test-mac-sidebar-interactive.sh [host|app] [--shots DIR]
set -euo pipefail
. "$(dirname "$0")/lib-test-harness.sh"
. "$(dirname "$0")/lib-pinlab.sh"
PART=all SHOTS=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        host|app|all) PART="$1"; shift ;;
        --shots) SHOTS="${2:?--shots needs a folder}"; mkdir -p "$SHOTS"; SHOTS="$(cd "$SHOTS" && pwd)"; shift 2 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done
test_harness_init bk_mac_sidebar
export BK_BACKGROUND=1

host_test() {
cat > "$TMP_DIR/host.m" <<'OBJC'
#define BK_HARNESS_FAIL_PREFIX "MAC_SIDEBAR_FAIL"
#include "mac_harness.h"
#include <dlfcn.h>
#include "bloodkit_appkit.m"

#define PASS(fmt, ...) printf("ok  " fmt "\n", ##__VA_ARGS__)

static uint32_t fnv(NSString *str) { uint32_t h = 2166136261u; for (const char *s = str.UTF8String ?: ""; *s; s++) h = (h ^ (uint8_t)*s) * 16777619u; return h; }

// ---------------------------------------------------------------- an app with places

@interface Place : NSObject
@property (copy) NSString *name, *symbol, *badge, *section, *folder;
@property BOOL pinned, holds, open, nests, locked;
@property uint32_t rgb;
@end
@implementation Place
@end
static Place *place(NSString *name, NSString *symbol, uint32_t rgb, NSString *badge) {
    Place *p = [Place new];
    p.name = name; p.symbol = symbol; p.rgb = rgb; p.badge = badge; p.section = @"My Lists";
    return p;
}

/// The test never has the keyboard, so it says itself that its window is in front.
static BOOL g_key = NO;
static BOOL isKey(id self, SEL cmd) { (void)self; (void)cmd; return g_key; }

static uint64_t g_win;
static BKMacHostedSidebarManager *g_side;
static BKMacSourceListOutlineView *g_list;
static NSMutableArray<Place *> *g_places;
static NSString *g_selected;
static BOOL g_cards, g_moves, g_footer, g_dark;

static BkMacSidebarItem *g_items;
static uint32_t g_count;
static NSMutableData *g_text;
static void text(NSString *s, uint32_t *off, uint32_t *len) {
    const char *u = s.UTF8String ?: "";
    *off = (uint32_t)g_text.length;
    *len = (uint32_t)strlen(u);
    [g_text appendBytes:u length:*len];
}
static void addPlace(Place *p, uint32_t parent) {
    BkMacSidebarItem *i = &g_items[g_count++];
    *i = (BkMacSidebarItem){.item_id = fnv(p.name), .parent_id = parent, .kind = BK_MSBL_ITEM_ROW, .flags = BK_MSBL_IFLAG_HAS_TINT | BK_MSBL_IFLAG_COUNTS};
    if (p.pinned) i->flags |= BK_MSBL_IFLAG_PINNED;
    if (g_moves && !p.locked) i->flags |= BK_MSBL_IFLAG_DRAGGABLE;
    if (g_moves && (p.nests || p.holds)) i->flags |= BK_MSBL_IFLAG_NESTS;
    if (p.holds) i->flags |= BK_MSBL_IFLAG_FOLDER | BK_MSBL_IFLAG_COLLAPSIBLE | (p.open ? BK_MSBL_IFLAG_EXPANDED : 0u);
    if (p.badge.length > 0) i->flags |= BK_MSBL_IFLAG_HAS_BADGE;
    i->tint_r = ((p.rgb >> 16) & 255) / 255.0f; i->tint_g = ((p.rgb >> 8) & 255) / 255.0f; i->tint_b = (p.rgb & 255) / 255.0f; i->tint_a = 1;
    text(p.name, &i->label_off, &i->label_len);
    text(p.symbol, &i->symbol_off, &i->symbol_len);
    text(p.badge, &i->badge_off, &i->badge_len);
    if ([p.name isEqualToString:@"Today"]) i->menu_count = 1;
    if (p.holds) for (Place *c in g_places) if ([c.folder isEqualToString:p.name]) addPlace(c, fnv(p.name));
}
static uint32_t addSection(NSString *name, uint32_t flags) {
    BkMacSidebarItem *i = &g_items[g_count++];
    *i = (BkMacSidebarItem){.item_id = fnv([@"section " stringByAppendingString:name]), .kind = BK_MSBL_ITEM_SECTION, .flags = BK_MSBL_IFLAG_EXPANDED | BK_MSBL_IFLAG_COLLAPSIBLE | flags};
    text(name, &i->label_off, &i->label_len);
    return i->item_id;
}
/// As `ui_sidebar_fill` lays them out.
static void showPlaces(void) {
    BkMacSidebarItem items[64];
    g_items = items; g_count = 0; g_text = [NSMutableData data];
    BkMacSidebarConfig cfg = {.flags = BK_MSBL_ENABLED | BK_MSBL_HAS_SELECTION | (g_dark ? 0 : BK_MSBL_LIGHT_MODE) | (g_cards ? BK_MSBL_CARDS : 0) | (g_moves ? BK_MSBL_MOVES : 0),
                              .selected_id = fnv(g_selected)};
    text(@"Pinned", &cfg.pin_title_off, &cfg.pin_title_len);
    text(@"Drop here to unpin", &cfg.unpin_off, &cfg.unpin_len);
    if (g_footer) {
        cfg.footer_id = fnv(@"new");
        text(@"New List", &cfg.footer_label_off, &cfg.footer_label_len);
        text(@"plus", &cfg.footer_symbol_off, &cfg.footer_symbol_len);
    }
    uint32_t pins = !g_cards && g_moves ? addSection(@"Pinned", BK_MSBL_IFLAG_PINNED) : 0;
    for (Place *p in g_places) if (p.pinned) addPlace(p, pins);
    NSMutableOrderedSet *sections = [NSMutableOrderedSet orderedSet];
    for (Place *p in g_places) [sections addObject:p.section];
    for (NSString *s in sections) {
        uint32_t in = addSection(s, 0);
        for (Place *p in g_places) if (!p.pinned && !p.folder && [p.section isEqualToString:s]) addPlace(p, in);
    }
    BkContextMenuItem menu = {0};
    menu.item_id = 77;
    text(@"Mark All Done", &menu.title_off, &menu.title_len);
    bk_mac_sidebar_sync(g_win, &cfg, items, g_count, &menu, 1, g_text.bytes, g_text.length);
}

static NSString *nameOf(uint32_t itemId) {
    for (Place *p in g_places) if (fnv(p.name) == itemId) return p.name;
    return itemId == 0 ? @"-" : @"?";
}
static Place *named(NSString *name) {
    for (Place *p in g_places) if ([p.name isEqualToString:name]) return p;
    return nil;
}
/// What the app hears, in words.
static NSString *poll(void) {
    BkMacSidebarPoll p;
    bk_mac_sidebar_poll(g_win, &p);
    NSMutableArray *out = [NSMutableArray array];
    if (p.flags & BK_MSBL_POLL_SELECTED) {
        g_selected = nameOf(p.selected_id);
        [out addObject:[@"select " stringByAppendingString:g_selected]];
        showPlaces();
    }
    if (p.flags & BK_MSBL_POLL_TOGGLED) [out addObject:[NSString stringWithFormat:@"%@ %@", p.toggled_expanded ? @"open" : @"close", nameOf(p.toggled_id)]];
    if (p.flags & BK_MSBL_POLL_MENU) [out addObject:[NSString stringWithFormat:@"menu %u of %@", p.menu_item_id, nameOf(p.menu_row_id)]];
    if (p.flags & BK_MSBL_POLL_FOOTER) [out addObject:@"footer"];
    if (p.flags & BK_MSBL_POLL_MOVED) {
        NSString *kinds[] = {@"none", @"before", @"after", @"into", @"pin", @"unpin"};
        BOOL place = p.move_kind == BK_MSBL_MOVE_PIN || p.move_kind == BK_MSBL_MOVE_UNPIN;
        [out addObject:[NSString stringWithFormat:@"%@ %@ %@", nameOf(p.moved_id), kinds[p.move_kind], place ? @(p.move_index).stringValue : nameOf(p.move_target_id)]];
    }
    return [out componentsJoinedByString:@", "];
}

static NSArray<NSString *> *cardNames(void) {
    BKMacSidebarPinnedGridView *grid = [g_side valueForKey:@"_grid"];
    return [grid valueForKeyPath:@"cards.node.label"];
}
/// The rows from top to bottom, with "[]" for the gap and "#" for the cards.
static NSString *rows(void) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSInteger r = 0; r < g_list.numberOfRows; r++) {
        BKMacSidebarNode *n = [g_list itemAtRow:r];
        NSString *in = [@"" stringByPaddingToLength:(NSUInteger)[g_list levelForRow:r] withString:@">" startingAtIndex:0];
        [out addObject:n.kind == BK_MSBL_ITEM_CARDS ? @"#" : n.kind == BK_MSBL_ITEM_SLOT ? [in stringByAppendingString:n.label.length ? @"[unpin]" : @"[]"] : [in stringByAppendingString:n.label]];
    }
    return [out componentsJoinedByString:@" "];
}
#define ROWS(want) CHECK([rows() isEqualToString:(want)], "the list shows '%@', not '%@'", rows(), (want))
#define HEARS(want) do { NSString *_h = poll(); CHECK([_h isEqualToString:(want)], "the app hears '%@', not '%@'", _h, (want)); } while (0)
#define CARDS(...) do { NSArray *_w = @[__VA_ARGS__]; CHECK([cardNames() isEqualToArray:_w], "the cards are %@", [cardNames() componentsJoinedByString:@", "]); } while (0)

// ---------------------------------------------------------------- drags

/// Stands for AppKit's session. It keeps the picture under the pointer as the sidebar sets it.
@interface Session : NSObject
@property NSPoint draggingLocation;
@property BOOL animatesToStartingPositionsOnCancelOrFail;
@property NSDraggingFormation draggingFormation;
@property (strong) NSDraggingItem *item;
@end
@implementation Session
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)o forView:(NSView *)v classes:(NSArray *)c searchOptions:(NSDictionary *)s
                               usingBlock:(void (^)(NSDraggingItem *, NSInteger, BOOL *))block {
    (void)o; (void)v; (void)c; (void)s;
    BOOL stop = NO;
    block(self.item, 0, &stop);
}
@end

@interface Drag : Session
@property (strong) NSPasteboard *draggingPasteboard;
@property int resets;
@property BOOL animatesToDestination;
@end
@implementation Drag
- (void)resetSpringLoading { self.resets++; }
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationMove; }
@end

static Session *g_session;
static Drag *g_drag;
static uint32_t g_seq;

/// AppKit's own drag would take the pointer.
static NSDraggingSession *noSession(id self, SEL cmd, NSArray<NSDraggingItem *> *items, NSEvent *event, id source) {
    (void)self; (void)cmd; (void)event; (void)source;
    g_session.item = items.firstObject;
    return (NSDraggingSession *)g_session;
}

static BKMacSidebarPinnedGridView *grid(void) { return [g_side valueForKey:@"_grid"]; }
static BKMacSidebarCardView *card(NSString *name) { return [grid() cardOf:fnv(name)]; }
static NSInteger rowOf(NSString *name) {
    for (NSInteger r = 0; r < g_list.numberOfRows; r++) if ([[(BKMacSidebarNode *)[g_list itemAtRow:r] label] isEqualToString:name]) return r;
    return -1;
}
static NSPoint inRow(NSInteger row, CGFloat down) {
    NSRect r = [g_list rectOfRow:row];
    return [g_list convertPoint:NSMakePoint(NSMidX(r), NSMinY(r) + r.size.height * down) toView:nil];
}
static NSPoint onRow(NSString *name, CGFloat down) {
    CHECK(rowOf(name) >= 0, "no row %@", name);
    return inRow(rowOf(name), down);
}
static NSPoint onPlace(NSUInteger place) {
    NSRect f = [grid() frameOfPlace:place];
    return [grid() convertPoint:NSMakePoint(NSMidX(f), NSMidY(f)) toView:nil];
}
static NSEvent *mouse(NSEventType type, NSPoint p) {
    return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:CACurrentMediaTime() windowNumber:g_list.window.windowNumber
                               context:nil eventNumber:0 clickCount:1 pressure:1];
}
static void over(NSPoint p) {
    g_drag.draggingLocation = p;
    g_session.draggingLocation = [g_list.window convertPointToScreen:p];
    if (g_seq++ == 0) [g_list draggingEntered:(id)g_drag]; else [g_list draggingUpdated:(id)g_drag];
}
static void begin(NSPoint p) {
    g_session = [Session new];
    g_drag = [Drag new];
    g_drag.draggingPasteboard = [NSPasteboard pasteboardWithUniqueName];
    g_session.draggingLocation = [g_list.window convertPointToScreen:p];
    g_seq = 0;
}
static BOOL dragRow(NSString *name) {
    pumpRunLoop(0.03); // the rows are laid out
    BKMacSidebarNode *node = [g_list itemAtRow:rowOf(name)];
    NSPoint p = onRow(name, 0.5);
    id<NSPasteboardWriting> writer = [g_side outlineView:g_list pasteboardWriterForItem:node];
    if (!writer) return NO;
    begin(p);
    [g_drag.draggingPasteboard writeObjects:@[writer]];
    g_session.item = [[NSDraggingItem alloc] initWithPasteboardWriter:writer];
    [g_side outlineView:g_list draggingSession:(NSDraggingSession *)g_session willBeginAtPoint:g_session.draggingLocation forItems:@[node]];
    g_drag.item = g_session.item;
    return YES;
}
static BOOL dragCard(NSString *name) {
    pumpRunLoop(0.03);
    BKMacSidebarCardView *c = card(name);
    NSPoint p = [c convertPoint:NSMakePoint(NSMidX(c.bounds), NSMidY(c.bounds)) toView:nil];
    begin(p);
    [c mouseDown:mouse(NSEventTypeLeftMouseDown, p)];
    [c mouseDragged:mouse(NSEventTypeLeftMouseDragged, NSMakePoint(p.x + 2, p.y))]; // a hand that shakes
    CHECK(!g_session.item, "2 pt are a drag");
    [c mouseDragged:mouse(NSEventTypeLeftMouseDragged, NSMakePoint(p.x + 6, p.y))];
    if (!g_session.item) return NO;
    [g_drag.draggingPasteboard writeObjects:@[g_session.item.item]];
    g_drag.item = g_session.item;
    return YES;
}
static void end(BOOL ofCard) {
    if (ofCard) [g_side draggingSession:(NSDraggingSession *)g_session endedAtPoint:NSZeroPoint operation:NSDragOperationMove];
    else [g_side outlineView:g_list draggingSession:(NSDraggingSession *)g_session endedAtPoint:NSZeroPoint operation:NSDragOperationMove];
    [g_drag.draggingPasteboard releaseGlobally];
    g_drag = nil;
    g_session = nil;
}
static BOOL drop(BOOL ofCard) {
    id info = g_drag;
    BOOL ok = [g_list prepareForDragOperation:info] && [g_list performDragOperation:info];
    [g_list concludeDragOperation:info];
    end(ofCard);
    return ok;
}
/// The picture under the pointer: its size, and its parts by name.
static NSSize pictureSize(void) { return g_session.item.draggingFrame.size; }
static NSArray<NSString *> *pictureParts(void) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDraggingImageComponent *c in g_session.item.imageComponentsProvider()) {
        CHECK([c.contents isKindOfClass:NSImage.class] && c.frame.size.width >= 1, "part %@ is empty", c.key);
        [out addObject:c.key];
    }
    return [out sortedArrayUsingSelector:@selector(compare:)];
}

// ---------------------------------------------------------------- pictures

static void shot(NSString *name) {
    const char *dir = getenv("BK_SHOTS");
    if (!dir || !*dir) return;
    NSWindow *win = g_list.window;
    win.alphaValue = 1;
    NSMutableArray<NSView *> *held = [NSMutableArray array];
    if (g_session.item) { // what AppKit would show under the pointer
        NSRect f = [win convertRectFromScreen:g_session.item.draggingFrame];
        for (NSDraggingImageComponent *c in g_session.item.imageComponentsProvider()) {
            NSImageView *v = [[NSImageView alloc] initWithFrame:NSOffsetRect(c.frame, f.origin.x + 10, f.origin.y - 8)];
            v.image = c.contents;
            v.wantsLayer = YES;
            v.layer.zPosition = 9000;
            [win.contentView.superview addSubview:v];
            [held addObject:v];
        }
    }
    pumpRunLoop(0.45);
    typedef CGImageRef (*TakePicture)(CGRect, uint32_t, uint32_t, uint32_t);
    TakePicture take = (TakePicture)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    CGImageRef img = take ? take(CGRectNull, 1u << 3, (uint32_t)win.windowNumber, 1u) : NULL;
    if (img) {
        CGFloat scale = win.backingScaleFactor;
        CGImageRef part = CGImageCreateWithImageInRect(img, CGRectMake(0, 0, 330 * scale, CGImageGetHeight(img)));
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:part];
        [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[NSString stringWithFormat:@"%s/%@%@.png", dir, name, g_dark ? @"-dark" : @""] atomically:YES];
        CGImageRelease(part);
        CGImageRelease(img);
    }
    for (NSView *v in held) [v removeFromSuperview];
    win.alphaValue = 0;
}

// ---------------------------------------------------------------- the tests

static NSColor *bk_sidebar_accent(NSView *v) {
    __block NSColor *c;
    [v.effectiveAppearance performAsCurrentDrawingAppearance:^{ c = [NSColor colorWithCGColor:NSColor.controlAccentColor.CGColor]; }];
    return c;
}

static void setPlaces(BOOL cards) {
    g_cards = cards; g_moves = YES; g_footer = YES; g_selected = @"Today";
    g_places = [@[place(@"Today", @"calendar", 0x2F7CF6, @"4"), place(@"Scheduled", @"calendar.badge.clock", 0xF0544F, @"12"),
                  place(@"All", @"tray.fill", 0x5B6472, @"38"), place(@"Flagged", @"flag.fill", 0xF59E0B, @"2"),
                  place(@"Groceries", @"cart.fill", 0x34A853, @"7"), place(@"Work", @"folder.fill", 0x8B5CF6, @""),
                  place(@"Standup", @"person.2.fill", 0x8B5CF6, @"3"), place(@"Reviews", @"text.magnifyingglass", 0x8B5CF6, @""),
                  place(@"Travel", @"airplane", 0x06A5C9, @"5"), place(@"Reading", @"book.fill", 0xD9730D, @"")] mutableCopy];
    for (NSString *n in @[@"Today", @"Scheduled", @"All", @"Flagged"]) named(n).pinned = YES;
    named(@"Work").holds = named(@"Work").open = YES;
    named(@"Standup").folder = named(@"Reviews").folder = @"Work";
    named(@"Travel").nests = YES;
    showPlaces();
    pumpRunLoop(0.1);
    (void)poll();
}

static void testCards(void) {
    setPlaces(YES);
    CARDS(@"Today", @"Scheduled", @"All", @"Flagged");
    ROWS(@"# My Lists >Groceries >Work >>Standup >>Reviews >Travel >Reading");
    NSRect a = card(@"Today").frame, b = card(@"Scheduled").frame, c = card(@"All").frame;
    CHECK(a.origin.y == b.origin.y && NSMinX(b) >= NSMaxX(a) + 7 && a.size.width == b.size.width && NSMaxX(b) <= grid().bounds.size.width + 0.5, "the first row: %@ and %@", NSStringFromRect(a), NSStringFromRect(b));
    CHECK(c.origin.x == a.origin.x && NSMinY(c) >= NSMaxY(a) + 7, "the second row: %@", NSStringFromRect(c));
    CHECK(fabs([g_list rectOfRow:0].size.height - [grid() heightNow]) < 1, "the row is %.1f high, the cards %.1f", [g_list rectOfRow:0].size.height, [grid() heightNow]);
    BKMacSidebarCardView *today = card(@"Today");
    [today layoutSubtreeIfNeeded];
    CHECK(today.icon.image && [today.count.stringValue isEqualToString:@"4"] && [today.title.stringValue isEqualToString:@"Today"], "the parts of a card");
    CHECK(NSMidX(today.icon.frame) < NSMidX(today.bounds) && NSMidX(today.count.frame) > NSMidX(today.bounds) && NSMinY(today.title.frame) > NSMaxY(today.icon.frame), "the parts are not in their corners");
    CHECK(today.layer.cornerRadius >= 10 && today.layer.cornerRadius <= 12, "radius %.1f", today.layer.cornerRadius);
    CHECK(today.selected && !card(@"All").selected && g_list.selectedRow < 0, "the selected card, and row %ld", (long)g_list.selectedRow);
    // In front the selected card is filled with the accent and white on it, and in the back it is grey
    g_key = YES;
    [today refresh];
    [today updateLayer];
    CHECK(CGColorEqualToColor(today.layer.backgroundColor, bk_sidebar_accent(today).CGColor) && [today.title.textColor isEqual:NSColor.whiteColor] && [today.count.textColor isEqual:NSColor.whiteColor],
          "the selected card in front is %@", [NSColor colorWithCGColor:today.layer.backgroundColor]);
    shot(@"0-in-front");
    g_key = NO;
    [today refresh];
    [today updateLayer];
    CHECK(!CGColorEqualToColor(today.layer.backgroundColor, bk_sidebar_accent(today).CGColor), "the selected card in the back is still blue");
    // A click, as AppKit sends it
    NSPoint at = onPlace(2);
    CHECK([g_list.window.contentView.superview hitTest:[g_list.window.contentView.superview convertPoint:at fromView:nil]] == card(@"All"), "a click on a card goes elsewhere");
    [card(@"All") mouseDown:mouse(NSEventTypeLeftMouseDown, at)];
    [card(@"All") mouseUp:mouse(NSEventTypeLeftMouseUp, at)];
    CHECK(card(@"All").selected && !today.selected, "a click selects no card");
    HEARS(@"select All");
    // Let go beside it: no click
    [today mouseDown:mouse(NSEventTypeLeftMouseDown, onPlace(0))];
    [today mouseUp:mouse(NSEventTypeLeftMouseUp, onPlace(3))];
    HEARS(@"");
    // From a card to a row, and back
    [g_list selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)rowOf(@"Travel")] byExtendingSelection:NO];
    HEARS(@"select Travel");
    CHECK(!card(@"All").selected, "two are selected");
    g_selected = @"Today"; showPlaces();
    CHECK(card(@"Today").selected && g_list.selectedRow < 0, "the app's selection");
    // Arrow keys: two in a row, then the list, then back
    NSString *down = [NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey], *up = [NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey], *right = [NSString stringWithFormat:@"%C", (unichar)NSRightArrowFunctionKey];
    [g_list keyDown:bkMakeKeyEvent(g_list.window, 124, right)]; HEARS(@"select Scheduled");
    [g_list keyDown:bkMakeKeyEvent(g_list.window, 125, down)]; HEARS(@"select Flagged");
    [g_list keyDown:bkMakeKeyEvent(g_list.window, 125, down)]; HEARS(@"select Groceries");
    [g_list keyDown:bkMakeKeyEvent(g_list.window, 126, up)]; HEARS(@"select All");
    // Right click, and VoiceOver
    g_selected = @"Today"; showPlaces();
    NSMenu *menu = [today menuForEvent:mouse(NSEventTypeRightMouseDown, onPlace(0))];
    CHECK(menu.numberOfItems == 1 && [menu.itemArray[0].title isEqualToString:@"Mark All Done"], "the card's menu is %@", menu);
    [NSApp sendAction:menu.itemArray[0].action to:menu.itemArray[0].target from:menu.itemArray[0]];
    HEARS(@"menu 77 of Today");
    CHECK([today.accessibilityRole isEqualToString:NSAccessibilityButtonRole] && [today.accessibilityLabel isEqualToString:@"Today"] && [today.accessibilityValue isEqual:@"4"] && today.accessibilitySelected, "VoiceOver reads %@ %@ %@, selected %d %d", today.accessibilityRole, today.accessibilityLabel, today.accessibilityValue, today.accessibilitySelected, today.selected);
    CHECK([card(@"Flagged") accessibilityPerformPress], "VoiceOver can't press a card");
    HEARS(@"select Flagged");
    g_selected = @"Today"; showPlaces();
    PASS("cards: 2 columns of %.0f x %.0f pt, symbol and count above the name; click, right click, arrow keys and VoiceOver", a.size.width, a.size.height);
}

static void testPin(void) {
    setPlaces(YES);
    shot(@"1-cards");
    NSRect third = card(@"All").frame;
    CHECK(dragRow(@"Travel"), "a row can't be dragged");
    ROWS(@"# My Lists >Groceries >Work >>Standup >>Reviews >[] >Reading");
    NSSize wide = pictureSize();
    NSArray *parts = pictureParts();
    CHECK(wide.width > 180 && wide.height < 40 && parts.count == 4, "a row's picture is %@ with %@", NSStringFromSize(wide), [parts componentsJoinedByString:@" "]);
    over(onPlace(2));
    pumpRunLoop(0.35);
    BKMacSidebarSlotView *slot = grid().slot;
    CHECK(!slot.hidden && NSEqualRects(slot.frame, [grid() frameOfPlace:2]) && slot.look == BKSidebarSlotGap, "the dashed place is at %@", NSStringFromRect(slot.frame));
    CHECK([slot.dashes.lineDashPattern isEqualToArray:(@[@4, @3])] && slot.dashes.path && slot.dashes.strokeColor, "the place is not dashed");
    CHECK(NSEqualRects(card(@"All").frame, [grid() frameOfPlace:3]) && !NSEqualRects(card(@"All").frame, third), "All didn't make way");
    CHECK(NSEqualRects(card(@"Flagged").frame, [grid() frameOfPlace:4]) && fabs([g_list rectOfRow:0].size.height - [grid() heightNow]) < 1, "no third row of cards");
    NSSize small = pictureSize();
    CHECK(NSEqualSizes(small, card(@"Today").frame.size) && [pictureParts() isEqualToArray:parts], "over the cards the picture is %@", NSStringFromSize(small));
    ROWS(@"# My Lists >Groceries >Work >>Standup >>Reviews >Reading");
    HEARS(@"");
    shot(@"2-row-over-cards");
    // The app is told nothing new meanwhile: its rows are older than the drag
    named(@"Groceries").badge = @"8"; showPlaces();
    CHECK(!slot.hidden, "the app's sync ended the drag");
    CHECK(drop(NO), "the drop was refused");
    CARDS(@"Today", @"Scheduled", @"Travel", @"All", @"Flagged");
    ROWS(@"# My Lists >Groceries >Work >>Standup >>Reviews >Reading");
    showPlaces(); // before the app has heard of it
    CARDS(@"Today", @"Scheduled", @"Travel", @"All", @"Flagged");
    HEARS(@"Travel pin 2");
    HEARS(@"");
    // The app says yes
    Place *t = named(@"Travel");
    t.pinned = YES; [g_places removeObject:t]; [g_places insertObject:t atIndex:2]; showPlaces();
    CARDS(@"Today", @"Scheduled", @"Travel", @"All", @"Flagged");
    // A card among the cards
    CHECK(dragCard(@"Today"), "a card can't be dragged");
    CHECK(card(@"Today").hidden && !grid().slot.hidden, "the card is still there");
    over(onPlace(1));
    CHECK(NSEqualSizes(pictureSize(), small), "the picture of a card is %@", NSStringFromSize(pictureSize()));
    CHECK(drop(YES), "the drop was refused");
    CARDS(@"Scheduled", @"Today", @"Travel", @"All", @"Flagged");
    HEARS(@"Today pin 1");
    // The app says no
    showPlaces();
    CARDS(@"Today", @"Scheduled", @"Travel", @"All", @"Flagged");
    PASS("a row onto the cards: %.0f x %.0f becomes %.0f x %.0f with the same 4 parts, All and Flagged make way, .Pin(2); a card among cards .Pin(1); the app has the last word", wide.width, wide.height, small.width, small.height);
}

static void testUnpin(void) {
    setPlaces(YES);
    CHECK(dragCard(@"Scheduled"), "a card can't be dragged");
    over(onPlace(1));
    shot(@"3-card-lifted");
    over(onRow(@"Travel", 0.2));
    pumpRunLoop(0.35);
    ROWS(@"# My Lists >Groceries >Work >>Standup >>Reviews >[unpin] >Travel >Reading");
    BKMacSidebarSlotRowView *gap = (BKMacSidebarSlotRowView *)[g_list rowViewAtRow:6 makeIfNecessary:NO];
    CHECK([gap.slot.caption isEqualToString:@"Drop here to unpin"] && gap.slot.dashes.path, "the gap says '%@'", gap.slot.caption);
    CHECK(pictureSize().width > 180 && pictureSize().height < 40 && [pictureParts() containsObject:@"bk.count"], "over the list the picture is %@", NSStringFromSize(pictureSize()));
    CHECK(NSEqualRects(card(@"All").frame, [grid() frameOfPlace:1]) && grid().slot.hidden, "the cards didn't close up");
    shot(@"4-card-over-list");
    CHECK(drop(YES), "the drop was refused");
    CARDS(@"Today", @"All", @"Flagged");
    HEARS(@"Scheduled unpin 4");
    // The list is empty: a place that says what it is for
    setPlaces(YES);
    for (Place *p in g_places) { p.pinned = YES; p.folder = nil; p.holds = NO; }
    showPlaces();
    ROWS(@"# My Lists");
    CHECK(dragCard(@"Today"), "a card can't be dragged");
    over(onPlace(0));
    pumpRunLoop(0.35);
    ROWS(@"# My Lists >[unpin]");
    gap = (BKMacSidebarSlotRowView *)[g_list rowViewAtRow:2 makeIfNecessary:NO];
    CHECK([gap.slot.caption isEqualToString:@"Drop here to unpin"] && gap.slot.look == BKSidebarSlotHint, "the empty list says '%@'", gap.slot.caption);
    shot(@"5-empty-list");
    over(inRow(2, 0.5));
    CHECK(drop(YES), "the drop was refused");
    ROWS(@"# My Lists >Today");
    HEARS(@"Today unpin 0");
    PASS("a card into the list: it becomes a row, the gap says 'Drop here to unpin', .Unpin(4); an empty list says so from the start, .Unpin(0)");
}

static void testReorder(void) {
    setPlaces(YES);
    CHECK(dragRow(@"Reading"), "a row can't be dragged");
    over(onRow(@"Groceries", 0.2));
    pumpRunLoop(0.35);
    ROWS(@"# My Lists >[] >Groceries >Work >>Standup >>Reviews >Travel");
    shot(@"6-reorder");
    CHECK(drop(NO), "the drop was refused");
    HEARS(@"Reading before Groceries");
    setPlaces(YES);
    CHECK(dragRow(@"Groceries"), "a row can't be dragged");
    over(onRow(@"Reading", 0.9));
    CHECK(drop(NO), "the drop was refused");
    ROWS(@"# My Lists >Work >>Standup >>Reviews >Travel >Reading >Groceries");
    HEARS(@"Groceries after Reading");
    // Below everything is the end, too
    setPlaces(YES);
    CHECK(dragRow(@"Groceries"), "a row can't be dragged");
    over(NSMakePoint(onRow(@"Reading", 0.5).x, onRow(@"Reading", 1.0).y - 40));
    CHECK(drop(NO), "the drop was refused");
    HEARS(@"Groceries after Reading");
    // Where it was
    setPlaces(YES);
    NSString *was = rows();
    CHECK(dragRow(@"Travel"), "a row can't be dragged");
    over(onRow(@"Reading", 0.8));
    over(onRow(@"Reading", 0.2));
    CHECK(drop(NO), "the drop was refused");
    ROWS(was);
    HEARS(@"");
    // Out of the sidebar, and let go there
    CHECK(dragRow(@"Travel"), "a row can't be dragged");
    over(onPlace(0));
    [g_list draggingExited:(id)g_drag];
    ROWS(@"# My Lists >Groceries >Work >>Standup >>Reviews >[] >Reading");
    CHECK(pictureSize().width > 180, "outside the picture stays a card");
    end(NO);
    ROWS(was);
    HEARS(@"");
    PASS("rows among rows: .Before, .After, below everything; back in its place and let go outside say nothing");
}

static void testFolders(void) {
    setPlaces(YES);
    BKMacSidebarNode *work = [g_list itemAtRow:rowOf(@"Work")];
    CHECK([g_list isItemExpanded:work] && [g_list levelForRow:rowOf(@"Standup")] == 2, "the folder's rows");
    [g_list collapseItem:work];
    ROWS(@"# My Lists >Groceries >Work >Travel >Reading");
    HEARS(@"close Work");
    named(@"Work").open = NO; showPlaces();
    ROWS(@"# My Lists >Groceries >Work >Travel >Reading");
    named(@"Work").open = YES; showPlaces(); // the app opens it
    pumpRunLoop(0.4);
    ROWS(@"# My Lists >Groceries >Work >>Standup >>Reviews >Travel >Reading");
    named(@"Work").open = NO; showPlaces();
    pumpRunLoop(0.4);
    // A closed folder: held over it, it opens
    CHECK(dragRow(@"Reading"), "a row can't be dragged");
    over(onRow(@"Work", 0.5));
    CHECK([g_list springLoadingEntered:(id)g_drag] == NSSpringLoadingEnabled, "the folder doesn't spring");
    [g_list springLoadingActivated:YES draggingInfo:(id)g_drag];
    pumpRunLoop(0.4);
    ROWS(@"# My Lists >Groceries >Work >>Standup >>Reviews >Travel >[]");
    CHECK([g_list springLoadingUpdated:(id)g_drag] == NSSpringLoadingDisabled, "an open folder springs");
    over(onRow(@"Work", 0.5));
    BKMacSidebarSlotView *ring = [g_side valueForKey:@"_ring"];
    CHECK(ring.look == BKSidebarSlotRing && ring.superview == [g_list rowViewAtRow:rowOf(@"Work") makeIfNecessary:NO] && [ring.dashes.lineDashPattern isEqualToArray:(@[@4, @3])], "no dashed ring around the folder");
    shot(@"7-into-folder");
    CHECK(drop(NO), "the drop was refused");
    ROWS(@"# My Lists >Groceries >Work >>Standup >>Reviews >>Reading >Travel");
    NSString *heard = poll();
    CHECK([heard hasSuffix:@"Reading into Work"], "the app hears '%@'", heard);
    CHECK(![g_side valueForKey:@"_ring"], "the ring is still there");
    // Upper and lower quarter of a row that takes others: beside it
    setPlaces(YES);
    CHECK(dragRow(@"Reading"), "a row can't be dragged");
    over(onRow(@"Travel", 0.1));
    CHECK(![g_side valueForKey:@"_ring"], "a ring at the edge");
    CHECK(drop(NO), "the drop was refused");
    HEARS(@"Reading before Travel");
    // On a place that is no folder yet: the app makes one
    setPlaces(YES);
    NSString *was = rows();
    CHECK(dragRow(@"Reading"), "a row can't be dragged");
    over(onRow(@"Travel", 0.5));
    CHECK([g_side valueForKey:@"_ring"], "no ring on Travel");
    CHECK(drop(NO), "the drop was refused");
    ROWS(was);
    HEARS(@"Reading into Travel");
    // One that takes none, at the same height
    CHECK(dragRow(@"Reading"), "a row can't be dragged");
    over(onRow(@"Groceries", 0.4));
    CHECK(![g_side valueForKey:@"_ring"], "a ring around a row that takes none");
    CHECK(drop(NO), "the drop was refused");
    HEARS(@"Reading before Groceries");
    // Between the folder's rows, and out of it
    setPlaces(YES);
    CHECK(dragRow(@"Reading"), "a row can't be dragged");
    over(onRow(@"Reviews", 0.2));
    ROWS(@"# My Lists >Groceries >Work >>Standup >>[] >>Reviews >Travel");
    CHECK(drop(NO), "the drop was refused");
    HEARS(@"Reading before Reviews");
    setPlaces(YES);
    CHECK(dragRow(@"Standup"), "a row can't be dragged");
    over(onRow(@"Groceries", 0.9));
    CHECK(drop(NO), "the drop was refused");
    HEARS(@"Standup before Work");
    // A folder goes with what is in it, and never into itself
    setPlaces(YES);
    CHECK(dragRow(@"Work"), "a folder can't be dragged");
    ROWS(@"# My Lists >Groceries >[] >Travel >Reading");
    over(onRow(@"Reading", 0.8));
    CHECK(drop(NO), "the drop was refused");
    ROWS(@"# My Lists >Groceries >Travel >Reading >Work >>Standup >>Reviews");
    HEARS(@"Work after Reading");
    // A card onto a folder
    setPlaces(YES);
    CHECK(dragCard(@"Flagged"), "a card can't be dragged");
    over(onRow(@"Work", 0.5));
    CHECK(drop(YES), "the drop was refused");
    HEARS(@"Flagged into Work");
    PASS("folders: open and close, spring open under a drag, a dashed ring on the middle half, .Into a folder and a plain place, beside a row that takes none, and a folder with its rows");
}

static void testSection(void) {
    setPlaces(NO);
    ROWS(@"Pinned >Today >Scheduled >All >Flagged My Lists >Groceries >Work >>Standup >>Reviews >Travel >Reading");
    CHECK(g_list.selectedRow == 1 && ![g_side respondsToSelector:@selector(outlineView:heightOfRowByItem:)], "row %ld is selected", (long)g_list.selectedRow);
    shot(@"8-section");
    CHECK(dragRow(@"Travel"), "a row can't be dragged");
    over(onRow(@"All", 0.2));
    ROWS(@"Pinned >Today >Scheduled >[] >All >Flagged My Lists >Groceries >Work >>Standup >>Reviews >Reading");
    CHECK(pictureSize().width > 180, "a card without cards");
    CHECK(drop(NO), "the drop was refused");
    HEARS(@"Travel pin 2");
    setPlaces(NO);
    CHECK(dragRow(@"Today"), "a row can't be dragged");
    over(onRow(@"Flagged", 0.9));
    CHECK(drop(NO), "the drop was refused");
    HEARS(@"Today pin 3");
    setPlaces(NO);
    CHECK(dragRow(@"Flagged"), "a row can't be dragged");
    over(onRow(@"Work", 0.1));
    CHECK(drop(NO), "the drop was refused");
    HEARS(@"Flagged unpin 1");
    setPlaces(NO);
    BKMacSidebarNode *head = [g_list itemAtRow:0];
    [g_list collapseItem:head];
    ROWS(@"Pinned My Lists >Groceries >Work >>Standup >>Reviews >Travel >Reading");
    PASS("a pinned section: under its own heading that closes, .Pin(2), .Pin(3) among the pinned, .Unpin(1)");
}

static void testLimits(void) {
    setPlaces(YES);
    named(@"Travel").locked = named(@"Today").locked = YES;
    showPlaces();
    NSString *was = rows();
    CHECK(!dragRow(@"Travel") && !dragCard(@"Today") && ![g_side valueForKey:@"_dragged"], "a locked place was dragged");
    [card(@"Today") mouseUp:mouse(NSEventTypeLeftMouseUp, onPlace(0))];
    (void)poll();
    ROWS(was);
    CHECK(![g_side outlineView:g_list pasteboardWriterForItem:[g_list itemAtRow:1]], "a heading was dragged");
    // The first card
    setPlaces(YES);
    for (Place *p in g_places) p.pinned = NO;
    showPlaces();
    ROWS(@"My Lists >Today >Scheduled >All >Flagged >Groceries >Work >>Standup >>Reviews >Travel >Reading");
    CHECK(dragRow(@"All"), "a row can't be dragged");
    pumpRunLoop(0.35);
    CHECK([[rows() substringToIndex:1] isEqualToString:@"#"] && !grid().slot.hidden && [g_list rectOfRow:0].size.height > 60, "no place for a first card: %@", rows());
    shot(@"9-first-card");
    over(onPlace(0));
    CHECK(drop(NO), "the drop was refused");
    CARDS(@"All");
    HEARS(@"All pin 0");
    // The app goes away under a drag
    setPlaces(YES);
    CHECK(dragRow(@"Reading"), "a row can't be dragged");
    BkMacSidebarConfig off = {0};
    bk_mac_sidebar_sync(g_win, &off, NULL, 0, NULL, 0, NULL, 0);
    CHECK(![g_side valueForKey:@"_dragged"], "the drag outlived its sidebar");
    end(NO);
    // Without cards, moves and footer the outline view is told of none of it
    setPlaces(YES);
    g_cards = g_moves = g_footer = NO;
    for (Place *p in g_places) p.pinned = NO;
    showPlaces();
    pumpRunLoop(0.1);
    CHECK(![g_side respondsToSelector:@selector(outlineView:pasteboardWriterForItem:)] && ![g_side respondsToSelector:@selector(outlineView:heightOfRowByItem:)], "a plain sidebar can be dragged");
    CHECK([g_list.registeredDraggedTypes isEqualToArray:@[NSPasteboardTypeFileURL]] && rowOf(@"Today") == 1, "a plain sidebar takes %@", g_list.registeredDraggedTypes);
    PASS("limits: locked places and headings stay, a place for the first card, a sidebar that goes away under a drag, and a plain one as before");
}

static void testFooter(void) {
    setPlaces(YES);
    BKMacSidebarFooterView *foot = [g_side valueForKey:@"_footer"];
    [foot.superview layoutSubtreeIfNeeded];
    NSRect f = [foot convertRect:foot.bounds toView:nil], l = [g_list.enclosingScrollView convertRect:g_list.enclosingScrollView.bounds toView:nil];
    CHECK(foot.window && [foot.button.title isEqualToString:@"New List"] && foot.button.image && NSMinY(f) < 1 && NSMinY(l) >= NSMaxY(f) - 1, "the button is at %@, the list at %@", NSStringFromRect(f), NSStringFromRect(l));
    [foot.button performClick:nil];
    HEARS(@"footer");
    HEARS(@"");
    g_footer = NO; showPlaces();
    CHECK(![g_side valueForKey:@"_footer"] && !foot.superview, "the button stays");
    PASS("the button at the bottom: under the list, one click is one message");
}

/// Every grid in the list, and how many of them move.
static NSUInteger grids(NSView *v, NSUInteger *moving) {
    if ([v isKindOfClass:BKPulseGridView.class]) { *moving += ((BKPulseGridView *)v).bkRunning; return 1; }
    NSUInteger n = 0;
    for (NSView *c in v.subviews) n += grids(c, moving);
    return n;
}
static NSUInteger movingGrids(void) { NSUInteger m = 0; (void)grids(g_list, &m); return m; }

static void testNames(void) {
    setPlaces(YES);
    NSString *two = @"Quarterly planning", *many = @"Everything that has to be ready before the launch in September";
    Place *b = place(two, @"doc.text", 0x34A853, @"12"), *c = place(many, @"flag.fill", 0xF59E0B, @"2");
    b.pinned = c.pinned = YES;
    g_places[1] = b; g_places[2] = c;
    showPlaces();
    pumpRunLoop(0.1);
    CGFloat line = 0;
    for (NSString *name in @[@"Today", two, many]) {
        BKMacSidebarCardView *v = card(name);
        [v layoutSubtreeIfNeeded];
        NSRect t = v.title.frame;
        if (line == 0) line = t.size.height;
        CHECK([name isEqualToString:@"Today"] || (t.size.height > line * 1.7 && t.size.height < line * 2.3), "'%@' is %.1f high, a line %.1f", name, t.size.height, line);
        CHECK(NSMinY(t) >= NSMaxY(v.icon.frame) - 1 && NSMaxY(t) <= NSMaxY(v.bounds) - 4 && NSMinX(t) >= 8 && NSMaxX(t) <= NSMaxX(v.bounds) - 7, "'%@' lies at %@ in %@", name, NSStringFromRect(t), NSStringFromRect(v.bounds));
        CHECK(NSEqualSizes(v.frame.size, card(@"Today").frame.size), "'%@' has a size of its own", name);
    }
    CHECK(!card(@"Today").toolTip && !card(two).toolTip && [card(many).toolTip isEqualToString:many], "a tooltip is for a name that is cut: '%@' '%@'", card(two).toolTip, card(many).toolTip);
    CHECK(dragCard(two), "a card can't be dragged");
    over(onPlace(1));
    for (NSDraggingImageComponent *p in g_session.item.imageComponentsProvider())
        if ([p.key isEqualToString:NSDraggingImageComponentLabelKey]) CHECK(p.frame.size.height > line * 1.7 && NSMinY(p.frame) >= 4, "the name under the pointer is at %@", NSStringFromRect(p.frame));
    CHECK(drop(YES), "the drop was refused");
    shot(@"10-two-lines");
    PASS("a card's name: one line of %.0f pt, or two, then cut with a tooltip; all cards stay %.0f pt high, and the picture under the pointer has two lines too", line, card(two).frame.size.height);
}

static void testWorking(void) {
    setPlaces(YES);
    CHECK(movingGrids() == 0 && !card(@"All").pulse, "a grid without work");
    named(@"All").symbol = named(@"Travel").symbol = @"bk.working"; showPlaces();
    pumpRunLoop(0.1);
    BKMacSidebarCardView *all = card(@"All");
    [all layoutSubtreeIfNeeded];
    CHECK(all.pulse.bkRunning && !all.pulse.hidden && all.icon.hidden && !card(@"Today").pulse && !card(@"Today").icon.hidden, "the card that works shows no grid that moves");
    CHECK(movingGrids() == 2, "%lu grids move, not the card's and the row's", (unsigned long)movingGrids());
    CHECK(all.pulse.frame.size.width == 16 && NSMidX(all.pulse.frame) < NSMidX(all.bounds) && fabs(NSMidY(all.pulse.frame) - NSMidY(card(@"Today").icon.frame)) < 1.5 && NSMinY(all.title.frame) >= NSMaxY(all.pulse.frame), "the grid is at %@", NSStringFromRect(all.pulse.frame));
    NSUInteger was = all.pulse.bkTickCount;
    pumpRunLoop(0.4);
    CHECK(all.pulse.bkTickCount >= was + 3, "the grid moved %lu times in 0.4 s", (unsigned long)(all.pulse.bkTickCount - was));
    CHECK([all.accessibilityValue isEqual:@"38, Working"] && all.accessibilityChildren.count == 0, "VoiceOver reads %@ and %@", all.accessibilityValue, all.accessibilityChildren);
    shot(@"11-working");
    // Selected in front: ink that shows on the accent
    g_selected = @"All"; showPlaces(); g_key = YES; [all refresh];
    CHECK(all.pulse.backgroundStyle == NSBackgroundStyleEmphasized, "the grid is blue on blue");
    shot(@"12-working-in-front");
    g_key = NO; [all refresh];
    // Another state of the same card keeps the grid going
    BKPulseGridView *same = all.pulse;
    named(@"All").badge = @"39"; showPlaces();
    CHECK(card(@"All").pulse == same && same.bkRunning, "a new count starts the grid again");
    // Dragged: a still sign under the pointer, and the card's own grid rests
    CHECK(dragCard(@"All"), "a card that works can't be dragged");
    CHECK([pictureParts() containsObject:NSDraggingImageComponentIconKey] && !same.bkRunning, "the picture has %@", [pictureParts() componentsJoinedByString:@" "]);
    over(onPlace(2));
    CHECK(drop(YES), "the drop was refused");
    pumpRunLoop(0.1);
    CHECK(card(@"All").pulse.bkRunning, "after the drag the grid rests: hidden %d, card %d, window %@", card(@"All").pulse.hidden, card(@"All").hidden, card(@"All").pulse.window);
    // A sidebar that is away
    NSView *side = g_list.enclosingScrollView;
    side.hidden = YES;
    CHECK(movingGrids() == 0, "%lu grids move in a sidebar that is hidden", (unsigned long)movingGrids());
    side.hidden = NO;
    CHECK(movingGrids() == 2, "the grids stay still");
    // Done
    named(@"All").symbol = @"tray.fill"; named(@"Travel").symbol = @"airplane"; showPlaces();
    was = same.bkTickCount;
    pumpRunLoop(0.4);
    CHECK(movingGrids() == 0 && same.bkTickCount == was && same.hidden && !card(@"All").icon.hidden && card(@"All").icon.image && [card(@"All").accessibilityValue isEqual:@"39"], "a card that is done still works");
    PASS("bk.working: a grid that moves on the card and on the row, still under a drag and in a hidden sidebar, 0 Hz once nothing works");
}

/// The middle of a part, where a hand would click it.
static NSPoint middle(NSView *part) {
    CHECK(part && !part.hidden && part.bounds.size.width >= 1, "no such part: %@", part);
    return [part convertPoint:NSMakePoint(NSMidX(part.bounds), NSMidY(part.bounds)) toView:nil];
}
static NSView *hit(NSPoint p) {
    NSView *all = g_list.window.contentView.superview;
    return [all hitTest:[all convertPoint:p fromView:nil]];
}
/// A click by way of the window, which finds the view itself. A control that tracks the mouse takes the button's release from the queue.
static void click(NSPoint p) {
    [NSApp postEvent:mouse(NSEventTypeLeftMouseUp, p) atStart:NO];
    [g_list.window sendEvent:mouse(NSEventTypeLeftMouseDown, p)];
    NSEvent *up;
    while ((up = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:NSDate.distantPast inMode:NSDefaultRunLoopMode dequeue:YES])) [g_list.window sendEvent:up];
}
/// `part` of the row or card `name`: "" for the empty middle of a card.
static void clickPart(NSString *name, NSString *part, BOOL ofCard) {
    g_selected = [name isEqualToString:@"Today"] ? @"Flagged" : @"Today"; showPlaces();
    pumpRunLoop(0.03);
    (void)poll();
    CHECK(ofCard || rowOf(name) >= 0, "no row %@", name);
    NSView *v = ofCard ? card(name) : [g_list viewAtColumn:0 row:rowOf(name) makeIfNecessary:YES];
    [v layoutSubtreeIfNeeded];
    NSPoint p = middle(part.length ? [v valueForKey:part] : v);
    NSView *takes = ofCard ? v : g_list;
    CHECK(hit(p) == takes && [takes acceptsFirstMouse:mouse(NSEventTypeLeftMouseDown, p)], "a click on the %@ of %@ goes to %@", part.length ? part : @"middle", name, hit(p));
    click(p);
    NSString *heard = poll(), *want = [@"select " stringByAppendingString:name];
    CHECK([heard isEqualToString:want], "after a click on the %@ of %@ the app hears '%@'", part, name, heard);
    CHECK(ofCard ? card(name).selected : g_list.selectedRow == rowOf(name), "a click on the %@ doesn't select %@", part, name);
}
static void testClicks(void) {
    setPlaces(YES);
    named(@"All").symbol = named(@"Travel").symbol = @"bk.working"; showPlaces();
    pumpRunLoop(0.1);
    // In the back as well: the click that brings the window to the front counts
    for (int front = 0; front < 2; front++) {
        g_key = front;
        for (NSString *part in @[@"", @"title", @"icon", @"count"]) clickPart(@"Scheduled", part, YES);
        for (NSString *part in @[@"title", @"pulse", @"count"]) clickPart(@"All", part, YES);
    }
    // AppKit selects a row only in the window in front, so g_key stays on for the rows
    // A drag may begin on the name as well
    CHECK(hit(middle(card(@"Today").title)) == card(@"Today"), "a drag by the name goes elsewhere");
    for (NSString *part in @[@"textField", @"imageView", @"badgeField"]) clickPart(@"Groceries", part, NO);
    for (NSString *part in @[@"textField", @"pulse", @"badgeField"]) clickPart(@"Travel", part, NO);
    // Pinned rows under a heading, which testSection closed
    setPlaces(NO);
    [g_list expandItem:[g_list itemAtRow:0]];
    named(@"All").symbol = @"bk.working"; showPlaces();
    pumpRunLoop(0.1);
    for (NSString *part in @[@"textField", @"imageView", @"badgeField"]) clickPart(@"Scheduled", part, NO);
    for (NSString *part in @[@"textField", @"pulse", @"badgeField"]) clickPart(@"All", part, NO);
    g_key = NO;
    // A card that is hidden takes no click
    setPlaces(YES);
    NSPoint at = middle(card(@"All").title);
    card(@"All").hidden = YES;
    CHECK(hit(at) != card(@"All"), "a hidden card takes a click");
    card(@"All").hidden = NO;
    PASS("a click on the name, symbol, count or working grid selects a card, a pinned row and a row of the list");
}

/// After a drop nothing moves on: no animation is left, and the app is woken only for what it has to hear.
static void testRest(void) {
    setPlaces(YES);
    CHECK(dragRow(@"Reading"), "a row can't be dragged");
    over(onPlace(1));
    over(onRow(@"Groceries", 0.1));
    CHECK(drop(NO), "the drop was refused");
    HEARS(@"Reading before Groceries");
    Place *r = named(@"Reading");
    [g_places removeObject:r]; [g_places insertObject:r atIndex:4]; showPlaces();
    pumpRunLoop(1.0);
    BkEvent evs[256];
    (void)bk_poll_events(g_win, evs, 256, 0);
    pumpRunLoop(1.5);
    uint32_t wakes = 0, n = bk_poll_events(g_win, evs, 256, 0);
    for (uint32_t i = 0; i < n; i++) if (evs[i].kind == BK_EV_WAKE) wakes++;
    NSMutableArray *moving = [NSMutableArray array];
    void (^__block __weak weakLook)(CALayer *);
    void (^look)(CALayer *) = ^(CALayer *layer) {
        if (layer.animationKeys.count > 0) [moving addObject:[NSString stringWithFormat:@"%@ %@", layer.delegate, [layer.animationKeys componentsJoinedByString:@" "]]];
        for (CALayer *sub in layer.sublayers) weakLook(sub);
    };
    weakLook = look;
    look(g_list.layer);
    CHECK(wakes == 0 && moving.count == 0, "at rest: %u wakes, animations %@", wakes, moving);
    PASS("at rest after a drop: 0 wakes in 1.5 s, 0 animations in the list");
}

int main(void) {
    @autoreleasepool {
        setenv("BK_TEST_REDUCE_MOTION", "0", 1);
        setenv("BK_TEST_FORCE_WINDOW_VISIBLE", "1", 1);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        Method m = class_getInstanceMethod(NSView.class, @selector(beginDraggingSessionWithItems:event:source:));
        class_addMethod(BKMacSidebarCardView.class, @selector(beginDraggingSessionWithItems:event:source:), (IMP)noSession, method_getTypeEncoding(m));
        class_addMethod(BKWindow.class, @selector(isKeyWindow), (IMP)isKey, "B@:");
        g_dark = getenv("BK_DARK") != NULL;
        const char *title = "Sidebar";
        g_win = bk_window_create((const uint8_t *)title, strlen(title), 760, 640, 640, 420, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
        CHECK(g_win != 0, "no window");
        BkWindowSlot *slot = bk_slot_get(g_win);
        slot->window.alphaValue = 0;
        slot->window.appearance = [NSAppearance appearanceNamed:g_dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
        [slot->window orderBack:nil];
        bkSyncStandardSplit(g_win, BK_MSPLIT_ENABLED | BK_MSPLIT_HAS_SIDEBAR | BK_MSPLIT_SIDEBAR_OPEN, 200.0f);
        pumpRunLoop(0.2);
        g_places = [NSMutableArray array];
        showPlaces();
        g_side = [slot->canvas valueForKey:@"_sidebarMgr"];
        g_list = (BKMacSourceListOutlineView *)g_side.outlineView;
        CHECK(g_list, "no list");
        testCards();
        testPin();
        testUnpin();
        testReorder();
        testFolders();
        testSection();
        testLimits();
        testFooter();
        testNames();
        testWorking();
        testClicks();
        testRest();
        bk_window_destroy(g_win);
        printf("MAC_SIDEBAR_HOST_OK\n");
    }
    return 0;
}
OBJC
mac_host_compile_inline_appkit "$TMP_DIR/host" "$TMP_DIR/host.m"
local rc=0
BK_SHOTS="$SHOTS" limited 60 "$TMP_DIR/host" > "$TMP_DIR/host.log" 2>&1 || rc=$?
grep -E '^ok |FAIL' "$TMP_DIR/host.log" || true
if [[ $rc != 0 ]] || ! grep -q MAC_SIDEBAR_HOST_OK "$TMP_DIR/host.log"; then tail -20 "$TMP_DIR/host.log"; return 1; fi
if [[ -n "$SHOTS" ]]; then BK_DARK=1 BK_SHOTS="$SHOTS" "$TMP_DIR/host" > /dev/null 2>&1; fi
}

# The harness includes bloodkit_appkit.m itself.
mac_host_compile_inline_appkit() {
    xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions -I"$BLOODKIT_DIR/mac" -I"$ROOT/scripts" "$2" \
        "$BLOODKIT_DIR/mac/bloodkit_metal.m" "$BLOODKIT_DIR/mac/bloodkit_audio.m" "$BLOODKIT_DIR/mac/bloodkit_net.m" \
        -framework Cocoa -framework Metal -framework QuartzCore -framework CoreText -framework CoreGraphics -framework CoreImage \
        -framework CoreVideo -framework IOSurface -framework AVFoundation -framework AudioToolbox -framework UniformTypeIdentifiers \
        -framework UserNotifications -framework ImageIO -framework CoreMedia -framework MediaPlayer -framework Security \
        -framework LocalAuthentication -o "$1"
}

app_test() {
    local bundle="dev.bloodkit.test.pinlab$$"
    write_pinlab "$TMP_DIR/app" "$bundle"
cat > "$TMP_DIR/driver.m" <<'OBJC'
// Runs in the app and drags as AppKit would tell it to. The window's subtitle is the app's state.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <stdatomic.h>
#include <unistd.h>

#define CHECK(cond, fmt, ...) do { if (!(cond)) { printf("MAC_SIDEBAR_FAIL (app, line %d): " fmt "\n    the app says: %s\n", __LINE__, ##__VA_ARGS__, title().UTF8String); _exit(1); } } while (0)
#define PASS(fmt, ...) printf("ok  " fmt "\n", ##__VA_ARGS__)

static NSWindow *win;
static NSOutlineView *list;
static id side;
static _Atomic uint64_t g_frames;
static void on(dispatch_block_t act) { dispatch_sync(dispatch_get_main_queue(), ^{ @autoreleasepool { act(); } }); }
static NSString *title(void) { __block NSString *t; on(^{ t = win.subtitle; }); return t; }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }
static BOOL says(NSString *want) {
    for (int i = 0; i < 100; i++) { if ([title() containsString:want]) return YES; rest(0.03); }
    return NO;
}
static NSView *viewOf(NSView *v, NSString *cls) {
    if ([v isKindOfClass:NSClassFromString(cls)]) return v;
    for (NSView *c in v.subviews) { NSView *f = viewOf(c, cls); if (f) return f; }
    return nil;
}

@interface Drag : NSObject
@property (strong) NSPasteboard *draggingPasteboard;
@property NSPoint draggingLocation;
@property BOOL animatesToDestination, animatesToStartingPositionsOnCancelOrFail;
@property NSDraggingFormation draggingFormation;
@end
@implementation Drag
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationMove; }
- (void)resetSpringLoading {}
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)o forView:(NSView *)v classes:(NSArray *)c searchOptions:(NSDictionary *)s
                               usingBlock:(void (^)(NSDraggingItem *, NSInteger, BOOL *))b { (void)o; (void)v; (void)c; (void)s; (void)b; }
@end

static NSInteger rowOf(NSString *name) {
    for (NSInteger r = 0; r < list.numberOfRows; r++) if ([[[list itemAtRow:r] valueForKey:@"label"] isEqualToString:name]) return r;
    return -1;
}
static NSPoint onRow(NSString *name, CGFloat down) {
    NSRect r = [list rectOfRow:rowOf(name)];
    return [list convertPoint:NSMakePoint(NSMidX(r), NSMinY(r) + r.size.height * down) toView:nil];
}
static NSArray *cards(void) { return [viewOf(win.contentView, @"BKMacSidebarPinnedGridView") valueForKeyPath:@"cards.node.label"]; }

/// Drags the row `name` to where `to` says, in steps, and lets go. The app's loop goes on between them.
static void drag(NSString *name, NSPoint (^to)(void)) {
    __block Drag *d;
    __block NSPoint from;
    on(^{
        id item = [list itemAtRow:rowOf(name)];
        id<NSPasteboardWriting> writer = [(id<NSOutlineViewDataSource>)side outlineView:list pasteboardWriterForItem:item];
        d = [Drag new];
        d.draggingPasteboard = [NSPasteboard pasteboardWithUniqueName];
        [d.draggingPasteboard writeObjects:@[writer]];
        d.draggingLocation = from = onRow(name, 0.5);
        [(id<NSOutlineViewDataSource>)side outlineView:list draggingSession:(id)d willBeginAtPoint:[win convertPointToScreen:from] forItems:@[item]];
        [list draggingEntered:(id)d];
    });
    for (int i = 1; i <= 10; i++) {
        rest(0.03);
        on(^{
            NSPoint t = to();
            d.draggingLocation = NSMakePoint(from.x + (t.x - from.x) * i / 10, from.y + (t.y - from.y) * i / 10);
            [list draggingUpdated:(id)d];
        });
    }
    rest(0.3);
    on(^{
        d.draggingLocation = to();
        [list draggingUpdated:(id)d];
        if ([list prepareForDragOperation:(id)d]) [list performDragOperation:(id)d];
        [list concludeDragOperation:(id)d];
        [(id<NSOutlineViewDataSource>)side outlineView:list draggingSession:(id)d endedAtPoint:NSZeroPoint operation:NSDragOperationMove];
        [d.draggingPasteboard releaseGlobally];
    });
}

static void shot(NSString *name) {
    const char *dir = getenv("BK_SHOTS");
    if (!dir || !*dir) return;
    rest(0.4);
    on(^{
        typedef CGImageRef (*TakePicture)(CGRect, uint32_t, uint32_t, uint32_t);
        TakePicture take = (TakePicture)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
        CGImageRef img = take ? take(CGRectNull, 1u << 3, (uint32_t)win.windowNumber, 1u) : NULL;
        if (!img) return;
        [[[[NSBitmapImageRep alloc] initWithCGImage:img] representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
            writeToFile:[NSString stringWithFormat:@"%s/%@.png", dir, name] atomically:YES];
        CGImageRelease(img);
    });
}

static void atRest(void) {
    uint64_t from = 0, stray = 1;
    for (int attempt = 0; attempt < 2 && stray != 0; attempt++) {
        uint64_t was = atomic_load(&g_frames);
        for (int i = 0, still = 0; i < 100 && still < 15; i++) {
            rest(0.1);
            uint64_t now = atomic_load(&g_frames);
            still = now == was ? still + 1 : 0;
            was = now;
        }
        from = atomic_load(&g_frames);
        rest(5);
        stray = atomic_load(&g_frames) - from;
        if (stray > 1) break;
    }
    CHECK(from > 0 && stray == 0, "%llu frames in 5 s at rest, after %llu", stray, from);
    PASS("at rest after the drops: 0 frames in 5 s (0 Hz), after %llu", from);
}

static void go(void) {
    setbuf(stdout, NULL);
    for (int i = 0; i < 200 && !list; i++) {
        rest(0.03);
        on(^{
            for (NSWindow *w in NSApp.windows) {
                if (![w isKindOfClass:NSClassFromString(@"BKWindow")] || !w.visible) continue;
                win = w;
                NSOutlineView *found = (NSOutlineView *)viewOf(w.contentView, @"BKMacSourceListOutlineView");
                if (found.numberOfRows > 0) list = found;
            }
        });
    }
    if (!list) { puts("MAC_SIDEBAR_FAIL: no sidebar"); _exit(1); }
    on(^{ side = list.dataSource; });
    rest(0.5);
    shot(@"app-1");
    drag(@"Travel", ^{ // onto the third card
        NSView *grid = viewOf(win.contentView, @"BKMacSidebarPinnedGridView");
        return [grid convertPoint:NSMakePoint(30, 24 + 74 + 33) toView:nil];
    });
    CHECK(says(@"moves=1 today* scheduled* travel* all* flagged* groceries work standup<work reviews<work reading"), "Travel was not pinned");
    rest(0.2);
    on(^{ if (![cards() isEqualToArray:@[@"Today", @"Scheduled", @"Travel", @"All", @"Flagged"]]) { printf("MAC_SIDEBAR_FAIL: the cards are %s\n", [cards() componentsJoinedByString:@" "].UTF8String); _exit(1); } });
    drag(@"Reading", ^{ return onRow(@"Work", 0.5); });
    CHECK(says(@"moves=2 today* scheduled* travel* all* flagged* groceries work standup<work reviews<work reading<work"), "Reading is not in Work");
    drag(@"Standup", ^{ return onRow(@"Groceries", 0.1); });
    CHECK(says(@"moves=3 today* scheduled* travel* all* flagged* standup groceries work reviews<work reading<work"), "Standup is not before Groceries");
    PASS("three drags: .Pin(2), .Into(work) and .Before(groceries) reach the app, and the sidebar shows its answer");
    // The folder's triangle is the app's state, too
    on(^{ [list collapseItem:[list itemAtRow:rowOf(@"Work")]]; });
    rest(0.4);
    __block NSInteger hidden;
    on(^{ hidden = rowOf(@"Reviews"); });
    CHECK(hidden < 0, "the folder opens again by itself");
    on(^{ [(NSButton *)[viewOf(win.contentView, @"BKMacSidebarFooterView") valueForKey:@"button"] performClick:nil]; });
    CHECK(says(@"list_10 moves=3"), "New List does nothing");
    rest(0.2);
    __block NSString *open;
    on(^{ open = list.selectedRow >= 0 ? [[list itemAtRow:list.selectedRow] valueForKey:@"label"] : @"nothing"; });
    CHECK([open isEqualToString:@"New List"], "%s is selected", open.UTF8String);
    PASS("the folder stays closed, and the button at the bottom made a list and opened it");
    shot(@"app-2");
    atRest();
    puts("MAC_SIDEBAR_APP_OK");
    _exit(0);
}

/// Whatever lies over the window: it draws as if it showed.
static NSWindowOcclusionState shows(id self, SEL cmd) { (void)self; (void)cmd; return NSWindowOcclusionStateVisible; }

__attribute__((constructor)) static void start(void) {
    class_replaceMethod(NSWindow.class, @selector(occlusionState), (IMP)shows, "Q@:");
    unsetenv("DYLD_INSERT_LIBRARIES");
    Method m = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
    id (*was)(id, SEL) = (id (*)(id, SEL))method_getImplementation(m);
    class_replaceMethod(CAMetalLayer.class, @selector(nextDrawable), imp_implementationWithBlock(^id(id me) { atomic_fetch_add(&g_frames, 1); return was(me, @selector(nextDrawable)); }), "@@:");
    [NSThread detachNewThreadWithBlock:^{ go(); }];
}
OBJC
    (cd "$TMP_DIR/app" && ./scripts/build-mac.sh --app pin_lab --name PinLab --bundle-id "$bundle") > "$TMP_DIR/build.log" 2>&1 || { cat "$TMP_DIR/build.log"; return 1; }
    mac_driver_compile "$TMP_DIR/driver.m" "$TMP_DIR/driver.dylib" -framework QuartzCore
    local rc=0
    mkdir -p "$TMP_DIR/home"
    limited 60 env CFFIXED_USER_HOME="$TMP_DIR/home" BK_SHOTS="$SHOTS" DYLD_INSERT_LIBRARIES="$TMP_DIR/driver.dylib" \
        "$TMP_DIR/app/build/PinLab.app/Contents/MacOS/PinLab" --bk-background -NSQuitAlwaysKeepsWindows NO > "$TMP_DIR/app.log" 2>&1 || rc=$?
    grep -E '^ok |FAIL|^    the app says' "$TMP_DIR/app.log" || true
    grep -q MAC_SIDEBAR_APP_OK "$TMP_DIR/app.log" || { tail -20 "$TMP_DIR/app.log"; return 1; }
}

# limited SECONDS COMMAND...: ends a test that hangs
limited() {
    local secs="$1" pid guard rc=0
    shift
    "$@" & pid=$!
    ( sleep "$secs"; kill -9 "$pid" ) >/dev/null 2>&1 & guard=$!
    wait "$pid" || rc=$?
    { pkill -P "$guard"; kill "$guard"; wait "$guard"; } >/dev/null 2>&1 || true
    return $rc
}

# The halves need nothing of each other, so they run side by side.
if [[ "$PART" == all ]]; then
    bad=0
    (host_test) > "$TMP_DIR/host.out" 2>&1 & host_pid=$!
    (app_test) > "$TMP_DIR/app.out" 2>&1 & app_pid=$!
    wait "$host_pid" || bad=1
    echo "the host alone"; cat "$TMP_DIR/host.out"
    wait "$app_pid" || bad=1
    echo "PinLab"; cat "$TMP_DIR/app.out"
    [[ $bad == 0 ]] || { echo "MAC_SIDEBAR_FAIL" >&2; exit 1; }
else
    "${PART}_test"
fi
echo "MAC_SIDEBAR_ALL_PASS ($PART)"
