#!/usr/bin/env bash
# Automated macOS native test for the graphics memory of a window that shows a still picture.
#   1. a window keeps one picture as large as itself after its first frame, and after frames of a moving split view or glass
#   2. it keeps one after scrolling too: macOS may take the other two buffers of the Metal layer, but not the shown one
#      also when the app says in every turn that it rests
#   3. the next frame doesn't draw into a buffer macOS may still take, even when it has taken the pixels
#   4. all windows share one Metal command queue
#   5. an app with a loop of its own, which never says that it rests, gives the memory back after a single still frame too
#   6. what AppKit makes for a toolbar and controls that change goes away while such an app runs, with and without a live tick
# BLOODKIT_DIR=path tests another copy of the host.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOODKIT_DIR="${BLOODKIT_DIR:-$ROOT/bloodkit}"
TMP_DIR="$(mktemp -d /tmp/bk_rest_memory_mac.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include "bloodkit_metal.m"

#define W 900.0f
#define H 600.0f
#define PICTURE (W * 2 * H * 2 * 4 / 1048576.0) // MiB of one buffer as large as the window

static int g_bad = 0;
#define CHECK(cond, fmt, ...) do { \
    BOOL _ok = (cond); \
    if (!_ok) g_bad++; \
    fprintf(stderr, "%s " fmt "\n", _ok ? "ok  " : "BAD ", ##__VA_ARGS__); \
} while (0)

/// Includes pages still wired by the driver after the owner has given them back.
static double held(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n) != KERN_SUCCESS) abort();
    return (double)(info.ledger_purgeable_nonvolatile + info.ledger_purgeable_novolatile_compressed) / 1048576.0;
}

static uint32_t stateOf(IOSurface *s) {
    uint32_t old = 99;
    if (!s || [s setPurgeable:kIOSurfacePurgeableKeepCurrent oldState:&old] != KERN_SUCCESS) return 99;
    return old;
}

static NSHashTable<IOSurface *> *g_buffers; // what Metal layers handed out
static NSHashTable<IOSurface *> *g_steps;   // what the step layer showed
static __weak IOSurface *g_last;
static int g_handed = 0, g_unsafe = 0, g_queues = 0, g_drawn = 0;
static IMP g_next, g_queue;

static id nextDrawable(id self, SEL cmd) {
    id<CAMetalDrawable> d = ((id (*)(id, SEL))g_next)(self, cmd);
    IOSurface *s = (__bridge IOSurface *)d.texture.iosurface;
    if (s && s.width > 1) {
        g_handed++;
        if (stateOf(s) != kIOSurfacePurgeableNonVolatile) g_unsafe++;
        [g_buffers addObject:s];
        g_last = s;
    }
    return d;
}

static id newQueue(id self, SEL cmd) {
    g_queues++;
    return ((id (*)(id, SEL))g_queue)(self, cmd);
}

/// The test's windows may lie under others. A covered window frees its buffers, and that is another test.
static NSWindowOcclusionState seen(id self, SEL cmd) { (void)self; (void)cmd; return NSWindowOcclusionStateVisible; }
/// Nor one of its frames when a window of another app moves over them: that one goes out with AppKit's views.
static void unseen(id self, SEL cmd, NSNotification *note) { (void)self; (void)cmd; (void)note; }

static BOOL draw(uint64_t h, bool sync) {
    BkFrameHeader hdr;
    memset(&hdr, 0, sizeof(hdr));
    hdr.width_pt = W; hdr.height_pt = H; hdr.backing_scale = 2.0f;
    hdr.is_light_mode = 1.0f; hdr.era_progress = 5.0f; hdr.era_timeline = 1.0f;
    hdr.flags = sync ? BK_FRAME_SYNC_TX : 0u;
    if (!bk_present_frame(h, &hdr, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0)) return NO;
    @autoreleasepool {
        BkMetalEngine *e = bk_slot_get(h)->metal;
        BKStepSurface *step = bk_active_step(e, e->metalLayer);
        if (step && step->layer.contents) [g_steps addObject:step->layer.contents];
        BOOL onStep = e->presentPath == BK_PRESENT_STEP && step && step->layer.contents && !step->layer.hidden;
        BOOL drawn = !e->isVolatile && (onStep || (!sync && e->presentPath == BK_PRESENT_DRAWABLE));
        if (drawn) g_drawn++;
        return drawn;
    }
}

void bk_macos_live_tick(uint64_t app, uint64_t h) {
    (void)app;
    BkEvent evs[64];
    bk_poll_events(h, evs, 64, 0);
    draw(h, true);
}

static bool g_sync = false, g_moves = false;

/// Runs the app's loop. A window at rest that is asked for a frame draws it and rests again, as an app does.
static void turns(double seconds) {
    double until = CACurrentMediaTime() + seconds;
    BkEvent evs[64];
    while (CACurrentMediaTime() < until) {
        uint32_t n = bk_app_poll_events(evs, 64, 5);
        uint64_t last = 0;
        for (uint32_t i = 0; i < n && !g_moves; i++) {
            if (evs[i].kind != BK_EV_FRAME_TICK || evs[i].d == last) continue;
            last = evs[i].d;
            draw(last, g_sync);
            bk_set_idle_paused(last, 1);
        }
    }
}

/// Frames as an app draws them while something moves, then a rest.
static void frames(uint64_t h, int n, bool sync) {
    g_sync = sync;
    g_moves = true;
    bk_set_idle_paused(h, 0);
    int drawn = 0;
    for (int i = 0; i < n; i++) { drawn += draw(h, sync); turns(0.012); }
    if (sync) CHECK(drawn == n, "the step layer drew %d of %d frames", drawn, n);
    g_moves = false;
    bk_set_idle_paused(h, 1);
}

@interface NSView (BKCanvasView)
- (BOOL)isDisplayLinkPaused;
- (void)onDisplayLink:(CADisplayLink *)link;
@end

static NSView *canvasIn(NSView *v) {
    if ([v isKindOfClass:NSClassFromString(@"BKCanvasView")]) return v;
    for (NSView *s in v.subviews) { NSView *c = canvasIn(s); if (c) return c; }
    return nil;
}

/// Only pages that the kernel still has wired in this particular spare drawable. On macOS 27 even
/// PURGE=V can leave all 538 pages of a drawable in ledger_purgeable_nonvolatile for many seconds.
static double wired(IOSurface *s) {
    mach_vm_address_t address = (mach_vm_address_t)s.baseAddress, start = address;
    mach_vm_size_t size = 0;
    natural_t depth = UINT_MAX;
    vm_region_submap_info_data_64_t info = {0};
    mach_msg_type_number_t n = VM_REGION_SUBMAP_INFO_V3_COUNT_64;
    if (!start || mach_vm_region_recurse(mach_task_self(), &address, &size, &depth,
            (vm_region_recurse_info_t)&info, &n) != KERN_SUCCESS || n < VM_REGION_SUBMAP_INFO_V3_COUNT_64 ||
            address != start || size != round_page(IOSurfaceGetAllocSize((__bridge IOSurfaceRef)s))) return 0;
    return (double)info.pages_wired * vm_page_size / 1048576.0;
}

static BOOL reclaimable(id<MTLTexture> t) {
    if (!t) return YES;
    MTLPurgeableState state = [t setPurgeableState:MTLPurgeableStateKeepCurrent];
    return state == MTLPurgeableStateVolatile || state == MTLPurgeableStateEmpty;
}

/// Counts every live picture independently of process totals. A hidden drawable is never the
/// protected picture when the step layer is showing. A spare step surface must be gone altogether.
static void checkRest(uint64_t h, double total, const char *when) {
    @autoreleasepool {
        BkMetalEngine *e = bk_slot_get(h)->metal;
        CAMetalLayer *metal = e->metalLayer;
        BKStepSurface *step = bk_active_step(e, metal);
        IOSurface *picture = step ? step->layer.contents : g_last;
        BOOL visible = step ? metal.hidden && !step->layer.hidden && step->layer.superlayer == metal.superlayer
                            : !metal.hidden && CGRectEqualToRect(metal.frame, metal.superlayer.bounds);
        BOOL safe = visible && picture && stateOf(picture) == kIOSurfacePurgeableNonVolatile;
        int kept = 0;
        double pinned = 0;
        for (IOSurface *s in g_steps.allObjects) {
            if (s != picture) safe = NO;
            kept++;
        }
        for (IOSurface *s in g_buffers.allObjects) {
            if (s == picture) { kept++; continue; }
            uint32_t state = stateOf(s);
            if (s.inUse || (state != kIOSurfacePurgeableVolatile && state != kIOSurfacePurgeableEmpty)) safe = NO;
            else pinned += wired(s);
        }
        CHECK(e->isVolatile && reclaimable(e->atlas.monoTex) && reclaimable(e->atlas.colorTex) &&
              safe && kept == 1 && total - pinned < 1.6 * PICTURE,
              "%s: %d protected, %s visible, %.1f MiB in the ledger (%.1f wired in volatile spares), one picture %.1f",
              when, kept, step ? "step" : "drawable", total, pinned, PICTURE);
    }
}

/// Until no window has asked for a frame for 1.1 s: one that was asked, by a window that came over it for example, starts
/// its rest again. A covered window gets no refresh, so the test makes a few. On a busy Mac the app may stand still for a
/// second, so its turns count as well.
static void rest(void) {
    turns(0.4);
    NSString *before = nil;
    int quiet = 0;
    double since = CACurrentMediaTime(), end = since + 15.0;
    while ((CACurrentMediaTime() - since < 1.1 || quiet < 20) && CACurrentMediaTime() < end) {
        NSMutableString *now = [NSMutableString string];
        for (NSWindow *w in NSApp.windows) {
            NSView *c = canvasIn(w.contentView);
            if (!c) continue;
            if (!c.isDisplayLinkPaused) [c onDisplayLink:nil];
            [now appendFormat:@"%@ ", [c valueForKey:@"idleVolatileGen"]];
        }
        quiet++;
        if (![now isEqualToString:before]) { since = CACurrentMediaTime(); quiet = 0; }
        before = now;
        turns(0.03);
    }
}

/// What the windows hold more than `before`. The kernel may count memory that was given away for a few seconds more.
static double heldSince(double before) {
    double until = CACurrentMediaTime() + 15.0;
    while (held() - before > 1.5 * PICTURE && CACurrentMediaTime() < until) turns(0.1);
    return held() - before;
}

/// The same in an app that polls its window itself.
static double heldSinceWith(double before, uint64_t h) {
    double until = CACurrentMediaTime() + 6.0;
    BkEvent evs[64];
    while (held() - before > 1.5 * PICTURE && CACurrentMediaTime() < until) bk_poll_events(h, evs, 64, 50);
    return held() - before;
}

static uint64_t make(void) {
    uint64_t h = bk_window_create((const uint8_t *)"Rest", 4, W, H, 300, 200, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
    bk_window_set_live_tick_handle(h, 7);
    draw(h, false); // shows it
    turns(0.05);
    return h;
}

static NSHashTable<NSView *> *g_views; // of toolbar items and controls

static void lookAt(NSView *v) {
    if ([v isKindOfClass:NSClassFromString(@"NSToolbarItemViewer")] || [v isKindOfClass:NSButton.class]) [g_views addObject:v];
    for (NSView *s in v.subviews) lookAt(s);
}

/// One turn of an app that polls its window itself, with nothing around it.
static void ownTurn(uint64_t h, uint32_t wait_ms) {
    BkEvent evs[64];
    bk_poll_events(h, evs, 64, wait_ms);
}

/// The most toolbar item views and buttons alive at once in 60 changes of both, of which 4 are shown at a time.
static int viewsKept(uint64_t h) {
    g_views = [NSHashTable weakObjectsHashTable];
    int most = 0;
    for (uint32_t i = 0; i < 60; i++) {
        static const char text[] = "Itemstar";
        BkMacToolbarConfig cfg = { .flags = BK_MTB_ENABLED };
        BkMacToolbarItem items[2];
        memset(items, 0, sizeof(items));
        BkNativeControl ctl[2];
        memset(ctl, 0, sizeof(ctl));
        for (uint32_t k = 0; k < 2; k++) {
            items[k].item_id = 1000u + i * 2u + k;
            items[k].kind = BK_MTB_ITEM_BUTTON;
            items[k].label_len = items[k].title_len = 4;
            items[k].symbol_off = 4; items[k].symbol_len = 4;
            ctl[k].control_id = 5000u + i * 2u + k;
            ctl[k].kind = BK_NCTL_KIND_BUTTON;
            ctl[k].x = 20.0f + 120.0f * (float)k; ctl[k].y = 200.0f; ctl[k].w = 100.0f; ctl[k].h = 28.0f;
            ctl[k].items_len = 4; ctl[k].clip_w = W; ctl[k].clip_h = H;
        }
        bk_mac_toolbar_sync(h, &cfg, items, 2, NULL, 0, (const uint8_t *)text, sizeof(text) - 1);
        bk_native_controls_sync(h, ctl, 2, NULL, 0, (const uint8_t *)text, sizeof(text) - 1);
        draw(h, false);
        for (int t = 0; t < 3; t++) ownTurn(h, 4);
        @autoreleasepool {
            for (NSWindow *w in NSApp.windows) lookAt(w.contentView.superview);
            const int n = (int)g_views.allObjects.count;
            if (n > most) most = n;
        }
    }
    return most;
}

/// During a long scroll one drawable can still be on screen when the step layer first covers it.
static void testBusyDrawable(void) {
    @autoreleasepool {
        BKLayerBuffers *b = [BKLayerBuffers new];
        IOSurface *s = [[IOSurface alloc] initWithProperties:@{
            IOSurfacePropertyKeyWidth: @32, IOSurfacePropertyKeyHeight: @32, IOSurfacePropertyKeyBytesPerElement: @4
        }];
        if (!s) abort();
        [b handedOut:s];
        [s incrementUseCount];
        CHECK(![b restCovered:YES] && !b->covered && stateOf(s) == kIOSurfacePurgeableNonVolatile,
              "a busy drawable stays protected and needs another try");
        [s decrementUseCount];
        if (!b->covered) [b restCovered:YES];
        CHECK(b->covered && stateOf(s) == kIOSurfacePurgeableVolatile, "an unused covered drawable is given back during the scroll");
    }
}

int main(void) {
    alarm(180);
    testBusyDrawable();
    g_buffers = [NSHashTable weakObjectsHashTable];
    g_steps = [NSHashTable weakObjectsHashTable];
    Method m = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
    g_next = method_setImplementation(m, (IMP)nextDrawable);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(occlusionState)), (IMP)seen);
    method_setImplementation(class_getInstanceMethod(NSClassFromString(@"BKWindowDelegate"), @selector(windowDidChangeOcclusionState:)), (IMP)unseen);
    @autoreleasepool {
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        m = class_getInstanceMethod([d class], @selector(newCommandQueue));
        g_queue = method_setImplementation(m, (IMP)newQueue);
    }
    // Start on a flat background, so even a locked Mac that drops every presentation tests the real
    // drawable queue before the step layer takes over. The live hand-back is in test-mac-scroll-together.
    bk_tiled_scroll_set_enabled(1);
    bk_app_init();
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]; // no Dock icon, no focus
    const double before = held();

    uint64_t h = make();
    bk_tiled_scroll_set_enabled(0);
    frames(h, 4, false);
    rest();
    double now = heldSince(before);
    checkRest(h, now, "after the first frames");

    frames(h, 30, false);
    const int buffers = (int)g_buffers.allObjects.count;
    CHECK(buffers >= 2, "the layer draws into more than one buffer while it moves (%d)", buffers);
    rest();
    now = heldSince(before);
    checkRest(h, now, "after 30 frames");
    CHECK(g_last && stateOf(g_last) == kIOSurfacePurgeableNonVolatile, "macOS may not take the buffer that is shown");

    // As when another app needs the memory.
    int taken = 0, kept = 0;
    for (IOSurface *s in g_buffers.allObjects) {
        if (stateOf(s) == kIOSurfacePurgeableNonVolatile) { kept++; continue; }
        if ([s setPurgeable:kIOSurfacePurgeableEmpty oldState:NULL] == KERN_SUCCESS &&
                stateOf(s) == kIOSurfacePurgeableEmpty) taken++;
    }
    CHECK(taken >= 1 && kept == 1, "it may take all others (%d, and not %d)", taken, kept);
    g_handed = g_unsafe = 0;
    frames(h, 12, false);
    CHECK(g_handed >= 12 && g_unsafe == 0, "every next frame has a buffer that stays (%d of %d don't)", g_unsafe, g_handed);
    rest();
    frames(h, 6, true);
    rest();
    now = heldSince(before);
    checkRest(h, now, "after frames that move with AppKit's views");

    // An app may say in every turn that it rests, not only when it has drawn.
    frames(h, 30, false);
    double end = CACurrentMediaTime() + 8.0;
    while (CACurrentMediaTime() < end && (!bk_slot_get(h)->metal->isVolatile || held() - before > 1.6 * PICTURE)) {
        turns(0.01);
        bk_set_idle_paused(h, 1);
    }
    checkRest(h, held() - before, "an app that says it rests in every turn");

    // A clock's tick or a new label in an app with its own loop: one frame, and no word about resting after it.
    CHECK(draw(h, false), "the still frame woke the renderer and drew a new picture");
    double still = CACurrentMediaTime() + 1.5;
    while (CACurrentMediaTime() < still) ownTurn(h, 20);
    now = heldSinceWith(before, h);
    checkRest(h, now, "one still frame without saying it rests");

    int views = viewsKept(h);
    CHECK(views >= 4 && views < 24, "60 changes of a toolbar and its buttons keep %d views at most", views);
    bk_window_set_live_tick_handle(h, 0);
    views = viewsKept(h);
    CHECK(views >= 4 && views < 24, "the same without a live tick: %d views at most", views);
    bk_window_set_live_tick_handle(h, 7);

    const int queues = g_queues;
    uint64_t h2 = make(), h3 = make();
    frames(h2, 4, false);
    frames(h3, 4, false);
    CHECK(queues >= 1 && g_queues == queues, "two more windows make no command queue of their own (%d, were %d)", g_queues, queues);
    bk_window_destroy(h3);
    bk_window_destroy(h2);
    turns(0.3);
    // Its last frames went out with AppKit's views, and the first ones now still do, until the Metal layer shows again.
    g_drawn = 0;
    frames(h, 16, false);
    CHECK(g_drawn >= 16 && g_unsafe == 0, "the first window still draws after they closed (%d frames)", g_drawn);
    bk_window_destroy(h);

    if (g_bad) { fprintf(stderr, "REST_MEMORY_FAIL: %d bad\n", g_bad); return 1; }
    fprintf(stderr, "ALL_REST_MEMORY_MAC_TESTS_PASSED\n");
    return 0;
}
EOF

xcrun --sdk macosx clang -std=gnu23 -fobjc-arc -O2 -Wall -Wextra -Werror \
    -I"$BLOODKIT_DIR/mac" \
    "$TMP_DIR/harness.m" \
    "$BLOODKIT_DIR/mac/bloodkit_appkit.m" \
    "$BLOODKIT_DIR/mac/bloodkit_audio.m" \
    "$BLOODKIT_DIR/mac/bloodkit_net.m" \
    -framework Cocoa -framework Metal -framework QuartzCore -framework CoreText \
    -framework CoreGraphics -framework ImageIO -framework CoreVideo -framework CoreMedia -framework IOSurface \
    -framework AVFoundation -framework AudioToolbox -framework UniformTypeIdentifiers \
    -framework UserNotifications -framework Security -framework LocalAuthentication \
    -o "$TMP_DIR/bk_rest_memory"

"$TMP_DIR/bk_rest_memory"
