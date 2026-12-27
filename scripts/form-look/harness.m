// Linked into the app of scripts/test-ios-form-look.sh. Looks at what a person sees of the app's list and form: the
// PIXELS the page has drawn, the real UIKit controls, and the elements VoiceOver stops at. Once at the default text
// size with and without `app.tint`, and once at the largest one. This Mac has no text sizes for its iPhone apps, so
// the test gives them to +preferredFontForTextStyle:, which is where BloodKit asks for them.
#import <UIKit/UIKit.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <libproc.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

static int g_bad = 0, g_checks = 0;
static double g_size = 1.0; // of text, 1.0 is the default

static NSString *argument(NSString *name) {
    NSArray<NSString *> *a = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [a indexOfObject:name];
    return (i != NSNotFound && i + 1 < a.count) ? a[i + 1] : nil;
}
static NSString *outFile(NSString *name) { return [argument(@"--form-look-out") stringByAppendingPathComponent:name]; }

static void say(NSString *s) {
    static FILE *f = NULL;
    if (!f) f = fopen(outFile(@"log.txt").UTF8String, "w");
    if (f) { fprintf(f, "%s\n", s.UTF8String); fflush(f); }
}
static void check(BOOL ok, NSString *what, NSString *found) {
    g_checks++;
    if (!ok) g_bad++;
    say([NSString stringWithFormat:@"%@ %@ (%@)", ok ? @"ok  " : @"BAD ", what, found]);
}
static void onMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }

// The compiler wants iOS 18 for asking, which the app answers on iOS 17 too
@protocol AskAt
- (id)accessibilityHitTest:(CGPoint)point withEvent:(UIEvent *)event;
@end

// MARK: What the app asks the system for

@implementation UIFont (FormLook)
+ (UIFont *)formLook_preferredFontForTextStyle:(UIFontTextStyle)style {
    UIFont *f = [self formLook_preferredFontForTextStyle:style];
    return g_size == 1.0 ? f : [f fontWithSize:round(f.pointSize * g_size)];
}
@end

static char kTexture;
@implementation CAMetalLayer (FormLook)
- (void)formLook_setFramebufferOnly:(BOOL)on { (void)on; [self formLook_setFramebufferOnly:NO]; } // so that it can be read
- (id<CAMetalDrawable>)formLook_nextDrawable {
    id<CAMetalDrawable> d = [self formLook_nextDrawable];
    objc_setAssociatedObject(self, &kTexture, d.texture, OBJC_ASSOCIATION_RETAIN);
    return d;
}
@end

static NSMutableArray<NSString *> *g_told; // where the host sent VoiceOver
void form_look_tell(UIAccessibilityNotifications n, id what);
void form_look_tell(UIAccessibilityNotifications n, id what) {
    if ([what isKindOfClass:NSObject.class] && ![what isKindOfClass:NSString.class] && [what accessibilityLabel]) [g_told addObject:[what accessibilityLabel]];
    UIAccessibilityPostNotification(n, what);
}

static BOOL g_flick = NO; // the page still moves after a finger
@implementation UIScrollView (FormLook)
- (BOOL)formLook_isDecelerating { return g_flick || [self formLook_isDecelerating]; }
@end

static void swap(Class cls, SEL a, SEL b) { method_exchangeImplementations(class_getInstanceMethod(cls, a), class_getInstanceMethod(cls, b)); }

// MARK: Finding things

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
static void controllers(UIViewController *v, Class cls, NSMutableArray *out) {
    if ([v isKindOfClass:cls]) [out addObject:v];
    for (UIViewController *c in v.childViewControllers) controllers(c, cls, out);
}
static UIScrollView *page(void) {
    NSMutableArray *all = [NSMutableArray array];
    collect(mainWindow(), NSClassFromString(@"BKIOSHostedScrollView"), all);
    for (UIScrollView *sv in all) if (sv.bounds.size.height > 200.0) return sv;
    return nil;
}
static BKIOSCanvasView *canvas(void) { return [page() valueForKey:@"bkCanvasView"]; }

typedef struct { CGRect frame; int times; } Read;
/// How often VoiceOver reads this, and where the page has drawn it. A UIKit control counts, but its place doesn't.
static Read readings(NSString *text) {
    Read r = { CGRectNull, 0 };
    for (NSObject *el in canvas().accessibilityElements) {
        if (![el.accessibilityLabel isEqualToString:text]) continue;
        r.times++;
        if (![el isKindOfClass:UIView.class]) r.frame = ((UIAccessibilityElement *)el).accessibilityFrameInContainerSpace;
    }
    return r;
}
static NSObject *element(NSString *text) {
    for (NSObject *el in canvas().accessibilityElements) if ([el.accessibilityLabel isEqualToString:text]) return el;
    return nil;
}
/// VoiceOver's rotor goes from section to section by these, and skips the rows and footers between them.
static void headings(NSArray<NSString *> *want, NSArray<NSString *> *texts, NSString *how) {
    onMain(^{
        NSMutableArray *bad = [NSMutableArray array];
        for (NSString *t in [want arrayByAddingObjectsFromArray:texts]) {
            UIAccessibilityTraits both = UIAccessibilityTraitHeader | UIAccessibilityTraitStaticText;
            UIAccessibilityTraits is = element(t).accessibilityTraits & both;
            if (!element(t) || is != ([want containsObject:t] ? both : UIAccessibilityTraitStaticText)) [bad addObject:[NSString stringWithFormat:@"%@ has %llu", t, is]];
        }
        for (NSObject *el in canvas().accessibilityElements) if ((el.accessibilityTraits & UIAccessibilityTraitHeader) && ![want containsObject:el.accessibilityLabel]) [bad addObject:[NSString stringWithFormat:@"%@ is one too", el.accessibilityLabel]];
        check(bad.count == 0, [NSString stringWithFormat:@"VoiceOver has the titles of %@ as headings, and only those", how], [bad componentsJoinedByString:@", "]);
    });
}
/// The part of the page that no bar and no keyboard covers, in the points of its content.
static CGRect seen(void) { UIScrollView *p = page(); return UIEdgeInsetsInsetRect(p.bounds, p.adjustedContentInset); }
static BOOL isSeen(NSString *text) {
    CGRect f = readings(text).frame;
    return !CGRectIsNull(f) && CGRectContainsRect(CGRectInset(seen(), 0, -0.5), [page() convertRect:f fromView:canvas()]);
}
static UIView *control(Class cls) {
    NSMutableArray *a = [NSMutableArray array];
    collect(mainWindow(), cls, a);
    return a.firstObject;
}

// MARK: Pixels

typedef struct { int w, h; double scale; NSMutableData *px; } Shot;
typedef struct { int r, g, b; } RGB;

/// What the page has drawn, without the UIKit controls that lie over it.
static Shot shoot(NSString *name) {
    Shot s = {0};
    id<MTLTexture> t = objc_getAssociatedObject([canvas() valueForKey:@"metalLayer"], &kTexture);
    if (!t) return s;
    id<MTLCommandQueue> q = [t.device newCommandQueue];
    id<MTLCommandBuffer> cb = [q commandBuffer];
    NSUInteger stride = t.width * 4;
    id<MTLBuffer> buf = [t.device newBufferWithLength:stride * t.height options:MTLResourceStorageModeShared];
    id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
    [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(t.width, t.height, 1)
              toBuffer:buf destinationOffset:0 destinationBytesPerRow:stride destinationBytesPerImage:stride * t.height];
    [e endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    s.w = (int)t.width; s.h = (int)t.height;
    s.scale = (double)t.width / canvas().bounds.size.width;
    s.px = [NSMutableData dataWithBytes:buf.contents length:stride * t.height];
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(s.px.mutableBytes, t.width, t.height, 8, stride, cs, kCGBitmapByteOrder32Little | (uint32_t)kCGImageAlphaNoneSkipFirst);
    CGImageRef im = CGBitmapContextCreateImage(c);
    [UIImagePNGRepresentation([UIImage imageWithCGImage:im]) writeToFile:outFile([name stringByAppendingString:@".png"]) atomically:YES];
    CGImageRelease(im); CGContextRelease(c); CGColorSpaceRelease(cs);
    return s;
}
static RGB at(Shot s, double x, double y) {
    int px = (int)(x * s.scale), py = (int)(y * s.scale);
    if (px < 0 || py < 0 || px >= s.w || py >= s.h) return (RGB){-1, -1, -1};
    const uint8_t *p = (const uint8_t *)s.px.bytes + ((size_t)py * (size_t)s.w + (size_t)px) * 4;
    return (RGB){p[2], p[1], p[0]};
}
static BOOL near(RGB a, RGB b, int by) { return abs(a.r - b.r) <= by && abs(a.g - b.g) <= by && abs(a.b - b.b) <= by; }
static NSString *rgb(RGB c) { return [NSString stringWithFormat:@"%d,%d,%d", c.r, c.g, c.b]; }
static RGB ofColor(UIColor *c) {
    CGFloat r = -1, g = -1, b = -1, a = 0;
    [[c resolvedColorWithTraitCollection:canvas().traitCollection] getRed:&r green:&g blue:&b alpha:&a];
    return (RGB){(int)lround(r * 255.0), (int)lround(g * 255.0), (int)lround(b * 255.0)};
}
/// How many of the points of `r` have this colour, in percent.
static double share(Shot s, CGRect r, RGB c, int by) {
    int n = 0, hit = 0;
    for (double y = CGRectGetMinY(r); y < CGRectGetMaxY(r); y += 0.5)
        for (double x = CGRectGetMinX(r); x < CGRectGetMaxX(r); x += 0.5) { n++; hit += near(at(s, x, y), c, by); }
    return n ? 100.0 * hit / n : 0.0;
}
/// Lines of text in `r`: bands that hold ink, with bands without any between them.
static int linesOfText(Shot s, CGRect r) {
    RGB paper = at(s, CGRectGetMinX(r) + 1.0, CGRectGetMinY(r) + 1.0);
    int n = 0;
    BOOL in = NO;
    for (double y = CGRectGetMinY(r); y < CGRectGetMaxY(r); y += 0.5) {
        BOOL ink = NO;
        for (double x = CGRectGetMinX(r); x < CGRectGetMaxX(r) && !ink; x += 0.5) ink = !near(at(s, x, y), paper, 90);
        if (ink && !in) n++;
        in = ink;
    }
    return n;
}

// MARK: The test

/// To the top of the page, or to its end.
static void scrollTo(BOOL end) {
    onMain(^{
        UIScrollView *p = page();
        UIEdgeInsets in = p.adjustedContentInset;
        p.contentOffset = CGPointMake(0, end ? p.contentSize.height + in.bottom - p.bounds.size.height : -in.top);
    });
    rest(0.8);
}
static void tab(NSUInteger i) {
    onMain(^{
        NSMutableArray *a = [NSMutableArray array];
        controllers(mainWindow().rootViewController, UITabBarController.class, a);
        UITabBarController *t = a.firstObject;
        t.selectedIndex = i;
        [t.delegate tabBarController:t didSelectViewController:t.selectedViewController];
    });
    rest(1.2);
}
static void toggleTint(void) {
    onMain(^{ [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationSignificantTimeChangeNotification object:UIApplication.sharedApplication]; });
    rest(0.8);
}
static void textSize(double size) {
    onMain(^{
        g_size = size;
        [NSNotificationCenter.defaultCenter postNotificationName:UIContentSizeCategoryDidChangeNotification object:UIApplication.sharedApplication];
    });
    rest(1.0);
}

static void pictures(void) {
    onMain(^{
        Shot s = shoot(@"rows");
        // The picture is red, 36 pt high and wide, and starts the row
        CGRect row = readings(@"Picture").frame, none = readings(@"Placeholder").frame;
        RGB red = {255, 0, 0};
        double cy = CGRectGetMidY(row), left = -1;
        for (double x = 0.0; x < CGRectGetMaxX(row) && left < 0; x += 0.5) if (near(at(s, x, cy - 12.0), red, 24)) left = x;
        double whole = share(s, CGRectMake(left + 4.0, cy - 14.0, 28.0, 28.0), red, 24);
        check(left > 0 && whole == 100.0, @"a picture in a row has nothing on top of it", [NSString stringWithFormat:@"%.1f%% of it is the picture", left > 0 ? whole : 0.0]);
        // The placeholder is a faint grey with a symbol in it
        double py = CGRectGetMidY(none);
        RGB paper = at(s, left - 8.0, py), fill = at(s, left + 4.0, py - 12.0);
        double symbol = 100.0 - share(s, CGRectMake(left + 6.0, py - 12.0, 24.0, 24.0), fill, 10);
        int darker = paper.r - fill.r;
        check(left > 0 && darker > 10 && darker < 60 && abs(fill.r - fill.b) < 12 && symbol > 5.0, @"a row without its picture has a faint grey one with a symbol",
              [NSString stringWithFormat:@"%@ on %@, %.0f%% symbol", rgb(fill), rgb(paper), symbol]);
    });
}

static void tinted(NSString *name, RGB want) {
    onMain(^{
        Shot s = shoot([@"form-" stringByAppendingString:name]);
        UISlider *sl = (UISlider *)control(UISlider.class);
        RGB track = ofColor(sl.minimumTrackTintColor);
        check(sl && near(track, want, 3), [NSString stringWithFormat:@"the slider is %@", name], rgb(track));
        CGRect row = readings(@"History").frame;
        double badge = share(s, CGRectMake(CGRectGetMinX(row), CGRectGetMidY(row) - 15.0, 60.0, 30.0), want, 6);
        check(badge > 15.0, [NSString stringWithFormat:@"the icon of a link row is %@", name], [NSString stringWithFormat:@"%.0f%% of its place", badge]);
    });
}

static void readOnce(void) {
    onMain(^{
        for (NSString *t in @[@"History", @"Level", @"Water Now", @"Delete Plant", @"Favourite", @"Colour", @"Photo", @"Loading", @"Place", @"Hall 0"]) {
            int n = readings(t).times;
            check(n == 1, [NSString stringWithFormat:@"VoiceOver reads \"%@\" once", t], [NSString stringWithFormat:@"%d times", n]);
        }
        int value = readings(@"Waterings, 3").times, name = readings(@"Waterings").times; // the second one is the stepper's own
        check(value == 1 && name == 1, @"VoiceOver reads the value of a stepper with its name", [NSString stringWithFormat:@"%d and %d times", value, name]);
    });
}

static CGRect onPage(UIView *v) { return [canvas() convertRect:v.bounds fromView:v]; }

/// VoiceOver goes from row to row, also to the ones that are scrolled away, and a finger finds a row at its label.
static void reachable(void) {
    onMain(^{
        for (NSString *t in @[@"Holiday", @"Note", @"Repeat", @"Days"]) {
            int n = readings(t).times;
            check(n == 1, [NSString stringWithFormat:@"VoiceOver can go to \"%@\" far below", t], [NSString stringWithFormat:@"%d elements", n]);
        }
        int texts = 0;
        for (NSObject *el in canvas().accessibilityElements) texts += [el.accessibilityValue isEqualToString:@"It rained"];
        check(texts == 1, @"VoiceOver can go to a text area without a name far below", [NSString stringWithFormat:@"%d elements", texts]);
        NSDictionary<NSString *, Class> *rows = @{@"Favourite": UISwitch.class, @"Colour": UIColorWell.class, @"Level": UISlider.class, @"Loading": NSClassFromString(@"BKIOSHostedSpinner")};
        for (NSString *t in rows) {
            UIView *v = control(rows[t]);
            CGRect f = onPage(v);
            NSObject *at = [(id<AskAt>)canvas() accessibilityHitTest:CGPointMake(70.0, CGRectGetMidY(f)) withEvent:nil];
            while (at && !at.accessibilityLabel && [at isKindOfClass:UIView.class]) at = ((UIView *)at).superview;
            CGPoint press = [canvas() convertPoint:v.accessibilityActivationPoint fromCoordinateSpace:v.window.screen.coordinateSpace];
            check([at.accessibilityLabel isEqualToString:t] && CGRectGetWidth(v.accessibilityFrame) > 330.0,
                  [NSString stringWithFormat:@"a finger on the label \"%@\" finds the row", t],
                  [NSString stringWithFormat:@"%@, %.0f pt wide", at.accessibilityLabel, CGRectGetWidth(v.accessibilityFrame)]);
            check(CGRectContainsPoint(CGRectInset(f, -1.0, -1.0), press), [NSString stringWithFormat:@"a double-tap on \"%@\" presses the control", t],
                  [NSString stringWithFormat:@"at %@ in %@", NSStringFromCGPoint(press), NSStringFromCGRect(f)]);
        }
        for (NSObject *el in [canvas().accessibilityElements copy]) if ([el.accessibilityLabel isEqualToString:@"Holiday"]) [el accessibilityElementDidBecomeFocused];
    });
    rest(1.0);
    onMain(^{
        NSObject *found = nil;
        for (NSObject *el in canvas().accessibilityElements) if ([el.accessibilityLabel isEqualToString:@"Holiday"]) found = el;
        BOOL is = [found isKindOfClass:UISwitch.class];
        CGRect f = is ? onPage((UIView *)found) : CGRectZero;
        check(is && CGRectContainsRect(canvas().bounds, f), @"a row that VoiceOver goes to scrolls in, and is the switch then", [NSString stringWithFormat:@"%@ at %@", found.class, NSStringFromCGRect(f)]);
        check(readings(@"Favourite").times == 1, @"the rows above it are still there for VoiceOver", [NSString stringWithFormat:@"%d elements", readings(@"Favourite").times]);
    });
    scrollTo(NO);
}

static void largest(void) {
    NSString *text = @"WATER THE PLANTS IN THE KITCHEN AND THE HALL AND THEN THE ONES AT THE WINDOW";
    onMain(^{
        // A UIDatePicker has the label too, but its parts, where VoiceOver stops, don't say it
        CGRect due = readings(@"Due date").frame;
        UIView *dp = control(UIDatePicker.class);
        CGRect d = [canvas() convertRect:dp.bounds fromView:dp];
        check(dp && CGRectGetHeight(due) > 45.0 && !CGRectIntersectsRect(due, d), @"the date's label is as large as the text size asks, and not under its picker",
              [NSString stringWithFormat:@"label %@ picker %@", NSStringFromCGRect(due), NSStringFromCGRect(d)]);
        page().contentOffset = CGPointMake(0, page().contentOffset.y + CGRectGetMinY(readings(text).frame) - 200.0);
    });
    rest(1.0);
    onMain(^{
        Shot s = shoot(@"form-largest");
        CGRect p = readings(text).frame, next = readings(@"Water Now").frame;
        UIFont *f = [UIFont systemFontOfSize:round(16.0 * g_size)];
        CGRect all = [text boundingRectWithSize:CGSizeMake(CGRectGetWidth(p), 1e5) options:NSStringDrawingUsesLineFragmentOrigin attributes:@{NSFontAttributeName: f} context:nil];
        int want = (int)lround(all.size.height / f.lineHeight), lines = linesOfText(s, p);
        check(lines == want && CGRectGetMaxY(p) < s.h / s.scale, @"all lines of a paragraph are there at the largest text size", [NSString stringWithFormat:@"%d lines, UIKit makes %d", lines, want]);
        check(CGRectGetMaxY(p) <= CGRectGetMinY(next), @"the paragraph ends above the next row", [NSString stringWithFormat:@"at %.0f, and the row starts at %.0f", CGRectGetMaxY(p), CGRectGetMinY(next)]);
        check(fabs(CGRectGetHeight(next) - 92.0) < 1.0, @"a button's row is as high as SwiftUI's", [NSString stringWithFormat:@"%.0f pt", CGRectGetHeight(next)]);
    });
}

/// The choice of a picker is UIKit's own label: all of its lines are inside the button and the button is not cut off.
static void wholeChoice(void) {
    scrollTo(YES);
    onMain(^{
        UIButton *b = nil;
        NSMutableArray *all = [NSMutableArray array];
        collect(mainWindow(), NSClassFromString(@"BKIOSHostedMenuButton"), all);
        for (UIButton *x in all) if ([x.accessibilityLabel isEqualToString:@"Repeat"]) b = x;
        [b layoutIfNeeded];
        UILabel *l = b.titleLabel;
        CGRect f = [b convertRect:l.bounds fromView:l];
        double need = [l sizeThatFits:CGSizeMake(CGRectGetWidth(l.bounds) + 0.5, 1e5)].height;
        CGRect shown = [canvas() convertRect:b.superview.bounds fromView:b.superview];
        check(b && fabs(l.font.pointSize - 17.0 * g_size) < 1.0 && CGRectGetHeight(f) >= need - 1.0 && CGRectGetMinY(f) >= -0.5 && CGRectGetMaxY(f) <= CGRectGetHeight(b.bounds) + 0.5 && CGRectContainsRect(shown, onPage(l)),
              [NSString stringWithFormat:@"a picker shows all of its choice at %.0f pt", 17.0 * g_size],
              [NSString stringWithFormat:@"its text needs %.0f pt and has %.0f in a button of %.0f, chevron %.0f, font %.0f", need, CGRectGetHeight(f), CGRectGetHeight(b.bounds), CGRectGetWidth(b.imageView.bounds), l.font.pointSize]);
    });
    scrollTo(NO);
}

static void keyboard(double height) {
    onMain(^{
        UIWindow *w = page().window;
        CGRect f = CGRectMake(0, w.bounds.size.height - height, w.bounds.size.width, height);
        [NSNotificationCenter.defaultCenter postNotificationName:height > 0.0 ? UIKeyboardWillChangeFrameNotification : UIKeyboardWillHideNotification object:nil
            userInfo:@{UIKeyboardAnimationDurationUserInfoKey: @0.25, UIKeyboardFrameEndUserInfoKey: [NSValue valueWithCGRect:f]}];
    });
    rest(0.8);
}

/// VoiceOver goes to a row that is on the screen, but under the tab bar or the keyboard.
static void underABar(void) {
    for (NSString *bar in @[@"tab bar", @"keyboard"]) {
        __block UIView *field = nil;
        if ([bar isEqualToString:@"keyboard"]) {
            scrollTo(YES);
            onMain(^{ field = control(NSClassFromString(@"BKIOSHostedTextField")); [field becomeFirstResponder]; });
            keyboard(336.0);
            scrollTo(NO);
        }
        __block NSString *under;
        onMain(^{ // the middle of the first row that ends below what is seen comes 20 pt below it
            for (int i = 1; i <= 40 && !under; i++) {
                NSString *t = [NSString stringWithFormat:@"Plant %d", i];
                CGRect f = [page() convertRect:readings(t).frame fromView:canvas()];
                if (CGRectIsNull(readings(t).frame) || CGRectGetMidY(f) < CGRectGetMaxY(seen())) continue;
                under = t;
                page().contentOffset = CGPointMake(0, page().contentOffset.y + CGRectGetMidY(f) - CGRectGetMaxY(seen()) - 20.0);
            }
        });
        rest(0.8);
        __block BOOL before, onScreen;
        onMain(^{
            before = isSeen(under);
            onScreen = CGRectGetMidY(readings(under).frame) < CGRectGetMaxY(canvas().bounds);
            [element(under) accessibilityElementDidBecomeFocused];
        });
        rest(0.8);
        onMain(^{
            check(under && onScreen && !before && isSeen(under) && (!field || page().adjustedContentInset.bottom >= 336.0),
                  [NSString stringWithFormat:@"a row under the %@ that VoiceOver goes to scrolls clear of it", bar],
                  [NSString stringWithFormat:@"%@ at %@, %.0f pt are covered", under, NSStringFromCGRect(readings(under).frame), page().adjustedContentInset.bottom]);
            [field resignFirstResponder];
        });
        if (field) keyboard(0.0);
        scrollTo(NO);
    }
}

/// While a finger or its flick moves the page, VoiceOver's scrolling waits, and nothing pulls the page or VoiceOver back later.
static void fingerFirst(void) {
    __block double at;
    onMain(^{
        g_flick = YES;
        at = page().contentOffset.y;
        [element(@"Plant 30") accessibilityElementDidBecomeFocused];
        check(page().contentOffset.y == at, @"VoiceOver doesn't move a page that a flick still moves", [NSString stringWithFormat:@"from %.0f to %.0f", at, page().contentOffset.y]);
        g_flick = NO;
    });
}

/// The host sends VoiceOver to what it scrolled to once, and not when a finger has scrolled since.
static void toldOnce(void) {
    onMain(^{
        [g_told removeAllObjects];
        [element(@"Plant 30") accessibilityElementDidBecomeFocused];
    });
    rest(0.8);
    onMain(^{
        check([g_told isEqualToArray:@[@"Plant 30"]], @"VoiceOver is sent once to the row it scrolled to", [g_told componentsJoinedByString:@", "]);
        [g_told removeAllObjects];
        [element(@"Plant 2") accessibilityElementDidBecomeFocused];
        [page().delegate scrollViewWillBeginDragging:page()];
    });
    rest(0.8);
    onMain(^{
        check(g_told.count == 0, @"VoiceOver is not sent back to a row when a finger has taken the page", [g_told componentsJoinedByString:@", "]);
    });
    scrollTo(NO);
}

/// A paragraph higher than what the keyboard leaves of the page: VoiceOver goes to it once, and again without moving
/// anything, now or when the page is scrolled next.
static void higherThanThePage(void) {
    NSString *text = @"WATER THE PLANTS IN THE KITCHEN AND THE HALL AND THEN THE ONES AT THE WINDOW";
    scrollTo(YES);
    __block UIView *field;
    onMain(^{ field = control(NSClassFromString(@"BKIOSHostedTextField")); [field becomeFirstResponder]; });
    keyboard(560.0); // the middle of the paragraph is below what is left
    onMain(^{ [element(text) accessibilityElementDidBecomeFocused]; });
    rest(0.8);
    __block double at;
    onMain(^{
        at = page().contentOffset.y;
        [g_told removeAllObjects];
        [element(text) accessibilityElementDidBecomeFocused];
        check(CGRectGetHeight(readings(text).frame) > 2.0 * CGRectGetHeight(seen()) && page().contentOffset.y == at, @"a paragraph higher than the page stays when VoiceOver is at it",
              [NSString stringWithFormat:@"%.0f pt of %.0f, from %.0f to %.0f", CGRectGetHeight(readings(text).frame), CGRectGetHeight(seen()), at, page().contentOffset.y]);
        page().contentOffset = CGPointMake(0, at + 60.0);
    });
    rest(0.8);
    onMain(^{
        check(g_told.count == 0, @"VoiceOver is not sent to it again when the page is scrolled next", [g_told componentsJoinedByString:@", "]);
        [field resignFirstResponder];
    });
    keyboard(0.0);
    scrollTo(NO);
}

/// The field with the cursor scrolls out and in again: it keeps the cursor, and the page stays where the finger left it.
static void editedField(void) {
    scrollTo(YES);
    __block UITextField *field;
    onMain(^{ field = (UITextField *)control(NSClassFromString(@"BKIOSHostedTextField")); [field becomeFirstResponder]; });
    rest(1.0);
    __block double at;
    onMain(^{ at = page().contentOffset.y; });
    scrollTo(NO);
    onMain(^{ check(field.isFirstResponder, @"a field that is scrolled away keeps the cursor", field.isFirstResponder ? @"it does" : @"it lost it"); });
    onMain(^{ page().contentOffset = CGPointMake(0, at); });
    rest(1.2);
    onMain(^{
        check(at > 1000.0 && fabs(page().contentOffset.y - at) < 1.0, @"the page doesn't jump when the edited field comes back", [NSString stringWithFormat:@"%.0f, was %.0f", page().contentOffset.y, at]);
        [field resignFirstResponder];
    });
    rest(0.5);
    scrollTo(NO);
}

/// A switch above takes the edited field out of the form while it is scrolled away: the cursor and the keyboard go with it.
static void removedField(void) {
    scrollTo(YES);
    __block UITextField *field;
    onMain(^{ field = (UITextField *)control(NSClassFromString(@"BKIOSHostedTextField")); [field becomeFirstResponder]; });
    rest(1.0);
    scrollTo(NO);
    __block BOOL had;
    onMain(^{ had = field.isFirstResponder; });
    for (int i = 0; i < 2; i++) { // off, and on again for the next tests
        onMain(^{
            NSMutableArray<UISwitch *> *all = [NSMutableArray array];
            collect(mainWindow(), UISwitch.class, all);
            UISwitch *sw = nil;
            for (UISwitch *x in all) if ([x.accessibilityLabel isEqualToString:@"Favourite"]) sw = x;
            [sw setOn:!sw.on animated:NO];
            [sw sendActionsForControlEvents:UIControlEventValueChanged];
        });
        rest(0.8);
        if (i == 0) onMain(^{ check(field && had && !field.isFirstResponder, @"a field that the app takes away gives up the cursor", field.isFirstResponder ? @"it has it" : had ? @"it did" : @"it had none"); });
    }
}

/// A list in sections: VoiceOver is sent to a header that it scrolled to, though other rows are on the page then.
static void headers(NSString *how) {
    scrollTo(NO);
    for (NSString *t in @[@"ROOM 2", @"ROOM 3"]) {
        __block BOOL covered = NO;
        for (int i = 0; i < 60 && !covered; i++) {
            onMain(^{ page().contentOffset = CGPointMake(0, page().contentOffset.y + 40.0); });
            rest(0.1);
            onMain(^{ covered = element(t) != nil && !isSeen(t); if (element(t) && !covered) page().contentOffset = CGPointMake(0, page().contentOffset.y - 60.0); });
        }
        rest(0.5);
        onMain(^{ [g_told removeAllObjects]; [element(t) accessibilityElementDidBecomeFocused]; });
        rest(0.8);
        onMain(^{
            check(covered && isSeen(t) && [g_told isEqualToArray:@[t]], [NSString stringWithFormat:@"VoiceOver is sent to the header \"%@\" it scrolled to, %@", t, how],
                  [NSString stringWithFormat:@"told \"%@\", at %@", [g_told componentsJoinedByString:@", "], NSStringFromCGRect(readings(t).frame)]);
        });
    }
}

/// VoiceOver goes through a list from one element to the next, and back, as with swipes. At the largest text size a row is
/// almost half as high as the screen, and the first one is barely more than half in sight.
static void walk(void) {
    NSString *(^plant)(int, int) = ^(int n, int room) { return [NSString stringWithFormat:@"The tall plant %d in room %d of the house, In the corner by the window", n, room]; };
    textSize(53.0 / 17.0);
    for (int step = 1; step >= -1; step -= 2) {
        __block NSString *at = plant(3, step > 0 ? 1 : 4);
        NSString *last = step > 0 ? plant(6, 4) : @"ROOM 1";
        scrollTo(step < 0);
        for (int i = 0; i < 2; i++) { // the second time it is a row of the list as it is there
            onMain(^{
                if (!element(at)) { page().contentOffset = CGPointMake(0, page().contentOffset.y + step * 300.0); return; }
                double middle = CGRectGetMidY([page() convertRect:readings(at).frame fromView:canvas()]);
                double edge = step > 0 ? CGRectGetMaxY(seen()) - 10.0 : CGRectGetMinY(seen()) + 10.0;
                page().contentOffset = CGPointMake(0, page().contentOffset.y + middle - edge);
            });
            rest(0.8);
        }
        __block double high;
        __block int n = 1;
        onMain(^{ high = CGRectGetHeight(readings(at).frame); [element(at) accessibilityElementDidBecomeFocused]; });
        rest(0.3);
        __block BOOL end = NO;
        while (!end && n < 50) {
            __block BOOL moved = NO;
            onMain(^{
                NSArray<NSObject *> *all = canvas().accessibilityElements;
                NSUInteger i = [all indexOfObjectPassingTest:^BOOL(NSObject *el, NSUInteger k, BOOL *stop) { (void)k; (void)stop; return [el.accessibilityLabel isEqualToString:at]; }];
                if (i == NSNotFound || (step < 0 && i == 0) || (step > 0 && i + 1 == all.count)) { end = YES; return; }
                NSObject *next = all[step > 0 ? i + 1 : i - 1];
                double y = page().contentOffset.y;
                at = next.accessibilityLabel;
                n++;
                [next accessibilityElementDidBecomeFocused];
                moved = page().contentOffset.y != y;
            });
            if (moved) rest(0.1);
        }
        check(n == 25 && [at isEqualToString:last], [NSString stringWithFormat:@"VoiceOver goes through a list of high rows %@", step > 0 ? @"to its end" : @"back to its top"],
              [NSString stringWithFormat:@"%d of 25 stops, the last at \"%@\", rows of %.0f pt", n, at, high]);
    }
    textSize(1.0);
}

/// A long list in tiles: VoiceOver finds the text around the rows too, and is sent to a row it scrolled to.
static void longList(void) {
    NSString *header = @"ALL THE PLANTS OF THE HOUSE AND THE GARDEN", *footer = @"Water them once a week";
    scrollTo(NO);
    onMain(^{ check(readings(header).times == 1, @"VoiceOver reads the header of a list in tiles", [NSString stringWithFormat:@"%d times", readings(header).times]); });
    for (NSNumber *pt in @[@17.0, @53.0]) {
        if (pt.doubleValue != 17.0) { textSize(pt.doubleValue / 17.0); scrollTo(NO); }
        onMain(^{
            CGRect h = readings(header).frame, first = readings(@"Row 1").frame;
            UIFont *f = [UIFont systemFontOfSize:fmin(34.0, [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline].pointSize) weight:UIFontWeightSemibold];
            double need = [header boundingRectWithSize:CGSizeMake(CGRectGetWidth(h), 1e5) options:NSStringDrawingUsesLineFragmentOrigin attributes:@{NSFontAttributeName: f} context:nil].size.height;
            double has = CGRectGetMinY(first) - CGRectGetMinY(h);
            check(has >= need, [NSString stringWithFormat:@"a list's header has room for its lines at %@ pt", pt], [NSString stringWithFormat:@"needs %.0f pt, has %.0f", need, has]);
        });
    }
    textSize(1.0);
    onMain(^{ [g_told removeAllObjects]; CGPoint o = page().contentOffset; page().contentOffset = CGPointMake(0, o.y + 300.0); });
    rest(0.8);
    onMain(^{ [element(@"Row 2") accessibilityElementDidBecomeFocused]; });
    rest(0.8);
    onMain(^{ check([g_told isEqualToArray:@[@"Row 2"]] && isSeen(@"Row 2"), @"VoiceOver is sent to a row of a list in tiles it scrolled to", [g_told componentsJoinedByString:@", "]); });
    scrollTo(YES);
    onMain(^{ check(readings(footer).times == 1, @"VoiceOver reads the footer of a list in tiles", [NSString stringWithFormat:@"%d times", readings(footer).times]); });
    headings(@[], @[footer], @"a list whose header is scrolled away");
}

/// Instructions the app needs for a frame of a form that scrolls, the least of a few runs.
static void costOfScrolling(void) {
    double least = 1e18;
    __block CGPoint top;
    onMain(^{ top = page().contentOffset; });
    for (int run = 0; run < 5; run++) {
        struct rusage_info_v4 a, b;
        onMain(^{ page().contentOffset = CGPointMake(0, 100.0); });
        rest(0.5);
        proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&a);
        for (int i = 0; i < 120; i++) { onMain(^{ page().contentOffset = CGPointMake(0, 100.0 + (i % 60) * 8.0); }); rest(1.0 / 60.0); }
        proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&b);
        least = fmin(least, (double)(b.ri_instructions - a.ri_instructions) / 120.0);
    }
    onMain(^{ page().contentOffset = top; });
    rest(0.5);
    say([NSString stringWithFormat:@"info a form that scrolls takes %.2f million instructions a frame", least / 1e6]);
}

static void run(void) {
    for (int i = 0; i < 100; i++) {
        __block BOOL there = NO;
        onMain(^{ there = page() != nil && canvas().accessibilityElements.count > 0; });
        if (there) break;
        rest(0.1);
    }
    onMain(^{
        mainWindow().overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
        UISceneSizeRestrictions *r = mainWindow().windowScene.sizeRestrictions;
        r.minimumSize = r.maximumSize = CGSizeMake(402.0, 874.0); // an iPhone's
    });
    rest(1.5);
    pictures();
    tab(1);
    __block RGB blue;
    onMain(^{ blue = ofColor(UIColor.systemBlueColor); });
    tinted(@"blue without app.tint", blue);
    readOnce();
    headings(@[@"More", @"End"], @[@"Place", @"Hall 0"], @"a form");
    reachable();
    editedField();
    removedField();
    underABar();
    fingerFirst();
    toldOnce();
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--form-look-cost"]) costOfScrolling();
    toggleTint();
    tinted(@"orange with app.tint", (RGB){255, 128, 0});
    toggleTint();
    tinted(@"blue again after app.tint", blue);
    for (NSNumber *pt in @[@23.0, @28.0, @53.0]) { textSize(pt.doubleValue / 17.0); wholeChoice(); }
    largest();
    higherThanThePage();
    textSize(1.0);
    tab(2);
    scrollTo(NO);
    headings(@[@"ROOM 1", @"ROOM 2"], @[], @"a list");
    headers(@"drawn");
    onMain(^{ bk_tiled_scroll_set_enabled(YES); });
    scrollTo(NO);
    headings(@[@"ROOM 1", @"ROOM 2"], @[], @"a list in tiles");
    headers(@"in tiles");
    walk();
    tab(3);
    longList();
    say([NSString stringWithFormat:@"FORM_LOOK_%@: %d of %d checks bad", g_bad ? @"FAIL" : @"PASS", g_bad, g_checks]);
    exit(g_bad ? 1 : 0);
}

__attribute__((constructor)) static void start(void) {
    bk_tiled_scroll_set_enabled(NO); // the rows are drawn on the page, whose pixels the test reads
    Method a = class_getClassMethod(UIFont.class, @selector(preferredFontForTextStyle:)), b = class_getClassMethod(UIFont.class, @selector(formLook_preferredFontForTextStyle:));
    method_exchangeImplementations(a, b);
    swap(CAMetalLayer.class, @selector(setFramebufferOnly:), @selector(formLook_setFramebufferOnly:));
    swap(UIScrollView.class, @selector(isDecelerating), @selector(formLook_isDecelerating));
    g_told = [NSMutableArray array];
    swap(CAMetalLayer.class, @selector(nextDrawable), @selector(formLook_nextDrawable));
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, 120, 120, 8, 0, cs, (uint32_t)kCGImageAlphaNoneSkipLast);
    CGContextSetRGBFillColor(c, 1, 0, 0, 1);
    CGContextFillRect(c, CGRectMake(0, 0, 120, 120));
    CGImageRef im = CGBitmapContextCreateImage(c);
    [UIImagePNGRepresentation([UIImage imageWithCGImage:im]) writeToFile:outFile(@"picture.png") atomically:YES];
    CGImageRelease(im); CGContextRelease(c); CGColorSpaceRelease(cs);
    [[NSString stringWithFormat:@"%d", getpid()] writeToFile:outFile(@"pid.txt") atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ run(); });
}
