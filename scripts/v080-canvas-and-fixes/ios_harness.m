// Linked into the app of scripts/test-v080-canvas-and-fixes.sh --ios. The iPhone half of mac_harness.m, on the real UIKit
// views: canvases that take a page, a pushed page and a cover, their buttons, and fingers that drag on them. Nothing comes to
// the front, and the clipboard is one of the test's own.
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#include <objc/runtime.h>
#include <stdatomic.h>
#include "bloodkit_abi.h"

static int g_bad, g_shot;
static FILE *g_out;
static _Atomic int g_frames, g_commands;
static UIPasteboard *g_board;

@interface UIView (BKIOSCanvasView)
- (UIImage *)snapshotPreviewImageForRect:(CGRect)rectPt;
- (BOOL)dragsAtPoint:(CGPoint)pt;
@end

static void check(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    fprintf(g_out, "%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(g_out);
}
static void swap(Class c, SEL s, id block) {
    Method m = class_getInstanceMethod(c, s);
    if (!m || !class_addMethod(c, s, imp_implementationWithBlock(block), method_getTypeEncoding(m)))
        method_setImplementation(m, imp_implementationWithBlock(block));
}
static void takeOver(void) {
    g_board = [UIPasteboard pasteboardWithUniqueName];
    swap(object_getClass(UIPasteboard.class), @selector(generalPasteboard), ^id(id me) { (void)me; return g_board; });
    SEL next = @selector(nextDrawable);
    id (*was)(id, SEL) = (void *)class_getMethodImplementation(CAMetalLayer.class, next);
    swap(CAMetalLayer.class, next, ^id(id me) { atomic_fetch_add(&g_frames, 1); return was(me, next); });
    Class queue = object_getClass([MTLCreateSystemDefaultDevice() newCommandQueue]);
    SEL buffer = @selector(commandBuffer);
    id (*wasBuffer)(id, SEL) = (void *)class_getMethodImplementation(queue, buffer);
    swap(queue, buffer, ^id(id me) { atomic_fetch_add(&g_commands, 1); return wasBuffer(me, buffer); });
}

// --- Steps on the main thread ---

static void rest(double s) { usleep((useconds_t)(s * 1e6)); }
static void on(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static UIWindow *mainWindow(void) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w.rootViewController) return w;
    }
    return nil;
}
static int count(NSString *t) { return t.length > 2u ? [[t substringFromIndex:2] intValue] : -1; }
/// The newest title: a tab that doesn't show keeps an old one.
static NSString *titleIn(UIViewController *vc) {
    NSString *best = [vc.navigationItem.title hasPrefix:@"n="] ? vc.navigationItem.title : nil;
    NSMutableArray<UIViewController *> *inner = [vc.childViewControllers mutableCopy];
    if (vc.presentedViewController && vc.presentedViewController.presentingViewController == vc) [inner addObject:vc.presentedViewController];
    for (UIViewController *c in inner) { NSString *t = titleIn(c); if (t && count(t) >= count(best)) best = t; }
    return best;
}
static NSString *title(void) { __block NSString *t; on(^{ t = titleIn(mainWindow().rootViewController); }); return t ?: @""; }
static BOOL waits(BOOL (^is)(void)) {
    for (int i = 0; i < 200; i++) {
        __block BOOL ok;
        on(^{ ok = is(); });
        if (ok) return YES;
        rest(0.015);
    }
    return NO;
}
static BOOL says(NSString *text) { return waits(^{ return [titleIn(mainWindow().rootViewController) containsString:text]; }); }
static void command(const char *c) {
    int before = count(title());
    bk_post_user_message(0, 900u, 0u, (const uint8_t *)c, strlen(c));
    waits(^BOOL { return count(titleIn(mainWindow().rootViewController)) > before; });
    rest(0.2);
}

// --- What VoiceOver finds on the page ---

static UIView *find(UIView *in, BOOL (^is)(UIView *)) {
    if (in.hidden) return nil;
    for (UIView *v in in.subviews.reverseObjectEnumerator) { UIView *f = find(v, is); if (f) return f; }
    return is(in) ? in : nil;
}
/// The canvas in front.
static UIView *canvas(void) {
    return find(mainWindow(), ^BOOL(UIView *v) { return [NSStringFromClass(v.class) isEqualToString:@"BKIOSCanvasView"] && v.accessibilityElements.count > 0u; });
}
static UIAccessibilityElement *element(NSString *label) {
    __block UIAccessibilityElement *found = nil;
    on(^{ for (id e in canvas().accessibilityElements) if ([e isKindOfClass:UIAccessibilityElement.class] && [[e accessibilityLabel] hasPrefix:label]) { found = e; break; } });
    return found;
}
static UIAccessibilityElement *has(NSString *label) { for (int i = 0; i < 60; i++) { UIAccessibilityElement *e = element(label); if (e) return e; rest(0.03); } return nil; }
static CGRect place(UIAccessibilityElement *e) { __block CGRect r = CGRectZero; if (e) on(^{ r = e.accessibilityFrameInContainerSpace; }); return r; }
static UIAccessibilityTraits traits(UIAccessibilityElement *e) { __block UIAccessibilityTraits t = 0; if (e) on(^{ t = e.accessibilityTraits; }); return t; }
static NSString *what(void) {
    NSMutableString *s = [NSMutableString string];
    on(^{ for (UIAccessibilityElement *e in canvas().accessibilityElements) [s appendFormat:@"     %llx \"%@\" %@\n", (unsigned long long)e.accessibilityTraits, e.accessibilityLabel, NSStringFromCGRect([e isKindOfClass:UIAccessibilityElement.class] ? e.accessibilityFrameInContainerSpace : CGRectZero)]; });
    return s;
}
/// How large the drawing is, which the name of its pad says.
static CGSize drawn(void) {
    UIAccessibilityElement *e = has(@"Pad ");
    __block NSArray *n;
    on(^{ n = [e.accessibilityLabel componentsSeparatedByString:@" "]; });
    return n.count == 4 ? CGSizeMake([n[1] doubleValue], [n[3] doubleValue]) : CGSizeZero;
}

/// What the page draws. The window server has nothing of a Catalyst window that was never in front. BK_SHOT=/path/name keeps
/// them.
static UIImage *shot(void) {
    rest(0.4);
    __block UIImage *img;
    on(^{
        img = [canvas() snapshotPreviewImageForRect:canvas().bounds];
        if (getenv("BK_SHOT")) [UIImagePNGRepresentation(img) writeToFile:[NSString stringWithFormat:@"%s-%d.png", getenv("BK_SHOT"), ++g_shot] atomically:YES];
    });
    return img;
}
static BOOL red(UIImage *img, CGPoint p) {
    uint8_t px[4] = {0};
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px, 1, 1, 8, 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextTranslateCTM(c, -p.x, p.y - img.size.height + 1.0);
    CGContextDrawImage(c, CGRectMake(0.0, 0.0, img.size.width, img.size.height), img.CGImage);
    CGContextRelease(c);
    CGColorSpaceRelease(space);
    return px[0] > 180 && px[1] < 90 && px[2] < 90;
}

// --- A finger ---

/// UIKit makes the real ones. The canvas asks one only where and when it is.
@interface TestTouch : UITouch
@property (nonatomic) CGPoint at;
@property (nonatomic) double when;
@end
@implementation TestTouch
- (CGPoint)locationInView:(UIView *)v { (void)v; return _at; }
- (NSTimeInterval)timestamp { return _when; }
- (NSUInteger)tapCount { return 1; }
- (CGFloat)force { return 0.0; }
- (CGFloat)maximumPossibleForce { return 0.0; }
@end

static TestTouch *g_touch;
static UIView *g_touched;
static void finger(int phase, CGPoint p) {
    on(^{
        if (phase == 0) { g_touch = [TestTouch new]; g_touched = canvas(); }
        g_touch.at = p;
        g_touch.when = CACurrentMediaTime();
        NSSet *all = [NSSet setWithObject:g_touch];
        if (phase == 0) [g_touched touchesBegan:all withEvent:nil];
        else if (phase == 1) [g_touched touchesMoved:all withEvent:nil];
        else if (phase == 2) [g_touched touchesEnded:all withEvent:nil];
        else [g_touched touchesCancelled:all withEvent:nil];
    });
    rest(0.05);
}
static CGPoint part(CGRect r, double x, double y) { return CGPointMake(CGRectGetMinX(r) + r.size.width * x, CGRectGetMinY(r) + r.size.height * y); }
static void tap(NSString *label) {
    CGRect r = place(has(label));
    if (r.size.width <= 0.0) { check(NO, [@"there is no " stringByAppendingString:label]); return; }
    finger(0, part(r, 0.5, 0.5));
    finger(2, part(r, 0.5, 0.5));
    rest(0.1);
}

static UIScrollView *pageScroll(void) {
    __block UIScrollView *best = nil;
    on(^{
        NSMutableArray<UIView *> *todo = [NSMutableArray arrayWithObject:mainWindow()];
        for (NSUInteger i = 0; i < todo.count; i++) {
            if (todo[i].hidden) continue;
            UIScrollView *s = (UIScrollView *)todo[i];
            if ([s isKindOfClass:UIScrollView.class] && s.contentSize.height > 1500.0) best = s;
            [todo addObjectsFromArray:todo[i].subviews];
        }
    });
    return best;
}

/// Neither a frame nor work for the GPU once nothing changes.
static void testRest(NSString *when) {
    int frames = 0, commands = 0;
    for (int i = 0; i < 60; i++) {
        frames = g_frames; commands = g_commands;
        rest(0.4);
        if (frames == g_frames && commands == g_commands) break;
    }
    rest(2.0);
    check(g_commands > 0 && frames == g_frames && commands == g_commands, [NSString stringWithFormat:@"%@: %d frames and %d command buffers in 2 seconds", when, g_frames - frames, g_commands - commands]);
}

// --- The tests ---

static void testPlayer(const char *art) {
    UIAccessibilityElement *play = has(@"Play"), *scrub = has(@"Position"), *pad = has(@"Pad ");
    CGRect p = place(play), s = place(scrub), d = place(pad);
    CGSize size = drawn();
    __block CGSize all;
    __block UIEdgeInsets safe;
    on(^{ all = canvas().bounds.size; safe = mainWindow().rootViewController.view.safeAreaInsets; });
    check((traits(play) & UIAccessibilityTraitButton) != 0 && p.size.width == 44.0 && p.size.height == 44.0, [@"a tap region is a button where it was put: " stringByAppendingString:NSStringFromCGRect(p)]);
    check((traits(scrub) & UIAccessibilityTraitAdjustable) != 0 && (traits(pad) & UIAccessibilityTraitAdjustable) == 0, @"a drag region with a value is adjustable");
    check(fabs(size.width - s.size.width - 40.0) < 1.0 && size.width > all.width - 60.0 && size.height > 300.0 && CGRectGetMaxY(d) <= all.height - safe.bottom + 0.5, [NSString stringWithFormat:@"the canvas fills the page between its bars: %@ of %@", NSStringFromCGSize(size), NSStringFromCGSize(all)]);
    CGPoint origin = CGPointMake(CGRectGetMinX(p) - 80.0, CGRectGetMinY(p) - 180.0), inArt = CGPointMake(origin.x + 80.0, origin.y + 80.0);
    check(!red(shot(), inArt), @"without a file there is no picture");
    command([@"art:" stringByAppendingString:@(art)].UTF8String);
    BOOL shows = NO;
    UIImage *img = nil;
    for (int i = 0; i < 10 && !shows; i++) { img = shot(); shows = red(img, inArt); }
    check(shows && !red(img, CGPointMake(origin.x + 21.5, origin.y + 21.5)) && !red(img, CGPointMake(origin.x + 220.0, origin.y + 80.0)), @"the picture of the file is drawn, with round corners");

    tap(@"Play");
    check(says(@"last=play:stage "), [@"a tap on a region goes to the app: " stringByAppendingString:title()]);
    UIAccessibilityElement *back = has(@"Back");
    on(^{ [back accessibilityActivate]; });
    check(says(@"last=back "), @"so does VoiceOver's double tap");
    // A finger that slides off the button does nothing
    finger(0, part(p, 0.5, 0.5)); finger(1, part(p, 0.5, 5.0)); finger(2, part(p, 0.5, 5.0));
    rest(0.2);
    check([title() containsString:@"last=back "], @"a finger that slid off a button presses nothing");

    __block BOOL drags, taps;
    on(^{ drags = [canvas() dragsAtPoint:part(s, 0.5, 0.5)]; taps = [canvas() dragsAtPoint:part(p, 0.5, 0.5)]; });
    check(drags && !taps, @"UIKit's swipe back leaves the scrubber alone, and not the button");
    int frames = g_frames;
    finger(0, part(s, 0.5, 0.5));
    check(says(@" at=50 drags=[b]"), [@"a finger on the scrubber goes there at once: " stringByAppendingString:title()]);
    BOOL follows = YES;
    for (int i = 1; i <= 8; i++) { finger(1, part(s, 0.5 + 0.05 * i, 0.5 + i)); follows = follows && says([NSString stringWithFormat:@" at=%d ", 50 + 5 * i]); }
    check(follows && says(@"drags=[bcccccccc]"), [@"each move is a step, also far below the track: " stringByAppendingString:title()]);
    check(g_frames - frames >= 4, [NSString stringWithFormat:@"with frames on the way: %d for 9 steps", g_frames - frames]);
    finger(2, part(s, 0.3, 0.5));
    check(says(@" at=30 drags=[bcccccccce]"), [@"it ends where the finger went up: " stringByAppendingString:title()]);
    finger(0, part(s, 0.6, 0.5));
    finger(3, part(s, 0.6, 0.5));
    check(says(@"drags=[be]"), [@"a touch that the system takes away ends the drag too: " stringByAppendingString:title()]);
    __block NSString *value;
    UIAccessibilityElement *now = has(@"Position");
    on(^{ value = now.accessibilityValue; [now accessibilityDecrement]; });
    check([value isEqualToString:@"60 percent"] && says(@" at=50 "), [NSString stringWithFormat:@"VoiceOver reads its value and moves it by a tenth: %@, then %@", value, title()]);
    finger(0, part(d, 0.1, 0.2)); finger(1, part(d, 0.5, 0.5)); finger(2, part(d, 0.9, 0.8));
    check(says(@"spot=[90,80]") && says(@"drags=[bce]"), [@"the pad is dragged both ways: " stringByAppendingString:title()]);
    testRest(@"a page canvas at rest");
}

static void testTall(void) {
    command("go:tall");
    rest(0.5);
    UIScrollView *s = pageScroll();
    __block double most = 0.0;
    on(^{ most = s.contentSize.height + s.adjustedContentInset.bottom - s.bounds.size.height; });
    check(s != nil && most > 1000.0, [NSString stringWithFormat:@"one with a height scrolls in UIKit's scroll view: %.0f points", most]);
    on(^{ [s setContentOffset:CGPointMake(0.0, most) animated:NO]; });
    rest(0.4);
    CGRect d = place(has(@"Pad "));
    check(drawn().height == 2000.0 && CGRectGetMinY(d) > 0.0, [@"its last part is in sight then: " stringByAppendingString:NSStringFromCGRect(d)]);
    __block CGPoint was;
    on(^{ was = s.contentOffset; });
    finger(0, part(d, 0.2, 0.5)); finger(1, part(d, 0.4, 0.2)); finger(1, part(d, 0.6, -1.0)); finger(2, part(d, 0.7, 0.5));
    check(says(@"spot=[70,50]") && says(@"drags=[bcce]"), [@"and is dragged there: " stringByAppendingString:title()]);
    __block BOOL still;
    on(^{ still = CGPointEqualToPoint(was, s.contentOffset); });
    check(still, @"while the page stays where it is");
    shot();
    testRest(@"a tall canvas at rest");
}

static void testCover(void) {
    command("go:stage");
    command("push");
    rest(0.8);
    check(says(@"depth=1 ") && drawn().height > 300.0, [@"a pushed page has a canvas of its own: " stringByAppendingString:title()]);
    tap(@"Play");
    check(says(@"last=play:deep "), [@"with its button: " stringByAppendingString:title()]);
    command("pop");
    rest(0.8);
    command("cover");
    rest(1.0);
    if (getenv("BK_LIST")) fprintf(g_out, "%s", what().UTF8String);
    CGSize size = drawn();
    check(size.height > 300.0, [@"a cover has a canvas: " stringByAppendingString:NSStringFromCGSize(size)]);
    tap(@"Play");
    check(says(@"last=play:cover "), [@"with its button: " stringByAppendingString:title()]);
    CGRect s = place(has(@"Position"));
    finger(0, part(s, 0.1, 0.5));
    for (int i = 1; i <= 5; i++) finger(1, part(s, 0.1 + 0.14 * i, 0.5));
    finger(2, part(s, 0.8, 0.5));
    check(says(@" at=80 drags=[bccccce]"), [@"and its scrubber: " stringByAppendingString:title()]);
    shot();
    testRest(@"a cover's canvas at rest");
}

static void run(void) {
    __block NSString *art;
    if (!waits(^{ return (BOOL)(canvas().accessibilityElements.count > 3u); })) { check(NO, @"no page"); goto done; }
    rest(0.8);
    if (getenv("BK_LIST")) fprintf(g_out, "%s", what().UTF8String);
    on(^{
        art = [NSTemporaryDirectory() stringByAppendingPathComponent:@"bk-studio-art.png"];
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(64.0, 64.0)];
        [[r PNGDataWithActions:^(UIGraphicsImageRendererContext *c) { [[UIColor colorWithRed:0.88 green:0.12 blue:0.12 alpha:1.0] setFill]; [c fillRect:CGRectMake(0.0, 0.0, 64.0, 64.0)]; }] writeToFile:art atomically:YES];
    });
    testPlayer(art.fileSystemRepresentation);
    testTall();
    testCover();
    [NSFileManager.defaultManager removeItemAtPath:art error:nil];
done:
    on(^{ [UIPasteboard removePasteboardWithName:g_board.name]; });
    fprintf(g_out, "%s\n", g_bad == 0 ? "STUDIO_PASS" : "STUDIO_FAIL");
    fflush(g_out);
    _exit(g_bad ? 1 : 0);
}

__attribute__((constructor)) static void start(void) {
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    NSUInteger at = [args indexOfObject:@"--test-out"];
    g_out = at != NSNotFound && at + 1u < args.count ? fopen(args[at + 1u].fileSystemRepresentation, "w") : stdout;
    if (!g_out) _exit(2);
    takeOver();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{ check(NO, @"no end after 80 seconds"); fprintf(g_out, "STUDIO_FAIL\n"); fflush(g_out); _exit(1); });
    [NSThread detachNewThreadWithBlock:^{ usleep(1500000); run(); }];
}
