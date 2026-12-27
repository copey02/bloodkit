// Loaded into the apps of scripts/test-mac-scroll-together.sh. Turns the wheel over the window and takes pictures of that
// window while it scrolls: what BloodKit draws (the left part) and AppKit's controls (the right part) must have moved
// equally far in every one.
// Ends with 0 (pass), 1 (a fault) or 77 (no pictures).
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include "look.h"

typedef struct { double at; int drawn, hosted; } Seen;

static NSScrollView *listIn(NSView *v) {
    if ([v isKindOfClass:NSScrollView.class] && ((NSScrollView *)v).documentView.frame.size.height > 700.0) return (NSScrollView *)v;
    for (NSView *s in v.subviews) { NSScrollView *f = listIn(s); if (f) return f; }
    return nil;
}
static NSView *canvasIn(NSView *v) {
    if ([NSStringFromClass(v.class) isEqualToString:@"BKCanvasView"]) return v;
    for (NSView *s in v.subviews) { NSView *f = canvasIn(s); if (f) return f; }
    return nil;
}

static void run(void) {
    static Lines rest, now;
    int left = atoi(getenv("BK_TOGETHER_LEFT")), mid = atoi(getenv("BK_TOGETHER_MIDDLE"));
    static Seen seen[4000];
    __block NSWindow *w = nil;
    for (int k = 0; k < 100 && !w; k++) {
        usleep(50000);
        dispatch_sync(dispatch_get_main_queue(), ^{ for (NSWindow *x in NSApp.windows) if (x.visible && canvasIn(x.contentView.superview)) w = x; });
    }
    if (!w) { printf("no window\n"); exit(1); }
    usleep(1500000);
    __block CGWindowID win;
    dispatch_sync(dispatch_get_main_queue(), ^{ win = (CGWindowID)w.windowNumber; });
    if (!look(win, left, mid, &rest)) { printf("TOGETHER_SKIPPED macOS gives no picture of the window\n"); exit(77); }
    __block BOOL on = YES;
    __block int asked = 0;
    double start = CACurrentMediaTime();
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(t, DISPATCH_TIME_NOW, NSEC_PER_SEC / 90, 0);
    dispatch_source_set_event_handler(t, ^{
        if (!on) return;
        // Down and up again between 0 and 170 points, four times in three seconds.
        int want = (int)lround(85.0 - 85.0 * cos((CACurrentMediaTime() - start) * 2.0 * M_PI / 0.75));
        if (want == asked) return;
        NSView *to = listIn(w.contentView.superview) ?: canvasIn(w.contentView.superview);
        [to scrollWheel:wheel(asked - want)];
        asked = want;
    });
    dispatch_resume(t);
    int n = 0;
    while (CACurrentMediaTime() - start < 3.0 && n < 4000) {
        double at = CACurrentMediaTime();
        if (!look(win, left, mid, &now)) continue;
        seen[n++] = (Seen){ at, moved(rest.drawn, now.drawn, now.h), moved(rest.hosted, now.hosted, now.h) };
        usleep(1000);
    }
    dispatch_sync(dispatch_get_main_queue(), ^{ on = NO; });
    usleep(700000);
    look(win, left, mid, &now);
    int restD = moved(rest.drawn, now.drawn, now.h), restC = moved(rest.hosted, now.hosted, now.h);
    int apart = 0, moving = 0, most = 0, far = 0;
    double sum = 0.0;
    for (int i = 0; i < n; i++) {
        int d = abs(seen[i].drawn - seen[i].hosted);
        if (i > 0 && seen[i].hosted != seen[i - 1].hosted) moving++;
        if (d > 1) apart++;
        if (d > most) most = d;
        if (abs(seen[i].hosted) > far) far = abs(seen[i].hosted);
        sum += d;
        if (getenv("BK_TOGETHER_ALL")) printf("%5.0f ms  drawn %4d  controls %4d\n", (seen[i].at - start) * 1000.0, seen[i].drawn, seen[i].hosted);
    }
    BOOL enough = moving >= 20 && far >= 100;
    BOOL ok = enough && apart == 0 && restD == restC;
    printf("%s %d pictures, in %d of them the controls had moved on, by up to %d pt: text and controls apart in %d, %.1f pt on average and %d pt at most; %d pt at rest\n",
           ok ? "ok  " : "BAD ", n, moving, far, apart, sum / MAX(1, n), most, abs(restD - restC));
    if (!enough) printf("BAD  too little was seen to judge\n");
    fflush(stdout);
    _exit(ok ? 0 : 1);
}

__attribute__((constructor)) static void begin(void) {
    setbuf(stdout, NULL);
    findCamera();
    [NSThread detachNewThreadWithBlock:^{ @autoreleasepool { run(); } }];
}
