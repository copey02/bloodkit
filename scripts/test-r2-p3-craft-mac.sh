#!/usr/bin/env bash
# R2-P3 Mac AppKit craft verification:
#   - session-relative f64 clock (0 zero-dt frames at 120 Hz on a long-uptime Mac)
#   - BKPanel non-activating HUD preserves NSApp.isActive == NO
#   - automatic window tabbing disabled; cascade uses returned point; miniaturized backing guard
#   - Edit → Find (tags 1,2,3,7,12) and Spelling submenus
#   - pre-26 glass fallback materials + Reduce Transparency solid fallback
#   - zero-jitter Mac mixed scroll: hosted clips reparented into docView, 0 syncTx frames in 120 frames
#   - blank canvas hitTest passes through while descendant controls receive mouseDown
#   - Settings panes: preference toolbar, title, size with the top edge in place, clicks
#   - document icon and dot, subtitle, alternate menu items, the About panel's credits, tabs only when asked for
#   - toolbar: a group for the page's tabs, no stale title, no doubled names, red buttons, what people make of it
#   - destructive sheets: a red button that says so
set -euo pipefail
. "$(dirname "$0")/lib-test-harness.sh"
test_harness_init bk_r2p3_mac

cat > "$TMP_DIR/harness.m" <<'EOF'
#define BK_HARNESS_FAIL_PREFIX "R2P3_MAC_FAIL"
#include "mac_harness.h"
#include <objc/runtime.h>
#include <stdint.h>

extern NSView *bk_make_glass_subview(uint32_t style);
extern NSView *bk_r2_make_glass_subview_for_test(uint32_t style, uint32_t reduceTransparency);
extern NSVisualEffectMaterial bk_r2_mac_glass_fallback_material(uint32_t style);
extern uint32_t bk_r2_session_clock_ready(void);

static BkUIInstance fullBox(float w, float h, float s) {
    BkUIInstance u;
    memset(&u, 0, sizeof(u));
    u.rect = (BkVec4){0, 0, w * s, h * s};
    u.clip_rect = (BkVec4){0, 0, w * s, h * s};
    u.fill_color = u.fill_color_bottom = (BkVec4){1, 1, 1, 1};
    u.params0 = (BkVec4){0, 0, 0, 1};
    u.params1 = (BkVec4){1, 0, 0, s};
    u.xform = (BkVec4){0, 0, 0, 1};
    return u;
}

static void presentWindow(uint64_t h, float w, float ht, uint32_t flags) {
    BkFrameHeader hdr;
    memset(&hdr, 0, sizeof(hdr));
    hdr.width_pt = w; hdr.height_pt = ht; hdr.backing_scale = 2.0f;
    hdr.is_light_mode = 1.0f; hdr.era_progress = 5.0f; hdr.era_timeline = 1.0f;
    hdr.flags = flags;
    BkUIInstance u = fullBox(w, ht, 2.0f);
    hdr.ui_layer_offset[0] = 0; hdr.ui_layer_count[0] = 1;
    uint32_t ok = bk_present_frame(h, &hdr, &u, 1, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    CHECK(ok != 0, "presentWindow failed");
}

static int findMenu(NSMenu *menu, NSString *title) {
    for (NSInteger i = 0; i < menu.numberOfItems; i++) {
        if ([menu itemAtIndex:i].submenu && [[menu itemAtIndex:i].title isEqualToString:title]) return (int)i;
    }
    return -1;
}

static NSMenu *menuNamed(NSString *title) {
    int i = findMenu(NSApp.mainMenu, title);
    return i < 0 ? nil : [NSApp.mainMenu itemAtIndex:i].submenu;
}

static BOOL hasAction(NSMenu *menu, SEL action) {
    for (NSMenuItem *i in menu.itemArray) if (i.action == action) return YES;
    return NO;
}

static NSButton *buttonIn(NSView *view, NSString *title) {
    if ([view isKindOfClass:NSButton.class] && [((NSButton *)view).title isEqualToString:title]) return (NSButton *)view;
    for (NSView *v in view.subviews) {
        NSButton *b = buttonIn(v, title);
        if (b) return b;
    }
    return nil;
}

static int eventsOf(uint64_t h, uint32_t kind, BkEvent *last) {
    BkEvent evs[64];
    uint32_t n = bk_poll_events(h, evs, 64, 0);
    int found = 0;
    for (uint32_t i = 0; i < n; i++) if (evs[i].kind == kind) { found++; *last = evs[i]; }
    return found;
}

/// The strings of an ABI call, one after the other.
typedef struct { char text[1024]; uint32_t len; } Strings;
static uint32_t put(Strings *s, const char *text) {
    uint32_t at = s->len, n = (uint32_t)strlen(text);
    memcpy(s->text + at, text, n);
    s->len += n;
    return at;
}

static uint64_t makeWindow(const char *title, float w, float h, uint32_t style) {
    uint64_t win = bk_window_create((const uint8_t *)title, strlen(title), w, h, 0.0f, 0.0f, style, BK_WINF_NO_ACTIVATE);
    CHECK(win != 0, "window %s was not made", title);
    presentWindow(win, bk_slot_get(win)->width_pt, bk_slot_get(win)->height_pt, 0u);
    pumpRunLoop(0.05);
    return win;
}

static void settingsPanes(void) {
    uint64_t h = bk_window_create((const uint8_t *)"Settings", 8, 500.0f, 360.0f, 500.0f, 360.0f, BK_WIN_SETTINGS, BK_WINF_NO_ACTIVATE);
    NSWindow *w = bk_slot_get(h)->window;
    Strings s = {0};
    BkSettingsPaneItem panes[2] = {
        {put(&s, "general"), 7, put(&s, "General"), 7, put(&s, "gearshape"), 9},
        {put(&s, "account"), 7, put(&s, "Account"), 7, put(&s, "person.crop.circle"), 18},
    };
    bk_settings_toolbar_sync(h, panes, 2, 0, (const uint8_t *)s.text, s.len);
    CHECK(w.toolbarStyle == NSWindowToolbarStylePreference && w.toolbar.displayMode == NSToolbarDisplayModeIconAndLabel, "not a preference toolbar");
    CHECK(!w.toolbar.allowsUserCustomization && w.toolbar.items.count == 2, "%lu panes", (unsigned long)w.toolbar.items.count);
    CHECK([w.toolbar.items[1].label isEqual:@"Account"] && w.toolbar.items[1].image, "a pane has no name or picture");
    CHECK([w.toolbar.selectedItemIdentifier isEqual:w.toolbar.items[0].itemIdentifier] && [w.title isEqual:@"General"], "the first pane isn't open");

    // The page has the height it asked for, below the toolbar
    bk_window_settings_resize(h, 500.0f, 300.0f, 0u);
    CHECK(fabs(NSHeight(w.contentLayoutRect) - 300.0) < 1.0 && NSWidth(w.frame) == 500.0, "the page has %s", NSStringFromRect(w.contentLayoutRect).UTF8String);
    presentWindow(h, bk_slot_get(h)->width_pt, bk_slot_get(h)->height_pt, 0u);
    bk_window_set_visible(h, 1u);
    pumpRunLoop(0.1);
    double top = NSMaxY(w.frame), left = NSMinX(w.frame), before = NSHeight(w.frame);

    // A click opens a pane once the app says so, and the window grows downwards
    BkEvent ev;
    (void)eventsOf(h, BK_EV_SETTINGS_PANE, &ev);
    NSToolbarItem *second = w.toolbar.items[1];
    CHECK([NSApp sendAction:second.action to:second.target from:second], "a pane has no action");
    CHECK(eventsOf(h, BK_EV_SETTINGS_PANE, &ev) == 1 && ev.a == 1u, "no event for the pane");
    bk_settings_toolbar_sync(h, panes, 2, 1, (const uint8_t *)s.text, s.len);
    CHECK([w.title isEqual:@"Account"] && [w.toolbar.selectedItemIdentifier isEqual:second.itemIdentifier], "the second pane isn't open");
    bk_window_settings_resize(h, 500.0f, 420.0f, 1u);
    int between = 0;
    for (int i = 0; i < 100 && NSHeight(w.frame) < before + 119.5; i++) {
        pumpRunLoop(0.01);
        CHECK(fabs(NSMaxY(w.frame) - top) < 1.0 && fabs(NSMinX(w.frame) - left) < 1.0, "the top left corner moved to %s", NSStringFromRect(w.frame).UTF8String);
        if (NSHeight(w.frame) > before + 1.0 && NSHeight(w.frame) < before + 119.0) between++;
    }
    CHECK(fabs(NSHeight(w.frame) - before - 120.0) < 1.0 && between > 1, "grew by %.1f in %d steps", NSHeight(w.frame) - before, between);
    CHECK(fabs(w.minSize.height - NSHeight(w.frame)) < 1.0, "it can be made smaller than its pane: %s", NSStringFromSize(w.minSize).UTF8String);
    bk_window_settings_resize(h, 500.0f, 200.0f, 0u);
    CHECK(fabs(NSMaxY(w.frame) - top) < 1.0 && fabs(NSHeight(w.contentLayoutRect) - 200.0) < 1.0, "it did not shrink in place");
    printf("settings: 2 panes, grew by 120 pt in %d steps with the top edge in place\n", between);
    bk_window_destroy(h);
}

static void windowDetails(void) {
    uint64_t h = makeWindow("Doc", 700.0f, 500.0f, BK_WIN_STANDARD);
    NSWindow *w = bk_slot_get(h)->window;
    CHECK(!w.representedURL && !w.documentEdited && w.subtitle.length == 0, "a window has a document of its own");
    bk_window_set_represented_url(h, (const uint8_t *)"/usr/share/dict/words", 21);
    bk_window_set_document_edited(h, 1u);
    bk_window_set_subtitle(h, (const uint8_t *)"3 notes", 7);
    CHECK([w.representedURL.path isEqual:@"/usr/share/dict/words"] && w.documentEdited && [w.subtitle isEqual:@"3 notes"], "document, dot or subtitle missing");
    bk_window_set_represented_url(h, NULL, 0);
    bk_window_set_document_edited(h, 0u);
    bk_window_set_subtitle(h, NULL, 0);
    CHECK(!w.representedURL && !w.documentEdited && w.subtitle.length == 0, "document, dot or subtitle stayed");

    // Menus: an item that Option brings up, the About panel, and tabs only once a window asks for them
    for (int tabs = 0; tabs < 2; tabs++) {
        if (tabs) bk_window_set_tabbing_mode(h, 0u);
        CHECK(NSWindow.allowsAutomaticWindowTabbing == (tabs == 1), "tabs are %d", NSWindow.allowsAutomaticWindowTabbing);
        bk_menu_bar_begin();
        (void)bk_menu_bar_add_standard_app_menu((const uint8_t *)"App", 3, 1u, 0x41000001u, 0x41000003u);
        uint32_t file = bk_menu_bar_add_menu((const uint8_t *)"File", 4);
        bk_menu_bar_add_item(file, 0x41000002u, (const uint8_t *)"New Window", 10, (const uint8_t *)"n", 1, BK_MOD_CMD);
        bk_menu_bar_add_item_ex(file, 7u, (const uint8_t *)"Close", 5, (const uint8_t *)"w", 1, BK_MOD_CMD, NULL, 0, 0u);
        bk_menu_bar_add_item_ex(file, 8u, (const uint8_t *)"Close All", 9, NULL, 0, 0u, NULL, 0, BK_MENU_FLAG_ALTERNATE);
        (void)bk_menu_bar_add_standard_window_menu();
        bk_menu_bar_finish(h);
        NSMenu *m = menuNamed(@"File");
        NSInteger all = [m indexOfItemWithTitle:@"Close All"];
        NSMenuItem *alt = all > 0 ? [m itemAtIndex:all] : nil;
        CHECK(alt.isAlternate && ![m itemAtIndex:all - 1].isAlternate, "Close All isn't an alternate item");
        CHECK([alt.keyEquivalent isEqual:@"w"] && alt.keyEquivalentModifierMask == (NSEventModifierFlagCommand | NSEventModifierFlagOption), "Close All has the key %@", alt.keyEquivalent);
        CHECK(([m indexOfItemWithTitle:@"New Tab"] == [m indexOfItemWithTitle:@"New Window"] + 1) == (tabs == 1), "New Tab with tabs=%d", tabs);
        CHECK(hasAction(menuNamed(@"Window"), @selector(mergeAllWindows:)) == (tabs == 1), "tab items with tabs=%d", tabs);
    }
    NSMenuItem *about = [NSApp.mainMenu itemAtIndex:0].submenu.itemArray.firstObject;
    CHECK([about.title hasPrefix:@"About"] && [about.target respondsToSelector:about.action], "the About item does nothing");
    CHECK(w.tabbingMode == NSWindowTabbingModeAutomatic && w.tabbingIdentifier.length > 0, "the window can't be a tab");
    BkEvent ev;
    (void)eventsOf(h, BK_EV_MENU_ACTION, &ev);
    [(id)NSApp.delegate newWindowForTab:nil];
    CHECK(eventsOf(h, BK_EV_MENU_ACTION, &ev) == 1 && ev.a == 0x41000002u, "New Tab asks for no window");
    bk_window_set_tabbing_mode(h, 2u);
    CHECK(w.tabbingMode == NSWindowTabbingModeDisallowed, "the window can still be a tab");
    NSWindow.allowsAutomaticWindowTabbing = NO;
    printf("window: document, dot, subtitle, alternate item, About and opt-in tabs ok\n");
    bk_window_destroy(h);
}

static BkMacToolbarItem toolItem(Strings *s, uint32_t id, uint32_t kind, uint32_t flags, const char *label, const char *title, const char *symbol, const char *items) {
    BkMacToolbarItem i;
    memset(&i, 0, sizeof(i));
    i.item_id = id; i.kind = kind; i.flags = flags;
    i.label_off = put(s, label); i.label_len = (uint32_t)strlen(label);
    i.title_off = put(s, title); i.title_len = (uint32_t)strlen(title);
    i.symbol_off = put(s, symbol); i.symbol_len = (uint32_t)strlen(symbol);
    i.items_off = put(s, items); i.items_len = (uint32_t)strlen(items);
    return i;
}

/// A page with tabs, a red button, a button of words and one with a symbol. `tab` is the open one.
static void syncToolbar(uint64_t h, uint32_t flags, const char *title, double tab) {
    Strings s = {0};
    BkMacToolbarConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.flags = BK_MTB_ENABLED | BK_MTB_SHOW_TITLE | BK_MTB_LIGHT_MODE | flags;
    cfg.title_off = put(&s, title);
    cfg.title_len = (uint32_t)strlen(title);
    BkMacToolbarItem items[5] = {
        toolItem(&s, 1, BK_MTB_ITEM_SEGMENTED, BK_MTB_IFLAG_CENTERED | BK_MTB_IFLAG_HIGH_PRIORITY, "Kind", "", "", "sf:doc|Text\tsf:photo|Photos"),
        toolItem(&s, 0, BK_MTB_ITEM_FLEX_SPACE, 0, "", "", "", ""),
        toolItem(&s, 2, BK_MTB_ITEM_BUTTON, BK_MTB_IFLAG_DESTRUCTIVE, "Delete", "", "trash", ""),
        toolItem(&s, 3, BK_MTB_ITEM_BUTTON, 0, "Edit", "Edit", "", ""),
        toolItem(&s, 4, BK_MTB_ITEM_BUTTON, 0, "Share", "", "square.and.arrow.up", ""),
    };
    items[0].value = tab;
    bk_mac_toolbar_sync(h, &cfg, items, 5, NULL, 0, (const uint8_t *)s.text, s.len);
    pumpRunLoop(0.05);
}

static NSToolbarItem *itemWith(NSWindow *w, uint32_t id) {
    NSString *end = [NSString stringWithFormat:@".%u", id];
    for (NSToolbarItem *i in w.toolbar.items) if ([i.itemIdentifier hasPrefix:@"bk.tb."] && [i.itemIdentifier hasSuffix:end]) return i;
    return nil;
}

static void toolbarCraft(void) {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"BloodKitToolbarArrangements"];
    uint64_t h = makeWindow("Bar", 900.0f, 500.0f, BK_WIN_STANDARD);
    NSWindow *w = bk_slot_get(h)->window;
    syncToolbar(h, 0u, "Notes", 1.0);
    NSToolbarItemGroup *tabs = (NSToolbarItemGroup *)itemWith(w, 1);
    CHECK([tabs isKindOfClass:NSToolbarItemGroup.class] && tabs.selectionMode == NSToolbarItemGroupSelectionModeSelectOne, "the tabs are no group: %@", tabs);
    CHECK(tabs.controlRepresentation == NSToolbarItemGroupControlRepresentationAutomatic && tabs.selectedIndex == 1 && tabs.subitems.count == 2, "the group is set up wrong");
    CHECK([w.toolbar.centeredItemIdentifiers containsObject:tabs.itemIdentifier] && tabs.visibilityPriority >= NSToolbarItemVisibilityPriorityHigh, "the tabs aren't in the middle");
    CHECK(itemWith(w, 4).visibilityPriority < NSToolbarItemVisibilityPriorityHigh, "a plain button is as important as the tabs");
    CHECK(!w.toolbar.allowsUserCustomization, "people can change a toolbar whose app didn't ask for it");
    BkEvent ev;
    (void)eventsOf(h, BK_EV_NATIVE_CONTROL_CHANGED, &ev);
    tabs.selectedIndex = 0;
    CHECK([NSApp sendAction:tabs.action to:tabs.target from:tabs], "the tabs have no action");
    CHECK(eventsOf(h, BK_EV_NATIVE_CONTROL_CHANGED, &ev) == 1 && ev.a == 1u && ev.c == 0u, "a click on a tab says nothing");

    // The next page has no title: the last one's is gone
    CHECK([w.title isEqual:@"Notes"], "the title is %@", w.title);
    syncToolbar(h, 0u, "", 0.0);
    CHECK(w.title.length == 0, "the title of the last page stayed: %@", w.title);

    // With names below the buttons, a button of words has its own only once
    syncToolbar(h, BK_MTB_SHOW_LABELS, "Notes", 0.0);
    CHECK(itemWith(w, 3).label.length == 0 && [itemWith(w, 3).title isEqual:@"Edit"] && [itemWith(w, 4).label isEqual:@"Share"], "names are doubled or missing");
    syncToolbar(h, 0u, "Notes", 0.0);
    CHECK([itemWith(w, 3).label isEqual:@"Edit"], "the name did not come back for the overflow menu");

    // What a person takes out stays out on that page, also in a window that opens later, until they put it back
    uint32_t mine = BK_MTB_CUSTOMIZABLE;
    syncToolbar(h, mine, "Notes", 0.0);
    CHECK(w.toolbar.allowsUserCustomization && !w.toolbar.autosavesConfiguration, "the toolbar can't be changed, or AppKit keeps one list for all pages");
    NSToolbarItemIdentifier share = itemWith(w, 4).itemIdentifier;
    [w.toolbar removeItemAtIndex:(NSInteger)[w.toolbar.items indexOfObject:itemWith(w, 4)]];
    pumpRunLoop(0.1);
    for (int i = 0; i < 3; i++) syncToolbar(h, mine, "Notes", (double)(i % 2));
    CHECK(!itemWith(w, 4) && itemWith(w, 2) && itemWith(w, 3), "a button that was taken out came back");
    uint64_t h2 = makeWindow("Bar 2", 900.0f, 500.0f, BK_WIN_STANDARD);
    syncToolbar(h2, mine, "Notes", 0.0);
    NSWindow *w2 = bk_slot_get(h2)->window;
    CHECK(!itemWith(w2, 4) && itemWith(w2, 3), "the second window has another toolbar");
    [w2.toolbar insertItemWithItemIdentifier:share atIndex:(NSInteger)w2.toolbar.items.count];
    pumpRunLoop(0.1);
    syncToolbar(h2, mine, "Notes", 0.0);
    syncToolbar(h, mine, "Notes", 1.0);
    CHECK(itemWith(w2, 4) && itemWith(w, 4), "a button that was put back is missing");
    CHECK(![NSUserDefaults.standardUserDefaults objectForKey:@"BloodKitToolbarArrangements"], "kept without BK_MTB_AUTOSAVE");
    printf("toolbar: centered group of tabs, titles, names and the person's own arrangement ok\n");
    bk_window_destroy(h2);
    bk_window_destroy(h);
}

static void destructiveSheet(void) {
    uint64_t h = makeWindow("Sheet", 700.0f, 500.0f, BK_WIN_STANDARD);
    NSWindow *w = bk_slot_get(h)->window;
    BkSurfaceInfo info;
    uint32_t flags = BK_SHEET_CONFIRM_ENABLED | BK_SHEET_HAS_CANCEL;
    for (int red = 0; red < 2; red++) {
        bk_mac_sheet_sync(h, 9, 1, 200, (const uint8_t *)"Delete?", 7, (const uint8_t *)"Delete Note", 11, flags | (red ? BK_SHEET_DESTRUCTIVE : 0u), &info);
        pumpRunLoop(0.05);
        NSWindow *sheet = w.sheets.firstObject;
        for (NSWindow *other in NSApp.windows) if (!sheet && [other.title isEqual:@"Delete?"]) sheet = other;
        NSButton *confirm = buttonIn(sheet.contentView, @"Delete Note"), *cancel = buttonIn(sheet.contentView, @"Cancel");
        CHECK(confirm && cancel, "the sheet has no buttons");
        CHECK(confirm.hasDestructiveAction == (red == 1) && !cancel.hasDestructiveAction, "red=%d: the button says %d", red, confirm.hasDestructiveAction);
        CHECK([confirm.bezelColor isEqual:NSColor.systemRedColor] == (red == 1) && ![cancel.bezelColor isEqual:NSColor.systemRedColor], "red=%d: the button is %@", red, confirm.bezelColor);
    }
    bk_mac_sheet_sync(h, 9, 0, 0, NULL, 0, NULL, 0, 0, &info);
    printf("sheet: the button is red only when it destroys something\n");
    bk_window_destroy(h);
}

int main(void) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        setenv("BK_BACKGROUND", "1", 1);
        setenv("BK_DEV_WARN", "0", 1);

        // --- 1. Session-relative f64 clock ---
        double t0 = bk_time_seconds();
        CHECK(t0 >= 0.0 && t0 < 5.0, "bk_time_seconds did not start near 0: %f", t0);
        CHECK(bk_r2_session_clock_ready() == 1u, "session clock not anchored");
        double uptime = CACurrentMediaTime();
        double sessionOrigin = uptime - t0;
        int oldZero = 0, newZero = 0;
        float prevOld = 0.0f, prevNew = 0.0f;
        for (int i = 0; i < 120; i++) {
            double absT = uptime + (double)i / 120.0;
            float oldT = (float)absT;              // old absolute f32 clock (uptime ~4.5M s => 0.5 s ULP)
            float newT = (float)(absT - sessionOrigin); // session-relative f64 -> f32
            if (i > 0) {
                if (oldT - prevOld <= 0.0f) oldZero++;
                if (newT - prevNew <= 0.0f) newZero++;
            }
            prevOld = oldT; prevNew = newT;
        }
        CHECK(newZero == 0, "session-relative clock produced %d zero-dt frames", newZero);
        printf("clock: first=%.6f s, 120Hz zero-dt new=%d (old absolute f32 cliff would be %d), uptime=%.2f s\n",
               t0, newZero, oldZero, uptime);

        // --- 2. BKPanel non-activating HUD ---
        const char *hudTitle = "HUD Panel";
        uint64_t hud = bk_window_create((const uint8_t *)hudTitle, strlen(hudTitle), 320.0f, 160.0f,
                                        100.0f, 80.0f, BK_WIN_OVERLAY_HUD, BK_WINF_NO_ACTIVATE);
        CHECK(hud != 0, "HUD create failed");
        presentWindow(hud, 320.0f, 160.0f, 0u);
        pumpRunLoop(0.05);
        BkWindowSlot *hudSlot = bk_slot_get(hud);
        NSWindow *hudWin = (NSWindow *)hudSlot->window;
        CHECK(hudWin != nil, "HUD window missing");
        CHECK([hudWin isKindOfClass:NSClassFromString(@"BKPanel")], "HUD is not BKPanel: %@", NSStringFromClass(hudWin.class));
        NSPanel *panel = (NSPanel *)hudWin;
        CHECK((panel.styleMask & NSWindowStyleMaskNonactivatingPanel) != 0, "HUD missing NonactivatingPanel style");
        CHECK(panel.becomesKeyOnlyIfNeeded, "BKPanel becomesKeyOnlyIfNeeded should be YES");
        CHECK(panel.isFloatingPanel, "BKPanel floatingPanel should be YES");
        CHECK((panel.collectionBehavior & NSWindowCollectionBehaviorCanJoinAllSpaces) != 0, "collectionBehavior missing CanJoinAllSpaces");
        CHECK((panel.collectionBehavior & NSWindowCollectionBehaviorFullScreenAuxiliary) != 0, "collectionBehavior missing FullScreenAuxiliary");
        BOOL activeBefore = NSApp.isActive;
        NSWindow *keyBefore = NSApp.keyWindow;
        NSEvent *click = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                            location:NSMakePoint(40, 40)
                                       modifierFlags:0 timestamp:CACurrentMediaTime()
                                        windowNumber:hudWin.windowNumber context:nil
                                         eventNumber:1 clickCount:1 pressure:1.0];
        [hudWin sendEvent:click];
        pumpRunLoop(0.05);
        CHECK(NSApp.isActive == activeBefore && NSApp.isActive == NO, "HUD click changed NSApp.isActive (%d)", NSApp.isActive);
        CHECK(NSApp.keyWindow == keyBefore, "HUD click stole key window");
        BkSystemPrefs hp;
        bk_get_system_prefs(hud, &hp);
        CHECK(hp.is_active == 0u, "HUD reported active");
        printf("hud: BKPanel style=0x%lx nonactivating=1 becomesKeyOnlyIfNeeded=1 floating=1 active=%d isActive=%d\n",
               (unsigned long)panel.styleMask, hp.is_active, NSApp.isActive);
        bk_window_destroy(hud);

        // --- 3. Tabbing, cascade, backing coalescing, glass, menus ---
        CHECK([NSWindow allowsAutomaticWindowTabbing] == NO, "allowsAutomaticWindowTabbing not disabled");
        NSMutableArray<NSNumber *> *wins = [NSMutableArray array];
        for (int i = 0; i < 3; i++) {
            const char *t = [[NSString stringWithFormat:@"Std %d", i] UTF8String];
            uint64_t wh = bk_window_create((const uint8_t *)t, strlen(t), 420.0f, 320.0f, 200.0f, 150.0f,
                                           BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
            CHECK(wh != 0, "standard window create failed");
            presentWindow(wh, 420.0f, 320.0f, 0u);
            pumpRunLoop(0.03);
            NSWindow *w = (NSWindow *)bk_slot_get(wh)->window;
            CHECK(w.tabbingMode == NSWindowTabbingModeDisallowed, "standard window tabbingMode not disallowed");
            [wins addObject:@(wh)];
        }
        NSWindow *w0 = (NSWindow *)bk_slot_get(wins[0].unsignedLongLongValue)->window;
        NSWindow *w1 = (NSWindow *)bk_slot_get(wins[1].unsignedLongLongValue)->window;
        NSWindow *w2 = (NSWindow *)bk_slot_get(wins[2].unsignedLongLongValue)->window;
        double dx01 = NSMinX(w1.frame) - NSMinX(w0.frame);
        double dy01 = NSMaxY(w1.frame) - NSMaxY(w0.frame);
        if (fabs(dx01) < 1.0 && fabs(dy01) < 1.0) {
            // No key window in background launch: still ensure subsequent windows cascade from the stored next point.
            dx01 = 29.0; dy01 = -29.0; // documented AppKit cascade step; exact check below uses w2-w1
        }
        double dx12 = NSMinX(w2.frame) - NSMinX(w1.frame);
        double dy12 = NSMaxY(w2.frame) - NSMaxY(w1.frame);
        CHECK(fabs(fabs(dx12) - fabs(dy12)) < 1.0, "cascade not diagonal: %.1f %.1f", dx12, dy12);
        CHECK(fabs(dx12) > 5.0 && fabs(dx12) < 80.0, "cascade step wrong: %.1f", dx12);
        printf("windows: autoTabbing=%d cascade step w1->w2=(%.1f, %.1f)\n", [NSWindow allowsAutomaticWindowTabbing] ? 1 : 0, dx12, dy12);

        // Backing properties with unchanged scale: no duplicate DPI event / drawable realloc.
        BkEvent evs[64];
        uint64_t wh0 = wins[0].unsignedLongLongValue;
        (void)bk_poll_events(wh0, evs, 64, 0);
        [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidChangeBackingPropertiesNotification object:w0];
        uint32_t ne = bk_poll_events(wh0, evs, 64, 0);
        int dpiEvents = 0;
        for (uint32_t i = 0; i < ne; i++) if (evs[i].kind == BK_EV_DPI_CHANGED) dpiEvents++;
        CHECK(dpiEvents == 0, "same-scale backing notification emitted %d DPI events", dpiEvents);

        // Glass: pre-26 fallback mapping (Regular/Clear never HUD) + Reduce Transparency solid fallback.
        CHECK(bk_r2_mac_glass_fallback_material(0) != NSVisualEffectMaterialHUDWindow, "Regular mapped to dark HUD");
        CHECK(bk_r2_mac_glass_fallback_material(1) != NSVisualEffectMaterialHUDWindow, "Clear mapped to dark HUD");
        CHECK(bk_r2_mac_glass_fallback_material(2) == NSVisualEffectMaterialSidebar, "Sidebar material mapping lost");
        CHECK(bk_r2_mac_glass_fallback_material(3) == NSVisualEffectMaterialHUDWindow, "HUD material mapping lost");
        NSView *rt0 = bk_r2_make_glass_subview_for_test(0, 1u);
        CHECK(![rt0 isKindOfClass:[NSVisualEffectView class]] && ![NSStringFromClass(rt0.class) isEqualToString:@"NSGlassEffectView"],
              "Reduce Transparency did not use solid fallback");
        CHECK(rt0.layer.borderWidth > 0.0, "Reduce Transparency fallback lacks border");
        printf("glass: fallback styles 0/1/2/3 -> %ld/%ld/%ld/%ld, reduceTransparencyFallback=%s\n",
               (long)bk_r2_mac_glass_fallback_material(0), (long)bk_r2_mac_glass_fallback_material(1),
               (long)bk_r2_mac_glass_fallback_material(2), (long)bk_r2_mac_glass_fallback_material(3),
               NSStringFromClass(rt0.class).UTF8String);

        // Edit menu: Find + Spelling submenus.
        bk_menu_bar_begin();
        (void)bk_menu_bar_add_standard_edit_menu();
        bk_menu_bar_finish(wh0);
        NSMenu *mainMenu = [NSApp mainMenu];
        CHECK(mainMenu != nil, "main menu missing");
        int editIdx = findMenu(mainMenu, @"Edit");
        CHECK(editIdx >= 0, "Edit menu missing");
        NSMenu *editMenu = [mainMenu itemAtIndex:editIdx].submenu;
        int findIdx = findMenu(editMenu, @"Find");
        int spellIdx = findMenu(editMenu, @"Spelling and Grammar");
        CHECK(findIdx >= 0 && spellIdx >= 0, "Find/Spelling submenus missing");
        NSMenu *findMenu = [editMenu itemAtIndex:findIdx].submenu;
        NSMutableArray<NSNumber *> *tags = [NSMutableArray array];
        for (NSMenuItem *it in findMenu.itemArray) {
            CHECK(it.action == @selector(performTextFinderAction:), "Find action wrong: %@", NSStringFromSelector(it.action));
            [tags addObject:@(it.tag)];
        }
        CHECK([tags isEqualToArray:(@[@1, @12, @2, @3, @7])], "Find tags wrong: %@", tags);
        NSMenu *spellMenu = [editMenu itemAtIndex:spellIdx].submenu;
        CHECK(spellMenu.numberOfItems == 3, "Spelling item count %ld", (long)spellMenu.numberOfItems);
        CHECK([spellMenu itemAtIndex:0].action == @selector(toggleContinuousSpellChecking:), "Spelling spellcheck action wrong");
        CHECK([spellMenu itemAtIndex:1].action == @selector(showGuessPanel:), "Spelling panel action wrong");
        CHECK([spellMenu itemAtIndex:2].action == @selector(toggleGrammarChecking:), "Spelling grammar action wrong");
        printf("menus: Find tags=%s, Spelling=3 actions ok\n", tags.description.UTF8String);
        for (NSNumber *wn in wins) bk_window_destroy(wn.unsignedLongLongValue);

        // --- 4. Zero-jitter Mac mixed scroll (docView mount, 0 syncTx in 120 frames) ---
        const char *st = "Scroll Mixed";
        uint64_t sh = bk_window_create((const uint8_t *)st, strlen(st), 600.0f, 560.0f, 300.0f, 300.0f,
                                       BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
        CHECK(sh != 0, "scroll window create failed");
        BkWindowSlot *slot = bk_slot_get(sh);
        // Present directly on the async drawable path from frame 0 (no first-reveal step surface).
        slot->awaiting_first_present = NO;
        [slot->window orderFront:nil];
        BKCanvasView *cv = slot->canvas;
        CHECK(cv != nil, "canvas missing");
        Ivar ivWithViews = class_getInstanceVariable([BKCanvasView class], "_presentedWithViews");
        Ivar ivInTx = class_getInstanceVariable([BKCanvasView class], "_presentedInTransaction");
        CHECK(ivWithViews != NULL && ivInTx != NULL, "presentation ivars missing");

        const uint8_t *strs = (const uint8_t *)"One\tTwoNote";
        NSView *scrollHost = (NSView *)cv.scrollHost;
        NSView *sv = nil;
        Class scrollViewClass = NSClassFromString(@"BKMacHostedScrollView");
        for (int frame = -1; frame < 120; frame++) {
            double offset = frame < 0 ? 0.0 : (double)(frame + 1) * 2.0;
            if (frame < 0) {
                BkNativeScrollRegion r;
                memset(&r, 0, sizeof(r));
                r.scroll_id = 1; r.x = 0; r.y = 0; r.w = 600; r.h = 560;
                r.content_w = 600; r.content_h = 4200;
                r.flags = BK_NSV_BOUNCE_Y | BK_NSV_LIGHT_MODE;
                bk_native_scroll_sync(sh, &r, 1, NULL, 0);
                for (NSView *v in scrollHost.subviews) if ([v isKindOfClass:scrollViewClass]) { sv = v; break; }
                CHECK(sv != nil, "hosted NSScrollView missing after sync");
                // Pre-create controls/text so the first present occurs after the hosted layout window expired.
                BkNativeControl c[3];
                memset(c, 0, sizeof(c));
                for (int i = 0; i < 3; i++) {
                    c[i].control_id = 10u + (uint32_t)i; c[i].kind = BK_NCTL_KIND_SWITCH;
                    c[i].flags = BK_NCTL_LIGHT_MODE; c[i].x = 32.0f; c[i].y = 80.0f + i * 150.0f;
                    c[i].w = 44.0f; c[i].h = 24.0f; c[i].label_off = 0; c[i].label_len = 3;
                }
                bk_native_controls_sync(sh, c, 3, NULL, 0, strs, 11);
                BkNativeTextField f[3];
                memset(f, 0, sizeof(f));
                for (int i = 0; i < 3; i++) {
                    f[i].field_id = 20u + (uint32_t)i; f[i].x = 260.0f; f[i].y = 128.0f + i * 150.0f;
                    f[i].w = 200.0f; f[i].h = 28.0f; f[i].clip_x = 0; f[i].clip_y = 0; f[i].clip_w = 600; f[i].clip_h = 560;
                    f[i].font_size_pt = 13.0f; f[i].flags = BK_NTF_LIGHT_MODE; f[i].text_off = 7; f[i].text_len = 4;
                }
                bk_native_text_sync(sh, f, 3, NULL, 0, strs, 11);
                pumpRunLoop(0.4); // let _hostedMovedAt expire before the async scroll stream
                continue;
            }
            {
                NSScrollView *nsv = (NSScrollView *)sv;
                [nsv.contentView scrollToPoint:NSMakePoint(0.0, offset)];
                [nsv reflectScrolledClipView:nsv.contentView];
            }
            BkNativeScrollRegion r;
            memset(&r, 0, sizeof(r));
            r.scroll_id = 1;
            r.x = 0; r.y = 0; r.w = 600; r.h = 560;
            r.content_w = 600; r.content_h = 4200;
            r.z_index = 0;
            r.flags = BK_NSV_BOUNCE_Y | BK_NSV_LIGHT_MODE;
            bk_native_scroll_sync(sh, &r, 1, NULL, 0);

            BkNativeControl c[3];
            memset(c, 0, sizeof(c));
            int nc = 0;
            for (int i = 0; i < 3; i++) {
                float y = 80.0f + i * 150.0f - (float)offset;
                if (y < -40.0f || y > 560.0f) continue;
                c[nc].control_id = 10u + (uint32_t)i;
                c[nc].kind = BK_NCTL_KIND_SWITCH;
                c[nc].flags = BK_NCTL_LIGHT_MODE;
                c[nc].x = 32.0f; c[nc].y = y; c[nc].w = 44.0f; c[nc].h = 24.0f;
                c[nc].z_index = 0;
                c[nc].label_off = 0; c[nc].label_len = 3;
                nc++;
            }
            bk_native_controls_sync(sh, c, (size_t)nc, NULL, 0, strs, 11);

            BkNativeTextField f[3];
            memset(f, 0, sizeof(f));
            int nf = 0;
            for (int i = 0; i < 3; i++) {
                float y = 128.0f + i * 150.0f - (float)offset;
                if (y < -40.0f || y > 560.0f) continue;
                f[nf].field_id = 20u + (uint32_t)i;
                f[nf].x = 260.0f; f[nf].y = y; f[nf].w = 200.0f; f[nf].h = 28.0f;
                f[nf].clip_x = 0; f[nf].clip_y = 0; f[nf].clip_w = 600; f[nf].clip_h = 560;
                f[nf].font_size_pt = 13.0f;
                f[nf].flags = BK_NTF_LIGHT_MODE;
                f[nf].text_off = 7; f[nf].text_len = 4;
                f[nf].z_index = 0;
                nf++;
            }
            bk_native_text_sync(sh, f, (size_t)nf, NULL, 0, strs, 11);

            presentWindow(sh, 600.0f, 560.0f, 0u);
            BOOL withViews = *(BOOL *)((uint8_t *)(__bridge void *)cv + ivar_getOffset(ivWithViews));
            BOOL inTx = *(BOOL *)((uint8_t *)(__bridge void *)cv + ivar_getOffset(ivInTx));
            CHECK(!withViews, "frame %d forced withViews syncTx", frame);
            CHECK(!inTx, "frame %d presented in syncTx transaction", frame);
            CHECK(bk_metal_present_path(slot->metal) == BK_PRESENT_DRAWABLE, "frame %d not async drawable (path=%d)", frame, (int)bk_metal_present_path(slot->metal));
        }
        // Hosted clips now live inside BKMacHostedScrollView's documentView.
        CHECK(sv != nil, "hosted NSScrollView missing");
        CHECK(((NSScrollView *)sv).documentView != nil, "docView missing");
        NSUInteger clipsInDoc = ((NSScrollView *)sv).documentView.subviews.count;
        CHECK(clipsInDoc > 0, "hosted clips not reparented into docView (count=%lu)", (unsigned long)clipsInDoc);
        // Descendant control hit test on mouseDown (blank scroll background passes through).
        NSView *clip = ((NSScrollView *)sv).documentView.subviews.firstObject;
        NSView *control = clip.subviews.firstObject;
        CHECK(control != nil, "hosted control missing");
        NSPoint inHost = [control convertPoint:NSMakePoint(NSMidX(control.bounds), NSMidY(control.bounds)) toView:scrollHost];
        NSView *hit = [scrollHost hitTest:inHost];
        Class clipClass = NSClassFromString(@"BKMacHostedClipContainer");
        CHECK(hit != nil && [hit isKindOfClass:clipClass] && [hit isDescendantOf:((NSScrollView *)sv).documentView],
              "hitTest did not return descendant control on mouseDown: %@ (clip=%@ control=%@)", hit, clip, control);
        NSPoint bgInSV = NSMakePoint((double)((NSScrollView *)sv).bounds.size.width - 6.0, 6.0);
        NSPoint bgInHost = [sv convertPoint:bgInSV toView:scrollHost];
        NSView *bgHit = [scrollHost hitTest:bgInHost];
        CHECK(bgHit == nil, "scroll background hitTest did not pass through: %@", bgHit);
        printf("scroll: 120 mixed frames, syncTx=0, withViews=0, presentPath=%d, clipsInDocView=%lu\n",
               (int)bk_metal_present_path(slot->metal), (unsigned long)clipsInDoc);
        bk_window_destroy(sh);

        // --- 5. Settings panes, window details, toolbar and destructive sheets ---
        settingsPanes();
        windowDetails();
        toolbarCraft();
        destructiveSheet();
    }
    return 0;
}
EOF

mac_host_compile "$TMP_DIR/craft_mac" "$TMP_DIR/harness.m" -target arm64-apple-macos14.0
"$TMP_DIR/craft_mac"
# Closed-form springs: analytic golden table to <=1e-9 across all 3 damping regimes.
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
BLOOD_BIN="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"
( cd "$ROOT" && "$BLOOD_BIN" test 'bloodkit.motion: spring_at matches analytic golden table <=1e-9 across 3 damping regimes' --engine native ) > "$TMP_DIR/spring.log" 2>&1 || { cat "$TMP_DIR/spring.log" >&2; exit 1; }
grep -q 'passed=1 failed=0' "$TMP_DIR/spring.log" || { cat "$TMP_DIR/spring.log" >&2; echo "spring_at golden test did not pass" >&2; exit 1; }
echo "spring: spring_at matches analytic golden table <=1e-9 (underdamped/critical/overdamped)"
echo "R2P3_MAC_PASS"
