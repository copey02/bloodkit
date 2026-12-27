// Pulls the pages of a real BloodKit app down with a finger and looks at UIKit's own refresh control, at the rows, and at
// what the app was told. Built and started by test-ios-tiled-jumps.sh --refresh, once with tiles and once without.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"
#include "../tiled-jumps/at_rest.h"
#include "finger.h"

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
/// What VoiceOver finds: the element whose words begin with `start`
static UIAccessibilityElement *spoken(NSString *start) {
    NSMutableArray *all = [NSMutableArray array];
    collect(window(), BKIOSCanvasView.class, all);
    for (BKIOSCanvasView *c in all.reverseObjectEnumerator) {
        for (UIAccessibilityElement *e in c.accessibilityElements) if ([e.accessibilityLabel hasPrefix:start]) return e;
    }
    return nil;
}

// MARK: The checks

/// UIKit may stop a point early where a point is not a whole number of pixels, as in an iPad window on a Mac.
#define NEAR(a, b) (fabs((a) - (b)) < 1.6)
/// The top of a page whose search field may have gone from the bar or come back meanwhile, as UIKit does it: 54 pt
#define SAME_TOP(a, b) (NEAR(a, b) || NEAR(fabs((a) - (b)), 54))
typedef struct { double offset, top, bottom, inset, row; int pulls; BOOL turns, has, sleeps, search; } Stand;
static Stand stand(void) {
    __block Stand s = { .pulls = -1, .row = NAN };
    on_main(^{
        UIScrollView *sv = page();
        UIAccessibilityElement *e = spoken(@"Pulls ");
        s.offset = sv.contentOffset.y;
        s.top = sv.adjustedContentInset.top;
        s.bottom = sv.adjustedContentInset.bottom;
        s.has = sv.refreshControl != nil;
        s.turns = sv.refreshControl.isRefreshing;
        s.pulls = e ? [e.accessibilityLabel substringFromIndex:6].intValue : -1;
        if (e) s.row = e.accessibilityFrameInContainerSpace.origin.y + s.offset; // where it stands in the page
        s.sleeps = [[rest_root_canvas(window()) valueForKey:@"isDisplayLinkPaused"] boolValue];
    });
    return s;
}
static NSString *words(Stand s) {
    return [NSString stringWithFormat:@"offset=%.1f room=%.1f first_row=%.0f told=%d spinner=%@%@", s.offset, s.top, s.row, s.pulls,
            s.has ? (s.turns ? @"turns" : @"rests") : @"none", s.sleeps ? @"" : @" still_drawing"];
}
static void take_picture(NSString *name) {
    on_main(^{
        UIWindow *w = window();
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:w.bounds.size];
        NSData *png = [r PNGDataWithActions:^(UIGraphicsImageRendererContext *c) { (void)c; rest_draw_view(w); }];
        [png writeToFile:[g_out stringByAppendingPathComponent:[name stringByAppendingString:@".png"]] atomically:YES];
    });
}
/// UIKit lets the page follow by about half, and an iPhone asks for more than 174 points of that: 300 are too few.
#define FAR 380
static void pull(double dy, dispatch_block_t held) {
    drag(window(), CGPointMake(200, 300), dy, 0.35, 0.15, held);
    settle();
}
static CGRect on_screen(UIView *v) {
    CALayer *p = v.layer.presentationLayer;
    return p ? [p convertRect:p.bounds toLayer:v.window.layer.presentationLayer] : CGRectNull;
}
/// Where the large title or the search field under it ends on screen, or NAN on a page that has neither
static double bar_end(void) {
    double end = NAN;
    NSMutableArray *bars = [NSMutableArray array], *labels = [NSMutableArray array], *parts = [NSMutableArray array];
    collect(window(), UINavigationBar.class, bars);
    for (UINavigationBar *bar in bars) for (UIView *v in bar.subviews) {
        BOOL title = [NSStringFromClass(v.class) containsString:@"LargeTitleView"];
        if (!v.hidden && v.alpha > 0.01 && (title || [v isKindOfClass:UISearchBar.class])) [parts addObject:v];
    }
    // On an iPhone the words of the large title are in no bar's view and can move by themselves.
    collect(window(), UILabel.class, labels);
    for (UILabel *l in labels) if (l.font.pointSize > 25) [parts addObject:l];
    for (UIView *v in parts) {
        CGRect r = on_screen(v);
        if (r.origin.x > -1 && r.origin.x < v.window.bounds.size.width && r.size.height > 1) end = fmax(isnan(end) ? 0 : end, CGRectGetMaxY(r));
    }
    return end;
}
/// Looks at every frame: how far the rows get away from the title and the search field above them, and in how many frames
/// those are seen on their way
@interface Watcher : NSObject
@end
static double g_gap, g_from, g_last_end, g_last_rows, g_loading;
static int g_ways, g_row_ways;
@implementation Watcher
- (void)look:(CADisplayLink *)link {
    (void)link;
    UIScrollView *sv = page();
    double rows = [sv.layer.presentationLayer convertPoint:CGPointZero toLayer:sv.window.layer.presentationLayer].y;
    if (fabs(rows - g_last_rows) > 0.2) g_row_ways++;
    g_last_rows = rows;
    double end = bar_end();
    if (isnan(end)) return;
    if (isnan(g_from)) g_from = g_last_end = end;
    if (fabs(end - g_last_end) > 0.2) g_ways++;
    g_last_end = end;
    g_gap = fmax(g_gap, fabs(rows - end));
}
@end

static CADisplayLink *g_link;
static void watch(void) {
    static Watcher *watcher;
    g_gap = 0; g_ways = 0; g_row_ways = 0; g_from = NAN;
    g_loading = bar_end();
    if (!watcher) watcher = [Watcher new];
    g_link = [CADisplayLink displayLinkWithTarget:watcher selector:@selector(look:)];
    [g_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
static void watch_no_more(void) { on_main(^{ [g_link invalidate]; g_link = nil; }); }

/// Presses a key and counts the places the page is seen in on its way back to the top.
static int steps_after(char ch) {
    double last = stand().offset;
    int steps = 0;
    on_main(^{ watch(); key_now(ch); });
    for (int i = 0; i < 60; i++) {
        rest(0.01);
        double now = stand().offset;
        if (fabs(now - last) > 0.5) steps++;
        last = now;
    }
    watch_no_more();
    settle();
    return steps;
}
/// UIKit takes the spinner's room away under the rows, the title and the search field at once.
static void check_together(NSString *name, BOOL has_title) {
    if (has_title && isnan(g_from)) verdict(NO, [NSString stringWithFormat:@"%@: no title seen above the rows", name]);
    if (isnan(g_from)) return;
    // On a folded iPhone Duo UIKit pulls the rows out from under a title that stays where it is.
    if (g_ways == 0 && fabs(g_loading - g_last_end) < 0.2) {
        verdict(YES, [NSString stringWithFormat:@"%@, the title stays at %.1f, loading or not", name, g_last_end]);
        return;
    }
    verdict(g_gap < 20 && g_ways > 4, [NSString stringWithFormat:@"%@, the title goes up with the rows: at most %.1f points apart, seen in %d places", name, g_gap, g_ways]);
}
/// Counts the frames the app draws in a second in which nothing happens.
static int frames_in_a_second(void) {
    __block int n;
    on_main(^{ g_ticks = 0; });
    rest(1.0);
    on_main(^{ n = g_ticks; });
    return n;
}

/// Rows come down with the page, or the spinner turns over them. The words of a page without rows stay where they are.
/// A pull begins the loading once, the spinner stays by itself while the app sleeps, and leaves when the app is done.
static void check_pull(NSString *name, BOOL rows, BOOL titled) {
    Stand before = stand();
    pull(60, nil);
    Stand little = stand();
    verdict(little.pulls == before.pulls && !little.turns && NEAR(little.offset, before.offset), [NSString stringWithFormat:@"%@, a little pull does nothing: %@", name, words(little)]);
    __block Stand held;
    pull(FAR, ^{ held = stand(); });
    verdict(held.pulls == before.pulls + 1 && held.turns, [NSString stringWithFormat:@"%@, told while the finger is still down: %@", name, words(held)]);
    Stand s = stand();
    take_picture([name stringByAppendingString:@", loading"]);
    verdict(s.turns && s.pulls == before.pulls + 1 && NEAR(s.top, before.top + 60) && NEAR(s.offset, -s.top) && (rows ? NEAR(s.row, before.row) : NEAR(s.row - s.offset, before.row - before.offset)),
            [NSString stringWithFormat:@"%@, loading: %@ (before: %@)", name, words(s), words(before)]);
    int n = frames_in_a_second();
    verdict(n == 0, [NSString stringWithFormat:@"%@, frames in a second of loading: %d", name, n]);
    pull(FAR, nil);
    s = stand();
    verdict(s.turns && s.pulls == before.pulls + 1, [NSString stringWithFormat:@"%@, a pull while it loads tells nothing: %@", name, words(s)]);
    int steps = steps_after('d');
    s = stand();
    verdict(!s.turns && s.pulls == before.pulls + 1 && NEAR(s.top, before.top) && NEAR(s.offset, before.offset) && steps > 4,
            [NSString stringWithFormat:@"%@, done in %d steps: %@", name, steps, words(s)]);
    if (rows) check_together(name, titled);
}

/// A pull puts the keyboard away as the finger lets go, and the page still glides to its place.
static void check_keyboard(void) {
    __block UIView *canvas;
    void (^keyboard)(double) = ^(double h) { [canvas setValue:@(h) forKey:@"bkKeyboardHeightPt"]; key_now('\0'); };
    on_main(^{ canvas = page(); while (canvas && ![canvas isKindOfClass:BKIOSCanvasView.class]) canvas = canvas.superview; keyboard(300); });
    settle();
    Stand up = stand();
    pull(FAR, ^{ dispatch_after(dispatch_time(0, NSEC_PER_SEC / 20), dispatch_get_main_queue(), ^{ watch(); keyboard(0); }); });
    watch_no_more();
    Stand s = stand();
    verdict(up.bottom > s.bottom + 100 && s.turns && NEAR(s.offset, -s.top) && g_row_ways > 4,
            [NSString stringWithFormat:@"pulled while the keyboard is up, the page glides back: room below %.0f and %.0f, seen in %d places, %@", up.bottom, s.bottom, g_row_ways, words(s)]);
    press('d');
}

static void to_top(void);
/// What happens in the third of a second in which the spinner leaves
static void check_leaving(void) {
    Stand before = stand();
    pull(FAR, nil);
    on_main(^{ key_now('d'); });
    rest(0.12);
    __block double shown;
    __block Stand held;
    pull(FAR, ^{ held = stand(); on_main(^{ shown = page().layer.presentationLayer.bounds.origin.y; }); });
    Stand s = stand();
    verdict(NEAR(shown, held.offset) && held.offset < before.offset - 100, [NSString stringWithFormat:@"pulled again while the spinner leaves, the page follows the finger: %@, shown at %.1f", words(held), shown]);
    verdict(s.turns && s.pulls == before.pulls + 2 && NEAR(s.offset, -s.top), [NSString stringWithFormat:@"and loads again: %@", words(s)]);
    // Whoever leaves the page now finds it up to a spinner's height further down than its top, in a table view too.
    for (int way = 0; way < 2; way++) {
        if (way) pull(FAR, nil);
        on_main(^{ key_now('d'); });
        rest(0.12);
        if (way) press('l'), press('b'); else tab(1), tab(0);
        Stand back = stand();
        to_top(); pull(60, nil);
        s = stand();
        verdict(!back.turns && back.offset > -back.top - 1.6 && back.offset < -back.top + 61.6 && !s.turns && NEAR(s.offset, -s.top) && SAME_TOP(s.top, before.top),
                [NSString stringWithFormat:@"%@ while the spinner leaves, and back: %@", way ? @"a pushed page" : @"another tab", words(back)]);
    }
}

/// Three fingers down at the top of a page pull it, as in a table view. UIKit's own accessibility code is asked, as
/// VoiceOver asks it, and it is only there on the Mac.
static BOOL three_fingers(NSString *way) {
    __block BOOL done = NO;
    on_main(^{ done = ((BOOL (*)(id, SEL, BOOL))objc_msgSend)(spoken(@"Row "), NSSelectorFromString(way), NO); });
    settle();
    return done;
}
/// Goes to a place in the page as a long flick does, and tells its delegate at the end.
static void go(double y) {
    on_main(^{ [page() setContentOffset:CGPointMake(0, y) animated:YES]; });
    settle();
}
static void to_top(void) {
    __block double top;
    on_main(^{ top = -page().adjustedContentInset.top; });
    go(top);
}
static void search(BOOL on) {
    on_main(^{ ((UINavigationController *)controller(UINavigationController.class)).topViewController.navigationItem.searchController.active = on; });
    settle();
}
static void type(NSString *words) {
    on_main(^{
        UISearchController *s = ((UINavigationController *)controller(UINavigationController.class)).topViewController.navigationItem.searchController;
        s.searchBar.text = words;
        [s.searchResultsUpdater updateSearchResultsForSearchController:s];
    });
    settle();
}
/// The page stands between its top and its end, and a row is on screen. It does so with and without a refresh control.
static void check_rows_show(NSString *name) {
    __block double top, end, now;
    __block int rows = 0;
    on_main(^{
        UIScrollView *sv = page();
        now = sv.contentOffset.y;
        top = -sv.adjustedContentInset.top;
        end = fmax(top, sv.contentSize.height - sv.bounds.size.height + sv.adjustedContentInset.bottom);
        NSMutableArray *all = [NSMutableArray array];
        collect(window(), BKIOSCanvasView.class, all);
        CGRect open = CGRectMake(0, -top, sv.bounds.size.width, sv.bounds.size.height + top - sv.adjustedContentInset.bottom);
        for (BKIOSCanvasView *c in all) for (UIAccessibilityElement *e in c.accessibilityElements)
            if (([e.accessibilityLabel hasPrefix:@"Row "] || [e.accessibilityLabel hasPrefix:@"Pulls "]) && CGRectIntersectsRect(open, e.accessibilityFrameInContainerSpace)) rows++;
    });
    take_picture(name);
    verdict(rows > 0 && now > top - 1.6 && now < end + 1.6, [NSString stringWithFormat:@"%@: offset=%.1f of %.1f to %.1f, rows on screen: %d", name, now, top, end, rows]);
}
static void check_shorter_pages(void) {
    go(9000); press('t');
    check_rows_show(@"far down, then three rows");
    press('t'); go(9000); press('e'); press('t'); press('e');
    check_rows_show(@"far down, no rows, then three rows");
    press('t'); go(9000); search(YES); type(@"none"); type(@"three");
    check_rows_show(@"far down, nothing found, then three rows");
    type(@""); search(NO); press('x'); go(9000); press('x'); press('t'); press('x');
    check_rows_show(@"far down, another list, then twenty rows");
    to_top(); press('x'); press('t'); to_top();
    pull(60, nil);
}

/// Without a bar the scroll view itself holds the refresh control, and UIKit adds the room of the spinner to the page's own
/// insets and takes it away again. What the page asks for may change meanwhile.
static void check_own_insets(void) {
    __block BKIOSCanvasView *canvas;
    __block UIWindow *w;
    __block UIScrollView *sv;
    __block BkNativeScrollRegion r = {.scroll_id = 7, .w = 300, .h = 600, .content_w = 300, .content_h = 3000, .inset_top = 100, .inset_bottom = 20,
                                      .flags = BK_NSV_BOUNCE_Y | BK_NSV_REFRESH_CTRL};
    void (^sync)(void) = ^{ on_main(^{ [canvas syncNativeScrollRegions:&r count:1 occluders:NULL occluderCount:0]; }); };
    void (^load)(void) = ^{
        __block double y; // UIKit makes the room at once
        on_main(^{ y = -sv.contentInset.top - sv.refreshControl.bounds.size.height; });
        r.flags |= BK_NSV_REFRESHING;
        sync();
        on_main(^{ [sv setContentOffset:CGPointMake(0, y) animated:YES]; });
        rest(0.8);
    };
    BOOL (^is)(NSString *, double, double, double) = ^BOOL(NSString *name, double top, double bottom, double offset) {
        __block UIEdgeInsets in;
        __block double y;
        on_main(^{ in = sv.contentInset; y = sv.contentOffset.y; });
        BOOL ok = NEAR(in.top, top) && NEAR(in.bottom, bottom) && NEAR(y, offset);
        verdict(ok, [NSString stringWithFormat:@"without a bar, %@: insets %.1f and %.1f, offset %.1f", name, in.top, in.bottom, y]);
        return ok;
    };
    on_main(^{
        w = [[UIWindow alloc] initWithWindowScene:window().windowScene];
        w.rootViewController = [UIViewController new];
        w.hidden = NO;
        canvas = [[BKIOSCanvasView alloc] initWithFrame:CGRectMake(0, 0, 300, 600) handle:0];
        [w.rootViewController.view addSubview:canvas];
    });
    sync();
    on_main(^{ NSMutableArray *all = [NSMutableArray array]; collect(canvas, NSClassFromString(@"BKIOSHostedScrollView"), all); sv = all.firstObject; });
    is(@"at rest", 100, 20, -100);
    load();
    __block double room;
    on_main(^{ room = sv.refreshControl.bounds.size.height; });
    is(@"loading", 100 + room, 20, -100 - room);
    sync(); sync();
    is(@"after more frames", 100 + room, 20, -100 - room);
    r.extra_inset_bottom = 77; sync();
    is(@"the keyboard comes", 100 + room, 97, -100 - room);
    r.inset_top = 130; r.extra_inset_bottom = 0; sync();
    is(@"a taller header", 130 + room, 20, -130 - room);
    r.flags &= ~BK_NSV_REFRESHING; sync(); rest(0.8);
    is(@"done", 130, 20, -130);
    load();
    is(@"loading again", 130 + room, 20, -130 - room);
    r.flags &= ~(BK_NSV_REFRESHING | BK_NSV_REFRESH_CTRL); sync(); rest(0.8);
    is(@"no longer refreshable", 130, 20, -130);
    on_main(^{ verdict(room > 1 && !sv.refreshControl, @"without a bar, the control had room and is gone"); w.hidden = YES; w = nil; });
}

static BOOL three_fingers(NSString *way);
/// UIKit takes the refresh control away while a search is on, but every pull still tells its target.
static void check_search(void) {
    search(YES);
    int was = stand().pulls;
    pull(FAR, nil);
    Stand s = stand();
    verdict(s.pulls == was + 1, [NSString stringWithFormat:@"a pull while searching: %@", words(s)]);
    pull(FAR, nil); pull(FAR, nil);
    s = stand();
    verdict(s.pulls == was + 1, [NSString stringWithFormat:@"two more while it loads: %@", words(s)]);
    press('d');
    pull(FAR, nil);
    s = stand();
    verdict(s.pulls == was + 2, [NSString stringWithFormat:@"one after it has loaded: %@", words(s)]);
    press('d');
    search(NO);
    pull(FAR, nil); search(YES); pull(FAR, nil);
    s = stand();
    verdict(s.pulls == was + 3, [NSString stringWithFormat:@"pulled, then searched and pulled again: %@", words(s)]);
    press('d');
    if (NSClassFromString(@"AXUIKitGlue")) {
        three_fingers(@"_accessibilityScrollUpPage:");
        s = stand();
        verdict(s.pulls == was + 4 && NEAR(s.offset, -s.top), [NSString stringWithFormat:@"VoiceOver pulls while searching: %@", words(s)]);
        press('d');
    }
    search(NO);
}

static void check_voice_over(void) {
    __block Class glue;
    on_main(^{
        dlopen("/System/iOSSupport/System/Library/PrivateFrameworks/UIAccessibility.framework/UIAccessibility", RTLD_NOW);
        [[NSBundle bundleWithPath:@"/System/iOSSupport/System/Library/AccessibilityBundles/UIKit.axbundle"] load];
        glue = NSClassFromString(@"AXUIKitGlue");
        if (glue) ((void (*)(id, SEL))objc_msgSend)(glue, NSSelectorFromString(@"accessibilityInitializeBundle"));
    });
    if (!glue) return;
    Stand before = stand();
    BOOL took = three_fingers(@"_accessibilityScrollDownPage:");
    Stand s = stand();
    verdict(took && s.offset > before.offset + 300, [NSString stringWithFormat:@"VoiceOver scrolls a page on: %@", words(s)]);
    for (int i = 0; i < 2; i++) took = three_fingers(@"_accessibilityScrollUpPage:");
    s = stand();
    if (!s.turns) three_fingers(@"_accessibilityScrollUpPage:"), s = stand();
    verdict(s.turns && s.pulls == before.pulls + 1 && NEAR(s.offset, -s.top) && s.top > before.top, [NSString stringWithFormat:@"VoiceOver pulls at the top: %@", words(s)]);
    took = three_fingers(@"_accessibilityScrollUpPage:");
    s = stand();
    verdict(!took && s.pulls == before.pulls + 1, [NSString stringWithFormat:@"but not while it loads: %@", words(s)]);
    press('d');
    // With the answer there at once the page has not come down yet.
    press('q');
    for (int i = 1; i <= 2; i++) {
        three_fingers(@"_accessibilityScrollUpPage:");
        s = stand();
        verdict(!s.turns && s.pulls == before.pulls + 1 + i && SAME_TOP(s.top, before.top) && NEAR(s.offset, -s.top), [NSString stringWithFormat:@"loaded at once: %@", words(s)]);
    }
    press('q');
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
    pull(60, nil); // the bars take their final height with the first scroll
    take_picture(@"rest");
    const double top = stand().top;
    check_pull(@"list with search", YES, YES);
    check_leaving();
    check_voice_over();
    check_shorter_pages();
    check_search();

    // An answer that is there at once, and one that comes while the finger is still down
    press('q');
    int was = stand().pulls;
    __block Stand held;
    pull(FAR, ^{ held = stand(); });
    Stand s = stand();
    verdict(s.pulls == was + 1 && !s.turns && NEAR(s.offset, -s.top) && SAME_TOP(s.top, top), [NSString stringWithFormat:@"loaded at once: %@ (finger down: %@)", words(s), words(held)]);
    press('q');
    was = s.pulls;
    pull(FAR, ^{ on_main(^{ key_now('d'); }); rest(0.3); held = stand(); });
    s = stand();
    verdict(s.pulls == was + 1 && !s.turns && NEAR(s.offset, -s.top) && NEAR(s.top, top), [NSString stringWithFormat:@"loaded before the finger lets go: %@ (finger down: %@)", words(s), words(held)]);

    // Loading that no pull began moves nothing, and a pull does not begin it again.
    press('s');
    s = stand();
    verdict(s.turns && NEAR(s.offset, -top) && s.sleeps, [NSString stringWithFormat:@"loading without a pull: %@", words(s)]);
    was = s.pulls;
    pull(FAR, nil);
    s = stand();
    verdict(s.turns && s.pulls == was && NEAR(s.offset, -top - 60), [NSString stringWithFormat:@"pulled then: %@", words(s)]);
    press('d');
    s = stand();
    verdict(!s.turns && NEAR(s.offset, -top), [NSString stringWithFormat:@"done: %@", words(s)]);

    // Other pages while it loads
    pull(FAR, nil);
    was = stand().pulls;
    tab(3);
    s = stand();
    verdict(!s.has && !s.turns, [NSString stringWithFormat:@"a page that can't be pulled has no refresh control: %@", words(s)]);
    __block NSUInteger controls;
    on_main(^{ NSMutableArray *all = [NSMutableArray array]; collect(page(), UIRefreshControl.class, all); controls = all.count; });
    verdict(controls == 0, [NSString stringWithFormat:@"and no view of one: %d", (int)controls]);
    tab(0);
    s = stand();
    take_picture(@"back on the tab, loading");
    verdict(s.turns && s.pulls == was, [NSString stringWithFormat:@"back on the tab it still loads: %@", words(s)]);
    pull(FAR, nil);
    s = stand();
    verdict(s.turns && s.pulls == was, [NSString stringWithFormat:@"pulled there: %@", words(s)]);
    press('l');
    s = stand();
    verdict(s.turns && s.pulls == was, [NSString stringWithFormat:@"a page pushed meanwhile shows the same loading: %@", words(s)]);
    press('b');
    s = stand();
    take_picture(@"back from a page, loading");
    verdict(s.turns && s.pulls == was, [NSString stringWithFormat:@"back from it: %@", words(s)]);
    press('l'); press('d'); press('b');
    s = stand();
    verdict(!s.turns && NEAR(s.offset, -s.top) && SAME_TOP(s.top, top), [NSString stringWithFormat:@"done under a pushed page: %@", words(s)]);
    pull(FAR, nil);
    tab(1); press('d'); tab(0);
    s = stand();
    verdict(!s.turns && NEAR(s.offset, -s.top) && SAME_TOP(s.top, top), [NSString stringWithFormat:@"done behind another tab: %@", words(s)]);
    // The app itself changes the tab, and UIKit lays the bar of the page out within the frame.
    pull(FAR, nil);
    press('y'); press('d');
    steps_after('w');
    s = stand();
    verdict(!s.turns && NEAR(s.offset, -s.top) && SAME_TOP(s.top, top) && !isnan(g_from) && g_ways < 4, [NSString stringWithFormat:@"done behind a tab the app chose, the title stands still: seen in %d places, %@", g_ways, words(s)]);

    // A tab of its own answer: it neither shows the loading of another nor ends it.
    press('a');
    pull(FAR, nil);
    was = stand().pulls;
    double few_top = NAN;
    tab_now(1);
    BOOL turned = NO;
    int moved = 0;
    for (int i = 0; i < 60; i++) {
        rest(0.01);
        s = stand();
        turned |= s.turns;
        if (i > 20 && fabs(s.offset - few_top) > 0.5) moved++;
        few_top = s.offset;
    }
    settle();
    s = stand();
    verdict(!turned && moved == 0 && NEAR(s.offset, -s.top), [NSString stringWithFormat:@"a tab that does not load beside one that does: %@ (moved %d times)", words(s), moved]);
    tab(0);
    s = stand();
    verdict(s.turns && s.pulls == was, [NSString stringWithFormat:@"which still loads: %@", words(s)]);
    press('d');
    press('a');

    // The page changes while it loads
    pull(FAR, nil);
    press('x');
    s = stand();
    take_picture(@"another list, loading");
    verdict(s.turns, [NSString stringWithFormat:@"another list while it loads: %@", words(s)]);
    press('d');
    s = stand();
    verdict(!s.turns && NEAR(s.offset, -top) && NEAR(s.top, top), [NSString stringWithFormat:@"another list, done: %@", words(s)]);
    pull(FAR, nil);
    press('e');
    s = stand();
    take_picture(@"rows gone, loading");
    verdict(s.turns, [NSString stringWithFormat:@"rows gone while it loads: %@", words(s)]);
    press('d');
    s = stand();
    verdict(!s.turns && NEAR(s.offset, -top) && NEAR(s.top, top), [NSString stringWithFormat:@"rows gone, done: %@", words(s)]);
    check_pull(@"page without rows", NO, YES);
    pull(FAR, nil);
    int steps = steps_after('c');
    s = stand();
    check_together(@"the first rows are the answer", YES);
    verdict(!s.turns && steps > 4 && NEAR(s.row, 0) && NEAR(s.offset, -s.top) && SAME_TOP(s.top, top), [NSString stringWithFormat:@"the first rows are the answer, in %d steps: %@", steps, words(s)]);
    pull(FAR, nil);
    steps_after('z');
    check_together(@"no longer refreshable", YES);
    s = stand();
    take_picture(@"not refreshable any more");
    verdict(!s.has && !s.turns && NEAR(s.offset, -top) && NEAR(s.top, top), [NSString stringWithFormat:@"no longer refreshable: %@", words(s)]);
    press('d');
    was = s.pulls;
    pull(FAR, nil);
    s = stand();
    verdict(s.pulls == was, [NSString stringWithFormat:@"and a pull tells nothing: %@", words(s)]);
    press('z');

    press('l'); check_pull(@"pushed list with three rows", YES, NO);
    press('b'); press('f'); check_pull(@"pushed text page", YES, NO);
    press('b'); press('h'); check_pull(@"pushed page with a picture", YES, NO); press('b');
    tab(1); check_pull(@"list with two rows", YES, YES);
    tab(2); check_pull(@"form", YES, YES);
    check_keyboard();
    check_own_insets();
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
