// Linked into the app of scripts/test-player.sh --ios. The iPhone half of mac_harness.m: buttons side by side, and pictures
// whose file comes later, looked at in a snapshot of the window.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

static int g_bad = 0;
static FILE *g_out;
static NSString *g_dir;

static void check(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    fprintf(g_out, "%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(g_out);
}
static void command(const char *c) { bk_post_user_message(0, 900u, 0u, (const uint8_t *)c, strlen(c)); }
static void onMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }

static UIWindow *window(void) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w.rootViewController) return w;
    }
    return nil;
}
/// The title drawn last: each tab keeps the one it had when it was last shown.
static NSString *findTitle(UIViewController *vc) {
    NSString *best = [vc.navigationItem.title hasPrefix:@"draws="] ? vc.navigationItem.title : nil;
    for (UIViewController *c in vc.childViewControllers) {
        NSString *t = findTitle(c);
        if (t && [t substringFromIndex:6].intValue >= [best ?: @"draws=-1" substringFromIndex:6].intValue) best = t;
    }
    return best;
}
static NSString *said(void) {
    __block NSString *t = nil;
    onMain(^{ t = findTitle(window().rootViewController); });
    NSRange r = [t rangeOfString:@"said="];
    return r.location == NSNotFound ? @"" : [t substringFromIndex:NSMaxRange(r)];
}
static void findButtons(UIView *v, NSString *name, NSMutableArray<UIButton *> *into) {
    if (v.hidden) return;
    if ([v isKindOfClass:UIButton.class] && [v.accessibilityLabel isEqualToString:name]) [into addObject:(UIButton *)v];
    for (UIView *k in v.subviews) findButtons(k, name, into);
}
/// The button called `name` that is `at` from the left.
static UIButton *button(NSString *name, NSUInteger at) {
    NSMutableArray<UIButton *> *a = [NSMutableArray array];
    findButtons(window(), name, a);
    [a sortUsingComparator:^(UIButton *x, UIButton *y) { return [@([x convertRect:x.bounds toView:nil].origin.x) compare:@([y convertRect:y.bounds toView:nil].origin.x)]; }];
    return at < a.count ? a[at] : nil;
}

/// The navigation controller of the cover, once it stands still.
static UINavigationController *cover(void) {
    UIViewController *p = window().rootViewController.presentedViewController;
    return [p isKindOfClass:UINavigationController.class] && !p.isBeingPresented && !p.isBeingDismissed ? (UINavigationController *)p : nil;
}
static BOOL waitCover(BOOL up) {
    __block BOOL ok = NO;
    for (int i = 0; i < 100 && !ok; i++) {
        rest(0.05);
        onMain(^{ ok = up ? cover() != nil : window().rootViewController.presentedViewController == nil; });
    }
    return ok;
}
static void pressClose(void) {
    onMain(^{
        UIAction *a = cover().topViewController.navigationItem.leftBarButtonItem.primaryAction;
        [a performWithSender:nil target:nil];
    });
}

static UILabel *label(UIView *in, NSString *text) {
    if ([in isKindOfClass:UILabel.class] && !in.hidden && [((UILabel *)in).text isEqualToString:text]) return (UILabel *)in;
    for (UIView *v in in.subviews) { UILabel *l = label(v, text); if (l) return l; }
    return nil;
}

@interface NSObject (Canvas)
- (UIContextMenuConfiguration *)contextMenuConfigurationForCanvasPoint:(CGPoint)location;
- (UITargetedPreview *)makeLiftedTargetedPreview:(BOOL)forDismiss;
- (void)cleanupLiftedContextMenuPreview;
@end
/// What a hold on the first tile of a page lifts: the plate, and the tile on it.
static BOOL lifted(UIView *in, CGRect *plate, CGRect *tile) {
    if (in.hidden) return NO;
    if ([in respondsToSelector:@selector(makeLiftedTargetedPreview:)]) {
        for (CGFloat y = 60.0; y < 500.0; y += 20.0) {
            if (![in contextMenuConfigurationForCanvasPoint:CGPointMake(CGRectGetWidth(in.bounds) * 0.5, y)] &&
                ![in contextMenuConfigurationForCanvasPoint:CGPointMake(60.0, y)]) continue;
            UIView *v = [in makeLiftedTargetedPreview:NO].view;
            *plate = v.frame;
            *tile = v.subviews.firstObject.frame;
            [in cleanupLiftedContextMenuPreview];
            return YES;
        }
    }
    for (UIView *v in in.subviews) if (lifted(v, plate, tile)) return YES;
    return NO;
}

typedef struct { uint8_t r, g, b; } Rgb;

/// How many points of the window have about this colour.
static double area(Rgb c) {
    __block UIImage *img = nil;
    onMain(^{
        UIWindow *w = window();
        UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
        f.scale = 1.0;
        img = [[[UIGraphicsImageRenderer alloc] initWithSize:w.bounds.size format:f] imageWithActions:^(UIGraphicsImageRendererContext *x) {
            (void)x;
            [w drawViewHierarchyInRect:w.bounds afterScreenUpdates:NO];
        }];
    });
    size_t w = CGImageGetWidth(img.CGImage), h = CGImageGetHeight(img.CGImage);
    NSMutableData *px = [NSMutableData dataWithLength:w * h * 4u];
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(px.mutableBytes, w, h, 8, w * 4u, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), img.CGImage);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    double n = 0;
    const uint8_t *p = px.bytes;
    for (size_t i = 0; i < w * h; i++, p += 4) if (abs(p[0] - c.r) + abs(p[1] - c.g) + abs(p[2] - c.b) < 40) n += 1.0;
    return n;
}
static void put(NSString *name, Rgb c) {
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
    f.scale = 1.0;
    f.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    NSData *d = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(200, 200) format:f] PNGDataWithActions:^(UIGraphicsImageRendererContext *x) {
        [[UIColor colorWithRed:c.r / 255.0 green:c.g / 255.0 blue:c.b / 255.0 alpha:1.0] setFill];
        [x fillRect:CGRectMake(0, 0, 200, 200)];
    }];
    [d writeToFile:[g_dir stringByAppendingPathComponent:name] atomically:YES];
}
static double appears(NSString *what, Rgb c, double least) {
    double t0 = CACurrentMediaTime(), n = 0;
    while (CACurrentMediaTime() - t0 < 4.0 && n < least) { n = area(c); rest(0.03); }
    check(n >= least, [NSString stringWithFormat:@"%@: %.0f points after %.0f ms", what, n, (CACurrentMediaTime() - t0) * 1000.0]);
    return n;
}

// The master list can be on a hosted page's canvas.
static BKTiledScrollPool *listPool(UIView *v) {
    if (v.hidden) return nil;
    if ([v isKindOfClass:BKIOSCanvasView.class]) {
        for (id scroll in [(NSDictionary *)[v valueForKey:@"_hostedScrolls"] allValues]) {
            BKTiledScrollPool *pool = [scroll valueForKey:@"tilePool"];
            if (pool.activeTileCount) return pool;
        }
    }
    for (UIView *sub in v.subviews) {
        BKTiledScrollPool *pool = listPool(sub);
        if (pool) return pool;
    }
    return nil;
}

static BOOL warningQueued(BkWindowSlot *slot) {
    for (uint32_t i = slot->ev_tail; i != slot->ev_head; i = (i + 1) % slot->ev_cap) {
        if (slot->ev_ring[i].kind == BK_EV_MEMORY_WARNING) return YES;
    }
    return NO;
}

// A clean tile can survive the warning while the file it is waiting for is missing.
static void warningTest(void) {
    command("still");
    __block uint64_t handle = 0;
    onMain(^{ handle = [[window().rootViewController valueForKey:@"bkHandle"] unsignedLongLongValue]; });
    // Wait for two actual tile passes with unchanged content after the failed decodes.
    __block uint64_t generation = 0, pass = 0, polled = 0;
    __block int clean = 0;
    for (int i = 0; i < 100 && clean < 2; i++) {
        rest(0.05);
        onMain(^{
            BKTiledScrollPool *pool = listPool(window());
            uint64_t seq = [[pool valueForKey:@"_passSeq"] unsignedLongLongValue];
            if (!pass || generation != pool.lastContentGen || seq < pass) clean = 0;
            else if (seq > pass) clean++;
            generation = pool.lastContentGen;
            pass = seq;
            if (clean < 2) bk_request_frame(handle, 1u);
        });
    }
    check(handle && clean == 2, @"the list has active tiles through two clean passes");
    if (!handle || clean < 2) return;
    onMain(^{
        BkWindowSlot *slot = bk_slot_get(handle);
        polled = slot->ev_polled;
        [window().rootViewController didReceiveMemoryWarning];
        check(warningQueued(slot), @"UIKit queued a memory warning");
    });
    __block BOOL received = NO;
    for (int i = 0; i < 100 && !received; i++) {
        rest(0.03);
        onMain(^{
            BkWindowSlot *slot = bk_slot_get(handle);
            received = slot->ev_polled > polled && !warningQueued(slot);
        });
    }
    check(received, @"the app took the warning before the file arrived");
    Rgb first = {90, 90, 200}, next = {210, 80, 140};
    check(area(first) < 100 && area(next) < 100, @"the row starts without its picture");
    put(@"row1.png", first);
    appears(@"the missing row picture arrives after the warning", first, 400);
    put(@"row1.png", next);
    appears(@"its replacement arrives on the same tile", next, 400);
}

static void run(void) {
    __block BOOL up = NO;
    for (int i = 0; i < 400 && !up; i++) { rest(0.05); onMain(^{ up = window() && findTitle(window().rootViewController); }); }
    // Wide enough for a page and its detail, whatever size the last run left
    onMain(^{ window().windowScene.sizeRestrictions.minimumSize = window().windowScene.sizeRestrictions.maximumSize = CGSizeMake(1300, 950); });
    rest(1.0);
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--test-warning"]) { warningTest(); return; }

    float wide = 0, narrow = 0, h = 0;
    float *w = &wide, *n = &narrow, *hp = &h; // the host's own measure
    onMain(^{ bk_row_button_size((const uint8_t *)"Queue", 5, (const uint8_t *)"text.badge.plus", 15, 0u, w, hp); bk_row_button_size((const uint8_t *)"Queue", 5, (const uint8_t *)"text.badge.plus", 15, 2u, n, hp); });
    check(narrow > 80.0f && narrow < wide - 10.0f && h >= 30.0f, [NSString stringWithFormat:@"a button with little room is %.0f points wide instead of %.0f", narrow, wide]);

    command("player");
    rest(1.0);
    __block CGRect back, play, forward;
    __block NSString *tip = nil;
    __block BOOL on = YES;
    onMain(^{
        UIButton *b = button(@"Back 15 Seconds", 0), *p = button(@"Play", 1), *f = button(@"Forward 30 Seconds", 0);
        back = [b convertRect:b.bounds toView:nil]; play = [p convertRect:p.bounds toView:nil]; forward = [f convertRect:f.bounds toView:nil];
        tip = b.toolTip;
        on = !button(@"Remove", 0) || button(@"Remove", 0).enabled;
    });
    check(CGRectGetMinY(back) == CGRectGetMinY(play) && CGRectGetMinY(play) == CGRectGetMinY(forward) && CGRectGetHeight(play) >= 30.0,
          [NSString stringWithFormat:@"the buttons stand on one line, %.1f points high", CGRectGetHeight(play)]);
    check(fabs(CGRectGetMinX(play) - CGRectGetMaxX(back) - 8.0) < 0.7 && fabs(CGRectGetMinX(forward) - CGRectGetMaxX(play) - 8.0) < 0.7,
          [NSString stringWithFormat:@"8 points apart, %.0f, %.0f and %.0f wide", CGRectGetWidth(back), CGRectGetWidth(play), CGRectGetWidth(forward)]);
    check([tip isEqualToString:@"Back 15 Seconds"] && !on, @"a symbol alone has a tooltip for a pointer, and a disabled one is disabled");
    for (NSString *name in @[@"Back 15 Seconds", @"Forward 30 Seconds", @"Queue", @"Share"]) {
        onMain(^{ [button(name, 0) sendActionsForControlEvents:UIControlEventTouchUpInside]; });
        rest(0.3);
        NSString *want = @{ @"Back 15 Seconds": @"p back", @"Forward 30 Seconds": @"p forward", @"Queue": @"p queue", @"Share": @"p share" }[name];
        check([said() isEqualToString:want], [NSString stringWithFormat:@"%@ says \"%@\"", name, said()]);
    }

    command("grid");
    rest(1.0);
    __block CGRect plate = CGRectZero, tile = CGRectZero;
    onMain(^{ lifted(window(), &plate, &tile); });
    check(CGRectGetMinX(tile) == 8.0 && CGRectGetMinY(tile) == 8.0 && CGRectGetWidth(plate) == CGRectGetWidth(tile) + 16.0 && CGRectGetWidth(tile) > 100.0,
          [NSString stringWithFormat:@"a tile's hold menu lifts it with a margin: %.0f points wide on a plate of %.0f", CGRectGetWidth(tile), CGRectGetWidth(plate)]);
    command("player");
    rest(0.8);

    command("cover");
    up = waitCover(YES);
    rest(0.5);
    __block NSString *bar = nil;
    onMain(^{
        UINavigationController *n = cover();
        UINavigationItem *it = n.topViewController.navigationItem;
        CGRect b = [n.navigationBar convertRect:n.navigationBar.bounds toView:nil];
        UIButton *first = button(@"Back 15 Seconds", 0);
        for (UIView *v = first; v; v = v.superview) if (v == n.view) bar = [NSString stringWithFormat:@"%@, %@, %d on the right, content %.0f below", n.navigationBarHidden ? @"hidden" : it.title,
                                                                             it.leftBarButtonItem.accessibilityLabel, (int)it.rightBarButtonItems.count,
                                                                             CGRectGetMinY([first convertRect:first.bounds toView:nil]) - CGRectGetMaxY(b)];
    });
    check(up && [bar hasPrefix:@"Now Playing, Close, 0 on the right"] && [bar componentsSeparatedByString:@"content "][1].doubleValue > 10.0,
          [NSString stringWithFormat:@"a cover has Apple's navigation bar with a Close button: %@", bar]);
    pressClose();
    check(waitCover(NO) && [said() isEqualToString:@"p share+"], [NSString stringWithFormat:@"its Close button tells the app once: \"%@\"", said()]);

    // A pull ends with UIKit having dismissed the cover, as this does
    command("cover");
    waitCover(YES);
    __block NSString *zoom = nil;
    onMain(^{
        UINavigationController *n = cover();
        BOOL held = [[n.topViewController valueForKeyPath:@"bkZoomHandle.dismissDisabled"] boolValue];
        zoom = !n ? @"no cover" : ![n valueForKey:@"preferredTransition"] ? @"it slides" : held ? @"it zooms, a pull is refused" : @"it zooms and can be pulled";
    });
    check([zoom isEqualToString:@"it zooms and can be pulled"], [NSString stringWithFormat:@"a cover from the player bar: %@", zoom]);
    onMain(^{ [cover() dismissViewControllerAnimated:YES completion:nil]; });
    waitCover(NO);
    rest(0.3);
    check([said() isEqualToString:@"p share++"], [NSString stringWithFormat:@"a pull that closed it tells the app once: \"%@\"", said()]);
    rest(0.5);
    onMain(^{ zoom = window().rootViewController.presentedViewController ? @"up again" : @"gone"; });
    check([zoom isEqualToString:@"gone"] && [said() isEqualToString:@"p share++"], [NSString stringWithFormat:@"and it stays %@", zoom]);
    command("refuse");
    rest(0.3);
    command("cover");
    waitCover(YES);
    onMain(^{ [cover() dismissViewControllerAnimated:YES completion:nil]; });
    rest(1.0);
    BOOL again = waitCover(YES);
    check(again && [said() isEqualToString:@"p share+++"], [NSString stringWithFormat:@"an app that keeps it gets it back, %d, and is told once: \"%@\"", again, said()]);
    command("refuse");
    rest(0.3);
    pressClose();
    check(waitCover(NO), @"until it lets it go");
    // The app closes it while an alert is up: the alert alone went, and a cover that answers nothing stayed
    NSString *before = said();
    command("cover");
    waitCover(YES);
    onMain(^{ [cover() presentViewController:[UIAlertController alertControllerWithTitle:@"Over it" message:nil preferredStyle:UIAlertControllerStyleAlert] animated:NO completion:nil]; });
    rest(0.5);
    command("close");
    check(waitCover(NO) && [said() isEqualToString:before], @"a cover that the app closes under an alert goes with it");
    onMain(^{ [window().rootViewController dismissViewControllerAnimated:NO completion:nil]; });
    rest(0.3);
    command("cover");
    waitCover(YES);
    pressClose();
    rest(0.15);
    command("cover");
    rest(1.0);
    check(waitCover(YES), @"a cover that is opened while the last one is still closing comes up");
    pressClose();
    waitCover(NO);

    command("hero");
    rest(0.8);
    [NSFileManager.defaultManager createDirectoryAtPath:g_dir withIntermediateDirectories:YES attributes:nil error:nil];
    put(@"art.png", (Rgb){60, 100, 100});
    rest(1.0);
    double a = appears(@"fitted heroes, their file came later", (Rgb){60, 100, 100}, 225000);
    double want = 260.0 * 260.0 + 400.0 * 400.0;
    check(fabs(a - want) < want * 0.01, [NSString stringWithFormat:@"260 points on the page and 400 in its detail: %.0f of %.0f", a, want]);
    put(@"art.png", (Rgb){200, 120, 120});
    appears(@"its file was replaced", (Rgb){200, 120, 120}, a * 0.99);
    command("cover");
    waitCover(YES);
    a = appears(@"the picture above a cover's form", (Rgb){200, 120, 120}, 57000);
    check(fabs(a - 240.0 * 240.0) < 600.0, [NSString stringWithFormat:@"240 points and nothing else: %.0f of 57600", a]);
    onMain(^{ window().overrideUserInterfaceStyle = UIUserInterfaceStyleDark; });
    rest(0.8);
    onMain(^{ zoom = cover().overrideUserInterfaceStyle == UIUserInterfaceStyleDark ? @"dark" : @"light"; });
    check([zoom isEqualToString:@"dark"], [NSString stringWithFormat:@"a cover follows the system when it turns dark: %@", zoom]);
    onMain(^{ window().overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified; });
    rest(0.5);
    pressClose();
    waitCover(NO);
    command("list");
    rest(0.8);
    put(@"row1.png", (Rgb){90, 90, 200});
    appears(@"a row, its file came later", (Rgb){90, 90, 200}, 400);
    __block UILabel *name = nil;
    __block CGFloat was = 0, is = 0;
    __block BOOL symbol = NO, fits = NO;
    onMain(^{
        name = label(window(), @"Now");
        for (UIView *v in name.superview.subviews) if ([v isKindOfClass:UIImageView.class] && !v.hidden && ((UIImageView *)v).image.isSymbolImage) symbol = CGRectGetWidth(v.frame) > 20.0;
        was = CGRectGetMinX(name.frame);
        fits = name.adjustsFontForContentSizeCategory && CGRectGetHeight(name.frame) >= floor(name.font.lineHeight);
    });
    check(symbol && was > 40.0, [NSString stringWithFormat:@"a player bar without its file has the symbol, its title begins at %.0f", was]);
    check(fits, @"its text follows the text size and has the height it needs");
    put(@"bar.png", (Rgb){200, 180, 80});
    appears(@"the player bar, its file came later", (Rgb){200, 180, 80}, 100);
    onMain(^{ is = CGRectGetMinX(name.frame); });
    check(is == was, [NSString stringWithFormat:@"and its title stays: %.0f", is]);
}

__attribute__((constructor)) static void start(void) {
    NSArray<NSString *> *a = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [a indexOfObject:@"--test-out"], k = [a indexOfObject:@"--pics"];
    if (i == NSNotFound || i + 1 >= a.count || k == NSNotFound || k + 1 >= a.count) return;
    g_out = fopen(a[i + 1].fileSystemRepresentation, "w");
    g_dir = a[k + 1];
    [NSThread detachNewThreadWithBlock:^{
        run();
        fprintf(g_out, "%s\n", g_bad == 0 ? "PLAYER_PASS" : "PLAYER_FAIL");
        fflush(g_out);
        onMain(^{ exit(0); });
    }];
}
