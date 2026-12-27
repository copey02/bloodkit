// Waits until a BloodKit app is at rest and takes pictures of it, for the harnesses of test-ios-tiled-jumps.sh.
//
// A pause of a fixed length is too short on a busy Mac and too long on an idle one. At rest means: the app does not ask
// for more frames, what it drew has reached the screen, no scroll view moves, no animation runs and UIKit is not between
// two pages; and all of that several times in a row.
#import <UIKit/UIKit.h>
#import <IOSurface/IOSurfaceObjC.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdatomic.h>
#include "bloodkit_internal.h"

static atomic_int g_drawn;       // tiles drawn so far
static atomic_int g_frames;      // frames drawn so far
static atomic_int g_arrived;     // the latest of them that the window server has dealt with
static atomic_int g_unseen;      // frames in a row that the window server left out
static double g_last_frame;      // when the last frame was drawn
static double g_slept;           // when the app last slept or had something to do
static int g_ticks, g_idle_ticks;
static int g_last_wanted;        // the frame that holds the last thing the app wanted to show
static BOOL g_dozes;             // an older BloodKit: it stays awake for 0.75 s after the last thing it was asked for

/// The last frame a Metal layer was given.
@interface BKRestFrame : NSObject {
    @public
    IOSurface *surface;
    int number, seen; // of the last frame drawn, of the last one on screen
}
@end
@implementation BKRestFrame
@end
static const char kRestFrame;

static void rest_did_tick(id self, int before) {
    static double asked;
    g_ticks++;
    if (!g_dozes) {
        g_last_wanted = atomic_load(&g_frames);
        return;
    }
    double asks = [[self valueForKey:@"_lastActiveTime"] doubleValue];
    g_idle_ticks = atomic_load(&g_drawn) == before && asks == asked ? g_idle_ticks + 1 : 0;
    asked = asks;
    // While awake the app may draw the same frame over and over.
    if (g_idle_ticks <= 1) g_last_wanted = atomic_load(&g_frames);
}
static void (*g_tick)(id, SEL, double);
static void rest_tick(id self, SEL cmd, double now) {
    int before = atomic_load(&g_drawn);
    g_tick(self, cmd, now);
    rest_did_tick(self, before);
}
static void (*g_tick_audio)(id, SEL, double, BOOL);
static void rest_tick_audio(id self, SEL cmd, double now, BOOL backgroundAudio) {
    int before = atomic_load(&g_drawn);
    g_tick_audio(self, cmd, now, backgroundAudio);
    rest_did_tick(self, before);
}
static id (*g_next_drawable)(id, SEL);
static id rest_next_drawable(CAMetalLayer *self, SEL cmd) {
    id<CAMetalDrawable> d = g_next_drawable(self, cmd);
    if (!d) return nil;
    BKRestFrame *f = objc_getAssociatedObject(self, &kRestFrame);
    if (!f) objc_setAssociatedObject(self, &kRestFrame, f = [BKRestFrame new], OBJC_ASSOCIATION_RETAIN);
    f->surface = (__bridge IOSurface *)d.texture.iosurface;
    int me = ++f->number, nr = atomic_fetch_add(&g_frames, 1) + 1;
    g_last_frame = CACurrentMediaTime();
#if TARGET_OS_SIMULATOR
    // The simulator does not say when a frame is on screen. Its frames all get there.
    f->seen = me;
    atomic_store(&g_arrived, nr);
#else
    [d addPresentedHandler:^(id<MTLDrawable> shown) {
        if (shown.presentedTime > 0) {
            atomic_store(&g_unseen, 0);
            f->seen = me;
        } else {
            atomic_fetch_add(&g_unseen, 1);
        }
        int last = atomic_load(&g_arrived);
        while (last < nr && !atomic_compare_exchange_weak(&g_arrived, &last, nr)) {}
    }];
#endif
    return d;
}
static id (*g_tile_surface)(id, SEL, id);
static id rest_tile_surface(id self, SEL cmd, id device) {
    atomic_fetch_add(&g_drawn, 1);
    return g_tile_surface(self, cmd, device);
}
static IMP rest_replace(Class c, NSString *name, IMP by) {
    Method m = class_getInstanceMethod(c, NSSelectorFromString(name));
    return m ? method_setImplementation(m, by) : NULL;
}

static NSString *rest_animates(CALayer *l) {
    // The scroll bars of the Mac fade in and out as the mouse and the window server like.
    if ([NSStringFromClass([(id)l.delegate class]) containsString:@"Scroller"]) return nil;
    // A refresh spinner turns for as long as the app loads. What it pushes down is a scroll view.
    if ([NSStringFromClass([(id)l.delegate class]) containsString:@"RefreshControl"]) return nil;
    for (NSString *k in l.animationKeys) {
        CAAnimation *a = [l animationForKey:k];
        if (a.duration > 0.0 && a.duration < 60.0 && a.repeatCount < 1000.0f && a.repeatDuration < 60.0)
            return [NSString stringWithFormat:@"the animation %@ of a %@", k, NSStringFromClass([(id)l.delegate ?: l class])];
    }
    for (CALayer *s in l.sublayers) {
        NSString *what = rest_animates(s);
        if (what) return what;
    }
    return nil;
}
static BOOL rest_changes_page(UIViewController *vc) {
    if (vc.transitionCoordinator || vc.isBeingPresented || vc.isBeingDismissed) return YES;
    for (UIViewController *c in vc.childViewControllers) if (rest_changes_page(c)) return YES;
    return vc.presentedViewController && rest_changes_page(vc.presentedViewController);
}
/// Adds up where every scroll view stands. Says YES for one that a finger or UIKit is moving.
static BOOL rest_scrolls(UIView *v, double *sum) {
    if ([v isKindOfClass:UIScrollView.class]) {
        UIScrollView *s = (UIScrollView *)v;
        *sum += s.contentOffset.x + s.contentOffset.y * 3.0 + s.contentSize.height * 7.0 + s.adjustedContentInset.top * 11.0;
        if (s.isDragging || s.isDecelerating) return YES;
        // An animated scroll creeps its last points for longer than the 0.2 s below, and only then tells its delegate.
        if (@available(iOS 17.4, macCatalyst 17.4, *)) if (s.isScrollAnimating) return YES;
    }
    for (UIView *c in v.subviews) if (rest_scrolls(c, sum)) return YES;
    return NO;
}
/// What still moves in this window, or nil. Main thread.
static NSString *rest_moving(UIWindow *w, BKIOSCanvasView *root) {
    static double stood, moved_at;
    static int drawn;
    if (!w || !root) return @"no window";
    double sum = 0;
    BOOL scrolls = rest_scrolls(w, &sum), drew = atomic_load(&g_drawn) != drawn;
    sum += w.bounds.size.width * 13.0 + w.bounds.size.height * 17.0;
    if (scrolls || sum != stood) moved_at = g_slept = CACurrentMediaTime();
    stood = sum;
    drawn = atomic_load(&g_drawn);
    // UIKit creeps the last points of a long scroll.
    if (CACurrentMediaTime() - moved_at < 0.2) return @"a scroll view";
    BOOL sleeps = ((BOOL (*)(id, SEL))objc_msgSend)(root, NSSelectorFromString(@"isDisplayLinkPaused"));
    if (sleeps || drew) g_slept = CACurrentMediaTime();
    // An app that goes on drawing for 3 s although nothing else moves never stops. The tests find that by themselves.
    if (drew || (!sleeps && (g_dozes ? g_idle_ticks < 6 : CACurrentMediaTime() - g_slept < 3.0))) return @"a frame";
    // Some never arrive, as those of a page that goes away. A second is long enough to wait for them.
    if (atomic_load(&g_arrived) < g_last_wanted && CACurrentMediaTime() - g_last_frame < 1.0) return @"a frame on its way";
    if (rest_changes_page(w.rootViewController)) return @"a page";
    return rest_animates(w.layer);
}

static BKIOSCanvasView *rest_root_canvas(UIView *v) {
    if ([v isKindOfClass:BKIOSCanvasView.class] && ![[v valueForKey:@"_isSubSurface"] boolValue]) return (BKIOSCanvasView *)v;
    for (UIView *s in v.subviews) {
        BKIOSCanvasView *c = rest_root_canvas(s);
        if (c) return c;
    }
    return nil;
}
/// Waits for rest, at most half a minute. Returns what still moves then, or nil.
static NSString *until_at_rest(UIWindow *(*window)(void)) {
    __block NSString *what = nil;
    dispatch_sync(dispatch_get_main_queue(), ^{
        g_idle_ticks = 0;
        g_last_wanted = atomic_load(&g_frames);
        g_slept = CACurrentMediaTime();
    });
    double end = CACurrentMediaTime() + 30.0;
    for (int still = 0; still < 6;) {
        dispatch_sync(dispatch_get_main_queue(), ^{
            UIWindow *w = window();
            what = rest_moving(w, rest_root_canvas(w));
        });
        still = what ? 0 : still + 1;
        if (CACurrentMediaTime() > end) return what;
        usleep(16000);
    }
    return nil;
}

/// Lays an opaque window of this app right above its own window, as other apps' windows may lie. Takes no focus.
static void rest_cover_window(void) {
#if TARGET_OS_MACCATALYST
    static id cover;
    id app = ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"NSApplication"), NSSelectorFromString(@"sharedApplication")), own = nil;
    for (id w in [app valueForKey:@"windows"]) if ([NSStringFromClass([w class]) isEqualToString:@"UINSWindow"]) own = own ?: w;
    if (!own) return;
    CGRect f = CGRectInset([[own valueForKey:@"frame"] CGRectValue], -40, -40);
    if (!cover) {
        cover = ((id (*)(id, SEL, CGRect, NSUInteger, NSUInteger, BOOL))objc_msgSend)([NSClassFromString(@"NSWindow") alloc],
            NSSelectorFromString(@"initWithContentRect:styleMask:backing:defer:"), f, 0, 2, NO);
        [cover setValue:@YES forKey:@"ignoresMouseEvents"];
    }
    ((void (*)(id, SEL, CGRect, BOOL))objc_msgSend)(cover, NSSelectorFromString(@"setFrame:display:"), f, YES);
    ((void (*)(id, SEL, NSInteger, NSInteger))objc_msgSend)(cover, NSSelectorFromString(@"orderWindow:relativeTo:"), 1,
        [[own valueForKey:@"windowNumber"] integerValue]);
#endif
}

static void rest_metal_layers(CALayer *l, NSMutableArray *out) {
    if (l.hidden) return;
    if ([l isKindOfClass:CAMetalLayer.class]) [out addObject:l];
    for (CALayer *s in l.sublayers) rest_metal_layers(s, out);
}
/// Draws a view of a window as it stands on screen into the current image context.
///
/// When another window covers this one, macOS stops taking new frames out of Metal layers until something else on that
/// display moves, and a picture shows an old frame. Nobody can see that, so the last frame drawn is laid over the layer
/// then. A sheet on a Mac has a window of its own, which can be covered when the app's other window is not: three frames in
/// a row that one layer never showed say so. A layer that lost its queue of frames (`contents`) gets no such help: it
/// stays blank on a real screen too.
static void rest_draw_view(UIView *w) {
    NSMutableArray<CALayer *> *stand_ins = [NSMutableArray array];
    NSMutableArray<CAMetalLayer *> *all = [NSMutableArray array];
    rest_metal_layers(w.layer, all);
    for (CAMetalLayer *m in all) {
        BKRestFrame *f = objc_getAssociatedObject(m, &kRestFrame);
        if (!f || !f->surface || f->seen == f->number || !m.contents) continue;
        if (atomic_load(&g_unseen) < 5 && f->number - f->seen < 3) continue;
        CALayer *s = [CALayer layer];
        s.frame = m.bounds;
        s.contentsScale = m.contentsScale;
        s.contentsGravity = m.contentsGravity;
        s.opaque = m.opaque;
        s.contents = f->surface;
        [stand_ins addObject:s];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [m insertSublayer:s atIndex:0];
        [CATransaction commit];
    }
    if (stand_ins.count > 0) [CATransaction flush];
    [w drawViewHierarchyInRect:w.bounds afterScreenUpdates:NO];
    if (stand_ins.count == 0) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *s in stand_ins) [s removeFromSuperlayer];
    [CATransaction commit];
}

/// Call once on the main thread before anything else.
static void rest_start(void) {
    // Without this macOS slows the timers of an app in the background down.
    static id<NSObject> awake __attribute__((unused));
    awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical
                                                         reason:@"BloodKit test"];
    g_dozes = class_getInstanceVariable(BKIOSCanvasView.class, "_lastActiveTime") != NULL;
    // Foreground ticks forward to the same method that background audio calls directly.
    // Hook it once. Older --ref builds have only the one-argument method.
    g_tick_audio = (void (*)(id, SEL, double, BOOL))rest_replace(BKIOSCanvasView.class, @"runBloodTick:backgroundAudio:", (IMP)rest_tick_audio);
    if (!g_tick_audio) g_tick = (void (*)(id, SEL, double))rest_replace(BKIOSCanvasView.class, @"runBloodTick:", (IMP)rest_tick);
    g_next_drawable = (id (*)(id, SEL))rest_replace(CAMetalLayer.class, @"nextDrawable", (IMP)rest_next_drawable);
    g_tile_surface = (id (*)(id, SEL, id))rest_replace(NSClassFromString(@"BKTiledScrollPool"), @"acquireFreeSurfaceOnDevice:", (IMP)rest_tile_surface);
}
