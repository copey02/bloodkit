#!/usr/bin/env bash
set -euo pipefail

# Native macOS regression test for:
# 1. Cancellable 0 Hz idle timers (bk_timer_schedule / bk_timer_cancel / replace / window destroy cleanup)
# 2. Thread-safe background-to-UI wake messages (bk_post_user_message from a real background GCD queue waking poll_events_wait)
# 3. Hiding and showing the app reaches every window once, and losing or gaining focus sends no lifecycle event

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMPDIR_WORK="$(mktemp -d /tmp/bk_effects_wake.XXXXXX)"
trap 'rm -rf "$TMPDIR_WORK"' EXIT

HARNESS="$TMPDIR_WORK/test_effects_wake.m"
BIN="$TMPDIR_WORK/test_effects_wake"

cat > "$HARNESS" <<'EOF'
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <dispatch/dispatch.h>
#import <stdio.h>
#import <string.h>
#import "bloodkit/mac/bloodkit_abi.h"

int main(void) {
    @autoreleasepool {
        const char *title = "EffectsWakeTest";
        uint64_t win = bk_window_create((const uint8_t *)title, strlen(title), 640.0f, 480.0f, 320.0f, 240.0f, BK_WIN_HEADLESS, 0u);
        if (win == 0) {
            fprintf(stderr, "FAIL: bk_window_create headless returned 0\n");
            return 1;
        }

        // Drain any startup events
        BkEvent evs[64];
        (void)bk_poll_events(win, evs, 64, 0u);

        // --------------------------------------------------------------------
        // Test 1: One-shot timer wakes 0 Hz idle bk_poll_events + cancel works
        // --------------------------------------------------------------------
        bk_timer_schedule(win, 101u, 35u);
        bk_timer_schedule(win, 102u, 25u);
        bk_timer_cancel(win, 102u); // must never fire!
        // Replace timer 103: first 20ms, replaced immediately with 70ms -> must fire ONCE
        bk_timer_schedule(win, 103u, 20u);
        bk_timer_schedule(win, 103u, 70u);

        int fired101 = 0, fired102 = 0, fired103 = 0;
        double t0 = CACurrentMediaTime();
        while (CACurrentMediaTime() - t0 < 0.25) {
            (void)bk_poll_events(win, evs, 64, 25u);
            uint32_t kind = 0, a = 0, b = 0, cnt = 0;
            while (bk_async_pop_next(win, &kind, &a, &b, &cnt)) {
                if (kind == BK_ASYNC_TIMER) {
                    if (a == 101u) fired101++;
                    else if (a == 102u) fired102++;
                    else if (a == 103u) fired103++;
                }
            }
            if (fired101 >= 1 && fired103 >= 1 && (CACurrentMediaTime() - t0) > 0.12) break;
        }
        if (fired101 != 1 || fired102 != 0 || fired103 != 1) {
            fprintf(stderr, "FAIL [1/5]: timers fired101=%d fired102=%d fired103=%d\n", fired101, fired102, fired103);
            return 1;
        }
        printf("PASS [1/5]: bk_timer_schedule + bk_timer_cancel + replace (0 Hz idle wake)\n");

        // --------------------------------------------------------------------
        // Test 2: Background GCD thread wakes 0 Hz idle bk_poll_events with UTF-8 payload
        // --------------------------------------------------------------------
        const uint32_t kTag = 0xCAFEBABEu;
        const uint32_t kArg = 77u;
        const char *kPayload = "{\"episode\":\"ep_42\",\"pos\":123.5}";

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_MSEC)),
                       dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            bk_post_user_message(0, kTag, kArg, (const uint8_t *)kPayload, strlen(kPayload));
        });

        double wt0 = CACurrentMediaTime();
        BOOL gotMsg = NO;
        double wakeLatencyMs = 0.0;
        while (CACurrentMediaTime() - wt0 < 0.5) {
            (void)bk_poll_events(win, evs, 64, 400u);
            uint32_t kind = 0, a = 0, b = 0, cnt = 0;
            while (bk_async_pop_next(win, &kind, &a, &b, &cnt)) {
                if (kind == BK_ASYNC_WAKE && a == kTag && b == kArg) {
                    uint8_t buf[256] = {0};
                    uint32_t len = bk_async_current_bytes(0u, buf, sizeof(buf) - 1);
                    if (len == strlen(kPayload) && memcmp(buf, kPayload, len) == 0) {
                        gotMsg = YES;
                        wakeLatencyMs = (CACurrentMediaTime() - wt0) * 1000.0;
                    }
                }
            }
            if (gotMsg) break;
        }
        if (!gotMsg || wakeLatencyMs > 200.0) {
            fprintf(stderr, "FAIL [2/5]: bg wake gotMsg=%d latency=%.1fms\n", (int)gotMsg, wakeLatencyMs);
            return 1;
        }
        printf("PASS [2/5]: bk_post_user_message from background thread woke idle poll in %.1f ms\n", wakeLatencyMs);

        // --------------------------------------------------------------------
        // Test 3: Native macOS VoiceOver NSAccessibilityCustomAction ("Move Up" / "Move Down")
        // --------------------------------------------------------------------
        const char *axTitle = "ReorderAxTest";
        uint64_t axWin = bk_window_create((const uint8_t *)axTitle, strlen(axTitle), 640.0f, 480.0f, 320.0f, 240.0f, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
        if (axWin == 0) {
            fprintf(stderr, "FAIL [3/5]: bk_window_create no-activate returned 0\n");
            return 1;
        }
        BkNativeReorderRow rrows[3];
        BkAxNode ax[3];
        const char *labels[3] = { "Track A", "Track B", "Track C" };
        char strBuf[128];
        uint32_t strOff = 0;
        for (uint32_t i = 0; i < 3; i++) {
            memset(&rrows[i], 0, sizeof(rrows[i]));
            rrows[i].row_id = 500u + i;
            rrows[i].col_id_hash = 0xAABBCCDDu;
            rrows[i].row_index = i;
            rrows[i].total_rows = 3u;
            rrows[i].x = 10; rrows[i].y = 40 + (float)i * 44.0f; rrows[i].w = 600; rrows[i].h = 44;

            memset(&ax[i], 0, sizeof(ax[i]));
            int n = snprintf(strBuf + strOff, sizeof(strBuf) - strOff, "%s", labels[i]);
            ax[i].id = 500u + i;
            ax[i].role = 15u;
            ax[i].z_index = 20;
            ax[i].x = 10; ax[i].y = 40 + (float)i * 44.0f; ax[i].w = 600; ax[i].h = 44;
            ax[i].label_off = strOff; ax[i].label_len = (uint32_t)n;
            strOff += (uint32_t)n;
        }
        bk_set_a11y_nodes(axWin, ax, 3, (const uint8_t *)strBuf, strOff);
        bk_native_reorder_sync(axWin, rrows, 3);
        (void)bk_poll_events(axWin, evs, 64, 0u);

        BOOL foundMoveUp = NO;
        NSAccessibilityCustomAction *moveDown = nil;
        for (NSWindow *nsw in [NSApp windows]) {
            NSView *cv = nsw.contentView;
            NSArray *kids = [cv accessibilityChildren];
            for (id el in kids) {
                if ([el respondsToSelector:@selector(accessibilityLabel)] &&
                    [[el accessibilityLabel] isEqualToString:@"Track B"] &&
                    [el respondsToSelector:@selector(accessibilityCustomActions)]) {
                    for (NSAccessibilityCustomAction *act in [el accessibilityCustomActions]) {
                        if ([act.name isEqualToString:@"Move Up"]) foundMoveUp = YES;
                        if ([act.name isEqualToString:@"Move Down"]) moveDown = act;
                    }
                }
            }
        }
        if (!foundMoveUp || !moveDown || !moveDown.handler) {
            fprintf(stderr, "FAIL [3/5]: macOS AX missing Move Up/Down on Track B (up=%d down=%p)\n", (int)foundMoveUp, moveDown);
            bk_window_destroy(axWin);
            return 1;
        }
        (void)moveDown.handler();
        BOOL gotMacReorderEv = NO;
        uint32_t rn = bk_poll_events(axWin, evs, 64, 0u);
        for (uint32_t i = 0; i < rn; i++) {
            // macOS uses insertion-slot semantics (dest_slot = from + 2 => final index from + 1)
            if (evs[i].kind == BK_EV_ROW_REORDERED && evs[i].a == 0xAABBCCDDu && evs[i].b == 1u && evs[i].c == 3u) {
                gotMacReorderEv = YES;
            }
        }
        bk_window_destroy(axWin);
        if (!gotMacReorderEv) {
            fprintf(stderr, "FAIL [3/5]: macOS Move Down AX action did not emit BK_EV_ROW_REORDERED(1->slot 3)\n");
            return 1;
        }
        printf("PASS [3/5]: macOS VoiceOver Move Up/Down NSAccessibilityCustomAction emitted BK_EV_ROW_REORDERED(1->slot 3)\n");

        // --------------------------------------------------------------------
        // Test 4: Hide / unhide is the Mac's background / foreground, in every window
        // --------------------------------------------------------------------
        uint64_t both[2];
        for (int w = 0; w < 2; w++)
            both[w] = bk_window_create((const uint8_t *)title, strlen(title), 640.0f, 480.0f, 320.0f, 240.0f, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
        for (int w = 0; w < 2; w++) (void)bk_poll_events(both[w], evs, 64, 0u);
        for (NSNotificationName name in @[ NSApplicationDidResignActiveNotification, NSApplicationDidHideNotification,
                                           NSApplicationDidUnhideNotification, NSApplicationDidBecomeActiveNotification ])
            [NSNotificationCenter.defaultCenter postNotificationName:name object:NSApp];
        for (int w = 0; w < 2; w++) {
            uint32_t phases[8] = {0}, count = 0, n = bk_poll_events(both[w], evs, 64, 0u);
            for (uint32_t i = 0; i < n; i++)
                if (evs[i].kind == BK_EV_LIFECYCLE && evs[i].d == (uint32_t)both[w] && count < 8) phases[count++] = evs[i].a;
            if (count != 2 || phases[0] != 2u || phases[1] != 3u) {
                fprintf(stderr, "FAIL [4/5]: window %d got %u lifecycle events (%u, %u)\n", w, count, phases[0], phases[1]);
                return 1;
            }
        }
        for (int w = 0; w < 2; w++) bk_window_destroy(both[w]);
        printf("PASS [4/5]: hide and unhide reached both windows once, in order\n");

        // --------------------------------------------------------------------
        // Test 5: Window destroy cleans up pending timers safely
        // --------------------------------------------------------------------
        bk_timer_schedule(win, 200u, 20u);
        bk_window_destroy(win);
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.06]];
        printf("PASS [5/5]: bk_window_destroy cleaned up pending timers cleanly\n");

        printf("ALL_EFFECTS_WAKE_MAC_TESTS_PASSED\n");
        return 0;
    }
}
EOF

SDK="$(xcrun --sdk macosx --show-sdk-path)"
xcrun clang -fobjc-arc -isysroot "$SDK" -mmacosx-version-min=15.0 \
    -Wall -Wextra -Werror -Wno-c23-extensions \
    -I"$ROOT" \
    "$HARNESS" "$ROOT/bloodkit/mac/bloodkit_appkit.m" "$ROOT/bloodkit/mac/bloodkit_metal.m" \
    -framework Cocoa -framework Metal -framework QuartzCore -framework CoreText \
    -framework IOSurface -framework ImageIO -framework UniformTypeIdentifiers -framework Security \
    -framework UserNotifications -framework LocalAuthentication -framework AVFoundation \
    -framework CoreMedia -framework MediaPlayer \
    -o "$BIN"

"$BIN"
