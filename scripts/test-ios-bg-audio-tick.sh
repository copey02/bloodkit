#!/usr/bin/env bash
# Exercise the UIKit host with one 64-event poll per app tick. No window, GPU or audio device.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT="$ROOT/bloodkit"
TMP="$(mktemp -d /tmp/bk-bg-audio.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/Info.plist" <<'EOF'
<plist version="1.0"><dict>
<key>UIBackgroundModes</key><array><string>audio</string></array>
</dict></plist>
EOF

cat > "$TMP/test.m" <<'EOF'
#import "bloodkit_internal.h"

// Hold the main queue between batches so a resume or disconnect can win the race.
static dispatch_block_t pending;
static void enqueue(dispatch_queue_t queue, dispatch_block_t block) {
    assert(queue == dispatch_get_main_queue() && !pending);
    pending = block;
}
#define dispatch_async enqueue
#define BK_IOS_NO_MAIN
#include "bloodkit_uikit.m"
#undef dispatch_async

static unsigned tickLimit;
static unsigned runPending(void) {
    unsigned turns = 0;
    while (pending) {
        turns++;
        assert(turns < tickLimit);
        dispatch_block_t block = pending;
        pending = nil;
        block();
    }
    return turns;
}

@implementation BKIOSCanvasView (BackgroundTest)
- (void)prepareBackground {
    _appOpened = _suspended = _reclaimedBackgroundDrawables = YES;
    _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(onDisplayLink:)];
    _displayLink.paused = YES; // Never added to a run loop.
}
- (void)resumeForTest {
    _suspended = _reclaimedBackgroundDrawables = NO;
}
@end

enum Scenario { Burst, Downloads, PendingDownloads, DuringTick, DownloadsDuringTick,
                Refill, SelfRefill, Ignore, Overflow, Resume, Disconnect, Coalesce };
static enum Scenario scenario;
static unsigned ticks, next, failures;
static BOOL consuming;

uint64_t bk_ios_app_open(uint64_t handle) { return handle; }
void bk_ios_app_close(uint64_t app) { (void)app; }
uint32_t bk_ios_app_tick(uint64_t app, uint64_t handle, double now) {
    (void)app; (void)now;
    ticks++;
    assert(!consuming && g_in_background_tick && ticks <= tickLimit);
    assert(bk_window_in_background_tick(handle) == 1u);
    assert(!bk_window_in_background_tick(handle + 1) && !bk_window_is_suspended(handle));
    consuming = YES;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (scenario == Overflow) {
        // Dropping the oldest event advances ev_tail even when the app never polls.
        bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_WAKE});
    } else if (scenario != Ignore) {
        BkEvent events[64];
        uint32_t count = scenario == SelfRefill ? bk_app_poll_events(events, 64, 0)
                                                : bk_poll_events(handle, events, 64, 0);
        for (uint32_t i = 0; i < count; i++)
            if (events[i].kind == BK_EV_MEDIA_COMMAND && events[i].a == BK_MEDIA_EV_NEXT) next++;
        if (scenario == Refill && ticks == 1) {
            assert(count == 64);
            for (unsigned i = 0; i < 63; i++) bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_WAKE});
            bk_host_push_media_event(handle, BK_MEDIA_EV_NEXT, 0);
        } else if (scenario == SelfRefill) {
            for (uint32_t i = 0; i < count; i++) bk_slot_push_event(slot, events[i]);
        }
    }
    if ((scenario == DuringTick || scenario == DownloadsDuringTick) && ticks == 1)
        bk_host_push_media_event(handle, BK_MEDIA_EV_NEXT, 0);
    consuming = NO;
    return 0;
}

static void test(const char *name, enum Scenario mode, unsigned wakes, unsigned expectedTicks) {
    scenario = mode;
    tickLimit = MAX(33u, expectedTicks);
    ticks = next = 0;
    BkWindowSlot *slot = bk_slot_alloc();
    uint64_t handle = slot->handle;
    slot->width_pt = slot->height_pt = 100;
    BKIOSCanvasView *canvas = [BKIOSCanvasView new];
    canvas.bkHandle = handle;
    slot->canvas = canvas;
    [canvas prepareBackground];
    assert(!bk_window_in_background_tick(handle) && bk_window_is_suspended(handle));
    BOOL downloads = mode == Downloads || mode == DownloadsDuringTick;
    for (unsigned i = 0; i < wakes; i++) {
        bk_slot_push_event(slot, (BkEvent){.kind = downloads ? BK_EV_NET_DONE : BK_EV_WAKE, .a = i});
    }
    if (mode == PendingDownloads) {
        [canvas runBackgroundTickForNews];
        assert(ticks == 1 && pending && slot->ev_polled == 64);
        for (unsigned i = 0; i < 2111; ++i) bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_NET_DONE, .a = i});
        bk_host_push_media_event(handle, BK_MEDIA_EV_NEXT, 0);
    } else if (mode == DuringTick || mode == DownloadsDuringTick || mode == Refill || mode == SelfRefill)
        [canvas runBackgroundTickForNews];
    else bk_host_push_media_event(handle, BK_MEDIA_EV_NEXT, 0);

    assert(!bk_window_in_background_tick(handle) && bk_window_is_suspended(handle));
    BOOL ok = ticks == 1 && canvas.isDisplayLinkPaused;
    if (mode == Resume || mode == Disconnect) ok &= pending != nil;
    if (mode == Resume) [canvas resumeForTest];
    if (mode == Disconnect) bk_window_destroy(handle);
    if (mode == Coalesce) {
        for (int i = 0; i < 2; i++) {
            bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_WAKE});
            [canvas requestDisplayLinkWake:YES];
            [canvas runBackgroundTickForNews];
        }
        ok &= ticks == 1;
    }
    unsigned turns = runPending();
    assert(!bk_window_in_background_tick(handle));
    BOOL cancelled = mode == Resume || mode == Disconnect;
    BOOL stopped = mode == Ignore || mode == Overflow || mode == SelfRefill || cancelled;
    BOOL unread = bk_event_is_unread(slot, slot->ev_pushed);
    ok &= ticks == expectedTicks && next == !stopped && unread == stopped && canvas.isDisplayLinkPaused;
    ok &= turns == (cancelled ? 1 : expectedTicks - 1);
    if (mode == Ignore || mode == Overflow) ok &= slot->ev_polled == 0;
    // The 65th wake is displaced before the ring grows. All 2111 completions and NEXT must arrive.
    if (mode == PendingDownloads) ok &= slot->ev_polled == 64 + 2112;
    if (downloads) ok &= slot->ev_polled == wakes + 1;
    if (mode == Refill) ok &= slot->ev_polled == wakes + 64;
    if (mode == SelfRefill) ok &= slot->ev_polled == expectedTicks * 64;
    printf("%s %s: ticks=%u saw_next=%u unread=%d link_paused=%d turns=%u\n",
           ok ? "PASS" : "FAIL", name, ticks, next, unread, canvas.isDisplayLinkPaused, turns);
    if (!ok) failures++;
    if (mode == SelfRefill) {
        // A fresh wake must still be able to continue after the previous burst hit its cap.
        scenario = Burst;
        ticks = next = 0;
        bk_host_push_media_event(handle, BK_MEDIA_EV_NEXT, 0);
        turns = runPending();
        ok = turns == 1 && ticks == 2 && next == 1 && canvas.isDisplayLinkPaused &&
             !bk_event_is_unread(slot, slot->ev_pushed);
        printf("%s fresh wake after cap\n", ok ? "PASS" : "FAIL");
        if (!ok) failures++;
    }
    if (mode != Disconnect) bk_window_destroy(handle);
}

static void testAppPoll(void) {
    BkWindowSlot *first = bk_slot_alloc(), *second = bk_slot_alloc();
    bk_slot_push_event(first, (BkEvent){.kind = BK_EV_WAKE});
    bk_slot_push_event(second, (BkEvent){.kind = BK_EV_MEDIA_COMMAND});
    bk_slot_push_event(second, (BkEvent){.kind = BK_EV_WAKE});
    BkEvent events[2];
    BOOL ok = bk_app_poll_events(events, 2, 0) == 2 && events[0].kind == BK_EV_WAKE &&
              events[1].kind == BK_EV_MEDIA_COMMAND && first->ev_polled == 1 && second->ev_polled == 1 &&
              bk_event_is_unread(second, second->ev_pushed);
    printf("%s app poll counts events per window\n", ok ? "PASS" : "FAIL");
    if (!ok) failures++;
    bk_window_destroy(first->handle);
    bk_window_destroy(second->handle);
}

int main(void) {
    @autoreleasepool {
        test("63 wakes", Burst, 63, 1);
        test("64 wakes", Burst, 64, 2);
        test("130 wakes", Burst, 130, 3);
        test("full ring", Burst, BK_EVENT_RING_CAP - 2, 8);
        test("NEXT at 2113", Downloads, 2112, 34);
        test("NEXT at 16384", Downloads, 16383, 256);
        test("NEXT while a turn is pending", PendingDownloads, 65, 34);
        test("exact full-ring refill", Refill, BK_EVENT_RING_CAP - 1, 9);
        test("continuous refill", SelfRefill, 64, 33);
        test("mid-tick NEXT", DuringTick, 1, 2);
        test("mid-tick NEXT after 2112 completions", DownloadsDuringTick, 2112, 34);
        test("no poll", Ignore, 64, 1);
        test("overflow without polling", Overflow, BK_EVENT_RING_CAP - 2, 1);
        test("foreground", Resume, 64, 1);
        test("disconnect", Disconnect, 64, 1);
        test("repeated wakes", Coalesce, 200, 4);
        testAppPoll();
    }
    return failures != 0;
}
EOF

IOS="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
xcrun --sdk macosx clang -target "$(uname -m)-apple-ios17.4-macabi" -std=c23 -fobjc-arc -Wall -Wextra -Werror \
    -isystem "$IOS/usr/include" -iframework "$IOS/System/Library/Frameworks" -L"$IOS/usr/lib" \
    -I"$KIT/mac" -I"$KIT/ios" "$TMP/test.m" "$KIT/mac/bloodkit_metal.m" "$KIT/mac/bloodkit_audio.m" \
    -framework UIKit -framework Foundation -framework Metal -framework QuartzCore -framework CoreText \
    -framework CoreGraphics -framework CoreImage -framework IOSurface -framework AVFoundation -framework AVKit \
    -framework AudioToolbox -framework UniformTypeIdentifiers -framework UserNotifications -framework ImageIO \
    -framework CoreMedia -framework Security -framework LocalAuthentication -framework CoreHaptics \
    -Wl,-sectcreate,__TEXT,__info_plist,"$TMP/Info.plist" -o "$TMP/test"
"$TMP/test"
