#!/usr/bin/env bash
# Who has the keyboard in a Mac window with a sidebar, a page and a search field (`bk_mac_page_keys`), against real AppKit:
#   (1) a click gives the page the keyboard only when the page asks for it, and the page is told when it comes and goes
#   (2) Tab goes from the sidebar to a page with a list, and the page sends it on in both directions; it passes by a page
#       without one
#   (3) a sheet has a keyboard of its own: whoever had the window's keeps it, and the page hears nothing
#   (4) panes that are built anew do not take the keyboard from the sidebar
#   (5) an app that never called `bk_mac_page_keys` keeps the old behaviour: a click gives the page the keyboard
# The test never comes to the front.
set -euo pipefail
. "$(dirname "$0")/lib-test-harness.sh"
test_harness_init bk_keys_mac

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <objc/runtime.h>
#define BK_HARNESS_FAIL_PREFIX "KEYS_MAC_FAIL"
#include "mac_harness.h"

static uint64_t h;
static NSWindow *win;

static void turn(void) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]]; }

static NSView *find(NSView *root, NSString *cls) { return bkFindViewNamed(root, cls); }

static NSString *who(void) {
    NSResponder *r = win.firstResponder;
    if ([r isKindOfClass:[NSTextView class]] && ((NSTextView *)r).isFieldEditor) r = (NSResponder *)((NSTextView *)r).delegate;
    return r.className;
}

static void present(float w, float ht) {
    BkFrameHeader hdr = {0};
    hdr.width_pt = w; hdr.height_pt = ht; hdr.backing_scale = 2.0f;
    bk_present_frame(h, &hdr, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

// The last word on whether the page has the keyboard: 1, 0, or -1 if nothing was said. `dir`: how it came.
static int told(uint32_t *dir) {
    BkEvent evs[256];
    int last = -1;
    uint32_t n = bk_poll_events(h, evs, 256, 0);
    for (uint32_t i = 0; i < n; i++) if (evs[i].kind == BK_EV_KEYS_MOVED) { last = (int)evs[i].a; if (dir) *dir = evs[i].b; }
    return last;
}

// Through the application, as from a hand: AppKit itself gives the keyboard to a view that is clicked.
static void click(NSView *v, NSPoint at) {
    NSPoint p = [v convertPoint:at toView:nil];
    for (NSNumber *t in @[@(NSEventTypeLeftMouseDown), @(NSEventTypeLeftMouseUp)]) {
        [NSApp postEvent:[NSEvent mouseEventWithType:t.unsignedIntegerValue location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                        windowNumber:win.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1] atStart:NO];
    }
    for (int i = 0; i < 8; i++) {
        NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.02] inMode:NSDefaultRunLoopMode dequeue:YES];
        if (e) [NSApp sendEvent:e];
    }
}

static void tab(BOOL back) {
    NSString *s = back ? @"\x19" : @"\t";
    [win sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:back ? NSEventModifierFlagShift : 0
                                   timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:win.windowNumber context:nil
                                  characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:48]];
}

static void panes(BOOL inspector) {
    BkMacSplitConfig c = {0};
    c.flags = BK_MSPLIT_ENABLED | BK_MSPLIT_HAS_SIDEBAR | BK_MSPLIT_SIDEBAR_OPEN | (inspector ? BK_MSPLIT_HAS_INSPECTOR | BK_MSPLIT_INSPECTOR_OPEN : 0u);
    bk_mac_split_sync(h, &c, NULL, 0);
}

static void sidebar(void) {
    const char *s = "OneTwo";
    BkMacSidebarItem items[2] = {0};
    for (uint32_t i = 0; i < 2; i++) { items[i].item_id = i + 1u; items[i].kind = BK_MSBL_ITEM_ROW; items[i].label_off = i * 3u; items[i].label_len = 3u; }
    BkMacSidebarConfig c = {0};
    c.flags = BK_MSBL_ENABLED; c.selected_id = 1u;
    bk_mac_sidebar_sync(h, &c, items, 2, NULL, 0, (const uint8_t *)s, strlen(s));
}

static unsigned requests;
void bk_macos_live_tick(uint64_t app, uint64_t handle) {
    (void)app;
    BkEvent events[64];
    size_t count = bk_poll_events(handle, events, 64, 0);
    for (size_t i = 0; i < count; i++) {
        if (events[i].kind != BK_EV_RIGHT_MOUSE_DOWN) continue;
        requests++;
        BkContextMenuItem item = {.item_id = 42, .title_len = 4};
        bk_context_menu_show(handle, events[i].x, events[i].y, &item, 1, (const uint8_t *)"Open", 4);
    }
}

int main(void) {
    @autoreleasepool {
        setenv("BK_BACKGROUND", "1", 1);
        [NSApplication sharedApplication];
        h = bk_window_create((const uint8_t *)"Keys", 4, 900, 500, 400, 300, 0u, BK_WINF_NO_ACTIVATE);
        CHECK(h != 0, "no window");
        turn();
        win = NSApp.windows.firstObject;
        panes(NO); sidebar();
        present(900, 500);
        [win orderBack:nil]; // events reach only a window that is on screen
        turn();
        NSView *page = find(win.contentView, @"BKCanvasView"), *side = find(win.contentView, @"BKMacSourceListOutlineView");
        CHECK(page && side, "page %@ sidebar %@", page, side);
        NSPoint inPage = NSMakePoint(500, 250);

        bk_window_set_live_tick_handle(h, 1);
        for (unsigned i = 0; i < 2; i++) {
            NSEvent *event = [NSEvent mouseEventWithType:i ? NSEventTypeLeftMouseDown : NSEventTypeRightMouseDown
                location:[page convertPoint:inPage toView:nil] modifierFlags:i ? NSEventModifierFlagControl : 0
                timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:win.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
            NSMenu *menu = [page menuForEvent:event];
            CHECK([menu itemWithTag:42] && [[menu itemWithTag:42].title isEqual:@"Open"], "missing context menu %u", i);
            CHECK([page menuForEvent:event] == menu && requests == i + 1, "duplicate context request");
        }
        bk_window_set_live_tick_handle(h, 0);

        // (5) Before the page asks for keys
        [win makeFirstResponder:side];
        click(page, inPage);
        CHECK([who() isEqual:@"BKCanvasView"], "(5) %@", who());

        // (1)
        bk_mac_page_keys(h, 0u);
        [win makeFirstResponder:side]; told(NULL);
        click(page, inPage);
        CHECK([who() isEqual:@"BKMacSourceListOutlineView"] && told(NULL) == -1, "(1) a click on nothing took the keyboard: %@", who());
        bk_mac_keys_move(h, BK_KEYS_TO_PAGE);
        CHECK([who() isEqual:@"BKCanvasView"] && told(NULL) == 1, "(1) the page asked and did not get it: %@", who());
        [win makeFirstResponder:side];
        CHECK(told(NULL) == 0, "(1) the page was not told that it lost the keyboard");

        // (2)
        // The sidebar takes Tab only in the key window, and that would be in front
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(keyWindow)), imp_implementationWithBlock(^NSWindow *(id a) { return win; }));
        uint32_t dir = 9u;
        tab(NO);
        CHECK([who() isEqual:@"BKMacSourceListOutlineView"], "(2) Tab went to a page without a list: %@", who());
        bk_mac_page_keys(h, 7u);
        tab(NO);
        CHECK([who() isEqual:@"BKCanvasView"] && told(&dir) == 1 && dir == 1u, "(2) Tab from the sidebar: %@, %u", who(), dir);
        bk_mac_keys_move(h, BK_KEYS_NEXT);
        CHECK(![who() isEqual:@"BKCanvasView"] && told(NULL) == 0, "(2) Tab from the page: %@", who());
        [win makeFirstResponder:side]; told(NULL);
        tab(YES);
        CHECK([who() isEqual:@"BKCanvasView"] && told(&dir) == 1 && dir == 2u, "(2) Shift+Tab to the page: %@, %u", who(), dir);
        bk_mac_keys_move(h, BK_KEYS_PREVIOUS);
        CHECK([who() isEqual:@"BKMacSourceListOutlineView"], "(2) Shift+Tab from the page: %@", who());

        // (3)
        told(NULL);
        BkSurfaceInfo info;
        bk_mac_sheet_sync(h, 5u, 1u, 200.0f, (const uint8_t *)"New", 3, (const uint8_t *)"Add", 3, BK_SHEET_HAS_CANCEL, &info);
        bk_surface_bind(h, info.surface_id); present(info.width_pt, info.height_pt); bk_surface_bind(h, 0u);
        for (int i = 0; i < 20 && !win.attachedSheet; i++) turn();
        CHECK(win.attachedSheet && [who() isEqual:@"BKMacSourceListOutlineView"], "(3) under a sheet: %@", who());
        [win.attachedSheet makeFirstResponder:find(win.attachedSheet.contentView, @"BKCanvasView")];
        [win.attachedSheet makeFirstResponder:nil];
        CHECK(told(NULL) == -1, "(3) the page was told about the sheet's keyboard");
        bk_mac_sheet_sync(h, 5u, 0u, 200.0f, (const uint8_t *)"New", 3, (const uint8_t *)"Add", 3, BK_SHEET_HAS_CANCEL, &info);
        for (int i = 0; i < 20 && win.attachedSheet; i++) turn();
        CHECK(!win.attachedSheet && [who() isEqual:@"BKMacSourceListOutlineView"], "(3) after a sheet: %@", who());

        // (4)
        [win makeFirstResponder:side];
        panes(YES); turn();
        CHECK(win.firstResponder == find(win.contentView, @"BKMacSourceListOutlineView"), "(4) %@", who());
        panes(NO); turn();
        CHECK(win.firstResponder == find(win.contentView, @"BKMacSourceListOutlineView"), "(4) %@", who());

        CHECK(!NSApp.active, "the test came to the front");
        bk_window_destroy(h);
        fprintf(stderr, "KEYS_MAC_PASS\n");
    }
    return 0;
}
EOF

echo "[test-mac-keys] Compiling native macOS host + test harness (-Werror)..."
mac_host_compile "$TMP_DIR/keys_test" "$TMP_DIR/harness.m" \
    -fmodules -O2 -Wno-unused-function -Wno-unused-parameter -Wno-unused-variable -Wno-deprecated-declarations

echo "[test-mac-keys] Running live macOS test..."
OUT="$("$TMP_DIR/keys_test" 2>&1 || true)"
echo "$OUT"
if ! echo "$OUT" | grep -q "KEYS_MAC_PASS"; then
    echo "error: macOS keyboard test failed" >&2
    exit 1
fi
