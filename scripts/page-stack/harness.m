// A small music app in C for scripts/test-ios-page-stack.sh: albums in a grid, and the page of an album. A finger opens an album,
// goes back in every way UIKit has, and taps another cover at every moment of the way. The app takes one page off when it hears of
// a pop and never looks at the depth it is told, as most apps do. Its pages and UIKit's must be the same after each of these.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"
#include "finger.h"

static FILE *out;
static uint64_t win;
static int failures;
static BOOL reference;    // the same with UIKit alone, to see what it does
static double t0;

static void say(NSString *f, ...) NS_FORMAT_FUNCTION(1, 2);
static void say(NSString *f, ...) {
    va_list a;
    va_start(a, f);
    fprintf(out, "%s\n", [[NSString alloc] initWithFormat:f arguments:a].UTF8String);
    va_end(a);
    fflush(out);
}
#define LOG(f, ...) say(@"    %6.0f ms  " f, (CACurrentMediaTime() - t0) * 1000.0, ##__VA_ARGS__)

static int coming;  // things the finger has still to do
static void after(double s, dispatch_block_t b) {
    coming++;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(s * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ coming--; b(); });
}

// The app: a stack of pages for each tab. 0 is the grid of albums, any other number is an album.
enum { TABS = 2, DEEP = 8, EMPTY = 9 };  // EMPTY: the second column while no album is open
static int stack[TABS][DEEP], depth[TABS] = { 1, 1 }, tab;
static CGRect grownFrom[TABS][DEEP];
static CGFloat inset[DEEP + 1];
static uint32_t surface[DEEP + 1];
static int leaving, pressed, pressedOn, taps, pops, zooms = 1, slow;
static CGPoint down;
static BOOL isNarrow;     // a window of a Mac, as narrow as an iPhone
static BOOL split;        // the albums in the first column of a split view, their pages in the second, or on top of the first in a narrow window

static const CGFloat gridTop = 150.0;
static CGRect cover(int id) {
    CGFloat w = ((isNarrow ? 420.0 : UIScreen.mainScreen.bounds.size.width) - 60.0) / 2.0;
    if (w > 180.0) w = 180.0;
    int i = id - 1;
    return CGRectMake(20.0 + (i % 2) * (w + 20.0), gridTop + (i / 2) * (w + 20.0), w, w);
}
static CGPoint middle(int id) { return CGPointMake(CGRectGetMidX(cover(id)), CGRectGetMidY(cover(id))); }
/// An album shows the last two covers too: its page can open another one.
static int firstCover(int page) { return page == 0 ? 1 : 7; }
static int coverAt(int page, CGPoint p) {
    for (int id = firstCover(page); id <= 8; id++) if (CGRectContainsPoint(cover(id), p)) return id;
    return 0;
}
static void openAlbum(int id) {
    if (split && pressedOn == 0) depth[tab] = 1;  // beside the list, another album takes the place of the one that is open
    if (depth[tab] == DEEP) return;
    grownFrom[tab][depth[tab]] = cover(id);
    stack[tab][depth[tab]++] = id;
    leaving = 0;
}
static NSString *pagesOf(int t) {
    NSMutableArray *a = [NSMutableArray array];
    for (int i = 0; i < depth[t]; i++) [a addObject:@(stack[t][i])];
    return [a componentsJoinedByString:@" "];
}

static void on(const BkEvent *e) {
    if (e->kind == BK_EV_HOSTED_NAV_ACTION && e->b == 2u) {
        LOG(@"app: a pop to depth %u%s, of %@", e->a, e->c ? " in the second column" : "", pagesOf(tab));
        pops++;
        if (depth[tab] == 1) {
            failures++;
            say(@"FAIL: pop %d arrived at the root of tab %d", pops, tab);
            return;
        }
        leaving = stack[tab][--depth[tab]];
    } else if (e->kind == BK_EV_HOSTED_TAB_SELECTED) {
        LOG(@"app: tab %u%s", e->a, e->b & 2u ? " again" : "");
        if ((int)e->a == tab) depth[tab] = 1;
        tab = (int)e->a;
        leaving = 0;
    } else if (e->kind == BK_EV_MOUSE_DOWN) {
        down = CGPointMake(e->x, e->y);
        pressed = 0;
        for (int i = 0; i < depth[tab]; i++) if (surface[i] == e->d) {
            down.x -= inset[i];
            pressedOn = stack[tab][i];
            pressed = coverAt(pressedOn, down);
        }
    } else if (e->kind == BK_EV_TOUCH_CANCELLED) {
        pressed = 0;
    } else if (e->kind == BK_EV_MOUSE_UP) {
        CGPoint p = CGPointMake(e->x, e->y);
        for (int i = 0; i < depth[tab]; i++) if (surface[i] == e->d) p.x -= inset[i];
        int id = pressed;
        pressed = 0;
        if (!id || id != coverAt(pressedOn, p) || hypot(p.x - down.x, p.y - down.y) > 8.0) return;
        LOG(@"app: a tap on cover %d, on top of %@", id, pagesOf(tab));
        taps++;
        openAlbum(id);
    }
}

static BkVec4 color(int id) {
    UIColor *c = id == 0 ? UIColor.whiteColor : [UIColor colorWithHue:(CGFloat)(id % 8) / 8.0 saturation:0.8 brightness:0.8 alpha:1.0];
    CGFloat r, g, b, a;
    [c getRed:&r green:&g blue:&b alpha:&a];
    return (BkVec4){ (float)r, (float)g, (float)b, 1.0f };
}
static BkUIInstance box(CGRect r, BkVec4 c, float scale, CGSize page) {
    BkUIInstance u = {0};
    u.rect = (BkVec4){ (float)r.origin.x * scale, (float)r.origin.y * scale, (float)r.size.width * scale, (float)r.size.height * scale };
    u.clip_rect = (BkVec4){ 0.0f, 0.0f, (float)page.width * scale, (float)page.height * scale };
    u.fill_color = u.fill_color_bottom = c;
    u.params0.w = 1.0f;
    u.params1.x = 1.0f; u.params1.w = scale;
    return u;
}
static void drawPage(int level, int id) {
    BkSurfaceInfo s = {0};
    uint32_t on = !split ? bk_surface_page_info(win, (uint32_t)level, &s)
        : bk_ios_split_page_info(win, level ? BK_ISPLIT_COL_SECONDARY : BK_ISPLIT_COL_PRIMARY, (uint32_t)(level ? level - 1 : 0), &s);
    if (!on || !(s.flags & BK_SURFACE_VISIBLE)) return;
    surface[level] = s.surface_id;
    inset[level] = split && level ? s.safe_left : 0.0;
    bk_surface_bind(win, s.surface_id);
    BkNativeScrollRegion r = {0};
    r.scroll_id = 900u + (uint32_t)level; r.flags = BK_NSV_BOUNCE_Y | BK_NSV_LIGHT_MODE; r.z_index = 55; r.nav_level = -1;
    r.w = s.width_pt; r.h = s.height_pt; r.content_w = s.width_pt; r.content_h = s.height_pt + 1.0;
    bk_native_scroll_sync(win, &r, 1u, NULL, 0u);
    BkFrameHeader f = {0};
    f.width_pt = s.width_pt; f.height_pt = s.height_pt; f.backing_scale = s.backing_scale;
    f.is_light_mode = 1.0f; f.era_progress = 5.0f; f.era_timeline = 1.0f;
    BkUIInstance u[9];
    CGSize size = CGSizeMake(s.width_pt, s.height_pt);
    size_t n = 0;
    u[n++] = box(CGRectMake(0.0, 0.0, size.width, size.height), color(id), s.backing_scale, size);
    for (int i = firstCover(id); i <= 8; i++) u[n++] = box(cover(i), color(i), s.backing_scale, size);
    f.ui_layer_count[0] = (uint32_t)n;
    bk_present_frame(win, &f, u, n, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    bk_surface_bind(win, 0u);
}

uint64_t bk_ios_app_open(uint64_t handle) { win = handle; return 1; }
void bk_ios_app_close(uint64_t app) { (void)app; }
uint32_t bk_ios_app_tick(uint64_t app, uint64_t handle, double now) {
    (void)app; (void)now;
    if (reference) return 0u;
    BkEvent evs[64];
    for (size_t n; (n = bk_poll_events(handle, evs, 64, 0u)) > 0;) for (size_t i = 0; i < n; i++) on(&evs[i]);
    if (slow) usleep((useconds_t)slow * 1000u);  // a phone that is busy: a pop and a tap come in one tick

    const char *strings = "0123456789LibraryOtherhouse.fillheart.fill";
    BkHostedNavLevel lv[DEEP] = {0};
    int levels = split && depth[tab] == 1 ? 2 : depth[tab];
    for (int i = 0; i < levels; i++) {
        lv[i].title_off = i < depth[tab] ? (uint32_t)stack[tab][i] : EMPTY; lv[i].title_len = 1u;
        lv[i].large_title_mode = BK_HNAV_LARGE_NEVER;
        if (i > 0 && zooms) {
            CGRect c = grownFrom[tab][i];
            lv[i].pad = BK_HNAV_LV_ZOOM;
            lv[i].zoom_source_id = 100u + (uint32_t)stack[tab][i];
            lv[i].zoom_x = (float)c.origin.x; lv[i].zoom_y = (float)c.origin.y; lv[i].zoom_w = (float)c.size.width; lv[i].zoom_h = (float)c.size.height;
            lv[i].zoom_corner_radius = 8.0f;
        }
    }
    if (split) {
        BkHostedBarsConfig none = {0};
        bk_hosted_bars_sync(handle, &none, NULL, 0u, NULL, 0u, NULL, 0u, NULL, 0u, NULL, 0u);
        BkIOSSplitConfig sc = {0};
        sc.flags = BK_ISPLIT_ENABLED | BK_ISPLIT_LIGHT_MODE | (depth[tab] > 1 ? BK_ISPLIT_SHOW_SECONDARY : 0u);
        sc.secondary_page = depth[tab] > 1 ? (uint32_t)stack[tab][1] : EMPTY;
        bk_ios_split_sync(handle, &sc, lv, 1u, lv + 1, (size_t)(levels - 1), NULL, 0u, NULL, 0u, (const uint8_t *)strings, strlen(strings));
        for (int i = 0; i < depth[tab]; i++) drawPage(i, stack[tab][i]);
        if (leaving) drawPage(depth[tab], leaving);
        else if (depth[tab] == 1) drawPage(1, EMPTY);
        return 0u;
    }
    BkIOSSplitConfig noSplit = {0};
    bk_ios_split_sync(handle, &noSplit, NULL, 0u, NULL, 0u, NULL, 0u, NULL, 0u, NULL, 0u);
    BkHostedBarsConfig cfg = {0};
    cfg.nav_flags = BK_HNAV_ENABLED | BK_HNAV_LIGHT_MODE | BK_HNAV_MULTI_SURFACE;
    cfg.tab_flags = BK_HTAB_ENABLED | BK_HTAB_LIGHT_MODE;
    cfg.selected_tab = (uint32_t)tab;
    BkHostedTabItem tabs[TABS] = {0};
    tabs[0].title_off = 10u; tabs[0].title_len = 7u; tabs[0].symbol_off = 22u; tabs[0].symbol_len = 10u;
    tabs[1].tab_index = 1u; tabs[1].title_off = 17u; tabs[1].title_len = 5u; tabs[1].symbol_off = 32u; tabs[1].symbol_len = 10u;
    bk_hosted_bars_sync(handle, &cfg, lv, (size_t)depth[tab], NULL, 0u, NULL, 0u, tabs, TABS, (const uint8_t *)strings, strlen(strings));
    for (int i = 0; i < depth[tab]; i++) drawPage(i, stack[tab][i]);
    if (leaving) drawPage(depth[tab], leaving);
    return 0u;
}

// UIKit's side, and the same app without BloodKit.
static UIWindow *window(void) {
    static UIWindow *w;
    return w ?: (w = bk_slot_get(win)->canvas.window);
}
static UINavigationController *navIn(UIViewController *c) {
    if ([c isKindOfClass:UINavigationController.class]) return (UINavigationController *)c;
    if ([c isKindOfClass:UITabBarController.class]) return navIn(((UITabBarController *)c).selectedViewController);
    for (UIViewController *k in c.childViewControllers) { UINavigationController *n = navIn(k); if (n) return n; }
    return nil;
}
/// The pages a finger goes back on: in a wide split view those of the second column.
static UINavigationController *nav(void) {
    UIViewController *root = window().rootViewController;
    for (UIViewController *c in [@[ root ] arrayByAddingObjectsFromArray:root.childViewControllers]) if ([c isKindOfClass:UISplitViewController.class]) {
        UISplitViewController *v = (UISplitViewController *)c;
        return (UINavigationController *)[v viewControllerForColumn:v.isCollapsed ? UISplitViewControllerColumnPrimary : UISplitViewControllerColumnSecondary];
    }
    return navIn(root);
}

static NSString *uikitPages(void);
static void makeNarrow(void);

@interface Plain : UIViewController
@property int album;
@end
@implementation Plain
- (void)viewDidLoad {
    [super viewDidLoad];
    BkVec4 c = color(self.album);
    self.title = @(self.album).stringValue;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor colorWithRed:c.x green:c.y blue:c.z alpha:1.0];
    UIScrollView *s = [[UIScrollView alloc] init];
    s.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    s.alwaysBounceVertical = YES;
    [self.view addSubview:s];
    for (int i = firstCover(self.album); i <= 8; i++) {
        UIView *v = [[UIView alloc] initWithFrame:cover(i)];
        BkVec4 k = color(i);
        v.backgroundColor = [UIColor colorWithRed:k.x green:k.y blue:k.z alpha:1.0];
        v.tag = i;
        [v addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tap:)]];
        [s addSubview:v];
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat left = self.album ? self.view.safeAreaInsets.left : 0.0;
    self.view.subviews.firstObject.frame = CGRectMake(left, 0.0, self.view.bounds.size.width - left, self.view.bounds.size.height);
}
- (void)tap:(UITapGestureRecognizer *)g {
    UIView *v = g.view;
    UINavigationController *n = self.navigationController;
    LOG(@"UIKit: a tap on cover %d, on top of %@", (int)v.tag, uikitPages());
    taps++;
    Plain *p = [[Plain alloc] init];
    p.album = (int)v.tag;
    if (split && self.album == 0) {
        [n.splitViewController setViewController:[[UINavigationController alloc] initWithRootViewController:p] forColumn:UISplitViewControllerColumnSecondary];
        [n.splitViewController showColumn:UISplitViewControllerColumnSecondary];
        return;
    }
    if (zooms) p.preferredTransition = [UIViewControllerTransition zoomWithOptions:nil sourceViewProvider:^UIView *(id c) { (void)c; return v; }];
    [n pushViewController:p animated:YES];
}
@end

static void usePlain(void) {
    if (split) {
        UISplitViewController *s = [[UISplitViewController alloc] initWithStyle:UISplitViewControllerStyleDoubleColumn];
        Plain *nothing = [[Plain alloc] init];
        nothing.album = EMPTY;
        s.preferredDisplayMode = UISplitViewControllerDisplayModeOneBesideSecondary;
        [s setViewController:[[UINavigationController alloc] initWithRootViewController:[[Plain alloc] init]] forColumn:UISplitViewControllerColumnPrimary];
        if (!isNarrow) [s setViewController:[[UINavigationController alloc] initWithRootViewController:nothing] forColumn:UISplitViewControllerColumnSecondary];
        window().rootViewController = s;
        if (isNarrow) makeNarrow();
        [s showColumn:UISplitViewControllerColumnPrimary];
        return;
    }
    UITabBarController *t = [[UITabBarController alloc] init];
    NSMutableArray *a = [NSMutableArray array];
    for (int i = 0; i < TABS; i++) {
        UINavigationController *n = [[UINavigationController alloc] initWithRootViewController:[[Plain alloc] init]];
        n.tabBarItem = [[UITabBarItem alloc] initWithTitle:i ? @"Other" : @"Library" image:[UIImage systemImageNamed:i ? @"heart.fill" : @"house.fill"] tag:i];
        [a addObject:n];
    }
    t.viewControllers = a;
    window().rootViewController = t;
    if (isNarrow) makeNarrow();
}

static NSString *uikitPages(void) {
    NSMutableArray *a = [NSMutableArray array];
    if (nav().splitViewController && !nav().splitViewController.isCollapsed) [a addObject:@"0"];
    for (UIViewController *c in nav().viewControllers)
        for (UIViewController *p in [c isKindOfClass:UINavigationController.class] ? ((UINavigationController *)c).viewControllers : @[ c ]) {
            NSString *t = p.navigationItem.title ?: p.title ?: @"?";
            if (t.intValue != EMPTY) [a addObject:t];
        }
    return [a componentsJoinedByString:@" "];
}

// What a finger does.
static void press(CGPoint p) { finger(window(), UITouchPhaseBegan, p); after(0.03, ^{ finger(window(), UITouchPhaseEnded, p); }); }
/// From one point to another in `s` seconds; `then` runs right after the finger is lifted.
static void dragAndRest(CGPoint from, CGPoint to, double s, double rest, dispatch_block_t beforeLift, dispatch_block_t then) {
    finger(window(), UITouchPhaseBegan, from);
    const int n = (int)(s * 100.0);
    for (int i = 1; i <= n; i++) after(0.02 + s * i / n, ^{
        finger(window(), UITouchPhaseMoved, CGPointMake(from.x + (to.x - from.x) * i / n, from.y + (to.y - from.y) * i / n));
        if (i < n) return;
        after(rest * 0.9, ^{ finger(window(), UITouchPhaseMoved, to); });
        after(rest, ^{
            if (beforeLift) beforeLift();
            finger(window(), UITouchPhaseEnded, to);
            LOG(@"the finger is lifted: %d pages, transition %d", (int)nav().viewControllers.count, nav().transitionCoordinator != nil);
            if (then) then();
        });
    });
}
static void drag(CGPoint from, CGPoint to, double s, dispatch_block_t then) { dragAndRest(from, to, s, 0.01, nil, then); }

enum { EDGE, PULL, BUTTON };
/// Where the page that a finger goes back on begins: a list beside it may lie on it.
static CGFloat pageLeft(void) { UIView *v = nav().topViewController.view; return [v convertPoint:CGPointMake(v.safeAreaInsets.left, 0.0) toView:nil].x; }
static int refused;  // UIKit did not take the intended gesture
static UINavigationController *backNav(void) {
    // In a collapsed split the secondary stack pops first. Watch the same stack the button would pop.
    UINavigationController *back = nav();
    UIViewController *top = back.topViewController;
    if ([top isKindOfClass:UINavigationController.class] && ((UINavigationController *)top).viewControllers.count > 1)
        back = (UINavigationController *)top;
    return back;
}
static void goBack(int way, dispatch_block_t then) {
    CGSize s = window().bounds.size;
    CGFloat x = pageLeft();
    UINavigationController *back = backNav();
    NSUInteger had = back.viewControllers.count;
    dispatch_block_t lifted = ^{
        after(0.05, ^{
            id<UIViewControllerTransitionCoordinator> tc = back.transitionCoordinator;
            if (tc.isCancelled || (!tc && back.viewControllers.count == had)) refused++;
        });
        if (then) then();
    };
    if (way == EDGE) drag(CGPointMake(x + 3.0, 420.0), CGPointMake(x + (s.width - x) * 0.75, 430.0), 0.3, lifted);
    else if (way == PULL) drag(CGPointMake(200.0, 300.0), CGPointMake(210.0, 620.0), 0.4, lifted);
    else {  // what the button does; it takes no finger of ours
        [back popViewControllerAnimated:YES];
        if (then) then();
    }
}

static BOOL still(void) {
    if (nav().transitionCoordinator) return NO;
    for (UIViewController *c in nav().viewControllers)
        if ([c isKindOfClass:UINavigationController.class] && c.transitionCoordinator) return NO;
    return YES;
}
/// `then` after UIKit has rested for a while.
static void whenStill(int rested, dispatch_block_t then) {
    // Sample twice as often on the simulator. Keep the longer waits for slow ticks and UIKit's reference app.
    int64_t interval = TARGET_OS_SIMULATOR && !slow && !reference ? NSEC_PER_SEC / 40 : NSEC_PER_SEC / 20;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, interval), dispatch_get_main_queue(), ^{
        if (coming > 0 || !still()) whenStill(0, then);
        else if (rested >= (reference && split ? 20 : 5)) then();  // a new split view takes a while to come
        else whenStill(rested + 1, then);
    });
}
static void check(BOOL ok, NSString *what) {
    if (!ok) failures++;
    say(@"%@: %@ (%@UIKit %@)", ok ? @"PASS" : @"FAIL", what, reference ? @"" : [NSString stringWithFormat:@"app %@, ", pagesOf(tab)], uikitPages());
}
/// The page on top. In a narrow split view the second column lies on the first one's pages as a whole.
static UIViewController *topPage(void) {
    UIViewController *c = nav().topViewController;
    return [c isKindOfClass:UINavigationController.class] ? ((UINavigationController *)c).topViewController : c;
}
static BOOL same(void) { return reference || [uikitPages() isEqualToString:pagesOf(tab)]; }

/// Covers that BloodKit still keeps for the page that grew out of them, and hides in the grid.
static NSUInteger coversOut(UIView *v) {
    Class canvas = NSClassFromString(@"BKIOSCanvasView");
    NSUInteger n = [v isKindOfClass:canvas] ? [[v valueForKey:@"outgoingZooms"] count] : 0u;
    for (UIView *k in v.subviews) n += coversOut(k);
    return n;
}
static void startAgain(dispatch_block_t then) {
    if (reference && (split || nav().splitViewController)) usePlain();
    else if (reference) [nav() popToRootViewControllerAnimated:NO];
    else {
        depth[0] = depth[1] = 1;
        tab = 0;
        leaving = 0;
        bk_request_frame(win, 1u);
    }
    whenStill(0, then);
}

// Each case starts on the page of album 3, or on the grid, and says which pages it leaves.
enum { SLIDE, ZOOM, SPLIT };
typedef struct { NSString *name, *leaves; int kind, slow; BOOL onGrid; void (^act)(void); } Case;
static Case cases[300];
static int caseCount;
static void add(int kind, int busy, BOOL onGrid, NSString *leaves, NSString *name, void (^act)(void)) {
    NSString *full = [NSString stringWithFormat:@"%@%@, %@", kind == ZOOM ? @"zoom" : kind == SPLIT ? @"split" : @"slide", busy ? @", a busy app" : @"", name];
    NSString *only = [NSUserDefaults.standardUserDefaults stringForKey:@"only"];
    if (only && [full rangeOfString:only options:NSRegularExpressionSearch].location == NSNotFound) return;
    cases[caseCount++] = (Case){ full, leaves, kind, busy, onGrid, act };
}
/// On a cover of the page a finger goes back on.
static void tapOnPage(int id, double gap) {
    after(gap, ^{
        CGPoint p = middle(id);
        p.x += pageLeft();
        UITabBar *bar = nav().tabBarController.tabBar;
        if (bar && !bar.hidden && bar.alpha > 0 && !CGRectIsEmpty(bar.frame)) {
            CGRect r = cover(id);
            CGFloat top = CGRectGetMinY([bar convertRect:bar.bounds toView:window()]);
            CGFloat y = MAX(CGRectGetMinY(r) + 12.0, MIN(p.y, top - 12.0));
            if (y != p.y) LOG(@"cover %d: moved tap from y %.1f to %.1f for tab bar at %.1f", id, p.y, y, top);
            p.y = y;
            if ([[window() hitTest:p withEvent:nil] isDescendantOfView:bar]) {
                check(NO, [NSString stringWithFormat:@"tap on cover %d would hit the tab bar", id]);
                return;
            }
        }
        LOG(@"finger on cover %d of the page", id);
        press(p);
    });
}
static void tap(int id, double gap) { after(gap, ^{ LOG(@"finger on cover %d", id); press(middle(id)); }); }
static void selectTab(int t) {
    UITabBarController *c = (UITabBarController *)nav().tabBarController;
    c.selectedIndex = (NSUInteger)t;  // what a tap does; the tab bar takes no finger of ours
    [c.delegate tabBarController:c didSelectViewController:c.selectedViewController];
}
// Only the isolated swipe must cancel. In the two-swipe cases the second swipe can pop the page.
static enum { SwipeUnchecked, SwipeNotStarted, SwipePending, SwipeCancelled, SwipeFinished } shortSwipe;
static void giveUp(dispatch_block_t then) {
    CGFloat x = pageLeft();
    dispatch_block_t observe = nil;
    if (!then) {
        UINavigationController *back = backNav();
        shortSwipe = SwipePending;
        observe = ^{
            id<UIViewControllerTransitionCoordinator> tc = back.transitionCoordinator;
            if (!tc) {
                shortSwipe = SwipeNotStarted;
                LOG(@"UIKit did not start the short swipe");
                return;
            }
            if (!tc.isInteractive) return;
            [tc notifyWhenInteractionChangesUsingBlock:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
                shortSwipe = ctx.isCancelled ? SwipeCancelled : SwipeFinished;
                LOG(@"UIKit %@ the short swipe", ctx.isCancelled ? @"cancelled" : @"finished");
            }];
        };
    }
    dragAndRest(CGPointMake(x + 3.0, 420.0), CGPointMake(x + 60.0, 425.0), 0.4, 0.3, observe, then);
}
static void fillCases(void) {
    static const double gaps[] = { 0.0, 0.03, 0.08, 0.15, 0.25, 0.35, 0.5, 0.8 };
    static const char *const ways[] = { "an edge swipe", "a pull down", "the back button" };
    const size_t many = sizeof gaps / sizeof gaps[0];
#if TARGET_OS_MACCATALYST
    const BOOL pulls = NO;  // a Mac slides the page that a phone would zoom, and no pull takes it away
#else
    const BOOL pulls = YES;
#endif
    BOOL wide = !isNarrow && window().traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular;
    for (int z = pulls || isNarrow ? SLIDE : SPLIT; z <= SPLIT; z++) {
        BOOL beside = z == SPLIT && wide;  // the list stays on screen, and no way back leads to it
        for (int w = EDGE; w <= BUTTON; w++) for (size_t g = w == BUTTON; g < many && ((z == ZOOM && pulls) || w != PULL) && !beside; g++) {
            double gap = gaps[g];
            NSString *n = [NSString stringWithFormat:@"%s and a tap %.0f ms after", ways[w], gap * 1000.0];
            add(z, 0, NO, @"0 4", n, ^{ goBack(w, ^{ tap(4, gap); }); });
            if (g > 0 && g < 4) add(z, 90, NO, @"0 4", n, ^{ goBack(w, ^{ tap(4, gap); }); });
            if (g == 3) add(z, 0, NO, @"0 3", [n stringByAppendingString:@", on the same cover"], ^{ goBack(w, ^{ tap(3, gap); }); });
        }
        // The Mac has no edge swipe in a column beside another one.
        for (int w = beside && !pulls ? BUTTON : EDGE; w <= BUTTON; w += BUTTON) for (size_t g = 2; g < many; g += 2) {
            double gap = gaps[g];
            NSString *n = [NSString stringWithFormat:@"from the third page, %s and a tap %.0f ms after", ways[w], gap * 1000.0];
            add(z, 0, NO, @"0 3 8", n, ^{ tapOnPage(7, 0.0); after(1.3, ^{ goBack(w, ^{ tapOnPage(8, gap); }); }); });
            if (beside) add(z, 0, NO, @"0 4", [n stringByAppendingString:@", in the list"], ^{
                tapOnPage(7, 0.0);
                after(1.3, ^{ goBack(w, ^{ tap(4, gap); }); });
            });
        }
        add(z, 0, NO, beside ? @"0 3" : @"0", @"back two pages with the menu of the button", ^{
            tapOnPage(7, 0.0);
            after(1.3, ^{ [nav() popToRootViewControllerAnimated:YES]; });
        });
        if (beside) continue;
        for (size_t g = 1; g < many; g++) {
            double gap = gaps[g];
            add(z, 0, YES, @"0 3", [NSString stringWithFormat:@"a tap and another one %.0f ms after", gap * 1000.0], ^{ press(middle(3)); tap(4, 0.04 + gap); });
            if (g > 2) add(z, 0, YES, @"0 3 7", [NSString stringWithFormat:@"a tap and one on its page %.0f ms after", gap * 1000.0], ^{ press(middle(3)); tap(7, 0.04 + gap); });
            if (g > 2) add(z, 0, YES, @"0", [NSString stringWithFormat:@"a tap and an edge swipe %.0f ms after", gap * 1000.0], ^{ press(middle(3)); after(0.04 + gap, ^{ goBack(EDGE, NULL); }); });
        }
        add(z, 0, NO, @"0 3", @"an edge swipe that is given up", ^{ giveUp(NULL); });
        add(z, 0, NO, @"0", @"an edge swipe that is given up, and one that is not", ^{ giveUp(^{ after(0.7, ^{ goBack(EDGE, NULL); }); }); });
        // UIKit takes that second swipe, BloodKit's gesture does not. The pages must agree all the same.
        add(z, 0, NO, nil, @"an edge swipe that is given up, and one at once that is not", ^{ giveUp(^{ after(0.05, ^{ goBack(EDGE, NULL); }); }); });
        if (z == ZOOM && pulls) add(z, 0, NO, @"0 3", @"a pull down that is given up", ^{ dragAndRest(CGPointMake(200.0, 300.0), CGPointMake(202.0, 340.0), 0.4, 0.3, nil, NULL); });
        add(z, 0, NO, @"0 4", @"back two pages with the menu of the button and a tap", ^{
            press(middle(7));
            after(1.3, ^{ [nav() popToRootViewControllerAnimated:YES]; tap(4, 0.15); });
        });
        if (z == SPLIT) break;
        add(z, 0, NO, @"0", @"an edge swipe, another tab at once, and back", ^{ goBack(EDGE, ^{ selectTab(1); after(1.0, ^{ selectTab(0); }); }); });
        add(z, 0, NO, @"0 4", @"an edge swipe, another tab at once, and a tap back here", ^{
            goBack(EDGE, ^{ selectTab(1); after(1.0, ^{ selectTab(0); tap(4, 0.2); }); });
        });
    }
}
static void run(int i) {
    static int again;
    if (i == caseCount) {
        say(failures ? @"PAGE_STACK_FAIL: %d of %d" : @"PAGE_STACK_PASS: %d of %d", failures, caseCount);
        exit(failures ? 1 : 0);
    }
    const Case *c = &cases[i];
    zooms = c->kind == ZOOM;
    split = c->kind == SPLIT;
    void (^act)(void) = ^{
        t0 = CACurrentMediaTime();
        taps = pops = refused = 0;
        shortSwipe = SwipeUnchecked;
        slow = c->slow;
        UIViewController *first = c->onGrid ? nil : topPage();
        c->act();
        whenStill(0, ^{
            slow = 0;
            // Retry only a missed gesture or a clean pop. A missing decision or a pop on cancellation fails.
            if (shortSwipe == SwipeNotStarted && !pops && [uikitPages() isEqualToString:@"0 3"] && same()) refused++;
            if (shortSwipe == SwipeFinished && pops == (reference ? 0 : 1) && [uikitPages() isEqualToString:@"0"] && same()) refused++;
            if (refused > 0 && again < 3) { again++; run(i); return; }
            again = 0;
            BOOL swipeOK = shortSwipe == SwipeUnchecked || (shortSwipe == SwipeCancelled && !pops);
            check(swipeOK && (!c->leaves || [uikitPages() isEqualToString:c->leaves]) && same()
                  && (topPage() != first || ![c->name containsString:@"same cover"]),
                  [NSString stringWithFormat:@"%@, %d taps%@", c->name, taps, reference ? @"" : [NSString stringWithFormat:@", %d pops", pops]]);
            // The next cover opens too.
            startAgain(^{
                if (coversOut(window()) > 0) check(NO, [c->name stringByAppendingString:@": a cover does not come back"]);
                t0 = CACurrentMediaTime();
                press(middle(5));
                whenStill(0, ^{
                    if (![uikitPages() isEqualToString:@"0 5"] || !same()) check(NO, [c->name stringByAppendingString:@": the next album"]);
                    run(i + 1);
                });
            });
        });
    };
    startAgain(^{
        if (c->onGrid) { act(); return; }
        t0 = CACurrentMediaTime();
        press(middle(3));
        whenStill(0, ^{
            if (![uikitPages() isEqualToString:@"0 3"]) check(NO, [c->name stringByAppendingString:@": the first album"]);
            act();
        });
    });
}

#if TARGET_OS_MACCATALYST
// AppKit puts the line under the title bar nowhere (NaN) for a split view that has one column, and Core Animation throws.
static void (*place)(CALayer *, SEL, CGRect);
static void placeSomewhere(CALayer *l, SEL s, CGRect r) { if (!isnan(r.origin.x) && !isnan(r.size.width)) place(l, s, r); }
#endif
/// A Mac window as an iPhone's. The width alone does not make it compact.
static void makeNarrow(void) {
#if TARGET_OS_MACCATALYST
    if (!place) {
        place = (void (*)(CALayer *, SEL, CGRect))method_setImplementation(class_getInstanceMethod(CALayer.class, @selector(setFrame:)), (IMP)placeSomewhere);
        CGRect f = window().windowScene.effectiveGeometry.systemFrame;
        f.size = CGSizeMake(420.0, 900.0);
        [window().windowScene requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesMac alloc] initWithSystemFrame:f] errorHandler:nil];
    }
#endif
    window().rootViewController.traitOverrides.horizontalSizeClass = UIUserInterfaceSizeClassCompact;
}

__attribute__((constructor)) static void boot(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *path = [d stringForKey:@"log"];
    reference = [d boolForKey:@"reference"];
    out = path ? fopen(path.UTF8String, "w") : stderr;
    t0 = CACurrentMediaTime();
    after(2.5, ^{
        window();
        isNarrow = [d boolForKey:@"narrow"];
        if (reference) usePlain();
        else if (isNarrow) makeNarrow();
        fillCases();
        after(1.0, ^{ run(0); });
    });
}
