// Shared helpers for the AppKit test harnesses in scripts/.
#ifndef BLOODKIT_MAC_HARNESS_H
#define BLOODKIT_MAC_HARNESS_H

#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

#ifndef BK_HARNESS_FAIL_PREFIX
#define BK_HARNESS_FAIL_PREFIX "FAIL"
#endif

static inline void bkHarnessFail(const char *message, int line) {
    fprintf(stderr, "%s (line %d): %s\n", BK_HARNESS_FAIL_PREFIX, line, message);
    fflush(stderr);
    exit(1);
}

#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        NSString *_bkMsg = [NSString stringWithFormat:@fmt, ##__VA_ARGS__]; \
        bkHarnessFail(_bkMsg.UTF8String, __LINE__); \
    } \
} while (0)

static inline void bkPumpRunLoop(double seconds, double step) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([until timeIntervalSinceNow] > 0.0) {
        @autoreleasepool {
            NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                             untilDate:[NSDate dateWithTimeIntervalSinceNow:step]
                                                inMode:NSDefaultRunLoopMode
                                               dequeue:YES];
            if (ev) [NSApp sendEvent:ev];
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:step]];
        }
    }
}

static inline void pumpRunLoop(double seconds) { bkPumpRunLoop(seconds, 0.004); }

static inline NSView *bkFindView(NSView *view, Class cls) {
    if ([view isKindOfClass:cls]) return view;
    for (NSView *sub in view.subviews) {
        NSView *found = bkFindView(sub, cls);
        if (found) return found;
    }
    return nil;
}

static inline NSView *bkFindViewNamed(NSView *view, NSString *className) {
    if ([NSStringFromClass(view.class) isEqualToString:className]) return view;
    for (NSView *sub in view.subviews) {
        NSView *found = bkFindViewNamed(sub, className);
        if (found) return found;
    }
    return nil;
}

// Whether the subview of class `cls` sits above every other visible subview of the canvas.
static inline BOOL bkViewInFront(NSView *canvas, NSString *cls) {
    CGFloat mine = -1.0, others = 0.0;
    for (CALayer *layer in canvas.layer.sublayers) {
        NSView *view = [layer.delegate isKindOfClass:[NSView class]] ? (NSView *)layer.delegate : nil;
        if ([NSStringFromClass(view.class) isEqualToString:cls]) mine = layer.zPosition;
        else if (!view.hidden) others = fmax(others, layer.zPosition);
    }
    return mine > others;
}

static inline NSEvent *bkMakeKeyEvent(NSWindow *win, unsigned short keyCode, NSString *chars) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown
                            location:NSZeroPoint
                       modifierFlags:0
                           timestamp:CACurrentMediaTime()
                        windowNumber:win.windowNumber
                             context:nil
                          characters:chars
         charactersIgnoringModifiers:chars
                           isARepeat:NO
                             keyCode:keyCode];
}

static inline void bkSyncStandardSplit(uint64_t handle, uint32_t flags, float contentMinW) {
    BkMacSplitConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.flags = flags;
    cfg.sidebar_min_w = 180.0f; cfg.sidebar_max_w = 320.0f; cfg.sidebar_init_w = 220.0f;
    cfg.content_min_w = contentMinW;
    cfg.inspector_min_w = 220.0f; cfg.inspector_max_w = 380.0f; cfg.inspector_init_w = 290.0f;
    bk_mac_split_sync(handle, &cfg, NULL, 0);
}

#endif
