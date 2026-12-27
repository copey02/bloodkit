// Linked into the app of scripts/test-ios-tiled-jumps.sh --delete: deletes rows of a sectioned list the way a swipe does, and
// follows everything below them in every frame. Rows, headers and footers have to go up once, by the height the page loses,
// without a step back, and nothing the page shows at its new place already may be seen before the picture of it gets there.
// `--tile-jumps-out DIR` is where the log goes, `--tile-jumps-untiled` does it without tiles.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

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
    if ([v isKindOfClass:NSClassFromString(@"BKIOSHostedScrollView")]) return (UIScrollView *)v;
    for (UIView *s in v.subviews) { UIScrollView *f = findList(s); if (f) return f; }
    return nil;
}
static UIScrollView *list(void) { return findList(window()); }
static UICollectionView *cells(void) { return [list() valueForKey:@"bkSwipeCollectionView"]; }
static id host(void) { return cells().delegate; }

/// Where the page has each row, from the top of its content.
static NSDictionary<NSString *, NSValue *> *rows(void) {
    UIScrollView *sv = list();
    UIView *canvas = [sv valueForKey:@"bkCanvasView"];
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (UIAccessibilityElement *el in canvas.accessibilityElements) {
        if (![el isKindOfClass:UIAccessibilityElement.class] || ![el.accessibilityLabel hasPrefix:@"Row "]) continue;
        NSString *name = [[el.accessibilityLabel componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@",\n"]] firstObject];
        out[name] = [NSValue valueWithCGRect:[sv convertRect:el.accessibilityFrameInContainerSpace fromView:canvas]];
    }
    return out;
}

// What moves while a row closes: the cells below it, and the pictures of headers and footers.
static NSMutableArray<NSDictionary<NSString *, NSNumber *> *> *g_frames;
static NSMutableArray<UIView *> *g_heads, *g_strips;
static void look(void) {
    id h = host();
    if (!h || ![[h valueForKey:@"_closingDelete"] boolValue]) return;
    NSMutableDictionary *now = [NSMutableDictionary dictionary];
    for (UIView *v in (NSArray *)[h valueForKey:@"_deleteBackingViews"]) {
        BOOL head = [v isKindOfClass:UIImageView.class];
        NSMutableArray *to = head ? g_heads : g_strips;
        if (![to containsObject:v]) [to addObject:v];
        if (!head) continue;
        unsigned long i = [g_heads indexOfObject:v];
        CALayer *l = v.layer.presentationLayer ?: v.layer;
        now[[NSString stringWithFormat:@"head %lu", i]] = @(l.frame.origin.y);
        now[[NSString stringWithFormat:@"faint %lu", i]] = @(l.opacity);
    }
    for (UICollectionViewCell *c in cells().visibleCells) {
        CALayer *l = c.layer.presentationLayer ?: c.layer;
        now[[NSString stringWithFormat:@"cell %p", c]] = @(l.frame.origin.y + cells().frame.origin.y);
    }
    [g_frames addObject:now];
}
@interface DeleteWatcher : NSObject
@end
@implementation DeleteWatcher
- (void)frame:(CADisplayLink *)l { (void)l; look(); }
@end

static BOOL settled(void) {
    __block BOOL still = NO;
    onMain(^{ still = ![[host() valueForKey:@"_closingDelete"] boolValue] && ![[host() valueForKey:@"_heldRowIds"] count]; });
    return still;
}

/// Whether another row of its section is on the page: rows are named "Row section/number".
static BOOL hasNeighbours(NSDictionary<NSString *, NSValue *> *all, NSString *name) {
    NSString *section = [name substringToIndex:[name rangeOfString:@"/"].location + 1];
    for (NSString *n in all) if ([n hasPrefix:section] && ![n isEqualToString:name]) return YES;
    return NO;
}

/// Deletes the row `name`, with the page scrolled to its top or to its `end`.
static void removeRow(NSString *name, BOOL end) {
    onMain(^{
        UIScrollView *sv = list();
        double last = fmax(-sv.adjustedContentInset.top, sv.contentSize.height + sv.adjustedContentInset.bottom - sv.bounds.size.height);
        sv.contentOffset = CGPointMake(0, end ? last : -sv.adjustedContentInset.top);
        [sv.delegate scrollViewDidEndDecelerating:sv];
    });
    rest(0.6);
    __block NSDictionary<NSString *, NSValue *> *before = nil;
    __block NSMutableDictionary<NSString *, NSString *> *cellOf = [NSMutableDictionary dictionary]; // row -> its cell
    __block BOOL pressed = NO;
    __block double offset = 0.0;
    onMain(^{
        g_frames = [NSMutableArray array]; g_heads = [NSMutableArray array]; g_strips = [NSMutableArray array];
        before = rows();
        offset = list().contentOffset.y;
        ((void (*)(id, SEL))objc_msgSend)(host(), NSSelectorFromString(@"layOutRowsForTouch"));
        [cells() layoutIfNeeded];
        CGRect row = [before[name] CGRectValue];
        for (NSString *n in before) {
            CGRect f = [before[n] CGRectValue];
            for (UICollectionViewCell *c in cells().visibleCells) if (fabs(c.frame.origin.y + cells().frame.origin.y - f.origin.y) < 1.0) cellOf[n] = [NSString stringWithFormat:@"cell %p", c];
        }
        for (UICollectionViewCell *c in cells().visibleCells) {
            if (!before[name] || fabs(c.frame.origin.y + cells().frame.origin.y - row.origin.y) > 1.0) continue;
            UISwipeActionsConfiguration *cfg = ((id (*)(id, SEL, id, BOOL))objc_msgSend)(host(), NSSelectorFromString(@"swipeConfigurationForIndexPath:leading:"), [cells() indexPathForCell:c], NO);
            UIContextualAction *a = cfg.actions.firstObject;
            if (!a) break;
            a.handler(a, c, ^(BOOL done) { (void)done; });
            pressed = YES;
            break;
        }
    });
    if (!pressed) { result(NO, [NSString stringWithFormat:@"%@: no row to delete", name]); return; }
    rest(1.2);
    for (int i = 0; i < 60 && !settled(); i++) rest(0.05);
    __block NSDictionary<NSString *, NSValue *> *after = nil;
    onMain(^{ after = rows(); });
    double gone = CGRectGetHeight([before[name] CGRectValue]), top = CGRectGetMinY([before[name] CGRectValue]), up = 0.0;
    int below = 0, uneven = 0;
    for (NSString *n in after) {
        if (!before[n] || CGRectGetMinY([before[n] CGRectValue]) <= top) continue;
        double d = CGRectGetMinY([before[n] CGRectValue]) - CGRectGetMinY([after[n] CGRectValue]);
        if (below++ == 0) up = d; else if (fabs(d - up) > 0.6) uneven++;
    }
    result(!after[name] && settled() && uneven == 0 && (below == 0 || up > gone - 0.6),
           [NSString stringWithFormat:@"%@%@: %.1f high, %d rows below it move up by %.1f, %d of them by another way", name, end ? @", at the end" : @"", gone, below, up, uneven]);
    // Each thing on its way: from where it was to where the page has it, never back
    __block int back = 0, far = 0, seen = 0, frames = 0, faded = 0;
    onMain(^{
        NSMutableDictionary<NSString *, NSNumber *> *at = [NSMutableDictionary dictionary], *from = [NSMutableDictionary dictionary];
        for (NSDictionary<NSString *, NSNumber *> *f in g_frames) {
            frames++;
            for (NSString *k in f) {
                if (at[k] && f[k].doubleValue > at[k].doubleValue + 0.6) back++;
                if (!from[k]) from[k] = f[k];
                at[k] = f[k];
            }
        }
        for (NSString *n in after) {
            NSString *c = cellOf[n];
            if (!before[n] || !c || !at[c] || CGRectGetMinY([before[n] CGRectValue]) <= top) continue;
            seen++;
            if (fabs(from[c].doubleValue - CGRectGetMinY([before[n] CGRectValue])) > 30.0 || fabs(at[c].doubleValue - CGRectGetMinY([after[n] CGRectValue])) > 1.5) far++;
        }
        for (NSUInteger i = 0; i < g_heads.count; i++) {
            NSString *k = [NSString stringWithFormat:@"head %lu", (unsigned long)i];
            seen++;
            // The header of a section that goes with its last row stays and fades, as in UIKit's own lists.
            if (at[[NSString stringWithFormat:@"faint %lu", (unsigned long)i]].doubleValue < 0.1 && fabs(from[k].doubleValue - at[k].doubleValue) < 0.6) { faded++; continue; }
            if (below > 0 && fabs(from[k].doubleValue - at[k].doubleValue - up) > 30.0) far++;
        }
    });
    BOOL alone = !hasNeighbours(before, name);
    result(frames > 5 && back == 0 && far == 0 && faded == (alone ? 1 : 0), [NSString stringWithFormat:@"%@: %d frames, %d parts on their way (%lu pictures of headers and footers, %d fade), %d steps back, %d to a wrong place", name, frames, seen, (unsigned long)g_heads.count, faded, back, far]);
    // The strips hide every row the page has at its new place while a picture of it is still on its way there
    __block NSMutableArray<NSString *> *through = nil;
    onMain(^{
        through = [NSMutableArray array];
        double view = list().bounds.size.height;
        for (NSString *n in after) {
            if (!before[n] || !cellOf[n]) continue;
            CGRect a = [after[n] CGRectValue], b = [before[n] CGRectValue];
            if (CGRectGetMinY(b) <= top || CGRectGetMinY(a) > offset + view) continue;
            for (double y = CGRectGetMinY(a) + 2.0; y < CGRectGetMaxY(a) - 2.0; y += 4.0) {
                BOOL hidden = NO;
                for (UIView *s in g_strips) hidden = hidden || (CGRectGetMinY(s.frame) <= y && CGRectGetMaxY(s.frame) >= y);
                if (!hidden) { [through addObject:n]; break; }
            }
        }
    });
    result(through.count == 0, [NSString stringWithFormat:@"%@: %lu rows seen twice %@", name, (unsigned long)through.count, [through componentsJoinedByString:@", "]]);
    // The footer of the last section on the screen goes along
    __block double lastEnd = 0.0, screenEnd = 0.0;
    onMain(^{
        for (NSString *n in before) lastEnd = fmax(lastEnd, CGRectGetMaxY([before[n] CGRectValue]));
        screenEnd = offset + list().bounds.size.height;
    });
    if (lastEnd < screenEnd - 8.0 && below > 0) {
        BOOL tail = NO;
        for (NSUInteger i = 0; i < g_heads.count; i++) {
            NSString *k = [NSString stringWithFormat:@"head %lu", (unsigned long)i];
            for (NSDictionary<NSString *, NSNumber *> *f in g_frames) if (f[k]) { tail = tail || fabs(f[k].doubleValue - lastEnd) < 30.0; break; }
        }
        result(tail, [NSString stringWithFormat:@"%@: the last footer goes along", name]);
    }
    __block NSUInteger left = 0;
    onMain(^{ left = [(NSArray *)[host() valueForKey:@"_deleteBackingViews"] count]; });
    result(left == 0, [NSString stringWithFormat:@"%@: %lu pictures left behind", name, (unsigned long)left]);
}

static void run(void) {
    __block CADisplayLink *link = nil;
    __block DeleteWatcher *w = nil;
    for (int i = 0; i < 200; i++) {
        __block BOOL there = NO;
        onMain(^{ there = rows().count > 3; });
        if (there) break;
        rest(0.1);
    }
    rest(1.0);
    onMain(^{ w = [DeleteWatcher new]; link = [CADisplayLink displayLinkWithTarget:w selector:@selector(frame:)]; [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes]; });
    removeRow(@"Row 0/1", NO);  // a tall one between two others
    removeRow(@"Row 0/0", NO);  // the first of its section
    removeRow(@"Row 1/0", NO);  // the only one of its section, with its header
    removeRow(@"Row 2/3", NO);  // the last of its section
    removeRow(@"Row 4/4", YES); // a tall one near the end
    removeRow(@"Row 4/5", YES); // the very last
    removeRow(@"Row 3/1", YES);
    onMain(^{ [link invalidate]; });
    say([NSString stringWithFormat:@"TILE_JUMPS_%@: %d of %d checks bad", g_bad ? @"FAIL" : @"PASS", g_bad, g_checks]);
    exit(g_bad ? 1 : 0);
}

__attribute__((constructor)) static void start(void) {
    g_tiled = ![NSProcessInfo.processInfo.arguments containsObject:@"--tile-jumps-untiled"];
    bk_tiled_scroll_set_enabled(g_tiled);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ run(); });
}
