#!/usr/bin/env bash
# Automated macOS native test for closed windows. It runs the host like a Blood app does, with no autorelease pool around the
# loop, closes windows in every state they can be in and checks that the window and everything in it is gone after that:
#   1. plain, and as soon after the close as a window of a plain AppKit app
#   2. with a sidebar, an open inspector, a toolbar with a search field, focused text and undo steps
#   3. while the inspector slides, while a scroll runs, from a frame drawn during a live resize, and in the middle of a frame
#   4. under an alert, with an open popover, with an open menu, and with timers, a picture and a network answer on their way.
#      An open menu must not hold up what macOS queued on the run loop with it, such as its own wake-ups for the mouse
#   5. the window made before the first poll; the last window, then the menus, the Dock and a link with no window, then a new one
#   6. a window made in the same turn takes over the closed one's autosave name, frame included
#   7. twenty rounds of two windows: the footprint levels off
# A step that takes a minute ends the run as a failure.
# SANITIZE=address runs it under AddressSanitizer (no footprint check then).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOODKIT_DIR="$ROOT/bloodkit"
TMP_DIR="$(mktemp -d /tmp/bk_closed_windows_mac.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include "bloodkit_abi.h"

#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        NSString *_bkMsg = [NSString stringWithFormat:@fmt, ##__VA_ARGS__]; \
        fprintf(stderr, "CLOSED_WINDOWS_FAIL: %s\n", _bkMsg.UTF8String); \
        fflush(stderr); \
        exit(1); \
    } \
} while (0)

#define W 900.0f
#define H 600.0f

static double g_step_began = 0;      // the watchdog's
static const char *g_last_step = "the start";
static uint64_t g_close_in_tick = 0; // the window to close from its next live frame
static int g_ticks = 0;

static double footprint(double *nonvolatile) {
    task_vm_info_data_t info;
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    CHECK(task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n) == KERN_SUCCESS, "no memory ledger");
    *nonvolatile = (double)(info.ledger_purgeable_nonvolatile + info.ledger_purgeable_novolatile_compressed) / 1048576.0;
    return (double)info.phys_footprint / 1048576.0;
}

static void draw(uint64_t h) {
    BkFrameHeader hdr;
    memset(&hdr, 0, sizeof(hdr));
    hdr.width_pt = W; hdr.height_pt = H; hdr.backing_scale = 2.0f;
    hdr.is_light_mode = 1.0f; hdr.era_progress = 5.0f; hdr.era_timeline = 1.0f;
    bk_present_frame(h, &hdr, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

void bk_macos_live_tick(uint64_t app, uint64_t h) {
    (void)app;
    g_ticks++;
    BkEvent evs[64];
    bk_poll_events(h, evs, 64, 0);
    draw(h);
    if (g_close_in_tick == h) {
        g_close_in_tick = 0;
        bk_window_destroy(h);
    }
}

/// One turn of the loop, as `ui_mac_run` does it.
static void turn(uint32_t wait_ms) {
    BkEvent evs[64];
    uint32_t n = bk_app_poll_events(evs, 64, wait_ms);
    uint64_t last = 0;
    for (uint32_t i = 0; i < n; i++) {
        if (evs[i].kind != BK_EV_FRAME_TICK || evs[i].d == last) continue;
        last = evs[i].d;
        draw(last);
    }
}

static uint32_t g_text_off = 0, g_text_len = 0;

/// What the next event of that kind says, or -1.
static int64_t polled(uint32_t kind) {
    BkEvent evs[64];
    uint32_t n = bk_app_poll_events(evs, 64, 5);
    for (uint32_t i = 0; i < n; i++) {
        if (evs[i].kind != kind) continue;
        g_text_off = evs[i].text_off;
        g_text_len = evs[i].text_len;
        return evs[i].a;
    }
    return -1;
}

static void turns(double seconds) {
    double until = CACurrentMediaTime() + seconds;
    while (CACurrentMediaTime() < until) turn(5);
}

/// macOS 27 can keep charging the last few pictures for almost eight seconds after all the windows,
/// layers and textures are gone. Wait while at least one picture is charged, up to 15 seconds.
/// The comparison still uses the full footprint, including any pictures left at the timeout.
static double settledFootprint(void) {
    const double picture = W * 2 * H * 2 * 4 / 1048576.0;
    double nonvolatile, start = CACurrentMediaTime(), elapsed;
    double low = footprint(&nonvolatile);
    do {
        turns(0.05);
        low = fmin(low, footprint(&nonvolatile));
        elapsed = CACurrentMediaTime() - start;
    } while (elapsed < 0.5 || (nonvolatile >= picture && elapsed < 15.0));
    fprintf(stderr, "after %.2f s: %.1f MiB nonvolatile, %.1f MiB minimum footprint\n", elapsed, nonvolatile, low);
    return low;
}

static uint64_t make(uint32_t style) {
    uint64_t h = bk_window_create((const uint8_t *)"Closed", 6, W, H, 300, 200, style, BK_WINF_NO_ACTIVATE);
    CHECK(h != 0, "no window");
    bk_window_set_live_tick_handle(h, 7);
    draw(h); // shows it
    turns(0.05);
    return h;
}

static NSWindow *newest(void) {
    NSWindow *w = nil;
    for (NSWindow *c in NSApp.windows) {
        if ([c isKindOfClass:NSClassFromString(@"BKWindow")] && c.isVisible && c.windowNumber > w.windowNumber) w = c;
    }
    CHECK(w != nil, "the window doesn't show");
    return w;
}

/// The window and what is in it. Weak, so each says whether it is still there.
@interface Parts : NSObject {
@public
    __weak NSWindow *window;
    __weak id delegate;
    __weak NSView *canvas;
    __weak CALayer *metal;
    __weak NSToolbar *toolbar;
    __weak NSViewController *content;
    __weak NSUndoManager *undo;
    __weak NSWindow *child;
}
@end
@implementation Parts
- (instancetype)initWithWindow:(NSWindow *)w {
    self = [super init];
    window = w;
    delegate = w.delegate;
    toolbar = w.toolbar;
    content = w.contentViewController;
    undo = [w.delegate windowWillReturnUndoManager:w];
    NSMutableArray<NSView *> *todo = [NSMutableArray arrayWithObject:w.contentView];
    while (todo.count > 0) {
        NSView *v = todo.lastObject;
        [todo removeLastObject];
        if ([v isKindOfClass:NSClassFromString(@"BKCanvasView")]) { canvas = v; break; }
        [todo addObjectsFromArray:v.subviews];
    }
    metal = [canvas valueForKey:@"metalLayer"];
    return self;
}
- (NSString *)left {
    NSMutableArray *l = [NSMutableArray array];
    if (window) [l addObject:@"window"];
    if (delegate) [l addObject:@"delegate"];
    if (canvas) [l addObject:@"canvas"];
    if (metal) [l addObject:@"metal layer"];
    if (toolbar) [l addObject:@"toolbar"];
    if (content) [l addObject:@"split view controller"];
    if (undo) [l addObject:@"undo manager"];
    if (child) [l addObject:@"sheet, popover or menu window"];
    return l.count ? [l componentsJoinedByString:@", "] : nil;
}
@end

static Parts *partsOf(NSWindow *w) { return [[Parts alloc] initWithWindow:w]; }

/// Waits for AppKit's own closing animations, at most.
static void gone(Parts *p, const char *how) {
    double until = CACurrentMediaTime() + 3.0;
    while (p.left && CACurrentMediaTime() < until) turn(5);
    CHECK(!p.left, "closed %s, still there: %@", how, p.left);
    fprintf(stderr, "ok  %s\n", how);
    g_last_step = how;
    g_step_began = CACurrentMediaTime();
}

/// A window or menu that never lets go would hold up the run for good: says after which step it is stuck, and ends it.
static void watch(void) {
    g_step_began = CACurrentMediaTime();
    static dispatch_source_t t;
    t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(0, 0));
    dispatch_source_set_timer(t, DISPATCH_TIME_NOW, NSEC_PER_SEC, 0);
    dispatch_source_set_event_handler(t, ^{
        if (CACurrentMediaTime() - g_step_began < 60.0) return;
        fprintf(stderr, "CLOSED_WINDOWS_FAIL: stuck for a minute, the last step that ended: %s\n", g_last_step);
        _exit(1);
    });
    dispatch_resume(t);
}

static int turnsUntilGone(Parts *p) {
    int n = 0;
    while (p->window && n < 400) { turn(5); n++; }
    return n;
}

static void fill(uint64_t h) {
    const char *s = "Title\0Find\0Home\0house\0";
    BkMacSplitConfig sc = {0};
    sc.flags = BK_MSPLIT_ENABLED | BK_MSPLIT_HAS_SIDEBAR | BK_MSPLIT_SIDEBAR_OPEN | BK_MSPLIT_HAS_INSPECTOR | BK_MSPLIT_INSPECTOR_OPEN;
    bk_mac_split_sync(h, &sc, NULL, 0);
    BkMacToolbarConfig tc = {0};
    tc.flags = BK_MTB_ENABLED | BK_MTB_SHOW_TITLE;
    tc.title_len = 5;
    BkMacToolbarItem ti[6];
    memset(ti, 0, sizeof(ti));
    ti[0].kind = BK_MTB_ITEM_TOGGLE_SIDEBAR;
    ti[1].kind = BK_MTB_ITEM_SIDEBAR_TRACK;
    ti[2].kind = BK_MTB_ITEM_FLEX_SPACE;
    ti[3].kind = BK_MTB_ITEM_SEARCH; ti[3].item_id = 31; ti[3].label_off = 6; ti[3].label_len = 4; ti[3].preferred_w = 180;
    ti[4].kind = BK_MTB_ITEM_INSPECTOR_TRACK;
    ti[5].kind = BK_MTB_ITEM_TOGGLE_INSPECTOR;
    bk_mac_toolbar_sync(h, &tc, ti, 6, NULL, 0, (const uint8_t *)s, 22);
    BkMacSidebarConfig bc = {0};
    bc.flags = BK_MSBL_ENABLED;
    BkMacSidebarItem bi = {0};
    bi.item_id = 41; bi.kind = BK_MSBL_ITEM_ROW; bi.label_off = 11; bi.label_len = 4; bi.symbol_off = 16; bi.symbol_len = 5;
    bk_mac_sidebar_sync(h, &bc, &bi, 1, NULL, 0, (const uint8_t *)s, 22);
    BkNativeScrollRegion r = {0};
    r.scroll_id = 51; r.flags = BK_NSV_BOUNCE_Y | BK_NSV_SHOW_IND_Y;
    r.x = r.clip_x = 240; r.y = r.clip_y = 60; r.w = r.clip_w = 300; r.h = r.clip_h = 400;
    r.content_w = 300; r.content_h = 90000; r.nav_level = -1;
    bk_native_scroll_sync(h, &r, 1, NULL, 0);
    BkNativeControl c[2];
    memset(c, 0, sizeof(c));
    c[0].control_id = 61; c[0].kind = BK_NCTL_KIND_SLIDER; c[0].x = c[0].clip_x = 620; c[0].y = c[0].clip_y = 100;
    c[0].w = c[0].clip_w = 160; c[0].h = c[0].clip_h = 24; c[0].max_val = 1; c[0].value = 0.5;
    c[1] = c[0]; c[1].control_id = 62; c[1].kind = BK_NCTL_KIND_DATE_PICKER; c[1].y = c[1].clip_y = 140;
    bk_native_controls_sync(h, c, 2, NULL, 0, NULL, 0);
    BkNativeTextField f;
    memset(&f, 0, sizeof(f));
    f.field_id = 71; f.x = f.clip_x = 620; f.y = f.clip_y = 200; f.w = f.clip_w = 160; f.h = f.clip_h = 24; f.font_size_pt = 13;
    bk_native_text_sync(h, &f, 1, NULL, 0, (const uint8_t *)s, 22);
    turns(0.1);
}

static Parts *filled(uint64_t *h) {
    *h = make(BK_WIN_STANDARD);
    fill(*h);
    Parts *p = partsOf(newest());
    CHECK(p->canvas && p->metal && p->toolbar && p->content, "the window isn't filled: %@", p.left);
    return p;
}

static NSWindow *otherWindow(NSString *cls) {
    for (NSWindow *w in NSApp.windows) if (w.isVisible && [NSStringFromClass(w.class) containsString:cls]) return w;
    return nil;
}

int main(void) {
    const bool sanitized = getenv("BK_SANITIZED") != NULL;
    bk_app_init();
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]; // no Dock icon, no focus
    uint64_t h = 0;
    watch();

    // 5a. Made before the first poll.
    h = bk_window_create((const uint8_t *)"First", 5, W, H, 300, 200, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
    bk_window_set_live_tick_handle(h, 7);
    draw(h);
    Parts *p = partsOf(newest());
    fill(h);
    bk_window_destroy(h);
    gone(p, "the first window");

    // 1. As soon as AppKit's own.
    int plain = 0;
    for (int i = 0; i < 3; i++) {
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, W, H) styleMask:15 backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed = NO;
        w.contentView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, W, H)];
        [w orderFront:nil];
        p = [[Parts alloc] init];
        p->window = w;
        turns(0.05);
        [w close];
        w = nil;
        int n = turnsUntilGone(p);
        if (n > plain) plain = n;
    }
    int ours = 0;
    for (int i = 0; i < 3; i++) {
        h = make(BK_WIN_STANDARD);
        p = partsOf(newest());
        bk_window_destroy(h);
        int n = turnsUntilGone(p);
        if (n > ours) ours = n;
        gone(p, "plain");
    }
    fprintf(stderr, "turns until the window is gone: AppKit %d, BloodKit %d\n", plain, ours);
    CHECK(ours <= plain + 1, "a closed window stays %d turns, AppKit's own %d", ours, plain);

    // 2. Everything in it.
    p = filled(&h);
    bk_native_text_set_focus(h, 71, 1);
    bk_undo_register(h, 1, (const uint8_t *)"Step", 4);
    p->undo = [p->window.delegate windowWillReturnUndoManager:p->window];
    CHECK(p->undo != nil, "no undo manager");
    turns(0.1);
    bk_window_destroy(h);
    gone(p, "with sidebar, inspector, toolbar, focused text and undo");

    p = filled(&h);
    bk_mac_toolbar_set_search_focus(h, 31, 1);
    turns(0.1);
    bk_window_destroy(h);
    gone(p, "with the search field focused");

    p = nil;
    h = make(BK_WIN_SETTINGS);
    p = partsOf(newest());
    bk_window_destroy(h);
    gone(p, "Settings");

    // 3. While something moves.
    p = filled(&h);
    bk_mac_split_toggle_inspector(h);
    turns(0.06);
    bk_window_destroy(h);
    gone(p, "while the inspector slides");

    p = filled(&h);
    bk_native_scroll_set_offset(h, 51, 0, 60000, 1);
    turns(0.05);
    bk_window_destroy(h);
    gone(p, "while it scrolls");

    p = filled(&h);
    g_ticks = 0;
    [p->window.contentView viewWillStartLiveResize];
    [p->canvas viewWillStartLiveResize];
    [p->window setContentSize:NSMakeSize(W + 40, H + 30)];
    turns(0.05);
    CHECK(g_ticks > 0, "no frame was drawn during the live resize");
    g_close_in_tick = h;
    [p->window setContentSize:NSMakeSize(W + 80, H + 60)];
    turns(0.1);
    CHECK(g_close_in_tick == 0, "the window wasn't closed from its live frame");
    gone(p, "from a frame of a live resize");

    p = filled(&h);
    BkNativeControl late = {0};
    late.control_id = 63; late.kind = BK_NCTL_KIND_SLIDER; late.x = late.clip_x = 620; late.y = late.clip_y = 240;
    late.w = late.clip_w = 160; late.h = late.clip_h = 24; late.max_val = 1;
    bk_native_controls_sync(h, &late, 1, NULL, 0, NULL, 0);
    bk_window_destroy(h);
    gone(p, "in the middle of a frame");

    // 4. With something open over it.
    p = filled(&h);
    bk_alert_show_id(h, 9, (const uint8_t *)"Sure?", 5, NULL, 0, (const uint8_t *)"Yes", 3, (const uint8_t *)"No", 2, 0);
    turns(0.5);
    p->child = p->window.attachedSheet;
    CHECK(p->child != nil, "no alert");
    bk_window_destroy(h);
    gone(p, "under an alert");

    p = filled(&h);
    BkSurfaceInfo info;
    bk_mac_popover_sync(h, 81, 1, 300, 200, 40, 20, 240, 160, 3, 1, &info);
    turns(0.4);
    p->child = otherWindow(@"Popover");
    CHECK(p->child != nil, "no popover");
    bk_window_destroy(h);
    gone(p, "with an open popover");

    p = filled(&h);
    __block BOOL closedUnderMenu = NO, queuedRan = NO, ranUnderMenu = NO;
    uint64_t mh = h;
    BkContextMenuItem mi[2];
    memset(mi, 0, sizeof(mi));
    mi[0].item_id = 1; mi[0].title_len = 4; mi[1].item_id = 2; mi[1].title_len = 4;
    // A menu that another app opens takes this one away, so it may take a few tries, spread out for when this test runs
    // beside itself. Nobody presses Escape.
    for (int i = 0; i < 20 && !closedUnderMenu; i++) {
        turns(0.02 * arc4random_uniform(20));
        CFRunLoopTimerRef t = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + 0.1, 0, 0, 0, ^(CFRunLoopTimerRef tm) {
            (void)tm;
            if (NSRunLoop.currentRunLoop.currentMode != NSEventTrackingRunLoopMode) return; // no menu is open
            closedUnderMenu = YES;
            ranUnderMenu = queuedRan;
            bk_window_destroy(mh);
        });
        CFRunLoopAddTimer(CFRunLoopGetMain(), t, kCFRunLoopCommonModes);
        queuedRan = NO;
        bk_context_menu_show(h, 300, 200, mi, 2, (const uint8_t *)"Open", 4);
        CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{ queuedRan = YES; });
        turns(0.15);
        CFRunLoopTimerInvalidate(t);
        CFRelease(t);
    }
    CHECK(closedUnderMenu, "the menu was gone before the window closed");
    CHECK(ranUnderMenu, "what was queued with the menu waited for it to close");
    gone(p, "with an open menu");

    p = filled(&h);
    const char *url = "data:text/plain,late";
    const char *file = getenv("BK_LATE_FILE");
    uint32_t req = bk_net_start(h, NULL, 0, (const uint8_t *)url, strlen(url), NULL, 0, NULL, 0, (const uint8_t *)file, strlen(file), 0, 5);
    void (*abandon)(uint32_t) = (void (*)(uint32_t))dlsym(RTLD_DEFAULT, "bk_net_abandon"); // what a closing window does
    if (abandon) abandon(req);
    const char *pic = "/System/Library/CoreServices/DefaultDesktop.heic";
    bk_texture_load_file_async(h, 3, (const uint8_t *)pic, strlen(pic), 512);
    bk_set_idle_paused(h, 0); // a running animation
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        bk_request_frame(mh, 1);
        bk_app_wake();
    });
    bk_window_destroy(h);
    gone(p, "with a timer, a picture and a network answer on their way");
    turns(0.4);
    CHECK(access(file, F_OK) == 0, "the request the closed window made didn't finish");
    BkNetStatus ns;
    CHECK(bk_net_status(req, &ns) == 0, "the answer nobody reads is kept");

    // 5b. No window at all, then a new one.
    CHECK(NSApp.windows.count == 0 || otherWindow(@"BKWindow") == nil, "a window is left");
    bk_menu_bar_begin();
    bk_menu_bar_add_item(bk_menu_bar_add_menu((const uint8_t *)"File", 4), 42, (const uint8_t *)"New Window", 10, NULL, 0, 0);
    bk_menu_bar_finish(0);
    NSMenu *files = [NSApp.mainMenu itemWithTitle:@"File"].submenu ?: NSApp.mainMenu.itemArray.lastObject.submenu;
    [files performActionForItemAtIndex:0];
    CHECK(polled(BK_EV_MENU_ACTION) == 42, "the menus are dead with no window open");
    [NSApp.delegate applicationShouldHandleReopen:NSApp hasVisibleWindows:NO];
    CHECK(polled(BK_EV_REOPEN) == 0, "a click in the Dock is lost with no window open");
    [NSApp.delegate application:NSApp openURLs:@[ [NSURL URLWithString:@"bk:link"] ]];
    CHECK(polled(BK_EV_OPEN_URL) == 0, "a link is lost with no window open");
    char link[8] = {0};
    bk_event_text_copy(0, g_text_off, g_text_len, (uint8_t *)link, 7);
    CHECK(strcmp(link, "bk:link") == 0, "the link's text is lost: %s", link);
    NSEvent *own = [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0
                                  windowNumber:0 context:nil subtype:0 data1:77 data2:0];
    [NSApp postEvent:own atStart:NO];
    turns(0.05);
    CHECK(NSApp.currentEvent.data1 == 77, "AppKit gets no events with no window open");
    p = filled(&h);
    [NSApp.delegate applicationShouldHandleReopen:NSApp hasVisibleWindows:YES];
    turns(0.05);
    bk_window_destroy(h);
    gone(p, "opened after the last one closed");

    // 6. The autosaved frame goes to the next window, even in the same turn.
    char name[48];
    snprintf(name, sizeof(name), "bk_closed_windows_test_%d", getpid()); // runs may overlap
    h = make(BK_WIN_STANDARD);
    bk_window_set_autosave_name(h, (const uint8_t *)name, strlen(name));
    NSRect want = NSMakeRect(140, 160, 777, 555);
    [newest() setFrame:want display:YES];
    turns(0.05);
    bk_window_destroy(h);
    h = make(BK_WIN_STANDARD);
    bk_window_set_autosave_name(h, (const uint8_t *)name, strlen(name));
    NSRect got = newest().frame;
    NSString *gotName = newest().frameAutosaveName;
    [NSWindow removeFrameUsingName:@(name)];
    CHECK(NSEqualRects(got, want), "the frame didn't come back: %@", NSStringFromRect(got));
    CHECK([gotName isEqualToString:@(name)], "the closed window still has the autosave name");
    bk_window_destroy(h);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:[@"NSWindow Frame " stringByAppendingString:@(name)]];
    fprintf(stderr, "ok  the next window takes the closed one's place\n");

    // 7. Twenty rounds.
    double at10 = 0, at20 = 0;
    for (int r = 1; r <= 20; r++) {
        uint64_t a = 0, b = 0;
        Parts *pa = filled(&a), *pb = filled(&b);
        bk_window_destroy(b);
        bk_window_destroy(a);
        double until = CACurrentMediaTime() + 3.0;
        while ((pa.left || pb.left) && CACurrentMediaTime() < until) turn(5);
        CHECK(!pa.left && !pb.left, "round %d, still there: %@ %@", r, pa.left, pb.left);
        g_step_began = CACurrentMediaTime();
        if (r == 10) at10 = settledFootprint();
        if (r == 20) at20 = settledFootprint();
    }
    fprintf(stderr, "footprint after 10 rounds %.1f MiB, after 20 %.1f MiB\n", at10, at20);
    CHECK(sanitized || at20 - at10 < 10.0, "20 more windows opened and closed took %.1f MiB", at20 - at10);

    fprintf(stderr, "ALL_CLOSED_WINDOWS_MAC_TESTS_PASSED\n");
    return 0;
}
EOF

SAN=()
if [[ -n "${SANITIZE:-}" ]]; then
    SAN=(-g -fsanitize="$SANITIZE")
    export BK_SANITIZED=1
fi

xcrun --sdk macosx clang -std=gnu23 -fobjc-arc -O2 -Wall -Wextra -Werror ${SAN[@]+"${SAN[@]}"} \
    -I"$BLOODKIT_DIR/mac" \
    "$TMP_DIR/harness.m" \
    "$BLOODKIT_DIR/mac/bloodkit_metal.m" \
    "$BLOODKIT_DIR/mac/bloodkit_appkit.m" \
    "$BLOODKIT_DIR/mac/bloodkit_audio.m" \
    "$BLOODKIT_DIR/mac/bloodkit_net.m" \
    -framework Cocoa -framework Metal -framework QuartzCore -framework CoreText \
    -framework CoreGraphics -framework ImageIO -framework CoreVideo -framework CoreMedia -framework IOSurface \
    -framework AVFoundation -framework AudioToolbox -framework UniformTypeIdentifiers \
    -framework UserNotifications -framework Security -framework LocalAuthentication \
    -o "$TMP_DIR/bk_closed_windows"

BK_LATE_FILE="$TMP_DIR/late.txt" "$TMP_DIR/bk_closed_windows"
