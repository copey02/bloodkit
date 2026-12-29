// Linked into the app of scripts/test-pidesk-s3-richtext.sh --ios. The iPhone half of mac_harness.m: a long press that goes on
// through the text, the edit menu, copying, links, buttons, find and rest. The menu isn't opened, only asked what is in it, the
// clipboard is one of the test's own, and no link leaves the app.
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
static NSMutableArray<NSURL *> *g_opened;
static UIEditMenuConfiguration *g_menu; // the last one that was to open
static UIEditMenuInteraction *g_menuFrom;

@interface UIView (BKIOSCanvasView)
- (void)onTextSelectPress:(UIGestureRecognizer *)gr;
- (UIImage *)snapshotPreviewImageForRect:(CGRect)rectPt;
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
    g_opened = [NSMutableArray array];
    g_board = [UIPasteboard pasteboardWithUniqueName];
    swap(object_getClass(UIPasteboard.class), @selector(generalPasteboard), ^id(id me) { (void)me; return g_board; });
    swap(UIApplication.class, @selector(openURL:options:completionHandler:), ^(id me, NSURL *u, NSDictionary *o, void (^done)(BOOL)) {
        (void)me; (void)o;
        [g_opened addObject:u];
        if (done) done(YES);
    });
    swap(UIEditMenuInteraction.class, @selector(presentEditMenuWithConfiguration:), ^(id me, UIEditMenuConfiguration *c) { g_menuFrom = me; g_menu = c; });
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
static NSString *titleIn(UIViewController *vc) {
    if ([vc.navigationItem.title hasPrefix:@"n="]) return vc.navigationItem.title;
    for (UIViewController *c in vc.childViewControllers) { NSString *t = titleIn(c); if (t) return t; }
    return nil;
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
static int count(NSString *t) { return t.length > 2u ? [[t substringFromIndex:2] intValue] : -1; }
static void command(const char *c) {
    int before = count(title());
    bk_post_user_message(0, 900u, 0u, (const uint8_t *)c, strlen(c));
    waits(^BOOL { return count(titleIn(mainWindow().rootViewController)) > before; });
    rest(0.2);
}

// --- What VoiceOver finds on the page ---

/// The canvas that has it, and it.
static UIAccessibilityElement *in(UIView *v, UIAccessibilityTraits trait, NSString *label, UIView **owner) {
    if (v.hidden) return nil;
    if ([NSStringFromClass(v.class) isEqualToString:@"BKIOSCanvasView"])
        for (id e in v.accessibilityElements)
            if ([e isKindOfClass:UIAccessibilityElement.class] && ([e accessibilityTraits] & trait) != 0 && [[e accessibilityLabel] containsString:label]) { *owner = v; return e; }
    for (UIView *k in v.subviews) { UIAccessibilityElement *f = in(k, trait, label, owner); if (f) return f; }
    return nil;
}
static UIView *g_canvas; // the one with the page
static UIAccessibilityElement *element(UIAccessibilityTraits trait, NSString *label) {
    __block UIAccessibilityElement *e;
    on(^{ UIView *v = nil; e = in(mainWindow(), trait, label, &v); if (e) g_canvas = v; });
    return e;
}
static CGRect place(UIAccessibilityElement *e) { __block CGRect r = CGRectZero; if (e) on(^{ r = e.accessibilityFrameInContainerSpace; }); return r; }
static CGPoint topLeft(CGRect r) { return CGPointMake(CGRectGetMinX(r) + 2.0, CGRectGetMinY(r) + 10.0); }
static CGPoint lowRight(CGRect r) { return CGPointMake(CGRectGetMaxX(r) - 2.0, CGRectGetMaxY(r) - 6.0); }
static CGPoint middle(CGRect r) { return CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)); }

// --- Fingers ---

@interface TestPress : UILongPressGestureRecognizer
@property (nonatomic) CGPoint at;
@property (nonatomic) UIGestureRecognizerState now;
@end
@implementation TestPress
- (UIGestureRecognizerState)state { return _now; }
- (CGPoint)locationInView:(UIView *)view { (void)view; return _at; }
@end
static void press(UIGestureRecognizerState state, CGPoint p) {
    on(^{
        TestPress *g = [TestPress new];
        g.at = p;
        g.now = state;
        [g_canvas onTextSelectPress:g];
    });
    rest(0.06);
}
/// Whether the page's own long press would begin here: only on text, and not on a button in it.
static BOOL begins(CGPoint p) {
    __block BOOL yes = NO;
    on(^{
        for (UIGestureRecognizer *g in g_canvas.gestureRecognizers) {
            if (object_getClass(g) != UILongPressGestureRecognizer.class || ((UILongPressGestureRecognizer *)g).minimumPressDuration != 0.4) continue;
            // UIKit asks the recognizer where the finger is
            SEL at = @selector(locationInView:);
            Method m = class_getInstanceMethod(UILongPressGestureRecognizer.class, at);
            IMP was = method_getImplementation(m);
            IMP here = imp_implementationWithBlock(^CGPoint(id me, UIView *v) { (void)me; (void)v; return p; });
            method_setImplementation(m, here);
            yes = [(id<UIGestureRecognizerDelegate>)g_canvas gestureRecognizerShouldBegin:g];
            method_setImplementation(m, was);
            imp_removeBlock(here);
        }
    });
    return yes;
}
/// The app's own items in the edit menu that is to open.
static NSString *menuTitles(void) {
    __block NSString *s = nil;
    on(^{
        UIMenu *m = g_menu ? [g_menuFrom.delegate editMenuInteraction:g_menuFrom menuForConfiguration:g_menu suggestedActions:@[]] : nil;
        s = [[m.children valueForKey:@"title"] componentsJoinedByString:@"|"];
    });
    return s ?: @"none";
}
/// Whether UIKit puts its own item for this into the menu: it asks the canvas, which has the keyboard then.
static BOOL offers(SEL action) { __block BOOL yes; on(^{ yes = g_canvas.isFirstResponder && [g_canvas canPerformAction:action withSender:nil]; }); return yes; }
/// What Copy puts on the clipboard: the action of the edit menu and of Cmd+C.
static NSString *copied(void) {
    __block NSString *s;
    on(^{ g_board.items = @[]; if ([g_canvas canPerformAction:@selector(copy:) withSender:nil]) [g_canvas copy:nil]; });
    rest(0.15);
    on(^{ s = g_board.string; });
    return s ?: @"nothing";
}

// --- The picture ---

typedef struct { int marked, strong; } Marks;
/// How many pixels of the page have the colour of a match, and how many that of the active one. From the canvas itself: the
/// window server has no picture of a Catalyst window that was never in front.
static Marks marks(void) {
    __block Marks n = {0, 0};
    rest(0.4);
    on(^{
        CGImageRef img = [g_canvas snapshotPreviewImageForRect:g_canvas.bounds].CGImage;
        if (!img) return;
        if (getenv("BK_SHOT")) [UIImagePNGRepresentation([UIImage imageWithCGImage:img]) writeToFile:[NSString stringWithFormat:@"%s-%d.png", getenv("BK_SHOT"), ++g_shot] atomically:YES];
        size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
        uint8_t *px = calloc(w * h, 4);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef c = CGBitmapContextCreate(px, w, h, 8, w * 4, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        CGContextDrawImage(c, CGRectMake(0, 0, w, h), img);
        for (size_t i = 0; i < w * h; i++) {
            int r = px[i * 4], g = px[i * 4 + 1], b = px[i * 4 + 2];
            if (r > 200 && g > 130 && r - b > 70 && g - b > 40) { n.marked++; if (r - b > 140) n.strong++; }
        }
        CGContextRelease(c);
        CGColorSpaceRelease(cs);
        free(px);
    });
    return n;
}

// --- The tests ---

static void testSelection(void) {
    g_canvas = nil;
    CGRect own = place(element(UIAccessibilityTraitStaticText, @"Hello brave")), code = place(element(UIAccessibilityTraitStaticText, @"print(total)"));
    check(own.size.height > 20.0 && code.size.height > 20.0, [NSString stringWithFormat:@"VoiceOver reads the blocks: %@ %@", NSStringFromCGRect(own), NSStringFromCGRect(code)]);
    check(begins(topLeft(own)) && begins(middle(place(element(UIAccessibilityTraitLink, @"own link")))), @"a long press on text selects, also on a link in it");
    check(!begins(middle(place(element(UIAccessibilityTraitButton, @"Copy code")))) && !begins(CGPointMake(2.0, 2.0)), @"but not on a button, nor beside the text");
    press(UIGestureRecognizerStateBegan, topLeft(own));
    check(g_menu == nil, @"no menu while the finger is down");
    press(UIGestureRecognizerStateEnded, topLeft(own));
    check(waits(^{ return (BOOL)(g_menu != nil); }) && offers(@selector(copy:)) && offers(@selector(selectAll:)) && !offers(@selector(paste:)), @"UIKit's edit menu gets Copy and Select All, and no Paste");
    __block CGRect over;
    on(^{ over = [g_menuFrom.delegate editMenuInteraction:g_menuFrom targetRectForConfiguration:g_menu]; });
    check(CGRectContainsRect(CGRectInset(own, -2.0, -2.0), over) && over.size.width > 10.0 && over.size.width < own.size.width * 0.5, [@"it is over the word: " stringByAppendingString:NSStringFromCGRect(over)]);
    check([copied() isEqualToString:@"Hello"], [@"a long press takes the word: " stringByAppendingString:copied()]);
    UIEditMenuConfiguration *first = g_menu;
    press(UIGestureRecognizerStateBegan, topLeft(own));
    press(UIGestureRecognizerStateChanged, middle(code));
    press(UIGestureRecognizerStateChanged, lowRight(code));
    press(UIGestureRecognizerStateEnded, lowRight(code));
    check(waits(^{ return (BOOL)(g_menu != first); }), @"the menu opens again");
    NSString *across = copied();
    check([across isEqualToString:@"Hello brave own link again\n\nSecond paragraph here\n\nSee the web page\n\nlet total = 1\nprint(total)"], [@"the finger goes on through three blocks: " stringByAppendingString:across]);
    on(^{ [g_canvas selectAll:nil]; });
    rest(0.2);
    across = copied();
    check([across hasPrefix:@"Hello brave"] && [across hasSuffix:@"The needle is here, a second needle too"], @"Select All takes all blocks of the page, also those out of sight");
    check([title() containsString:@"last=start"], @"none of it is a tap for the app");
}

static void testLinks(void) {
    UIAccessibilityElement *own = element(UIAccessibilityTraitLink, @"own link"), *web = element(UIAccessibilityTraitLink, @"the web");
    check(own && web, @"VoiceOver has both links as links");
    on(^{ [own accessibilityActivate]; });
    check(says(@"last=link:app://one"), [@"the app's link goes to the app: " stringByAppendingString:title()]);
    NSString *before = title();
    on(^{ [web accessibilityActivate]; });
    check(waits(^{ return (BOOL)(g_opened.count == 1u); }) && [g_opened[0].absoluteString isEqualToString:@"https://example.com/x"] && [title() isEqualToString:before], @"any other opens in the browser");
    UIEditMenuConfiguration *last = g_menu;
    CGPoint p = middle(place(web));
    press(UIGestureRecognizerStateBegan, p);
    press(UIGestureRecognizerStateEnded, p);
    check(waits(^{ return (BOOL)(g_menu != last); }) && [menuTitles() containsString:@"Copy Link"], [@"the menu of a link: " stringByAppendingString:menuTitles()]);
}

static void testButtons(void) {
    UIAccessibilityElement *copy = element(UIAccessibilityTraitButton, @"Copy code");
    CGRect r = place(copy);
    check(copy && r.size.width >= 44.0 && r.size.height >= 44.0, [@"the Copy button is there and as large as a finger: " stringByAppendingString:NSStringFromCGRect(r)]);
    on(^{ g_board.items = @[]; [copy accessibilityActivate]; });
    check(waits(^{ return [g_board.string isEqualToString:@"let total = 1\nprint(total)"]; }), @"it copies the code");
    check(waits(^BOOL { UIView *v; return [in(mainWindow(), UIAccessibilityTraitButton, @"Copy code", &v).accessibilityValue isEqualToString:@"Copied"]; }), @"and says so");
    check(waits(^BOOL { UIView *v; return ![in(mainWindow(), UIAccessibilityTraitButton, @"Copy code", &v).accessibilityValue isEqualToString:@"Copied"]; }), @"for a moment");
    UIAccessibilityElement *head = element(UIAccessibilityTraitButton, @"src/f.txt, 2 added, 1 removed");
    check(head && place(head).size.height >= 44.0, @"the diff's header has its counts and is as high as a finger");
    double open = CGRectGetMinY(place(element(UIAccessibilityTraitStaticText, @"Step")));
    on(^{ [head accessibilityActivate]; });
    check(says(@"open=false"), @"it closes the diff");
    double closed = CGRectGetMinY(place(element(UIAccessibilityTraitStaticText, @"Step")));
    check(closed < open - 40.0, [NSString stringWithFormat:@"what is under it moves up from %.0f to %.0f", open, closed]);
    head = element(UIAccessibilityTraitButton, @"src/f.txt");
    on(^{ [head accessibilityActivate]; });
    check(says(@"open=true"), @"and opens it");
}

static double scrolled(void) {
    __block double y = 0.0;
    on(^{
        NSMutableArray<UIView *> *todo = [NSMutableArray arrayWithObject:mainWindow()];
        for (NSUInteger i = 0; i < todo.count; i++) {
            if (getenv("BK_SHOT") && [todo[i] isKindOfClass:UIScrollView.class]) fprintf(g_out, "     %s at %.0f of %.0f, high %.0f\n", class_getName(object_getClass(todo[i])), ((UIScrollView *)todo[i]).contentOffset.y, ((UIScrollView *)todo[i]).contentSize.height, todo[i].bounds.size.height);
            if ([todo[i] isKindOfClass:UIScrollView.class]) y = MAX(y, ((UIScrollView *)todo[i]).contentOffset.y);
            [todo addObjectsFromArray:todo[i].subviews];
        }
    });
    return y;
}
static void testFind(void) {
    Marks none = marks();
    command("find:total");
    check(says(@"find=1 of 2"), [@"the matches are counted: " stringByAppendingString:title()]);
    Marks two = marks();
    check(two.marked > none.marked + 200 && two.strong > none.strong + 80, [NSString stringWithFormat:@"both are marked on screen, one stronger: %d and %d pixels, before %d and %d", two.marked, two.strong, none.marked, none.strong]);
    command("next");
    check(says(@"find=2 of 2"), @"the next one");
    command("next");
    check(says(@"find=1 of 2"), @"and round to the first");
    command("prev");
    check(says(@"find=2 of 2"), @"back round to the last");
    double at = scrolled();
    command("find:NEEDLE");
    check(says(@"find=1 of 2"), @"in any case");
    rest(1.0);
    check(scrolled() > at + 400.0, [NSString stringWithFormat:@"the page goes to a match out of sight: from %.0f to %.0f", at, scrolled()]);
    Marks end = marks();
    check(end.strong > none.strong + 80, [NSString stringWithFormat:@"where it is marked: %d", end.strong]);
    command("clear");
    Marks after = marks();
    check(after.marked < 50, [NSString stringWithFormat:@"no mark is left: %d", after.marked]);
}

static void testStreaming(void) {
    command("stream");
    check(element(UIAccessibilityTraitStaticText, @"Now bo") && !element(UIAccessibilityTraitStaticText, @"**"), @"text that streams in shows no marks");
    command("stream");
    check(element(UIAccessibilityTraitStaticText, @"Now bold and co") && !element(UIAccessibilityTraitStaticText, @"`"), @"nor does the next piece");
    command("stream");
    check(element(UIAccessibilityTraitStaticText, @"Now bold and code is done.") != nil, @"and ends as the plain text");
}

/// Neither a frame nor work for the GPU once nothing changes.
static void testRest(NSString *when) {
    int frames = 0, commands = 0;
    for (int i = 0; i < 60; i++) {
        frames = g_frames; commands = g_commands;
        rest(0.5);
        if (frames == g_frames && commands == g_commands) break;
    }
    rest(3.0);
    check(g_commands > 0 && frames == g_frames && commands == g_commands, [NSString stringWithFormat:@"%@: %d frames and %d command buffers in 3 seconds", when, g_frames - frames, g_commands - commands]);
}

static void run(void) {
    check(says(@"n=0 "), @"the app is up");
    on(^{ mainWindow().overrideUserInterfaceStyle = UIUserInterfaceStyleLight; }); // the colours below are those of the light look
    rest(0.5);
    testSelection();
    testRest(@"at rest with a selection");
    testLinks();
    testButtons();
    testRest(@"at rest after the checkmark");
    testStreaming();
    testFind();
    testRest(@"at rest at the end");
    on(^{ [UIPasteboard removePasteboardWithName:g_board.name]; });
    fprintf(g_out, "%s\n", g_bad == 0 ? "RICHTEXT_PASS" : "RICHTEXT_FAIL");
    fflush(g_out);
    _exit(g_bad ? 1 : 0);
}

__attribute__((constructor)) static void start(void) {
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    NSUInteger at = [args indexOfObject:@"--test-out"];
    g_out = at != NSNotFound && at + 1u < args.count ? fopen(args[at + 1u].fileSystemRepresentation, "w") : stdout;
    if (!g_out) _exit(2);
    takeOver();
    [NSThread detachNewThreadWithBlock:^{ usleep(1500000); run(); }];
}
