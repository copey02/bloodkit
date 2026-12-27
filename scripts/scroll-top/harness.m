// Sends the pages of a real BloodKit app back to their top, and looks where they stop. Built and started by
// test-ios-tiled-jumps.sh --top, once with tiles and once without.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"
#include "../tiled-jumps/at_rest.h"
#include "../pull-refresh/finger.h"

@interface BKIOSCanvasView (Harness)
- (instancetype)initWithFrame:(CGRect)frame handle:(uint64_t)handle;
- (void)syncNativeScrollRegions:(const BkNativeScrollRegion *)regions count:(size_t)n occluders:(const BkTextOccluder *)occluders occluderCount:(size_t)m;
@end

static NSString *g_out;
static int g_bad, g_checks;

static void say(NSString *line) {
    static FILE *f;
    if (!f) f = fopen([g_out stringByAppendingPathComponent:@"log.txt"].UTF8String, "w");
    fprintf(f, "%s\n", line.UTF8String);
    fflush(f);
}
static void on_main(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }
static void verdict(BOOL ok, NSString *text) {
    g_checks++;
    if (!ok) g_bad++;
    say([NSString stringWithFormat:@"%@ %@", ok ? @"ok  " : @"BAD ", text]);
}

// MARK: The app

static UIWindow *window(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) if ([w.rootViewController isKindOfClass:NSClassFromString(@"BKIOSViewController")]) return w;
    }
    return nil;
}
static void settle(void) {
    NSString *moves = until_at_rest(window);
    if (moves) say([NSString stringWithFormat:@"note: after half a minute %@ still moves", moves]);
}
static void collect(UIView *v, Class c, NSMutableArray *out) {
    if (v.hidden) return;
    if ([v isKindOfClass:c]) [out addObject:v];
    for (UIView *s in v.subviews) collect(s, c, out);
}
/// The page on top: its scroll view, or nil
static UIScrollView *page(void) {
    NSMutableArray *all = [NSMutableArray array];
    collect(window(), NSClassFromString(@"BKIOSHostedScrollView"), all);
    UIScrollView *best = nil;
    for (UIScrollView *sv in all) {
        CGPoint mid = [sv convertPoint:CGPointMake(CGRectGetMidX(sv.bounds), CGRectGetMidY(sv.bounds)) toView:nil];
        if (sv.window && CGRectContainsPoint(window().bounds, mid)) best = sv;
    }
    return best;
}
static id controller(Class c) {
    NSMutableArray *todo = [NSMutableArray arrayWithObject:window().rootViewController];
    while (todo.count > 0) {
        UIViewController *v = todo.firstObject;
        [todo removeObjectAtIndex:0];
        if ([v isKindOfClass:c] && v.viewIfLoaded.window) return v;
        [todo addObjectsFromArray:v.childViewControllers];
    }
    return nil;
}
static void key_now(char ch) {
    static const char names[] = "asdfhgzxcv\0bqweryt";
    const char *at = memchr(names, ch, sizeof names);
    BkEvent ev = { .kind = BK_EV_KEY_DOWN, .a = ch == 'l' ? 37u : (uint32_t)(at - names) };
    BKIOSCanvasView *root = rest_root_canvas(window());
    bk_slot_push_event(bk_slot_get(root.bkHandle), ev);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(root, NSSelectorFromString(@"requestDisplayLinkWake:"), YES);
}
static void press(char ch) { on_main(^{ key_now(ch); }); settle(); }
static void tab_now(NSUInteger i) {
    on_main(^{
        UITabBarController *t = controller(UITabBarController.class);
        t.selectedIndex = i;
        [t.delegate tabBarController:t didSelectViewController:t.selectedViewController];
    });
}
static void tab(NSUInteger i) { tab_now(i); settle(); }
// MARK: The checks

/// UIKit may stop a point early where a point is not a whole number of pixels, as in an iPad window on a Mac.
#define NEAR(a, b) (fabs((a) - (b)) < 1.6)
typedef struct { double offset, top; BOOL sleeps; } Stand;
static Stand stand(void) {
    __block Stand s;
    on_main(^{
        UIScrollView *sv = page();
        s.offset = sv.contentOffset.y;
        s.top = sv.adjustedContentInset.top;
        s.sleeps = [[rest_root_canvas(window()) valueForKey:@"isDisplayLinkPaused"] boolValue];
    });
    return s;
}
static NSString *words(Stand s) {
    return [NSString stringWithFormat:@"offset=%.1f room=%.1f%@", s.offset, s.top, s.sleeps ? @"" : @" still_drawing"];
}
/// Goes to a place in the page as a long flick does.
static void go(double y) {
    on_main(^{ [page() setContentOffset:CGPointMake(0, y) animated:YES]; });
    settle();
}
/// What UIKit tells its delegate when the current tab is tapped
static void tap_current_tab(void) {
    on_main(^{
        UITabBarController *t = controller(UITabBarController.class);
        if (@available(iOS 18.0, *)) if (t.selectedTab) {
            [t.delegate tabBarController:t shouldSelectTab:t.selectedTab];
            [t.delegate tabBarController:t didSelectTab:t.selectedTab previousTab:t.selectedTab];
            return;
        }
        [t.delegate tabBarController:t shouldSelectViewController:t.selectedViewController];
        [t.delegate tabBarController:t didSelectViewController:t.selectedViewController];
    });
    settle();
}
/// Counts how often the page turns round on its way: a scroll that aims too short or too far goes there in two parts.
@interface Watcher : NSObject
@end
static double g_was, g_least;
static int g_stops;
@implementation Watcher
- (void)look:(CADisplayLink *)link {
    (void)link;
    double y = page().contentOffset.y;
    if (y > g_was + 0.5) g_stops++; // it goes down again
    g_was = y;
    g_least = fmin(g_least, y);
}
@end
static void check_way(NSString *name, double top, dispatch_block_t move) {
    __block CADisplayLink *link;
    on_main(^{
        g_was = g_least = page().contentOffset.y;
        g_stops = 0;
        link = [CADisplayLink displayLinkWithTarget:[Watcher new] selector:@selector(look:)];
        [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    });
    move();
    on_main(^{ [link invalidate]; });
    Stand s = stand();
    verdict(NEAR(s.offset, -s.top) && NEAR(s.top, top) && g_stops == 0 && g_least > -top - 1.6 && s.sleeps,
            [NSString stringWithFormat:@"%@: %@ of %.1f, highest %.1f, turned round %d times", name, words(s), top, g_least, g_stops]);
}
static void check_page(NSString *name) {
    go(700); // the bars take their final height with the first long scroll
    go(-900); // and the title opens
    go(-stand().top);
    double top = stand().top;
    for (NSNumber *y in @[@2000, @90, @20]) {
        NSString *from = [NSString stringWithFormat:@"%@, from %@", name, y];
        go(y.doubleValue);
        check_way([from stringByAppendingString:@", asked by the app"], top, ^{ press('t'); });
        go(y.doubleValue);
        check_way([from stringByAppendingString:@", second tap on the tab"], top, ^{ tap_current_tab(); });
    }
    check_way([name stringByAppendingString:@", at its top already"], top, ^{ tap_current_tab(); });
}

static void run(void) {
    on_main(^{ rest_start(); });
    settle();
#if TARGET_OS_MACCATALYST
    on_main(^{
        UIWindow *w = window();
        UIWindowScene *sc = w.windowScene;
        CGRect f = sc.effectiveGeometry.systemFrame;
        double shrunk = f.size.width / w.bounds.size.width; // an iPad window on a Mac is drawn at 77 %
        f.size = CGSizeMake(402.0 * shrunk, 874.0 * shrunk);
        sc.sizeRestrictions.minimumSize = CGSizeMake(100, 100);
        [sc requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesMac alloc] initWithSystemFrame:f]
                                    errorHandler:^(NSError *e) { say([NSString stringWithFormat:@"note: %@", e.localizedDescription]); }];
        id<UIMutableTraits> t = sc.traitOverrides;
        t.userInterfaceIdiom = UIUserInterfaceIdiomPhone;
        t.horizontalSizeClass = UIUserInterfaceSizeClassCompact;
        t.verticalSizeClass = UIUserInterfaceSizeClassRegular;
    });
    rest(1.0);
    settle();
    on_main(^{ // once the window has its size: its own insets change with it
        UIEdgeInsets has = window().safeAreaInsets;
        window().rootViewController.additionalSafeAreaInsets = UIEdgeInsetsMake(62.0 - has.top, -has.left, 34.0 - has.bottom, -has.right);
    });
    settle();
#endif
    check_page(@"list with search");
    tab(1); check_page(@"list");
    tab(2); check_page(@"form");

    // A tap that changes the tab leaves the page where it was.
    go(700);
    double was = stand().offset;
    tab(1); go(500); tab(2);
    Stand s = stand();
    verdict(NEAR(s.offset, was), [NSString stringWithFormat:@"back on a tab: %@, left at %.1f", words(s), was]);
    tab(0); go(700);
    was = stand().offset;
    press('l'); go(400);
    double above = stand().offset;
    press('t');
    s = stand();
    verdict(NEAR(s.offset, -s.top) && above > 100, [NSString stringWithFormat:@"pushed page, asked by the app: %@", words(s)]);
    press('b');
    s = stand();
    verdict(NEAR(s.offset, was), [NSString stringWithFormat:@"the page below: %@, left at %.1f", words(s), was]);

    // The bar has another height than when the page was last at its top.
    on_main(^{ window().rootViewController.additionalSafeAreaInsets = UIEdgeInsetsMake(window().rootViewController.additionalSafeAreaInsets.top - 30, 0, 0, 0); });
    settle();
    press('t');
    s = stand();
    verdict(NEAR(s.offset, -s.top), [NSString stringWithFormat:@"with less room at the top: %@", words(s)]);
    say([NSString stringWithFormat:@"TILE_JUMPS_%@: %d of %d checks bad", g_bad ? @"FAIL" : @"PASS", g_bad, g_checks]);
    exit(g_bad ? 1 : 0);
}

__attribute__((constructor)) static void start(void) {
    NSArray<NSString *> *a = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [a indexOfObject:@"--tile-jumps-out"];
    if (i == NSNotFound || i + 1 >= a.count) return;
    g_out = a[i + 1];
    bk_tiled_scroll_set_enabled(![a containsObject:@"--tile-jumps-untiled"]);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ run(); });
}
