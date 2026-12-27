// Loaded into the app of scripts/test-mac-varied-rows.sh: a transcript of 100,000 lines, each as high as its text.
// Scrolls, jumps, resizes and lets the app scroll to rows, and holds BloodKit to what NSTableView does: no row on screen
// moves unless the user or the app scrolls, a row the app scrolls to ends where the app wants it, and the row that shows is
// the row a click and VoiceOver find. With tiles every frame on the way is looked at, by the coloured square at the start
// of each line. BK_VARIED_SHOTS=DIR keeps a picture of the window at each stage.
#import <Cocoa/Cocoa.h>
#import <IOSurface/IOSurfaceRef.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <objc/runtime.h>

enum { LINES, CASTS, TABLE, GRID, NOTES, SAME };
enum { NEAREST, TOP, CENTER };
static int g_bad;
static BOOL g_tiled;

@interface NSView (BKCanvasView)
- (BOOL)isDisplayLinkPaused;
@end

static void onMain(dispatch_block_t b) { if (NSThread.isMainThread) b(); else dispatch_sync(dispatch_get_main_queue(), b); }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }
static void result(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    printf("%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(stdout);
}

static NSScrollView *findList(NSView *v) {
    if (v.hidden) return nil;
    if ([v isKindOfClass:NSScrollView.class] && ((NSScrollView *)v).documentView.frame.size.height > 900.0 && v.frame.size.width > 200.0) return (NSScrollView *)v;
    for (NSView *s in v.subviews) {
        NSScrollView *f = findList(s);
        if (f) return f;
    }
    return nil;
}
static NSWindow *window(void) { return NSApp.windows.firstObject; }
static NSScrollView *list(void) { return findList(window().contentView.superview); }
static double offsetNow(void) { return list().contentView.bounds.origin.y + list().contentInsets.top; }

/// A window that other windows cover gives its tiles away. For half a second after that they may still be missing.
static BOOL covered(void) {
    static double last = 0.0;
    if (!(window().occlusionState & NSWindowOcclusionStateVisible)) last = CACurrentMediaTime();
    return CACurrentMediaTime() - last < 0.5;
}

static NSView *find(NSView *v, NSString *cls) {
    if ([v isKindOfClass:NSClassFromString(cls)]) return v;
    for (NSView *s in v.subviews) {
        NSView *f = find(s, cls);
        if (f) return f;
    }
    return nil;
}

typedef struct { long n; double y, h; } Row; // y from the top of the list's visible part, below its insets

/// The rows a click and VoiceOver find, by the number in their label.
static NSArray<NSValue *> *rows(NSString *prefix) {
    NSScrollView *sv = list();
    NSView *canvas = find(window().contentView, @"BKCanvasView");
    NSRect vis = [sv convertRect:sv.bounds toView:nil];
    double top = NSMaxY(vis) - sv.contentInsets.top;
    NSMutableDictionary<NSNumber *, NSValue *> *out = [NSMutableDictionary dictionary];
    for (id e in canvas.accessibilityChildren) {
        if (![e respondsToSelector:NSSelectorFromString(@"bkLabel")]) continue;
        NSString *l = [e valueForKey:@"bkLabel"];
        if (![l hasPrefix:prefix]) continue;
        NSRect f = [window() convertRectFromScreen:[e accessibilityFrame]];
        // A list's row is 1 pt higher and lower than what a click finds of it, a table's is not
        double gap = [prefix isEqual:@"Show "] ? 0.0 : 1.0;
        Row r = {[l substringFromIndex:prefix.length].integerValue, top - NSMaxY(f) - gap, f.size.height + 2.0 * gap};
        out[@(r.n)] = [NSValue valueWithBytes:&r objCType:@encode(Row)];
    }
    return [out.allValues sortedArrayUsingComparator:^(NSValue *a, NSValue *b) {
        Row x, y; [a getValue:&x size:sizeof x]; [b getValue:&y size:sizeof y];
        return x.y < y.y ? NSOrderedAscending : NSOrderedDescending;
    }];
}
static Row rowOf(NSValue *v) { Row r = {-1, 0, 0}; if (v) [v getValue:&r size:sizeof r]; return r; }

/// The coloured squares in the tiles on screen, as (colour, distance of the middle from the top of the visible part).
static NSArray<NSArray<NSNumber *> *> *squares(void) {
    NSScrollView *sv = list();
    double scale = sv.window.backingScaleFactor, top = sv.contentView.bounds.origin.y + sv.contentInsets.top;
    NSMutableArray *out = [NSMutableArray array];
    NSArray *tiles = [sv.documentView.layer.sublayers sortedArrayUsingComparator:^(CALayer *a, CALayer *b) {
        return a.frame.origin.y < b.frame.origin.y ? NSOrderedAscending : NSOrderedDescending;
    }];
    int hue = -1;
    double from = 0.0, last = -1e9;
    for (CALayer *t in tiles) {
        if (t.hidden || !t.contents || CFGetTypeID((__bridge CFTypeRef)t.contents) != IOSurfaceGetTypeID() || t.frame.origin.x > 1.0) continue;
        IOSurfaceRef surf = (__bridge IOSurfaceRef)t.contents;
        IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL);
        const uint8_t *base = IOSurfaceGetBaseAddress(surf);
        size_t stride = IOSurfaceGetBytesPerRow(surf);
        for (int y = 0; y < (int)IOSurfaceGetHeight(surf); y++) {
            const uint8_t *p = base + (size_t)y * stride + (size_t)(26.0 * scale) * 4u; // the icon is 28 pt from x = 22 on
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

// Every square stays at the same place, counted from where the list was before all scrolling by the user since.
static double g_scrolled;
static int g_frames, g_moved, g_holes;
static double g_worst;
static BOOL g_watching;
static NSArray<NSArray<NSNumber *> *> *g_before;
static double g_beforeScrolled;

static void look(void) {
    if (!g_watching || !g_tiled) return;
    if (covered()) { g_before = nil; return; }
    NSArray *now = squares();
    double h = list().contentView.bounds.size.height - list().contentInsets.top;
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
        if (b[1].doubleValue > 0.0 && b[1].doubleValue < h && end > 0.0 && b[1].doubleValue - end > 200.0) { g_holes++; break; }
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
    if (g_tiled) result(m == 0 && h == 0, [NSString stringWithFormat:@"%@: looked at %d frames, in %d a line moved (by up to %.1f pt), in %d lines were missing", name, f, m, w, h]);
}

static void shot(NSString *name) {
    const char *dir = getenv("BK_VARIED_SHOTS");
    if (!dir) return;
    CGImageRef (*picture)(CGRect, uint32_t, uint32_t, uint32_t) = (CGImageRef (*)(CGRect, uint32_t, uint32_t, uint32_t))dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    onMain(^{
        CGImageRef img = picture ? picture(CGRectNull, 1u << 3, (uint32_t)window().windowNumber, 1u) : NULL; // this window alone, without its shadow
        if (!img) return;
        NSString *path = [NSString stringWithFormat:@"%s/%s-%@.png", dir, g_tiled ? "tiles" : "plain", name];
        [[[[NSBitmapImageRep alloc] initWithCGImage:img] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
        CGImageRelease(img);
    });
}

/// Scrolls as a wheel does. All rows go along.
static void by(double dy) {
    onMain(^{
        NSScrollView *sv = list();
        NSPoint p = sv.contentView.bounds.origin;
        double max = sv.documentView.frame.size.height - sv.contentView.bounds.size.height, to = fmin(fmax(p.y + dy, -sv.contentInsets.top), max);
        g_scrolled += to - p.y;
        [sv.contentView scrollToPoint:NSMakePoint(p.x, to)];
        [sv reflectScrolledClipView:sv.contentView];
    });
}
/// One event of two fingers on a trackpad. (AppKit takes no made-up events for the momentum after them.)
static void finger(double dy, NSEventPhase phase) {
    onMain(^{
        CGEventRef e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, (int32_t)-dy);
        CGEventSetIntegerValueField(e, kCGScrollWheelEventIsContinuous, 1);
        CGEventSetIntegerValueField(e, kCGScrollWheelEventScrollPhase, phase == NSEventPhaseBegan ? 1 : phase == NSEventPhaseChanged ? 2 : phase == NSEventPhaseEnded ? 4 : 0);
        [list() scrollWheel:[NSEvent eventWithCGEvent:e]];
        CFRelease(e);
    });
}
static void jump(double y) {
    onMain(^{
        NSScrollView *sv = list();
        [sv.contentView scrollToPoint:NSMakePoint(0, y)];
        [sv reflectScrolledClipView:sv.contentView];
    });
}

static void type(unsigned long long n) {
    static int again = 0;
    onMain(^{
        for (NSToolbarItem *t in window().toolbar.items) {
            if (![t isKindOfClass:NSSearchToolbarItem.class]) continue;
            NSSearchField *f = ((NSSearchToolbarItem *)t).searchField;
            again = (again + 1) % 2; // the same number twice is no news
            f.stringValue = [NSString stringWithFormat:again ? @"%llu" : @"0%llu", n];
            [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:f];
            if (f.action) [f sendAction:f.action to:f.target];
            return;
        }
        result(NO, @"no search field");
    });
}
static void tell(int what, unsigned long long row, int which, int at, BOOL animated) { type(row * 10000ull + (unsigned)what * 1000u + (animated ? 100u : 0u) + (unsigned)at * 10u + (unsigned)which); }

static void page(NSInteger row) {
    onMain(^{
        NSOutlineView *o = (NSOutlineView *)find(window().contentView, @"NSOutlineView");
        NSInteger first = [o parentForItem:[o itemAtRow:0]] || ![o isExpandable:[o itemAtRow:0]] ? 0 : 1;
        [o selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)(first + row)] byExtendingSelection:NO];
    });
    rest(0.6);
}

static void resize(double w, double h) {
    onMain(^{ NSRect f = window().frame; f.size = NSMakeSize(w, h); [window() setFrame:f display:YES]; });
}

/// Waits until nothing has moved and nothing was drawn for a while, however busy the machine is.
static void untilStill(void) {
    double last = NAN;
    for (int i = 0, same = 0; i < 100 && same < 5; i++) {
        __block double now = 0.0;
        __block BOOL still = NO;
        onMain(^{ now = offsetNow(); still = [find(window().contentView, @"BKCanvasView") isDisplayLinkPaused]; });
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
        double view = list().contentView.bounds.size.height - list().contentInsets.top, end = -1e9;
        int gaps = 0, wrong = 0;
        long last = -1;
        for (NSValue *v in rs) {
            Row r = rowOf(v);
            if (last >= 0 && (r.n != last + 1 || fabs(r.y - end) > 0.6)) gaps++;
            last = r.n;
            end = r.y + r.h;
        }
        BOOL covers = rs.count > 0 && rowOf(rs[0]).y < 60.0 && end > fmin(view, list().documentView.frame.size.height - offsetNow() - 40.0) - 1.0;
        int seen = 0;
        if (g_tiled && [prefix isEqual:@"Line "] && !covered()) {
            NSArray<NSArray<NSNumber *> *> *sq = squares();
            for (NSValue *v in rs) {
                Row r = rowOf(v);
                double mid = r.y + r.h / 2.0;
                if (mid < 30.0 || mid > view - 30.0 || r.y < 2.0 || r.y + r.h > view - 2.0) continue; // cut off
                long hue = (r.n * 7919 / 60 + r.n) % 5;
                BOOL ok = NO;
                for (NSArray<NSNumber *> *s in sq) if (fabs(s[1].doubleValue - mid) < 1.1 && s[0].longValue == hue) ok = YES;
                seen++;
                if (!ok) {
                    wrong++;
                    double near = 1e9;
                    for (NSArray<NSNumber *> *s in sq) if (s[0].longValue == hue && fabs(s[1].doubleValue - mid) < fabs(near)) near = s[1].doubleValue - mid;
                    printf("     line %ld (colour %ld) at %.1f, its square %.1f away\n", r.n, hue, mid, near);
                }
            }
        }
        BOOL awake = ![find(window().contentView, @"BKCanvasView") isDisplayLinkPaused];
        result(rs.count > 0 && gaps == 0 && wrong == 0 && covers && !awake, [NSString stringWithFormat:@"%@: %lu rows from %ld on, %d gaps%s, %d of %d not where they are drawn%s, offset %.1f of %.0f", name, rs.count, rs.count ? rowOf(rs[0]).n : -1, gaps,
            covers ? "" : ", not all of the list covered", wrong, seen, awake ? ", still drawing" : "", offsetNow(), list().documentView.frame.size.height]);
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
        // A row that is cut off at the top or the bottom says only where its other end is
        double view = list().contentView.bounds.size.height - list().contentInsets.top, a = rowOf(was[n]).y, b = rowOf(now[n]).y;
        if (a < 2.0 || b < 2.0) { a += rowOf(was[n]).h; b += rowOf(now[n]).h; if (a > view - 2.0 || b > view - 2.0) continue; }
        common++;
        if (fabs(b - (a - d)) > fabs(worst)) worst = b - (a - d);
    }
    result(common > 0 && fabs(worst) < 0.6, [NSString stringWithFormat:@"%@: %d rows still there, off by up to %.2f pt", name, common, worst]);
}

static void rowIs(NSString *name, NSString *prefix, long n, double y, double from) {
    untilStill();
    onMain(^{
        for (NSValue *v in rows(prefix)) {
            Row r = rowOf(v);
            if (r.n != n) continue;
            double view = list().contentView.bounds.size.height - list().contentInsets.top;
            double at = from == 0.0 ? r.y : from == 0.5 ? r.y + r.h / 2.0 - view / 2.0 : r.y + r.h - view;
            result(fabs(at - y) < (from == 0.5 ? 1.1 : 0.8), [NSString stringWithFormat:@"%@: row %ld at %.1f, %.1f high, off by %.1f, offset %.1f", name, n, r.y, r.h, at - y, offsetNow()]);
            return;
        }
        result(NO, [NSString stringWithFormat:@"%@: row %ld is not on screen (offset %.1f)", name, n, offsetNow()]);
    });
}

static Row row(NSString *prefix, long n) {
    for (NSValue *v in rows(prefix)) if (rowOf(v).n == n) return rowOf(v);
    return (Row){-1, 0, 0};
}
/// The middle of what `rows` measures from, `y` below the top of the list's visible part, in the window's coordinates.
static NSPoint at(double y) {
    NSRect vis = [list() convertRect:list().bounds toView:nil];
    return NSMakePoint(NSMidX(vis), NSMaxY(vis) - list().contentInsets.top - y);
}
static void mouse(NSEventType type, double y, NSEventModifierFlags mods) {
    onMain(^{
        NSEvent *e = [NSEvent mouseEventWithType:type location:at(y) modifierFlags:mods timestamp:NSProcessInfo.processInfo.systemUptime
                                    windowNumber:window().windowNumber context:nil eventNumber:0 clickCount:1 pressure:1.0];
        NSView *c = find(window().contentView, @"BKCanvasView");
        if (type == NSEventTypeLeftMouseDown) [c mouseDown:e]; else if (type == NSEventTypeLeftMouseUp) [c mouseUp:e]; else [c mouseDragged:e];
    });
    rest(0.05);
}
static void clickRow(long n, double part, NSEventModifierFlags mods) {
    __block Row r;
    onMain(^{ r = row(@"Line ", n); });
    mouse(NSEventTypeLeftMouseDown, r.y + r.h * part, mods);
    mouse(NSEventTypeLeftMouseUp, r.y + r.h * part, mods);
    rest(0.3);
}
static void keyWith(unichar c, unsigned short code, NSEventModifierFlags mods) {
    onMain(^{
        NSString *s = [NSString stringWithCharacters:&c length:1];
        NSView *v = find(window().contentView, @"BKCanvasView");
        if (window().firstResponder != v && ![window() makeFirstResponder:v]) result(NO, @"the page takes the keyboard");
        for (int up = 0; up < 2; up++) {
            NSEvent *e = [NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagFunction | mods timestamp:NSProcessInfo.processInfo.systemUptime
                                      windowNumber:window().windowNumber context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:code];
            if (up) [v keyUp:e]; else [v keyDown:e];
        }
    });
}
static void key(unichar c, unsigned short code) { keyWith(c, code, 0); }
/// The arrow keys and typing: which line is selected then, and that all of it can be seen.
static void keyGoesTo(NSString *name, long n) {
    untilStill();
    onMain(^{ result([window().subtitle isEqual:[NSString stringWithFormat:@"1 selected, first line%ld", n]], [NSString stringWithFormat:@"%@: %@", name, window().subtitle]); });
    onMain(^{
        Row r = row(@"Line ", n);
        double view = list().contentView.bounds.size.height - list().contentInsets.top;
        result(r.h > 0.0 && r.y > -0.6 && r.y + r.h < view + 0.6, [NSString stringWithFormat:@"%@: line %ld is at %.1f to %.1f of %.1f", name, n, r.y, r.y + r.h, view]);
    });
}
static void subtitleIs(NSString *name, NSString *want) { onMain(^{ result([window().subtitle isEqual:want], [NSString stringWithFormat:@"%@: %@", name, window().subtitle]); }); }

/// Stands in for AppKit's drag, which would follow the real pointer.
@interface VariedDrag : NSObject
@property (nonatomic, strong) NSPasteboard *draggingPasteboard;
@property (nonatomic, weak) NSWindow *draggingDestinationWindow;
@property (nonatomic) NSPoint draggingLocation;
@property (nonatomic) NSInteger numberOfValidItemsForDrop;
@end
@implementation VariedDrag
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationMove; }
- (id)draggingSource { return nil; }
- (NSInteger)draggingSequenceNumber { return 1; }
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)o forView:(NSView *)v classes:(NSArray<Class> *)c searchOptions:(NSDictionary *)s usingBlock:(id)b { (void)o; (void)v; (void)c; (void)s; (void)b; }
@end
/// The session AppKit would return
@interface VariedSession : NSObject
@property NSInteger draggingLeaderIndex;
@property NSDraggingFormation draggingFormation;
@property BOOL animatesToStartingPositionsOnCancelOrFail;
@end
@implementation VariedSession
@end
static NSArray<NSDraggingItem *> *g_items;
static id g_source;
static id beginDrag(id self, SEL _cmd, NSArray<NSDraggingItem *> *items, NSEvent *e, id source) { (void)self; (void)_cmd; (void)e; g_items = items; g_source = source; return [VariedSession new]; }

/// Drags line `n` to `y` and drops it there.
static void drag(NSString *name, long n, double y) {
    __block Row r;
    onMain(^{
        r = row(@"Line ", n);
        g_items = nil;
        class_replaceMethod([find(window().contentView, @"BKCanvasView") class], @selector(beginDraggingSessionWithItems:event:source:), (IMP)beginDrag, "@@:@@@");
    });
    mouse(NSEventTypeLeftMouseDown, r.y + r.h / 2.0, 0);
    for (int i = 1; i <= 6; i++) mouse(NSEventTypeLeftMouseDragged, r.y + r.h / 2.0 + i * 3.0, 0);
    rest(0.2);
    onMain(^{
        NSView *c = find(window().contentView, @"BKCanvasView");
        NSRect f = [c convertRect:g_items.firstObject.draggingFrame toView:nil];
        result(g_items.count == 1 && fabs(f.size.height + 2.0 - r.h) < 2.1, [NSString stringWithFormat:@"%@: %lu rows lifted, %.0f high, the row is %.0f", name, (unsigned long)g_items.count, f.size.height, r.h]);
        if (g_items.count == 0) return;
        VariedDrag *d = [VariedDrag new];
        d.draggingPasteboard = [NSPasteboard pasteboardWithUniqueName];
        [d.draggingPasteboard writeObjects:@[g_items.firstObject.item]];
        d.draggingDestinationWindow = window();
        d.draggingLocation = at(y);
        NSDragOperation op = [(id<NSDraggingDestination>)c draggingUpdated:(id<NSDraggingInfo>)d];
        BOOL ok = [(id<NSDraggingDestination>)c performDragOperation:(id<NSDraggingInfo>)d];
        result(op == NSDragOperationMove && ok, [NSString stringWithFormat:@"%@: dropped", name]);
        if ([g_source respondsToSelector:@selector(draggingSession:endedAtPoint:operation:)]) {
            NSDraggingSession *none = nil; // ours has none
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnonnull"
            [g_source draggingSession:none endedAtPoint:NSZeroPoint operation:NSDragOperationMove];
#pragma clang diagnostic pop
        }
        [d.draggingPasteboard releaseGlobally];
    });
    mouse(NSEventTypeLeftMouseUp, y, 0);
    rest(0.4);
}
/// The numbers of the lines on screen from line `n` on.
static void orderIs(NSString *name, long n, NSArray<NSNumber *> *want) {
    onMain(^{
        NSMutableArray *got = [NSMutableArray array];
        for (NSValue *v in rows(@"Line ")) if (rowOf(v).n == n || (got.count > 0 && got.count < want.count)) [got addObject:@(rowOf(v).n)];
        result([got isEqual:want], [NSString stringWithFormat:@"%@: %@", name, [got componentsJoinedByString:@" "]]);
    });
}

static NSArray<NSNumber *> *g_path;
static void record(double s) { // offsets on the way
    NSMutableArray *a = [NSMutableArray array];
    for (double t = 0; t < s; t += 0.008) { onMain(^{ [a addObject:@(offsetNow())]; }); rest(0.008); }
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
    result(steps >= 8 && back == 0.0, [NSString stringWithFormat:@"%@: %d steps from %.0f to %.0f, %.1f pt backwards", name, steps, first, last, back]);
}

static void run(void) {
    g_tiled = getenv("BK_TILED_SCROLL") && atoi(getenv("BK_TILED_SCROLL"));
    rest(2.0);
    __block CADisplayLink *link;
    onMain(^{
        NSView *c = window().contentView;
        link = [c displayLinkWithTarget:[VariedWatcher new] selector:@selector(frame:)];
        [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    });
    resize(1000.0, 700.0);
    sane(@"opened", @"Line ");
    shot(@"open");
    __block double h0;
    onMain(^{ h0 = list().documentView.frame.size.height; });

    watch(YES);
    for (int i = 0; i < 200; i++) { by(23.0); rest(0.009); }
    watched(@"scrolled down");
    sane(@"scrolled down", @"Line ");
    watch(YES);
    for (int i = 0; i < 205; i++) { by(-23.0); rest(0.009); }
    watched(@"back to the top");
    sane(@"back at the top", @"Line ");
    onMain(^{ result(fabs(offsetNow()) < 0.6, [NSString stringWithFormat:@"the top is the top: offset %.1f", offsetNow()]); });

    jump(1500000.0);
    sane(@"jumped to the middle", @"Line ");
    shot(@"middle");
    NSDictionary *was = places(@"Line ");
    watch(YES);
    for (int i = 0; i < 300; i++) { by(-17.0); rest(0.009); }
    watched(@"up through lines never seen");
    sane(@"up through lines never seen", @"Line ");
    watch(YES);
    for (int i = 0; i < 300; i++) { by(17.0); rest(0.009); }
    watched(@"and down again");
    rest(0.4);
    same(@"back where it was", was, 0.0);

    was = places(@"Line ");
    by(-100.0); rest(0.4);
    same(@"one step up", was, -100.0);
    was = places(@"Line ");
    for (int i = 0; i < 6; i++) { by(-60.0); rest(0.05); }
    rest(0.4);
    same(@"six steps up", was, -360.0);

    // Two fingers over lines never seen, whose heights come in on the way, and the same way back in steps
    jump(2400000.0); rest(0.4);
    was = places(@"Line ");
    finger(0, NSEventPhaseBegan);
    for (int i = 0; i < 100; i++) { finger(-35, NSEventPhaseChanged); rest(0.009); }
    finger(0, NSEventPhaseEnded);
    sane(@"two fingers up by 3500", @"Line ");
    for (int i = 0; i < 140; i++) { by(25.0); rest(0.009); }
    rest(0.4);
    same(@"two fingers up by 3500 and back", was, 0.0);
    for (int i = 0; i < 40; i++) { jump((double)((i * 7919 * 331) % 3000000)); rest(0.02); }
    sane(@"40 moves of the scroll bar", @"Line ");

    // The keys that scroll, over lines never seen
    was = places(@"Line ");
    key(NSPageDownFunctionKey, 121); rest(0.6); key(NSPageUpFunctionKey, 116); rest(0.6);
    same(@"Page Down and Page Up", was, 0.0);
    key(NSEndFunctionKey, 119); rest(0.9); sane(@"the End key", @"Line "); rowIs(@"the End key", @"Line ", 299999, -12.0, 1.0);
    key(NSHomeFunctionKey, 115); rest(0.9); sane(@"the Home key", @"Line ");
    onMain(^{ result(fabs(offsetNow()) < 0.6, [NSString stringWithFormat:@"the Home key: offset %.1f", offsetNow()]); });
    for (int i = 0; i < 3; i++) {
        // Pressed while rows never seen come in from above, whose heights the list doesn't know yet
        jump(1200000.0 + i * 77777.0); rest(0.02);
        onMain(^{ for (int k = 0; k < 6; k++) by(-120.0); key(NSEndFunctionKey, 119); });
        rest(0.9); sane(@"End while it scrolls", @"Line "); rowIs(@"End while it scrolls", @"Line ", 299999, -12.0, 1.0);
        jump(900000.0 + i * 77777.0); rest(0.3);
        key(NSEndFunctionKey, 119); rest(0.12 + i * 0.05); key(NSHomeFunctionKey, 115); rest(0.9); sane(@"Home on the way to the end", @"Line ");
        onMain(^{ result(fabs(offsetNow()) < 0.6, [NSString stringWithFormat:@"Home on the way to the end: offset %.1f", offsetNow()]); });
    }

    // The top line on screen stays there while the window changes its width
    tell(0, 18000, LINES, TOP, NO); rest(0.5);
    __block long topRow = 0; __block double topY = 0.0;
    onMain(^{ for (NSValue *v in rows(@"Line ")) { Row r = rowOf(v); if (r.y + r.h > 1.0) { topRow = r.n; topY = r.y; break; } } });
    for (int i = 0; i < 20; i++) { resize(1000.0 - i * 15.0, 700.0); rest(0.02); }
    sane(@"narrower", @"Line ");
    shot(@"narrow");
    rowIs(@"narrower", @"Line ", topRow, topY, 0.0);
    resize(1000.0, 700.0); rest(0.5);
    rowIs(@"wide again", @"Line ", topRow, topY, 0.0);

    // To a row, by its place in the list
    long f = 200000;
    tell(0, 50000, LINES, TOP, NO); rest(0.5); rowIs(@"to row 50,000, top", @"Line ", f + 50000, 0.0, 0.0); sane(@"to row 50,000", @"Line ");
    tell(0, 70001, LINES, CENTER, NO); rest(0.5); rowIs(@"to row 70,001, centre", @"Line ", f + 70001, 0.0, 0.5);
    tell(0, 70001, LINES, NEAREST, NO); rest(0.4); rowIs(@"nearest when it shows already", @"Line ", f + 70001, 0.0, 0.5);
    tell(0, 70060, LINES, NEAREST, NO); rest(0.5); rowIs(@"nearest, from above", @"Line ", f + 70060, -8.0, 1.0);
    tell(0, 70010, LINES, NEAREST, NO); rest(0.5); rowIs(@"nearest, from below", @"Line ", f + 70010, 0.0, 0.0);
    tell(0, 99999, LINES, TOP, NO); rest(0.5); sane(@"to the last row", @"Line "); rowIs(@"to the last row", @"Line ", f + 99999, -12.0, 1.0);
    tell(0, 0, LINES, NEAREST, NO); rest(0.5); onMain(^{ result(fabs(offsetNow()) < 0.6, [NSString stringWithFormat:@"to row 0: offset %.1f", offsetNow()]); });
    tell(0, 30, LINES, TOP, YES); record(0.6); smooth(@"animated, to row 30"); rowIs(@"animated, to row 30", @"Line ", f + 30, 0.0, 0.0);
    tell(0, 60, LINES, CENTER, YES); record(0.6); smooth(@"animated, to row 60"); rowIs(@"animated, to row 60", @"Line ", f + 60, 0.0, 0.5);
    tell(0, 20, LINES, NEAREST, YES); record(0.6); smooth(@"animated, back to row 20"); rowIs(@"animated, back to row 20", @"Line ", f + 20, 0.0, 0.0);
    tell(0, 90000, LINES, CENTER, YES); record(0.6); rowIs(@"animated, far", @"Line ", f + 90000, 0.0, 0.5); sane(@"animated, far", @"Line ");
    tell(1, 240000, LINES, TOP, NO); rest(0.6); rowIs(@"by id", @"Line ", 240000, 0.0, 0.0);

    // Playback: follows until the user scrolls away
    for (int i = 1; i <= 5; i++) { tell(2, 40000ull + (unsigned)i * 2u, LINES, CENTER, NO); record(0.5); }
    rowIs(@"follows", @"Line ", f + 40010, 0.0, 0.5);
    by(-300.0); rest(0.3);
    was = places(@"Line ");
    tell(2, 40012, LINES, CENTER, NO); rest(0.6);
    same(@"not pulled back after scrolling away", was, 0.0);
    onMain(^{ result([window().subtitle isEqual:@"away"], [NSString stringWithFormat:@"the app knows: %@", window().subtitle]); });
    tell(0, 40014, LINES, CENTER, YES); rest(0.7); rowIs(@"back when the app asks", @"Line ", f + 40014, 0.0, 0.5);
    tell(2, 40016, LINES, CENTER, NO); rest(0.7); rowIs(@"and follows again", @"Line ", f + 40016, 0.0, 0.5);

    // Rows come and go
    was = places(@"Line ");
    tell(3, 3, LINES, 0, NO); rest(0.5); sane(@"three lines more in front", @"Line ");
    tell(4, 3, LINES, 0, NO); rest(0.5); sane(@"and gone again", @"Line ");
    jump(2000000.0); rest(0.4);
    tell(4, 99960, LINES, 0, NO); rest(0.5); sane(@"40 lines left", @"Line ");
    tell(3, 99960, LINES, 0, NO); rest(0.5); sane(@"all lines back", @"Line ");
    onMain(^{
        double h = list().documentView.frame.size.height;
        result(h > h0 * 0.8 && h < h0 * 1.25, [NSString stringWithFormat:@"the height of all: %.0f at first, %.0f now", h0, h]);
    });

    page(CASTS); sane(@"pictures", @"Episode "); shot(@"casts");
    onMain(^{ Row r = rowOf(rows(@"Episode ").count > 3 ? rows(@"Episode ")[3] : nil); result(fabs(r.h - 52.0) < 0.1, [NSString stringWithFormat:@"a row with a picture of 44 pt is %.1f high", r.h]); });
    tell(0, 3000, CASTS, TOP, NO); rest(0.5); rowIs(@"pictures, second section", @"Episode ", 3000, 0.0, 0.0);
    page(TABLE); shot(@"table");
    tell(0, 2500, TABLE, CENTER, NO); rest(0.5); sane(@"table", @"Show ");
    onMain(^{ Row r = rowOf(rows(@"Show ").count > 3 ? rows(@"Show ")[3] : nil); result(fabs(r.h - 52.0) < 0.1, [NSString stringWithFormat:@"a table's row with a picture of 44 pt is %.1f high", r.h]); });
    tell(0, 2500, TABLE, NEAREST, NO); rest(0.3); shot(@"table-far");
    page(GRID); shot(@"grid");
    tell(0, 4000, GRID, CENTER, NO); rest(0.6); onMain(^{ result(rows(@"Tile ").count > 3, @"the grid shows tiles"); }); shot(@"grid-far");
    rowIs(@"grid", @"Tile ", 4000, 0.0, 0.5);
    tell(0, 4100, GRID, NEAREST, YES); record(0.6); smooth(@"grid, animated");
    page(NOTES); shot(@"page");
    tell(0, 200, NOTES, TOP, NO); rest(0.5); rowIs(@"in a page of blocks", @"Line ", 200, 0.0, 0.0);
    was = places(@"Line ");
    watch(NO);
    for (int i = 0; i < 40; i++) { by(-31.0); rest(0.012); }
    for (int i = 0; i < 40; i++) { by(31.0); rest(0.012); }
    rest(0.4);
    same(@"in a page of blocks, up and back", was, 0.0);
    // Rows of different heights under the pointer: a click near an edge of a high one, a range, all, and a drag
    tell(0, 60, NOTES, TOP, NO); rest(0.5);
    clickRow(63, 0.1, 0); subtitleIs(@"a click", @"1 selected, first line63");
    clickRow(63, 0.9, 0); subtitleIs(@"a click further down in it", @"1 selected, first line63");
    clickRow(66, 0.5, NSEventModifierFlagShift); subtitleIs(@"a range", @"4 selected, first line63");
    shot(@"selected");
    clickRow(62, 0.5, 0); subtitleIs(@"one again", @"1 selected, first line62");
    // The keys in a list that is one block of a page: they go over rows of any height, and the page scrolls with them
    key(NSDownArrowFunctionKey, 125); rest(0.3); keyGoesTo(@"Down", 63);
    for (int i = 0; i < 12; i++) { key(NSDownArrowFunctionKey, 125); rest(0.05); }
    rest(0.3); keyGoesTo(@"Down past the last row in sight", 75);
    for (int i = 0; i < 20; i++) { key(NSUpArrowFunctionKey, 126); rest(0.05); }
    rest(0.3); keyGoesTo(@"Up past the first one", 55);
    keyWith(NSDownArrowFunctionKey, 125, NSEventModifierFlagOption); rest(0.5); keyGoesTo(@"Option and Down", 399);
    keyWith(NSUpArrowFunctionKey, 126, NSEventModifierFlagOption); rest(0.5); keyGoesTo(@"Option and Up", 0);
    onMain(^{ [(id<NSTextInputClient>)find(window().contentView, @"BKCanvasView") insertText:@"line 250." replacementRange:NSMakeRange(NSNotFound, 0)]; });
    rest(0.5); keyGoesTo(@"typing", 250);
    __block double before;
    onMain(^{ before = offsetNow(); });
    key(NSPageDownFunctionKey, 121); rest(0.5); untilStill();
    // It scrolls by a page less the bit that AppKit keeps in sight, and the selection stays
    onMain(^{
        double by = offsetNow() - before, view = list().contentView.bounds.size.height - list().contentInsets.top;
        result(by > view * 0.8 && by <= view && [window().subtitle isEqual:@"1 selected, first line250"], [NSString stringWithFormat:@"a page down: %@, scrolled by %.1f of %.1f", window().subtitle, by, view]);
    });
    tell(0, 60, NOTES, TOP, NO); rest(0.5); clickRow(62, 0.5, 0);
    __block Row a;
    onMain(^{ a = row(@"Line ", 65); });
    drag(@"to above the middle of line 65", 62, a.y + a.h * 0.3); orderIs(@"to above the middle of line 65", 63, @[@63, @64, @62, @65]);
    onMain(^{ a = row(@"Line ", 66); });
    drag(@"to below the middle of line 66", 63, a.y + a.h * 0.7); orderIs(@"to below the middle of line 66", 64, @[@64, @62, @65, @66, @63, @67]);
    page(SAME); tell(0, 77777, SAME, CENTER, NO); rest(0.5); sane(@"rows of one height", @"Same "); rowIs(@"rows of one height", @"Same ", 77777, 0.0, 0.5);
    page(LINES); sane(@"the transcript after all that", @"Line ");
    onMain(^{ [link invalidate]; });
    printf("VARIED_ROWS_%s\n", g_bad ? "FAIL" : "PASS");
    fflush(stdout);
    _exit(g_bad ? 1 : 0);
}

__attribute__((constructor)) static void start(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ run(); });
}
