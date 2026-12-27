// A finger inside this app: a real UITouch that goes through UIApplication, so that UIKit's own recognisers see a drag.
// Needs no permission, no focus and no pointer. Main thread, except for `drag`.
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <objc/message.h>

typedef struct __IOHIDEvent *FingerEvent;
static UITouch *g_finger;

static void finger(UIWindow *w, CGPoint p, UITouchPhase phase) {
    typedef FingerEvent (*Hand)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t,
                                double, double, double, double, double, boolean_t, boolean_t, uint32_t);
    typedef FingerEvent (*Tip)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
                               double, double, double, double, double, boolean_t, boolean_t, uint32_t);
    static Hand hand;
    static Tip tip;
    static void (*append)(FingerEvent, FingerEvent, uint32_t);
    if (!hand) {
        void *io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
        hand = (Hand)dlsym(io, "IOHIDEventCreateDigitizerEvent");
        tip = (Tip)dlsym(io, "IOHIDEventCreateDigitizerFingerEvent");
        append = (void (*)(FingerEvent, FingerEvent, uint32_t))dlsym(io, "IOHIDEventAppendEvent");
    }
#define TELL(o, sel, type, ...) ((void (*)(id, SEL, type))objc_msgSend)(o, NSSelectorFromString(sel), __VA_ARGS__)
    BOOL down = phase != UITouchPhaseEnded;
    if (phase == UITouchPhaseBegan) {
        g_finger = [UITouch new];
        TELL(g_finger, @"setWindow:", id, w);
        TELL(g_finger, @"setTapCount:", NSUInteger, 1);
    }
    ((void (*)(id, SEL, CGPoint, BOOL))objc_msgSend)(g_finger, NSSelectorFromString(@"_setLocationInWindow:resetPrevious:"), p, phase == UITouchPhaseBegan);
    if (phase == UITouchPhaseBegan) {
        TELL(g_finger, @"setView:", id, [w hitTest:p withEvent:nil]);
        TELL(g_finger, @"_setIsFirstTouchForView:", BOOL, YES);
    }
    TELL(g_finger, @"setPhase:", NSInteger, phase);
    TELL(g_finger, @"setTimestamp:", double, NSProcessInfo.processInfo.systemUptime);
    uint64_t now = mach_absolute_time();
    uint32_t mask = phase == UITouchPhaseMoved ? 4 : 3; // moved; touched and in range
    FingerEvent all = hand(NULL, now, 3, 0, 0, mask, 0, p.x, p.y, 0, 0, 0, down, down, 0);
    FingerEvent one = tip(NULL, now, 1, 2, mask, p.x, p.y, 0, 0, 0, down, down, 0);
    append(all, one, 0);
    TELL(g_finger, @"_setHidEvent:", FingerEvent, all);
    UIEvent *e = ((id (*)(id, SEL))objc_msgSend)(UIApplication.sharedApplication, NSSelectorFromString(@"_touchesEvent"));
    ((void (*)(id, SEL))objc_msgSend)(e, NSSelectorFromString(@"_clearTouches"));
    TELL(e, @"_setHIDEvent:", FingerEvent, all);
    ((void (*)(id, SEL, id, BOOL))objc_msgSend)(e, NSSelectorFromString(@"_addTouch:forDelayedDelivery:"), g_finger, NO);
    [UIApplication.sharedApplication sendEvent:e];
    CFRelease(one);
    CFRelease(all);
    if (down) return;
    ((void (*)(id, SEL))objc_msgSend)(e, NSSelectorFromString(@"_clearTouches"));
    g_finger = nil;
#undef TELL
}

/// Drags by `dy` points in `s` seconds, keeps still for `hold` seconds, does `held` and lets go. Not on the main thread.
static void drag(UIWindow *w, CGPoint from, double dy, double s, double hold, dispatch_block_t held) {
    __block double y = from.y;
    void (^put)(UITouchPhase) = ^(UITouchPhase ph) { dispatch_sync(dispatch_get_main_queue(), ^{ finger(w, CGPointMake(from.x, y), ph); }); };
    put(UITouchPhaseBegan);
    int n = (int)fmax(4.0, s / 0.016);
    for (int i = 1; i <= n; i++) {
        usleep(16000);
        y = from.y + dy * i / n;
        put(UITouchPhaseMoved);
    }
    for (double t = 0; t < hold; t += 0.05) {
        usleep(50000);
        put(UITouchPhaseMoved);
    }
    if (held) held();
    usleep(16000);
    put(UITouchPhaseEnded);
}
