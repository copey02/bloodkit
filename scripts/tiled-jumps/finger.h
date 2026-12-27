// A finger on a window of this app, as UIKit gets it from the screen: gestures, scrolling and controls all follow it.
// It needs no focus and moves no mouse. For the harnesses of the iPhone tests.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <mach/mach_time.h>

#define FINGER_CALL(type, o, name, ...) ((type)objc_msgSend)((o), NSSelectorFromString(name), ##__VA_ARGS__)

/// Puts the finger down on, moves it to, or lifts it from `p`, a point of the window. Main thread, one finger at a time.
static void finger(UIWindow *w, UITouchPhase phase, CGPoint p) {
    typedef CFTypeRef HID;
    typedef HID (*Hand)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t,
                        double, double, double, double, double, Boolean, Boolean, uint32_t);
    typedef HID (*Tip)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
                       double, double, double, double, double, Boolean, Boolean, uint32_t);
    Hand make_hand = (Hand)dlsym(RTLD_DEFAULT, "IOHIDEventCreateDigitizerEvent");
    Tip make_tip = (Tip)dlsym(RTLD_DEFAULT, "IOHIDEventCreateDigitizerFingerEvent");
    void (*append)(HID, HID, uint32_t) = (void (*)(HID, HID, uint32_t))dlsym(RTLD_DEFAULT, "IOHIDEventAppendEvent");
    void (*set)(HID, uint32_t, CFIndex) = (void (*)(HID, uint32_t, CFIndex))dlsym(RTLD_DEFAULT, "IOHIDEventSetIntegerValue");
    static UITouch *t;
    if (phase == UITouchPhaseBegan) {
        UIView *hit = [w hitTest:p withEvent:nil];
        t = [[UITouch alloc] init];
        FINGER_CALL(void (*)(id, SEL, id), t, @"setWindow:", w);
        FINGER_CALL(void (*)(id, SEL, NSUInteger), t, @"setTapCount:", 1);
        FINGER_CALL(void (*)(id, SEL, id), t, @"setView:", hit);
        // With one finger this is always the first touch. A button needs it marked to start tracking.
        FINGER_CALL(void (*)(id, SEL, BOOL), t, @"_setIsFirstTouchForView:", YES);
        if ([t respondsToSelector:NSSelectorFromString(@"setGestureView:")]) FINGER_CALL(void (*)(id, SEL, id), t, @"setGestureView:", hit);
    }
    FINGER_CALL(void (*)(id, SEL, CGPoint, BOOL), t, @"_setLocationInWindow:resetPrevious:", p, phase == UITouchPhaseBegan);
    FINGER_CALL(void (*)(id, SEL, NSInteger), t, @"setPhase:", phase);
    FINGER_CALL(void (*)(id, SEL, double), t, @"setTimestamp:", NSProcessInfo.processInfo.systemUptime);
    BOOL down = phase != UITouchPhaseEnded;
    uint32_t mask = phase == UITouchPhaseMoved ? 4 : 3;
    HID hand = make_hand(NULL, mach_absolute_time(), 3, 0, 0, mask, 0, 0, 0, 0, 0, 0, 0, down, 0);
    HID tip = make_tip(NULL, mach_absolute_time(), 1, 2, mask, p.x, p.y, 0, 0, 0, down, down, 0);
    set(hand, 0xB0019, 1);
    set(tip, 0xB0019, 1);
    append(hand, tip, 0);
    FINGER_CALL(void (*)(id, SEL, HID), t, @"_setHidEvent:", hand);
    UIEvent *ev = FINGER_CALL(id (*)(id, SEL), UIApplication.sharedApplication, @"_touchesEvent");
    FINGER_CALL(void (*)(id, SEL), ev, @"_clearTouches");
    FINGER_CALL(void (*)(id, SEL, HID), ev, @"_setHIDEvent:", hand);
    FINGER_CALL(void (*)(id, SEL, id, BOOL), ev, @"_addTouch:forDelayedDelivery:", t, NO);
    [UIApplication.sharedApplication sendEvent:ev];
    CFRelease(tip);
    CFRelease(hand);
}
