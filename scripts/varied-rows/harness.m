// Linked into the app of scripts/test-ios-varied-rows.sh: a transcript of 100,000 lines, each as high as its text. Does on
// iOS what mac_harness.m does on the Mac, and holds BloodKit to what UITableView does: no line on screen moves unless the
// finger or the app scrolls, and a row the app scrolls to ends where the app wants it. With tiles every frame on the way is
// looked at, by the coloured square at the start of each line.
// `--tile-jumps-out DIR` is where the log and the pictures go, `--tile-jumps-untiled` does it without tiles.
#import <UIKit/UIKit.h>
#import <IOSurface/IOSurfaceRef.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

enum { LINES, CASTS, TABLE, GRID, NOTES, SAME };
enum { NEAREST, TOP, CENTER };
static int g_bad, g_checks;
static BOOL g_tiled = YES;

static NSString *outFile(NSString *name) {
    NSArray<NSString *> *a = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [a indexOfObject:@"--tile-jumps-out"];
    return [(i != NSNotFound && i + 1 < a.count ? a[i + 1] : NSTemporaryDirectory()) stringByAppendingPathComponent:name];
}
static void say(NSString *s) {
    static FILE *f = NULL;
    if (!f) f = fopen(outFile(@"log.txt").UTF8String, "w");
    if (f) { fprintf(f, "%s\n", s.UTF8String); fflush(f); }
}
static void result(BOOL ok, NSString *what) {
    g_checks++;
    if (!ok) g_bad++;
    say([NSString stringWithFormat:@"%@ %@", ok ? @"ok  " : @"BAD ", what]);
}
static void onMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }

static UIWindow *window(void) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w.rootViewController) return w;
    }
    return nil;
}
static UIScrollView *findList(UIView *v) {
    if (v.hidden) return nil;
    if ([v isKindOfClass:NSClassFromString(@"BKIOSHostedScrollView")] && ((UIScrollView *)v).contentSize.height > 900.0) {
        CGRect r = CGRectIntersection([v convertRect:v.bounds toView:nil], v.window.bounds);
        if (!CGRectIsNull(r) && r.size.width > 200.0 && r.size.height > 200.0) return (UIScrollView *)v;
    }
    for (UIView *s in v.subviews) {
        UIScrollView *f = findList(s);
        if (f) return f;
    }
    return nil;
}
static UIScrollView *list(void) { return findList(window()); }
static double topInset(void) { return list().adjustedContentInset.top; }
/// Height of what the bars leave of the list
static double viewH(void) { UIScrollView *sv = list(); return sv.bounds.size.height - sv.adjustedContentInset.top - sv.adjustedContentInset.bottom; }

typedef struct { long n; double x, y, h; } Row; // y from the bottom edge of the bar above the list

/// The rows a finger and VoiceOver find, by the number in their label.
static NSArray<NSValue *> *rows(NSString *prefix) {
    UIScrollView *sv = list();
    UIView *canvas = [sv valueForKey:@"bkCanvasView"];
    NSMutableDictionary<NSNumber *, NSValue *> *out = [NSMutableDictionary dictionary];
    for (UIAccessibilityElement *el in canvas.accessibilityElements) {
        if (![el isKindOfClass:UIAccessibilityElement.class] || ![el.accessibilityLabel hasPrefix:prefix]) continue;
        CGRect f = [sv convertRect:el.accessibilityFrameInContainerSpace fromView:canvas];
        Row r = {[el.accessibilityLabel substringFromIndex:prefix.length].integerValue, f.origin.x, f.origin.y - sv.contentOffset.y - topInset(), f.size.height};
        out[@(r.n)] = [NSValue valueWithBytes:&r objCType:@encode(Row)];
    }
    return [out.allValues sortedArrayUsingComparator:^(NSValue *a, NSValue *b) {
        Row x, y; [a getValue:&x size:sizeof x]; [b getValue:&y size:sizeof y];
        return x.y < y.y ? NSOrderedAscending : NSOrderedDescending;
    }];
}
static Row rowOf(NSValue *v) { Row r = {-1, 0, 0, 0}; if (v) [v getValue:&r size:sizeof r]; return r; }

/// The coloured squares in the tiles on screen, as (colour, distance of the middle from the bar above).
static NSArray<NSArray<NSNumber *> *> *squares(void) {
    UIScrollView *sv = list();
    double scale = sv.traitCollection.displayScale, top = sv.contentOffset.y + topInset(), x0 = 0.0;
    uint32_t sid = [[sv valueForKey:@"bkScrollId"] unsignedIntValue];
    UIView *tc = [((NSDictionary *)[[sv valueForKey:@"bkCanvasView"] valueForKey:@"_hostedScrolls"])[@(sid)] valueForKey:@"tileContainer"];
    static double cardX = -1.0;
    if (cardX < 0.0) { NSArray *r = rows(@"Line "); if (r.count) cardX = rowOf(r[0]).x; }
    x0 = cardX + 24.0; // the square is 30 pt from 20 on
    NSMutableArray *out = [NSMutableArray array];
    NSArray *tiles = [tc.layer.sublayers sortedArrayUsingComparator:^(CALayer *a, CALayer *b) {
        return a.frame.origin.y < b.frame.origin.y ? NSOrderedAscending : NSOrderedDescending;
    }];
    int hue = -1;
    double from = 0.0, last = -1e9;
    for (CALayer *t in tiles) {
        if (t.hidden || !t.contents || CFGetTypeID((__bridge CFTypeRef)t.contents) != IOSurfaceGetTypeID()) continue;
        if (t.frame.origin.x > x0 || CGRectGetMaxX(t.frame) <= x0) continue;
        IOSurfaceRef surf = (__bridge IOSurfaceRef)t.contents;
        IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL);
        const uint8_t *base = IOSurfaceGetBaseAddress(surf);
        size_t stride = IOSurfaceGetBytesPerRow(surf);
        for (int y = 0; y < (int)IOSurfaceGetHeight(surf); y++) {
            const uint8_t *p = base + (size_t)y * stride + (size_t)((x0 - t.frame.origin.x) * scale) * 4u;
            int b = p[0], g = p[1], r = p[2], hi = MAX(r, MAX(g, b)), lo = MIN(r, MIN(g, b));
            int c = hi - lo < 90 ? -1 : (b == hi ? (r > 120 ? 4 : 2) : g == hi ? 1 : g > 110 ? 3 : 0);
            double at = t.frame.origin.y + y / scale;
            if (c != hue || at - last > 1.0 / scale + 0.01) {
                if (hue >= 0 && last - from > 20.0) [out addObject:@[@(hue), @((from + last) / 2.0 - top)]];
                hue = c;
                from = at;
            }
            last = at;
        }
        IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
    }
    if (hue >= 0 && last - from > 20.0) [out addObject:@[@(hue), @((from + last) / 2.0 - top)]];
    return out;
}

// Every square stays at the same place, counted from where the list was before all scrolling by the finger since.
static double g_scrolled, g_worst, g_beforeScrolled;
static int g_frames, g_moved, g_holes;
static BOOL g_watching;
static NSArray<NSArray<NSNumber *> *> *g_before;

static void look(void) {
    if (!g_watching || !g_tiled) return;
    NSArray *now = squares();
    double h = viewH();
    if (g_before) {
        double d = g_scrolled - g_beforeScrolled;
        for (NSArray<NSNumber *> *a in g_before) {
            double want = a[1].doubleValue - d, best = 1e9;
            if (want < 30.0 || want > h - 30.0 || a[1].doubleValue < 30.0 || a[1].doubleValue > h - 30.0) continue;
            for (NSArray<NSNumber *> *b in now) if ([b[0] isEqual:a[0]] && fabs(b[1].doubleValue - want) < fabs(best)) best = b[1].doubleValue - want;
            if (fabs(best) > 0.6) { g_moved++; if (fabs(best) < 1e8 && fabs(best) > fabs(g_worst)) g_worst = best; break; }
        }
    }
    double end = 0.0;
    for (NSArray<NSNumber *> *b in now) {
        if (b[1].doubleValue > 0.0 && b[1].doubleValue < h && end > 0.0 && b[1].doubleValue - end > 420.0) { g_holes++; break; }
        end = b[1].doubleValue;
    }
    if (now.count == 0) g_holes++;
    g_frames++;
    g_before = now;
    g_beforeScrolled = g_scrolled;
}
@interface VariedWatcher : NSObject
@end
@implementation VariedWatcher
- (void)frame:(CADisplayLink *)l { (void)l; look(); }
@end
static void watch(BOOL on) { onMain(^{ g_watching = on; g_before = nil; g_frames = g_moved = g_holes = 0; g_worst = 0.0; }); }
static void watched(NSString *name) {
    __block int f, m, h; __block double w;
    onMain(^{ f = g_frames; m = g_moved; h = g_holes; w = g_worst; });
    watch(NO);
    if (g_tiled) result(f > 10 && m == 0 && h == 0, [NSString stringWithFormat:@"%@: looked at %d frames, in %d a line moved (by up to %.1f pt), in %d lines were missing", name, f, m, w, h]);
}

static void shot(NSString *name) {
    onMain(^{
        UIWindow *w = window();
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:w.bounds.size];
        [[r PNGDataWithActions:^(UIGraphicsImageRendererContext *c) {
            (void)c;
            [w drawViewHierarchyInRect:w.bounds afterScreenUpdates:NO];
        }] writeToFile:outFile([name stringByAppendingString:@".png"]) atomically:YES];
    });
}

/// Scrolls as a finger does. All rows go along.
static void by(double dy) {
    onMain(^{
        UIScrollView *sv = list();
        double max = sv.contentSize.height - sv.bounds.size.height + sv.adjustedContentInset.bottom, was = sv.contentOffset.y;
        double to = fmin(fmax(was + dy, -topInset()), max);
        g_scrolled += to - was;
        sv.contentOffset = CGPointMake(sv.contentOffset.x, to);
    });
}
static void stop(void) { onMain(^{ [list().delegate scrollViewDidEndDecelerating:list()]; }); rest(0.4); }
static void jump(double y) { onMain(^{ list().contentOffset = CGPointMake(0, y); }); stop(); }

static void find(UIViewController *vc, Class cls, NSMutableArray *out) {
    if (!vc) return;
    if ([vc isKindOfClass:cls]) [out addObject:vc];
    for (UIViewController *c in vc.childViewControllers) find(c, cls, out);
}
static id controller(Class cls) {
    NSMutableArray *a = [NSMutableArray array];
    find(window().rootViewController, cls, a);
    for (UIViewController *v in a) if (v.viewIfLoaded.window) return v;
    return a.firstObject;
}

/// Tells the app what to do, through its search field (see app.blood).
static void tell(int what, unsigned long long row, int which, int at, BOOL animated) {
    static int again = 0;
    unsigned long long n = row * 10000ull + (unsigned)what * 1000u + (animated ? 100u : 0u) + (unsigned)at * 10u + (unsigned)which;
    onMain(^{
        UINavigationController *nav = controller(UINavigationController.class);
        UISearchController *sc = nav.topViewController.navigationItem.searchController;
        if (!sc) { result(NO, @"no search field"); return; }
        again = (again + 1) % 2; // the same number twice is no news
        sc.searchBar.text = [NSString stringWithFormat:again ? @"%llu" : @"0%llu", n];
        [sc.searchResultsUpdater updateSearchResultsForSearchController:sc];
    });
}
static void tab(NSUInteger i) {
    onMain(^{
        UITabBarController *t = controller(UITabBarController.class);
        if (!t) { result(NO, @"no tab bar"); return; }
        t.selectedIndex = i;
        [t.delegate tabBarController:t didSelectViewController:t.selectedViewController];
    });
    rest(1.0);
}

static BOOL resting(void) {
    UIView *canvas = [list() valueForKey:@"bkCanvasView"];
    return [(BKIOSCanvasView *)([canvas valueForKey:@"_masterCanvas"] ?: canvas) isDisplayLinkPaused];
}
/// Waits until nothing has moved and nothing was drawn for a while, however busy the machine is.
static void untilStill(void) {
    double last = NAN;
    for (int i = 0, same = 0; i < 100 && same < 5; i++) {
        __block double now = 0.0;
        __block BOOL still = NO;
        onMain(^{ now = list().contentOffset.y; still = resting(); });
        same = now == last && still ? same + 1 : 0;
        last = now;
        rest(0.05);
    }
}

/// At rest: rows follow each other without a gap, nothing is drawn any more, and with tiles each square is in its row.
static void sane(NSString *name, NSString *prefix) {
    untilStill();
    onMain(^{
        NSArray *rs = rows(prefix);
        UIScrollView *sv = list();
        double view = viewH(), end = -1e9, bottom = sv.contentSize.height - sv.contentOffset.y - topInset() - 290.0; // the page goes on below its last row
        int gaps = 0, wrong = 0, seen = 0;
        long last = -1;
        for (NSValue *v in rs) {
            Row r = rowOf(v);
            if (last >= 0 && (r.n != last + 1 || fabs(r.y - end) > 0.6)) gaps++;
            last = r.n;
            end = r.y + r.h;
        }
        BOOL covers = rs.count > 0 && rowOf(rs[0]).y < 80.0 && end > fmin(view, bottom) - 1.0;
        if (g_tiled && [prefix isEqual:@"Line "]) {
            NSArray<NSArray<NSNumber *> *> *sq = squares();
            for (NSValue *v in rs) {
                Row r = rowOf(v);
                double mid = r.y + r.h / 2.0;
                if (mid < 30.0 || mid > view - 30.0) continue;
                long hue = (r.n * 7919 / 60 + r.n) % 5;
                BOOL ok = NO;
                for (NSArray<NSNumber *> *s in sq) if (fabs(s[1].doubleValue - mid) < 1.1 && s[0].longValue == hue) ok = YES;
                seen++;
                if (!ok) wrong++;
            }
        }
        UIView *canvas = [sv valueForKey:@"bkCanvasView"];
        BOOL awake = ![(BKIOSCanvasView *)([canvas valueForKey:@"_masterCanvas"] ?: canvas) isDisplayLinkPaused];
        result(rs.count > 0 && gaps == 0 && wrong == 0 && covers && !awake, [NSString stringWithFormat:@"%@: %lu rows from %ld on, %d gaps%s, %d of %d not where they are drawn%s, offset %.1f of %.0f", name, (unsigned long)rs.count, rs.count ? rowOf(rs[0]).n : -1, gaps,
            covers ? "" : ", not all of the list covered", wrong, seen, awake ? ", still drawing" : "", sv.contentOffset.y, sv.contentSize.height]);
    });
}
static NSDictionary<NSNumber *, NSValue *> *places(NSString *prefix) {
    __block NSMutableDictionary *d = [NSMutableDictionary dictionary];
    onMain(^{ for (NSValue *v in rows(prefix)) d[@(rowOf(v).n)] = v; });
    return d;
}
/// Compares where rows are now with where they were `d` points of scrolling ago.
static void same(NSString *name, NSDictionary<NSNumber *, NSValue *> *was, double d) {
    untilStill();
    NSDictionary *now = places(@"Line ");
    int common = 0;
    double worst = 0.0;
    for (NSNumber *n in was) {
        if (!now[n]) continue;
        common++;
        double off = rowOf(now[n]).y - rowOf(was[n]).y + d;
        if (fabs(off) > fabs(worst)) worst = off;
    }
    result(common > 0 && fabs(worst) < 0.6, [NSString stringWithFormat:@"%@: %d rows still there, off by up to %.2f pt", name, common, worst]);
}
/// `from` 0: the row's top is `y` below the bar, 0.5: its middle is `y` below that of the list, 1: its end `y` below the list's.
static void rowIs(NSString *name, NSString *prefix, long n, double y, double from) {
    untilStill();
    onMain(^{
        for (NSValue *v in rows(prefix)) {
            Row r = rowOf(v);
            if (r.n != n) continue;
            double view = viewH();
            double at = from == 0.0 ? r.y : from == 0.5 ? r.y + r.h / 2.0 - view / 2.0 : r.y + r.h - view;
            result(fabs(at - y) < 1.1, [NSString stringWithFormat:@"%@: row %ld at %.1f, %.1f high, off by %.1f, offset %.1f", name, n, r.y, r.h, at - y, list().contentOffset.y]);
            return;
        }
        result(NO, [NSString stringWithFormat:@"%@: row %ld is not on screen (offset %.1f)", name, n, list().contentOffset.y]);
    });
}
static NSArray<NSNumber *> *g_path;
static void record(double s) {
    NSMutableArray *a = [NSMutableArray array];
    for (double t = 0; t < s; t += 0.008) { onMain(^{ CALayer *p = list().layer.presentationLayer; [a addObject:@(p ? p.bounds.origin.y : list().contentOffset.y)]; }); rest(0.008); }
    g_path = a;
}
/// The way of an animated scroll: always onwards, in more than a few steps.
static void smooth(NSString *name) {
    double first = g_path.firstObject.doubleValue, last = g_path.lastObject.doubleValue, back = 0.0;
    int steps = 0;
    for (NSUInteger i = 1; i < g_path.count; i++) {
        double d = (g_path[i].doubleValue - g_path[i - 1].doubleValue) * (last > first ? 1.0 : -1.0);
        if (d < -0.6) back = fmin(back, d);
        if (d > 0.4) steps++;
    }
    result(steps >= 5 && back == 0.0, [NSString stringWithFormat:@"%@: %d steps from %.0f to %.0f, %.1f pt backwards", name, steps, first, last, back]);
}

static void resize(double w, double h) {
    onMain(^{
        UIWindowScene *sc = window().windowScene;
#if TARGET_OS_MACCATALYST
        sc.sizeRestrictions.minimumSize = CGSizeMake(320, 480);
        CGRect f = sc.effectiveGeometry.systemFrame;
        f.size = CGSizeMake(w, h);
        id p = [[UIWindowSceneGeometryPreferencesMac alloc] initWithSystemFrame:f];
#else
        id p = [[UIWindowSceneGeometryPreferencesIOS alloc]
            initWithInterfaceOrientations:w > h ? UIInterfaceOrientationMaskLandscapeRight : UIInterfaceOrientationMaskPortrait];
#endif
        [sc requestGeometryUpdateWithPreferences:p errorHandler:^(NSError *e) { say([NSString stringWithFormat:@"note: %@", e.localizedDescription]); }];
    });
    rest(1.5);
}

/// Text as large as Settings > Accessibility makes it: every font the app asks for comes in this size. The Mac has no such
/// setting, so this stands in for it.
static double g_textScale = 1.0;
static UIFont *(*g_preferredFont)(id, SEL, UIFontTextStyle);
static UIFont *preferredFont(id self, SEL _cmd, UIFontTextStyle style) {
    UIFont *f = g_preferredFont(self, _cmd, style);
    return g_textScale == 1.0 ? f : [f fontWithSize:round(f.pointSize * g_textScale)];
}
static void textSize(double scale) {
    onMain(^{
        if (!g_preferredFont) g_preferredFont = (void *)method_setImplementation(class_getClassMethod(UIFont.class, @selector(preferredFontForTextStyle:)), (IMP)preferredFont);
        g_textScale = scale;
        [NSNotificationCenter.defaultCenter postNotificationName:UIContentSizeCategoryDidChangeNotification object:UIApplication.sharedApplication];
    });
    rest(1.0);
}

static long topLine(double *y) {
    __block long n = -1; __block double at = 0.0;
    onMain(^{ for (NSValue *v in rows(@"Line ")) { Row r = rowOf(v); if (r.y + r.h > 1.0) { n = r.n; at = r.y; break; } } });
    *y = at;
    return n;
}

/// Stands in for a finger that holds a row.
@interface VariedFinger : NSObject
@property (nonatomic) CGPoint at; // in the window
@end
@implementation VariedFinger
- (id)localDragSession { return self; }
- (CGPoint)locationInView:(UIView *)v { return [v convertPoint:self.at fromView:nil]; }
@end
@interface VariedDropItem : NSObject
@property (nonatomic, strong) UIDragItem *dragItem;
@property (nonatomic, strong) NSIndexPath *sourceIndexPath;
@end
@implementation VariedDropItem
@end
@interface VariedDrop : NSObject
@property (nonatomic, strong) NSArray *items;
@property (nonatomic, strong) NSIndexPath *destinationIndexPath;
@property (nonatomic, strong) VariedFinger *session;
@end
@implementation VariedDrop
- (id)dropItem:(UIDragItem *)item toItemAtIndexPath:(NSIndexPath *)ip { (void)item; (void)ip; return nil; }
@end

static UICollectionView *cells(void) {
    NSMutableArray<UIView *> *todo = [NSMutableArray arrayWithObject:list()];
    while (todo.count > 0) {
        UIView *v = todo.firstObject;
        [todo removeObjectAtIndex:0];
        if ([v isKindOfClass:UICollectionView.class]) return (UICollectionView *)v;
        [todo addObjectsFromArray:v.subviews];
    }
    return nil;
}
/// The page's row `n` in UIKit's cells, or nil.
static NSIndexPath *cellOfRow(uint32_t n) {
    UICollectionView *cv = cells();
    for (NSInteger s = 0; s < cv.numberOfSections; s++) for (NSInteger i = 0; i < [cv numberOfItemsInSection:s]; i++) {
        NSIndexPath *ip = [NSIndexPath indexPathForItem:i inSection:s];
        if ([[[cv cellForItemAtIndexPath:ip] valueForKeyPath:@"bkRow.rowIndex"] unsignedIntValue] == n && [cv cellForItemAtIndexPath:ip]) return ip;
    }
    return nil;
}
/// UIKit's cells are where the lines are, and as high.
static void cellsFit(NSString *name) {
    onMain(^{
        int seen = 0, wrong = 0;
        for (NSValue *v in rows(@"Line ")) {
            Row r = rowOf(v);
            NSIndexPath *ip = cellOfRow((uint32_t)r.n);
            if (!ip) continue;
            UICollectionViewCell *c = [cells() cellForItemAtIndexPath:ip];
            CGRect f = [c convertRect:c.bounds toView:list()];
            seen++;
            if (fabs(f.origin.y - list().contentOffset.y - topInset() - r.y) > 1.1 || fabs(f.size.height - r.h) > 1.1) {
                wrong++;
                say([NSString stringWithFormat:@"     row %ld at %.1f, %.1f high, its cell at %.1f, %.1f high", r.n, r.y, r.h, f.origin.y - list().contentOffset.y - topInset(), f.size.height]);
            }
        }
        result(seen > 4 && wrong == 0, [NSString stringWithFormat:@"%@: %d of %d cells are not where their row is", name, wrong, seen]);
    });
}
/// Holds a line, takes it down to the edge of the screen, where the page scrolls, and drops it on a line that came in there.
static void dragARow(void) {
    jump(3000.0); // this page has no search field on a phone
    __block Row r = {0};
    onMain(^{
        for (NSValue *v in rows(@"Line ")) if (rowOf(v).y > 40.0) { r = rowOf(v); break; }
        // As a finger does: UIKit's cells are laid out when one comes near
        (void)[list() hitTest:CGPointMake(180.0, list().contentOffset.y + topInset() + r.y + r.h / 2.0) withEvent:nil];
        [cells() layoutIfNeeded];
    });
    cellsFit(@"before a drag");
    VariedFinger *finger = [VariedFinger new];
    __block UIDragItem *held;
    __block double from;
    onMain(^{
        UICollectionView *cv = cells();
        NSIndexPath *ip = cellOfRow((uint32_t)r.n);
        finger.at = [list() convertPoint:CGPointMake(180.0, list().contentOffset.y + topInset() + r.y + r.h / 2.0) toView:nil];
        if (ip) held = [cv.dragDelegate collectionView:cv itemsForBeginningDragSession:(id<UIDragSession>)finger atIndexPath:ip].firstObject;
        result(held != nil, @"a line can be lifted");
        if (!held) return;
        [cv.dragDelegate collectionView:cv dragSessionWillBegin:(id<UIDragSession>)finger];
        from = list().contentOffset.y;
        finger.at = [list() convertPoint:CGPointMake(180.0, CGRectGetMaxY(list().bounds) - list().adjustedContentInset.bottom - 6.0) toView:nil];
    });
    if (!held) return;
    rest(1.2);
    onMain(^{ finger.at = [list() convertPoint:CGPointMake(180.0, CGRectGetMidY(list().bounds)) toView:nil]; });
    rest(0.4);
    onMain(^{ result(list().contentOffset.y > from + 200.0, [NSString stringWithFormat:@"held at the edge, the page scrolled by %.0f", list().contentOffset.y - from]); });
    cellsFit(@"in the middle of a drag");
    __block long onto = 0;
    onMain(^{
        for (NSValue *v in rows(@"Line ")) { Row x = rowOf(v); if (x.y > viewH() * 0.4 && cellOfRow((uint32_t)x.n)) { onto = x.n; finger.at = [list() convertPoint:CGPointMake(180.0, list().contentOffset.y + topInset() + x.y + x.h / 2.0) toView:nil]; break; } }
        VariedDropItem *item = [VariedDropItem new];
        item.dragItem = held;
        item.sourceIndexPath = cellOfRow((uint32_t)r.n);
        VariedDrop *drop = [VariedDrop new];
        drop.items = @[item];
        drop.session = finger;
        drop.destinationIndexPath = cellOfRow((uint32_t)onto);
        [cells().dropDelegate collectionView:cells() performDropWithCoordinator:(id<UICollectionViewDropCoordinator>)drop];
        [cells().dragDelegate collectionView:cells() dragSessionDidEnd:(id<UIDragSession>)finger];
    });
    rest(1.0);
    onMain(^{
        long before = -1;
        BOOL there = NO;
        for (NSValue *v in rows(@"Line ")) { long n = rowOf(v).n; if (n == r.n && before == onto) there = YES; before = n; }
        result(there, [NSString stringWithFormat:@"dropped on line %ld, line %ld comes after it", onto, r.n]);
    });
}

static void run(void) {
    rest(1.5);
    resize(420.0, 860.0);
    __block CADisplayLink *link;
    onMain(^{
        link = [CADisplayLink displayLinkWithTarget:[VariedWatcher new] selector:@selector(frame:)];
        [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        say([NSString stringWithFormat:@"window %@, insets %@", NSStringFromCGSize(window().bounds.size), NSStringFromUIEdgeInsets(list().adjustedContentInset)]);
    });
    sane(@"opened", @"Line ");
    shot(@"open");
    __block double h0;
    onMain(^{ h0 = list().contentSize.height; });
    watch(YES);
    for (int i = 0; i < 200; i++) { by(23.0); rest(0.009); }
    watched(@"scrolled down");
    stop(); sane(@"scrolled down", @"Line ");
    watch(YES);
    for (int i = 0; i < 230; i++) { by(-23.0); rest(0.009); }
    watched(@"back to the top");
    stop(); sane(@"back at the top", @"Line ");
    onMain(^{ Row r = rowOf(rows(@"Line ").firstObject); result(r.n == 200000 && fabs(list().contentOffset.y + topInset()) < 0.6, [NSString stringWithFormat:@"the top is the top: line %ld, offset %.1f", r.n, list().contentOffset.y]); });

    jump(1500000.0);
    sane(@"jumped to the middle", @"Line ");
    shot(@"middle");
    NSDictionary *was = places(@"Line ");
    watch(YES);
    for (int i = 0; i < 300; i++) { by(-17.0); rest(0.009); }
    watched(@"up through lines never seen");
    stop(); sane(@"up through lines never seen", @"Line ");
    watch(YES);
    for (int i = 0; i < 300; i++) { by(17.0); rest(0.009); }
    watched(@"and down again");
    stop(); same(@"back where it was", was, 0.0);
    for (int i = 0; i < 30; i++) { onMain(^{ list().contentOffset = CGPointMake(0, (double)((i * 7919 * 331) % 3000000)); }); rest(0.02); }
    stop(); sane(@"30 long jumps", @"Line ");

    // To a row
    long f = 200000;
    tell(0, 50000, LINES, TOP, NO); rest(0.6); rowIs(@"to row 50,000, top", @"Line ", f + 50000, 0.0, 0.0); sane(@"to row 50,000", @"Line ");
    tell(0, 70001, LINES, CENTER, NO); rest(0.6); rowIs(@"to row 70,001, centre", @"Line ", f + 70001, 0.0, 0.5);
    tell(0, 70001, LINES, NEAREST, NO); rest(0.6); rowIs(@"nearest when it shows already", @"Line ", f + 70001, 0.0, 0.5);
    tell(0, 70060, LINES, NEAREST, NO); rest(0.6); rowIs(@"nearest, from above", @"Line ", f + 70060, 0.0, 1.0);
    tell(0, 70010, LINES, NEAREST, NO); rest(0.6); rowIs(@"nearest, from below", @"Line ", f + 70010, 0.0, 0.0);
    tell(0, 99999, LINES, TOP, NO); rest(0.6); sane(@"to the last row", @"Line ");
    onMain(^{ Row r = rowOf(rows(@"Line ").lastObject); double left = viewH() - r.y - r.h; result(r.n == f + 99999 && left > -1.0 && left < 70.0, [NSString stringWithFormat:@"to the last row: line %ld ends %.1f above the bar", r.n, left]); });
    tell(0, 30, LINES, TOP, NO); rest(0.6); rowIs(@"to row 30", @"Line ", f + 30, 0.0, 0.0);
    tell(0, 60, LINES, CENTER, YES); record(0.9); smooth(@"animated, to row 60"); rowIs(@"animated, to row 60", @"Line ", f + 60, 0.0, 0.5);
    tell(0, 45, LINES, NEAREST, YES); record(0.9); smooth(@"animated, back to row 45"); rowIs(@"animated, back to row 45", @"Line ", f + 45, 0.0, 0.0);
    tell(0, 90000, LINES, CENTER, YES); rest(1.4); rowIs(@"animated, far", @"Line ", f + 90000, 0.0, 0.5); sane(@"animated, far", @"Line ");
    tell(1, 240000, LINES, TOP, NO); rest(0.8); rowIs(@"by id", @"Line ", 240000, 0.0, 0.0);

    // Playback: follows until the user scrolls away
    for (int i = 1; i <= 4; i++) { tell(2, 40000ull + (unsigned)i * 2u, LINES, CENTER, NO); rest(0.9); }
    rowIs(@"follows", @"Line ", f + 40008, 0.0, 0.5);
    by(-300.0); stop();
    was = places(@"Line ");
    tell(2, 40010, LINES, CENTER, NO); rest(0.9);
    same(@"not pulled back after scrolling away", was, 0.0);
    tell(0, 40012, LINES, CENTER, YES); rest(1.0); rowIs(@"back when the app asks", @"Line ", f + 40012, 0.0, 0.5);
    tell(2, 40014, LINES, CENTER, NO); rest(1.0); rowIs(@"and follows again", @"Line ", f + 40014, 0.0, 0.5);

    // The top line stays there at another width and with larger text
    tell(0, 18000, LINES, TOP, NO); rest(0.6);
    double y0, y1;
    long top = topLine(&y0);
    resize(620.0, 860.0); sane(@"wider", @"Line ");
    long now = topLine(&y1);
    result(now == top && fabs(y1 - y0) < 1.1, [NSString stringWithFormat:@"wider: line %ld at %.1f, was line %ld at %.1f", now, y1, top, y0]);
    resize(420.0, 860.0); sane(@"narrow again", @"Line ");
    now = topLine(&y1);
    result(now == top && fabs(y1 - y0) < 1.1, [NSString stringWithFormat:@"narrow again: line %ld at %.1f", now, y1]);
    textSize(1.94); sane(@"accessibility text", @"Line "); shot(@"large-text");
    now = topLine(&y1);
    result(now == top && fabs(y1 - y0) < 1.1, [NSString stringWithFormat:@"accessibility text: line %ld at %.1f", now, y1]);
    onMain(^{ result(rows(@"Line ").count < 7, [NSString stringWithFormat:@"accessibility text: only %lu lines are built", (unsigned long)rows(@"Line ").count]); });
    textSize(1.0); sane(@"usual text again", @"Line ");

    // A tap on the status bar, from far down
    onMain(^{
        SEL s = NSSelectorFromString(@"_scrollToTopIfPossible:");
        if ([list() respondsToSelector:s]) ((void (*)(id, SEL, BOOL))objc_msgSend)(list(), s, YES);
    });
    rest(1.6);
    sane(@"status bar tap", @"Line ");
    onMain(^{ Row r = rowOf(rows(@"Line ").firstObject); result(r.n == f, [NSString stringWithFormat:@"status bar tap: line %ld first", r.n]); });
    // Rows come and go
    tell(3, 3, LINES, 0, NO); rest(0.5); sane(@"three lines more in front", @"Line ");
    jump(2000000.0);
    tell(4, 99963, LINES, 0, NO); rest(0.8); sane(@"40 lines left", @"Line ");
    tell(3, 99960, LINES, 0, NO); rest(0.8); sane(@"all lines back", @"Line ");
    onMain(^{ double h = list().contentSize.height; result(h > h0 * 0.8 && h < h0 * 1.25, [NSString stringWithFormat:@"the height of all: %.0f at first, %.0f now", h0, h]); });

    tab(CASTS); sane(@"pictures", @"Episode "); shot(@"casts");
    onMain(^{ Row r = rowOf(rows(@"Episode ").count > 3 ? rows(@"Episode ")[3] : nil); result(fabs(r.h - 74.0) < 0.6, [NSString stringWithFormat:@"a row with a picture of 44 pt is %.1f high", r.h]); });
    tell(0, 3000, CASTS, TOP, NO); rest(0.6); rowIs(@"pictures, second section", @"Episode ", 3000, 0.0, 0.0);
    tab(GRID);
    tell(0, 3000, GRID, CENTER, NO); rest(0.8); // from here on the title is small
    tell(0, 4000, GRID, CENTER, NO); rest(0.8); shot(@"grid-far");
    rowIs(@"grid", @"Tile ", 4000, 0.0, 0.5);
    tab(NOTES);
    dragARow();
    onMain(^{ [link invalidate]; });
    say([NSString stringWithFormat:@"TILE_JUMPS_%@: %d of %d checks bad", g_bad ? @"FAIL" : @"PASS", g_bad, g_checks]);
    exit(g_bad ? 1 : 0);
}

__attribute__((constructor)) static void start(void) {
    g_tiled = ![NSProcessInfo.processInfo.arguments containsObject:@"--tile-jumps-untiled"];
    bk_tiled_scroll_set_enabled(g_tiled);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ run(); });
}
