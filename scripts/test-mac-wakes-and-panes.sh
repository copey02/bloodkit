#!/usr/bin/env bash
# Mac host test: no change waits to be drawn, one change draws one frame, and the panes keep what the person chose.
#   1. An open menu or a held control stops the app's loop. Changes are still drawn, one frame each, and rest is free.
#   2. A change right after the last step of an animation is drawn too.
#   3. A sidebar row picked while the app still answers the one before stays picked.
#   4. Slides and resizes end without a tail of equal frames, and a page change in the middle of one spoils no width.
#   5. An inspector that goes and comes back is as wide, and as hidden, as the person left it.
#   6. A loading row is the system's spinner: it turns without a tick, stops when it is out of sight, and goes away.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOODKIT_DIR="$ROOT/bloodkit"
TMP_DIR="$(mktemp -d /tmp/bk_wakes_mac.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        NSString *_bkMsg = [NSString stringWithFormat:@fmt, ##__VA_ARGS__]; \
        fprintf(stderr, "WAKES_PANES_FAIL (line %d): %s\n", __LINE__, _bkMsg.UTF8String); \
        fflush(stderr); \
        exit(1); \
    } \
} while (0)

// The app's side of a live tick. `appBusy` is an app that waits for the menu itself, so it cannot answer.
static uint32_t liveTicks = 0, liveEvents = 0;
static BOOL appBusy = NO;
static uint32_t asksForMore = 0;  // frames that ask for one more while they are drawn
static uint32_t page = 0;  // the split flags the app wants now
static void syncSplit(uint64_t h, uint32_t extra);
static BOOL hasSplit = NO;
void bk_macos_live_tick(uint64_t app, uint64_t win) {
    (void)app;
    liveTicks++;
    if (appBusy) return;
    BkEvent evs[64];
    liveEvents += bk_poll_events(win, evs, 64, 0u);
    if (asksForMore > 0u) { asksForMore--; bk_request_frame(win, 1u); }
    BkMacSplitLayout l = {0};
    if (hasSplit) {
        syncSplit(win, page);
        bk_mac_split_layout(win, &l);
    }
    bk_set_idle_paused(win, l.animating != 0u ? 0u : 1u);
}

static void runLoopIn(NSRunLoopMode mode, double seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (until.timeIntervalSinceNow > 0.0) {
        @autoreleasepool {
            NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:mode dequeue:YES];
            if (ev) [NSApp sendEvent:ev];
        }
    }
}

static uint32_t drain(uint64_t h) {
    BkEvent evs[64];
    uint32_t ticks = 0, n;
    while ((n = bk_poll_events(h, evs, 64, 0u)) > 0) {
        for (uint32_t i = 0; i < n; i++) if (evs[i].kind == BK_EV_FRAME_TICK) ticks++;
    }
    return ticks;
}

static void after(double s, dispatch_block_t b) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(s * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
}

static void testNestedLoops(uint64_t h) {
    drain(h);
    bk_set_idle_paused(h, 1u);
    for (NSRunLoopMode mode in @[NSEventTrackingRunLoopMode, NSModalPanelRunLoopMode]) {
        liveTicks = 0; liveEvents = 0;
        runLoopIn(mode, 0.2);
        CHECK(liveTicks == 0, "%@: %u frames with nothing to draw", mode, liveTicks);
        for (int i = 0; i < 5; i++) after(0.05 + 0.08 * i, ^{ bk_request_frame(h, 1u); });
        runLoopIn(mode, 0.6);
        CHECK(liveTicks == 5, "%@: 5 changes drew %u frames", mode, liveTicks);
        CHECK(drain(h) == 0, "%@: a change is still waiting", mode);
    }

    // The frame itself asks for another one, as an app does that works in steps. What comes later is still drawn.
    for (NSRunLoopMode mode in @[NSEventTrackingRunLoopMode, NSModalPanelRunLoopMode]) {
        liveTicks = 0; asksForMore = 1u;
        for (int i = 0; i < 5; i++) after(0.05 + 0.08 * i, ^{ bk_request_frame(h, 1u); });
        runLoopIn(mode, 0.6);
        CHECK(liveTicks == 6, "%@: 5 changes and one more frame drew %u frames", mode, liveTicks);
        CHECK(drain(h) == 0, "%@: a change is still waiting", mode);
    }

    // The app opened a panel with a blocking call: nobody can draw, and asking 120 times a second would not help.
    appBusy = YES; liveTicks = 0;
    after(0.02, ^{ bk_request_frame(h, 1u); });
    runLoopIn(NSModalPanelRunLoopMode, 0.4);
    CHECK(liveTicks >= 1 && liveTicks <= 2, "an app that cannot draw was asked %u times", liveTicks);
    appBusy = NO;
    CHECK(drain(h) == 1, "the change was lost while the app could not draw");

    // A menu that opens inside the app's wait takes the event that ends it. The wait has to end all the same.
    appBusy = YES;
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopDefaultMode, ^{
        after(0.05, ^{ bk_request_frame(h, 1u); });
        runLoopIn(NSEventTrackingRunLoopMode, 0.2);
    });
    double t0 = CACurrentMediaTime();
    BkEvent evs[64];
    uint32_t n = bk_poll_events(h, evs, 64, 3000u);
    double took = CACurrentMediaTime() - t0;
    appBusy = NO;
    CHECK(n > 0 && took < 1.0, "the app slept %.2f s with %u events waiting", took, n);
    drain(h);
    fprintf(stderr, "PASS: changes under an open menu or panel are drawn, one frame each\n");
}

static uint32_t framesOver(uint64_t h, double seconds) {
    uint32_t n = 0;
    for (NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds]; until.timeIntervalSinceNow > 0.0;) {
        runLoopIn(NSDefaultRunLoopMode, 0.005);
        n += drain(h);
    }
    return n;
}

static void testWakeAfterLastStep(uint64_t h, NSWindow *win) {
    drain(h);
    // The window grew, and that step drew. Then something changed, and no other step follows.
    NSRect f = win.frame;
    f.size.width += 20.0;
    liveTicks = 0;
    [win setFrame:f display:YES];
    [CATransaction flush];
    CHECK(liveTicks > 0, "the resize step drew nothing");
    drain(h);
    bk_request_frame(h, 1u);
    CHECK(framesOver(h, 0.3) == 1, "a change right after the last step did not draw exactly one frame");
    CHECK(framesOver(h, 0.2) == 0, "frames at rest");
    fprintf(stderr, "PASS: a change right after an animation's last step is drawn once\n");
}

static NSView *findView(NSView *v, Class cls) {
    if ([v isKindOfClass:cls]) return v;
    for (NSView *sub in v.subviews) {
        NSView *f = findView(sub, cls);
        if (f) return f;
    }
    return nil;
}

static void syncSplit(uint64_t h, uint32_t extra) {
    BkMacSplitConfig cfg = {0};
    cfg.flags = BK_MSPLIT_ENABLED | BK_MSPLIT_HAS_SIDEBAR | BK_MSPLIT_SIDEBAR_OPEN | extra;
    cfg.sidebar_min_w = 180.0f; cfg.sidebar_max_w = 320.0f; cfg.sidebar_init_w = 220.0f;
    cfg.content_min_w = 260.0f;
    cfg.inspector_min_w = 220.0f; cfg.inspector_max_w = 380.0f; cfg.inspector_init_w = 290.0f;
    bk_mac_split_sync(h, &cfg, NULL, 0);
    hasSplit = YES;
}

static void syncSidebar(uint64_t h, uint32_t selected, size_t rows) {
    BkMacSidebarConfig cfg = {0};
    cfg.flags = BK_MSBL_ENABLED | BK_MSBL_HAS_SELECTION;
    cfg.selected_id = selected;
    BkMacSidebarItem items[4] = {0};
    for (uint32_t i = 0; i < rows; i++) {
        items[i].item_id = i + 1u;
        items[i].kind = BK_MSBL_ITEM_ROW;
        items[i].label_len = 3;
    }
    bk_mac_sidebar_sync(h, &cfg, items, rows, NULL, 0, (const uint8_t *)"Row", 3);
}

static uint32_t pickedRow(uint64_t h) {
    BkMacSidebarPoll p = {0};
    bk_mac_sidebar_poll(h, &p);
    return (p.flags & BK_MSBL_POLL_SELECTED) != 0u ? p.selected_id : 0u;
}

static void testQuickPicks(uint64_t h, NSWindow *win) {
    syncSplit(h, 0u);
    syncSidebar(h, 1u, 3);
    runLoopIn(NSDefaultRunLoopMode, 0.1);
    NSOutlineView *list = (NSOutlineView *)findView(win.contentView, NSOutlineView.class);
    CHECK(list != nil && list.selectedRow == 0, "the sidebar did not start on row 1");
    void (^pick)(NSUInteger) = ^(NSUInteger row) {
        [list selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    };
    pick(1);
    CHECK(pickedRow(h) == 2u, "the app did not hear about row 2");
    pick(2);                // before the app has answered row 2
    syncSidebar(h, 2u, 3);  // its answer
    CHECK(list.selectedRow == 2, "the app's answer to the row before undid the newer pick");
    CHECK(pickedRow(h) == 3u, "the newer pick never reached the app");
    syncSidebar(h, 3u, 3);
    CHECK(list.selectedRow == 2 && pickedRow(h) == 0u, "the sidebar did not settle on row 3");

    pick(0);
    syncSidebar(h, 3u, 4);  // the list itself changes under a pick the app has not read
    CHECK(list.selectedRow == 0 && pickedRow(h) == 1u, "a new row undid the pick");
    syncSidebar(h, 2u, 4);
    CHECK(list.selectedRow == 1, "the app can no longer choose the row");
    fprintf(stderr, "PASS: the newest sidebar pick wins\n");
}

static BkMacSplitLayout panes(uint64_t h) {
    BkMacSplitLayout l;
    bk_mac_split_layout(h, &l);
    return l;
}

/// What an app does with every frame: sync, read, draw. Returns when nothing more is asked for.
static uint32_t runApp(uint64_t h, uint32_t flags, double seconds) {
    page = flags;
    uint32_t frames = 0;
    BOOL more = YES;
    for (NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds]; until.timeIntervalSinceNow > 0.0;) {
        BkEvent evs[64];
        uint32_t n = bk_poll_events(h, evs, 64, more ? 8u : 20u);
        if (n == 0 && !more) continue;
        frames++;
        syncSplit(h, page);
        more = panes(h).animating != 0u;
        bk_set_idle_paused(h, more ? 0u : 1u);
    }
    return frames;
}

static const uint32_t kWith = BK_MSPLIT_HAS_INSPECTOR | BK_MSPLIT_INSPECTOR_OPEN;

static void testPanes(uint64_t h, NSWindow *win) {
    NSSplitView *split = (NSSplitView *)findView(win.contentView, NSSplitView.class);
    CHECK(split != nil, "no split view");

    // Coming and going.
    runApp(h, kWith, 0.3);
    CHECK(fabsf(panes(h).inspector_w - 290.0f) < 2.0f, "the inspector starts %.0f wide", panes(h).inspector_w);
    [split setPosition:split.bounds.size.width - 350.0 ofDividerAtIndex:1];
    runApp(h, kWith, 0.2);
    CHECK(fabsf(panes(h).inspector_w - 350.0f) < 2.0f, "the divider did not move: %.0f", panes(h).inspector_w);
    uint32_t frames = runApp(h, 0u, 0.5);
    CHECK(panes(h).inspector_visible == 0u && frames <= 4u, "a page without inspector: visible %u, %u frames", panes(h).inspector_visible, frames);
    frames = runApp(h, kWith, 0.5);
    CHECK(fabsf(panes(h).inspector_w - 350.0f) < 2.0f, "the inspector came back %.0f wide, not 350", panes(h).inspector_w);
    CHECK(frames <= 4u, "the inspector came back in %u frames", frames);
    CHECK(fabsf(panes(h).sidebar_w - 220.0f) < 2.0f, "the sidebar became %.0f wide", panes(h).sidebar_w);

    // Hidden stays hidden.
    bk_mac_split_toggle_inspector(h);
    liveTicks = 0;
    frames = runApp(h, kWith, 0.8);
    CHECK(panes(h).inspector_collapsed == 1u && panes(h).animating == 0u, "the inspector did not hide");
    CHECK(liveTicks >= 2u, "the slide was not drawn");
    CHECK(frames <= 12u, "%u frames besides the %u steps of the slide", frames, liveTicks);
    runApp(h, 0u, 0.2);
    runApp(h, BK_MSPLIT_HAS_INSPECTOR, 0.3);
    CHECK(panes(h).inspector_collapsed == 1u && panes(h).inspector_visible == 0u, "a hidden inspector came back");
    bk_mac_split_toggle_inspector(h);
    runApp(h, kWith, 0.8);
    CHECK(fabsf(panes(h).inspector_w - 350.0f) < 2.0f, "shown again it is %.0f wide", panes(h).inspector_w);

    // A page change while the sidebar slides.
    for (int i = 0; i < 3; i++) {
        bk_mac_split_toggle_sidebar(h);  // hides
        runApp(h, kWith, 0.7);
        CHECK(panes(h).sidebar_visible == 0u, "the sidebar did not hide");
        __block BkMacSplitLayout mid;
        bk_mac_split_toggle_sidebar(h);  // shows
        after(0.08, ^{ mid = panes(h); page = 0u; bk_request_frame(h, 1u); });
        runApp(h, kWith, 0.9);
        CHECK(mid.animating == 1u && mid.sidebar_x + mid.sidebar_w < 215.0f, "not in a slide: x %.0f, %.0f wide", mid.sidebar_x, mid.sidebar_w);
        BkMacSplitLayout l = panes(h);
        CHECK(l.inspector_visible == 0u && l.animating == 0u, "the inspector never went");
        CHECK(fabsf(l.sidebar_w - 220.0f) < 2.0f, "round %d: the sidebar became %.0f wide", i, l.sidebar_w);
        bk_mac_split_toggle_sidebar(h);
        runApp(h, 0u, 0.7);
        bk_mac_split_toggle_sidebar(h);
        after(0.08, ^{
            syncSplit(h, BK_MSPLIT_HAS_INSPECTOR);  // one that is to come back hidden
            mid = panes(h);
            page = kWith;
            bk_request_frame(h, 1u);
        });
        runApp(h, 0u, 0.9);
        CHECK(mid.animating == 1u && mid.inspector_collapsed == 1u, "an inspector that waits must not count as open");
        l = panes(h);
        CHECK(fabsf(l.sidebar_w - 220.0f) < 2.0f && fabsf(l.inspector_w - 350.0f) < 2.0f,
              "round %d: sidebar %.0f and inspector %.0f wide", i, l.sidebar_w, l.inspector_w);
    }

    // A resize is one step, and nothing after it.
    runApp(h, kWith, 0.3);
    NSRect f = win.frame;
    f.size.width -= 80.0;
    liveTicks = 0;
    [win setFrame:f display:YES];
    frames = runApp(h, kWith, 0.5);
    CHECK(frames + liveTicks >= 1u && frames + liveTicks <= 3u, "one resize drew %u frames", frames + liveTicks);

    hasSplit = NO;  // from here on the live tick leaves the split alone
    // The app's own new width beats the one that was dragged.
    BkMacSplitConfig cfg = {0};
    cfg.flags = BK_MSPLIT_ENABLED | BK_MSPLIT_HAS_SIDEBAR | BK_MSPLIT_SIDEBAR_OPEN;
    cfg.inspector_min_w = 220.0f; cfg.inspector_max_w = 380.0f; cfg.inspector_init_w = 250.0f;
    cfg.sidebar_min_w = 180.0f; cfg.sidebar_max_w = 320.0f; cfg.sidebar_init_w = 220.0f;
    bk_mac_split_sync(h, &cfg, NULL, 0);
    cfg.flags |= kWith;
    bk_mac_split_sync(h, &cfg, NULL, 0);
    CHECK(fabsf(panes(h).inspector_w - 250.0f) < 2.0f, "the app asked for 250 and got %.0f", panes(h).inspector_w);
    fprintf(stderr, "PASS: panes keep their widths and choices, and come to rest without extra frames\n");
}

static BOOL spins(NSProgressIndicator *sp) { return [[sp valueForKey:@"bkSpins"] boolValue]; }

static void testSpinner(uint64_t h, NSWindow *win) {
    BkNativeControl c[2] = {0};
    const char *label = "FetchingSaving";
    for (int i = 0; i < 2; i++) {
        c[i].control_id = 500u + (uint32_t)i; c[i].kind = BK_NCTL_KIND_SPINNER;
        c[i].x = 300.0f; c[i].y = 100.0f + 40.0f * (float)i; c[i].w = 16.0f; c[i].h = 16.0f;
        c[i].clip_x = c[i].x - 4.0f; c[i].clip_y = c[i].y - 4.0f; c[i].clip_w = 24.0f; c[i].clip_h = 24.0f;
        c[i].label_off = i ? 8u : 0u; c[i].label_len = i ? 6u : 8u;
    }
    c[1].flags = BK_NCTL_OCCLUDED;
    bk_native_controls_sync(h, c, 2, NULL, 0, (const uint8_t *)label, strlen(label));
    NSProgressIndicator *sp = (NSProgressIndicator *)findView(win.contentView, NSProgressIndicator.class);
    CHECK(sp && spins(sp) && !sp.isHiddenOrHasHiddenAncestor && sp.indeterminate, "no spinner");
    CHECK(NSWidth(sp.frame) == 16.0 && [sp.accessibilityLabel isEqualToString:@"Fetching"], "wrong spinner");
    NSPoint mid = [sp convertPoint:NSMakePoint(8.0, 8.0) toView:win.contentView.superview];
    NSView *hit = [win.contentView hitTest:mid];
    CHECK(hit && [hit ancestorSharedWithView:sp] != sp, "the spinner took a click");
    BKCanvasView *canvas = bk_slot_get(h)->canvas;
    NSUInteger found = 0, hidden = 0;
    for (id kid in canvas.accessibilityChildren) if (kid == sp || [NSAccessibilityUnignoredAncestor(sp) isEqual:kid]) found++;
    for (NSView *clip in canvas.controlHost.subviews) {
        NSProgressIndicator *other = (NSProgressIndicator *)findView(clip, NSProgressIndicator.class);
        if (other && clip.hidden && !spins(other)) hidden++;
    }
    CHECK(found == 1u, "VoiceOver finds the spinner %lu times", (unsigned long)found);
    CHECK(hidden == 1u, "the spinner out of sight still turns");
    bk_set_idle_paused(h, 1u);
    runLoopIn(NSDefaultRunLoopMode, 0.1);
    drain(h);
    runLoopIn(NSDefaultRunLoopMode, 0.4);
    uint32_t ticks = drain(h);
    CHECK(ticks == 0u, "a turning spinner cost %u ticks", ticks);

    c[0].flags = BK_NCTL_OCCLUDED;
    bk_native_controls_sync(h, c, 2, NULL, 0, (const uint8_t *)label, strlen(label));
    CHECK(!spins(sp) && sp.isHiddenOrHasHiddenAncestor, "a covered spinner still turns");
    c[0].flags = 0u;
    bk_native_controls_sync(h, c, 1, NULL, 0, (const uint8_t *)label, strlen(label));
    CHECK(spins(sp) && !sp.isHiddenOrHasHiddenAncestor, "the spinner did not come back");
    bk_native_controls_sync(h, NULL, 0, NULL, 0, NULL, 0);
    CHECK(!findView(win.contentView, NSProgressIndicator.class), "the spinner stayed");
    fprintf(stderr, "PASS: the loading row's spinner turns for free, and stops out of sight\n");
}

int main(void) {
    @autoreleasepool {
        setenv("BK_BACKGROUND", "1", 1);
        const char *title = "WakesPanesTest";
        uint64_t h = bk_window_create((const uint8_t *)title, strlen(title), 1100.0f, 700.0f, 600.0f, 400.0f, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
        CHECK(h != 0, "bk_window_create failed");
        bk_window_set_live_tick_handle(h, 1u);
        BkFrameHeader fhdr = {0};
        fhdr.width_pt = 1100.0f; fhdr.height_pt = 700.0f; fhdr.backing_scale = 2.0f;
        fhdr.is_light_mode = 1.0f; fhdr.era_progress = 5.0f; fhdr.era_timeline = 1.0f;
        bk_present_frame(h, &fhdr, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
        runLoopIn(NSDefaultRunLoopMode, 0.3);

        testNestedLoops(h);
        testWakeAfterLastStep(h, NSApp.windows.firstObject);
        testQuickPicks(h, NSApp.windows.firstObject);
        testPanes(h, NSApp.windows.firstObject);
        testSpinner(h, NSApp.windows.firstObject);

        bk_window_destroy(h);
        fprintf(stderr, "ALL_WAKES_AND_PANES_MAC_TESTS_PASSED\n");
        return 0;
    }
}
EOF

xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions \
    -I"$BLOODKIT_DIR/mac" \
    "$TMP_DIR/harness.m" \
    "$BLOODKIT_DIR/mac/bloodkit_metal.m" \
    "$BLOODKIT_DIR/mac/bloodkit_appkit.m" \
    "$BLOODKIT_DIR/mac/bloodkit_audio.m" \
    -framework Cocoa -framework Metal -framework QuartzCore -framework CoreText \
    -framework CoreGraphics -framework CoreImage -framework CoreVideo -framework IOSurface \
    -framework AVFoundation -framework AudioToolbox -framework UniformTypeIdentifiers \
    -framework UserNotifications -framework ImageIO \
    -framework CoreMedia -framework MediaPlayer -framework Security -framework LocalAuthentication \
    -o "$TMP_DIR/test_wakes_panes_mac"

"$TMP_DIR/test_wakes_panes_mac"
