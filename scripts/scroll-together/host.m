// Drives the Mac host as a low-level app does, without Blood, where a real app is hard to steer: two windows at once, a
// sheet, a popover, a window that changes size, both scales, and the way back to the Metal layer once the controls are still.
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <mach/mach.h>
#include <stdatomic.h>
#include "look.h"
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

static int g_bad;
static CGFloat g_scale;
static void say(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    printf("%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
}

typedef struct {
    uint64_t h;
    uint32_t surface; // 0 = the window itself, or its sheet or popover
    BOOL popover;
    float w, ht;
    double offset;
    int frames;
    double fades; // when only something drawn began to move
} Page;

static BkUIInstance box(Page *p, float s, float x, float y, float w, float h, float grey) {
    BkUIInstance u;
    memset(&u, 0, sizeof(u));
    u.rect = (BkVec4){ x * s, y * s, w * s, h * s };
    u.clip_rect = (BkVec4){ 0, 0, p->w * s, p->ht * s };
    u.fill_color = u.fill_color_bottom = (BkVec4){ grey, grey, grey, 1 };
    u.params0 = (BkVec4){ 0, 0, 0, 1 };
    u.params1 = (BkVec4){ 1, 0, 0, s };
    u.xform = (BkVec4){ 0, 0, 0, 1 };
    return u;
}

static BOOL tryPresent(Page *p, float s, const BkUIInstance *u, uint32_t n, uint32_t flags) {
    BkFrameHeader f;
    memset(&f, 0, sizeof(f));
    f.width_pt = p->w; f.height_pt = p->ht; f.backing_scale = s;
    f.is_light_mode = 1; f.era_progress = 5; f.era_timeline = 1;
    f.ui_layer_count[0] = n;
    f.flags = flags;
    return bk_present_frame(p->h, &f, u, n, NULL, 0, NULL, 0, NULL, 0, NULL, 0) != 0;
}

static void present(Page *p, float s, const BkUIInstance *u, uint32_t n) {
    if (!tryPresent(p, s, u, n, 0u)) say(NO, @"host failed to present a frame");
}

/// A page of nothing but drawing, and when each of its frames was given to the host.
static BOOL g_bare;
static NSWindow *g_popover;
static struct { double at, offset; } g_given[2000];
static int g_gives;

/// Black boxes on the left, and on the right controls and text fields of the same height at the same places.
static void draw(Page *p) {
    p->frames++;
    float s = 1.0f, ww, wh;
    bk_window_get_size(p->h, &ww, &wh, &s);
    if (p->surface) {
        BkSurfaceInfo info;
        const char *t = "Sheet", *c = "Done";
        if (p->popover) bk_mac_popover_sync(p->h, p->surface, 1u, 100, 100, 10, 10, 420, 480, 1u, 1u, &info);
        else bk_mac_sheet_sync(p->h, p->surface, 1u, 420.0f, (const uint8_t *)t, 5, (const uint8_t *)c, 4, BK_SHEET_CONFIRM_ENABLED, &info);
        p->w = info.width_pt; p->ht = info.height_pt;
        bk_surface_bind(p->h, info.surface_id);
    } else {
        p->w = ww; p->ht = wh;
    }
    BkUIInstance u[40];
    BkNativeControl c[16];
    BkNativeTextField f[16];
    memset(c, 0, sizeof(c));
    memset(f, 0, sizeof(f));
    uint32_t n = 0, nc = 0, nf = 0;
    if (!p->surface) u[n++] = box(p, s, 0, 0, p->w, p->ht, 1.0f); // sheets and popovers are see-through
    const char *strs = "One\tTwoText";
    static const float at[] = { 0, 41, 97, 130, 201, 244, 310, 355, 429, 477, 540, 590 }; // no two gaps alike in a row
    for (int i = 0; i < 12; i++) {
        float y = 60.0f + at[i] - (float)p->offset;
        if (y < -40.0f || y > p->ht) continue;
        u[n++] = box(p, s, 40, y, 120, 24, 0.0f);
        if (g_bare) continue;
        if (i % 3 == 2) {
            f[nf] = (BkNativeTextField){ .field_id = 100u + (uint32_t)i, .x = 260, .y = y, .w = 120, .h = 24, .clip_w = p->w, .clip_h = p->ht, .font_size_pt = 13, .text_a = 1, .text_off = 7, .text_len = 4 };
            nf++;
        } else {
            c[nc].control_id = 1u + (uint32_t)i;
            c[nc].kind = i % 3 == 0 ? BK_NCTL_KIND_SEGMENTED : BK_NCTL_KIND_STEPPER;
            c[nc].flags = BK_NCTL_LIGHT_MODE;
            c[nc].x = 260; c[nc].y = y; c[nc].w = i % 3 == 0 ? 120 : 20; c[nc].h = 24;
            c[nc].max_val = 5; c[nc].step_val = 1;
            if (i % 3 == 0) c[nc].items_len = 7;
            nc++;
        }
    }
    // A bar that only BloodKit draws, as one that fades out after a scroll
    if (p->fades > 0.0) u[n++] = box(p, s, 6, 60.0f + (float)fmod((CACurrentMediaTime() - p->fades) * 200.0, 1000.0), 14, 12, 0.0f);
    bk_native_controls_sync(p->h, c, nc, NULL, 0, (const uint8_t *)strs, 11);
    bk_native_text_sync(p->h, f, nf, NULL, 0, (const uint8_t *)strs, 11);
    present(p, s, u, n);
    if (g_bare && g_gives < 2000) {
        g_given[g_gives].offset = p->offset;
        g_given[g_gives++].at = CACurrentMediaTime();
    }
    if (p->surface) {
        bk_surface_bind(p->h, 0u);
        Page under = { .h = p->h, .w = ww, .ht = wh };
        BkUIInstance all = box(&under, s, 0, 0, ww, wh, 0.9f);
        present(&under, s, &all, 1);
    }
}

/// `app_run` asks without a wait while the app animates, and such an app draws in every turn.
static BOOL g_noWait, g_manual;

/// One turn of the app: a frame for the wheel, and one for every tick of the display link while it `animates`.
static void turn(Page *pages, int count, BOOL animates) {
    BkEvent ev[64];
    uint32_t n = bk_app_poll_events(ev, 64, g_noWait && animates ? 0 : 16);
    for (int k = 0; k < count; k++) {
        BOOL now = g_noWait && animates;
        for (uint32_t i = 0; i < n; i++) {
            if (ev[i].d != 0u && ev[i].d != (uint32_t)pages[k].h) continue;
            if (ev[i].kind == BK_EV_SCROLL) { pages[k].offset -= (double)ev[i].dy; now = YES; }
            if (ev[i].kind == BK_EV_RESIZE || (ev[i].kind == BK_EV_FRAME_TICK && animates)) now = YES;
        }
        if (now) draw(&pages[k]);
        if (!g_manual) bk_set_idle_paused(pages[k].h, animates ? 0u : 1u);
    }
}
static void turnFor(double seconds, Page *pages, int count, BOOL animates) {
    double end = CACurrentMediaTime() + seconds;
    while (CACurrentMediaTime() < end) turn(pages, count, animates);
}

static NSWindow *windowOf(Page *p) {
    NSWindow *w = nil;
    for (NSWindow *x in NSApp.windows) if ([x.contentView isKindOfClass:NSClassFromString(@"BKCanvasView")] && ((BKCanvasView *)x.contentView).bkHandle == p->h) w = x;
    return !p->surface ? w : p->popover ? g_popover : w.attachedSheet;
}
static BKCanvasView *canvasIn(NSView *v) {
    if ([v isKindOfClass:NSClassFromString(@"BKCanvasView")]) return (BKCanvasView *)v;
    for (NSView *s in v.subviews) { BKCanvasView *c = canvasIn(s); if (c) return c; }
    return nil;
}

static Page openPage(const char *title, float w, float h) {
    Page p = { .w = w, .ht = h };
    p.h = bk_window_create((const uint8_t *)title, strlen(title), w, h, 300, 300, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
    if (!p.h) { printf("no window\n"); exit(1); }
    windowOf(&p).appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua]; // its sheet is white
    draw(&p);
    return p;
}

/// Delay a presented callback until the old buffers have been covered again. The timeout must respect
/// that cover too. Without re-covering, both completion paths must actually put the Metal layer back.
@protocol StepSurfaceTest
- (void)show:(IOSurface *)surf color:(CGColorRef)color over:(CAMetalLayer *)layer;
- (void)letPeek:(CAMetalLayer *)layer;
- (void)handBackTo:(CAMetalLayer *)layer after:(id<CAMetalDrawable>)drawable;
- (void)cover:(CAMetalLayer *)layer;
@end
@interface DelayedDrawable : NSObject
@property(copy) MTLDrawablePresentedHandler handler;
@property BOOL dropped;
@end
@implementation DelayedDrawable
- (void)addPresentedHandler:(MTLDrawablePresentedHandler)b { self.handler = b; }
- (CFTimeInterval)presentedTime { return self.dropped ? 0.0 : CACurrentMediaTime(); }
@end

static void checkHandBack(void) {
    CALayer *roots[5];
    CAMetalLayer *layers[5];
    for (int i = 0; i < 5; i++) {
        roots[i] = [CALayer layer];
        roots[i].frame = CGRectMake(0, 0, 320, 320);
        layers[i] = [CAMetalLayer layer];
        [roots[i] addSublayer:layers[i]];
        id<StepSurfaceTest> step = [NSClassFromString(@"BKStepSurface") new];
        [step show:nil color:nil over:layers[i]];
        [step letPeek:layers[i]];
        DelayedDrawable *d = [DelayedDrawable new];
        d.dropped = i == 4;
        [step handBackTo:layers[i] after:(id)d];
        if (i & 1) [step cover:layers[i]];
        if (i < 2 || d.dropped) {
            if (d.handler) d.handler((id)d);
            else say(NO, @"no handler on the drawable");
        }
    }
    // This runs behind both presented handlers on the main queue, ahead of the safety timeout.
    CAMetalLayer *returned = layers[0], *coveredAgain = layers[1];
    __block BOOL callbacksRan = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        callbacksRan = CGRectEqualToRect(returned.frame, returned.superlayer.bounds) &&
            !returned.hidden && returned.superlayer.sublayers.lastObject.hidden && coveredAgain.hidden;
    });
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:0.32];
    while (end.timeIntervalSinceNow > 0) [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:end];
    say(callbacksRan, @"the drawable handed back before the fallback and respected a new cover");
    say(!roots[4].sublayers.lastObject.hidden && !CGRectEqualToRect(layers[4].frame, roots[4].bounds),
        @"a dropped drawable did not uncover the old picture, even after the timeout");
    for (int i = 0; i < 4; i++) {
        BOOL covered = (i & 1) != 0;
        say(layers[i].hidden == covered && roots[i].sublayers.count == 2 &&
            roots[i].sublayers.lastObject.hidden != covered && CGRectEqualToRect(layers[i].frame, roots[i].bounds),
            [NSString stringWithFormat:@"%@ %@ the step surface", i < 2 ? @"presented callback" : @"timeout",
             covered ? @"respected the new cover over" : @"released"]);
    }
}

static id noTexture(id self, SEL cmd, id device, CGSize size, IOSurface **out) {
    (void)self; (void)cmd; (void)device; (void)size; (void)out;
    return nil;
}

/// Lose a step allocation. A drawable behind the cover cannot count as a successful frame.
static void checkRetry(NSString *where, Page *p) {
    BKCanvasView *cv = canvasIn(windowOf(p).contentView.superview);
    BkEvent events[64];
    (void)bk_poll_events(p->h, events, 64, 0);
    // A sheet's surface id is allocated by the host and differs from the id used to open it.
    if (p->surface) bk_surface_bind(p->h, cv.bkSurfaceId);
    if (!cv || [bk_slot_get(p->h)->canvas activeSurfaceCanvas] != cv) {
        say(NO, [where stringByAppendingString:@": wrong surface for retry"]);
        bk_surface_bind(p->h, 0);
        return;
    }
    BkUIInstance mark = box(p, g_scale, 8, 30, 24, 24, 0);
    BOOL first = tryPresent(p, g_scale, &mark, 1, BK_FRAME_SYNC_TX);
    Method m = class_getInstanceMethod(NSClassFromString(@"BKStepSurface"), @selector(textureOn:size:surface:));
    if (!m) { say(NO, @"missing step texture method"); bk_surface_bind(p->h, 0); return; }
    IMP old = method_setImplementation(m, (IMP)noTexture);
    BOOL failed = !tryPresent(p, g_scale, &mark, 1, BK_FRAME_SYNC_TX);
    method_setImplementation(m, old);
    BOOL covered = cv.metalLayer.hidden;
    BOOL retried = NO;
    double end = CACurrentMediaTime() + 0.1;
    while (!retried && CACurrentMediaTime() < end) {
        uint32_t n = bk_poll_events(p->h, events, 64, 20);
        for (uint32_t i = 0; i < n; i++) if (events[i].kind == BK_EV_FRAME_TICK) retried = YES;
    }
    BOOL next = tryPresent(p, g_scale, &mark, 1, BK_FRAME_SYNC_TX);
    say(first && failed && covered && retried && next, [NSString stringWithFormat:@"%@: missing step texture kept the cover and retried (first %d failed %d covered %d tick %d next %d)", where, first, failed, covered, retried, next]);
    if (p->surface) bk_surface_bind(p->h, 0);
    draw(p);
    turnFor(0.3, p, 1, NO);
}

/// An AppKit event that carries no BloodKit work must not let a zero-wait animation outrun the display.
static dispatch_source_t unrelatedEvents(void) {
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(t, DISPATCH_TIME_NOW, NSEC_PER_SEC / 400, 0);
    dispatch_source_set_event_handler(t, ^{
        [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint
                           modifierFlags:0 timestamp:CACurrentMediaTime() windowNumber:0 context:nil
                           subtype:0 data1:0 data2:0] atStart:NO];
    });
    dispatch_resume(t);
    return t;
}

/// Turns the wheel over the pages, down and up again every 0.8 s, until the source is cancelled. `resize` changes their size too.
static dispatch_source_t turnWheel(Page *pages, int count, BOOL resize) {
    double start = CACurrentMediaTime();
    __block int asked = 0;
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(t, DISPATCH_TIME_NOW, NSEC_PER_SEC / 90, 0);
    dispatch_source_set_event_handler(t, ^{
        int want = (int)lround(60.0 - 60.0 * cos((CACurrentMediaTime() - start) * 2.0 * M_PI / 0.8));
        if (want == asked) return;
        for (int k = 0; k < count; k++) {
            NSWindow *w = windowOf(&pages[k]);
            [canvasIn(w.contentView.superview) scrollWheel:wheel(asked - want)];
            if (!resize) continue;
            NSRect f = w.frame;
            double wide = 600.0 + (double)(want % 40) * 2.0;
            [w setFrame:NSMakeRect(f.origin.x, NSMaxY(f) - 560.0 - want / 2, wide, 560.0 + want / 2) display:YES];
        }
        asked = want;
    });
    dispatch_resume(t);
    return t;
}

/// A page without controls scrolls: how long before a picture was the frame in it replaced by a newer one?
static void alone(Page *p) {
    static Lines rest;
    __block Lines *seen = calloc(600, sizeof(Lines));
    __block double *from = calloc(600, sizeof(double)), *to = calloc(600, sizeof(double));
    CGWindowID win = (CGWindowID)windowOf(p).windowNumber;
    look(win, 30, 220, &rest);
    __block int shots = 0;
    __block atomic_bool stop = false;
    dispatch_semaphore_t over = dispatch_semaphore_create(0);
    dispatch_source_t t = turnWheel(p, 1, NO);
    [NSThread detachNewThreadWithBlock:^{
        while (!stop && shots < 600) @autoreleasepool {
            from[shots] = CACurrentMediaTime();
            BOOL ok = look(win, 30, 220, &seen[shots]);
            to[shots] = CACurrentMediaTime();
            if (ok) shots++;
            usleep(1000);
        }
        dispatch_semaphore_signal(over);
    }];
    turnFor(2.0, p, 1, YES);
    dispatch_source_cancel(t);
    stop = true;
    dispatch_semaphore_wait(over, DISPATCH_TIME_FOREVER);
    double ages[600];
    int n = 0;
    for (int i = 0; i < shots; i++) {
        int d = moved(rest.drawn, seen[i].drawn, seen[i].h), is = -1;
        for (int k = 0; k < g_gives && g_given[k].at <= to[i]; k++) if (fabs(g_given[k].offset - d) < 0.5) is = k;
        if (is < 0) continue;
        ages[n++] = is + 1 < g_gives ? fmax(0.0, from[i] - g_given[is + 1].at) : 0.0;
    }
    free(seen); free(from); free(to);
    qsort_b(ages, (size_t)n, sizeof(double), ^(const void *a, const void *b) { double x = *(const double *)a - *(const double *)b; return x < 0.0 ? -1 : x > 0.0; });
    double refresh = 1.0 / (double)windowOf(p).screen.maximumFramesPerSecond, late = n ? ages[n / 2] : 1.0;
    say(n >= 20 && late < fmax(0.008, refresh * 0.5), [NSString stringWithFormat:@"a page without controls: what is on screen was out of date for %.0f ms, the median of %d pictures; a refresh is %.0f ms", late * 1000.0, n, refresh * 1000.0]);
}

/// Scrolls the pages together for two seconds and compares pictures of each taken meanwhile. `resize` changes their size too.
static void scroll(NSString *what, Page *pages, int count, BOOL resize) {
    static Lines rest[2];
    __block Lines *seen = calloc(1200, sizeof(Lines));
    CGWindowID win[2];
    for (int k = 0; k < count; k++) {
        win[k] = (CGWindowID)windowOf(&pages[k]).windowNumber;
        if (!look(win[k], 30, 220, &rest[k])) { printf("TOGETHER_SKIPPED macOS gives no picture of the window\n"); exit(77); }
    }
    __block int shots = 0;
    __block atomic_bool stop = false;
    dispatch_semaphore_t over = dispatch_semaphore_create(0);
    CGWindowID w0 = win[0], w1 = count > 1 ? win[1] : 0;
    [NSThread detachNewThreadWithBlock:^{
        while (!stop && shots < 1200) @autoreleasepool {
            if (look(shots % 2 && w1 ? w1 : w0, 30, 220, &seen[shots])) shots++;
            usleep(1000);
        }
        dispatch_semaphore_signal(over);
    }];
    double start = CACurrentMediaTime();
    dispatch_source_t t = turnWheel(pages, count, resize);
    int before = pages[0].frames;
    turnFor(2.0, pages, count, YES);
    double took = CACurrentMediaTime() - start;
    dispatch_source_cancel(t);
    stop = true;
    dispatch_semaphore_wait(over, DISPATCH_TIME_FOREVER);
    int apart = 0, most = 0, moving = 0;
    double sum = 0.0;
    int last[2] = { 0, 0 };
    for (int i = 0; i < shots; i++) {
        int k = i % 2 && w1 ? 1 : 0;
        int d = moved(rest[k].drawn, seen[i].drawn, seen[i].h), c = moved(rest[k].hosted, seen[i].hosted, seen[i].h);
        if (abs(d - c) > 1) apart++;
        most = MAX(most, abs(d - c));
        sum += abs(d - c);
        moving += c != last[k];
        last[k] = c;
    }
    free(seen);
    double hz = (double)(pages[0].frames - before) / took, most_hz = (double)windowOf(&pages[0]).screen.maximumFramesPerSecond;
    say(apart == 0 && moving >= (resize ? 8 : 15), [NSString stringWithFormat:@"%@: %d pictures, in %d of them the controls had moved on; text and controls apart in %d, %.1f pt on average and %d pt at most", what, shots, moving, apart, sum / MAX(1, shots), most]);
    if (!resize) say(hz < most_hz * 2.2, [NSString stringWithFormat:@"%@: %.0f frames a second on a %.0f Hz display", what, hz, most_hz]);
}

/// The first black line of the bar at the left edge.
static int barAt(const Lines *l) {
    for (int y = 40; y < l->h; y++) if (l->drawn[y] > 2000.0f) return y;
    return -1;
}

static BOOL g_takeTimes; // drawables say no time, as on a virtual display
static atomic_bool g_sawTime; // this display gives times
static IMP g_presentedTime;
static CFTimeInterval presentedTime(id self, SEL cmd) {
    CFTimeInterval t = ((CFTimeInterval (*)(id, SEL))g_presentedTime)(self, cmd);
    if (g_takeTimes) return 0.0;
    if (t > 0.0) g_sawTime = true;
    return t;
}
static void watchTimes(void) {
    CAMetalLayer *layer = [CAMetalLayer layer];
    layer.device = MTLCreateSystemDefaultDevice();
    layer.drawableSize = CGSizeMake(8, 8);
    id<CAMetalDrawable> d = [layer nextDrawable];
    Method m = d ? class_getInstanceMethod(object_getClass(d), @selector(presentedTime)) : NULL;
    if (!m) { say(NO, @"no presentedTime on a drawable"); return; }
    g_presentedTime = method_getImplementation(m);
    class_replaceMethod(object_getClass(d), @selector(presentedTime), (IMP)presentedTime, method_getTypeEncoding(m));
}

/// Controls stand still, and something drawn moves on: the frames go back to the Metal layer's drawables, and no picture may
/// show a frame from before, or stop for long. Nor may the window's edge change: the covered Metal layer waits just outside.
static void wayBack(NSString *where, Page *p) {
    CGWindowID win = (CGWindowID)windowOf(p).windowNumber;
    __block int shots = 0, back = 0, ghosts = 0, edges = 0, advances = 0;
    __block double still = 0.0;
    __block atomic_bool stop = false;
    dispatch_semaphore_t over = dispatch_semaphore_create(0);
    p->fades = CACurrentMediaTime();
    draw(p);
    turnFor(0.1, p, 1, YES);
    static Lines rest;
    look(win, 4, 22, &rest);
    [NSThread detachNewThreadWithBlock:^{
        static Lines now;
        int last = -1;
        double since = CACurrentMediaTime();
        while (!stop) @autoreleasepool {
            double t = CACurrentMediaTime();
            if (!look(win, 4, 22, &now)) continue;
            int y = barAt(&now);
            shots++;
            if (y < last) back++;
            if (last >= 0 && y > last) advances++;
            int other = 0, edge = 0;
            for (int k = 40; k < now.h; k++) {
                other += fabsf(now.hosted[k] - rest.hosted[k]) > 20000.0f;
                edge += k < now.h - 20 && fabsf(now.edge[k] - rest.edge[k]) > 60.0f; // but for the round corner
            }
            edges += edge > 5;
            ghosts += other > 5; // all but the bar stands still, so these are lines of an older frame
            if (last >= 0) still = MAX(still, t - since);
            if (y != last) { since = t; last = y; }
            usleep(1000);
        }
        dispatch_semaphore_signal(over);
    }];
    int before = p->frames;
    double began = CACurrentMediaTime();
    turnFor(1.2, p, 1, YES);
    double hz = (p->frames - before) / (CACurrentMediaTime() - began);
    stop = true;
    dispatch_semaphore_wait(over, DISPATCH_TIME_FOREVER);
    p->fades = 0.0;
    CAMetalLayer *metal = canvasIn(windowOf(p).contentView.superview).metalLayer;
    double maximum = windowOf(p).screen.maximumFramesPerSecond;
    say(advances > 15 && still < 0.25 && hz < maximum * 1.3, [NSString stringWithFormat:@"%@, hand-back: %d advances at %.1f fps on a %.0f Hz display", where, advances, hz, maximum]);
    say(back == 0 && ghosts == 0 && edges == 0 && shots > 30, [NSString stringWithFormat:@"%@, after the scroll: an older frame came back in %d of %d pictures and lay under the new one in %d; something stood at the edge in %d; the longest stop was %.0f ms", where, back, shots, ghosts, edges, still * 1000.0]);
    BOOL returned = metal.superlayer && !metal.hidden && CGRectEqualToRect(metal.frame, metal.superlayer.bounds);
    // A display that gave times before has only lost these drawables, and the Metal layer may still hold an old picture.
    // The same goes for a window that other windows cover.
    BOOL visible = (windowOf(p).occlusionState & NSWindowOcclusionStateVisible) != 0;
    if (g_takeTimes && (g_sawTime || !visible)) say(!returned, [NSString stringWithFormat:@"%@, after the scroll: the Metal layer stays covered (%s)", where, visible ? "visible" : "not visible"]);
    else say(returned, [where stringByAppendingString:@", after the scroll: frames go to the Metal layer again"]);
}

/// Memory of this process that macOS may not take back, in MiB.
static double held(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n);
    return (double)(info.ledger_purgeable_nonvolatile + info.ledger_purgeable_novolatile_compressed) / 1048576.0;
}

static uint32_t g_ids = 7u;
static void openSurface(Page *p, BOOL popover) {
    p->popover = popover;
    p->surface = g_ids++;
    p->offset = 0.0;
    draw(p);
    turnFor(1.0, p, 1, NO);
}
static void closeSurface(Page *p) {
    BkSurfaceInfo info;
    if (p->popover) bk_mac_popover_sync(p->h, p->surface, 0u, 0, 0, 0, 0, 0, 0, 0, 0, &info);
    else bk_mac_sheet_sync(p->h, p->surface, 0u, 0, NULL, 0, NULL, 0, 0, &info);
    p->surface = 0u;
    p->offset = 0.0;
    draw(p);
    turnFor(0.6, p, 1, NO);
}

/// What `scroll` and `wayBack` ask of the window, for its sheet or popover, and that nothing of it stays once it is closed.
static void surface(NSString *what, Page *p, BOOL popover) {
    openSurface(p, popover);
    checkRetry(what, p);
    g_noWait = YES;
    g_manual = popover; // a zero-wait loop that never requests continuous frames
    scroll(what, p, 1, NO);
    p->offset = 0.0;
    p->fades = CACurrentMediaTime();
    draw(p);
    turnFor(0.8, p, 1, YES); // so the Metal layer has a frame of the page as it was
    p->offset = 58.0;
    wayBack(what, p);
    g_noWait = g_manual = NO;
    closeSurface(p);
    turnFor(1.5, p, 1, NO); // the kernel still counts what was just given away
    double before = held(), picture = 470.0 * g_scale * 440.0 * g_scale * 4.0 / 1048576.0;
    for (int i = 0; i < 6; i++) {
        openSurface(p, popover);
        for (int k = 0; k < 12; k++) { p->offset += 4.0; draw(p); turnFor(0.016, p, 1, YES); }
        closeSurface(p);
    }
    double grown = held() - before, end = CACurrentMediaTime() + 5.0;
    while (grown > 2.0 * picture && CACurrentMediaTime() < end) { turnFor(0.2, p, 1, NO); grown = held() - before; }
    say(grown < 2.0 * picture, [NSString stringWithFormat:@"%@: 6 more that were opened, scrolled and closed left %.1f MiB, and one picture is %.1f", what, grown, picture]);
}

/// A popover comes to the front of all apps. This one's page is shown in a window behind them instead.
static void showPopover(NSPopover *self, SEL cmd, NSRect rect, NSView *view, NSRectEdge edge) {
    (void)cmd; (void)rect; (void)edge;
    NSView *page = self.contentViewController.view;
    g_popover = [[NSWindow alloc] initWithContentRect:NSMakeRect(300, 300, page.frame.size.width, page.frame.size.height) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    g_popover.releasedWhenClosed = NO;
    g_popover.backgroundColor = NSColor.whiteColor;
    g_popover.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    g_popover.contentView = [[NSView alloc] initWithFrame:page.frame];
    [g_popover.contentView addSubview:page];
    [g_popover orderWindow:NSWindowBelow relativeTo:view.window.windowNumber];
}
static BOOL popoverShown(id self, SEL cmd) { (void)self; (void)cmd; return g_popover != nil; }
static void closePopover(id self, SEL cmd) { (void)self; (void)cmd; [g_popover close]; g_popover = nil; }

static CGFloat scaleOf(id self, SEL cmd) { (void)self; (void)cmd; return g_scale; }

int main(void) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        setenv("BK_BACKGROUND", "1", 1);
        findCamera();
        checkHandBack();
        Method m = class_getInstanceMethod(NSWindow.class, @selector(backingScaleFactor));
        method_setImplementation(class_getInstanceMethod(NSPopover.class, @selector(showRelativeToRect:ofView:preferredEdge:)), (IMP)showPopover);
        method_setImplementation(class_getInstanceMethod(NSPopover.class, @selector(isShown)), (IMP)popoverShown);
        method_setImplementation(class_getInstanceMethod(NSPopover.class, @selector(close)), (IMP)closePopover);
        watchTimes();
        for (g_scale = 1.0; g_scale <= 2.0; g_scale += 1.0) {
            method_setImplementation(m, (IMP)scaleOf); // both, whatever the display is
            NSString *at = [NSString stringWithFormat:@"%.0fx", g_scale];
            Page p[2] = { openPage("Together", 600, 560) };
            turnFor(0.8, p, 1, NO);
            checkRetry(at, &p[0]);
            for (int times = g_scale > 1.5; times < 2; times++) { // first without, before this display has given one
                g_takeTimes = !times;
                NSString *how = times ? at : [at stringByAppendingString:@", a display that gives no times"];
                scroll(how, p, 1, NO);
                wayBack(how, &p[0]);
                turnFor(0.5, p, 1, NO);
            }
            if (g_scale > 1.5) {
                g_takeTimes = YES;
                NSString *lost = [at stringByAppendingString:@", drawables that got lost"];
                scroll(lost, p, 1, NO);
                wayBack(lost, &p[0]);
                g_takeTimes = NO;
                turnFor(0.8, p, 1, YES);
            }
            if (g_scale > 1.5) {
                p[0].offset = 0.0;
                g_bare = YES;
                draw(&p[0]);
                turnFor(0.8, p, 1, NO);
                alone(&p[0]);
                g_bare = NO;
                p[0].offset = 0.0;
                draw(&p[0]);
                turnFor(0.5, p, 1, NO);
                g_noWait = YES;
                dispatch_source_t noise = unrelatedEvents();
                scroll([at stringByAppendingString:@", an app that never waits and gets unrelated events"], p, 1, NO);
                dispatch_source_cancel(noise);
                g_noWait = NO;
                p[0].offset = 0.0;
                draw(&p[0]);
                turnFor(0.5, p, 1, NO);
                scroll([at stringByAppendingString:@" while the window changes size"], p, 1, YES);
                p[1] = openPage("Together too", 600, 560);
                p[0].offset = 0.0;
                draw(&p[0]);
                turnFor(0.8, p, 2, NO);
                scroll([at stringByAppendingString:@", two windows"], p, 2, NO);
                bk_window_destroy(p[1].h);
                bk_tiled_scroll_set_enabled(1); // the parent below the sheet/popup is flat and queues no drawable
                surface([at stringByAppendingString:@", a sheet"], p, NO);
                surface([at stringByAppendingString:@", a popover"], p, YES);
            }
            bk_window_destroy(p[0].h);
        }
    }
    return g_bad ? 1 : 0;
}
