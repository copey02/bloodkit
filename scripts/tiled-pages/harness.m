// Moves a real BloodKit app between tiled lists and pages of every other kind and looks at the pixels.
//
// After each step it waits until the app is at rest, takes a picture, throws all drawing away, has the app draw anew
// and takes another one. Pixels that differ were blank, stale or wrongly coloured. A page with next to nothing on it
// fails as well. One copy of the app takes all steps with tiles on, another (--tile-jumps-untiled) with tiles off, and
// that one compares its pictures with those of the first: both ways have to look the same.
// Built and started by test-ios-tiled-jumps.sh --pages.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"
#include "../tiled-jumps/at_rest.h"
#include "../tiled-jumps/finger.h"

static NSString *g_out;
static BOOL g_covered;
static int g_bad, g_checks;
static NSMutableArray<NSString *> *g_seen; // the pictures taken, by name

static void say(NSString *line) {
    static FILE *f;
    if (!f) f = fopen([g_out stringByAppendingPathComponent:@"log.txt"].UTF8String, "w");
    fprintf(f, "%s\n", line.UTF8String);
    fflush(f);
}
static void on_main(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }
static id field(id o, NSString *name) {
    @try { return [o valueForKey:name]; } @catch (id e) { (void)e; return nil; }
}

// MARK: The app

static UIWindow *window(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            if ([w.rootViewController isKindOfClass:NSClassFromString(@"BKIOSViewController")]) return w;
        }
    }
    return nil;
}
static void collect(UIView *v, Class c, NSMutableArray *out) {
    if ([v isKindOfClass:c]) [out addObject:v];
    for (UIView *s in v.subviews) collect(s, c, out);
}
static NSArray *views(NSString *cls) {
    NSMutableArray *a = [NSMutableArray array];
    collect(window(), NSClassFromString(cls), a);
    return a;
}
static BKIOSCanvasView *root_canvas(void) { return rest_root_canvas(window()); }
static id controller(Class c) {
    NSMutableArray *todo = [NSMutableArray arrayWithObject:window().rootViewController];
    id any = nil;
    while (todo.count > 0) {
        UIViewController *v = todo.firstObject;
        [todo removeObjectAtIndex:0];
        if ([v isKindOfClass:c]) {
            if (v.viewIfLoaded.window) return v;
            any = any ?: v;
        }
        [todo addObjectsFromArray:v.childViewControllers];
    }
    return any;
}
static void wake(void) {
    ((void (*)(id, SEL, BOOL))objc_msgSend)(root_canvas(), NSSelectorFromString(@"requestDisplayLinkWake:"), YES);
}
/// The app's keys: r list to delete from, f form, h page with a slider and a stepper, g long form, j long sheet, l list, e empty page, b back, n many rows, k three, c none, s and q sheet, t tint, p and u pick, y the app focuses the last field, d the split view's page is pushed in a narrow window.
static void key(char ch) {
    static const struct { char ch; uint32_t code; } keys[] = {
        { 's', 1 }, { 'f', 3 }, { 'c', 8 }, { 'b', 11 }, { 'q', 12 }, { 'e', 14 }, { 't', 17 }, { 'r', 15 },
        { 'h', 4 }, { 'g', 5 }, { 'd', 2 }, { 'y', 16 }, { 'p', 35 }, { 'u', 32 }, { 'l', 37 }, { 'j', 38 }, { 'k', 40 }, { 'n', 45 },
    };
    for (size_t i = 0; i < sizeof keys / sizeof keys[0]; i++) {
        if (keys[i].ch != ch) continue;
        BkEvent ev = { 0 };
        ev.kind = BK_EV_KEY_DOWN;
        ev.a = keys[i].code;
        bk_slot_push_event(bk_slot_get(root_canvas().bkHandle), ev);
    }
    wake();
}
static void settle(void) {
    NSString *moves = until_at_rest(window);
    if (moves) say([NSString stringWithFormat:@"note: after half a minute %@ still moves", moves]);
}
static void press(char ch) { on_main(^{ key(ch); }); settle(); }
static void tab(NSUInteger i) {
    UITabBarController *t = controller(UITabBarController.class);
    t.selectedIndex = i;
    [t.delegate tabBarController:t didSelectViewController:t.selectedViewController];
}
static void search(NSString *text) {
    on_main(^{
        UINavigationController *n = controller(UINavigationController.class);
        UISearchController *s = n.topViewController.navigationItem.searchController;
        s.searchBar.text = text;
        [s.searchResultsUpdater updateSearchResultsForSearchController:s];
    });
    settle();
}
static void style(UIUserInterfaceStyle st, UIAccessibilityContrast contrast) {
    on_main(^{
        id<UIMutableTraits> t = window().windowScene.traitOverrides;
        t.userInterfaceStyle = st;
        t.accessibilityContrast = contrast;
    });
    settle();
}
static void note(NSString *name) {
    [NSNotificationCenter.defaultCenter postNotificationName:name object:UIApplication.sharedApplication];
}
static void leave(void) { note(UIApplicationWillResignActiveNotification); note(UIApplicationDidEnterBackgroundNotification); }
static void come_back(void) { note(UIApplicationWillEnterForegroundNotification); note(UIApplicationDidBecomeActiveNotification); }
static CGSize size_of_window(void) {
    __block CGSize s;
    on_main(^{ s = window().bounds.size; });
    return s;
}
static void resize(CGFloat w, CGFloat h) {
#if TARGET_OS_MACCATALYST
    CGSize was = size_of_window();
    on_main(^{
        UIWindowScene *sc = window().windowScene;
        CGRect f = sc.effectiveGeometry.systemFrame;
        f.size = CGSizeMake(w, h);
        [sc requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesMac alloc] initWithSystemFrame:f]
                                    errorHandler:^(NSError *e) { say(e.localizedDescription); }];
    });
    // The window server resizes the window in its own time.
    for (int i = 0; i < 300 && CGSizeEqualToSize(size_of_window(), was); i++) rest(0.01);
    settle();
#else
    (void)w; (void)h;
#endif
}
/// An iPhone Duo folds and unfolds. A Catalyst window is always of regular width, however narrow it is.
static void fold(BOOL folded) {
    on_main(^{
        window().traitOverrides.horizontalSizeClass = folded ? UIUserInterfaceSizeClassCompact : UIUserInterfaceSizeClassRegular;
    });
    resize(folded ? 520 : 1000, folded ? 800 : 700);
}
static void draw_anew(void) {
    for (BKIOSCanvasView *c in views(@"BKIOSCanvasView")) {
        [c setValue:@YES forKey:@"_bkNeedsDraw"];
        for (id e in [(NSDictionary *)field(c, @"_hostedScrolls") allValues]) {
            id pool = field(e, @"tilePool");
            if (pool) ((void (*)(id, SEL))objc_msgSend)(pool, NSSelectorFromString(@"clearAll"));
        }
    }
    BkEvent ev = { 0 };
    ev.kind = BK_EV_APPEARANCE_CHANGED;
    bk_slot_push_event(bk_slot_get(root_canvas().bkHandle), ev);
    wake();
}

// MARK: Pictures

static size_t g_w, g_h;
static NSData *pixels(CGImageRef img) {
    g_w = CGImageGetWidth(img);
    g_h = CGImageGetHeight(img);
    NSMutableData *d = [NSMutableData dataWithLength:g_w * g_h * 4];
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cx = CGBitmapContextCreate(d.mutableBytes, g_w, g_h, 8, g_w * 4, cs, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGContextDrawImage(cx, CGRectMake(0, 0, g_w, g_h), img);
    CGContextRelease(cx);
    CGColorSpaceRelease(cs);
    return d;
}
/// What the pictures are taken of. A Mac shows a sheet in a window of its own, so it is looked at by itself.
static BOOL g_look_at_sheet;
static UIView *looked_at(void) {
    UIViewController *sheet = g_look_at_sheet ? window().rootViewController.presentedViewController : nil;
    return sheet.view ?: window();
}
static NSData *picture(void) {
    UIView *w = looked_at();
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat defaultFormat];
    f.scale = 1;
    f.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    UIImage *img = [[[UIGraphicsImageRenderer alloc] initWithSize:w.bounds.size format:f]
        imageWithActions:^(UIGraphicsImageRendererContext *c) {
            (void)c;
            rest_draw_view(w);
        }];
    return pixels(img.CGImage);
}
/// Where UIKit's tab bar lies, in pixels of the picture. The glass around its chosen tab is never quite the same twice.
static CGRect g_tab_bar;
static UITabBar *tab_bar_in(UIView *v) {
    if (v.hidden) return nil;
    if ([v isKindOfClass:UITabBar.class]) return (UITabBar *)v;
    for (UIView *c in v.subviews) {
        UITabBar *hit = tab_bar_in(c);
        if (hit) return hit;
    }
    return nil;
}
static int differing(NSData *a, NSData *b, int asked) {
    if (a.length != b.length) return -1;
    const uint8_t *p = a.bytes, *q = b.bytes;
    int n = 0;
    for (size_t i = 0; i < a.length; i += 4) {
        BOOL glass = asked > 0 && CGRectContainsPoint(g_tab_bar, CGPointMake((CGFloat)(i / 4 % g_w), (CGFloat)(i / 4 / g_w)));
        int tolerance = glass ? MAX(asked, 16) : asked;
        n += abs(p[i] - q[i]) > tolerance || abs(p[i + 1] - q[i + 1]) > tolerance || abs(p[i + 2] - q[i + 2]) > tolerance;
    }
    return n;
}
/// Where `ink` starts to look: below a page's bars, or a sheet's own content, which may be one short row near the top.
static size_t g_ink_top;
/// How many percent of the page stand out from its commonest brightness. Nothing on it gives 0.
static double ink(NSData *d) {
    const uint8_t *px = d.bytes;
    uint32_t h[256] = { 0 }, all = 0, out = 0, top = 0;
    for (size_t y = g_ink_top ?: g_h / 4; y < g_h * 9 / 10; y += 2) {
        for (size_t x = 0; x < g_w; x += 2, all++) {
            const uint8_t *p = px + (y * g_w + x) * 4;
            h[(p[0] + 2 * p[1] + p[2]) / 4]++;
        }
    }
    for (uint32_t i = 0; i < 256; i++) if (h[i] > h[top]) top = i;
    for (uint32_t i = 0; i < 256; i++) if (abs((int)i - (int)top) > 60) out += h[i];
    return all ? 100.0 * out / all : 0;
}
static int brightness(NSData *d) {
    const uint8_t *p = (const uint8_t *)d.bytes + (g_h * 9 / 10 * g_w + 2) * 4;
    return (p[0] + 2 * p[1] + p[2]) / 4;
}
static void verdict(BOOL ok, NSString *text) {
    g_checks++;
    if (!ok) g_bad++;
    say([NSString stringWithFormat:@"%@ %@", ok ? @"ok  " : @"BAD ", text]);
}
static NSString *picture_file(NSString *dir, NSString *name, NSString *more) {
    return [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@%@.png", name, more]];
}
static void write_picture(NSData *d, NSString *file) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cx = CGBitmapContextCreate((void *)d.bytes, g_w, g_h, 8, g_w * 4, cs, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGImageRef im = CGBitmapContextCreateImage(cx);
    [UIImagePNGRepresentation([UIImage imageWithCGImage:im]) writeToFile:file atomically:YES];
    CGImageRelease(im);
    CGContextRelease(cx);
    CGColorSpaceRelease(cs);
}
/// What stands on the screen of an app at rest. The window server may be a moment behind the app, so two pictures in a
/// row have to be the same.
static NSData *standing_picture(void) {
    if (g_covered) on_main(^{ rest_cover_window(); });
    settle();
    __block NSData *last = nil;
    for (int i = 0; i < 20; i++) {
        __block NSData *p;
        on_main(^{ p = picture(); });
        if (last && differing(last, p, 0) == 0) return p;
        last = p;
        rest(0.05);
    }
    return last;
}
static size_t sheet_content_top(void) {
    UIView *page = looked_at();
    NSMutableArray *all = [NSMutableArray array];
    collect(page, NSClassFromString(@"BKIOSHostedScrollView"), all);
    UIScrollView *sv = all.lastObject;
    return sv ? (size_t)MAX(1.0, [sv convertPoint:CGPointZero toView:page].y) : 0;
}
static void check(NSString *name) {
    NSData *stands = standing_picture();
    on_main(^{
        UITabBar *bar = tab_bar_in(window());
        g_tab_bar = bar ? CGRectInset([bar convertRect:bar.bounds toView:nil], -8.0, -8.0) : CGRectNull;
        g_ink_top = g_look_at_sheet ? sheet_content_top() : 0;
        draw_anew();
    });
    NSData *anew = standing_picture();
    // The edge of a glass button comes out up to 4 of 255 lighter or darker from one time to the next.
    int wrong = differing(stands, anew, 6);
    double k = ink(stands);
    write_picture(stands, picture_file(g_out, name, @""));
    [g_seen addObject:name];
    if (wrong != 0) write_picture(anew, picture_file(g_out, name, @", drawn anew"));
    verdict(wrong == 0 && k > 0.05, [NSString stringWithFormat:@"%@: wrong_pixels=%d ink=%.2f", name, wrong, k]);
}
static NSData *read_picture(NSString *file) {
    UIImage *img = [UIImage imageWithContentsOfFile:file];
    return img ? pixels(img.CGImage) : nil;
}
/// The pictures of the copy with tiles, which has `dir`, against the ones of this copy.
static void compare_with(NSString *dir) {
    for (int i = 0; i < 3000; i++) {
        NSString *log = [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"log.txt"] encoding:NSUTF8StringEncoding error:NULL];
        if ([log containsString:@"TILE_JUMPS_"]) break;
        rest(0.1);
    }
    for (NSString *name in g_seen) {
        NSData *a = read_picture(picture_file(g_out, name, @"")), *b = read_picture(picture_file(dir, name, @""));
        int n = a && b ? differing(a, b, 40) : -1;
        verdict(n >= 0 && n < (int)(g_w * g_h / 2000), [NSString stringWithFormat:@"%@: unlike_tiles=%d", name, n]);
    }
}
/// The very first frame after `act`: a page that comes back has to come back drawn.
static void check_at_once(NSString *name, double least, dispatch_block_t act) {
    __block double k;
    __block NSData *p;
    on_main(act);
    on_main(^{ g_ink_top = 0; p = picture(); k = ink(p); });
    write_picture(p, picture_file(g_out, name, @", first frame"));
    verdict(k >= least, [NSString stringWithFormat:@"%@: ink of the first frame=%.2f", name, k]);
}
static void check_quiet(NSString *name) {
    settle();
    __block BOOL sleeps = NO;
    for (int i = 0; i < 100 && !sleeps; i++) {
        rest(0.05);
        on_main(^{ sleeps = [[root_canvas() valueForKey:@"isDisplayLinkPaused"] boolValue]; g_ticks = 0; });
    }
    rest(1.0);
    __block int n;
    on_main(^{ n = g_ticks; });
    verdict(sleeps && n == 0, [NSString stringWithFormat:@"%@: frames in 1 s at rest=%d", name, n]);
}
/// The picture a swiped row carries: text on clear ground, without its card and without the page around the corners.
static void check_swiped_row(void) {
    on_main(^{
        UICollectionView *cv = views(@"BKIOSSwipeCollectionView").firstObject;
        void (^before)(void) = field(cv.superview, @"bkBeforeTouch");
        if (before) before();
        [cv layoutIfNeeded];
        UIView *cell = nil;
        for (UIView *c in cv.visibleCells) if (!cell || c.frame.origin.y < cell.frame.origin.y) cell = c;
        UIView *page = (UIView *)[(NSObject *)cv.dataSource valueForKey:@"canvas"];
        CGRect r = [cv convertRect:cell.frame toView:page];
        UIImage *img = cell ? ((UIImage * (*)(id, SEL, CGRect, BOOL)) objc_msgSend)(
            page, NSSelectorFromString(@"snapshotRowForegroundImageForRect:keepBottomSeparator:"), r, NO) : nil;
        size_t w = CGImageGetWidth(img.CGImage), h = CGImageGetHeight(img.CGImage), clear = 0, text = 0;
        NSMutableData *d = [NSMutableData dataWithLength:w * h * 4 + 4];
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGContextRef cx = w ? CGBitmapContextCreate(d.mutableBytes, w, h, 8, w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast) : NULL;
        if (cx) CGContextDrawImage(cx, CGRectMake(0, 0, w, h), img.CGImage);
        for (size_t i = 0; i < w * h; i++) {
            uint8_t a = ((const uint8_t *)d.bytes)[i * 4 + 3];
            clear += a < 8;
            text += a > 100;
        }
        const uint8_t *px = d.bytes;
        BOOL ok = w > 0 && clear > w * h * 6 / 10 && text > 50 && px[3] < 8 && px[(w - 1) * 4 + 3] < 8;
        verdict(ok, [NSString stringWithFormat:@"picture of a swiped row: clear=%.0f%% corners=%d,%d",
                     w ? 100.0 * clear / (w * h) : 0.0, px[3], w ? px[(w - 1) * 4 + 3] : 0]);
        if (cx) CGContextRelease(cx);
        CGColorSpaceRelease(cs);
        [cv reloadData];
    });
}
/// A page ends 20 pt below its last card, as UIKit's grouped lists do: no empty stretch to scroll into.
static void check_end(NSString *name) {
    settle();
    on_main(^{
        UIView *page = looked_at();
        NSMutableArray *all = [NSMutableArray array];
        collect(page, NSClassFromString(@"BKIOSHostedScrollView"), all);
        UIScrollView *sv = all.lastObject;
        CGRect box = [sv convertRect:sv.bounds toView:page];
        int end = (int)lround([sv convertPoint:CGPointMake(0, sv.contentSize.height) toView:page].y);
        NSData *p = picture();
        const uint8_t *px = p.bytes;
        size_t ground = (size_t)CGRectGetMinX(box) + 3, card = (size_t)CGRectGetMidX(box);
        int gap = 0;
        for (int y = end - 1; end <= CGRectGetMaxY(box) && y > CGRectGetMinY(box); y--, gap++) {
            const uint8_t *a = px + ((size_t)y * g_w + ground) * 4, *b = px + ((size_t)y * g_w + card) * 4;
            if (abs(a[0] - b[0]) + abs(a[1] - b[1]) + abs(a[2] - b[2]) > 8) break;
        }
        verdict(abs(gap - 20) <= 2, [NSString stringWithFormat:@"%@: %d pt from the last row to the end", name, gap]);
    });
}

#if TARGET_OS_MACCATALYST
/// Says that a keyboard `height` tall covers the end of this window, or that it went. The focus is real, the keyboard is not.
static void keyboard_now(UIWindow *w, double height) {
    CGRect f = CGRectMake(0, w.bounds.size.height - height, w.bounds.size.width, height);
    [NSNotificationCenter.defaultCenter postNotificationName:height > 0 ? UIKeyboardWillChangeFrameNotification : UIKeyboardWillHideNotification
        object:nil userInfo:@{ UIKeyboardAnimationDurationUserInfoKey: @0.25, UIKeyboardFrameEndUserInfoKey: [NSValue valueWithCGRect:f] }];
}
static void keyboard(UIWindow *w, double height) {
    on_main(^{ keyboard_now(w, height); });
    settle();
}
/// The field with the cursor is the last thing on a long page: it has to come out from under the keyboard by itself.
static void check_last_field(NSString *name) {
    __block UITextField *last = nil;
    __block UIScrollView *sv = nil;
    on_main(^{
        NSMutableArray *all = [NSMutableArray array];
        collect(looked_at(), NSClassFromString(@"BKIOSHostedScrollView"), all);
        sv = all.lastObject;
        sv.contentOffset = CGPointMake(0, sv.contentSize.height - sv.bounds.size.height + sv.adjustedContentInset.bottom);
        [sv.delegate scrollViewDidEndDecelerating:sv];
    });
    settle();
    on_main(^{
        NSMutableArray *fields = [NSMutableArray array];
        collect(sv, UITextField.class, fields);
        for (UITextField *t in fields) if ([t.placeholder isEqualToString:@"Last field"]) last = t;
        [last becomeFirstResponder];
    });
    settle();
    double heights[] = { 336, 400 }; // a keyboard, and one that grew
    for (int i = 0; i < 2; i++) {
        double kb = heights[i];
        keyboard(last.window, kb);
        on_main(^{
            CGRect r = [last convertRect:last.bounds toView:nil];
            double room = last.window.bounds.size.height - kb - CGRectGetMaxY(r);
            verdict(last.isFirstResponder && r.size.height > 10 && room >= 0 && r.origin.y > 60,
                    [NSString stringWithFormat:@"%@: the last field stands %.0f pt above a keyboard of %.0f", name, room, kb]);
        });
    }
    on_main(^{ [last resignFirstResponder]; });
    keyboard(last.window, 0);
    on_main(^{
        double past = sv.contentOffset.y - (sv.contentSize.height - sv.bounds.size.height + sv.adjustedContentInset.bottom);
        verdict(past < 1.0, [NSString stringWithFormat:@"%@: %.0f pt past its end when the keyboard went", name, fmax(past, 0)]);
    });
}
/// With the cursor in the search field the last results can be scrolled out from under the keyboard.
static void check_search_keyboard(void) {
    __block UITextField *field = nil;
    __block UIScrollView *sv = nil;
    __block double before = 0;
    on_main(^{
        UINavigationController *n = (UINavigationController *)controller(UINavigationController.class);
        field = n.topViewController.navigationItem.searchController.searchBar.searchTextField;
        NSMutableArray *all = [NSMutableArray array];
        collect(looked_at(), NSClassFromString(@"BKIOSHostedScrollView"), all);
        sv = all.lastObject;
        before = sv.adjustedContentInset.bottom;
        [field becomeFirstResponder];
    });
    settle();
    keyboard(window(), 336);
    on_main(^{
        double room = sv.adjustedContentInset.bottom;
        verdict(field.isFirstResponder && room >= 335 && room < 337 + before, [NSString stringWithFormat:@"search: %.0f pt below the last result with a keyboard of 336", room]);
        [field resignFirstResponder];
    });
    keyboard(window(), 0);
}
/// `fx.focus_field` on the last field of a long page that stands at its top. The keyboard comes with the focus, as on a
/// phone, or is there already for the first field (`typing`). The page goes to the field in one direction.
static void check_focused_by_the_app(NSString *name, BOOL typing) {
    __block UIScrollView *sv = nil;
    on_main(^{
        NSMutableArray *all = [NSMutableArray array];
        collect(looked_at(), NSClassFromString(@"BKIOSHostedScrollView"), all);
        sv = all.lastObject;
        sv.contentOffset = CGPointMake(0, -sv.adjustedContentInset.top);
        [sv.delegate scrollViewDidEndDecelerating:sv];
    });
    settle();
    __block BOOL ready = !typing;
    if (typing) {
        on_main(^{
            NSMutableArray *fields = [NSMutableArray array];
            collect(sv, UITextField.class, fields);
            for (UITextField *t in fields) if ([t.placeholder isEqualToString:@"Type here"]) ready = [t becomeFirstResponder];
        });
        keyboard(sv.window, 336);
    }
    __block UITextField *got = nil;
    __block int came = 0;
    id seen = [NSNotificationCenter.defaultCenter addObserverForName:UITextFieldTextDidBeginEditingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        got = n.object;
        came++;
        if (!typing) keyboard_now(got.window, 336);
    }];
    NSMutableArray<NSNumber *> *way = [NSMutableArray array];
    on_main(^{ key('y'); });
    for (int i = 0; i < 180; i++) {
        on_main(^{ if (way.count == 0 || fabs(way.lastObject.doubleValue - sv.contentOffset.y) > 0.5) [way addObject:@(sv.contentOffset.y)]; });
        rest(0.008);
    }
    settle();
    [NSNotificationCenter.defaultCenter removeObserver:seen];
    on_main(^{
        CGRect r = [got convertRect:got.bounds toView:nil];
        double room = got.window.bounds.size.height - 336 - CGRectGetMaxY(r);
        int back = 0;
        for (NSUInteger i = 1; i < way.count; i++) back += way[i].doubleValue < way[i - 1].doubleValue - 0.5;
        verdict(ready && got.isFirstResponder && came == 1 && [got.placeholder isEqualToString:@"Last field"] && [got isDescendantOfView:sv] && room >= 0 && r.origin.y > 60 && back == 0,
                [NSString stringWithFormat:@"%@: the app focused the last field, %.0f pt above the keyboard, focused %d times, %d steps back", name, room, came, back]);
        [got resignFirstResponder];
    });
    keyboard(window(), 0);
}
#endif

/// Several keys in one frame, as from a finger that is quicker than a busy app: none may be lost.
static void check_at_one_go(const char *keys, NSUInteger want) {
    on_main(^{ for (const char *k = keys; *k; k++) key(*k); });
    settle();
    on_main(^{
        NSUInteger n = ((UINavigationController *)controller(UINavigationController.class)).viewControllers.count;
        verdict(n == want, [NSString stringWithFormat:@"keys %s in one frame: %d pages, wanted %d", keys, (int)n, (int)want]);
    });
}

/// A finger on a slider or a stepper of a form reaches it, although the form scrolls.
static void check_touch(Class c) {
    on_main(^{
        NSMutableArray<UIView *> *all = [NSMutableArray array];
        collect(((UINavigationController *)controller(UINavigationController.class)).topViewController.view, c, all);
        UIView *v = all.lastObject;
        UIView *hit = [window() hitTest:[v convertPoint:CGPointMake(CGRectGetMidX(v.bounds), CGRectGetMidY(v.bounds)) toView:nil] withEvent:nil];
        verdict(v && [hit isDescendantOfView:v], [NSString stringWithFormat:@"a finger on a %@ in a form gets to a %@", c, hit.class]);
    });
}

/// The pages on screen; of a split view those of the second column.
static UINavigationController *top_nav(void) {
    UISplitViewController *split = controller(UISplitViewController.class);
    return split.viewIfLoaded.window
        ? (UINavigationController *)[split viewControllerForColumn:UISplitViewControllerColumnSecondary] : controller(UINavigationController.class);
}
static UIScrollView *page_scroll(void) {
    NSMutableArray<UIScrollView *> *all = [NSMutableArray array];
    collect(g_look_at_sheet ? looked_at() : top_nav().topViewController.view, NSClassFromString(@"BKIOSHostedScrollView"), all);
    return all.lastObject;
}
/// Where the page on screen (of a split view the second column) stands, from its top.
static double page_at(void) {
    UIScrollView *sv = page_scroll();
    return sv ? sv.contentOffset.y + sv.adjustedContentInset.top : -1.0;
}
static void scroll_page(double y) {
    on_main(^{
        UIScrollView *sv = page_scroll();
        sv.contentOffset = CGPointMake(0, y - sv.adjustedContentInset.top);
        [sv.delegate scrollViewDidEndDecelerating:sv];
    });
    settle();
}
/// A page that was closed opens again at its top, as UIKit's and SwiftUI's do. The page below it stays where it was.
static void check_reopened(NSString *name, char open, char close, BOOL sheet) {
    scroll_page(400);
    for (int i = 0; i < 2; i++) {
        press(open);
        g_look_at_sheet = sheet;
        __block double at;
        on_main(^{ at = page_at(); });
        verdict(fabs(at) < 1.0, [NSString stringWithFormat:@"%@, time %d: opens %.0f pt from its top", name, i + 1, at]);
        scroll_page(300);
        g_look_at_sheet = NO;
        press(close);
    }
    on_main(^{
        double at = page_at();
        verdict(fabs(at - 400.0) < 1.0, [NSString stringWithFormat:@"%@: the list below stands at %.0f, wanted 400", name, at]);
    });
    scroll_page(0);
}

/// Back, and the same page again while the first one still slides: a new page, at its top. The one that slides keeps its place.
static void check_again_at_once(NSString *name, BOOL by_user) {
    press('g');
    scroll_page(300);
    __block UIScrollView *leaving;
    __block double stood = 0, at;
    on_main(^{
        leaving = page_scroll();
        stood = leaving.contentOffset.y;
        if (by_user) [top_nav() popViewControllerAnimated:YES];
        else key('b');
    });
    rest(0.1);
    on_main(^{ key('g'); });
    rest(0.1);
    on_main(^{ stood -= leaving.contentOffset.y; });
    settle();
    on_main(^{
        at = page_at();
        verdict(top_nav().viewControllers.count == 2 && page_scroll() != leaving && fabs(at) < 1.0 && fabs(stood) < 1.0,
                [NSString stringWithFormat:@"%@: %d pages, a new one: %d, %.0f pt from its top; the last one moved by %.0f", name,
                 (int)top_nav().viewControllers.count, page_scroll() != leaving, at, stood]);
    });
    check(name);
    press('b');
}

/// UIKit's list over the page on screen, with the rows it gets when a finger comes down.
static UICollectionView *swiped_list(void) {
    NSMutableArray<UICollectionView *> *all = [NSMutableArray array];
    collect(page_scroll(), NSClassFromString(@"BKIOSSwipeCollectionView"), all);
    void (^before)(void) = field(page_scroll(), @"bkBeforeTouch");
    if (before) before();
    [all.lastObject layoutIfNeeded];
    return all.lastObject;
}

static BOOL row_held(void) {
    for (UICollectionView *cv in views(@"BKIOSSwipeCollectionView")) if ([[cv valueForKey:@"bkHasHeldRow"] boolValue]) return YES;
    return NO;
}
static void drag_row(double dx) {
    __block CGPoint from;
    on_main(^{
        UICollectionView *cv = swiped_list();
        UIView *cell = nil; // the last one that lies well inside the window
        for (UIView *c in cv.visibleCells) {
            if ([c convertPoint:CGPointZero toView:nil].y > window().bounds.size.height - 160.0) continue;
            if (!cell || c.frame.origin.y > cell.frame.origin.y) cell = c;
        }
        CGRect r = [cv convertRect:cv.bounds toView:nil];
        from = CGPointMake(CGRectGetMidX(r) - dx / 2, [cv convertPoint:cell.center toView:nil].y);
        finger(window(), UITouchPhaseBegan, from);
    });
    for (int i = 1; i <= 20; i++) {
        rest(0.01);
        on_main(^{ finger(window(), UITouchPhaseMoved, CGPointMake(from.x + dx * i / 20, from.y)); });
    }
    on_main(^{ finger(window(), UITouchPhaseEnded, CGPointMake(from.x + dx, from.y)); });
    settle();
}
/// A row that rests swiped open costs no frame, and is one of the list again when it is closed.
static void check_open_row(void) {
    __block BOOL open;
    drag_row(-120.0);
    check_quiet(@"a row that is swiped open");
    on_main(^{ open = row_held(); });
    drag_row(160.0);
    on_main(^{ verdict(open && !row_held(), [NSString stringWithFormat:@"a row swiped open (%d) and shut (%d)", open, !row_held()]); });
    check(@"list after a row was swiped open");
}
/// When the list changes under a row that rests open, that row is closed: it must not lie over the rows that are there now.
static void check_open_row_goes(NSString *name, dispatch_block_t change) {
    settle();
    NSData *whole = standing_picture();
    change();
    NSData *want = standing_picture();
    press('n'); search(@"");
    drag_row(-120.0);
    __block BOOL open;
    on_main(^{ open = row_held(); });
    change();
    int left = differing(want, standing_picture(), 6);
    check_quiet(name);
    press('n'); search(@"");
    int after = differing(whole, standing_picture(), 6);
    verdict(open && left == 0 && after == 0,
            [NSString stringWithFormat:@"%@: open=%d, %d pixels of it left, %d with all rows again", name, open, left, after]);
}

/// The rows that UIKit's swiped list has, by their id, and where they stand in the window.
static NSDictionary<NSNumber *, UICollectionViewCell *> *cells_of(UICollectionView *cv) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    for (UICollectionViewCell *c in cv.visibleCells) d[[c valueForKey:@"bkRowId"]] = c;
    return d;
}
static CGRect in_window(UIView *cell) { return [cell.superview convertRect:cell.frame toView:nil]; }
/// How much of the ink of two pictures of a row is not in both, in percent.
static int unlike(UIImage *a, UIImage *b) {
    size_t w = CGImageGetWidth(a.CGImage), h = CGImageGetHeight(a.CGImage), ink = 0, off = 0;
    if (!w || CGImageGetWidth(b.CGImage) != w || CGImageGetHeight(b.CGImage) != h) return 100;
    size_t was_w = g_w, was_h = g_h;
    NSData *p = pixels(a.CGImage), *q = pixels(b.CGImage);
    g_w = was_w;
    g_h = was_h;
    for (size_t i = 0; i < w * h * 4; i += 4) {
        const uint8_t *x = (const uint8_t *)p.bytes + i, *y = (const uint8_t *)q.bytes + i;
        BOOL there = x[0] + x[1] + x[2] > 90 || y[0] + y[1] + y[2] > 90;
        ink += there;
        off += there && abs(x[0] - y[0]) + abs(x[1] - y[1]) + abs(x[2] - y[2]) > 120;
    }
    return ink ? (int)(100 * off / ink) : 100;
}
static UIColor *card_of(UICollectionViewCell *c) {
    // An iPhone makes a selected cell grey, a Mac does not.
    if (c.configurationState.selected) return UIColor.systemGrayColor;
    UIColor *k = [c.backgroundConfiguration resolvedBackgroundColorForTintColor:c.tintColor];
    return [k resolvedColorWithTraitCollection:c.traitCollection];
}
/// While the rows below a deleted one close the gap, UIKit moves a picture of each. Every row that ends elsewhere has to
/// be among them, look as it does afterwards, on a card of the same colour, and end where the page shows it. The header
/// of the section below moves with its rows.
/// `item` counts from the end of the section when it is negative.
static void check_delete(NSString *name, NSInteger section, NSInteger item) {
    __block UICollectionView *cv = nil;
    __block UIImage *(^row_picture)(CGRect) = nil;
    NSMutableDictionary<NSNumber *, NSNumber *> *was = [NSMutableDictionary dictionary];
    __block BOOL one_section = NO;
    // A row that was tapped before looks like the others. UIKit selects it then, if the list lets it.
    on_main(^{
        cv = swiped_list();
        one_section = section + 1 == cv.numberOfSections;
        NSInteger n = [cv numberOfItemsInSection:section], at = item < 0 ? n + item : item;
        if (n < 2 || !cv.allowsSelection) return;
        [cv selectItemAtIndexPath:[NSIndexPath indexPathForItem:at + 1 < n ? at + 1 : at - 1 inSection:section]
                         animated:NO scrollPosition:UICollectionViewScrollPositionNone];
    });
    settle();
    on_main(^{
        cv = swiped_list();
        id host = cv.dataSource;
        UIView *page = [(NSObject *)host valueForKey:@"canvas"];
        row_picture = ^(CGRect r) {
            return ((UIImage * (*)(id, SEL, CGRect, BOOL)) objc_msgSend)(
                page, NSSelectorFromString(@"snapshotRowForegroundImageForRect:keepBottomSeparator:"), [page convertRect:r fromView:nil], YES);
        };
        [cells_of(cv) enumerateKeysAndObjectsUsingBlock:^(NSNumber *k, UICollectionViewCell *c, BOOL *stop) { was[k] = @(in_window(c).origin.y); }];
        NSInteger n = [cv numberOfItemsInSection:section];
        NSIndexPath *ip = [NSIndexPath indexPathForItem:item < 0 ? n + item : item inSection:section];
        UISwipeActionsConfiguration *cfg = ((UISwipeActionsConfiguration * (*)(id, SEL, id, BOOL)) objc_msgSend)(
            host, NSSelectorFromString(@"swipeConfigurationForIndexPath:leading:"), ip, NO);
        UIContextualAction *a = cfg.actions.firstObject;
        a.handler(a, cv, ^(BOOL done) { (void)done; });
    });
    NSMutableDictionary<NSNumber *, NSArray *> *held = [NSMutableDictionary dictionary];
    __block BOOL header = one_section; // the one below stays above its rows
    for (int i = 0, seen = 0; i < 500 && seen < 30; i++) {
        rest(0.003);
        seen += held.count > 0;
        on_main(^{
            BOOL moves = NO;
            for (UIView *c in cv.visibleCells) moves |= c.layer.animationKeys.count > 0;
            if (!moves || ![[(NSObject *)cv.dataSource valueForKey:@"_closingDelete"] boolValue]) return;
            [cells_of(cv) enumerateKeysAndObjectsUsingBlock:^(NSNumber *k, UICollectionViewCell *c, BOOL *stop) {
                if (![[c valueForKey:@"holding"] boolValue]) return;
                UIImage *img = ((UIImageView *)[c valueForKey:@"picture"]).image;
                held[k] = @[img ?: [UIImage new], card_of(c) ?: UIColor.clearColor, @(in_window(c).origin.y)];
                for (UIView *v in page_scroll().subviews) {
                    CAAnimation *a = [v.layer animationForKey:v.layer.animationKeys.firstObject], *b = [c.layer animationForKey:@"position"];
                    header |= [v isKindOfClass:UIImageView.class] && fabs(CGRectGetMaxY(in_window(v)) - in_window(c).origin.y) < 1.0 && a && b && a.duration == b.duration;
                }
            }];
        });
    }
    settle();
    NSData *p = standing_picture();
    on_main(^{
        cv = swiped_list();
        __block int moved = 0, missing = 0, wrong = 0, coloured = 0, misplaced = 0;
        double bottom = window().bounds.size.height, top = page_scroll().adjustedContentInset.top; // under the bar
        [cells_of(cv) enumerateKeysAndObjectsUsingBlock:^(NSNumber *k, UICollectionViewCell *c, BOOL *stop) {
            CGRect r = in_window(c);
            if (r.origin.y >= bottom || CGRectGetMaxY(r) <= top) return;
            BOOL moves = !was[k] || fabs(was[k].doubleValue - r.origin.y) > 1.0;
            moved += moves;
            missing += moves && !held[k];
            if (!held[k]) return;
            misplaced += fabs([held[k][2] doubleValue] - r.origin.y) > 1.0;
            if (r.origin.y >= top && CGRectGetMaxY(r) <= bottom) wrong += unlike(held[k][0], row_picture(r)) > 20;
            if (r.origin.y < 150 || CGRectGetMaxY(r) > bottom - 120) return; // glass lies over the others
            CGFloat q[4] = { 0 };
            [(UIColor *)held[k][1] getRed:&q[0] green:&q[1] blue:&q[2] alpha:&q[3]];
            const uint8_t *px = (const uint8_t *)p.bytes + ((size_t)CGRectGetMidY(r) * g_w + (size_t)r.origin.x + 5) * 4;
            coloured += abs((int)lround(q[0] * 255) - px[0]) > 3 || abs((int)lround(q[1] * 255) - px[1]) > 3 || abs((int)lround(q[2] * 255) - px[2]) > 3;
        }];
        verdict(moved > 0 && missing + wrong + coloured + misplaced == 0 && header,
                [NSString stringWithFormat:@"%@: %d rows move, missing=%d wrong=%d other_colour=%d misplaced=%d header=%d", name, moved, missing, wrong, coloured, misplaced, header]);
    });
}
static void check_deletes(NSString *more) {
    __block double end;
    press('r');
    check_delete([@"a row deleted" stringByAppendingString:more], 0, 1);
    check_delete([@"the last row of a section deleted" stringByAppendingString:more], 0, -1);
    scroll_page(100);
    check_delete([@"a row deleted under a long list" stringByAppendingString:more], 1, 5);
    scroll_page(0);
    check_delete([@"the first row deleted" stringByAppendingString:more], 0, 0);
    check_delete([@"the only row of a section deleted" stringByAppendingString:more], 0, 0);
    on_main(^{ UIScrollView *sv = page_scroll(); end = sv.contentSize.height + sv.adjustedContentInset.top + sv.adjustedContentInset.bottom - sv.bounds.size.height; });
    scroll_page(end);
    check_delete([@"a row deleted at the end of the list" stringByAppendingString:more], 0, -3);
    scroll_page(0); // the glass of the bar is never quite the same over rows
    check([@"list after rows were deleted" stringByAppendingString:more]);
    press('b');
}

// MARK: The steps

static BOOL beside_the_list(void) { return ((UIViewController *)controller(UISplitViewController.class)).viewIfLoaded.window != nil; }
/// A folded iPhone Duo pushes the page that stood beside the list. The page keeps its place, there and back.
static void check_fold(void) {
    __block double kept, back;
    press('d');
    scroll_page(300);
    fold(YES);
    on_main(^{ kept = beside_the_list() ? -1.0 : page_at(); });
    check(@"split view, folded over a scrolled page");
    scroll_page(200);
    fold(NO);
    on_main(^{ back = beside_the_list() ? page_at() : -1.0; });
    verdict(fabs(kept - 300.0) < 1.0 && fabs(back - 200.0) < 1.0,
            [NSString stringWithFormat:@"split view: a page at 300 stands at %.0f when it is folded, and one at 200 at %.0f when it is unfolded", kept, back]);
    press('d');
}

static void steps(void) {
    resize(560, 820);
    check(@"list");
    check_quiet(@"list");
    check_swiped_row();
    check_open_row();
    check_open_row_goes(@"three rows under an open one", ^{ press('k'); });
    check_open_row_goes(@"no rows under an open one", ^{ press('c'); });
    check_open_row_goes(@"a search under an open row", ^{ search(@"ab"); });
    check_deletes(@"");
    press('f'); check(@"form over a list"); check_end(@"form over a list");
    press('b'); check(@"back on the list");
    press('h'); check_touch(UISlider.class); check_touch(UIStepper.class); press('b');
    check_reopened(@"long form", 'g', 'b', NO);
    check_reopened(@"list over a list", 'l', 'b', NO);
    check_reopened(@"long form in a sheet", 'j', 'q', YES);
    check_again_at_once(@"the same page at once", NO);
    check_again_at_once(@"the same page at once, back by the user", YES);
    press('e'); check(@"empty page over a list");
    press('l'); check(@"list over an empty page");
    press('b'); press('b'); check(@"back over two pages");
    check_at_one_go("fle", 4); check(@"three pages opened in one frame");
    check_at_one_go("bbb", 1); check(@"three pages closed in one frame");
    press('c'); check(@"list became empty");
    check_quiet(@"empty state");
    press('k'); check(@"three rows and a second section"); check_end(@"three rows and a second section");
    press('n'); check(@"many rows again");
    search(@"zzz"); check(@"search finds nothing");
    search(@"ab"); check(@"search finds four");
    search(@""); check(@"search cleared");
    on_main(^{ tab(1); }); check(@"form in a tab"); check_end(@"form in a tab");
    check_at_once(@"tab with a list", 1, ^{ tab(0); });
    for (int i = 0; i < 4; i++) { on_main(^{ tab(i % 2 ? 0 : 3); }); rest(0.05); }
    on_main(^{ tab(3); });
    check(@"quick tab changes");
    on_main(^{ tab(0); });
    settle();
    press('s'); check(@"sheet over a list");
    g_look_at_sheet = YES;
    check(@"form in a sheet"); check_end(@"form in a sheet");
    g_look_at_sheet = NO;
    press('n'); press('q'); check(@"sheet closed");
#if TARGET_OS_MACCATALYST
    press('g'); check_last_field(@"long form over a list");
    check_focused_by_the_app(@"long form over a list", NO);
    press('j');
    g_look_at_sheet = YES;
    check_last_field(@"long form in a sheet");
    check_focused_by_the_app(@"long form in a sheet, over a page with the same field", NO);
    check_focused_by_the_app(@"the same, from another field", YES);
    g_look_at_sheet = NO;
    press('q'); press('b');
    check_search_keyboard();
    check(@"after the search field had the keyboard");
#endif
    press('p'); check(@"row picked");

    style(UIUserInterfaceStyleDark, UIAccessibilityContrastNormal);
    check(@"dark");
    check_deletes(@", dark");
    __block NSData *p;
    on_main(^{ p = picture(); });
    verdict(brightness(p) < 90, @"the page follows the system to dark");
    style(UIUserInterfaceStyleDark, UIAccessibilityContrastHigh); check(@"dark, more contrast");
    press('f');
    style(UIUserInterfaceStyleLight, UIAccessibilityContrastNormal);
    press('b');
    check(@"light, turned while under a form");
    on_main(^{ p = picture(); });
    verdict(brightness(p) > 160, @"the page follows the system to light");
    press('t'); check(@"red tint"); press('t'); press('t');

    dispatch_block_t short_of_memory = ^{
        note(UIApplicationDidReceiveMemoryWarningNotification);
        [window().rootViewController didReceiveMemoryWarning];
        bk_reclaim_memory(root_canvas().bkHandle);
    };
    on_main(short_of_memory); check(@"memory warning");
    on_main(^{ tab(1); });
    settle();
    on_main(short_of_memory);
    settle();
    check_at_once(@"tab with a list after a memory warning", 1, ^{ tab(0); });
    press('f');
    on_main(^{ leave(); });
    rest(0.3);
    on_main(^{ come_back(); });
    settle();
    press('b'); check(@"list that was under a form in the background");
    on_main(^{ leave(); });
    rest(0.3);
    check_at_once(@"picture for the app switcher", 1, ^{});
    on_main(^{ come_back(); });
    check(@"back from the background");
    on_main(^{ leave(); });
    rest(0.3);
    __block int frames, tiles;
    __block uint32_t tail = UINT32_MAX;
    on_main(^{
        frames = atomic_load(&g_frames);
        tiles = atomic_load(&g_drawn);
        g_ticks = 0;
        BkWindowSlot *slot = bk_slot_get(root_canvas().bkHandle);
        if (!slot) return;
        tail = slot->ev_tail;
        key('k');
        bk_app_wake();
    });
    rest(0.5);
    on_main(^{
        frames = atomic_load(&g_frames) - frames;
        tiles = atomic_load(&g_drawn) - tiles;
        // Entering the method alone does not prove the app polled its key before resuming.
        BkWindowSlot *slot = bk_slot_get(root_canvas().bkHandle);
        BOOL polled = slot && tail != UINT32_MAX && slot->ev_tail != tail && slot->ev_tail == slot->ev_head;
        verdict(g_ticks == 1 && polled && frames == 0 && tiles == 0,
                [NSString stringWithFormat:@"an app with sound in the background: %d tick, events read %s, %d frames, %d tiles",
                                           g_ticks, polled ? "yes" : "no", frames, tiles]);
        come_back();
    });
    check(@"rows that went away in the background");
    press('n');

    __block double kept, fresh;
    resize(420, 900); check(@"narrow window");
    resize(900, 640); check(@"wide window");
    on_main(^{ tab(2); });
    check(@"split view");
    press('p'); check(@"split view, row picked");
    scroll_page(300);
    press('t'); on_main(^{ kept = page_at(); });
    press('u'); on_main(^{ fresh = page_at(); });
    if (size_of_window().width >= 700.0) // a phone has no second column, and its window keeps its size
        verdict(fabs(kept - 300.0) < 1.0 && fabs(fresh) < 1.0,
                [NSString stringWithFormat:@"split view: the second column stands at %.0f, and at %.0f with another row", kept, fresh]);
    press('p'); press('t'); press('t');
    check_again_at_once(@"split view, the same page at once", NO);
    check_again_at_once(@"split view, the same page at once, back by the user", YES);
    resize(520, 800); check(@"split view, narrow");
    resize(1000, 700); check(@"split view, wide again");
    if (size_of_window().width >= 700.0) check_fold();
    on_main(^{ tab(0); });
    settle();
}

static NSString *argument(NSString *name) {
    NSArray<NSString *> *a = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [a indexOfObject:name];
    return (i != NSNotFound && i + 1 < a.count) ? a[i + 1] : nil;
}

__attribute__((constructor)) static void start(void) {
    g_out = argument(@"--tile-jumps-out");
    if (!g_out) return;
    // Where the copy with tiles puts its pictures. This copy is the one without.
    NSString *tiled = argument(@"--tile-jumps-untiled");
    g_covered = argument(@"--tile-jumps-covered").intValue;
    g_seen = [NSMutableArray array];
    dispatch_async(dispatch_get_main_queue(), ^{ rest_start(); });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        settle();
        if (tiled) {
            on_main(^{ bk_tiled_scroll_set_enabled(0); draw_anew(); });
        }
        style(UIUserInterfaceStyleLight, UIAccessibilityContrastNormal);
        steps();
        if (tiled) {
            compare_with(tiled);
            on_main(^{ bk_tiled_scroll_set_enabled(1); draw_anew(); });
            check(@"tiles on again");
        }
        say([NSString stringWithFormat:@"TILE_JUMPS_%@: %d of %d checks bad", g_bad ? @"FAIL" : @"PASS", g_bad, g_checks]);
    });
}
