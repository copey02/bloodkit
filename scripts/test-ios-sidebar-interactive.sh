#!/usr/bin/env bash
# The iPad's sidebar whose rows can be pinned, dragged and put in folders: BKIOSSidebarVC (ios/private/10b_sidebar.inc).
#   (1) cards: two columns, one at the largest text sizes, selection, a second tap, VoiceOver, the menu
#   (2) a row onto the cards: the dashed place, the cards that make way, the picture that becomes a card, .Pin
#   (3) a card into the list: "Drop here to unpin", the picture that becomes a row, .Unpin, and an empty list
#   (4) rows among rows: Before and After, back in its place, and out of the sidebar
#   (5) folders: open and close, a ring around the row that takes another, spring loading, .Into
#   (6) a pinned section instead of cards, rows that can't be dragged, a sidebar that goes away under a drag, the button
#   (7) a card's name in two lines, and the grid that moves on cards and rows only while their places work and are seen
#   PinLab, a real app: the pages stand beside the sidebar, a move reaches the app, whose answer is what the sidebar shows,
#   and 3 seconds at rest tick nothing
# Drags are driven through the calls UIKit makes. It runs on this Mac (Mac Catalyst). With --udid the host part runs on a
# simulator instead.
#   ./scripts/test-ios-sidebar-interactive.sh [host|app] [--udid UDID] [--shots DIR]
set -euo pipefail
. "$(dirname "$0")/lib-test-harness.sh"
. "$(dirname "$0")/lib-catalyst.sh"
. "$(dirname "$0")/lib-pinlab.sh"
PART=all UDID="" SHOTS=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        host|app|all) PART="$1"; shift ;;
        --udid) UDID="${2:?--udid needs a simulator}"; shift 2 ;;
        --shots) SHOTS="${2:?--shots needs a folder}"; mkdir -p "$SHOTS"; SHOTS="$(cd "$SHOTS" && pwd)"; shift 2 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done
test_harness_init bk_ios_sidebar
NAME=BKSidebarTest ID=dev.bloodkit.test.ios-sidebar

host_test() {
cat > "$TMP_DIR/harness.m" <<'OBJC'
#include "bloodkit_uikit.m"

static FILE *g_out;
static UIWindow *g_window;
#define CHECK(cond, fmt, ...) do { if (!(cond)) { fprintf(g_out, "IOS_SIDEBAR_FAIL (line %d): " fmt "\n", __LINE__, ##__VA_ARGS__); fflush(g_out); shot(@"failed"); _exit(1); } } while (0)
#define PASS(fmt, ...) do { fprintf(g_out, "ok  " fmt "\n", ##__VA_ARGS__); fflush(g_out); } while (0)
#define S(x) [NSString stringWithFormat:@"%@", (x)].UTF8String

uint64_t bk_ios_app_open(uint64_t handle) { return handle; }
void bk_ios_app_close(uint64_t app) { (void)app; }
uint32_t bk_ios_app_tick(uint64_t app, uint64_t handle, double now) { (void)app; (void)handle; (void)now; return 0u; }

static uint32_t fnv(NSString *str) { uint32_t h = 2166136261u; for (const char *s = str.UTF8String ?: ""; *s; s++) h = (h ^ (uint8_t)*s) * 16777619u; return h; }
static void pump(double s) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:s];
    while (end.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
}
static void shot(NSString *name) {
    NSArray *args = NSProcessInfo.processInfo.arguments;
    NSUInteger at = [args indexOfObject:@"-shots"];
    if (at == NSNotFound || at + 1 >= args.count) return;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:g_window.bounds.size];
    NSData *png = [r PNGDataWithActions:^(UIGraphicsImageRendererContext *c) { (void)c; [g_window drawViewHierarchyInRect:g_window.bounds afterScreenUpdates:YES]; }];
    NSString *dir = args[at + 1];
    if (![dir hasPrefix:@"/"]) dir = NSTemporaryDirectory();
    [png writeToFile:[dir stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"png"]] atomically:YES];
}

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

static BKIOSSidebarVC *g_side;
static UICollectionView *g_list;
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
    [g_side syncConfig:&cfg items:items count:g_count menu:&menu menuCount:1 strings:g_text.bytes length:g_text.length];
}
static void hideSidebar(void) {
    BkMacSidebarConfig off = {0};
    [g_side syncConfig:&off items:NULL count:0 menu:NULL menuCount:0 strings:NULL length:0];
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
    [g_side poll:&p];
    NSMutableArray *out = [NSMutableArray array];
    if (p.flags & BK_MSBL_POLL_SELECTED) {
        g_selected = nameOf(p.selected_id);
        [out addObject:[@"select " stringByAppendingString:g_selected]];
        showPlaces();
    }
    if (p.flags & BK_MSBL_POLL_TOGGLED) [out addObject:[NSString stringWithFormat:@"%@ %@", p.toggled_expanded ? @"open" : @"close", nameOf(p.toggled_id)]];
    if (p.flags & BK_MSBL_POLL_FOOTER) [out addObject:@"footer"];
    if (p.flags & BK_MSBL_POLL_MOVED) {
        NSString *kinds[] = {@"none", @"before", @"after", @"into", @"pin", @"unpin"};
        BOOL place = p.move_kind == BK_MSBL_MOVE_PIN || p.move_kind == BK_MSBL_MOVE_UNPIN;
        [out addObject:[NSString stringWithFormat:@"%@ %@ %@", nameOf(p.moved_id), kinds[p.move_kind], place ? @(p.move_index).stringValue : nameOf(p.move_target_id)]];
    }
    return [out componentsJoinedByString:@", "];
}

typedef UICollectionViewDiffableDataSource<NSNumber *, NSNumber *> Source;
static Source *source(void) { return [g_side valueForKey:@"_source"]; }
/// The items of a part from top to bottom, with "[]" for the gap.
static NSString *shown(NSInteger section) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSNumber *i in [source().snapshot itemIdentifiersInSectionWithIdentifier:@(section)]) {
        BKIOSSidebarNode *n = [g_side nodeOf:i];
        NSUInteger level = 0;
        for (BKSidebarItem *p = n.parent; p; p = p.parent) level++;
        NSString *name = n.kind != BK_MSBL_ITEM_SLOT ? n.label : section == 1 && n.label.length > 0 ? @"[unpin]" : @"[]";
        [out addObject:[[@"" stringByPaddingToLength:section == 1 ? level : 0 withString:@">" startingAtIndex:0] stringByAppendingString:name]];
    }
    return [out componentsJoinedByString:@" "];
}
#define CARDS(want) CHECK([shown(0) isEqualToString:(want)], "the cards are '%s', not '%s'", S(shown(0)), S(want))
#define ROWS(want) CHECK([shown(1) isEqualToString:(want)], "the list shows '%s', not '%s'", S(shown(1)), S(want))
#define HEARS(want) do { NSString *_h = poll(); CHECK([_h isEqualToString:(want)], "the app hears '%s', not '%s'", S(_h), S(want)); } while (0)

static NSIndexPath *pathOf(NSString *name) {
    return [source() indexPathForItemIdentifier:@(fnv(name) | (1ull << 32))] ?: [source() indexPathForItemIdentifier:@(fnv(name))];
}
static UICollectionViewCell *cellOf(NSString *name) { [g_list layoutIfNeeded]; return [g_list cellForItemAtIndexPath:pathOf(name)]; }
static UICollectionViewCell *slotCell(NSInteger section) {
    [g_list layoutIfNeeded];
    for (UICollectionViewCell *c in g_list.visibleCells) if ([c isKindOfClass:BKIOSSidebarSlotCell.class] && [g_list indexPathForCell:c].section == section) return c;
    return nil;
}
static CGPoint onRow(NSString *name, CGFloat down) {
    CHECK(pathOf(name), "no row %s", S(name));
    CGRect r = [g_list layoutAttributesForItemAtIndexPath:pathOf(name)].frame;
    return CGPointMake(CGRectGetMidX(r), r.origin.y + r.size.height * down);
}
static CGPoint onCard(NSInteger place) {
    CGRect r = [g_list layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:place inSection:0]].frame;
    return CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
}
static void tap(NSString *name) {
    NSIndexPath *p = pathOf(name);
    if ([g_side collectionView:g_list shouldSelectItemAtIndexPath:p]) [g_side collectionView:g_list didSelectItemAtIndexPath:p];
}
static UIButton *chevronOf(NSString *name) {
    for (UICellAccessory *a in ((UICollectionViewListCell *)cellOf(name)).accessories)
        if ([a isKindOfClass:UICellAccessoryCustomView.class]) return (UIButton *)((UICellAccessoryCustomView *)a).customView;
    return nil;
}

// ---------------------------------------------------------------- drags

/// Stands for UIKit's session. The drag, the drop and the one that lets go are all this.
@interface Session : NSObject
@property (strong) NSArray<UIDragItem *> *items;
@property CGPoint at;
@property (strong) NSIndexPath *landed;
@end
@implementation Session
- (id)localDragSession { return self; }
- (CGPoint)locationInView:(UIView *)v { (void)v; return self.at; }
@end
@interface Coordinator : NSObject
@property (strong) Session *session;
@end
@implementation Coordinator
- (NSArray *)items { return @[self]; }
- (UIDragItem *)dragItem { return self.session.items.firstObject; }
- (id)dropItem:(UIDragItem *)item toItemAtIndexPath:(NSIndexPath *)path { (void)item; self.session.landed = path; return nil; }
@end

static Session *g_session;
static BOOL isDragging(id self, SEL cmd) { (void)self; (void)cmd; return g_session != nil; }

static BOOL drag(NSString *name) {
    pump(0.05);
    Session *s = [Session new];
    s.items = [g_side collectionView:g_list itemsForBeginningDragSession:(id)s atIndexPath:pathOf(name)];
    if (s.items.count == 0) return NO;
    CHECK([g_side collectionView:g_list dragPreviewParametersForItemAtIndexPath:pathOf(name)].visiblePath, "the lifted row has no shape");
    g_session = s;
    [g_side collectionView:g_list dragSessionWillBegin:(id)s];
    pump(0.4);
    CHECK([g_side collectionView:g_list canHandleDropSession:(id)s], "the sidebar doesn't take its own row");
    return YES;
}
static void over(CGPoint p) {
    g_session.at = p;
    [g_side collectionView:g_list dropSessionDidUpdate:(id)g_session withDestinationIndexPath:nil];
    pump(0.4);
}
static void end(void) {
    Session *s = g_session;
    g_session = nil;
    [g_side collectionView:g_list dragSessionDidEnd:(id)s];
    pump(0.4);
}
static NSIndexPath *drop(void) {
    Coordinator *c = [Coordinator new];
    c.session = g_session;
    [g_side collectionView:g_list performDropWithCoordinator:(id)c];
    end();
    return c.session.landed;
}
static UIView *picture(void) {
    UIDragPreview *(^make)(void) = g_session.items.firstObject.previewProvider;
    return make ? make().view : nil;
}

// ---------------------------------------------------------------- the tests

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
    pump(0.4);
    (void)poll();
}

static void testCards(void) {
    CARDS(@"Today Scheduled All Flagged");
    ROWS(@"My Lists >Groceries >Work >>Standup >>Reviews >Travel >Reading");
    CGRect a = cellOf(@"Today").frame, b = cellOf(@"Scheduled").frame, c = cellOf(@"All").frame;
    CHECK(a.origin.y == b.origin.y && CGRectGetMinX(b) >= CGRectGetMaxX(a) + 9 && fabs(a.size.width - b.size.width) < 1 && c.origin.x == a.origin.x && CGRectGetMinY(c) >= CGRectGetMaxY(a) + 9 && CGRectGetMaxX(b) <= g_list.bounds.size.width - 9,
          "the cards: %s %s %s", S(NSStringFromCGRect(a)), S(NSStringFromCGRect(b)), S(NSStringFromCGRect(c)));
    BKIOSSidebarCardCell *today = (BKIOSSidebarCardCell *)cellOf(@"Today");
    [today layoutIfNeeded];
    BKIOSSidebarPlate *plate = today.plate;
    CHECK(plate.icon.image && [plate.count.text isEqualToString:@"4"] && [plate.name.text isEqualToString:@"Today"], "the parts of a card");
    CHECK(CGRectGetMidX(plate.icon.frame) < CGRectGetMidX(plate.bounds) && CGRectGetMidX(plate.count.frame) > CGRectGetMidX(plate.bounds) && CGRectGetMinY(plate.name.frame) > CGRectGetMaxY(plate.icon.frame) - 2, "the parts are not in their corners");
    CHECK(today.isSelected && [plate.name.textColor isEqual:UIColor.whiteColor] && !cellOf(@"All").isSelected, "the selected card");
    CHECK(today.accessibilityTraits & UIAccessibilityTraitSelected && [today.accessibilityLabel isEqualToString:@"Today"] && [today.accessibilityValue isEqualToString:@"4"], "VoiceOver reads %s %s", S(today.accessibilityLabel), S(today.accessibilityValue));
    CHECK([g_side collectionView:g_list contextMenuConfigurationForItemsAtIndexPaths:@[pathOf(@"Today")] point:CGPointZero] && ![g_side collectionView:g_list contextMenuConfigurationForItemsAtIndexPaths:@[pathOf(@"All")] point:CGPointZero], "the menus");
    tap(@"All"); HEARS(@"select All");
    CHECK(cellOf(@"All").isSelected && !cellOf(@"Today").isSelected, "a tap selects no card");
    tap(@"All"); HEARS(@"select All"); // again: the page goes back to its start
    tap(@"Travel"); HEARS(@"select Travel");
    CHECK(cellOf(@"Travel").isSelected && !cellOf(@"All").isSelected, "two are selected");
    CHECK(g_list.indexPathsForSelectedItems.count == 1, "%lu are selected", (unsigned long)g_list.indexPathsForSelectedItems.count);
    PASS("cards: 2 columns of %.0f x %.0f pt, symbol and count above the name; taps, a second tap, a menu and VoiceOver", a.size.width, a.size.height);
}

static void testPin(void) {
    shot(@"1-cards");
    CGRect card = cellOf(@"Today").frame;
    CHECK(drag(@"Travel"), "a row can't be dragged");
    ROWS(@"My Lists >Groceries >Work >>Standup >>Reviews >[] >Reading");
    over(onCard(2));
    CARDS(@"Today Scheduled [] All Flagged");
    ROWS(@"My Lists >Groceries >Work >>Standup >>Reviews >Reading");
    BKIOSSidebarSlotView *slot = ((BKIOSSidebarSlotCell *)slotCell(0)).slot;
    CAShapeLayer *dashes = (CAShapeLayer *)slot.layer;
    CHECK(slot.look == BKIOSSlotGap && [dashes.lineDashPattern isEqualToArray:(@[@4, @3])] && dashes.path && dashes.strokeColor, "the place is not dashed");
    BKIOSSidebarPlate *under = (BKIOSSidebarPlate *)picture();
    CHECK(under.asCard && fabs(under.bounds.size.width - card.size.width) < 2 && under.bounds.size.height == card.size.height && [under.name.text isEqualToString:@"Travel"] && [under.count.text isEqualToString:@"5"], "over the cards the picture is %s", S(under));
    CGSize small = under.bounds.size;
    HEARS(@"");
    shot(@"2-row-over-cards");
    // The app is told nothing new meanwhile: its rows are older than the drag
    named(@"Groceries").badge = @"8"; showPlaces();
    CARDS(@"Today Scheduled [] All Flagged");
    NSIndexPath *landed = drop();
    CHECK(landed.section == 0 && landed.item == 2, "it landed at %s", S(landed));
    CARDS(@"Today Scheduled Travel All Flagged");
    showPlaces(); // before the app has heard of it
    CARDS(@"Today Scheduled Travel All Flagged");
    HEARS(@"Travel pin 2");
    HEARS(@"");
    Place *t = named(@"Travel"); // the app says yes
    t.pinned = YES; [g_places removeObject:t]; [g_places insertObject:t atIndex:2]; showPlaces();
    CARDS(@"Today Scheduled Travel All Flagged");
    CHECK(drag(@"Today"), "a card can't be dragged");
    CARDS(@"[] Scheduled Travel All Flagged");
    over(onCard(1));
    CARDS(@"Scheduled [] Travel All Flagged");
    drop();
    HEARS(@"Today pin 1");
    showPlaces(); // the app says no
    CARDS(@"Today Scheduled Travel All Flagged");
    PASS("a row onto the cards: a card of %.0f x %.0f under the finger, All and Flagged make way, .Pin(2); a card among cards .Pin(1); the app has the last word", small.width, small.height);
}

static void testUnpin(void) {
    CHECK(drag(@"Scheduled"), "a card can't be dragged");
    over(onRow(@"Travel", 0.2));
    CARDS(@"Today All Flagged");
    ROWS(@"My Lists >Groceries >Work >>Standup >>Reviews >[unpin] >Travel >Reading");
    BKIOSSidebarSlotView *slot = ((BKIOSSidebarSlotCell *)slotCell(1)).slot;
    CHECK([slot.caption isEqualToString:@"Drop here to unpin"], "the gap says '%s'", S(slot.caption));
    BKIOSSidebarPlate *under = (BKIOSSidebarPlate *)picture();
    CHECK(!under.asCard && under.bounds.size.width > 240 && under.bounds.size.height < 60, "over the list the picture is %s", S(under));
    shot(@"3-card-over-list");
    CHECK(drop().section == 1, "it landed among the cards");
    CARDS(@"Today All Flagged");
    HEARS(@"Scheduled unpin 4");
    setPlaces(YES);
    for (Place *p in g_places) { p.pinned = YES; p.folder = nil; p.holds = NO; }
    showPlaces();
    ROWS(@"My Lists");
    CHECK(drag(@"Today"), "a card can't be dragged");
    ROWS(@"My Lists >[unpin]");
    slot = ((BKIOSSidebarSlotCell *)slotCell(1)).slot;
    CHECK(slot.look == BKIOSSlotHint, "the empty list has no hint");
    shot(@"4-empty-list");
    CGRect r = slotCell(1).frame;
    over(CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)));
    drop();
    ROWS(@"My Lists >Today");
    HEARS(@"Today unpin 0");
    // The last card leaves, and its place stays while it is dragged
    setPlaces(YES);
    for (Place *p in g_places) p.pinned = [p.name isEqualToString:@"Today"];
    showPlaces();
    CHECK(drag(@"Today"), "a card can't be dragged");
    over(onRow(@"Reading", 0.2));
    CARDS(@"[]");
    over(onCard(0));
    drop();
    CARDS(@"Today");
    HEARS(@"");
    PASS("a card into the list: it becomes a row, the gap says 'Drop here to unpin', .Unpin(4); an empty list says so from the start, .Unpin(0); a place stays for the only card");
}

static void testReorder(void) {
    CHECK(drag(@"Reading"), "a row can't be dragged");
    over(onRow(@"Groceries", 0.2));
    ROWS(@"My Lists >[] >Groceries >Work >>Standup >>Reviews >Travel");
    shot(@"5-reorder");
    drop();
    HEARS(@"Reading before Groceries");
    setPlaces(YES);
    CHECK(drag(@"Groceries"), "a row can't be dragged");
    over(CGPointMake(onRow(@"Reading", 0.5).x, onRow(@"Reading", 1.0).y + 60)); // below everything
    drop();
    ROWS(@"My Lists >Work >>Standup >>Reviews >Travel >Reading >Groceries");
    HEARS(@"Groceries after Reading");
    setPlaces(YES);
    NSString *was = shown(1);
    CHECK(drag(@"Travel"), "a row can't be dragged");
    over(onRow(@"Reading", 0.8));
    over(onRow(@"Reading", 0.2));
    drop();
    ROWS(was);
    HEARS(@"");
    CHECK(drag(@"Travel"), "a row can't be dragged");
    over(onCard(0));
    [g_side collectionView:g_list dropSessionDidExit:(id)g_session];
    ROWS(@"My Lists >Groceries >Work >>Standup >>Reviews >[] >Reading");
    CHECK(!((BKIOSSidebarPlate *)picture()).asCard, "outside the picture stays a card");
    end();
    ROWS(was);
    CARDS(@"Today Scheduled All Flagged");
    HEARS(@"");
    PASS("rows among rows: .Before, .After, below everything; back in its place and let go outside say nothing");
}

static void testFolders(void) {
    UIButton *chevron = chevronOf(@"Work");
    CHECK(chevron && !chevronOf(@"Travel") && cellOf(@"Work").isAccessibilityElement == NO, "the chevrons");
    CHECK(((UICollectionViewListCell *)cellOf(@"Standup")).indentationLevel == 1, "a folder's rows are not set in");
    [chevron sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
    pump(0.4);
    ROWS(@"My Lists >Groceries >Work >Travel >Reading");
    HEARS(@"close Work");
    named(@"Work").open = NO; showPlaces();
    ROWS(@"My Lists >Groceries >Work >Travel >Reading");
    CHECK(drag(@"Reading"), "a row can't be dragged");
    over(onRow(@"Work", 0.5));
    BKIOSSidebarSlotView *ring = [g_side valueForKey:@"_ring"];
    CHECK(ring.look == BKIOSSlotRing && [ring isDescendantOfView:cellOf(@"Work")], "no ring around the folder");
    shot(@"6-into-folder");
    // Held there, UIKit opens it
    CHECK([g_side collectionView:g_list shouldSpringLoadItemAtIndexPath:pathOf(@"Work") withContext:(id)NSNull.null] && ![g_side collectionView:g_list shouldSpringLoadItemAtIndexPath:pathOf(@"Travel") withContext:(id)NSNull.null], "spring loading");
    [g_side collectionView:g_list didSelectItemAtIndexPath:pathOf(@"Work")];
    pump(0.4);
    ROWS(@"My Lists >Groceries >Work >>Standup >>Reviews >Travel >[]");
    over(onRow(@"Reviews", 0.2));
    ROWS(@"My Lists >Groceries >Work >>Standup >>[] >>Reviews >Travel");
    drop();
    CHECK([g_selected isEqualToString:@"Today"], "spring loading left the page");
    NSString *heard = poll();
    CHECK([heard isEqualToString:@"open Work, Reading before Reviews"], "the app hears '%s'", S(heard));
    // Into the closed folder, and into a place that is no folder yet
    setPlaces(YES);
    named(@"Work").open = NO; showPlaces();
    CHECK(drag(@"Reading"), "a row can't be dragged");
    over(onRow(@"Work", 0.5));
    drop();
    ROWS(@"My Lists >Groceries >Work >Travel");
    HEARS(@"Reading into Work");
    setPlaces(YES);
    CHECK(drag(@"Reading"), "a row can't be dragged");
    over(onRow(@"Travel", 0.5));
    drop();
    ROWS(@"My Lists >Groceries >Work >>Standup >>Reviews >Travel >Reading"); // the app makes it a folder
    HEARS(@"Reading into Travel");
    setPlaces(YES);
    CHECK(drag(@"Work"), "a folder can't be dragged");
    ROWS(@"My Lists >Groceries >[] >Travel >Reading");
    over(onRow(@"Reading", 0.8));
    drop();
    HEARS(@"Work after Reading");
    PASS("folders: a chevron, set in rows, a dashed ring on the middle half, spring open under a drag, .Into a folder and a plain place, and a folder with its rows");
}

static void testSectionAndLimits(void) {
    setPlaces(NO);
    CARDS(@"");
    ROWS(@"Pinned >Today >Scheduled >All >Flagged My Lists >Groceries >Work >>Standup >>Reviews >Travel >Reading");
    shot(@"7-section");
    CHECK(drag(@"Travel"), "a row can't be dragged");
    over(onRow(@"All", 0.2));
    drop();
    HEARS(@"Travel pin 2");
    setPlaces(NO);
    CHECK(drag(@"Today"), "a row can't be dragged");
    over(onRow(@"Work", 0.1));
    drop();
    HEARS(@"Today unpin 1");
    // A heading closes, and is not the app's
    tap(@"My Lists"); // no row by that name for the app
    NSIndexPath *head = [source() indexPathForItemIdentifier:@(fnv(@"section My Lists"))];
    (void)[g_side collectionView:g_list shouldSelectItemAtIndexPath:head];
    pump(0.4);
    CHECK([shown(1) hasSuffix:@"My Lists"], "the heading didn't close: %s", S(shown(1)));
    HEARS(@"");
    (void)[g_side collectionView:g_list shouldSelectItemAtIndexPath:[source() indexPathForItemIdentifier:@(fnv(@"section My Lists"))]];
    // Locked, and gone under a drag
    setPlaces(YES);
    named(@"Travel").locked = YES; showPlaces();
    CHECK(!drag(@"Travel"), "a locked row can be dragged");
    CHECK(drag(@"Reading"), "a row can't be dragged");
    hideSidebar();
    CHECK(!g_side.shown, "the sidebar is still there");
    end();
    showPlaces();
    pump(0.2);
    ROWS(@"My Lists >Groceries >Work >>Standup >>Reviews >Travel >Reading");
    // The button at the bottom, and a sidebar with nothing of this
    UIButton *footer = [g_side valueForKey:@"_footer"];
    CHECK(!footer.hidden && [footer.configuration.title isEqualToString:@"New List"] && CGRectGetMinY(footer.frame) >= CGRectGetMaxY(g_list.frame) - 1, "the button");
    [footer sendActionsForControlEvents:UIControlEventTouchUpInside];
    HEARS(@"footer");
    g_footer = g_moves = NO; showPlaces();
    CHECK(footer.hidden && !g_list.dragInteractionEnabled && !drag(@"Reading"), "a plain sidebar can be dragged");
    // The largest text: one column
    setPlaces(YES);
    g_side.traitOverrides.preferredContentSizeCategory = UIContentSizeCategoryAccessibilityExtraLarge;
    pump(0.4);
    CGRect a = cellOf(@"Today").frame;
    BOOL grows = !NSProcessInfo.processInfo.isMacCatalystApp; // text on the Mac has one size
    CHECK(a.size.width > 240 && (!grows || a.size.height > 90), "at the largest text a card is %s", S(NSStringFromCGRect(a)));
    shot(@"8-large-text");
    [g_side.traitOverrides removeTrait:UITraitPreferredContentSizeCategory.class];
    g_dark = YES; setPlaces(YES); pump(0.3);
    shot(@"9-dark");
    PASS("a pinned section: .Pin(2), .Unpin(1), headings that close; locked rows; a sidebar that goes away under a drag; the button; one column at the largest text");
}

static NSUInteger movingGrids(UIView *v) {
    NSUInteger n = [v isKindOfClass:BKIOSPulseGridView.class] && ((BKIOSPulseGridView *)v).bkRunning;
    for (UIView *c in v.subviews) n += movingGrids(c);
    return n;
}

static void testNamesAndWorking(void) {
    NSString *two = @"Quarterly planning notes";
    Place *b = place(two, @"doc.text", 0x34A853, @"12");
    b.pinned = YES;
    g_places[1] = b;
    showPlaces();
    pump(0.4);
    BKIOSSidebarPlate *one = ((BKIOSSidebarCardCell *)cellOf(@"Today")).plate, *long2 = ((BKIOSSidebarCardCell *)cellOf(two)).plate;
    [one layoutIfNeeded]; [long2 layoutIfNeeded];
    CGFloat line = one.name.frame.size.height;
    CHECK(long2.name.frame.size.height > line * 1.7 && long2.name.frame.size.height < line * 2.3, "'%s' is %.1f high, a line %.1f", S(two), long2.name.frame.size.height, line);
    CHECK(CGRectGetMinY(long2.name.frame) >= CGRectGetMaxY(long2.count.frame) - 2 && CGRectGetMaxY(long2.name.frame) <= long2.bounds.size.height - 8, "the name lies at %s in %s", S(NSStringFromCGRect(long2.name.frame)), S(NSStringFromCGRect(long2.bounds)));
    CHECK(CGSizeEqualToSize(one.bounds.size, long2.bounds.size), "a card has a size of its own");
    CHECK(movingGrids(g_list) == 0 && !one.pulse, "a grid without work");
    named(@"All").symbol = named(@"Travel").symbol = @"bk.working"; showPlaces();
    pump(0.4);
    BKIOSSidebarCardCell *all = (BKIOSSidebarCardCell *)cellOf(@"All");
    BKIOSSidebarRowCell *travel = (BKIOSSidebarRowCell *)cellOf(@"Travel");
    [all.plate layoutIfNeeded]; [travel layoutIfNeeded];
    BKIOSPulseGridView *grid = all.plate.pulse;
    CHECK(grid.bkRunning && !grid.hidden && all.plate.icon.hidden && travel.pulse.bkRunning && movingGrids(g_list) == 2, "%lu grids move", (unsigned long)movingGrids(g_list));
    CHECK(grid.frame.size.width >= 14 && CGRectGetMidX(grid.frame) < CGRectGetMidX(all.plate.bounds) && fabs(CGRectGetMidY(grid.frame) - CGRectGetMidY(all.plate.count.frame)) < 2, "the grid is at %s", S(NSStringFromCGRect(grid.frame)));
    UIImageView *beside = nil;
    CGRect g = [travel.pulse convertRect:travel.pulse.bounds toView:g_list];
    for (UIView *v in cellOf(@"Reading").contentView.subviews) if ([v isKindOfClass:UIImageView.class]) beside = (UIImageView *)v;
    CGRect i = [beside convertRect:beside.bounds toView:g_list];
    CHECK(beside && fabs(CGRectGetMidX(g) - CGRectGetMidX(i)) < 3, "the row's grid is at %s, the symbol of another at %s", S(NSStringFromCGRect(g)), S(NSStringFromCGRect(i)));
    NSUInteger was = grid.bkTickCount;
    pump(0.4);
    CHECK(grid.bkTickCount >= was + 3, "the grid moved %lu times in 0.4 s", (unsigned long)(grid.bkTickCount - was));
    CHECK([all.accessibilityValue isEqualToString:@"38, Working"] && !grid.isAccessibilityElement, "VoiceOver reads %s", S(all.accessibilityValue));
    shot(@"10-working");
    g_selected = @"All"; showPlaces();
    pump(0.2);
    CHECK([((BKIOSSidebarCardCell *)cellOf(@"All")).plate.pulse.bkColor isEqual:UIColor.whiteColor], "the grid is blue on blue");
    hideSidebar();
    CHECK(movingGrids(g_side.view) == 0, "a grid moves in a sidebar that is away");
    showPlaces();
    pump(0.4);
    CHECK(movingGrids(g_list) == 2, "%lu grids move after the sidebar came back", (unsigned long)movingGrids(g_list));
    named(@"All").symbol = @"tray.fill"; named(@"Travel").symbol = @"airplane"; showPlaces();
    pump(0.4);
    all = (BKIOSSidebarCardCell *)cellOf(@"All");
    CHECK(movingGrids(g_side.view) == 0 && !((BKIOSSidebarRowCell *)cellOf(@"Travel")).pulse && !all.plate.icon.hidden && all.plate.icon.image, "a card that is done still works");
    PASS("a card's name in two lines; bk.working: a grid that moves on the card and on the row, not in a sidebar that is away, 0 Hz once nothing works");
}

static void runAll(void) {
    setenv("BK_TEST_REDUCE_MOTION", "0", 1);
    class_replaceMethod(UICollectionView.class, @selector(hasActiveDrag), (IMP)isDragging, "B@:");
    void (*tests[])(void) = {testCards, testPin, testUnpin, testReorder, testFolders, testNamesAndWorking, testSectionAndLimits};
    for (size_t i = 0; i < sizeof tests / sizeof *tests; i++) {
        setPlaces(YES);
        tests[i]();
    }
    fprintf(g_out, "IOS_SIDEBAR_ALL_PASS\n");
    fflush(g_out);
    _exit(0);
}

@interface SidebarTestScene : UIResponder <UIWindowSceneDelegate>
@end
@implementation SidebarTestScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    (void)session; (void)options;
    NSArray *args = NSProcessInfo.processInfo.arguments;
    NSUInteger at = [args indexOfObject:@"-log"];
    g_out = at != NSNotFound && at + 1 < args.count ? fopen([args[at + 1] UTF8String], "w") : stdout;
    g_window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    UIViewController *root = [UIViewController new];
    root.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    g_window.rootViewController = root;
    [g_window makeKeyAndVisible];
    g_side = [BKIOSSidebarVC new];
    [root addChildViewController:g_side];
    [root.view addSubview:g_side.view];
    [g_side didMoveToParentViewController:root];
    g_side.view.frame = CGRectMake(0, 0, BKSidebarWidth, root.view.bounds.size.height);
    g_side.view.autoresizingMask = UIViewAutoresizingFlexibleHeight;
    g_list = g_side.list;
    // Not from the main queue, which would stand still meanwhile
    [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:NO block:^(NSTimer *t) { (void)t; runAll(); }];
}
@end
/// The host's app delegate would open BloodKit's own scene.
static UISceneConfiguration *testScene(id self, SEL cmd, UIApplication *app, UISceneSession *session, UISceneConnectionOptions *options) {
    (void)self; (void)cmd; (void)app; (void)options;
    UISceneConfiguration *c = [[UISceneConfiguration alloc] initWithName:nil sessionRole:session.role];
    c.delegateClass = SidebarTestScene.class;
    return c;
}
__attribute__((constructor)) static void useTestScene(void) {
    class_replaceMethod(BKIOSAppDelegate.class, @selector(application:configurationForConnectingSceneSession:options:), (IMP)testScene, "@@:@@@");
}
OBJC

if [[ -n "$UDID" ]]; then
    SDK=iphonesimulator; FLAGS=(-target arm64-apple-ios17.4-simulator); APP="$TMP_DIR/$NAME.app"; BIN="$APP/$NAME"; PLIST="$APP/Info.plist"
else
    SDK=macosx; APP="$TMP_DIR/$NAME.app"; BIN="$APP/Contents/MacOS/$NAME"; PLIST="$APP/Contents/Info.plist"
    IOS="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
    FLAGS=(-target arm64-apple-ios26.0-macabi -isystem "$IOS/usr/include" -iframework "$IOS/System/Library/Frameworks" -L"$IOS/usr/lib")
fi
mkdir -p "$(dirname "$BIN")"
FRAMEWORKS=()
for f in UIKit Network Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVFAudio AudioToolbox CoreVideo \
         UniformTypeIdentifiers UserNotifications ImageIO CoreMedia Security LocalAuthentication; do FRAMEWORKS+=(-framework "$f"); done
pids=()
for f in "$TMP_DIR/harness.m" "$BLOODKIT_DIR"/mac/bloodkit_{metal,audio,net,path}.m; do
    xcrun --sdk "$SDK" clang "${FLAGS[@]}" -std=gnu23 -fobjc-arc -O1 -Wall -Wextra -Werror -Wno-deprecated-declarations -Wno-unused-command-line-argument \
        -I"$BLOODKIT_DIR/mac" -I"$BLOODKIT_DIR/ios" -c "$f" -o "$TMP_DIR/$(basename "$f" .m).o" &
    pids+=($!)
done
for p in "${pids[@]}"; do wait "$p"; done
xcrun --sdk "$SDK" clang "${FLAGS[@]}" -fobjc-arc -Wno-unused-command-line-argument "$TMP_DIR"/*.o "${FRAMEWORKS[@]}" -o "$BIN"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UILaunchScreen</key><dict/>
  <key>UIApplicationSceneManifest</key><dict>
    <key>UIApplicationSupportsMultipleScenes</key><false/>
    <key>UISceneConfigurations</key><dict><key>UIWindowSceneSessionRoleApplication</key><array><dict>
      <key>UISceneConfigurationName</key><string>Default Configuration</string>
      <key>UISceneDelegateClassName</key><string>SidebarTestScene</string>
    </dict></array></dict></dict>
</dict></plist>
PLIST

if [[ -z "$UDID" ]]; then
    codesign --force --sign - "$APP" 2>/dev/null
    run_catalyst_log "$APP" "$TMP_DIR/log" 90 'IOS_SIDEBAR_ALL_PASS$' IOS_SIDEBAR_FAIL -log "$TMP_DIR/log" ${SHOTS:+-shots "$SHOTS"} -ApplePersistenceIgnoreState YES
    return
fi
xcrun simctl install "$UDID" "$APP"
xcrun simctl launch --console-pty --terminate-running-process "$UDID" "$ID" ${SHOTS:+-shots tmp} > "$TMP_DIR/log" 2>&1 &
RUN=$!
wait_catalyst_test "$ID" "$TMP_DIR/log" 90 'IOS_SIDEBAR_ALL_PASS' IOS_SIDEBAR_FAIL && RESULT=0 || RESULT=$?
if [[ -n "$SHOTS" ]]; then cp "$(xcrun simctl get_app_container "$UDID" "$ID" data)"/tmp/*.png "$SHOTS/" || true; fi
kill "$RUN" 2>/dev/null || true
xcrun simctl uninstall "$UDID" "$ID" || true
return "$RESULT"
}

app_test() {
    local ws="$TMP_DIR/ws"
    workspace_init "$ws" "" pin_lab
    write_pinlab "$TMP_DIR/lab" "$ID"
    mv "$TMP_DIR/lab/pin_lab" "$ws/pin_lab"
cat > "$TMP_DIR/driver.m" <<'OBJC'
// Linked into PinLab. It drags as UIKit would tell the sidebar to; what the sidebar shows then is what the app answers.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <unistd.h>

static FILE *g_out;
static NSString *g_shots;
static void shot(NSString *name);
static NSString *shown(void);
#define CHECK(cond, fmt, ...) do { if (!(cond)) { fprintf(g_out, "IOS_SIDEBAR_FAIL (app, line %d): " fmt "\n    the sidebar shows: %s\n", __LINE__, ##__VA_ARGS__, shown().UTF8String); fflush(g_out); shot(@"app-failed"); _exit(1); } } while (0)
#define PASS(fmt, ...) do { fprintf(g_out, "ok  " fmt "\n", ##__VA_ARGS__); fflush(g_out); } while (0)

static void onMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static UIWindow *window(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
        if ([s isKindOfClass:UIWindowScene.class]) for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.rootViewController) return w;
    return nil;
}
static id child(UIViewController *vc, NSString *cls) {
    if ([vc isKindOfClass:NSClassFromString(cls)]) return vc;
    for (UIViewController *c in vc.childViewControllers) { id f = child(c, cls); if (f) return f; }
    return nil;
}
static id g_side;
static UITabBarController *g_tabs;
static UICollectionView *g_list;

static void names(NSArray *nodes, NSUInteger level, NSMutableArray *out) {
    for (id n in nodes) {
        [out addObject:[[@"" stringByPaddingToLength:level withString:@">" startingAtIndex:0] stringByAppendingString:[n valueForKey:@"label"] ?: @"[]"]];
        names([n valueForKey:@"children"], level + 1, out);
    }
}
static NSString *shown(void) {
    __block NSString *s;
    dispatch_block_t read = ^{
        NSMutableArray *cards = [NSMutableArray array], *rows = [NSMutableArray array];
        names([g_side valueForKey:@"_cards"], 0, cards);
        names([g_side valueForKey:@"_roots"], 0, rows);
        s = [NSString stringWithFormat:@"%@ | %@", [cards componentsJoinedByString:@" "], [rows componentsJoinedByString:@" "]];
    };
    if (NSThread.isMainThread) read(); else onMain(read);
    return s;
}
static NSString *page(void) {
    __block NSString *t;
    __block BOOL alone;
    onMain(^{
        UIViewController *c = g_tabs.selectedViewController;
        t = c.tabBarItem.title ?: c.title;
        alone = c.parentViewController == g_tabs && c.view.window;
    });
    CHECK(alone, "%s is in UIKit's More list, with a Back button to that", t.UTF8String);
    return t;
}
static void shot(NSString *name) {
    if (!g_shots) return;
    onMain(^{
        UIWindow *w = window();
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:w.bounds.size];
        [[r PNGDataWithActions:^(UIGraphicsImageRendererContext *c) { (void)c; [w drawViewHierarchyInRect:w.bounds afterScreenUpdates:YES]; }]
            writeToFile:[g_shots stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"png"]] atomically:YES];
    });
}
static id nodeNamed(NSString *name, NSArray *nodes) {
    for (id n in nodes) {
        if ([[n valueForKey:@"label"] isEqualToString:name]) return n;
        id f = nodeNamed(name, [n valueForKey:@"children"]);
        if (f) return f;
    }
    return nil;
}
static NSIndexPath *pathOf(NSString *name) {
    UICollectionViewDiffableDataSource *source = [g_side valueForKey:@"_source"];
    id card = nodeNamed(name, [g_side valueForKey:@"_cards"]), row = nodeNamed(name, [g_side valueForKey:@"_roots"]);
    if (card) return [source indexPathForItemIdentifier:@([[card valueForKey:@"itemId"] unsignedLongLongValue] | (1ull << 32))];
    return row ? [source indexPathForItemIdentifier:@([[row valueForKey:@"itemId"] unsignedLongLongValue])] : nil;
}

@interface Session : NSObject
@property (strong) NSArray<UIDragItem *> *items;
@property CGPoint at;
@end
@implementation Session
- (id)localDragSession { return self; }
- (CGPoint)locationInView:(UIView *)v { (void)v; return self.at; }
- (UIDragItem *)dragItem { return self.items.firstObject; }
- (id)dropItem:(UIDragItem *)item toItemAtIndexPath:(NSIndexPath *)path { (void)item; (void)path; return nil; }
@end
@interface Coordinator : NSObject
@property (strong) Session *session;
@end
@implementation Coordinator
- (NSArray *)items { return @[self.session]; }
- (id)dropItem:(UIDragItem *)item toItemAtIndexPath:(NSIndexPath *)path { (void)item; (void)path; return nil; }
@end
static Session *g_session;
static BOOL isDragging(id self, SEL cmd) { (void)self; (void)cmd; return g_session != nil; }

/// Takes `name` to `down` of the row or card of `to`.
static void move(NSString *name, NSString *to, CGFloat down) {
    id<UICollectionViewDragDelegate> from = g_side;
    id<UICollectionViewDropDelegate> drop = g_side;
    onMain(^{
        Session *s = [Session new];
        s.items = [from collectionView:g_list itemsForBeginningDragSession:(id)s atIndexPath:pathOf(name)];
        g_session = s;
        [from collectionView:g_list dragSessionWillBegin:(id)s];
    });
    usleep(400000);
    onMain(^{
        CGRect r = [g_list layoutAttributesForItemAtIndexPath:pathOf(to)].frame;
        g_session.at = CGPointMake(CGRectGetMidX(r), r.origin.y + r.size.height * down);
        [drop collectionView:g_list dropSessionDidUpdate:(id)g_session withDestinationIndexPath:nil];
    });
    usleep(400000);
    onMain(^{
        Coordinator *c = [Coordinator new];
        c.session = g_session;
        [drop collectionView:g_list performDropWithCoordinator:(id)c];
        Session *s = g_session;
        g_session = nil;
        [from collectionView:g_list dragSessionDidEnd:(id)s];
    });
    usleep(700000); // the app has answered
}
static void choose(NSString *name) {
    onMain(^{ [(id<UICollectionViewDelegate>)g_side collectionView:g_list didSelectItemAtIndexPath:pathOf(name)]; });
    usleep(500000);
}

/// A window of `width`, narrow as on a folded phone or beside another app, or not.
static void fold(CGFloat width, BOOL narrow) {
    onMain(^{
        UIWindow *w = window();
        if (@available(iOS 17.0, *)) w.traitOverrides.horizontalSizeClass = narrow ? UIUserInterfaceSizeClassCompact : UIUserInterfaceSizeClassRegular;
#if TARGET_OS_MACCATALYST
        w.windowScene.sizeRestrictions.minimumSize = CGSizeMake(320, 480);
        [w.windowScene requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesMac alloc] initWithSystemFrame:CGRectMake(60, 60, width, 820)]
            errorHandler:^(NSError *e) { fprintf(g_out, "note: the window keeps its size: %s\n", e.localizedDescription.UTF8String); }];
#else
        (void)width;
#endif
    });
    usleep(1800000);
}
static NSString *layout(void) {
    __block NSString *s;
    onMain(^{
        UIViewController *side = g_side;
        BOOL there = !side.view.hidden && side.view.frame.size.width > 0;
        BOOL bar = !(g_tabs.tabBar.hidden || [[g_tabs valueForKey:@"tabBarHidden"] boolValue]);
        s = [NSString stringWithFormat:@"%@, %@, pages at %.0f", there ? @"sidebar" : @"no sidebar", bar ? @"tab bar" : @"no tab bar", g_tabs.view.frame.origin.x];
    });
    return s;
}

static unsigned g_ticks;
static void (*tick)(id, SEL, double);
static void countTick(id canvas, SEL cmd, double now) { g_ticks++; tick(canvas, cmd, now); }

static void run(void) {
    for (int i = 0; i < 100 && !g_list; i++) {
        usleep(100000);
        onMain(^{
            UIViewController *root = window().rootViewController;
            g_side = child(root, @"BKIOSSidebarVC");
            g_tabs = child(root, @"UITabBarController");
            if ([[g_side valueForKey:@"_cards"] count] > 0) g_list = [g_side valueForKey:@"list"];
        });
    }
    CHECK(g_list, "no sidebar");
    usleep(1500000);
    __block CGRect side, tabs;
    __block BOOL bar;
    onMain(^{ side = ((UIViewController *)g_side).view.frame; tabs = g_tabs.view.frame; bar = g_tabs.tabBar.hidden || [[g_tabs valueForKey:@"tabBarHidden"] boolValue]; });
    CHECK(side.size.width >= 304 && fabs(tabs.origin.x - side.size.width) < 1 && bar, "the pages are at %s, the sidebar at %s", NSStringFromCGRect(tabs).UTF8String, NSStringFromCGRect(side).UTF8String);
#define SHOWS(want) CHECK([shown() isEqualToString:(want)], "not '%s'", (want).UTF8String)
    SHOWS(@"Today Scheduled All Flagged | My Lists >Groceries >Work >>Standup >>Reviews >Travel >Reading");
    shot(@"app-1");
    move(@"Travel", @"All", 0.5);
    SHOWS(@"Today Scheduled Travel All Flagged | My Lists >Groceries >Work >>Standup >>Reviews >Reading");
    move(@"Today", @"Groceries", 0.2);
    SHOWS(@"Scheduled Travel All Flagged | My Lists >Today >Groceries >Work >>Standup >>Reviews >Reading");
    move(@"Reading", @"Groceries", 0.5);
    SHOWS(@"Scheduled Travel All Flagged | My Lists >Today >Groceries >>Reading >Work >>Standup >>Reviews");
    shot(@"app-2");
    PASS("PinLab: a pin, an unpin and a nest reach the app, and its answer is what the sidebar shows");
    choose(@"Flagged");
    CHECK([page() isEqualToString:@"Flagged"], "the page is %s", page().UTF8String);
    for (NSString *name in @[@"Standup", @"Reviews", @"Scheduled", @"Reviews", @"Today"]) { // more than a tab bar has room for
        choose(name);
        CHECK([page() isEqualToString:name], "the page is %s", page().UTF8String);
    }
    onMain(^{ [(UIButton *)[g_side valueForKey:@"_footer"] sendActionsForControlEvents:UIControlEventTouchUpInside]; });
    usleep(700000);
    SHOWS(@"Scheduled Travel All Flagged | My Lists >Today >Groceries >>Reading >Work >>Standup >>Reviews >New List");
    CHECK([page() isEqualToString:@"New List"], "the page is %s", page().UTF8String);
    shot(@"app-3");
    choose(@"Today");
    shot(@"app-4");
    PASS("PinLab: the sidebar turns the pages, and the button adds a list");
    NSString *before = shown();
    for (NSString *name in @[@"Reviews", @"Scheduled"]) {
        choose(name);
        fold(420, YES);
        __block NSString *title;
        __block NSUInteger count;
        onMain(^{ title = g_tabs.selectedViewController.tabBarItem.title; count = g_tabs.viewControllers.count;
            if (@available(iOS 18.0, *)) count = g_tabs.tabs.count; });
        CHECK([layout() isEqualToString:@"no sidebar, tab bar, pages at 0"], "narrow: %s", layout().UTF8String);
        CHECK([title isEqualToString:name] && count == 11, "narrow: the page is %s of %lu", title.UTF8String, (unsigned long)count);
        shot([@"app-narrow-" stringByAppendingString:name]);
        fold(1180, NO);
        CHECK([layout() isEqualToString:@"sidebar, no tab bar, pages at 304"], "wide again: %s", layout().UTF8String);
        CHECK([page() isEqualToString:name], "wide again: the page is %s", page().UTF8String);
        SHOWS(before);
    }
#if TARGET_OS_MACCATALYST
    fold(500, NO); // 650 pt to an iPad app: not narrow, but too small for a sidebar beside a page
    CHECK([layout() isEqualToString:@"no sidebar, tab bar, pages at 0"], "650 pt: %s", layout().UTF8String);
    fold(1180, NO);
    SHOWS(before);
#endif
    choose(@"Today");
    shot(@"app-5");
    PASS("PinLab: a narrow window has the ordinary tabs and no sidebar; wide again, the page and the sidebar are as they were");
    usleep(2000000);
    onMain(^{ g_ticks = 0; });
    usleep(3000000);
    __block unsigned n;
    onMain(^{ n = g_ticks; });
    CHECK(n == 0, "%u ticks in 3 s at rest", n);
    PASS("PinLab: at rest 0 ticks in 3 s");
    fprintf(g_out, "IOS_SIDEBAR_ALL_PASS\n");
    fflush(g_out);
    _exit(0);
}

__attribute__((constructor)) static void start(void) {
    NSArray *args = NSProcessInfo.processInfo.arguments;
    NSUInteger log = [args indexOfObject:@"-log"], pics = [args indexOfObject:@"-shots"];
    g_out = log != NSNotFound && log + 1 < args.count ? fopen([args[log + 1] UTF8String], "w") : stdout;
    if (pics != NSNotFound && pics + 1 < args.count) g_shots = args[pics + 1];
    class_replaceMethod(UICollectionView.class, @selector(hasActiveDrag), (IMP)isDragging, "B@:");
    Method m = class_getInstanceMethod(NSClassFromString(@"BKIOSCanvasView"), NSSelectorFromString(@"runBloodTick:"));
    tick = (void (*)(id, SEL, double))method_setImplementation(m, (IMP)countTick);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ run(); });
}
OBJC
    build_catalyst "$ws" pin_lab PinLabTest "$ID" "$TMP_DIR/driver.m"
    defaults delete "$ID" >/dev/null 2>&1 || true # the size of the window of a run that failed
    run_catalyst_log "$ws/PinLabTest.app" "$TMP_DIR/app.log" 60 'IOS_SIDEBAR_ALL_PASS$' IOS_SIDEBAR_FAIL -log "$TMP_DIR/app.log" ${SHOTS:+-shots "$SHOTS"} -ApplePersistenceIgnoreState YES
}

[[ "$PART" == app ]] || host_test
[[ "$PART" == host || -n "$UDID" ]] || app_test
