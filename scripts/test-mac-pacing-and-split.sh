#!/usr/bin/env bash
# Automated macOS Native Regression Test for:
#   1. 1-frame-per-change pacing: 10 Hz discrete wakes draw ~10 frames/s (NOT 120 fps for 0.6 s!),
#      while continuous animation (`bk_set_idle_paused(h, 0)`) still paces smoothly and pauses immediately.
#   2. Switching from a page WITH an inspector to one WITHOUT an inspector:
#      - Removes the inspector pane in-place on the live NSSplitViewController (2 arranged panes)
#      - Removes the inspector tracking separator & toggle button cleanly (no stray separator)
#      - Keeps the sidebar toggle button on the left over the sidebar (NOT in the middle of the title bar)
#      - Restores the 3-pane inspector cleanly when switching back
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOODKIT_DIR="$ROOT/bloodkit"
TMP_DIR="$(mktemp -d /tmp/bk_pacing_split_mac.XXXXXX)"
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
        fprintf(stderr, "PACING_SPLIT_FAIL: %s\n", _bkMsg.UTF8String); \
        fflush(stderr); \
        exit(1); \
    } \
} while (0)

static void pumpRunLoop(double seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([until timeIntervalSinceNow] > 0.0) {
        @autoreleasepool {
            NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                             untilDate:[NSDate dateWithTimeIntervalSinceNow:0.004]
                                                inMode:NSDefaultRunLoopMode
                                               dequeue:YES];
            if (ev) [NSApp sendEvent:ev];
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.004]];
        }
    }
}

static void syncToolbar(uint64_t h, BOOL withInspector, BOOL withAddBtn, uint32_t flags) {
    const char *strs = "AudioBooks\0Add\0plus\0";
    BkMacToolbarConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.flags = BK_MTB_ENABLED;
    cfg.title_off = 0; cfg.title_len = 10;

    BkMacToolbarItem items[8];
    memset(items, 0, sizeof(items));
    size_t n = 0;

    items[n++].kind = BK_MTB_ITEM_TOGGLE_SIDEBAR;
    items[n++].kind = BK_MTB_ITEM_SIDEBAR_TRACK;
    items[n++].kind = BK_MTB_ITEM_FLEX_SPACE;
    if (withAddBtn) {
        items[n].item_id = 42u;
        items[n].kind = BK_MTB_ITEM_BUTTON;
        items[n].flags = flags;
        items[n].tint_r = 0.75f; items[n].tint_g = 0.25f; items[n].tint_b = 0.5f; items[n].tint_a = 1.0f;
        items[n].label_off = 11; items[n].label_len = 3;
        items[n].symbol_off = 15; items[n].symbol_len = 4;
        n++;
    }
    if (withInspector) {
        items[n++].kind = BK_MTB_ITEM_INSPECTOR_TRACK;
        items[n++].kind = BK_MTB_ITEM_TOGGLE_INSPECTOR;
    }
    bk_mac_toolbar_sync(h, &cfg, items, n, NULL, 0, (const uint8_t *)strs, 20);
}

static NSToolbarItem *addButton(NSWindow *win) {
    for (NSToolbarItem *item in win.toolbar.items) if ([item.label isEqualToString:@"Add"]) return item;
    return nil;
}

static void syncSplit(uint64_t h, BOOL withInspector) {
    BkMacSplitConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.flags = BK_MSPLIT_ENABLED | BK_MSPLIT_HAS_SIDEBAR | BK_MSPLIT_SIDEBAR_OPEN;
    if (withInspector) {
        cfg.flags |= BK_MSPLIT_HAS_INSPECTOR | BK_MSPLIT_INSPECTOR_OPEN;
    }
    cfg.sidebar_min_w = 180.0f; cfg.sidebar_max_w = 320.0f; cfg.sidebar_init_w = 220.0f;
    cfg.content_min_w = 260.0f;
    cfg.inspector_min_w = 220.0f; cfg.inspector_max_w = 380.0f; cfg.inspector_init_w = 290.0f;
    bk_mac_split_sync(h, &cfg, NULL, 0);
}

static NSSplitView *findSplitView(NSView *v) {
    if (!v) return nil;
    if ([v isKindOfClass:[NSSplitView class]]) return (NSSplitView *)v;
    for (NSView *sub in v.subviews) {
        NSSplitView *f = findSplitView(sub);
        if (f) return f;
    }
    return nil;
}

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        setenv("BK_BACKGROUND", "1", 1);

        const char *title = "PacingSplitTest";
        uint64_t h = bk_window_create((const uint8_t *)title, strlen(title), 1100.0f, 700.0f, 600.0f, 400.0f, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
        CHECK(h != 0, "bk_window_create failed");
        BkFrameHeader fhdr;
        memset(&fhdr, 0, sizeof(fhdr));
        fhdr.width_pt = 1100.0f; fhdr.height_pt = 700.0f; fhdr.backing_scale = 2.0f;
        fhdr.is_light_mode = 1.0f; fhdr.era_progress = 5.0f; fhdr.era_timeline = 1.0f;
        bk_present_frame(h, &fhdr, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
        pumpRunLoop(0.10);

        NSWindow *win = NSApp.windows.firstObject;
        CHECK(win != nil, "no NSWindow");

        // --- TEST 1: 1-frame-per-change pacing (10 Hz discrete wakes != 120 fps spin!) ---
        {
            bk_set_idle_paused(h, 1u);
            pumpRunLoop(0.05);
            BkEvent evs[64];
            (void)bk_poll_events(h, evs, 64, 0u); // drain startup events

            uint32_t frameTicks = 0u;
            for (int tick = 0; tick < 8; tick++) {
                // Simulate a 10 Hz state-change redraw request (e.g. ticking player clock)
                bk_request_frame(h, 1u);
                // Immediately handle the single frame and mark idle (animating=false)
                uint32_t n = bk_poll_events(h, evs, 64, 0u);
                for (uint32_t i = 0; i < n; i++) {
                    if (evs[i].kind == BK_EV_FRAME_TICK) frameTicks++;
                }
                bk_set_idle_paused(h, 1u);
                // Wait 80 ms before next discrete state change; display link MUST NOT emit extra frames!
                pumpRunLoop(0.08);
                uint32_t extra = bk_poll_events(h, evs, 64, 0u);
                for (uint32_t i = 0; i < extra; i++) {
                    if (evs[i].kind == BK_EV_FRAME_TICK) frameTicks++;
                }
            }
            CHECK(frameTicks == 8u, "expected EXACTLY 8 frame ticks for 8 discrete state changes (no 120 fps tail!), got %u", frameTicks);
            fprintf(stderr, "PASS [1/3]: 8 discrete 12.5 Hz state changes emitted EXACTLY 8 frame ticks (0 wasted tail frames)\n");
        }

        // --- TEST 2: Continuous animation unpauses CADisplayLink and pauses immediately when done ---
        {
            BkEvent evs[64];
            (void)bk_poll_events(h, evs, 64, 0u);
            bk_set_idle_paused(h, 0u);
            uint32_t animTicks = 0u;
            NSDate *end = [NSDate dateWithTimeIntervalSinceNow:0.25];
            while ([end timeIntervalSinceNow] > 0.0) {
                pumpRunLoop(0.01);
                uint32_t n = bk_poll_events(h, evs, 64, 0u);
                for (uint32_t i = 0; i < n; i++) {
                    if (evs[i].kind == BK_EV_FRAME_TICK) animTicks++;
                }
            }
            CHECK(animTicks >= 8u, "expected continuous animation ticks when idle=false, got %u", animTicks);

            // Pause immediately and verify 0 ticks arrive over the next 150 ms
            bk_set_idle_paused(h, 1u);
            (void)bk_poll_events(h, evs, 64, 0u);
            pumpRunLoop(0.15);
            uint32_t afterPause = bk_poll_events(h, evs, 64, 0u);
            uint32_t strayTicks = 0u;
            for (uint32_t i = 0; i < afterPause; i++) {
                if (evs[i].kind == BK_EV_FRAME_TICK) strayTicks++;
            }
            CHECK(strayTicks == 0u, "expected 0 frame ticks after bk_set_idle_paused(1), got %u", strayTicks);
            fprintf(stderr, "PASS [2/3]: Continuous animation ran (%u ticks in 250ms) and paused immediately (0 stray ticks)\n", animTicks);
        }

        // --- TEST 3: Inspector -> No-Inspector -> Inspector toolbar & split view integrity ---
        {
            syncSplit(h, YES);
            syncToolbar(h, YES, YES, 0);
            pumpRunLoop(0.12);

            if (@available(macOS 26.0, *)) {
                NSToolbarItem *add = addButton(win);
                CHECK(add && add.style == NSToolbarItemStylePlain && !add.backgroundTintColor, "expected plain Add");
                syncToolbar(h, YES, YES, BK_MTB_IFLAG_PROMINENT | BK_MTB_IFLAG_HAS_TINT);
                CHECK(add == addButton(win) && add.style == NSToolbarItemStyleProminent &&
                      fabs(add.backgroundTintColor.redComponent - 0.75) < 0.01, "prominent Add missed its tint");
                syncToolbar(h, YES, YES, BK_MTB_IFLAG_PROMINENT);
                CHECK(add == addButton(win) && add.style == NSToolbarItemStyleProminent && !add.backgroundTintColor,
                      "prominent Add kept an old tint instead of the system accent");
                syncToolbar(h, YES, YES, BK_MTB_IFLAG_PROMINENT | BK_MTB_IFLAG_HAS_TINT);
                syncToolbar(h, YES, YES, 0);
                CHECK(add == addButton(win) && add.style == NSToolbarItemStylePlain && !add.backgroundTintColor,
                      "plain Add kept its prominent background or changed identity");
            }

            NSSplitView *svBefore = findSplitView(win.contentView);
            CHECK(svBefore != nil, "NSSplitView missing on 3-pane page");
            CHECK(svBefore.arrangedSubviews.count == 3u, "expected 3 split panes with inspector, got %lu",
                  (unsigned long)svBefore.arrangedSubviews.count);

            BkMacSplitLayout sl3;
            bk_mac_split_layout(h, &sl3);
            CHECK(sl3.active != 0u && sl3.sidebar_visible != 0u && sl3.inspector_visible != 0u,
                  "3-pane layout wrong: active=%u sb=%u in=%u", sl3.active, sl3.sidebar_visible, sl3.inspector_visible);

            // The canvas has the focus and lies outside the split view; AppKit must still find the split view's
            // controller, or it calls the button Show Sidebar while the sidebar is open.
            for (NSView *v in win.contentView.subviews) if ([v isKindOfClass:NSClassFromString(@"BKCanvasView")]) [win makeFirstResponder:v];
            [win.toolbar validateVisibleItems];
            for (NSToolbarItem *it in win.toolbar.items) {
                SEL act = it.action;
                if (act != @selector(toggleSidebar:) && act != @selector(toggleInspector:)) continue;
                NSString *want = act == @selector(toggleSidebar:) ? @"Hide Sidebar" : @"Hide Inspector";
                CHECK(it.enabled && [it.toolTip isEqualToString:want], "an open pane's button says '%@' (enabled %d), want '%@'",
                      it.toolTip, it.enabled, want);
            }

            // Switch to a destination WITHOUT an inspector and WITHOUT extra buttons (like Settings/Stats)
            syncSplit(h, NO);
            syncToolbar(h, NO, NO, 0);
            pumpRunLoop(0.12);

            NSSplitView *svAfter = findSplitView(win.contentView);
            CHECK(svAfter == svBefore, "removing inspector unnecessarily destroyed NSSplitView!");
            CHECK(svAfter.arrangedSubviews.count == 2u, "expected 2 split panes without inspector, got %lu",
                  (unsigned long)svAfter.arrangedSubviews.count);

            BkMacSplitLayout sl2;
            bk_mac_split_layout(h, &sl2);
            CHECK(sl2.active != 0u && sl2.sidebar_visible != 0u && sl2.inspector_visible == 0u,
                  "2-pane layout wrong: active=%u sb=%u in=%u", sl2.active, sl2.sidebar_visible, sl2.inspector_visible);
            CHECK(fabsf((sl2.sidebar_w + sl2.content_w) - 1100.0f) <= 4.0f,
                  "content pane did not expand to fill removed inspector: sb=%.1f ct=%.1f", sl2.sidebar_w, sl2.content_w);

            NSToolbar *tb = win.toolbar;
            CHECK(tb != nil, "NSToolbar missing");
            BOOL hasSidebarTrack = NO;
            BOOL hasInspectorTrack = NO;
            BOOL hasInspectorToggle = NO;
            NSTrackingSeparatorToolbarItem *sbTrack = nil;
            for (NSToolbarItem *it in tb.items) {
                if ([it.itemIdentifier isEqualToString:@"bk.tb.track.sidebar"]) {
                    hasSidebarTrack = YES;
                    if ([it isKindOfClass:[NSTrackingSeparatorToolbarItem class]]) {
                        sbTrack = (NSTrackingSeparatorToolbarItem *)it;
                    }
                }
                if ([it.itemIdentifier isEqualToString:@"bk.tb.track.inspector"]) hasInspectorTrack = YES;
                if ([it.itemIdentifier isEqualToString:NSToolbarToggleInspectorItemIdentifier]) hasInspectorToggle = YES;
            }
            CHECK(hasSidebarTrack, "sidebar tracking separator missing after leaving inspector page");
            CHECK(!hasInspectorTrack && !hasInspectorToggle,
                  "stray inspector toolbar item left behind (track=%d toggle=%d)!", hasInspectorTrack, hasInspectorToggle);
            CHECK(sbTrack != nil && sbTrack.splitView == svAfter && sbTrack.dividerIndex == 0,
                  "sidebar tracking separator not attached to live NSSplitView divider 0!");

            // Also verify the sidebar toggle button's ACTUAL titlebar frame sits on the left (x < sidebar_w + 20),
            // NOT in the middle of the title bar (~550 pt)!
            NSView *themeFrame = win.contentView.superview;
            __block CGFloat sbBtnMidX = -1.0;
            void (^findSidebarBtn)(NSView *) = nil;
            __block __weak void (^weakFind)(NSView *) = nil;
            findSidebarBtn = ^(NSView *v) {
                if ([v isKindOfClass:[NSButton class]]) {
                    NSButton *b = (NSButton *)v;
                    NSString *idStr = b.identifier ?: @"";
                    NSString *axLbl = [b accessibilityLabel] ?: @"";
                    if ([idStr containsString:@"Sidebar"] || [axLbl containsString:@"Sidebar"] ||
                        b.action == @selector(toggleSidebar:)) {
                        NSRect wr = [b convertRect:b.bounds toView:nil];
                        if (wr.size.width > 4.0) sbBtnMidX = NSMidX(wr);
                    }
                }
                for (NSView *sub in v.subviews) {
                    if (weakFind) weakFind(sub);
                }
            };
            weakFind = findSidebarBtn;
            if (themeFrame) findSidebarBtn(themeFrame);
            if (sbBtnMidX >= 0.0) {
                CHECK(sbBtnMidX < sl2.sidebar_w + 30.0,
                      "sidebar toggle button jumped into middle of title bar! midX=%.1f (sidebar_w=%.1f)",
                      sbBtnMidX, sl2.sidebar_w);
            }

            // Switch BACK to a destination WITH an inspector and confirm 3 panes + both separators return cleanly
            syncSplit(h, YES);
            syncToolbar(h, YES, YES, 0);
            pumpRunLoop(0.12);

            CHECK(svAfter.arrangedSubviews.count == 3u, "expected 3 split panes after returning to inspector page, got %lu",
                  (unsigned long)svAfter.arrangedSubviews.count);
            BOOL backHasInspTrack = NO;
            for (NSToolbarItem *it in tb.items) {
                if ([it.itemIdentifier isEqualToString:@"bk.tb.track.inspector"] &&
                    [it isKindOfClass:[NSTrackingSeparatorToolbarItem class]]) {
                    NSTrackingSeparatorToolbarItem *tr = (NSTrackingSeparatorToolbarItem *)it;
                    if (tr.splitView == svAfter && tr.dividerIndex == 1) backHasInspTrack = YES;
                }
            }
            CHECK(backHasInspTrack, "inspector tracking separator not re-bound to divider 1 on return!");
            fprintf(stderr, "PASS [3/3]: Inspector -> No-Inspector -> Inspector keeps NSSplitView live, removes stray separator, and keeps sidebar tracking bound\n");
        }

        bk_window_destroy(h);
        fprintf(stderr, "ALL_PACING_SPLIT_MAC_TESTS_PASSED\n");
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
    -o "$TMP_DIR/test_pacing_split_mac"

"$TMP_DIR/test_pacing_split_mac"
