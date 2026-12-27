// Linked into the app of scripts/test-ios-tiled-jumps.sh. Moves the lists by a long way in every way an
// app can, then looks at the PIXELS of the tiles on screen: a tile that is missing, or that holds the
// card but no text, is a blank strip. Labels don't show that, because they stay right when tiles are blank.
// Then it compares them with the place of the list: they say which row a finger finds. And no more frames may come.
// `--tile-jumps-untiled` does the same without tiles, where only the last two can be looked at.
#import <UIKit/UIKit.h>
#import <IOSurface/IOSurfaceRef.h>
#import <objc/message.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"
#include "at_rest.h"

static const double kStrip = 72.0; // taller than a row, so every strip holds text
static int g_bad = 0, g_checks = 0;
static BOOL g_tiled = YES;
static __weak CADisplayLink *g_link = nil;
static uint32_t g_seenFrames = 0, g_blankFrames = 0;

/// `--tile-jumps-out DIR`, `--tile-jumps-watch SECONDS`, `--tile-jumps-iphone 1`
static NSString *argument(NSString *name) {
    NSArray<NSString *> *a = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [a indexOfObject:name];
    return (i != NSNotFound && i + 1 < a.count) ? a[i + 1] : nil;
}

static NSString *outFile(NSString *name) {
    return [(argument(@"--tile-jumps-out") ?: NSTemporaryDirectory()) stringByAppendingPathComponent:name];
}

static void say(NSString *s) {
    static FILE *f = NULL;
    if (!f) f = fopen(outFile(@"log.txt").UTF8String, "w");
    if (f) { fprintf(f, "%s\n", s.UTF8String); fflush(f); }
}

static UIWindow *mainWindow(void) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w.rootViewController) return w;
    }
    return nil;
}

static void collect(UIView *v, Class cls, NSMutableArray *out) {
    if (!v || v.hidden) return;
    if ([v isKindOfClass:cls]) [out addObject:v];
    for (UIView *s in v.subviews) collect(s, cls, out);
}

/// The list views on screen, leftmost first.
static NSArray<UIScrollView *> *lists(void) {
    NSMutableArray *all = [NSMutableArray array], *out = [NSMutableArray array];
    UIWindow *w = mainWindow();
    collect(w, NSClassFromString(@"BKIOSHostedScrollView"), all);
    for (UIScrollView *sv in all) {
        CGRect r = CGRectIntersection([sv convertRect:sv.bounds toView:w], w.bounds);
        if (!CGRectIsNull(r) && r.size.width > 80.0 && r.size.height > 200.0) [out addObject:sv];
    }
    [out sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGFloat x = [a convertPoint:CGPointZero toView:w].x, y = [b convertPoint:CGPointZero toView:w].x;
        return x < y ? NSOrderedAscending : (x > y ? NSOrderedDescending : NSOrderedSame);
    }];
    return out;
}

static id entryOf(UIScrollView *sv) {
    UIView *canvas = [sv valueForKey:@"bkCanvasView"];
    uint32_t sid = [[sv valueForKey:@"bkScrollId"] unsignedIntValue];
    return ((NSDictionary *)[canvas valueForKey:@"_hostedScrolls"])[@(sid)];
}

typedef struct { int strips, missing, blank; } Look;

/// Brightness of the tiles on screen, one byte a pixel; `has` is 0 where no tile is mounted.
static NSMutableData *grab(UIScrollView *sv, double scale, int *outW, int *outH, NSMutableData *has) {
    UIView *tc = [entryOf(sv) valueForKey:@"tileContainer"];
    int W = (int)llround(sv.bounds.size.width * scale), H = (int)llround(sv.bounds.size.height * scale);
    NSMutableData *lum = [NSMutableData dataWithLength:(NSUInteger)W * (NSUInteger)H];
    [has setLength:(NSUInteger)W * (NSUInteger)H];
    uint8_t *L = lum.mutableBytes, *M = has.mutableBytes;
    for (CALayer *t in tc.layer.sublayers) {
        if (t.hidden || !t.contents || CFGetTypeID((__bridge CFTypeRef)t.contents) != IOSurfaceGetTypeID()) continue;
        IOSurfaceRef surf = (__bridge IOSurfaceRef)t.contents;
        int tw = (int)IOSurfaceGetWidth(surf), th = (int)IOSurfaceGetHeight(surf);
        int x0 = (int)llround((t.frame.origin.x - sv.contentOffset.x) * scale);
        int y0 = (int)llround((t.frame.origin.y - sv.contentOffset.y) * scale);
        if (y0 >= H || y0 + th <= 0) continue;
        IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL);
        const uint8_t *base = IOSurfaceGetBaseAddress(surf);
        size_t stride = IOSurfaceGetBytesPerRow(surf);
        for (int y = 0; y < th; y++) {
            int dy = y + y0;
            if (dy < 0 || dy >= H) continue;
            const uint8_t *row = base + (size_t)y * stride;
            for (int x = 0; x < tw; x++) {
                int dx = x + x0;
                if (dx < 0 || dx >= W) continue;
                const uint8_t *px = row + x * 4;
                L[dy * W + dx] = (uint8_t)((px[0] + px[1] * 2 + px[2]) / 4);
                M[dy * W + dx] = 1;
            }
        }
        IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
    }
    *outW = W; *outH = H;
    return lum;
}

static double screenScale(UIView *v) { return v.traitCollection.displayScale >= 1.0 ? v.traitCollection.displayScale : 2.0; }

static Look look(UIScrollView *sv) {
    Look r = {0, 0, 0};
    double scale = screenScale(sv);
    int W = 0, H = 0;
    NSMutableData *has = [NSMutableData data];
    NSMutableData *lum = grab(sv, scale, &W, &H, has);
    const uint8_t *L = lum.bytes, *M = has.bytes;
    double off = sv.contentOffset.y;
    double first = fmax(0.0, 47.0 - off);                                     // the list starts at most 35 pt down
    double last = fmin(sv.bounds.size.height, sv.contentSize.height - 24.0 - off); // the list ends 20 pt below its last row
    int x1 = (int)(W * 0.6);
    for (double y = first; y + kStrip <= last; y += kStrip) {
        int a = (int)(y * scale), b = (int)((y + kStrip) * scale);
        uint32_t hist[256] = {0}, n = 0, gone = 0;
        for (int yy = a; yy < b; yy++) for (int x = (int)(24 * scale); x < x1; x++) {
            if (M[yy * W + x]) { hist[L[yy * W + x]]++; n++; } else gone++;
        }
        r.strips++;
        if (gone > n / 50) { r.missing++; continue; }
        int mode = 0;
        for (int i = 1; i < 256; i++) if (hist[i] > hist[mode]) mode = i;
        uint32_t ink = 0;
        for (int i = 0; i < 256; i++) if (abs(i - mode) > 80) ink += hist[i];
        if (ink < 40u) r.blank++;
    }
    return r;
}

/// Draws the tiles on screen again and says how many pixels were wrong before.
static int pixelsUnlikeFreshTiles(UIScrollView *sv, NSMutableData *beforeLum, NSMutableData *beforeHas) {
    int W = 0, H = 0, W0 = (int)llround(sv.bounds.size.width * screenScale(sv));
    NSMutableData *has = [NSMutableData data];
    NSMutableData *lum = grab(sv, screenScale(sv), &W, &H, has);
    if (W != W0 || lum.length != beforeLum.length) return -1;
    const uint8_t *a = beforeLum.bytes, *b = lum.bytes, *ma = beforeHas.bytes, *mb = has.bytes;
    int n = 0;
    for (NSUInteger i = 0; i < lum.length; i++) if (ma[i] != mb[i] || abs((int)a[i] - (int)b[i]) > 24) n++;
    return n;
}

static void onMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }

#ifdef TILE_SECTIONS // tiled-sections/harness.m has its own list, and its own way through it
static int wrongRows(UIScrollView *sv);
static void run(void);
#else
/// Counts the rows on screen that a finger would miss or take for another one: it finds what the app last drew.
static int wrongRows(UIScrollView *sv) {
    BKIOSCanvasView *canvas = [sv valueForKey:@"bkCanvasView"];
    if ([[canvas valueForKey:@"_tileHitAxStale"] boolValue]) return -1; // nothing would put them right before a touch
    double rowH = 0.0, start = 0.0;
    NSMutableDictionary<NSNumber *, NSNumber *> *at = [NSMutableDictionary dictionary];
    for (UIAccessibilityElement *el in canvas.accessibilityElements) {
        int n = -1;
        if (![el isKindOfClass:UIAccessibilityElement.class] || sscanf(el.accessibilityLabel.UTF8String ?: "", "Row number %d", &n) != 1) continue;
        at[@(n)] = @(CGRectGetMinY(el.accessibilityFrameInContainerSpace));
        rowH = CGRectGetHeight(el.accessibilityFrameInContainerSpace);
        start = [sv convertPoint:CGPointMake(0, CGRectGetMinY(el.accessibilityFrameInContainerSpace)) fromView:canvas].y - n * rowH;
    }
    if (rowH < 1.0) return -2;
    if (fabs(start) > 1.0 && fabs(start - 35.0) > 1.0) return -3; // right below the bar, or a section's gap under it
    start = start > 17.0 ? 35.0 : 0.0;
    double top = [canvas convertPoint:CGPointMake(0, start) fromView:sv].y;
    int wrong = 0;
    double seenTop = sv.adjustedContentInset.top, seenEnd = sv.bounds.size.height - sv.adjustedContentInset.bottom;
    double end = sv.contentSize.height - 19.0 - sv.contentOffset.y; // the list ends 20 pt below its last row
    for (int n = (int)fmax(0.0, ceil((sv.contentOffset.y + seenTop - start) / rowH)); ; n++) {
        double y = start + n * rowH - sv.contentOffset.y;
        if (y + rowH > fmin(seenEnd, end)) break;
        if (!at[@(n)] || fabs(at[@(n)].doubleValue - (top + n * rowH)) > 1.0) wrong++;
    }
    return wrong;
}
#endif

static void savePicture(NSString *name) {
    UIWindow *w = mainWindow();
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:w.bounds.size];
    NSData *png = [r PNGDataWithActions:^(UIGraphicsImageRendererContext *c) {
        (void)c;
        [w drawViewHierarchyInRect:w.bounds afterScreenUpdates:NO];
    }];
    [png writeToFile:outFile([name stringByAppendingString:@".png"]) atomically:YES];
}

static void settle(void) {
    NSString *moves = until_at_rest(mainWindow);
    if (moves) say([NSString stringWithFormat:@"note: after half a minute %@ still moves", moves]);
}

typedef struct { Look tiles; int rows; BOOL awake; } Stand;

static void check(NSString *name) {
    settle();
    NSMutableArray<UIScrollView *> *ls = [NSMutableArray array];
    NSMutableArray<NSMutableData *> *stood = [NSMutableArray array], *had = [NSMutableArray array];
    NSMutableArray<NSValue *> *stands = [NSMutableArray array];
    onMain(^{
        [ls addObjectsFromArray:lists()];
        if (ls.count == 0) { g_bad++; say([NSString stringWithFormat:@"BAD  %@: no list on screen", name]); }
        for (UIScrollView *sv in ls) {
            BKIOSCanvasView *canvas = [sv valueForKey:@"bkCanvasView"];
            Stand s = { look(sv), wrongRows(sv), ![([canvas valueForKey:@"_masterCanvas"] ?: canvas) isDisplayLinkPaused] };
            if (!g_tiled) s.tiles.missing = s.tiles.blank = 0;
            int W, H;
            NSMutableData *has = [NSMutableData data];
            [stood addObject:grab(sv, screenScale(sv), &W, &H, has)];
            [had addObject:has];
            [stands addObject:[NSValue valueWithBytes:&s objCType:@encode(Stand)]];
            if (s.tiles.missing + s.tiles.blank + s.rows != 0 || [name isEqualToString:@"status bar tap (1)"]) savePicture(name);
        }
        // Not before all of them have been looked at: drawing one list may draw the others.
        for (UIScrollView *sv in ls) {
            [[entryOf(sv) valueForKey:@"tilePool"] performSelector:@selector(invalidateAll)];
            ((void (*)(id, SEL, BOOL))objc_msgSend)([sv valueForKey:@"bkCanvasView"], NSSelectorFromString(@"requestDisplayLinkWake:"), YES);
        }
    });
    settle();
    onMain(^{
        for (NSUInteger i = 0; i < ls.count; i++) {
            Stand s;
            [stands[i] getValue:&s size:sizeof s];
            int wrong = g_tiled ? pixelsUnlikeFreshTiles(ls[i], stood[i], had[i]) : 0;
            BOOL ok = s.tiles.strips > 0 && s.tiles.missing == 0 && s.tiles.blank == 0 && wrong == 0 && s.rows == 0 && !s.awake;
            g_checks++;
            if (!ok) g_bad++;
            say([NSString stringWithFormat:@"%@ %@: offset=%.0f strips=%d no_tile=%d no_text=%d wrong_pixels=%d wrong_rows=%d%@ frames_blank_on_the_way=%u/%u",
                 ok ? @"ok  " : @"BAD ", name, ls[i].contentOffset.y, s.tiles.strips, s.tiles.missing, s.tiles.blank, wrong, s.rows,
                 s.awake ? @" still_drawing" : @"", g_blankFrames, g_seenFrames]);
        }
        g_seenFrames = g_blankFrames = 0;
    });
}

@interface TileJumpWatcher : NSObject
@end
@implementation TileJumpWatcher
- (void)frame:(CADisplayLink *)l {
    (void)l;
    BOOL bad = NO;
    if (!g_tiled) return;
    for (UIScrollView *sv in lists()) { Look r = look(sv); if (r.missing + r.blank > 0) bad = YES; }
    g_seenFrames++;
    if (bad) g_blankFrames++;
}
@end
static TileJumpWatcher *g_watcher;

static UIScrollView *list(NSUInteger i) { NSArray *l = lists(); return i < l.count ? l[i] : l.lastObject; }

/// Moves like a hard flick that slows down: `pt` points in the first frame, a little less in each one after.
static void flick(NSUInteger i, double pt) {
    double v = pt;
    while (fabs(v) > 0.6) {
        onMain(^{
            UIScrollView *sv = list(i);
            double top = -sv.adjustedContentInset.top, end = sv.contentSize.height - sv.bounds.size.height;
            sv.contentOffset = CGPointMake(sv.contentOffset.x, fmin(fmax(sv.contentOffset.y + v, top), end));
        });
        rest(0.008);
        v *= 0.96;
    }
    onMain(^{
        UIScrollView *sv = list(i);
        [sv.delegate scrollViewDidEndDecelerating:sv];
    });
}

static void jump(NSUInteger i, double y, BOOL animated) {
    onMain(^{
        UIScrollView *sv = list(i);
        [sv setContentOffset:CGPointMake(sv.contentOffset.x, y) animated:animated];
        if (!animated) [sv.delegate scrollViewDidEndDecelerating:sv];
    });
}

/// Moves by the same small step in every frame, as a slow finger does.
static void crawl(NSUInteger i, double pt, int steps) {
    for (int k = 0; k < steps; k++) {
        onMain(^{
            UIScrollView *sv = list(i);
            sv.contentOffset = CGPointMake(sv.contentOffset.x, fmax(-sv.adjustedContentInset.top, sv.contentOffset.y + pt));
        });
        rest(0.008);
    }
    onMain(^{ [list(i).delegate scrollViewDidEndDecelerating:list(i)]; });
}

static double endOf(NSUInteger i) {
    __block double e = 0;
    onMain(^{ UIScrollView *sv = list(i); e = sv.contentSize.height - sv.bounds.size.height + sv.adjustedContentInset.bottom; });
    return e;
}

static void mustBeAtTheTop(NSUInteger i) {
    onMain(^{
        UIScrollView *sv = list(i);
        if (sv.contentOffset.y > -sv.adjustedContentInset.top + 12.0) {
            g_checks++; g_bad++;
            say([NSString stringWithFormat:@"BAD  the list did not reach the top (offset %.0f)", sv.contentOffset.y]);
        }
    });
}

/// What a tap on the status bar does: UIKit's own path, with both of its delegate calls.
static void statusBarTap(NSUInteger i) {
    onMain(^{
        UIScrollView *sv = list(i);
        SEL s = NSSelectorFromString(@"_scrollToTopIfPossible:");
        if ([sv respondsToSelector:s]) ((void (*)(id, SEL, BOOL))objc_msgSend)(sv, s, YES);
        else [sv setContentOffset:CGPointMake(sv.contentOffset.x, -sv.adjustedContentInset.top) animated:YES];
    });
    settle();
    mustBeAtTheTop(i);
}

static void find(UIViewController *vc, Class cls, NSMutableArray *out) {
    if (!vc) return;
    if ([vc isKindOfClass:cls]) [out addObject:vc];
    for (UIViewController *c in vc.childViewControllers) find(c, cls, out);
}

static id controller(Class cls) {
    NSMutableArray *a = [NSMutableArray array];
    find(mainWindow().rootViewController, cls, a);
    for (UIViewController *v in a) if (v.viewIfLoaded.window) return v;
    return a.firstObject;
}

static void tab(NSUInteger i) {
    onMain(^{
        UITabBarController *t = controller(UITabBarController.class);
        if (!t) { g_bad++; say(@"BAD  no tab bar"); return; }
        t.selectedIndex = i;
        [t.delegate tabBarController:t didSelectViewController:t.selectedViewController];
    });
    settle();
}

static void search(NSString *text) {
    onMain(^{
        UINavigationController *n = controller(UINavigationController.class);
        UISearchController *sc = n.topViewController.navigationItem.searchController;
        if (!sc) { g_bad++; say(@"BAD  no search field"); return; }
        sc.searchBar.text = text;
        [sc.searchResultsUpdater updateSearchResultsForSearchController:sc];
    });
    settle();
}

static void press(NSString *title) {
    onMain(^{
        UINavigationController *n = controller(UINavigationController.class);
        for (UIBarButtonItem *b in n.topViewController.navigationItem.rightBarButtonItems) {
            NSString *t = b.accessibilityLabel ?: b.title;
            if (b.primaryAction && [(t ?: b.primaryAction.title) isEqualToString:title]) { [b.primaryAction performWithSender:nil target:nil]; return; }
        }
        g_bad++; say([NSString stringWithFormat:@"BAD  no %@ button", title]);
    });
    settle();
}

/// Leaves 40 rows, or brings all of them back.
static void fewer(void) {
    onMain(^{ [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationSignificantTimeChangeNotification object:UIApplication.sharedApplication]; });
    settle();
}

static void toBackground(BOOL away) {
    onMain(^{
        UIView *v = [list(0) valueForKey:@"bkCanvasView"];
        id canvas = [v valueForKey:@"_masterCanvas"] ?: v;
        for (NSString *s in away ? @[@"onAppDidEnterBackground:"] : @[@"onAppWillEnterForeground:", @"onAppDidBecomeActive:"])
            ((void (*)(id, SEL, id))objc_msgSend)(canvas, NSSelectorFromString(s), nil);
    });
    settle();
}

static void back(void) {
    onMain(^{ UINavigationController *n = controller(UINavigationController.class); [n popViewControllerAnimated:YES]; });
    settle();
}

static CGSize windowSize(void) {
    __block CGSize s;
    onMain(^{ s = mainWindow().bounds.size; });
    return s;
}
/// Waits for the window server or the simulator to change the window's size first.
static void settleInNewSize(CGSize was) {
    for (int i = 0; i < 300 && CGSizeEqualToSize(windowSize(), was); i++) rest(0.01);
    settle();
}

#if TARGET_OS_MACCATALYST
static BOOL g_iPhone;
static CGFloat threeTimes(id self, SEL cmd) { (void)self; (void)cmd; return 3.0; }

/// Gives the Mac window the size, scale, size classes and safe areas of an iPhone 17. Main thread.
static void setIPhone(BOOL sideways) {
    UIWindow *w = mainWindow();
    UIWindowScene *sc = w.windowScene;
    CGRect f = sc.effectiveGeometry.systemFrame;
    double shrunk = f.size.width / w.bounds.size.width; // an iPad window on a Mac is drawn at 77 %
    f.size = sideways ? CGSizeMake(874.0 * shrunk, 402.0 * shrunk) : CGSizeMake(402.0 * shrunk, 874.0 * shrunk);
    sc.sizeRestrictions.minimumSize = CGSizeMake(100, 100);
    [sc requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesMac alloc] initWithSystemFrame:f]
                                errorHandler:^(NSError *e) { say([NSString stringWithFormat:@"note: %@", e.localizedDescription]); }];
    id<UIMutableTraits> t = sc.traitOverrides;
    t.displayScale = 3.0;
    t.userInterfaceIdiom = UIUserInterfaceIdiomPhone;
    t.horizontalSizeClass = UIUserInterfaceSizeClassCompact;
    t.verticalSizeClass = sideways ? UIUserInterfaceSizeClassCompact : UIUserInterfaceSizeClassRegular;
    UIEdgeInsets want = sideways ? UIEdgeInsetsMake(0, 62, 20, 62) : UIEdgeInsetsMake(62, 0, 34, 0), has = w.safeAreaInsets;
    w.rootViewController.additionalSafeAreaInsets = UIEdgeInsetsMake(want.top - has.top, want.left - has.left, want.bottom - has.bottom, want.right - has.right);
}
static void beAnIPhone(BOOL sideways) {
    CGSize was = windowSize();
    onMain(^{
        g_iPhone = YES;
        for (NSString *n in @[@"scale", @"nativeScale"]) rest_replace(UIScreen.class, n, (IMP)threeTimes);
        setIPhone(sideways);
    });
    settleInNewSize(was);
    onMain(^{
        UIScrollView *sv = lists().firstObject;
        say([NSString stringWithFormat:@"note: window %@, list insets %@, scale %.0f", NSStringFromCGSize(mainWindow().bounds.size),
             NSStringFromUIEdgeInsets(sv.adjustedContentInset), screenScale(sv)]);
    });
}
#endif

/// Turns an iPhone or iPad; makes a Mac window another size.
static void turn(BOOL sideways) {
    CGSize was = windowSize();
    onMain(^{
        UIWindowScene *sc = mainWindow().windowScene;
#if TARGET_OS_MACCATALYST
        if (g_iPhone) { setIPhone(sideways); return; }
        CGRect f = sc.effectiveGeometry.systemFrame;
        f.size = sideways ? CGSizeMake(1240, 640) : CGSizeMake(820, 900);
        id p = [[UIWindowSceneGeometryPreferencesMac alloc] initWithSystemFrame:f];
#else
        id p = [[UIWindowSceneGeometryPreferencesIOS alloc]
            initWithInterfaceOrientations:sideways ? UIInterfaceOrientationMaskLandscapeRight : UIInterfaceOrientationMaskPortrait];
#endif
        [sc requestGeometryUpdateWithPreferences:p errorHandler:^(NSError *e) { say([NSString stringWithFormat:@"note: %@", e.localizedDescription]); }];
    });
    settleInNewSize(was);
}

__attribute__((weak)) extern uint32_t bk_native_scroll_peek(uint64_t, uint32_t, uint32_t, double *, double *, float *);

/// Looking where a list stands must leave "refresh pulled" and "scrolled to top" for the code that acts on them.
static void checkSignals(void) {
    onMain(^{
        if (!bk_native_scroll_peek) { say(@"note: this BloodKit has no bk_native_scroll_peek"); return; }
        UIScrollView *sv = list(0);
        BKIOSCanvasView *canvas = [sv valueForKey:@"bkCanvasView"];
        id e = entryOf(sv);
        [e setValue:@YES forKey:@"dirtyRefreshTriggered"];
        [e setValue:@YES forKey:@"dirtyScrolledToTop"];
        double y = 0, top = 0; float v = 0;
        uint32_t sid = [[sv valueForKey:@"bkScrollId"] unsignedIntValue];
        uint32_t found = bk_native_scroll_peek(canvas.bkHandle, canvas.bkSurfaceId, sid, &y, &top, &v);
        BOOL ok = found && fabs(top - sv.contentOffset.y) < 0.01 &&
            [[e valueForKey:@"dirtyRefreshTriggered"] boolValue] && [[e valueForKey:@"dirtyScrolledToTop"] boolValue];
        [e setValue:@NO forKey:@"dirtyRefreshTriggered"];
        [e setValue:@NO forKey:@"dirtyScrolledToTop"];
        g_checks++;
        if (!ok) g_bad++;
        say([NSString stringWithFormat:@"%@ one-shot signals survive a look: found=%u top=%.0f", ok ? @"ok  " : @"BAD ", found, top]);
    });
}

#if TARGET_OS_MACCATALYST
/// Tells the app that a keyboard `height` tall came up over a focused field, or that it went. No keyboard is shown.
static void keyboard(double height) {
    onMain(^{
        UIWindow *w = mainWindow();
        BKIOSCanvasView *root = rest_root_canvas(w);
        CGRect f = CGRectMake(0, w.bounds.size.height - height, w.bounds.size.width, height);
        SEL s = NSSelectorFromString(height > 0 ? @"onKeyboardWillChangeFrame:" : @"onKeyboardWillHide:");
        NSNotification *n = [NSNotification notificationWithName:UIKeyboardWillChangeFrameNotification object:nil userInfo:
            @{ UIKeyboardAnimationDurationUserInfoKey: @0.25, UIKeyboardFrameEndUserInfoKey: [NSValue valueWithCGRect:f] }];
        BOOL was = [[root valueForKey:@"_wantsKeyboard"] boolValue];
        [root setValue:@YES forKey:@"_wantsKeyboard"];
        ((void (*)(id, SEL, id))objc_msgSend)(root, s, n);
        [root setValue:@(was) forKey:@"_wantsKeyboard"];
    });
    settle();
}
/// The last row must be able to stand right above whatever covers the bottom of the list.
static void checkBottomInset(NSString *name, double want) {
    onMain(^{
        double has = list(0).adjustedContentInset.bottom;
        BOOL ok = fabs(has - want) < 1.0;
        g_checks++;
        if (!ok) g_bad++;
        say([NSString stringWithFormat:@"%@ %@: room below the list=%.0f, wanted %.0f", ok ? @"ok  " : @"BAD ", name, has, want]);
    });
}
#endif

// Both tests have to finish the last look, including waiting for the lists
// to come to rest, before the launcher can collect the result and quit.
static void watchAndFinish(void) {
    int seconds = argument(@"--tile-jumps-watch").intValue;
    if (seconds > 0) {
        double end = NSProcessInfo.processInfo.systemUptime + seconds;
        double left = seconds;
        do {
            @autoreleasepool {
                rest(fmin(2.0, left));
                check(@"watching");
            }
            left = end - NSProcessInfo.processInfo.systemUptime;
        } while (left > 0.0);
    }
    say([NSString stringWithFormat:@"TILE_JUMPS_%@%@: %d of %d checks bad",
         seconds > 0 ? @"WATCH_" : @"", g_bad ? @"FAIL" : @"PASS", g_bad, g_checks]);
    exit(g_bad ? 1 : 0);
}

#ifndef TILE_SECTIONS
static void run(void) {
    onMain(^{ rest_start(); });
    settle();
#if TARGET_OS_MACCATALYST
    if (argument(@"--tile-jumps-iphone")) beAnIPhone(NO);
#endif
    onMain(^{
        g_watcher = [TileJumpWatcher new];
        CADisplayLink *l = [CADisplayLink displayLinkWithTarget:g_watcher selector:@selector(frame:)];
        [l addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        g_link = l;
    });
    check(@"launch");
    checkSignals();
    for (int k = 0; k < 3; k++) {
        for (int j = 0; j < 4; j++) flick(0, 140.0 + 40.0 * k);
        check([NSString stringWithFormat:@"after 4 flicks (%d)", k + 1]);
        if (k == 1) jump(0, 400000.0, NO);
        if (k == 2) jump(0, 3000000.0, NO);
        settle();
        statusBarTap(0);
        check([NSString stringWithFormat:@"status bar tap (%d)", k + 1]);
    }
    jump(0, 2000000.0, NO); settle(); check(@"jump to the middle");
    jump(0, 2600000.0, YES); settle(); check(@"animated scroll to a row");
    jump(0, -60.0, YES); settle(); check(@"animated scroll to near the top");
    jump(0, endOf(0), NO); settle(); check(@"jump to the end");
#if TARGET_OS_MACCATALYST
    if (g_iPhone) {
        __block double bars;
        onMain(^{ bars = list(0).adjustedContentInset.bottom; });
        keyboard(336.0); checkBottomInset(@"keyboard up", 336.0);
        jump(0, endOf(0), NO); check(@"the end above the keyboard");
        keyboard(0.0); checkBottomInset(@"keyboard gone", bars);
    }
#endif
    jump(0, 0.0, NO); settle(); check(@"jump to the top");
    jump(0, 2000000.0, NO); settle(); search(@"abc"); check(@"search shortens the list far down");
    search(@""); check(@"search cleared");
    jump(0, 3000000.0, NO); settle(); search(@"nothing"); search(@"abc"); check(@"no rows, then a few, from far down");
    search(@""); jump(0, 2000000.0, NO); settle(); press(@"Top"); mustBeAtTheTop(0); check(@"the app scrolls to the top");
    jump(0, 1200.0, NO); settle(); crawl(0, -6.0, 250); check(@"slowly up through the large title");
    crawl(0, 4.0, 100); check(@"slowly down through the large title");
    jump(0, 1500000.0, NO); settle(); tab(1); tab(0); check(@"other tab and back, far down");
    jump(0, 1500400.0, NO); settle(); press(@"Open"); check(@"pushed page"); back(); check(@"back from the page, far down");
    fewer(); check(@"shorter far down");
    fewer(); jump(0, 1500000.0, NO); settle(); tab(1); fewer(); tab(0); check(@"back on a tab that got shorter");
    fewer(); jump(0, 1500000.0, NO); settle(); press(@"Open"); fewer(); back(); check(@"back on a page that got shorter");
    fewer(); jump(0, 1500000.0, NO); settle(); press(@"Sheet"); fewer(); press(@"Sheet"); check(@"shorter under a sheet");
    fewer(); jump(0, 1500000.0, NO); settle(); toBackground(YES); toBackground(NO); check(@"back from the background");
    toBackground(YES); fewer(); toBackground(NO); check(@"shorter in the background");
    fewer(); jump(0, 1500000.0, NO); settle();
    turn(YES); check(@"turned while far down");
    turn(NO); check(@"turned back while far down");
    statusBarTap(0); check(@"status bar tap after turning");
    tab(2); check(@"split");
    for (NSUInteger i = 0; i < 2; i++) { jump(i, 900000.0, NO); settle(); }
    check(@"both split lists far down");
    turn(YES); check(@"split turned far down");
    fewer(); check(@"both split lists shorter");
    fewer(); for (NSUInteger i = 0; i < 2; i++) { jump(i, 900000.0, NO); settle(); }
    for (NSUInteger i = 0; i < 2; i++) statusBarTap(i);
    check(@"both split lists at the top");
    watchAndFinish();
}
#endif

#if TARGET_OS_MACCATALYST
static UIUserInterfaceIdiom aPhone(id self, SEL cmd) { (void)self; (void)cmd; return UIUserInterfaceIdiomPhone; }
#endif

__attribute__((constructor)) static void start(void) {
    g_tiled = ![NSProcessInfo.processInfo.arguments containsObject:@"--tile-jumps-untiled"];
    bk_tiled_scroll_set_enabled(g_tiled);
#if TARGET_OS_MACCATALYST
    // The app asks once, before it opens a window. An iPhone gets taller tiles than an iPad.
    if (argument(@"--tile-jumps-iphone")) rest_replace(UIDevice.class, @"userInterfaceIdiom", (IMP)aPhone);
#endif
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ run(); });
}
