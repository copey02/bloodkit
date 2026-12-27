// One fresh host window per trial. The probes add no logging or waits to the measured path.
#import "bloodkit_internal.h"
#import "trace.h"
#import <objc/runtime.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

@interface BKCanvasView (Bench)
- (double)refreshPeriod;
@end

enum { MaxInputs = 240, MaxFrames = 2048, MaxMarks = 16384 };
typedef struct {
    double scheduled, produced, injected, stamp;
    int frame;
} Input;
typedef struct {
    int first, count;
    double polled, begin, prepared, acquireStart, acquired, submit, committed, returned, drawableWaitMs, retireMs;
    double acquireCpuMs;
    BkPresentPath path;
    // Callback payloads are independent. Reading a result requires its own completion flag.
    atomic_bool gpuDone, presentationDone;
    double gpuStart, gpuEnd, presented;
    BOOL gpuOK;
} Frame;
typedef struct {
    const char *kind;
    double when, a, b;
} Mark;

static Input inputs[MaxInputs];
static Frame frames[MaxFrames], *writing;
static Mark marks[MaxMarks];
static double warmTicks[16][2];
static unsigned warmCount;
static int posted, handled, frameCount, markCount;
static BOOL measuring, wheel, relative, step;
static BkWindowSlot *slot;
NSUInteger bench_requested_drawables;

static void require(BOOL ok, const char *message) {
    if (!ok) { fprintf(stderr, "Mac benchmark failed: %s\n", message); exit(1); }
}

// Only AppKit's main thread writes the mark stream and chooses the current frame.
void bench_mark(const char *kind, double when, double a, double b) {
    if (!measuring) return;
    if (!strcmp(kind, "join")) {
        require(a == (wheel ? BK_EV_SCROLL : BK_EV_MOUSE_DRAGGED), "unrelated input released a pacing hold");
    }
    require(markCount < MaxMarks, "increase MaxMarks");
    marks[markCount++] = (Mark){kind, when, a, b};
}
void bench_retire(double start) {
    if (writing) writing->retireMs += 1000.0 * (CACurrentMediaTime() - start);
}
void bench_acquired(double start, double end, uint64_t cpuStart) {
    uint64_t cpuEnd = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
    if (!writing) return;
    require(cpuEnd >= cpuStart && cpuStart != 0, "no monotonic thread CPU clock");
    require(writing->acquired == 0, "multiple acquisitions in one frame");
    writing->acquireStart = start;
    writing->acquired = end;
    writing->acquireCpuMs = (cpuEnd - cpuStart) / 1.e6;
}
void bench_submit(id<MTLCommandBuffer> cmd, id<CAMetalDrawable> drawable) {
    Frame *f = writing;
    if (!f) return;
    require(f->submit == 0, "multiple submissions for one frame");
    [cmd addCompletedHandler:^(id<MTLCommandBuffer> done) {
        f->gpuStart = done.GPUStartTime;
        f->gpuEnd = done.GPUEndTime;
        f->gpuOK = done.status == MTLCommandBufferStatusCompleted;
        atomic_store(&f->gpuDone, true);
    }];
    // No strong reference to the drawable survives this call. The frame records have process lifetime.
    if (drawable) [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
        f->presented = shown.presentedTime;
        atomic_store(&f->presentationDone, true);
    }];
    f->submit = CACurrentMediaTime();
}
void bench_committed(void) {
    if (writing) writing->committed = CACurrentMediaTime();
}

static NSDictionary *display(void) {
    NSScreen *screen = slot->window.screen;
    require(screen != nil, "window has no screen");
    CGDirectDisplayID did = [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(did);
    require(mode != NULL, "screen has no mode");
    NSDictionary *info = @{
        @"id": @(did), @"builtin": @(CGDisplayIsBuiltin(did)), @"mirror": @(CGDisplayIsInMirrorSet(did)),
        @"mirrors": @(CGDisplayMirrorsDisplay(did)), @"width": @(CGDisplayModeGetWidth(mode)),
        @"height": @(CGDisplayModeGetHeight(mode)), @"mode_hz": @(CGDisplayModeGetRefreshRate(mode)),
        @"max_hz": @(screen.maximumFramesPerSecond), @"scale": @(slot->backing_scale),
        @"sync": @(slot->canvas.metalLayer.displaySyncEnabled),
        @"max_drawables": @(slot->canvas.metalLayer.maximumDrawableCount),
        @"visible": @((slot->window.occlusionState & NSWindowOcclusionStateVisible) != 0),
        @"window_right": @(NSMaxX(slot->window.frame)), @"window_mid_y": @(NSMidY(slot->window.frame)),
    };
    CGDisplayModeRelease(mode);
    return info;
}

// Exercise shaping, the atlas and the scrolling content before measuring drawable acquisition.
static void drawRows(BkFrameHeader hdr, int sequence) {
    BkGlyphInstance glyphs[1024];
    BkUIInstance stripes[9] = {0};
    float y = sequence * 10.0f, scale = hdr.backing_scale;
    uint32_t stripeCount = 0, count = 0;
    bk_atlas_begin_frame(slot->handle);
    bk_atlas_set_scale(slot->handle, scale);
    for (int i = 0; i < 18; i++) {
        int row = (int)(y / 32) + i;
        float top = row * 32 - y;
        if (row % 2) {
            BkUIInstance *s = &stripes[stripeCount++];
            s->rect = (BkVec4){12 * scale, top * scale, (hdr.width_pt - 24) * scale, 32 * scale};
            s->clip_rect = (BkVec4){0, 0, hdr.width_pt * scale, hdr.height_pt * scale};
            s->fill_color = s->fill_color_bottom = (BkVec4){0.91f, 0.94f, 0.98f, 1};
            s->params0 = (BkVec4){6 * scale, 0, 0, 1};
            s->params1.x = 1; s->params1.w = scale; s->xform.w = 1;
        }
        char label[72];
        int length = snprintf(label, sizeof(label), "Record %d   BloodKit scrolling sample   %.0f pt", row + 1, y);
        float width, height;
        require(length > 0 && length < (int)sizeof(label) && count < 1024, "row buffer full");
        uint32_t written = bk_text_shape_line(slot->handle, (const uint8_t *)label, (size_t)length,
            20, top + 6, 13, 400, 0, 0.12f, 0.14f, 0.17f, 1, 0,
            0, 0, hdr.width_pt, hdr.height_pt, glyphs + count, 1024 - count, &width, &height);
        require(count + written <= 1024, "glyph buffer full");
        count += written;
    }
    require(count > 0, "no glyphs shaped");
    hdr.ui_layer_count[0] = stripeCount;
    hdr.glyph_layer_count[0] = count;
    if (writing) writing->prepared = CACurrentMediaTime();
    require(bk_present_frame(slot->handle, &hdr, stripes, stripeCount, NULL, 0, glyphs, count,
                             NULL, 0, NULL, 0), "present rows");
}

static void draw(int sequence) {
    float scale = slot->backing_scale;
    BkFrameHeader hdr = {0};
    hdr.width_pt = slot->width_pt; hdr.height_pt = slot->height_pt; hdr.backing_scale = scale;
    hdr.is_light_mode = 1; hdr.era_progress = 5; hdr.era_timeline = 1;
    if (wheel) { drawRows(hdr, sequence); return; }
    hdr.ui_layer_count[0] = 1;
    BkUIInstance ui = {0};
    ui.rect = (BkVec4){(10 + sequence * 2) * scale, 100 * scale, 28 * scale, 28 * scale};
    ui.clip_rect = (BkVec4){0, 0, hdr.width_pt * scale, hdr.height_pt * scale};
    ui.fill_color = ui.fill_color_bottom = (BkVec4){0.10f, 0.45f, 0.92f, 1};
    ui.params0.w = 1; ui.params1.x = 1; ui.params1.w = scale; ui.xform.w = 1;
    if (writing) writing->prepared = CACurrentMediaTime();
    require(bk_present_frame(slot->handle, &hdr, &ui, 1, NULL, 0, NULL, 0, NULL, 0, NULL, 0), "present");
}

static void inject(int i, double produced) {
    require(i == posted, "out-of-order producer");
    Input *input = &inputs[posted++];
    input->injected = CACurrentMediaTime();
    input->produced = produced > 0 ? produced : input->injected;
    if (wheel) {
        CGEventRef cg = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, -10);
        require(cg != NULL, "wheel event");
        CGEventSetTimestamp(cg, (CGEventTimestamp)llround(input->injected * NSEC_PER_SEC));
        CGEventSetIntegerValueField(cg, kCGScrollWheelEventIsContinuous, 1);
        CGEventSetDoubleValueField(cg, kCGScrollWheelEventPointDeltaAxis1, -10);
        NSEvent *event = [NSEvent eventWithCGEvent:cg];
        CFRelease(cg);
        input->stamp = event.timestamp;
        require(input->stamp > 0 && (!i || input->stamp > inputs[i-1].stamp), "ambiguous wheel timestamps");
        [slot->canvas scrollWheel:event];
        return;
    }
    [slot->canvas mouseDragged:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged
        location:NSMakePoint(10 + posted * 2, 100) modifierFlags:0 timestamp:input->injected
        windowNumber:slot->window.windowNumber context:nil eventNumber:0 clickCount:0 pressure:1]];
}

static uint32_t pollEvents(BkEvent *evs, BOOL app) {
    // App-wide polling keeps a host pool between calls. Only the outer main pool surrounds the loop.
    // The earlier relative wheel experiment pumped the app in two-ms waits for eight ms per event.
    return app ? bk_app_poll_events(evs, 64, relative ? 2u : 1u) : bk_poll_events(slot->handle, evs, 64, 1u);
}

static double warm(CADisplayLink *link, int cap, BOOL app) {
    BkEvent evs[64];
    if (cap) link.preferredFrameRateRange = CAFrameRateRangeMake(cap, cap, cap);
    bk_set_idle_paused(slot->handle, 0u);
    // The synchronous reveal can cover the layer until a real drawable has reached the display.
    // Do not start the trial on that fallback, even on a busy or occluded desktop.
    double begin = CACurrentMediaTime(), anchor = 0;
    int draws = 0, ready = 0;
    while (CACurrentMediaTime() < begin + 6) {
        if (!pollEvents(evs, app)) continue;
        draws++;
        draw(wheel ? 0 : draws);
        if (link.timestamp > 0 && link.targetTimestamp > link.timestamp && link.targetTimestamp > anchor) {
            warmTicks[warmCount % 16][0] = link.timestamp;
            warmTicks[warmCount++ % 16][1] = link.targetTimestamp;
        }
        anchor = link.targetTimestamp;
        ready = bk_metal_present_path(slot->metal) == BK_PRESENT_DRAWABLE ? ready + 1 : 0;
        if (ready >= 4 && CACurrentMediaTime() - begin >= 0.36) break;
    }
    if (warmCount < 3 || anchor <= 0 || ready < 4) {
        fprintf(stderr, "Warm-up: %d draws, %u ticks, %d consecutive drawable frames, visible=%d, paused=%d\n",
                draws, warmCount, ready, !!(slot->window.occlusionState & NSWindowOcclusionStateVisible), link.paused);
        require(NO, "no sustained drawable path and live display link in 6 s. Check for a locked or covered display");
    }
    bk_set_idle_paused(slot->handle, 1u);
    double end = CACurrentMediaTime() + 0.09;
    while (CACurrentMediaTime() < end) (void)pollEvents(evs, app);
    (void)bk_metal_take_last_wait_ms(slot->metal);
    return anchor;
}

static void run(int count, double start, BOOL queued, BOOL app) {
    BkEvent evs[64];
    dispatch_queue_t producer = dispatch_queue_create("dev.bloodkit.benchmark", DISPATCH_QUEUE_SERIAL);
    for (int i = 0; i < count; i++) {
        inputs[i].scheduled = start + (double)i / 120.0;
        if (!queued) continue;
        // The producer can enqueue a drag while the host is busy drawing. AppKit input stays on main.
        double dt = inputs[i].scheduled - CACurrentMediaTime();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(dt * NSEC_PER_SEC)), producer, ^{
            double produced = CACurrentMediaTime();
            dispatch_async(dispatch_get_main_queue(), ^{ inject(i, produced); });
        });
    }
    double end = start + count / 120.0 + 4.0;
    measuring = YES;
    while (handled < count && CACurrentMediaTime() < end) {
        if (!queued && posted < count && CACurrentMediaTime() >= inputs[posted].scheduled) {
            inject(posted, 0);
            if (relative && posted < count) inputs[posted].scheduled = CACurrentMediaTime() + 0.008;
        }
        uint32_t n = pollEvents(evs, app);
        if (!n) continue;
        double polled = CACurrentMediaTime();
        for (uint32_t k = 0; k < n; k++) {
            uint32_t kind = evs[k].kind;
            if (kind != BK_EV_FRAME_TICK && kind != (wheel ? BK_EV_SCROLL : BK_EV_MOUSE_DRAGGED)) {
                fprintf(stderr, "Mac benchmark failed: unrelated host event %u during trial\n", kind);
                exit(1);
            }
        }
        if (posted == 0) continue;
        require(frameCount < MaxFrames, "increase MaxFrames");
        Frame *f = &frames[frameCount];
        f->polled = polled;
        f->first = handled;
        for (uint32_t k = 0; k < n; k++) {
            BkEvent e = evs[k];
            if (e.kind != (wheel ? BK_EV_SCROLL : BK_EV_MOUSE_DRAGGED)) continue;
            require(e.d == (uint32_t)slot->handle && handled < posted, "duplicate or misrouted input");
            if (wheel) {
                require(e.timestamp_s == inputs[handled].stamp && fabs(e.dy + 10) < 0.01, "wrong wheel order or delta");
            } else require(fabs(e.x - (10 + (handled + 1) * 2)) < 0.01, "missing or reordered drag");
            inputs[handled++].frame = frameCount;
        }
        f->count = handled - f->first;
        writing = f;
        f->begin = CACurrentMediaTime();
        draw(handled);
        f->returned = CACurrentMediaTime();
        writing = NULL;
        f->path = bk_metal_present_path(slot->metal);
        require(f->path == (step ? BK_PRESENT_STEP : BK_PRESENT_DRAWABLE), "unexpected presentation path");
        f->drawableWaitMs = bk_metal_take_last_wait_ms(slot->metal);
        frameCount++;
        bk_set_idle_paused(slot->handle, 1u);
    }
    measuring = NO;
    require(handled == count && posted == count, "input timed out");
    // Give late drawable callbacks a bounded interval after the final submission, outside measurement.
    end = CACurrentMediaTime() + 0.4;
    while (CACurrentMediaTime() < end) {
        uint32_t n = pollEvents(evs, app);
        for (uint32_t k = 0; k < n; k++) require(evs[k].kind != (wheel ? BK_EV_SCROLL : BK_EV_MOUSE_DRAGGED), "extra input");
    }
}

// Keep the shared monotonic clock in seconds in the raw record. Absent callbacks are
// null, distinct from a callback reporting presentedTime == 0 (not displayed).
static void writeResult(const char *file, NSDictionary *before, double period, double anchor) {
    NSMutableArray *events = [NSMutableArray array], *batches = [NSMutableArray array], *trace = [NSMutableArray array];
    for (int i = 0; i < posted; i++) {
        Input e = inputs[i];
        [events addObject:@{@"scheduled":@(e.scheduled), @"produced":@(e.produced),
                            @"injected":@(e.injected), @"frame":@(e.frame)}];
    }
    for (int i = 0; i < frameCount; i++) {
        Frame *f = &frames[i];
        BOOL gpu = atomic_load(&f->gpuDone);
        require(!gpu || f->gpuOK, "GPU command failed");
        [batches addObject:@{
            @"first":@(f->first), @"count":@(f->count), @"polled":@(f->polled),
            @"begin":@(f->begin), @"prepared":@(f->prepared),
            @"acquire_start":@(f->acquireStart), @"acquired":@(f->acquired),
            @"acquire_cpu_ms":@(f->acquireCpuMs),
            @"submit":@(f->submit), @"committed":@(f->committed),
            @"returned":@(f->returned), @"path":@(f->path),
            @"acquire_ms":@(f->drawableWaitMs), @"retire_ms":@(f->retireMs),
            @"gpu_start":gpu ? @(f->gpuStart) : NSNull.null, @"gpu_end":gpu ? @(f->gpuEnd) : NSNull.null,
            @"presented":atomic_load(&f->presentationDone) ? @(f->presented) : NSNull.null
        }];
    }
    for (int i = 0; i < markCount; i++) {
        Mark m = marks[i];
        [trace addObject:@[@(m.kind), @(m.when), @(m.a), @(m.b)]];
    }
    NSMutableArray *warm = [NSMutableArray array];
    for (unsigned i = warmCount > 16 ? warmCount - 16 : 0; i < warmCount; i++) {
        [warm addObject:@[@(warmTicks[i % 16][0]), @(warmTicks[i % 16][1])]];
    }
    NSDictionary *result = @{@"before":before, @"after":display(), @"period":@(period), @"anchor":@(anchor), @"warm":warm,
        @"event_kind":@(wheel ? BK_EV_SCROLL : BK_EV_MOUSE_DRAGGED),
        @"inputs":events, @"frames":batches, @"marks":trace};
    NSData *json = [NSJSONSerialization dataWithJSONObject:result options:0 error:NULL];
    require(json && [json writeToFile:@(file) atomically:YES], "writing result");
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        require(argc == 9, "usage: bench output.json cap_hz count phase_fraction source poll workload drawables");
        int cap = atoi(argv[2]), count = atoi(argv[3]);
        double phase = atof(argv[4]);
        BOOL queued = !strcmp(argv[5], "queued"), app = !strcmp(argv[6], "app");
        relative = !strcmp(argv[5], "relative");
        wheel = strcmp(argv[7], "drag") != 0;
        step = !strcmp(argv[7], "wheel");
        int drawables = atoi(argv[8]);
        require(!drawables || drawables == 2 || drawables == 3, "invalid drawable limit");
        bench_requested_drawables = (NSUInteger)drawables;
        require(count >= 2 && count <= MaxInputs && phase >= 0 && phase < 1, "count or phase out of range");
        setenv("BK_BACKGROUND", "1", 1);
        setenv("BK_TILED_SCROLL", "0", 1);
        const char *name = "BloodKit input benchmark";
        uint64_t handle = bk_window_create((const uint8_t *)name, strlen(name), wheel ? 680 : 640, 480, 320, 240,
                                           BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
        slot = bk_slot_get(handle);
        require(slot && slot->window && slot->canvas, "create host window");
        // A centered background window is easily covered by the front app. Place both widths
        // at the same trailing edge before reveal, without activating or moving another app.
        NSScreen *screen = slot->window.screen ?: NSScreen.mainScreen;
        require(screen != nil, "need a display for the benchmark");
        NSRect area = screen.visibleFrame, frame = slot->window.frame;
        [slot->window setFrameOrigin:NSMakePoint(MAX(NSMinX(area), NSMaxX(area) - NSWidth(frame) - 24),
                                                 MAX(NSMinY(area), round(NSMidY(area) - NSHeight(frame) / 2)))];
        draw(0); // The first reveal is synchronous.
        if (drawables) slot->canvas.metalLayer.maximumDrawableCount = drawables;
        Ivar ivar = class_getInstanceVariable(BKCanvasView.class, "_displayLink");
        require(ivar != NULL, "find the window display link");
        CADisplayLink *link = object_getIvar(slot->canvas, ivar);
        require(link != nil, "window needs a live display link");
        double anchor = warm(link, cap, app);
        NSDictionary *before = display();
        require(!drawables || [before[@"max_drawables"] intValue] == drawables, "drawable limit changed");
        double period = [slot->canvas refreshPeriod];
        require(period > 0.002 && period < 0.05, "invalid link period");
        double lead = CACurrentMediaTime() + 0.03 - anchor;
        double start = anchor + (ceil(lead / period) + phase) * period;
        run(count, start, queued, app);
        writeResult(argv[1], before, period, anchor);
        bk_window_destroy(handle);
    }
    return 0;
}
