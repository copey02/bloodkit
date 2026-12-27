#!/usr/bin/env bash
# Automated macOS Native Regression Test for per-window refresh-paced input drawing:
#   1. First event after a quiet refresh draws immediately (zero added refresh latency).
#   2. A high-rate burst faster than the display refresh (starting from a paused display link)
#      handles EVERY event (zero lost), draws at the display's refresh pace (NOT 1 frame/event),
#      always presents a final frame for the last event, and returns to 0 Hz idle at rest.
#   3. Press + release, multiple clicks, multiple keys, and a drag sequence (start -> mid -> end)
#      posted inside a single refresh all arrive in exact order with the drag end point intact.
#   4. Two windows with different display refresh rates (60 Hz vs 120 Hz) simultaneously fed
#      high-rate bursts each keep their own pace independently with zero lost events.
#   5. Equal-rate (60 Hz) input goes back to immediate frames after one event came early or late.
#   6. A cheap scroll can draw a second frame. A heavy one waits. For explicit transactions (BK_FRAME_SYNC_TX), 120 Hz
#      input into a 60 Hz window draws within a few ms, a 333 Hz burst draws far fewer frames than it has events, and the first frame that goes
#      through a drawable again brings the display's pace back.
#   7. Real declarative `ui_mac_run` app receiving a rapid burst of 20 keys + 2 clicks handles
#      all 22 messages in exact order while pacing presented frames to the refresh rate.
#   8. Shared data updates on a 120 Hz window reach its 60 Hz peer at the peer's own rate.
set -euo pipefail

export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOODKIT_DIR="$ROOT/bloodkit"
TMP_DIR="$(mktemp -d /tmp/bk_input_pacing_mac.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache"

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

@interface BKCanvasView (PacingTest)
- (BOOL)isPacingHeld;
- (BOOL)shouldPaceWakeAt:(double)now;
- (void)armPacingHoldWakeAt:(double)now;
- (void)markPresentedAt:(double)now duration:(double)dur inTransaction:(BOOL)inTransaction withViews:(BOOL)withViews;
- (void)releasePacingHold;
- (void)handlePacingDeadline;
- (void)onDisplayLink:(CADisplayLink *)link;
- (double)refreshPeriod;
- (void)drawInThisTransaction;
- (void)drawStep;
- (void)recordPresentFrom:(double)start to:(double)end path:(BkPresentPath)path
                    sync:(BOOL)sync withViews:(BOOL)withViews subsurface:(BOOL)subsurface;
@end

#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        NSString *_bkMsg = [NSString stringWithFormat:@fmt, ##__VA_ARGS__]; \
        fprintf(stderr, "INPUT_PACING_FAIL (line %d): %s\n", __LINE__, _bkMsg.UTF8String); \
        fflush(stderr); \
        exit(1); \
    } \
} while (0)

static double now_s(void) { return CACurrentMediaTime(); }

static void presentWith(uint64_t h, uint32_t flags) {
    BkFrameHeader fhdr;
    memset(&fhdr, 0, sizeof(fhdr));
    fhdr.width_pt = 640.0f;
    fhdr.height_pt = 480.0f;
    fhdr.backing_scale = 2.0f;
    fhdr.is_light_mode = 1.0f;
    fhdr.era_progress = 5.0f;
    fhdr.era_timeline = 1.0f;
    fhdr.flags = flags;
    CHECK(bk_present_frame(h, &fhdr, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0), "host failed to present");
}

static void presentSimple(uint64_t h) { presentWith(h, 0u); }

static void pumpApp(double seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([until timeIntervalSinceNow] > 0.0) {
        @autoreleasepool {
            NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                             untilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]
                                                inMode:NSDefaultRunLoopMode
                                               dequeue:YES];
            if (ev) [NSApp sendEvent:ev];
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
        }
    }
}

static NSEvent *makeWheel(double dy) {
    CGEventRef cg = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, (int32_t)llround(dy));
    CGEventSetIntegerValueField(cg, kCGScrollWheelEventIsContinuous, 1);
    CGEventSetDoubleValueField(cg, kCGScrollWheelEventPointDeltaAxis1, dy);
    NSEvent *ev = [NSEvent eventWithCGEvent:cg];
    CFRelease(cg);
    return ev;
}

static NSEvent *makeMouse(NSEventType type, NSWindow *win, NSPoint pt, NSInteger clickCount) {
    return [NSEvent mouseEventWithType:type
                              location:pt
                         modifierFlags:0
                             timestamp:now_s()
                          windowNumber:win.windowNumber
                               context:nil
                           eventNumber:0
                            clickCount:clickCount
                              pressure:(type == NSEventTypeLeftMouseUp ? 0.0f : 1.0f)];
}

static NSEvent *makeKey(NSWindow *win, unsigned short keyCode, NSString *chars) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown
                            location:NSZeroPoint
                       modifierFlags:0
                           timestamp:now_s()
                        windowNumber:win.windowNumber
                             context:nil
                          characters:chars
         charactersIgnoringModifiers:chars
                           isARepeat:NO
                             keyCode:keyCode];
}

static void setWindowDisplayLinkFPS(uint64_t h, float fps) {
    BkWindowSlot *slot = bk_slot_get(h);
    CHECK(slot && slot->canvas, "no slot/canvas for %llu", (unsigned long long)h);
    Ivar iv = class_getInstanceVariable([BKCanvasView class], "_displayLink");
    CHECK(iv != NULL, "_displayLink ivar missing");
    CADisplayLink *dl = object_getIvar(slot->canvas, iv);
    CHECK(dl != nil, "_displayLink is nil");
    dl.preferredFrameRateRange = CAFrameRateRangeMake(fps, fps, fps);
}

static int cmpDouble(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return (x < y) ? -1 : (x > y) ? 1 : 0;
}

/// The display link's rate, from the median time between two ticks: a busy Mac drops ticks, and counting them gives 48 Hz
/// for a link that runs at 60.
static double measureDisplayLinkHz(uint64_t h) {
    BkEvent evs[64];
    (void)bk_poll_events(h, evs, 64, 0u);
    bk_set_idle_paused(h, 0u);
    double t0 = now_s(), last = 0.0, gaps[128];
    int nGaps = 0;
    while (now_s() - t0 < 0.25) {
        uint32_t n = bk_poll_events(h, evs, 64, 4u);
        for (uint32_t i = 0; i < n; i++) {
            if (evs[i].kind != BK_EV_FRAME_TICK) continue;
            double t = now_s();
            if (last > 0.0 && nGaps < 128) gaps[nGaps++] = t - last;
            last = t;
        }
    }
    bk_set_idle_paused(h, 1u);
    pumpApp(0.05);
    (void)bk_poll_events(h, evs, 64, 0u);
    CHECK(nGaps >= 3, "the display link ticked only %d times in 250 ms", nGaps + 1);
    qsort(gaps, (size_t)nGaps, sizeof(double), cmpDouble);
    return 1.0 / gaps[nGaps / 2];
}

/// The most frames that input paced to `hz` draws in `seconds`: one for each refresh, 10% for a late tick or an inexact
/// rate, and 3 for the frame before the first refresh and those at either end. A busy Mac makes a burst longer, so
/// `seconds` has to be the time it really took, from its first event to its last frame.
static int maxPacedFrames(double hz, double seconds) { return (int)(hz * seconds * 1.1) + 3; }

/// A burst that took so long that one frame for each event would pass as paced proves nothing, and is fed again.
enum { kBurstTries = 20 };

typedef struct {
    int handled;
    int frames;
    double sum;
    double medMs;
    double p95Ms;
    int cheapCount;
    double cheapMedMs;
    double cheapP95Ms;
    double seconds;     // first post through last presentation, excluding the quiet tail
} StreamResult;

/// The plain drag goes through the drawable queue. The wheel exercises the separate path for scrolling with views.
/// Use one clock and the same event and presentation checks for both, also for app-wide polls.
static StreamResult feedStream(uint64_t h, int count, double step, uint32_t flags, BOOL wheel, BOOL app) {
    BkEvent evs[64];
    BkWindowSlot *slot = bk_slot_get(h);
    StreamResult r = {0};
    double postT[128], ms[128], cheapMs[128];
    CHECK(count > 0 && count <= 128, "invalid stream length: %d", count);
    const double cheapBudget = [slot->canvas refreshPeriod] * 0.20;
    BOOL prevCheap = NO;
    int posted = 0;
    double start = now_s(), nextPost = start, quietFrom = 0.0;
    while (now_s() < start + 3.0) {
        if (posted == count && r.handled == count) {
            if (quietFrom == 0.0) quietFrom = now_s();
            if (now_s() - quietFrom > 0.08) break;
        }
        if (posted < count && now_s() >= nextPost) {
            postT[posted++] = now_s();
            if (wheel) [slot->canvas scrollWheel:makeWheel(-4.0)];
            else [slot->canvas mouseDragged:makeMouse(NSEventTypeLeftMouseDragged, slot->window,
                                                       NSMakePoint(10.0 + posted * 2.0, 100.0), 0)];
            nextPost += step;
        }
        uint32_t n = app ? bk_app_poll_events(evs, 64, 1u) : bk_poll_events(h, evs, 64, 1u);
        if (n == 0) continue;
        int first = r.handled;
        for (uint32_t i = 0; i < n; i++) {
            if (evs[i].kind != (wheel ? BK_EV_SCROLL : BK_EV_MOUSE_DRAGGED)) continue;
            CHECK(evs[i].d == (uint32_t)h && r.handled < posted, "unexpected or duplicate event at %d", r.handled);
            r.handled++;
            if (wheel) r.sum += evs[i].dy;
            else {
                r.sum = evs[i].x;
                CHECK(fabs(r.sum - (10.0 + r.handled * 2.0)) < 0.01, "move %d out of order: x=%.1f", r.handled, r.sum);
            }
        }
        double before = now_s();
        presentWith(h, flags);
        double t = now_s();
        r.frames++;
        r.seconds = t - start;
        for (int i = first; i < r.handled; i++) {
            ms[i] = (t - postT[i]) * 1000.0;
            if (prevCheap) cheapMs[r.cheapCount++] = ms[i];
        }
        prevCheap = t - before < cheapBudget;
        bk_set_idle_paused(h, 1u);
    }
    // A late run may be repeated, but never discard evidence of lost input.
    CHECK(r.handled == count, "handled %d of %d %s events", r.handled, count, wheel ? "wheel" : "drag");
    if (wheel) CHECK(fabs(r.sum + 4.0 * count) < 0.01, "scroll sum mismatch: %.2f", r.sum);
    qsort(ms, (size_t)count, sizeof(double), cmpDouble);
    r.medMs = ms[count / 2];
    r.p95Ms = ms[(int)(count * 0.95)];
    if (r.cheapCount > 0) {
        qsort(cheapMs, (size_t)r.cheapCount, sizeof(double), cmpDouble);
        r.cheapMedMs = cheapMs[r.cheapCount / 2];
        r.cheapP95Ms = cheapMs[(int)(r.cheapCount * 0.95)];
    }
    return r;
}

static void settle(uint64_t h) {
    BkEvent evs[64];
    bk_set_idle_paused(h, 1u);
    pumpApp(0.08);
    (void)bk_poll_events(h, evs, 64, 0u);
}

/// Shows two frames, posts one non-scroll input event (or a wake that is no input) `after` seconds later, with the run loop
/// standing still until then, and says whether it is held. Asks again only if a busy Mac made it more than 1 ms late.
static BOOL isHeldAfter(uint64_t h, uint32_t flags1, uint32_t flags2, double after, BOOL wake) {
    BkEvent evs[64];
    BkWindowSlot *slot = bk_slot_get(h);
    for (int i = 0; i < 20; i++) {
        settle(h);
        presentWith(h, flags1);
        presentWith(h, flags2);
        double shown = now_s();
        while (now_s() < shown + after) { }
        if (wake) [slot->canvas requestDisplayLinkWake:YES];
        else [slot->canvas mouseDragged:makeMouse(NSEventTypeLeftMouseDragged, slot->window, NSMakePoint(50.0 + (double)i, 80.0), 0)];
        // A zero-wait poll can now run through the next display tick. Measure the admission decision
        // before running AppKit, and for an immediate grant include the cost of actually taking it.
        BOOL held = [slot->canvas isPacingHeld];
        if (now_s() - shown - after >= 0.001) continue;
        uint32_t n = bk_poll_events(h, evs, 64, held ? 50u : 0u);
        if (!held && now_s() - shown - after >= 0.001) continue;
        BOOL delivered = NO;
        for (uint32_t k = 0; k < n; k++) if (evs[k].kind == (wake ? BK_EV_FRAME_TICK : BK_EV_MOUSE_DRAGGED)) delivered = YES;
        CHECK(delivered, "%s %s never arrived", held ? "held" : "immediate", wake ? "wake" : "drag");
        return held;
    }
    CHECK(NO, "this Mac is too busy: no event arrived on time in 20 tries");
    return NO;
}

/// Window B has work. A single-window poll for A cannot take it and must not keep posting events to try.
static void testIndependentWait(BkWindowSlot *a, BkWindowSlot *b) {
    settle(a->handle);
    settle(b->handle);
    bk_slot_push_event(b, (BkEvent){ .kind = BK_EV_FOCUS_CHANGED, .a = 42u });
    __block int posts = 0;
    Method m = class_getInstanceMethod(NSApp.class, @selector(postEvent:atStart:));
    IMP original = method_getImplementation(m);
    IMP hook = imp_implementationWithBlock(^(id app, NSEvent *ev, BOOL first) {
        if (ev.type == NSEventTypeApplicationDefined) posts++;
        ((void (*)(id, SEL, NSEvent *, BOOL))original)(app, @selector(postEvent:atStart:), ev, first);
    });
    method_setImplementation(m, hook);
    BkEvent evs[64];
    for (int i = 0; i < 3; i++) {
        double t = now_s();
        [a->canvas recordPresentFrom:t to:t path:BK_PRESENT_FLAT sync:NO withViews:NO subsurface:NO];
        (void)bk_poll_events(a->handle, evs, 64, 0u);
    }
    method_setImplementation(m, original);
    imp_removeBlock(hook);
    uint32_t n = bk_poll_events(b->handle, evs, 64, 0u);
    int got = 0;
    for (uint32_t i = 0; i < n; i++) if (evs[i].kind == BK_EV_FOCUS_CHANGED && evs[i].a == 42u) got++;
    CHECK(got == 1 && posts < 12, "waiting for A while B has work: %d events left for B, %d wakes", got, posts);
}

/// While AppKit is drawing A inside a layout transaction it can invalidate B. B's held input stays held.
static BkWindowSlot *peer;
static BOOL calledLive;
void bk_macos_live_tick(uint64_t app, uint64_t win) {
    (void)app; (void)win;
    if (!peer) return;
    calledLive = YES;
    bk_request_frame(peer->handle, 1);
}

static void testLivePeer(BkWindowSlot *a, BkWindowSlot *b) {
    settle(a->handle);
    settle(b->handle);
    bk_window_set_live_tick_handle(a->handle, 1u);
    [a->canvas drawInThisTransaction];
    [b->canvas markPresentedAt:now_s() duration:0.0 inTransaction:NO withViews:NO];
    [b->canvas mouseDragged:makeMouse(NSEventTypeLeftMouseDragged, b->window, NSMakePoint(50, 80), 0)];
    CHECK([b->canvas isPacingHeld], "the peer test did not start with held input");
    peer = b;
    [a->canvas drawStep];
    peer = NULL;
    bk_window_set_live_tick_handle(a->handle, 0u);
    CHECK(calledLive && [b->canvas isPacingHeld], "A's live tick released B's held input");
    settle(b->handle);
}

/// Low-level apps can keep needs_redraw set without ever requesting continuous display-link ticks.
static void testManualAnimation(uint64_t h, double hz) {
    settle(h);
    BkEvent evs[64];
    int frames = 0;
    double start = now_s();
    while (now_s() < start + 0.45) {
        presentWith(h, BK_FRAME_SYNC_TX);
        (void)bk_poll_events(h, evs, 64, 0u);
        frames++;
    }
    double seconds = now_s() - start;
    fprintf(stderr, "info: zero-wait manual transaction loop: %d frames over %.0f ms at %.1f Hz\n", frames, seconds * 1000.0, hz);
    CHECK(frames >= 8 && frames <= maxPacedFrames(hz, seconds), "manual animation drew %d frames over %.0f ms", frames, seconds * 1000.0);
    settle(h);
}

/// Synthetic times isolate the admission rule from actual display ticks and timer jitter.
static void testScrollAdmission(BKCanvasView *c) {
    double t = now_s(), dt = [c refreshPeriod];
    for (int heavy = 0; heavy <= 1; heavy++) {
        [c releasePacingHold];
        [c markPresentedAt:t - 1.0 duration:dt * 0.1 inTransaction:NO withViews:YES];
        CHECK(![c shouldPaceInputAt:t], "first event after idle held");
        [c markPresentedAt:t duration:dt * (heavy ? 0.25 : 0.1) inTransaction:NO withViews:YES];
        CHECK([c shouldPaceInputAt:t + dt * 0.3], "old scroll window admitted early input after idle (heavy=%d)", heavy);
        CHECK([c shouldPaceInputAt:t + dt * 0.5] == heavy, "wrong second-frame decision after idle (heavy=%d)", heavy);
        if (!heavy) {
            [c markPresentedAt:t + dt * 0.51 duration:dt * 0.01 inTransaction:NO withViews:YES];
            CHECK([c shouldPaceInputAt:t + dt * 0.75], "third frame admitted in one refresh");
        }
    }
    // A single event released by the early timer spends the same second frame as a direct admission.
    [c releasePacingHold];
    [c markPresentedAt:t duration:dt * 0.05 inTransaction:NO withViews:YES];
    CHECK([c shouldPaceInputAt:t + dt * 0.02], "early input was not held");
    [c armPacingHoldAt:t + dt * 0.02];
    [c handlePacingDeadline];
    [c markPresentedAt:t + dt * 0.43 duration:dt * 0.03 inTransaction:NO withViews:YES];
    CHECK([c shouldPaceInputAt:t + dt * 0.75], "early deadline admitted a third scroll frame");
    // A delayed single input gets the jitter allowance only in the refresh where the timer released it.
    for (int skipped = 0; skipped <= 1; skipped++) {
        [c releasePacingHold];
        [c armPacingHoldAt:t - dt * 0.75];
        [c handlePacingDeadline];
        if (skipped) [c onDisplayLink:nil];
        [c markPresentedAt:t duration:dt * 0.05 inTransaction:NO withViews:NO];
        CHECK([c shouldPaceInputAt:t + dt * 0.1] == skipped, "wrong deadline allowance after %d skipped ticks", skipped);
    }
    // A late single scroll must still pay for both frames. A wake from another window is not input.
    [c releasePacingHold];
    [c armPacingHoldAt:t - dt * 0.75];
    [c handlePacingDeadline];
    [c markPresentedAt:t duration:dt * 0.05 inTransaction:NO withViews:YES];
    CHECK([c shouldPaceInputAt:t + dt * 0.10], "late scroll bypassed the second-frame gap");
    CHECK(![c shouldPaceInputAt:t + dt * 0.50], "second scroll after a late input was held");
    [c markPresentedAt:t + dt * 0.51 duration:dt * 0.01 inTransaction:NO withViews:YES];
    CHECK([c shouldPaceInputAt:t + dt * 0.75], "late scroll granted a third frame");
    [c releasePacingHold];
    [c armPacingHoldAt:t - dt * 0.75];
    [c handlePacingDeadline];
    [c markPresentedAt:t duration:dt * 0.05 inTransaction:NO withViews:NO];
    CHECK([c shouldPaceWakeAt:t + dt * 0.10], "peer wake spent the equal-rate input allowance");
    [c armPacingHoldWakeAt:t + dt * 0.10];
    CHECK(![c shouldPaceInputAt:t + dt * 0.10], "peer wake blocked a single late input");
    [c releasePacingHold];
    [c armPacingHoldAt:t - dt * 0.4];
    [c handlePacingDeadline];
    [c markPresentedAt:t duration:dt * 0.05 inTransaction:NO withViews:NO];
    CHECK([c shouldPaceInputAt:t + dt * 0.1], "burst started early");
    [c armPacingHoldAt:t + dt * 0.1];
    CHECK([c shouldPaceInputAt:t + dt * 0.6], "burst reused an old deadline");
    // A tiled background without a queued drawable is still asynchronous. A transaction keeps its gap.
    for (int sync = 0; sync <= 1; sync++) {
        [c releasePacingHold];
        [c armPacingHoldAt:t - dt * 0.75];
        [c handlePacingDeadline];
        [c recordPresentFrom:t - dt * 0.01 to:t path:BK_PRESENT_FLAT sync:sync withViews:NO subsurface:NO];
        CHECK([c shouldPaceInputAt:t + dt * 0.1] == sync, "wrong allowance for tiled background (sync=%d)", sync);
    }
    for (int test = 0; test < 4; test++) {
        [c releasePacingHold];
        [c recordPresentFrom:t - dt * (test == 1 ? 0.24 : 0.05) to:t path:BK_PRESENT_STEP sync:YES withViews:YES subsurface:YES];
        BkPresentPath path = test == 0 ? BK_PRESENT_FLAT : test == 3 ? BK_PRESENT_DRAWABLE : BK_PRESENT_STEP;
        [c recordPresentFrom:t to:t + dt * 0.02 path:path sync:path == BK_PRESENT_STEP withViews:test == 2 subsurface:NO];
        BOOL hold = test == 1 || test == 3; // heavy sheet or real queued parent
        CHECK([c shouldPaceInputAt:t + dt * 0.52] == hold, "sheet and parent did not share an input budget (case %d)", test);
    }
    [c releasePacingHold];
}

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        setenv("BK_BACKGROUND", "1", 1);

        const char *title1 = "PacingA";
        uint64_t hA = bk_window_create((const uint8_t *)title1, strlen(title1),
                                       640.0f, 480.0f, 320.0f, 240.0f,
                                       BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
        CHECK(hA != 0, "create window A failed");
        presentSimple(hA);
        pumpApp(0.08);

        BkWindowSlot *slotA = bk_slot_get(hA);
        CHECK(slotA && slotA->canvas && slotA->window, "slot A missing");
        setWindowDisplayLinkFPS(hA, 60.0f);
        double hzA = measureDisplayLinkHz(hA);
        fprintf(stderr, "info: window A CADisplayLink measured %.1f Hz\n", hzA);

        // --- TEST 1: First event after a quiet refresh draws IMMEDIATELY (not waiting for vsync) ---
        {
            BkEvent evs[64];
            bk_set_idle_paused(hA, 1u);
            pumpApp(0.06); // > 3 refreshes quiet
            (void)bk_poll_events(hA, evs, 64, 0u);

            double t0 = now_s();
            [slotA->canvas scrollWheel:makeWheel(-5.0)];
            uint32_t n = bk_poll_events(hA, evs, 64, 0u);
            double tookMs = (now_s() - t0) * 1000.0;
            BOOL gotScroll = NO;
            for (uint32_t i = 0; i < n; i++) {
                if (evs[i].kind == BK_EV_SCROLL && fabsf(evs[i].dy - (-5.0f)) < 0.01f) gotScroll = YES;
            }
            CHECK(gotScroll, "first event after quiet refresh was NOT delivered immediately (n=%u)", n);
            CHECK(tookMs < 6.0, "first event took %.2f ms (expected immediate < 6 ms)", tookMs);
            presentSimple(hA);
            bk_set_idle_paused(hA, 1u);
            // Must not wake display link for a single discrete event!
            pumpApp(0.08);
            uint32_t stray = bk_poll_events(hA, evs, 64, 0u);
            CHECK(stray == 0u, "single quiet event caused %u stray events at rest", stray);
            fprintf(stderr, "PASS [1/8]: First event after quiet refresh drew immediately (%.2f ms, 0 stray ticks)\n", tookMs);
        }

        // --- TEST 2: Async burst faster than refresh (starting from paused display link) ---
        {
            BkEvent evs[64];
            bk_set_idle_paused(hA, 1u);
            pumpApp(0.35); // expire Test 1's 0.3 s hostedMovedLately window so Test 2 exercises pure async drawables
            const int kBurstCount = 48; // at 333 Hz into a 60 Hz display link: ~144 ms, longer on a busy Mac
            StreamResult r = {0};
            int maxFrames = kBurstCount;
            for (int i = 0; i < kBurstTries && maxFrames >= kBurstCount; i++) {
                settle(hA);
                CHECK([slotA->canvas isDisplayLinkPaused], "display link should be asleep before burst");
                r = feedStream(hA, kBurstCount, 0.003, 0u, NO, YES);
                maxFrames = maxPacedFrames(hzA, r.seconds);
            }
            CHECK(maxFrames < kBurstCount, "this Mac is too busy: no burst was fast enough in %d tries", kBurstTries);
            CHECK(r.frames >= 5 && r.frames <= maxFrames, "expected 5..%d frames for %d events over %.0f ms @ %.1f Hz, got %d",
                  maxFrames, kBurstCount, r.seconds * 1000.0, hzA, r.frames);

            // Confirm 0 Hz idle after burst settles.
            pumpApp(0.12);
            uint32_t restEvs = bk_app_poll_events(evs, 64, 0u);
            CHECK(restEvs == 0u, "expected 0 stray events after burst settled, got %u", restEvs);
            fprintf(stderr, "PASS [2/8]: 48 events @ 333 Hz -> handled %d/48 (end X=%.1f), drew %d frames in %.0f ms (at most %d @ %.1f Hz), final frame shown, 0 stray\n",
                    r.handled, r.sum, r.frames, r.seconds * 1000.0, maxFrames, hzA);
        }

        // --- TEST 3: Press + release, multiple clicks, multiple keys, and drag end point in ONE refresh ---
        {
            BkEvent evs[128];
            // Warm up macOS TSM / NSTextInputContext before measuring a single 16.67 ms refresh.
            [slotA->window makeFirstResponder:slotA->canvas];
            [slotA->canvas keyDown:makeKey(slotA->window, 0, @"a")];
            pumpApp(0.08);
            (void)bk_poll_events(hA, evs, 128, 0u);
            // First draw a quiet frame so the current refresh is consumed and subsequent events are held together.
            presentSimple(hA);

            // Immediately post inside the same refresh:
            //  - 2 clicks (DOWN+UP, DOWN+UP)
            //  - 5 keydowns (a, s, d, f, g => keycodes 0, 1, 2, 3, 5)
            //  - drag start -> 2 moves -> drag end at (140, 95)
            [slotA->canvas mouseDown:makeMouse(NSEventTypeLeftMouseDown, slotA->window, NSMakePoint(20, 20), 1)];
            [slotA->canvas mouseUp:makeMouse(NSEventTypeLeftMouseUp, slotA->window, NSMakePoint(20, 20), 1)];
            [slotA->canvas mouseDown:makeMouse(NSEventTypeLeftMouseDown, slotA->window, NSMakePoint(40, 40), 1)];
            [slotA->canvas mouseUp:makeMouse(NSEventTypeLeftMouseUp, slotA->window, NSMakePoint(40, 40), 1)];
            const unsigned short kCodes[5] = {0, 1, 2, 3, 5};
            NSArray<NSString *> *kChars = @[@"a", @"s", @"d", @"f", @"g"];
            for (int k = 0; k < 5; k++) {
                [slotA->canvas keyDown:makeKey(slotA->window, kCodes[k], kChars[k])];
            }
            [slotA->canvas mouseDown:makeMouse(NSEventTypeLeftMouseDown, slotA->window, NSMakePoint(10, 10), 1)];
            [slotA->canvas mouseDragged:makeMouse(NSEventTypeLeftMouseDragged, slotA->window, NSMakePoint(50, 40), 1)];
            [slotA->canvas mouseDragged:makeMouse(NSEventTypeLeftMouseDragged, slotA->window, NSMakePoint(110, 75), 1)];
            [slotA->canvas mouseDragged:makeMouse(NSEventTypeLeftMouseDragged, slotA->window, NSMakePoint(140, 95), 1)];
            [slotA->canvas mouseUp:makeMouse(NSEventTypeLeftMouseUp, slotA->window, NSMakePoint(140, 95), 1)];

            // A poll may wait for the next refresh during hand-back. Check the hold before it runs AppKit.
            CHECK([slotA->canvas isPacingHeld], "events posted right after present were not held for next refresh");

            // Wait up to 60 ms for the single display-link release.
            int downs = 0, ups = 0, drags = 0, keys = 0, batches = 0;
            unsigned short seenKeys[16] = {0};
            float lastDragX = -1.0f, lastDragY = -1.0f, lastUpX = -1.0f, lastUpY = -1.0f;
            double endT = now_s() + 0.06;
            while (now_s() < endT) {
                uint32_t n = bk_poll_events(hA, evs, 128, 2u);
                if (n > 0) {
                    batches++;
                    for (uint32_t i = 0; i < n; i++) {
                        if (evs[i].kind == BK_EV_MOUSE_DOWN) downs++;
                        else if (evs[i].kind == BK_EV_MOUSE_UP) { ups++; lastUpX = evs[i].x; lastUpY = evs[i].y; }
                        else if (evs[i].kind == BK_EV_MOUSE_DRAGGED) { drags++; lastDragX = evs[i].x; lastDragY = evs[i].y; }
                        else if (evs[i].kind == BK_EV_KEY_DOWN && keys < 16) seenKeys[keys++] = (unsigned short)evs[i].a;
                    }
                    presentSimple(hA);
                    bk_set_idle_paused(hA, 1u);
                }
            }
            CHECK(batches == 1, "expected 1 release batch for same-refresh burst, got %d", batches);
            CHECK(downs == 3 && ups == 3, "expected 3 downs & 3 ups, got %d/%d", downs, ups);
            CHECK(drags == 3, "expected 3 drag moves, got %d", drags);
            CHECK(keys == 5, "expected 5 keys, got %d", keys);
            for (int k = 0; k < 5; k++) {
                CHECK(seenKeys[k] == kCodes[k], "key[%d] out of order: got %u expected %u", k, seenKeys[k], kCodes[k]);
            }
            // Note: BKCanvasView is flipped (y = height - pt.y => 480 - 95 = 385) or matches convertPoint:
            CHECK(fabsf(lastDragX - 140.0f) < 1.0f && fabsf(lastUpX - 140.0f) < 1.0f && fabsf(lastDragY - lastUpY) < 1.0f,
                  "drag end point mismatch: drag=(%.1f,%.1f) up=(%.1f,%.1f)", lastDragX, lastDragY, lastUpX, lastUpY);
            fprintf(stderr, "PASS [3/8]: Same-refresh clicks (3/3), keys (5/5 in order), and drag end (%.0f,%.0f) all delivered in 1 tick\n",
                    lastUpX, lastUpY);
        }

        // --- TEST 4: Two windows at 60 Hz vs 120 Hz simultaneously each keep their own pace ---
        {
            const char *title2 = "PacingB";
            uint64_t hB = bk_window_create((const uint8_t *)title2, strlen(title2),
                                           640.0f, 480.0f, 320.0f, 240.0f,
                                           BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
            CHECK(hB != 0, "create window B failed");
            presentSimple(hB);
            pumpApp(0.08);
            BkWindowSlot *slotB = bk_slot_get(hB);
            CHECK(slotB && slotB->canvas, "slot B missing");

            // If a real 60 Hz + 120 Hz screen pair exists, place windows on them; also set display link rates.
            NSScreen *scr60 = nil, *scr120 = nil;
            for (NSScreen *s in NSScreen.screens) {
                if (s.maximumFramesPerSecond <= 60 && !scr60) scr60 = s;
                if (s.maximumFramesPerSecond >= 120 && !scr120) scr120 = s;
            }
            if (scr60 && scr120) {
                [slotA->window setFrameOrigin:NSMakePoint(scr60.visibleFrame.origin.x + 20, scr60.visibleFrame.origin.y + 20)];
                [slotB->window setFrameOrigin:NSMakePoint(scr120.visibleFrame.origin.x + 20, scr120.visibleFrame.origin.y + 20)];
                pumpApp(0.05);
            }
            setWindowDisplayLinkFPS(hA, 60.0f);
            setWindowDisplayLinkFPS(hB, 120.0f);
            double measA = measureDisplayLinkHz(hA);
            double measB = measureDisplayLinkHz(hB);
            fprintf(stderr, "info: dual-window CADisplayLink rates: A=%.1f Hz, B=%.1f Hz\n", measA, measB);

            BkEvent evs[128];
            const int kDualCount = 72; // at 250 Hz: ~288 ms, longer on a busy Mac
            int movesA = 0, movesB = 0, framesA = 0, framesB = 0, maxA = kDualCount, maxB = kDualCount;
            double secA = 0.0, secB = 0.0;
            for (int i = 0; i < kBurstTries && (maxA >= kDualCount || maxB >= kDualCount); i++) {
                settle(hA);
                settle(hB);
                movesA = movesB = framesA = framesB = 0;
                int posted = 0;
                double start = now_s(), nextPost = start, end = start + 3.0;
                while (now_s() < end) {
                    if (posted < kDualCount && now_s() >= nextPost) {
                        NSPoint pt = NSMakePoint(10.0 + (posted + 1) * 2.0, 100.0);
                        [slotA->canvas mouseDragged:makeMouse(NSEventTypeLeftMouseDragged, slotA->window, pt, 0)];
                        [slotB->canvas mouseDragged:makeMouse(NSEventTypeLeftMouseDragged, slotB->window, pt, 0)];
                        nextPost += 0.004;
                        posted++;
                    }
                    uint32_t n = bk_app_poll_events(evs, 128, 1u);
                    BOOL sawA = NO, sawB = NO;
                    for (uint32_t k = 0; k < n; k++) {
                        uint64_t wh = (uint64_t)evs[k].d;
                        if (wh == hA) {
                            sawA = YES;
                            if (evs[k].kind == BK_EV_MOUSE_DRAGGED) {
                                movesA++;
                                CHECK(fabs(evs[k].x - (10.0 + movesA * 2.0)) < 0.01, "window A move %d out of order", movesA);
                            }
                        } else if (wh == hB) {
                            sawB = YES;
                            if (evs[k].kind == BK_EV_MOUSE_DRAGGED) {
                                movesB++;
                                CHECK(fabs(evs[k].x - (10.0 + movesB * 2.0)) < 0.01, "window B move %d out of order", movesB);
                            }
                        }
                    }
                    if (sawA) { presentSimple(hA); framesA++; secA = now_s() - start; bk_set_idle_paused(hA, 1u); }
                    if (sawB) { presentSimple(hB); framesB++; secB = now_s() - start; bk_set_idle_paused(hB, 1u); }
                    if (movesA == kDualCount && movesB == kDualCount) end = fmin(end, now_s() + 0.08);
                }
                CHECK(movesA == kDualCount && movesB == kDualCount,
                      "dual window lost events: A=%d/%d B=%d/%d", movesA, kDualCount, movesB, kDualCount);
                maxA = maxPacedFrames(measA, secA);
                maxB = maxPacedFrames(measB, secB);
                CHECK(framesA >= 10 && framesA <= maxA, "window A drew %d frames over %.0f ms @ %.1f Hz (expected 10..%d)",
                      framesA, secA * 1000.0, measA, maxA);
                CHECK(framesB >= 10 && framesB <= maxB, "window B drew %d frames over %.0f ms @ %.1f Hz (expected 10..%d)",
                      framesB, secB * 1000.0, measB, maxB);
            }
            CHECK(maxA < kDualCount && maxB < kDualCount, "this Mac is too busy: no burst was fast enough in %d tries", kBurstTries);
            if (measB > measA * 1.4) {
                CHECK(framesB > framesA + 6, "window B did not keep its own pace: A=%d B=%d (link %.0f vs %.0f Hz)",
                      framesA, framesB, measA, measB);
            }
            testIndependentWait(slotA, slotB);
            testLivePeer(slotA, slotB);
            bk_window_destroy(hB);
            fprintf(stderr, "PASS [4/8]: Dual windows paced independently (A@%.0fHz: %d frames in %.0f ms, at most %d; B@%.0fHz: %d in %.0f ms, at most %d; %d evs each)\n",
                    measA, framesA, secA * 1000.0, maxA, measB, framesB, secB * 1000.0, maxB, kDualCount);
        }

        // --- TEST 5: Equal-rate (60 Hz) input recovers within 2 refreshes after a 0.6-refresh jitter ---
        {
            setWindowDisplayLinkFPS(hA, 60.0f);
            // Feed the requested rate. Test 4 may have moved A since the initial measurement.
            const double period = 1.0 / 60.0;
            const double jitters[2] = { -0.6 * period, +0.6 * period };
            for (int dir = 0; dir < 2; dir++) {
                BkEvent evs[64];
                bk_set_idle_paused(hA, 1u);
                pumpApp(0.08);
                (void)bk_poll_events(hA, evs, 64, 0u);

                const int kN = 24;
                const int kJitterIdx = 8;
                double baseT = now_s() + 0.002;
                double schedT[24];
                double actualPostT[24];
                double commitMs[24];
                for (int i = 0; i < kN; i++) {
                    schedT[i] = baseT + (double)i * period + (i == kJitterIdx ? jitters[dir] : 0.0);
                    actualPostT[i] = 0.0;
                    commitMs[i] = -1.0;
                }
                int posted = 0;
                int handled = 0;
                while (handled < kN && now_s() < baseT + (double)(kN + 6) * period) {
                    double now = now_s();
                    while (posted < kN && now >= schedT[posted]) {
                        actualPostT[posted] = now_s();
                        [slotA->canvas mouseDragged:makeMouse(NSEventTypeLeftMouseDragged, slotA->window,
                                                              NSMakePoint(20.0 + (double)posted * 2.0, 120.0), 0)];
                        posted++;
                    }
                    uint32_t n = bk_poll_events(hA, evs, 64, 1u);
                    if (n > 0) {
                        int gotMoves = 0;
                        for (uint32_t i = 0; i < n; i++) {
                            if (evs[i].kind == BK_EV_MOUSE_DRAGGED) gotMoves++;
                        }
                        presentSimple(hA);
                        double ct = now_s();
                        for (int k = 0; k < gotMoves && handled < kN; k++) {
                            commitMs[handled] = (ct - actualPostT[handled]) * 1000.0;
                            handled++;
                        }
                        bk_set_idle_paused(hA, 1u);
                    }
                }
                CHECK(handled == kN, "equal-rate jitter dir=%d lost events: %d/%d", dir, handled, kN);
                // From 2 refreshes after the jittered event (+1 for +0.6 late jitter, which holds event 9),
                // events must recover to immediate draw rather than staying stuck 1 refresh late.
                // Check median and longest consecutive run of late (> 4.5 ms) commits so isolated busy-Mac
                // scheduling spikes don't flake while a real phase-lock (all remaining events late) still fails.
                int startCheck = (dir == 0) ? (kJitterIdx + 3) : (kJitterIdx + 4);
                int curConsecSlow = 0;
                int maxConsecSlow = 0;
                double maxAfter = 0.0;
                double vals[24];
                int nVals = 0;
                for (int i = startCheck; i < kN; i++) {
                    vals[nVals++] = commitMs[i];
                    if (commitMs[i] > maxAfter) maxAfter = commitMs[i];
                    if (commitMs[i] > 4.5) {
                        curConsecSlow++;
                        if (curConsecSlow > maxConsecSlow) maxConsecSlow = curConsecSlow;
                    } else {
                        curConsecSlow = 0;
                    }
                }
                for (int a = 0; a < nVals; a++) {
                    for (int b = a + 1; b < nVals; b++) {
                        if (vals[b] < vals[a]) { double t = vals[a]; vals[a] = vals[b]; vals[b] = t; }
                    }
                }
                double medAfter = vals[nVals / 2];
                CHECK(medAfter < 3.0 && maxConsecSlow < 4,
                      "equal-rate input stuck late after %+.1fms jitter (med=%.1fms maxConsecSlow=%d/%d max=%.1fms: [%d]=%.1f [%d]=%.1f [%d]=%.1f [%d]=%.1f)",
                      jitters[dir] * 1000.0, medAfter, maxConsecSlow, nVals, maxAfter,
                      startCheck, commitMs[startCheck], startCheck + 1, commitMs[startCheck + 1],
                      startCheck + 2, commitMs[startCheck + 2], startCheck + 3, commitMs[startCheck + 3]);
            }
            fprintf(stderr, "PASS [5/8]: Equal-rate 60 Hz input recovered to immediate draw (med < 3.0 ms, no stuck run) within 2 refreshes after -0.6 and +0.6 jitter\n");
        }

        // --- TEST 6: Transaction frames (scroll with views + explicit syncTx), heavy-frame fallback, and back to drawables ---
        {
            const double period = 1.0 / 60.0;
            testScrollAdmission(slotA->canvas);
            testManualAnimation(hA, hzA);
            StreamResult scroll120 = {0}, scroll333 = {0};
            int maxScroll = 48;
            for (int i = 0; i < kBurstTries && scroll120.cheapCount < 24; i++) {
                settle(hA);
                scroll120 = feedStream(hA, 72, period / 2.0, 0u, YES, NO);
            }
            CHECK(scroll120.cheapCount >= 24, "too few cheap scroll samples (%d/72) in %d tries", scroll120.cheapCount, kBurstTries);
            CHECK(scroll120.cheapMedMs < 5.0, "120 Hz cheap scroll (%d/72): med=%.1f ms p95=%.1f ms",
                  scroll120.cheapCount, scroll120.cheapMedMs, scroll120.cheapP95Ms);
            for (int i = 0; i < kBurstTries && maxScroll >= 48; i++) {
                settle(hA);
                scroll333 = feedStream(hA, 48, 0.003, 0u, YES, NO);
                maxScroll = (int)(2.0 * hzA * scroll333.seconds) + 6;
            }
            CHECK(maxScroll < 48 && scroll333.frames <= maxScroll, "333 Hz scroll drew %d frames in %.0f ms, cap %d",
                  scroll333.frames, scroll333.seconds * 1000.0, maxScroll);
            fprintf(stderr, "info: scroll 120 Hz all med=%.1f p95=%.1f ms, cheap (%d/72) med=%.1f p95=%.1f ms; 333 Hz %d frames in %.0f ms (max %d)\n",
                    scroll120.medMs, scroll120.p95Ms, scroll120.cheapCount, scroll120.cheapMedMs, scroll120.cheapP95Ms,
                    scroll333.frames, scroll333.seconds * 1000.0, maxScroll);
            // 6b. Heavy scroll-with-views (>= 20 % of refresh on main thread): drops back to 1 frame/refresh.
            BOOL heavyHeld = NO;
            for (int i = 0; i < 20; i++) {
                settle(hA);
                // settle() drops events without drawing. On a busy Mac one of them had already run into the pacing
                // deadline, and the frame below would then count as its late frame, after which input may draw at once.
                [slotA->canvas releasePacingHold];
                double shown = now_s();
                [slotA->canvas markPresentedAt:shown duration:period * 0.25 inTransaction:NO withViews:YES];
                while (now_s() < shown + period * 0.5) { }
                [slotA->canvas scrollWheel:makeWheel(-1.0)];
                double late = now_s() - shown - period * 0.5;
                BOOL held = [slotA->canvas isPacingHeld];
                if (late < 0.002) { heavyHeld = held; break; }
            }
            CHECK(heavyHeld, "a heavy scroll frame (>= 20%% of refresh) still allowed a second frame at 0.5 refresh");
            // Let the 0.3 s hostedMovedLately window expire before testing non-scroll syncTx vs async drawable frames.
            pumpApp(0.35);
            settle(hA);

            // 6c. Explicit non-scroll syncTx frames (0.25 refresh gap) and immediate return to 1-frame/refresh async pacing.
            StreamResult sync120 = {0}, async333 = {0}, sync333 = {0};
            int maxAsync = 48, maxSync = 48;
            for (int i = 0; i < kBurstTries && maxAsync >= 48; i++) {
                settle(hA);
                sync120 = feedStream(hA, 72, period / 2.0, BK_FRAME_SYNC_TX, NO, NO);
                // The very next stream goes through drawables again.
                async333 = feedStream(hA, 48, 0.003, 0u, NO, NO);
                maxAsync = maxPacedFrames(hzA, async333.seconds);
            }
            // Four gaps fit in each refresh, and 48 events draw 48 frames without any gap.
            for (int i = 0; i < kBurstTries && maxSync >= 48; i++) {
                settle(hA);
                sync333 = feedStream(hA, 48, 0.003, BK_FRAME_SYNC_TX, NO, NO);
                maxSync = (int)(4.0 * hzA * sync333.seconds) + 3;
            }
            CHECK(maxAsync < 48 && maxSync < 48, "this Mac is too busy: no burst was fast enough in %d tries", kBurstTries);
            pumpApp(0.12);
            BkEvent evs[64];
            uint32_t stray = bk_poll_events(hA, evs, 64, 0u);
            fprintf(stderr, "info: sync 120 Hz med=%.1f p95=%.1f ms, %d frames; sync 333 Hz med=%.1f p95=%.1f ms, %d frames (at most %d); async 333 Hz %d frames (at most %d)\n",
                    sync120.medMs, sync120.p95Ms, sync120.frames, sync333.medMs, sync333.p95Ms, sync333.frames, maxSync, async333.frames, maxAsync);
            CHECK(sync120.medMs < 5.0, "120 Hz input waited for the display though no drawable was queued: med=%.1f ms p95=%.1f ms",
                  sync120.medMs, sync120.p95Ms);
            CHECK(sync333.frames <= maxSync, "333 Hz input drew %d sync frames for 48 events in %.0f ms (at most %d): the gap between them is gone",
                  sync333.frames, sync333.seconds * 1000.0, maxSync);
            CHECK(async333.frames >= 5 && async333.frames <= maxAsync,
                  "pacing did not resume after sync frames: %d frames for 48 events in %.0f ms (expected 5..%d)",
                  async333.frames, async333.seconds * 1000.0, maxAsync);
            CHECK(stray == 0u && [slotA->canvas isDisplayLinkPaused], "not at rest after sync frames (%u stray events)", stray);

            // The same, one event at a time. Half a refresh is where 120 Hz input arrives.
            const uint32_t kSync = BK_FRAME_SYNC_TX;
            CHECK(!isHeldAfter(hA, kSync, kSync, period * 0.5, NO), "event half a refresh after a sync frame was held");
            CHECK(isHeldAfter(hA, kSync, kSync, 0.0, NO), "event right after a sync frame drew another one at once");
            CHECK(isHeldAfter(hA, kSync, kSync, period * 0.5, YES), "a wake that is no input drew a second sync frame in one refresh");
            CHECK(isHeldAfter(hA, kSync, 0u, period * 0.5, NO), "event half a refresh after the first async frame was not held");
            CHECK(isHeldAfter(hA, 0u, kSync, period * 0.5, NO),
                  "a sync frame made the window forget the drawable queued in the same refresh");
            settle(hA);
            fprintf(stderr, "PASS [6/8]: Scroll 120 Hz=%.1fms (%d fr, 333 Hz=%d/48, heavy->1x), sync 120 Hz=%.1fms (%d/48), async=%d/48\n",
                    scroll120.medMs, scroll120.frames, scroll333.frames, sync120.medMs, sync333.frames, async333.frames);
        }

        bk_window_destroy(hA);
        fprintf(stderr, "HOST_INPUT_PACING_PASS\n");
        return 0;
    }
}
EOF

echo "[test-mac-input-pacing] Compiling native host harness (-Werror)..."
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
    -o "$TMP_DIR/test_input_pacing_host"

"$TMP_DIR/test_input_pacing_host"

# --- PART 2: Real declarative `ui_mac_run` app receiving a rapid key + click burst ---
APP_DIR="$TMP_DIR/app"
"$ROOT/scripts/new-app.sh" PacingLab dev.bloodkit.pacinglab "$APP_DIR" >/dev/null

cat > "$APP_DIR/pacing_lab/src/state.blood" <<'BLOOD'
namespace pacing_lab

pub struct Data {
    pub seq: str
    pub keys: u64
    pub clicks: u64
}

pub struct Win { pub unused: bool }

pub enum Msg {
    Key(str)
    Click
    NewWin
}

pub fn init_data() -> Data { Data { seq: "", keys: 0u64, clicks: 0u64 } }
pub fn init_win() -> Win { Win { unused: false } }

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .Key(k) => {
            data.seq = "${data.seq}${k}"
            data.keys = data.keys + 1u64
        }
        .Click => {
            data.clicks = data.clicks + 1u64
        }
        .NewWin => {
            fx.new_window()
        }
    }
}
BLOOD

cat > "$APP_DIR/pacing_lab/src/draw.blood" <<'BLOOD'
namespace pacing_lab

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("PacingLab")
    app.shortcut("a", 0u32, "Key A", .Key("a"))
    app.shortcut("s", 0u32, "Key S", .Key("s"))
    app.shortcut("d", 0u32, "Key D", .Key("d"))
    app.shortcut("f", 0u32, "Key F", .Key("f"))
    app.shortcut("g", 0u32, "Key G", .Key("g"))
    app.shortcut("n", 0u32, "New Window", .NewWin)
    app.page("main", "PacingLab") { p =>
        p.form { f =>
            f.section("Burst") { s =>
                s.text("STATE keys=${data.keys} clicks=${data.clicks} seq=${data.seq}")
                s.button("tap", "Tap Me", .Click)
            }
        }
    }
}
BLOOD

echo "[test-mac-input-pacing] Building real declarative PacingLab app..."
(cd "$APP_DIR" && ./scripts/build-mac.sh --app pacing_lab --name PacingLab --bundle-id dev.bloodkit.pacinglab) >/dev/null

cat > "$TMP_DIR/driver.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>

@interface NSView (PacingPeer)
- (void)requestDisplayLinkWake:(BOOL)immediate;
@end

static int g_presents = 0;
static BOOL g_counting = NO;
static __weak id g_watchWin2 = nil;
static int g_win2Presents = 0;
static double g_win2LastT = 0.0;
static double g_win2MaxGapMs = 0.0;
static IMP g_origMark = NULL;

static void hookedMarkPresentedAt(id self, SEL cmd, double now, double dur, BOOL inTransaction, BOOL withViews) {
    if (g_counting) {
        if (g_watchWin2 && self == g_watchWin2) {
            if (g_win2LastT > 0.0) {
                double gap = (now - g_win2LastT) * 1000.0;
                if (gap > g_win2MaxGapMs) g_win2MaxGapMs = gap;
            }
            g_win2LastT = now;
            g_win2Presents++;
        } else {
            g_presents++;
        }
    }
    ((void (*)(id, SEL, double, double, BOOL, BOOL))g_origMark)(self, cmd, now, dur, inTransaction, withViews);
}

static NSView *findView(NSView *v, Class c) {
    if (c && [v isKindOfClass:c]) return v;
    for (NSView *s in v.subviews) {
        NSView *hit = findView(s, c);
        if (hit) return hit;
    }
    return nil;
}

static NSString *findStateText(NSView *canvas) {
    for (id<NSAccessibility> e in canvas.accessibilityChildren) {
        NSString *lbl = e.accessibilityLabel ?: @"";
        NSString *val = [e.accessibilityValue isKindOfClass:[NSString class]] ? (NSString *)e.accessibilityValue : @"";
        if ([lbl hasPrefix:@"STATE "]) return lbl;
        if ([val hasPrefix:@"STATE "]) return val;
    }
    return nil;
}

static NSEvent *makeKey(NSWindow *win, unsigned short keyCode, NSString *ch) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown
                            location:NSZeroPoint
                       modifierFlags:0
                           timestamp:CACurrentMediaTime()
                        windowNumber:win.windowNumber
                             context:nil
                          characters:ch
         charactersIgnoringModifiers:ch
                           isARepeat:NO
                             keyCode:keyCode];
}

static void setCanvasFPS(Class canvasCls, NSView *canvas, float fps) {
    Ivar iv = class_getInstanceVariable(canvasCls, "_displayLink");
    if (iv) {
        CADisplayLink *dl = object_getIvar(canvas, iv);
        if (dl) dl.preferredFrameRateRange = CAFrameRateRangeMake(fps, fps, fps);
    }
}

static void runSecondWindowCheck(NSWindow *win1, NSView *canvas1, Class canvasCls, int tries) {
    NSWindow *win2 = nil;
    for (NSWindow *w in NSApp.windows) {
        if (w != win1) { win2 = w; break; }
    }
    NSView *canvas2 = win2 ? findView(win2.contentView, canvasCls) : nil;
    NSString *st2 = canvas2 ? findStateText(canvas2) : nil;
    if (tries > 0 && !(canvas2 && [st2 hasPrefix:@"STATE keys=20 "])) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            runSecondWindowCheck(win1, canvas1, canvasCls, tries - 1);
        });
        return;
    }
    if (!canvas2) {
        fprintf(stderr, "PACING_APP_FAIL: second window did not open\n");
        _exit(1);
    }
    // Feed window 1 continuously at 250 Hz (every 4 ms for 300 ms = 75 keys) while window 2 (60 Hz) mirrors shared Data.
    // Window 2 must stay up to date without starving (and without being hijacked to 120 Hz).
    setCanvasFPS(canvasCls, canvas1, 120.0f);
    setCanvasFPS(canvasCls, canvas2, 60.0f);
    [win1 makeFirstResponder:canvas1];
    g_watchWin2 = canvas2;
    g_presents = 0;
    g_win2Presents = 0;
    g_win2LastT = CACurrentMediaTime();
    g_win2MaxGapMs = 0.0;
    g_counting = YES;

    for (int i = 0; i < 75; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * 4) * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [canvas1 keyDown:makeKey(win1, 0, @"a")];
        });
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 420 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        g_counting = NO;
        NSString *s1 = findStateText(canvas1) ?: @"(nil)";
        NSString *s2 = findStateText(canvas2) ?: @"(nil)";
        if (![s1 hasPrefix:@"STATE keys=95 clicks=2 "] || ![s2 hasPrefix:@"STATE keys=95 clicks=2 "]) {
            fprintf(stderr, "PACING_APP_FAIL: second-window state mismatch w1=\"%s\" w2=\"%s\"\n",
                    s1.UTF8String, s2.UTF8String);
            _exit(1);
        }
        // The second window is pinned to 60 Hz even on a 120 Hz screen. Allow 25 refreshes plus the edges.
        if (g_win2Presents < 10 || g_win2Presents > 28 || g_win2MaxGapMs > 90.0) {
            fprintf(stderr, "PACING_APP_FAIL: window 2 starved or unpaced (w2Presents=%d w2MaxGap=%.1fms w1Presents=%d)\n",
                    g_win2Presents, g_win2MaxGapMs, g_presents);
            _exit(1);
        }
        fprintf(stderr, "PASS [8/8]: Second window did not starve during 250 Hz burst in window 1 (95/95 keys, w2=%d frames, maxGap=%.1fms)\n",
                g_win2Presents, g_win2MaxGapMs);
        // Now both windows are due in one poll. The second sees the first one's change while drawing
        // its own frame, so no extra redraw should follow.
        g_win2Presents = 0;
        g_counting = YES;
        [canvas1 keyDown:makeKey(win1, 0, @"a")];
        [canvas2 requestDisplayLinkWake:YES];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            g_counting = NO;
            NSString *state = findStateText(canvas2);
            if (g_win2Presents != 1 || ![state hasPrefix:@"STATE keys=96 clicks=2 "]) {
                fprintf(stderr, "PACING_APP_FAIL: peer already due drew %d times (%s)\n", g_win2Presents, state.UTF8String);
                _exit(1);
            }
            fprintf(stderr, "PACING_APP_PASS\n");
            _exit(0);
        });
    });
}

/// On a busy Mac the app's loop may stand still for longer than the burst: looks again up to `tries` times. What it lost never comes.
static void judgeBurst(NSWindow *win, NSView *canvas, Class canvasCls, int tries) {
    NSString *finalState = findStateText(canvas) ?: @"(nil)";
    NSString *want = @"STATE keys=20 clicks=2 seq=asdfgasdfgasdfgasdfg";
    if (![finalState isEqualToString:want]) {
        if (tries > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ judgeBurst(win, canvas, canvasCls, tries - 1); });
            return;
        }
        fprintf(stderr, "PACING_APP_FAIL: wrong state \"%s\" (want \"%s\", presents=%d)\n",
                finalState.UTF8String, want.UTF8String, g_presents);
        _exit(1);
    }
    // ~66 ms burst @ 60 Hz => ~4-8 presented frames (unpaced draws 22+!)
    if (g_presents < 2 || g_presents > 12) {
        fprintf(stderr, "PACING_APP_FAIL: expected paced presents in [2, 12] for 22 rapid inputs, got %d\n", g_presents);
        _exit(1);
    }
    fprintf(stderr, "PASS [7/8]: Real ui_mac_run app handled 20 keys + 2 clicks in exact order with %d paced presents\n", g_presents);
    // Open a second window ("n" = keyCode 45) to verify shared-state redraws do not starve it.
    [canvas keyDown:makeKey(win, 45, @"n")];
    runSecondWindowCheck(win, canvas, canvasCls, 80);
}

static void start(int tries) {
    NSWindow *win = NSApp.windows.firstObject;
    Class canvasCls = NSClassFromString(@"BKCanvasView");
    NSView *canvas = (win && canvasCls) ? findView(win.contentView, canvasCls) : nil;
    NSString *st = canvas ? findStateText(canvas) : nil;
    if (tries > 0 && !(canvas && [st isEqualToString:@"STATE keys=0 clicks=0 seq="])) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            start(tries - 1);
        });
        return;
    }
    if (!canvas) {
        fprintf(stderr, "PACING_APP_FAIL: canvas not ready\n");
        _exit(1);
    }

    // Hook markPresentedAt:duration:inTransaction:withViews: to count presented frames during the burst
    Method m = class_getInstanceMethod(canvasCls, sel_registerName("markPresentedAt:duration:inTransaction:withViews:"));
    if (!m) {
        fprintf(stderr, "PACING_APP_FAIL: markPresentedAt:duration:inTransaction:withViews: missing\n");
        _exit(1);
    }
    g_origMark = method_setImplementation(m, (IMP)hookedMarkPresentedAt);

    // Pin window display link to 60 Hz so expected frame budget is deterministic
    setCanvasFPS(canvasCls, canvas, 60.0f);

    [win makeFirstResponder:canvas];
    NSButton *btn = (NSButton *)findView(canvas, [NSButton class]);
    if (!btn) {
        fprintf(stderr, "PACING_APP_FAIL: Tap Me button missing\n");
        _exit(1);
    }

    // Fire 20 keys (4x "asdfg") + 2 button clicks at 333 Hz (every 3 ms => ~66 ms total)
    const unsigned short codes[5] = {0, 1, 2, 3, 5};
    NSArray<NSString *> *chars = @[@"a", @"s", @"d", @"f", @"g"];
    g_presents = 0;
    g_counting = YES;

    for (int i = 0; i < 20; i++) {
        int idx = i % 5;
        unsigned short code = codes[idx];
        NSString *ch = chars[idx];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * 3) * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [canvas keyDown:makeKey(win, code, ch)];
        });
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 18 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [btn performClick:nil];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 42 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [btn performClick:nil];
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 220 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        g_counting = NO;
        judgeBurst(win, canvas, canvasCls, 60);
    });
}

__attribute__((constructor)) static void init(void) {
    if (getenv("BK_RUN_PACING_TEST")) {
        dispatch_async(dispatch_get_main_queue(), ^{ start(120); });
    }
}
EOF

xcrun --sdk macosx clang -dynamiclib -fobjc-arc -O2 -Wall -Wextra -Werror "$TMP_DIR/driver.m" -framework Cocoa -framework QuartzCore -o "$TMP_DIR/libdriver.dylib"
DYLD_INSERT_LIBRARIES="$TMP_DIR/libdriver.dylib" BK_RUN_PACING_TEST=1 "$APP_DIR/build/PacingLab.app/Contents/MacOS/PacingLab" --bk-background
echo "ALL_MAC_INPUT_PACING_TESTS_PASSED"
