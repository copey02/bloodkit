#!/usr/bin/env bash
# R4-P4: what people expect of a Mac app without being told.
#   the host alone
#     (1) full screen: nothing kept free above the page (content_top_y 0), no traffic lights, and back again; a window goes
#         down to 480 x 360; another display's scale is reported once, whichever of AppKit's callbacks comes first
#     (2) the palette's scores are those of Blood; checks change without a new menu bar; keys without Cmd are the text's
#         while the user types; Cmd+F; the palette types, leaves an input method alone, runs its command, and closes
#     (3) 100 files on a sidebar row arrive whole and in order, more than one read holds too; spring loading; promises
#     (4) VoiceOver's rotors lead to elements that live; a row has its actions; the nodes stay 48 bytes
#     (5) QuickLookUI is neither linked nor loaded before the first Space on a file
#   PowerLab, a real app
#     tables  size, move, hide and reset columns, a rubber band over rows, and the layout after another launch
#     keys    Cmd+1 and Cmd+2, Cmd+K, and Escape from a pushed page
#     files   100 paths dropped on another page's sidebar row, and Quick Look
#     idle    not a frame in 5 seconds at rest
# It never comes to the front. The halves run side by side.
#   ./scripts/test-r4-p4-mac-power-craft.sh [host|app]
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
. "$(dirname "$0")/lib-test-harness.sh"
PART="${1:-all}"
case "$PART" in all|host|app) ;; *) echo "unknown part: $PART" >&2; exit 2 ;; esac
test_harness_init bk_r4p4_mac
BUNDLE="dev.bloodkit.test.r4p4x$$" # what macOS keeps for the app goes too
trap '{ defaults delete "$BUNDLE" || true; rm -rf "$HOME/Library/Saved Application State/$BUNDLE.savedState" "$HOME/Library/Preferences/$BUNDLE.plist"; } >/dev/null 2>&1; rm -rf "$TMP_DIR"' EXIT
export BK_BACKGROUND=1

host_test() {
cat > "$TMP_DIR/host.m" <<'OBJC'
#define BK_HARNESS_FAIL_PREFIX "R4P4_MAC_FAIL"
#include "mac_harness.h"
#include <dlfcn.h>
#include <mach-o/dyld.h>
// AppKit of macOS 27 loads QuickLookUI by itself, for Writing Tools, half a second into every app. So this counts what BloodKit loads.
static int g_quickLookLoads = 0;
static void *countedLoad(const char *path, int mode) {
    if (path && strstr(path, "QuickLookUI")) g_quickLookLoads++;
    return dlopen(path, mode);
}
#define dlopen countedLoad
#include "bloodkit_appkit.m"
#undef dlopen

#define PASS(fmt, ...) printf("ok  " fmt "\n", ##__VA_ARGS__)

/// The test can't take the user's display, so it says itself that a window is in full screen.
static BOOL g_full = NO;
static NSWindowStyleMask styleOf(id self, SEL cmd) {
    struct objc_super up = {self, [BKWindow superclass]};
    NSWindowStyleMask m = ((NSWindowStyleMask (*)(struct objc_super *, SEL))objc_msgSendSuper)(&up, cmd);
    return g_full ? m | NSWindowStyleMaskFullScreen : m;
}
/// AppKit takes the toolbar off the window then: the whole content is free.
static NSRect layoutRectOf(id self, SEL cmd) {
    struct objc_super up = {self, [BKWindow superclass]};
    if (g_full) return ((NSWindow *)self).contentView.bounds;
    return ((NSRect (*)(struct objc_super *, SEL))objc_msgSendSuper)(&up, cmd);
}
static CGFloat g_scale = 0;
static CGFloat scaleOf(id self, SEL cmd) {
    struct objc_super up = {self, [BKWindow superclass]};
    return g_scale > 0 ? g_scale : ((CGFloat (*)(struct objc_super *, SEL))objc_msgSendSuper)(&up, cmd);
}

static uint64_t openWindow(const char *title) {
    uint64_t h = bk_window_create((const uint8_t *)title, strlen(title), 900, 600, 640, 420, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
    CHECK(h != 0, "no window");
    // On the screen, where AppKit gives its toolbar and sheets life, and yet nothing to see
    NSWindow *win = bk_slot_get(h)->window;
    win.alphaValue = 0;
    [win orderBack:nil];
    return h;
}
static BkEvent g_last;
static uint32_t countEvents(uint64_t h, uint32_t kind) {
    BkEvent evs[256];
    uint32_t n = bk_poll_events(h, evs, 256, 0), hits = 0;
    for (uint32_t i = 0; i < n; i++) if (evs[i].kind == kind) { hits++; g_last = evs[i]; }
    return hits;
}
static BOOL quickLookIsLoaded(void) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) if (strstr(_dyld_get_image_name(i), "/QuickLookUI.framework/")) return YES;
    return NO;
}
static NSMenuItem *findItem(NSMenu *menu, NSString *title) {
    for (NSMenuItem *i in menu.itemArray) {
        if ([i.title isEqualToString:title] && !i.submenu) return i;
        NSMenuItem *in = i.submenu ? findItem(i.submenu, title) : nil;
        if (in) return in;
    }
    return nil;
}
static NSEvent *keyEvent(NSWindow *win, unsigned short code, NSString *chars, NSEventModifierFlags mods) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods timestamp:CACurrentMediaTime()
                        windowNumber:win.windowNumber context:nil characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code];
}
#define S(s) (const uint8_t *)(s), strlen(s)

static uint32_t fnv(const char *s) { uint32_t h = 2166136261u; for (; *s; s++) h = (h ^ (uint8_t)*s) * 16777619u; return h; }

// ---------------------------------------------------------------- 1. full screen and windows

static void syncToolbar(uint64_t h) {
    const char *strings = "Page" "Search\t";
    BkMacToolbarConfig cfg = {.flags = BK_MTB_ENABLED | BK_MTB_SHOW_TITLE | BK_MTB_LIGHT_MODE, .title_len = 4};
    BkMacToolbarItem item = {.item_id = fnv("__bk_ui_search"), .kind = BK_MTB_ITEM_SEARCH, .items_off = 4, .items_len = 7, .preferred_w = 180};
    bk_mac_toolbar_sync(h, &cfg, &item, 1, NULL, 0, S(strings));
}

static void testFullScreen(void) {
    uint64_t h = openWindow("Full");
    BkWindowSlot *slot = bk_slot_get(h);
    NSWindow *win = slot->window;
    CHECK(NSEqualSizes(win.minSize, NSMakeSize(480, 360)), "minSize is %@", NSStringFromSize(win.minSize));
    syncToolbar(h);
    pumpRunLoop(0.1);
    BkMacToolbarLayout tb;
    bk_mac_toolbar_layout(h, &tb);
    float before = tb.content_top_y;
    BkRect lights;
    bk_window_stoplight_bounds(h, &lights);
    CHECK(NSEqualSizes(win.minSize, NSMakeSize(480, 360)), "minSize with the app's toolbar is %@", NSStringFromSize(win.minSize));
    CHECK(tb.active && before >= 38 && lights.w > 0, "in a window: active %u, top %.1f, lights %.1f", tb.active, before, lights.w);
    (void)countEvents(h, 0);
    g_full = YES;
    [win.delegate windowDidEnterFullScreen:[NSNotification notificationWithName:NSWindowDidEnterFullScreenNotification object:win]];
    bk_mac_toolbar_layout(h, &tb);
    float during = tb.content_top_y;
    bk_window_stoplight_bounds(h, &lights);
    CHECK(during == 0.0f && lights.w == 0.0f, "in full screen: top %.1f, lights %.1f", during, lights.w);
    g_full = NO;
    [win.delegate windowDidExitFullScreen:[NSNotification notificationWithName:NSWindowDidExitFullScreenNotification object:win]];
    bk_mac_toolbar_layout(h, &tb);
    bk_window_stoplight_bounds(h, &lights);
    CHECK(tb.content_top_y == before && lights.w > 0, "after full screen: top %.1f, lights %.1f", tb.content_top_y, lights.w);

    // Another display: the view's callback comes before the window's, or after it. The app hears of it once either way.
    CGFloat own = win.backingScaleFactor, other = own > 1.5 ? 1.0 : 2.0;
    NSNotification *note = [NSNotification notificationWithName:NSWindowDidChangeBackingPropertiesNotification object:win];
    uint32_t told[2];
    for (int order = 0; order < 2; order++) {
        (void)countEvents(h, 0);
        g_scale = order == 0 ? other : own;
        if (order == 0) { [slot->canvas viewDidChangeBackingProperties]; [win.delegate windowDidChangeBackingProperties:note]; }
        else { [win.delegate windowDidChangeBackingProperties:note]; [slot->canvas viewDidChangeBackingProperties]; }
        told[order] = countEvents(h, BK_EV_DPI_CHANGED);
        CHECK(told[order] == 1 && fabs(g_last.dx - g_scale) < 0.01, "order %d: %u EV_DPI_CHANGED, scale %.1f", order, told[order], g_last.dx);
    }
    g_scale = 0;
    CHECK(bk_link_max_fps(144, NO, NSProcessInfoThermalStateNominal) == 144 && bk_link_max_fps(60, NO, NSProcessInfoThermalStateNominal) == 60, "the display's own rate");
    PASS("full screen: content_top_y %.1f -> %.1f -> %.1f, no traffic lights in it; minSize 480x360; EV_DPI_CHANGED %u and %u times", before, during, tb.content_top_y, told[0], told[1]);
    bk_window_destroy(h);
}

// ---------------------------------------------------------------- 3. menus, keys and the palette

extern int32_t bk_palette_score(const char *q, size_t ql, const char *t, size_t m, uint32_t *at, size_t *n);

static void testScorer(void) {
    // The same table as in ui_palette_tests.blood
    struct { const char *q, *t; int32_t score; } gold[] = {
        {"nt", "New Tab", 1960}, {"nt", "Next", 1180}, {"nt", "New Note", 1145}, {"ts", "Text Settings", 1925}, {"ts", "Toggle Sidebar", 1910},
        {"del", "Delete Note", 3160}, {"del", "Delete Selected", 3140}, {"del", "Reload", INT32_MIN}, {"new", "New Note", 3175}, {"new", "New Window", 3165},
        {"new", "Open New Tab", 2755}, {"side", "Show Sidebar", 3760}, {"side", "Toggle Sidebar", 3750}, {"scc", "Some Cool Command", 2690},
        {"scc", "SoccerCartoonController", 2445}, {"scc", "Search Command", 1920}, {"", "Anything", INT32_MIN}, {"ba", "ab", INT32_MIN},
    };
    size_t n = sizeof(gold) / sizeof(gold[0]);
    for (size_t i = 0; i < n; i++) {
        uint32_t at[256];
        size_t hits;
        int32_t s = bk_palette_score(gold[i].q, strlen(gold[i].q), gold[i].t, strlen(gold[i].t), at, &hits);
        CHECK(s == gold[i].score, "'%s' in '%s': %d, not %d", gold[i].q, gold[i].t, s, gold[i].score);
        if (i == 14) CHECK(hits == 3 && at[0] == 0 && at[1] == 6 && at[2] == 13, "the letters of '%s'", gold[i].t);
    }
    int32_t prefix = bk_palette_score("new", 3, "New Window", 10, NULL, NULL), word = bk_palette_score("new", 3, "Show New Items", 14, NULL, NULL),
            inside = bk_palette_score("new", 3, "Renew It", 8, NULL, NULL);
    CHECK(prefix > word && word > inside, "prefix %d, word %d, inside %d", prefix, word, inside);
    double t0 = CACurrentMediaTime();
    for (int i = 0; i < 20000; i++) (void)bk_palette_score("scc", 3, "SoccerCartoonController", 23, NULL, NULL);
    PASS("fzy: %zu scores as in Blood, prefix %d > word %d > inside %d, %.2f us a title", n, prefix, word, inside, (CACurrentMediaTime() - t0) * 1e6 / 20000);
}

/// As the runtime does for `app.menu`, `app.shortcut` and `app.destination`.
static void installMenus(uint64_t h, uint32_t waterFlags) {
    bk_menu_bar_begin();
    (void)bk_menu_bar_add_standard_app_menu(S("Test"), 0, 1, 2);
    (void)bk_menu_bar_add_standard_edit_menu();
    uint32_t view = bk_menu_bar_add_menu(S("View"));
    bk_menu_bar_add_item(view, BK_MENU_DESTINATIONS, S("Plants"), S("1"), BK_MOD_CMD);
    bk_menu_bar_add_item(view, BK_MENU_DESTINATIONS + 2, S("Rooms"), S("2"), BK_MOD_CMD);
    bk_menu_bar_add_item(view, BK_MENU_PALETTE, S("Command Palette…"), S("k"), BK_MOD_CMD);
    uint32_t plant = bk_menu_bar_add_menu(S("Plant"));
    bk_menu_bar_add_item_ex(plant, 101, S("New Plant"), S("n"), BK_MOD_CMD, NULL, 0, 0);
    bk_menu_bar_add_item_ex(plant, 102, S("Water"), S("j"), 0, NULL, 0, waterFlags);
    bk_menu_bar_add_item_ex(plant, 103, S("Move"), S("a"), BK_MOD_CTRL, NULL, 0, 0);
    bk_menu_bar_add_item_ex(plant, 104, S("Renew Soil"), NULL, 0, 0, NULL, 0, 0);
    bk_menu_bar_add_item_ex(plant, 105, S("Refresh"), S("F5"), 0, NULL, 0, 0);
    bk_menu_bar_finish(h);
}

static void testFindKeys(void) {
    uint64_t h = openWindow("Find keys");
    NSWindow *win = bk_slot_get(h)->window;
    [win makeFirstResponder:bk_slot_get(h)->canvas];
    bk_menu_bar_begin();
    (void)bk_menu_bar_add_standard_app_menu(S("Test"), 0, 1, 2);
    (void)bk_menu_bar_add_standard_edit_menu();
    uint32_t actions = bk_menu_bar_add_menu(S("Actions"));
    bk_menu_bar_add_item(actions, 201, S("Search"), S("f"), BK_MOD_CMD);
    bk_menu_bar_add_item_ex(actions, 202, S("Next"), S("g"), BK_MOD_CMD, NULL, 0, 0);
    bk_menu_bar_add_item_ex(actions, 203, S("Previous"), S("g"), BK_MOD_CMD | BK_MOD_SHIFT, NULL, 0, 0);
    bk_menu_bar_finish(h);
    (void)countEvents(h, 0);
    for (uint32_t i = 0; i < 3; i++) {
        NSEventModifierFlags mods = NSEventModifierFlagCommand | (i == 2 ? NSEventModifierFlagShift : 0);
        NSEvent *ev = keyEvent(win, i ? 5 : 3, i == 0 ? @"f" : i == 1 ? @"g" : @"G", mods);
        CHECK([NSApp.mainMenu performKeyEquivalent:ev] && countEvents(h, BK_EV_MENU_ACTION) == 1 &&
              g_last.a == 201 + i, "Find key %u did not reach its app command", i);
    }
    CHECK([findItem(NSApp.mainMenu, @"Find and Replace…").keyEquivalent isEqual:@"f"], "Option-Cmd-F lost its key");
    installMenus(h, 0);
    CHECK([findItem(NSApp.mainMenu, @"Find…").keyEquivalent isEqual:@"f"] &&
          [findItem(NSApp.mainMenu, @"Find Next").keyEquivalent isEqual:@"g"] &&
          [findItem(NSApp.mainMenu, @"Find Previous").keyEquivalent isEqual:@"g"], "Find keys not restored");
    PASS("Cmd+F, Cmd+G and Shift+Cmd+G reach the app and return to Edit when released");
    bk_window_destroy(h);
}

static void testMenus(void) {
    uint64_t h = openWindow("Menus");
    BkWindowSlot *slot = bk_slot_get(h);
    NSWindow *win = slot->window;
    syncToolbar(h);
    installMenus(h, 0);
    NSMenu *bar = NSApp.mainMenu;
    NSMenuItem *water = findItem(bar, @"Water"), *move = findItem(bar, @"Move"), *plant = findItem(bar, @"New Plant"), *rooms = findItem(bar, @"Rooms");
    id<NSMenuItemValidation> target = water.target;
    // Checks and greyed items go into the bar that is up
    int made = 0;
    for (uint32_t i = 0; i < 100; i++) { installMenus(h, i % 4); if (NSApp.mainMenu != bar) made++; }
    CHECK(made == 0 && water.state == NSControlStateValueOn && ![target validateMenuItem:water], "%d new menu bars for a new check, state %ld", made, (long)water.state);
    bk_menu_bar_add_item_ex(UINT32_MAX, 102, NULL, 0, NULL, 0, 0, NULL, 0, 0);
    bk_menu_bar_finish(h);
    CHECK(NSApp.mainMenu == bar && water.state == NSControlStateValueOff && [target validateMenuItem:water], "the flags alone");

    // Keys without Cmd are the text's while the user types
    [win makeFirstResponder:slot->canvas];
    CHECK([target validateMenuItem:water] && [target validateMenuItem:move], "a key is off on the page");
    pumpRunLoop(0.2); // the toolbar is laid out
    CHECK([slot->canvas focusToolbarSearch:YES], "no search field");
    NSTextView *editor = (NSTextView *)win.firstResponder;
    CHECK([editor isKindOfClass:NSTextView.class], "the search field has no keyboard: %@", win.firstResponder);
    CHECK(![target validateMenuItem:water] && ![target validateMenuItem:move] && [target validateMenuItem:plant] && [target validateMenuItem:rooms], "typing: j %d, ^A %d, Cmd+N %d, Cmd+2 %d",
          [target validateMenuItem:water], [target validateMenuItem:move], [target validateMenuItem:plant], [target validateMenuItem:rooms]);
    (void)countEvents(h, 0);
    (void)[bar performKeyEquivalent:keyEvent(win, 38, @"j", 0)];
    CHECK(countEvents(h, BK_EV_MENU_ACTION) == 0, "j went to the menu while typing");
    [win makeFirstResponder:slot->canvas];
    (void)[bar performKeyEquivalent:keyEvent(win, 38, @"j", 0)];
    CHECK(countEvents(h, BK_EV_MENU_ACTION) == 1 && g_last.a == 102, "j does nothing on the page");
    [slot->canvas setMarkedText:@"に" selectedRange:NSMakeRange(1, 0) replacementRange:NSMakeRange(NSNotFound, 0)];
    CHECK(![target validateMenuItem:water] && ![target validateMenuItem:move], "a key is on over marked text");
    [slot->canvas setMarkedText:@"" selectedRange:NSMakeRange(0, 0) replacementRange:NSMakeRange(NSNotFound, 0)];
    (void)countEvents(h, 0);
    CHECK([bar performKeyEquivalent:keyEvent(win, 19, @"2", NSEventModifierFlagCommand)] && countEvents(h, BK_EV_MENU_ACTION) == 1 &&
          g_last.a == BK_MENU_DESTINATIONS + 2, "Cmd+2 gave %x", g_last.a);

    // Cmd+F
    NSMenuItem *find = findItem(bar, @"Find…");
    CHECK([target validateMenuItem:find] && [bar performKeyEquivalent:keyEvent(win, 3, @"f", NSEventModifierFlagCommand)], "Cmd+F is off");
    CHECK([win.firstResponder isKindOfClass:NSTextView.class], "Cmd+F left the keyboard with %@", win.firstResponder);
    [win makeFirstResponder:slot->canvas];
    // Escape with the keyboard elsewhere in the window
    (void)countEvents(h, 0);
    [win cancelOperation:nil];
    CHECK(countEvents(h, BK_EV_IME_COMMAND) == 1 && g_last.a == BK_IME_CMD_ESCAPE, "Escape beside the page");
    PASS("menus: 100 changes of a check made 0 menu bars; j and ^A off while typing and over marked text, Cmd+N and Cmd+2 on; Cmd+F goes to the search");

    // The palette
    (void)countEvents(h, 0);
    double t0 = CACurrentMediaTime();
    CHECK([bar performKeyEquivalent:keyEvent(win, 40, @"k", NSEventModifierFlagCommand)] && g_palette, "Cmd+K opened nothing");
    double opened = (CACurrentMediaTime() - t0) * 1e3;
    BKMacPalettePanel *p = g_palette;
    CHECK(p.canBecomeKeyWindow && p.parentWindow == win && p.commands.count == 8, "%lu commands", (unsigned long)p.commands.count);
    NSTextView *typing = (NSTextView *)p.field.currentEditor;
    CHECK(typing && p.firstResponder == typing, "the palette's field has no keyboard");
    [typing insertText:@"new" replacementRange:NSMakeRange(NSNotFound, 0)];
    CHECK(p.shown.count == 2 && [p.shown[0].title isEqualToString:@"New Plant"] && [p.shown[1].title isEqualToString:@"Renew Soil"], "'new' shows %@", [p.shown valueForKey:@"title"]);
    // Text of an input method is not yet a query, and its Return, Escape and arrows are its own
    [typing setMarkedText:@"に" selectedRange:NSMakeRange(1, 0) replacementRange:NSMakeRange(NSNotFound, 0)];
    CHECK(typing.hasMarkedText && p.shown.count == 2, "marked text filtered the list");
    for (NSString *cmd in @[@"insertNewline:", @"cancelOperation:", @"moveDown:"]) {
        CHECK(![p control:p.field textView:typing doCommandBySelector:NSSelectorFromString(cmd)], "%@ over marked text", cmd);
    }
    CHECK(g_palette == p && p.table.selectedRow == 0 && countEvents(h, BK_EV_MENU_ACTION) == 0, "marked text ran a command");
    [typing setMarkedText:@"" selectedRange:NSMakeRange(0, 0) replacementRange:NSMakeRange(NSNotFound, 0)];
    [typing doCommandBySelector:@selector(moveDown:)];
    CHECK(p.table.selectedRow == 1, "Down went to %ld", (long)p.table.selectedRow);
    [typing doCommandBySelector:@selector(moveUp:)];
    [typing doCommandBySelector:@selector(moveDown:)];
    [typing doCommandBySelector:@selector(insertNewline:)];
    CHECK(!g_palette && !p.visible && countEvents(h, BK_EV_MENU_ACTION) == 1 && g_last.a == 104, "Return ran %u", g_last.a);
    // A destination, and Escape
    bk_palette_toggle(slot);
    p = g_palette;
    typing = (NSTextView *)p.field.currentEditor;
    [typing insertText:@"rms" replacementRange:NSMakeRange(NSNotFound, 0)];
    [typing doCommandBySelector:@selector(insertNewline:)];
    CHECK(countEvents(h, BK_EV_MENU_ACTION) == 1 && g_last.a == BK_MENU_DESTINATIONS + 2, "'rms' ran %x", g_last.a);
    bk_palette_toggle(slot);
    p = g_palette;
    typing = (NSTextView *)p.field.currentEditor;
    [typing insertText:@"zzz" replacementRange:NSMakeRange(NSNotFound, 0)];
    CHECK(p.shown.count == 0, "'zzz' found something");
    [typing doCommandBySelector:@selector(cancelOperation:)];
    CHECK(g_palette == p && p.field.stringValue.length == 0 && p.shown.count == 8, "the first Escape");
    [typing doCommandBySelector:@selector(cancelOperation:)];
    CHECK(!g_palette && countEvents(h, BK_EV_IME_COMMAND) == 0, "the second Escape");
    PASS("palette: opens in %.1f ms with 8 commands, runs a menu item and a destination, leaves marked text alone, Escape clears and then closes", opened);
    bk_palette_toggle(slot);
    bk_window_destroy(h);
    CHECK(!g_palette, "the palette outlived its window");
}

// ---------------------------------------------------------------- 4. files

@interface Drag : NSObject
@property (strong) NSPasteboard *draggingPasteboard;
@property NSPoint draggingLocation;
@property int resets;
@end
@implementation Drag
- (void)resetSpringLoading { self.resets++; }
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy; }
@end

static void syncSidebar(uint64_t h, uint32_t selected) {
    const char *strings = "PlantsRoomsOff";
    BkMacSidebarConfig cfg = {.flags = BK_MSBL_ENABLED | BK_MSBL_LIGHT_MODE | BK_MSBL_HAS_SELECTION, .selected_id = selected};
    BkMacSidebarItem items[3] = {
        {.item_id = 11, .kind = BK_MSBL_ITEM_ROW, .label_off = 0, .label_len = 6, .pad = 1},
        {.item_id = 12, .kind = BK_MSBL_ITEM_ROW, .label_off = 6, .label_len = 5, .pad = 1},
        {.item_id = 13, .kind = BK_MSBL_ITEM_ROW, .label_off = 11, .label_len = 3, .pad = 0},
    };
    bk_mac_sidebar_sync(h, &cfg, items, 3, NULL, 0, S(strings));
}

static void testDrops(void) {
    uint64_t h = openWindow("Drops");
    BkWindowSlot *slot = bk_slot_get(h);
    bkSyncStandardSplit(h, BK_MSPLIT_ENABLED | BK_MSPLIT_HAS_SIDEBAR | BK_MSPLIT_SIDEBAR_OPEN, 200.0f);
    pumpRunLoop(0.2);
    syncSidebar(h, 11);
    pumpRunLoop(0.2);
    BKMacHostedSidebarManager *side = [slot->canvas valueForKey:@"_sidebarMgr"];
    BKMacSourceListOutlineView *list = (BKMacSourceListOutlineView *)side.outlineView;
    CHECK(list.numberOfRows == 3 && [list.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL], "%ld rows", (long)list.numberOfRows);
    Drag *drag = [Drag new];
    NSPasteboard *pb = drag.draggingPasteboard = [NSPasteboard pasteboardWithUniqueName];
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    size_t bytes = 0;
    for (int i = 0; i < 100; i++) {
        NSString *path = [NSString stringWithFormat:@"/tmp/%03d 東京 %@.txt", i, [@"" stringByPaddingToLength:100 withString:@"long" startingAtIndex:0]];
        bytes += strlen(path.UTF8String);
        [urls addObject:[NSURL fileURLWithPath:path isDirectory:NO]];
    }
    CHECK([pb writeObjects:urls] && bytes > 8192, "%zu bytes of paths", bytes);
    NSPoint (^middle)(NSInteger) = ^(NSInteger row) {
        NSRect r = [list rectOfRow:row];
        return [list convertPoint:NSMakePoint(NSMidX(r), NSMidY(r)) toView:nil];
    };
    id info = drag;
    drag.draggingLocation = middle(2);
    CHECK([side outlineView:list validateDrop:info proposedItem:nil proposedChildIndex:0] == NSDragOperationNone, "a row that takes no files took them");
    // Held over a row, its page opens
    CHECK([list conformsToProtocol:@protocol(NSSpringLoadingDestination)], "no spring loading");
    for (NSString *sel in @[@"springLoadingEntered:", @"springLoadingUpdated:", @"springLoadingExited:", @"springLoadingActivated:draggingInfo:", @"springLoadingHighlightChanged:"]) {
        CHECK([list respondsToSelector:NSSelectorFromString(sel)], "no %@", sel);
    }
    [list springLoadingHighlightChanged:info];
    drag.draggingLocation = middle(0);
    CHECK([list springLoadingEntered:info] == NSSpringLoadingDisabled, "the row that is open already springs");
    drag.draggingLocation = middle(1);
    CHECK([list springLoadingUpdated:info] == NSSpringLoadingEnabled && drag.resets == 1 && [list springLoadingUpdated:info] == NSSpringLoadingEnabled && drag.resets == 1,
          "the wait began anew %d times", drag.resets);
    (void)countEvents(h, 0);
    [list springLoadingActivated:YES draggingInfo:info];
    BkMacSidebarPoll poll;
    CHECK(countEvents(h, BK_EV_HOSTED_NAV_ACTION) == 0, "a sidebar row counts as a toolbar button");
    bk_mac_sidebar_poll(h, &poll);
    CHECK((poll.flags & BK_MSBL_POLL_SELECTED) && poll.selected_id == 12, "spring loading opened %u", poll.selected_id);
    [list springLoadingExited:info];
    syncSidebar(h, 12);

    // Dropped on the other row: the app hears of the page first, and then of every file
    drag.draggingLocation = middle(0);
    CHECK([side outlineView:list validateDrop:info proposedItem:nil proposedChildIndex:3] == NSDragOperationCopy, "the row takes no files");
    (void)countEvents(h, 0);
    CHECK([side outlineView:list acceptDrop:info item:[list itemAtRow:0] childIndex:NSOutlineViewDropOnItemIndex], "the drop was refused");
    CHECK(countEvents(h, BK_EV_FILE_DROP) == 1 && g_last.a == 11 && g_last.b == 100 && g_last.text_len == 0, "the drop's event: row %u, %u files", g_last.a, g_last.b);
    CHECK(bk_dropped_paths_count(h) == 0, "files before their page");
    bk_mac_sidebar_poll(h, &poll);
    CHECK(poll.selected_id == 11 && countEvents(h, BK_EV_WAKE) >= 1, "the page of the drop");
    CHECK(bk_dropped_paths_count(h) == 100, "%u files wait", bk_dropped_paths_count(h));
    static uint8_t buf[65536];
    uint32_t got = bk_take_dropped_paths(h, buf, sizeof(buf));
    int whole = 0;
    for (uint32_t at = 0; at < got; at += (uint32_t)strlen((char *)buf + at) + 1, whole++) {
        CHECK([@((char *)buf + at) isEqualToString:urls[(NSUInteger)whole].path], "path %d is '%s'", whole, buf + at);
    }
    CHECK(whole == 100 && got == bytes + 100 && bk_dropped_paths_count(h) == 0, "%d files, %u bytes", whole, got);
    // More than one read holds: nothing is cut or lost
    [slot->canvas bkTakeFilePaths:[urls valueForKey:@"path"]];
    int reads = 0;
    for (whole = 0; bk_dropped_paths_count(h) > 0 && reads < 1000; reads++) {
        got = bk_take_dropped_paths(h, buf, 4096);
        for (uint32_t at = 0; at < got; at += (uint32_t)strlen((char *)buf + at) + 1, whole++) CHECK([@((char *)buf + at) isEqualToString:urls[(NSUInteger)whole].path], "read %d", reads);
    }
    CHECK(whole == 100 && reads > 1, "%d files in %d reads", whole, reads);
    PASS("drops: 100 files (%zu bytes of paths) on a sidebar row, all 100 whole and in order, in 1 read and in %d; spring loading opens the row; 0 toolbar actions", bytes, reads);
    [pb releaseGlobally];

    // A file dragged out is copied beside the main thread
    NSString *dir = NSTemporaryDirectory(), *from = [dir stringByAppendingPathComponent:@"p4 promise.txt"], *to = [dir stringByAppendingPathComponent:@"p4 kept.txt"];
    [@"kept" writeToFile:from atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [NSFileManager.defaultManager removeItemAtPath:to error:NULL];
    BKFilePromise *promise = [BKFilePromise promiseOf:[NSURL fileURLWithPath:from]];
    CHECK([[promise writableTypesForPasteboard:NSPasteboard.generalPasteboard] containsObject:NSPasteboardTypeFileURL] && [promise.fileType isEqualToString:@"public.plain-text"], "the promise is %@", promise.fileType);
    NSOperationQueue *queue = [promise operationQueueForFilePromiseProvider:promise];
    CHECK(queue && queue != NSOperationQueue.mainQueue, "promises are kept on the main thread");
    __block BOOL onMain = YES;
    __block NSError *failed = nil;
    [queue addOperationWithBlock:^{
        onMain = NSThread.isMainThread;
        [promise filePromiseProvider:promise writePromiseToURL:[NSURL fileURLWithPath:to] completionHandler:^(NSError *e) { failed = e; }];
    }];
    [queue waitUntilAllOperationsAreFinished];
    CHECK(!onMain && !failed && [[NSString stringWithContentsOfFile:to encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"kept"], "the promise: %@", failed);
    CHECK(![BKFilePromise promiseOf:[NSURL fileURLWithPath:@"/no/such file"]], "a promise of nothing");
    [NSFileManager.defaultManager removeItemAtPath:to error:NULL];
    [NSFileManager.defaultManager removeItemAtPath:from error:NULL];
    PASS("a file dragged out: kept on '%s', not on the main thread", queue.name.UTF8String);
    bk_window_destroy(h);
}

// ---------------------------------------------------------------- 4 and 5. Quick Look and VoiceOver

static void setNodes(uint64_t h) {
    const char *names = "GardenFernRose is wiltedOpen roomIvy";
    BkAxNode n[5];
    memset(n, 0, sizeof(n));
    uint32_t len[5] = {6, 4, 14, 9, 3}, role[5] = {16, 15, 13, 1, 15};
    for (uint32_t i = 0, off = 0; i < 5; off += len[i], i++) {
        n[i] = (BkAxNode){.x = 20, .y = 60 + 30 * (float)i, .w = 300, .h = 28, .id = i + 1, .role = role[i], .label_off = off, .label_len = len[i]};
    }
    n[1].flags = BK_AX_FLAG_SELECTED;
    bk_set_a11y_nodes(h, n, 5, S(names));
}
/// As the runtime does: a menu with a negative width.
static void sendNotes(uint64_t h, const char *file) {
    char strings[1200];
    int n = snprintf(strings, sizeof(strings), "WaterDelete%s", file);
    BkContextMenuItem items[] = {
        {.item_id = 4, .flags = BK_AX_NOTE_LINK}, {.item_id = 3, .flags = BK_AX_NOTE_ERROR},
        {.item_id = 2, .flags = BK_AX_NOTE_FILE, .title_off = 11, .title_len = (uint32_t)n - 11},
        {.item_id = 2, .flags = BK_AX_NOTE_ROW}, {.item_id = 501, .title_len = 5}, {.item_id = 502, .title_off = 5, .title_len = 6},
    };
    bk_context_menu_show_from(h, 0, 0, -1, 0, items, 6, (const uint8_t *)strings, (size_t)n);
}

static void testVoiceOver(void) {
    uint64_t h = openWindow("VoiceOver");
    BkWindowSlot *slot = bk_slot_get(h);
    BKCanvasView *canvas = slot->canvas;
    setNodes(h);
    NSArray<NSAccessibilityCustomRotor *> *rotors;
    @autoreleasepool { rotors = canvas.accessibilityCustomRotors; }
    CHECK(rotors.count == 1 && rotors[0].type == NSAccessibilityCustomRotorTypeHeading, "%lu rotors without links and errors", (unsigned long)rotors.count);
    sendNotes(h, "");
    @autoreleasepool { rotors = canvas.accessibilityCustomRotors; }
    CHECK(rotors.count == 3, "%lu rotors", (unsigned long)rotors.count);
    NSString *want[3] = {@"Garden", @"Open room", @"Rose is wilted"};
    for (NSUInteger i = 0; i < 3; i++) {
        NSAccessibilityCustomRotorItemResult *found;
        @autoreleasepool {
            NSAccessibilityCustomRotorSearchParameters *q = [NSAccessibilityCustomRotorSearchParameters new];
            q.searchDirection = NSAccessibilityCustomRotorSearchDirectionNext;
            found = [rotors[i].itemSearchDelegate rotor:rotors[i] resultForSearchParameters:q];
        }
        // The page is drawn again before VoiceOver goes there
        for (int k = 0; k < 3; k++) @autoreleasepool { setNodes(h); (void)canvas.accessibilityChildren; }
        id<NSAccessibilityElement> el = found.targetElement;
        CHECK(el && [((id)el) isKindOfClass:BKAxElement.class] && [((BKAxElement *)el).accessibilityLabel isEqualToString:want[i]] && !NSIsEmptyRect(((BKAxElement *)el).accessibilityFrame),
              "rotor %lu leads to %@", (unsigned long)i, el);
        NSAccessibilityCustomRotorSearchParameters *q = [NSAccessibilityCustomRotorSearchParameters new];
        q.searchDirection = NSAccessibilityCustomRotorSearchDirectionNext;
        q.currentItem = found;
        CHECK(![rotors[i].itemSearchDelegate rotor:rotors[i] resultForSearchParameters:q], "rotor %lu finds a second one", (unsigned long)i);
        if (i == 1) CHECK([((BKAxElement *)el).accessibilityRole isEqualToString:NSAccessibilityLinkRole], "the link is a %@", ((BKAxElement *)el).accessibilityRole);
    }
    BKAxElement *fern = canvas.accessibilityChildren[1];
    CHECK([[fern.accessibilityCustomActions valueForKey:@"name"] isEqualToArray:(@[@"Water", @"Delete"])], "a row's actions: %@", [fern.accessibilityCustomActions valueForKey:@"name"]);
    (void)countEvents(h, 0);
    CHECK(fern.accessibilityCustomActions[1].handler() && countEvents(h, BK_EV_MENU_ACTION) == 1 && g_last.a == 502, "Delete gave %u", g_last.a);
    PASS("VoiceOver: headings, links and errors, each with a live element after 3 more frames; a row has Water and Delete; notes of %zu bytes beside nodes of %zu",
         sizeof(BkAxNote), sizeof(BkAxNode));

    // Quick Look
    CHECK(g_quickLookLoads == 0 && !bk_quick_look_open_panel(), "BloodKit loaded QuickLookUI at launch");
    [slot->window makeFirstResponder:canvas];
    (void)countEvents(h, 0);
    [canvas keyDown:keyEvent(slot->window, 49, @" ", 0)];
    CHECK(g_quickLookLoads == 0 && countEvents(h, BK_EV_KEY_DOWN) == 1, "Space without a file is not the app's");
    NSString *file = [NSTemporaryDirectory() stringByAppendingPathComponent:@"p4 look.txt"];
    [@"look" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    sendNotes(h, file.UTF8String);
    double t0 = CACurrentMediaTime();
    [canvas keyDown:keyEvent(slot->window, 49, @" ", 0)];
    double took = (CACurrentMediaTime() - t0) * 1e3;
    CHECK(g_quickLookLoads == 1 && quickLookIsLoaded() && bk_quick_look_open_panel() && countEvents(h, BK_EV_KEY_DOWN) == 0, "Space with a file: %d loads", g_quickLookLoads);
    CHECK([canvas acceptsPreviewPanelControl:nil] && [canvas numberOfPreviewItemsInPreviewPanel:nil] == 1 &&
          [[[canvas previewPanel:nil previewItemAtIndex:0] path] isEqualToString:file.stringByStandardizingPath], "the panel shows %@", [canvas previewPanel:nil previewItemAtIndex:0]);
    CHECK(!NSIsEmptyRect([canvas previewPanel:nil sourceFrameOnScreenForPreviewItem:[canvas previewPanel:nil previewItemAtIndex:0]]), "it comes out of nowhere");
    id<BKQuickLookPanel> panel = bk_quick_look_open_panel();
    [panel orderOut:nil];
    [NSFileManager.defaultManager removeItemAtPath:file error:NULL];
    bk_window_destroy(h);
    CHECK(panel.dataSource == nil || panel.dataSource != (id)canvas, "the panel asks a window that is gone");
    PASS("Quick Look: not linked, 0 loads at launch and by Space without a file, 1 by the first Space on one (%.0f ms with the panel)", took);
}

static void testFields(void) {
    uint64_t h = openWindow("Fields");
    BkNativeTextField f;
    memset(&f, 0, sizeof(f));
    f.field_id = 1; f.flags = BK_NTF_PLAIN; f.x = f.clip_x = 20; f.y = f.clip_y = 60; f.w = f.clip_w = 200; f.h = f.clip_h = 28; f.font_size_pt = 13; f.text_a = 1; f.text_len = 4;
    bk_native_text_sync(h, &f, 1, NULL, 0, S("Fern"));
    BKMacHostedTextEntry *e = ((NSDictionary *)[bk_slot_get(h)->canvas valueForKey:@"_hostedTexts"])[@1];
    CHECK(e.field && !e.field.bezeled && e.field.focusRingType != NSFocusRingTypeNone, "a plain field shows no focus ring");
    PASS("a plain field in a form has AppKit's focus ring");
    bk_window_destroy(h);
}

int main(void) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        setenv("BK_DEV_WARN", "0", 1);
        CHECK(!quickLookIsLoaded(), "the program links QuickLookUI");
        class_addMethod([BKWindow class], @selector(styleMask), (IMP)styleOf, "Q@:");
        class_addMethod([BKWindow class], @selector(contentLayoutRect), (IMP)layoutRectOf, "{CGRect={CGPoint=dd}{CGSize=dd}}@:");
        class_addMethod([BKWindow class], @selector(backingScaleFactor), (IMP)scaleOf, "d@:");
        testFullScreen();
        testScorer();
        testFindKeys();
        testMenus();
        testDrops();
        testFields();
        testVoiceOver();
        puts("R4P4_HOST_PASS");
        fflush(stdout);
        _exit(0);
    }
}
OBJC
    xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions -I"$BLOODKIT_DIR/mac" -I"$ROOT/scripts" \
        "$TMP_DIR/host.m" "$BLOODKIT_DIR/mac/bloodkit_metal.m" "$BLOODKIT_DIR/mac/bloodkit_audio.m" "$BLOODKIT_DIR/mac/bloodkit_net.m" \
        -framework Cocoa -framework Carbon -framework Metal -framework QuartzCore -framework CoreText -framework CoreGraphics -framework CoreImage \
        -framework CoreVideo -framework IOSurface -framework AVFoundation -framework AudioToolbox -framework UniformTypeIdentifiers \
        -framework UserNotifications -framework ImageIO -framework CoreMedia -framework MediaPlayer -framework Security \
        -framework LocalAuthentication -o "$TMP_DIR/host" || return 1
    limited 60 "$TMP_DIR/host" > "$TMP_DIR/host.log" 2>&1 || true
    said "$TMP_DIR/host.log" R4P4_HOST_PASS
}

# limited SECONDS COMMAND...: ends a test that hangs
limited() {
    local secs="$1" pid guard rc=0
    shift
    "$@" & pid=$!
    ( sleep "$secs"; kill -9 "$pid" ) >/dev/null 2>&1 & guard=$!
    wait "$pid" || rc=$?
    { pkill -P "$guard"; kill "$guard"; } >/dev/null 2>&1 || true
    return $rc
}

# said LOG WORD: shows what a test printed, and fails unless it got to the end
said() {
    grep -E '^ok |FAIL|^    the app says' "$1" || true
    grep -q "$2" "$1" && return 0
    tail -20 "$1"
    return 1
}

app_test() {
    "$ROOT/scripts/new-app.sh" PowerLab "$BUNDLE" "$TMP_DIR/app" >/dev/null || return 1
    rm -f "$TMP_DIR/app/power_lab/src/tests.blood"
cat > "$TMP_DIR/app/power_lab/src/state.blood" <<'EOF'
namespace power_lab

pub struct Data { pub started: bool }
pub struct Win {
    pub tab: str
    pub selected: bloodkit.SelectionSet
    pub path: bloodkit.NavPath
    pub sort_col: str
    pub sort_asc: bool
    pub water: u64
    pub files: u64
    pub bytes: u64
    pub files_at: str
    pub look: bool
    pub note: str
}
pub enum Msg { Pick(str), Water, Open(str), Look, Drop(str) }
pub fn init_data() -> Data { Data { started: true } }
pub fn init_win() -> Win {
    Win {
        tab: "plants", selected: bloodkit.SelectionSet.new(), path: bloodkit.NavPath.new(), sort_col: "", sort_asc: true,
        water: 0u64, files: 0u64, bytes: 0u64, files_at: "", look: false, note: "",
    }
}

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .Pick(id) => win.selected.set_single(id),
        .Water => { win.water = win.water + 1u64 }
        .Open(id) => win.path.push(id, "Room"),
        .Look => { win.look = true }
        .Drop(path) => {
            win.files = win.files + 1u64
            win.bytes = win.bytes + path.len()
            win.files_at = win.tab.clone()
        }
    }
}
EOF
cat > "$TMP_DIR/app/power_lab/src/draw.blood" <<'EOF'
namespace power_lab

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    // What the test reads
    app.title("Power Lab")
    app.subtitle("${win.tab} sel=${win.selected.count()} depth=${win.path.depth()} water=${win.water} files=${win.files} bytes=${win.bytes} at=${win.files_at} sort=${win.sort_col}")
    app.active_destination(mut win.tab)
    app.nav_path(mut win.path)
    app.on_file_drop { path => .Drop(path.clone()) }
    app.menu("Plant") { m => m.item("Water", "j", 0u32, true, .Water) }
    app.destination("plants", "Plants", "leaf") { d =>
        d.collection("plants", 8u64) { c =>
            c.column("Name", 200.0, 100.0)
            c.column("Water", 120.0, 60.0)
            c.column("Light", 120.0, 60.0)
            c.sort(mut win.sort_col, mut win.sort_asc)
            c.with_selection(mut win.selected) { c => c.rows { r =>
                r.id("plant_${r.index}")
                r.title("Plant ${r.index}")
                r.cell("Water", "Every day")
                r.cell("Light", "Shade")
                r.context_action("Water Now", "drop", .Plain, .Water)
            } }
        }
    }
    app.destination("rooms", "Rooms", "house") { d =>
        d.collection("rooms", 3u64) { c => c.rows { r =>
            if r.index == 2u64 {
                r.id("/etc/hosts") // a file, for Quick Look
                r.title("Hosts")
                r.selected(win.look)
                r.on_tap(.Look)
            } else {
                r.id("room_${r.index}")
                r.title("Room ${r.index}")
                r.on_tap(.Open("room_${r.index}"))
            }
        } }
        if !win.path.is_empty() { d.pushed_page(win.path.top_id(), win.path.top_title()) { p =>
            p.form { f => f.section("Care") { s =>
                s.link_row("more", "All plants", "", "leaf", .Water)
                s.text_field("note", "Note", mut win.note, "")
                s.field_error("note", "A note is needed")
            } }
        } }
    }
}
EOF
cat > "$TMP_DIR/driver.m" <<'OBJC'
// Runs in the app and does what a hand would, from a thread of its own, so that the app's loop goes on as ever. The window's subtitle says what the app has heard.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <mach-o/dyld.h>
#include <stdatomic.h>
#include <unistd.h>

#define CHECK(cond, fmt, ...) do { if (!(cond)) { printf("R4P4_MAC_FAIL (app, line %d): " fmt "\n    the app says: %s\n", __LINE__, ##__VA_ARGS__, title().UTF8String); _exit(1); } } while (0)
#define PASS(fmt, ...) printf("ok  " fmt "\n", ##__VA_ARGS__)

static NSWindow *win;
static NSView *canvas;
static _Atomic uint64_t g_frames;
static void on(dispatch_block_t act) { dispatch_sync(dispatch_get_main_queue(), ^{ @autoreleasepool { act(); } }); }
static BOOL ask(BOOL (^what)(void)) { __block BOOL yes = NO; on(^{ yes = what(); }); return yes; }
static NSString *title(void) { __block NSString *t; on(^{ t = win.subtitle; }); return t; }
static NSString *says(NSString *key) {
    for (NSString *w in [title() componentsSeparatedByString:@" "]) if ([w hasPrefix:[key stringByAppendingString:@"="]]) return [w substringFromIndex:key.length + 1];
    return @"";
}
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }
static BOOL waitUntil(BOOL (^ok)(void)) {
    for (int i = 0; i < 100; i++) { if (ok()) return YES; rest(0.03); }
    return ok();
}
static NSView *viewOf(NSView *v, NSString *cls) {
    if ([v isKindOfClass:NSClassFromString(cls)]) return v;
    for (NSView *c in v.subviews) { NSView *f = viewOf(c, cls); if (f) return f; }
    return nil;
}
/// What VoiceOver finds under that name, in the canvas's own points.
static NSRect place(NSString *label) {
    __block NSRect r = NSZeroRect;
    on(^{
        for (id<NSAccessibility> e in canvas.accessibilityChildren) {
            if ([e.accessibilityLabel isEqualToString:label]) { r = [canvas convertRect:[win convertRectFromScreen:e.accessibilityFrame] fromView:nil]; return; }
        }
    });
    return r;
}
static NSEvent *mouse(NSEventType type, NSPoint at, NSEventModifierFlags mods) {
    return [NSEvent mouseEventWithType:type location:[canvas convertPoint:at toView:nil] modifierFlags:mods timestamp:NSProcessInfo.processInfo.systemUptime
                          windowNumber:win.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
}
static void drag(NSPoint from, NSPoint to, NSEventModifierFlags mods) {
    on(^{ [canvas mouseDown:mouse(NSEventTypeLeftMouseDown, from, mods)]; });
    rest(0.03);
    for (int i = 1; i <= 8; i++) {
        on(^{ [canvas mouseDragged:mouse(NSEventTypeLeftMouseDragged, NSMakePoint(from.x + (to.x - from.x) * i / 8, from.y + (to.y - from.y) * i / 8), mods)]; });
        rest(0.02);
    }
    on(^{ [canvas mouseUp:mouse(NSEventTypeLeftMouseUp, to, mods)]; });
    rest(0.15);
}
static void click(NSPoint at) {
    on(^{ [canvas mouseDown:mouse(NSEventTypeLeftMouseDown, at, 0)]; });
    rest(0.05);
    on(^{ [canvas mouseUp:mouse(NSEventTypeLeftMouseUp, at, 0)]; });
}
/// A key as the menu bar gets it, before any view.
static BOOL press(unsigned short code, NSString *chars, NSEventModifierFlags mods);
static NSEvent *key(unsigned short code, NSString *chars, NSEventModifierFlags mods) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods timestamp:NSProcessInfo.processInfo.systemUptime
                        windowNumber:win.windowNumber context:nil characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code];
}
static BOOL press(unsigned short code, NSString *chars, NSEventModifierFlags mods) { return ask(^{ return [NSApp.mainMenu performKeyEquivalent:key(code, chars, mods)]; }); }
/// The lines the table keeps in the app's defaults: name, width, shows, sized by the user.
static NSString *tableKey(void) {
    for (NSString *k in NSUserDefaults.standardUserDefaults.dictionaryRepresentation) if ([k hasPrefix:@"__bk_tbl_"]) return k;
    return @"";
}
static NSString *kept(void) { return [NSUserDefaults.standardUserDefaults stringForKey:tableKey()] ?: @""; }
static double keptWidth(NSString *name) {
    for (NSString *l in [kept() componentsSeparatedByString:@"\n"]) {
        NSArray<NSString *> *f = [l componentsSeparatedByString:@"\t"];
        if (f.count == 4 && [f[0] isEqualToString:name]) return f[1].doubleValue;
    }
    return -1;
}
static NSMenu *headerMenu(void) {
    NSRect r = place(@"Name");
    __block NSMenu *m;
    on(^{ m = [canvas menuForEvent:mouse(NSEventTypeRightMouseDown, NSMakePoint(NSMidX(r), NSMidY(r)), 0)]; });
    return m;
}
static BOOL choose(NSMenu *menu, NSString *name) {
    NSMenuItem *i = [menu itemWithTitle:name];
    return i && ask(^{ return [NSApp sendAction:i.action to:i.target from:i]; });
}

@interface Drag : NSObject
@property (strong) NSPasteboard *draggingPasteboard;
@property NSPoint draggingLocation;
@end
@implementation Drag
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy; }
@end

static void table(void) {
    CHECK(waitUntil(^{ return (BOOL)(place(@"Water").size.width > 0); }), "no table");
    NSRect water = place(@"Water"), light = place(@"Light"), name = place(@"Name");
    CHECK(name.origin.x < water.origin.x && water.origin.x < light.origin.x, "the columns are at %.0f, %.0f and %.0f", name.origin.x, water.origin.x, light.origin.x);
    // The divider at the right of Water
    CGFloat y = NSMidY(water);
    drag(NSMakePoint(light.origin.x, y), NSMakePoint(light.origin.x - 40, y), 0);
    double was = water.size.width;
    CHECK(waitUntil(^{ return (BOOL)(fabs(place(@"Water").size.width - (was - 40)) < 1.5); }), "Water is %.1f wide, and was %.1f", place(@"Water").size.width, was);
    double wide = keptWidth(@"Water");
    CHECK(fabs(wide - place(@"Water").size.width) < 1.5, "the defaults have %.0f: %s", wide, kept().UTF8String);
    CHECK([says(@"sort") length] == 0, "sizing a column sorted the table");
    PASS("table: dragging a divider makes a column %.0f wide instead of %.0f, and the defaults keep it", wide, was);

    water = place(@"Water"); light = place(@"Light");
    drag(NSMakePoint(NSMidX(light), y), NSMakePoint(water.origin.x + 8, y), 0);
    CHECK(waitUntil(^{ return (BOOL)(place(@"Light").origin.x < place(@"Water").origin.x); }), "Light is still right of Water");
    CHECK([kept() rangeOfString:@"\nLight"].location < [kept() rangeOfString:@"\nWater"].location && [says(@"sort") length] == 0, "the defaults have %s", kept().UTF8String);
    PASS("table: dragging a title moves its column (Name, Light, Water), without sorting");

    NSMenu *menu = headerMenu();
    CHECK(menu && [menu itemWithTitle:@"Water"].state == NSControlStateValueOn && [menu itemWithTitle:@"Reset Columns"], "the header's menu has %s",
          [[menu.itemArray valueForKey:@"title"] description].UTF8String);
    CHECK(choose(menu, @"Water") && waitUntil(^{ return (BOOL)NSIsEmptyRect(place(@"Water")); }), "Water still shows");
    menu = headerMenu();
    CHECK([menu itemWithTitle:@"Water"].state == NSControlStateValueOff && choose(menu, @"Water") && waitUntil(^{ return (BOOL)!NSIsEmptyRect(place(@"Water")); }), "Water does not come back");
    CHECK(choose(headerMenu(), @"Reset Columns") && waitUntil(^{ return (BOOL)(place(@"Water").origin.x < place(@"Light").origin.x && fabs(place(@"Water").size.width - was) < 1.5); }),
          "Reset Columns left Water at %.0f, %.0f wide", place(@"Water").origin.x, place(@"Water").size.width);
    PASS("table: the header's menu hides a column, brings it back, and resets them all");

    // A press that does not move is still a click
    click(NSMakePoint(NSMidX(water), y));
    CHECK(waitUntil(^{ return (BOOL)([says(@"sort") length] > 0); }), "a click on a title does not sort");

    // A rubber band from below the last row up to the third
    NSRect last = place(@"Plant 7, Every day, Shade"), third = place(@"Plant 2, Every day, Shade");
    CHECK(last.size.height > 0 && third.size.height > 0 && NSMaxY(last) + 40 < canvas.bounds.size.height, "no room below the rows: %.0f of %.0f", NSMaxY(last), canvas.bounds.size.height);
    drag(NSMakePoint(NSMinX(last) + 300, NSMaxY(last) + 30), NSMakePoint(NSMinX(last) + 60, NSMidY(third)), 0);
    CHECK(waitUntil(^{ return [says(@"sel") isEqualToString:@"6"]; }), "the rubber band selects other than 6 rows");
    drag(NSMakePoint(NSMinX(last) + 300, NSMaxY(last) + 30), NSMakePoint(NSMinX(last) + 60, NSMidY(last)), 0);
    CHECK(waitUntil(^{ return [says(@"sel") isEqualToString:@"1"]; }), "a second rubber band adds to the first");
    PASS("table: a click on a title sorts; a rubber band over rows 3 to 8 selects 6, and the next one starts anew");
}

static void keys(void) {
    CHECK(press(19, @"2", NSEventModifierFlagCommand) && waitUntil(^{ return [title() hasPrefix:@"rooms"]; }), "Cmd+2");
    CHECK(press(18, @"1", NSEventModifierFlagCommand) && waitUntil(^{ return [title() hasPrefix:@"plants"]; }), "Cmd+1");
    // The palette: a destination, and an item of the app's menu
    __block NSPanel *panel = nil;
    BOOL (^opens)(void) = ^{
        return ask(^{
            for (NSWindow *w in win.childWindows) if ([w isKindOfClass:NSClassFromString(@"BKMacPalettePanel")] && w.visible) { panel = (NSPanel *)w; return YES; }
            return NO;
        });
    };
    NSArray *want = @[@[@"roo", @"rooms"], @[@"wat", @"water=1"]];
    for (int i = 0; i < 2; i++) {
        CHECK(press(40, @"k", NSEventModifierFlagCommand) && waitUntil(opens), "Cmd+K opens nothing");
        CHECK(ask(^{ return [panel.firstResponder isKindOfClass:NSTextView.class]; }), "nobody types in the palette");
        on(^{ [(NSTextView *)panel.firstResponder insertText:want[i][0] replacementRange:NSMakeRange(NSNotFound, 0)]; });
        rest(0.1);
        on(^{ [(NSTextView *)panel.firstResponder doCommandBySelector:@selector(insertNewline:)]; });
        CHECK(waitUntil(^{ return [title() containsString:want[i][1]]; }) && ask(^{ return (BOOL)(win.childWindows.count == 0); }), "the palette did not run '%s'", [want[i][0] UTF8String]);
    }
    PASS("keys: Cmd+2 and Cmd+1 switch the page, and the palette runs a page and a menu item");

    // Escape goes back from a pushed page
    NSRect room = place(@"Room 1");
    CHECK(room.size.height > 0, "no rooms");
    click(NSMakePoint(NSMidX(room), NSMidY(room)));
    CHECK(waitUntil(^{ return [says(@"depth") isEqualToString:@"1"]; }), "the room does not open");
    // What VoiceOver's rotors find on that page
    CHECK(waitUntil(^{ return ask(^{ return (BOOL)(canvas.accessibilityCustomRotors.count == 3); }); }), "%lu rotors", (unsigned long)canvas.accessibilityCustomRotors.count);
    __block NSString *found = @"";
    on(^{
        for (NSAccessibilityCustomRotor *r in canvas.accessibilityCustomRotors) {
            NSAccessibilityCustomRotorSearchParameters *q = [NSAccessibilityCustomRotorSearchParameters new];
            q.searchDirection = NSAccessibilityCustomRotorSearchDirectionNext;
            id<NSAccessibility> el = (id)[r.itemSearchDelegate rotor:r resultForSearchParameters:q].targetElement;
            found = [found stringByAppendingFormat:@"%@ > ", el.accessibilityLabel];
        }
    });
    CHECK([found hasPrefix:@"Care > All plants"] && [found containsString:@"A note is needed"], "the rotors find %s", found.UTF8String);
    PASS("VoiceOver: the rotors for headings, links and errors find '%s'", [found substringToIndex:found.length - 3].UTF8String);
    on(^{ [win makeFirstResponder:canvas]; [canvas keyDown:key(53, @"\x1b", 0)]; });
    CHECK(waitUntil(^{ return [says(@"depth") isEqualToString:@"0"]; }), "Escape does not go back");
    PASS("keys: Escape pops a pushed page off the NavPath");
}

static BOOL looks(void) {
    Class panels = NSClassFromString(@"QLPreviewPanel");
    return panels && [[panels valueForKey:@"sharedPreviewPanelExists"] boolValue];
}
/// A file row, and Space.
static void quickLook(void) {
    CHECK(!ask(^{ return looks(); }), "Quick Look is there before anyone asked");
    NSRect r = place(@"Hosts");
    click(NSMakePoint(NSMidX(r), NSMidY(r)));
    rest(0.3);
    on(^{
        [win makeFirstResponder:canvas];
        [canvas keyDown:key(49, @" ", 0)];
        if (looks()) [(NSPanel *)[NSClassFromString(@"QLPreviewPanel") valueForKey:@"sharedPreviewPanel"] orderOut:nil];
    });
    CHECK(ask(^{ return looks(); }), "Space on a file does not open Quick Look");
    PASS("files: Space on a row that is a file opens Quick Look, and nothing of it is there before");
}

static size_t dropOnPlants(void) {
    __block size_t bytes = 0;
    __block NSString *wrong = nil;
    on(^{
    NSOutlineView *side = (NSOutlineView *)viewOf(win.contentView, @"BKMacSourceListOutlineView");
    Drag *d = [Drag new];
    NSPasteboard *pb = d.draggingPasteboard = [NSPasteboard pasteboardWithUniqueName];
    NSMutableArray *urls = [NSMutableArray array];
    for (int i = 0; i < 100; i++) {
        NSString *p = [NSString stringWithFormat:@"/tmp/%03d-%@.txt", i, [@"" stringByPaddingToLength:100 withString:@"long" startingAtIndex:0]];
        bytes += strlen(p.UTF8String);
        [urls addObject:[NSURL fileURLWithPath:p isDirectory:NO]];
    }
    [pb writeObjects:urls];
    NSInteger row = -1;
    for (NSInteger i = 0; i < side.numberOfRows; i++) {
        NSTableCellView *cell = [side viewAtColumn:0 row:i makeIfNecessary:YES];
        if ([[cell accessibilityLabel] containsString:@"Plants"] || [cell.textField.stringValue isEqualToString:@"Plants"]) row = i;
    }
    if (row < 0) { wrong = @"no Plants in the sidebar"; return; }
    NSRect r = [side rectOfRow:row];
    d.draggingLocation = [side convertPoint:NSMakePoint(NSMidX(r), NSMidY(r)) toView:nil];
    id<NSOutlineViewDataSource> source = side.dataSource;
    if ([source outlineView:side validateDrop:(id)d proposedItem:nil proposedChildIndex:0] != NSDragOperationCopy) wrong = @"the sidebar refuses files";
    else if (![source outlineView:side acceptDrop:(id)d item:[side itemAtRow:row] childIndex:NSOutlineViewDropOnItemIndex]) wrong = @"the sidebar refuses the drop";
    [pb releaseGlobally];
    });
    CHECK(!wrong, "%s", wrong.UTF8String);
    return bytes;
}

static void files(void) {
    CHECK([title() hasPrefix:@"rooms"], "the drop is on the page that is open already");
    size_t bytes = dropOnPlants();
    CHECK(waitUntil(^{ return [says(@"files") isEqualToString:@"100"]; }), "not 100 files");
    CHECK([says(@"bytes") longLongValue] == (long long)bytes && [says(@"at") isEqualToString:@"plants"], "%zu bytes were dropped on Plants", bytes);
    PASS("files: 100 of them (%zu bytes of paths) dropped on Plants from another page: the app is on Plants and has all 100", bytes);
}

/// The first launch leaves a column at another width, and the second finds it so.
static void relaunch(BOOL again) {
    CHECK(waitUntil(^{ return (BOOL)(place(@"Water").size.width > 0); }), "no table");
    if (!again) {
        __block id<NSAccessibility> row = nil;
        on(^{ row = canvas.accessibilityChildren.firstObject; });
        CHECK(ask(^{ return row.accessibilityCustomActions.firstObject.handler(); }) && waitUntil(^{ return [says(@"water") isEqualToString:@"2"]; }), "a row's action does nothing");
        PASS("VoiceOver: a row's action (%s) reaches the app", row.accessibilityCustomActions.firstObject.name.UTF8String);
        NSRect light = place(@"Light");
        drag(NSMakePoint(light.origin.x, NSMidY(light)), NSMakePoint(light.origin.x - 35, NSMidY(light)), 0);
        on(^{ [NSUserDefaults.standardUserDefaults synchronize]; });
    }
    CHECK(waitUntil(^{ return (BOOL)(fabs(place(@"Water").size.width - 85) < 1.5); }), "Water is %.1f wide, not 85", place(@"Water").size.width);
    if (again) PASS("table: after another launch the column is as wide as the user left it (85)");
}

static void idle(void) {
    // At rest once nothing has been drawn for two seconds; allow one extra 5 s
    // window if a single deferred macOS system flush fires during the first one.
    uint64_t from = 0;
    uint64_t stray = 1;
    for (int attempt = 0; attempt < 2 && stray != 0; attempt++) {
        uint64_t was = atomic_load(&g_frames);
        for (int i = 0, still = 0; i < 200 && still < 20; i++) {
            rest(0.1);
            uint64_t now = atomic_load(&g_frames);
            still = now == was ? still + 1 : 0;
            was = now;
        }
        from = atomic_load(&g_frames);
        CHECK(from > 0, "the test counts no frames");
        rest(5);
        stray = atomic_load(&g_frames) - from;
        if (stray > 1) break;
    }
    CHECK(stray == 0, "%llu frames in 5 s at rest", stray);
    PASS("at rest: 0 frames in 5 s (0 Hz), after %llu", from);
}

static void go(void) {
    setbuf(stdout, NULL);
    CHECK(waitUntil(^{ return ask(^{
        for (NSWindow *w in NSApp.windows) if ([w isKindOfClass:NSClassFromString(@"BKWindow")] && w.visible) { win = w; canvas = viewOf(w.contentView, @"BKCanvasView"); return (BOOL)(canvas != nil); }
        return NO;
    }); }), "no window");
    on(^{ [win setContentSize:NSMakeSize(1000, 700)]; });
    rest(0.5);
    if (getenv("P4_AGAIN")) { relaunch(YES); puts("R4P4_APP_PASS"); _exit(0); }
    table();
    keys();
    quickLook();
    files();
    relaunch(NO);
    idle();
    puts("R4P4_APP_PASS");
    _exit(0);
}

/// Whatever lies over the window: a hand only reaches one that shows.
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
    (cd "$TMP_DIR/app" && ./scripts/build-mac.sh --app power_lab --name PowerLab --bundle-id "$BUNDLE") > "$TMP_DIR/build.log" 2>&1 \
        || { cat "$TMP_DIR/build.log"; return 1; }
    mac_driver_compile "$TMP_DIR/driver.m" "$TMP_DIR/driver.dylib" -framework QuartzCore || return 1
    local bin="$TMP_DIR/app/build/PowerLab.app/Contents/MacOS/PowerLab"
    if otool -L "$bin" | grep -q QuickLookUI; then echo "R4P4_MAC_FAIL: the app links QuickLookUI"; return 1; fi
    limited 60 env DYLD_INSERT_LIBRARIES="$TMP_DIR/driver.dylib" "$bin" --bk-background -NSQuitAlwaysKeepsWindows NO > "$TMP_DIR/app.log" 2>&1 || true
    said "$TMP_DIR/app.log" R4P4_APP_PASS || return 1
    limited 20 env P4_AGAIN=1 DYLD_INSERT_LIBRARIES="$TMP_DIR/driver.dylib" "$bin" --bk-background -NSQuitAlwaysKeepsWindows NO > "$TMP_DIR/again.log" 2>&1 || true
    said "$TMP_DIR/again.log" R4P4_APP_PASS
}

bad=0
if [[ "$PART" == all ]]; then
    host_test > "$TMP_DIR/host.out" 2>&1 & host_pid=$!
    app_test > "$TMP_DIR/app.out" 2>&1 & app_pid=$!
    wait "$host_pid" || bad=1
    echo "the host alone"; cat "$TMP_DIR/host.out"
    wait "$app_pid" || bad=1
    echo "PowerLab"; cat "$TMP_DIR/app.out"
else
    "${PART}_test" || bad=1
fi
[[ $bad == 0 ]] || { echo "R4P4_FAIL ($PART)" >&2; exit 1; }
echo "R4P4_ALL_PASS ($PART)"
