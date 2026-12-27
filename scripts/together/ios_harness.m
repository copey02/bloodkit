// Linked into the app of scripts/test-together.sh --ios, the iPhone half of mac_harness.m: a page of forms and lists of rows
// as high as their text, scrolled to a row, to its end and by a tap on the status bar, the keyboard over a form in the
// middle, a sheet, a cover and a pushed page whose controls all have the same ids, while a worker never stops sending.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

@interface BKIOSCanvasView (TogetherSnapshot)
- (UIImage *)snapshotPreviewImageForRect:(CGRect)rectPt;
@end

static int g_bad = 0;
static FILE *g_out;

static void check(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    fprintf(g_out, "%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(g_out);
}
static void part(NSString *name) { fprintf(g_out, "---- %s\n", name.UTF8String); fflush(g_out); }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }
static void command(const char *c) { bk_post_user_message(0, 900u, 0u, (const uint8_t *)c, strlen(c)); rest(0.35); }
static void onMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }

// MARK: What the app says

static UIWindow *window(void) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) if ([w.rootViewController isKindOfClass:NSClassFromString(@"BKIOSViewController")]) return w;
    }
    return nil;
}
/// The title drawn last: a tab, and a page beneath another, keep the one they had.
static void findTitle(UIViewController *vc, NSString **best) {
    if (!vc) return;
    NSString *t = vc.navigationItem.title;
    if ([t hasPrefix:@"got="] && (!*best || [t substringFromIndex:4].intValue >= [*best substringFromIndex:4].intValue)) *best = t;
    for (UIViewController *c in vc.childViewControllers) findTitle(c, best);
    findTitle(vc.presentedViewController, best);
}
static NSString *is(NSString *key) {
    __block NSString *t = nil;
    onMain(^{ NSString *b = nil; findTitle(window().rootViewController, &b); t = b; });
    for (NSString *p in [t componentsSeparatedByString:@"|"]) if ([p hasPrefix:[key stringByAppendingString:@"="]]) return [p substringFromIndex:key.length + 1u];
    return @"?";
}
static void expect(NSString *what, NSString *key, NSString *want) {
    NSString *now = nil;
    for (int i = 0; i < 100; i++) { now = is(key); if ([now isEqualToString:want]) break; rest(0.03); }
    BOOL ok = [now isEqualToString:want];
    check(ok, ok ? [NSString stringWithFormat:@"%@: %@ %@", what, key, want] : [NSString stringWithFormat:@"%@: %@ is \"%@\", not \"%@\"", what, key, now, want]);
}

// MARK: The page

static UIScrollView *findList(UIView *v) {
    if (v.hidden) return nil;
    if ([v isKindOfClass:NSClassFromString(@"BKIOSHostedScrollView")] && ((UIScrollView *)v).contentSize.height > 1500.0) {
        CGRect r = CGRectIntersection([v convertRect:v.bounds toView:nil], v.window.bounds);
        if (!CGRectIsNull(r) && r.size.width > 200.0 && r.size.height > 200.0) return (UIScrollView *)v;
    }
    // The page in front comes last
    for (UIView *s in v.subviews.reverseObjectEnumerator) { UIScrollView *f = findList(s); if (f) return f; }
    return nil;
}
static UIScrollView *list(void) { return findList(window().rootViewController.view); }
static double topInset(void) { return list().adjustedContentInset.top; }
static double viewH(void) { UIScrollView *sv = list(); return sv.bounds.size.height - sv.adjustedContentInset.top - sv.adjustedContentInset.bottom; }

typedef struct { long n; double y, h; } Row; // y from the bottom edge of the bar above the page
static Row rowOf(NSValue *v) { Row r = {-1, 0, 0}; if (v) [v getValue:&r size:sizeof r]; return r; }
static NSArray<NSValue *> *rows(void) {
    UIScrollView *sv = list();
    UIView *canvas = [sv valueForKey:@"bkCanvasView"];
    NSMutableDictionary<NSNumber *, NSValue *> *out = [NSMutableDictionary dictionary];
    for (UIAccessibilityElement *el in canvas.accessibilityElements) {
        if (![el isKindOfClass:UIAccessibilityElement.class] || ![el.accessibilityLabel hasPrefix:@"Line "]) continue;
        CGRect f = [sv convertRect:el.accessibilityFrameInContainerSpace fromView:canvas];
        Row r = {[el.accessibilityLabel substringFromIndex:5].integerValue, f.origin.y - sv.contentOffset.y - topInset(), f.size.height};
        out[@(r.n)] = [NSValue valueWithBytes:&r objCType:@encode(Row)];
    }
    return [out.allValues sortedArrayUsingComparator:^(NSValue *a, NSValue *b) { return rowOf(a).y < rowOf(b).y ? NSOrderedAscending : NSOrderedDescending; }];
}
/// The worker keeps the app drawing, so this only waits until the page stands still.
static void untilStill(void) {
    double last = NAN;
    for (int i = 0, same = 0; i < 100 && same < 6; i++) {
        __block double now = 0.0;
        onMain(^{ now = list().contentOffset.y; });
        same = now == last ? same + 1 : 0;
        last = now;
        rest(0.05);
    }
}
/// Rows on screen follow each other without a gap. `least`: how many there have to be.
static void noGaps(NSString *what, int least) {
    untilStill();
    __block int gaps = 0, n = 0;
    onMain(^{
        Row last = {-1, 0, 0};
        for (NSValue *v in rows()) {
            Row r = rowOf(v);
            if (last.n >= 0 && (last.n < 1000) == (r.n < 1000) && fabs(r.y - last.y - last.h) > 0.7) gaps++;
            last = r; n++;
        }
    });
    check(n >= least && gaps == 0, [NSString stringWithFormat:@"%@: %d rows, %d gaps", what, n, gaps]);
}
/// `from` 0: the row's top is below the bar, 0.5: its middle is that of the page.
static void rowIs(NSString *what, long n, double from) {
    untilStill();
    onMain(^{
        for (NSValue *v in rows()) {
            Row r = rowOf(v);
            if (r.n != n) continue;
            double off = from == 0.0 ? r.y : r.y + r.h / 2.0 - viewH() / 2.0;
            check(fabs(off) < 1.1, [NSString stringWithFormat:@"%@: line %ld is off by %.1f", what, n, off]);
            return;
        }
        check(NO, [NSString stringWithFormat:@"%@: line %ld is not on screen, offset %.1f of %.0f", what, n, list().contentOffset.y, list().contentSize.height]);
    });
}
/// As a finger that lifts.
static void jump(double y) {
    onMain(^{ list().contentOffset = CGPointMake(0, y); [list().delegate scrollViewDidEndDecelerating:list()]; });
    rest(0.4);
}
static double endOffset(void) { UIScrollView *sv = list(); return sv.contentSize.height - sv.bounds.size.height + sv.adjustedContentInset.bottom; }

/// The page ends 20 points below its last card, by the canvas pixels in window coordinates.
static void endsRight(NSString *what) {
    __block int gap = -1;
    onMain(^{
        UIScrollView *sv = list();
        UIWindow *w = sv.window;
        // On a locked Mac the window snapshot can show an older Metal frame after scrolling.
        BKIOSCanvasView *canvas = [sv valueForKey:@"bkCanvasView"];
        if (!w || canvas.window != w || canvas.hidden) return;
        UIImage *snapshot = [canvas snapshotPreviewImageForRect:canvas.bounds];
        if (!snapshot) return;
        CGRect frame = [canvas convertRect:canvas.bounds toView:w];
        UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
        f.scale = 1.0;
        f.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
        UIImage *img = [[[UIGraphicsImageRenderer alloc] initWithSize:w.bounds.size format:f] imageWithActions:^(UIGraphicsImageRendererContext *x) {
            (void)x;
            [snapshot drawInRect:frame];
        }];
        size_t W = CGImageGetWidth(img.CGImage), H = CGImageGetHeight(img.CGImage);
        NSMutableData *px = [NSMutableData dataWithLength:W * H * 4u];
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef c = CGBitmapContextCreate(px.mutableBytes, W, H, 8, W * 4u, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGContextDrawImage(c, CGRectMake(0, 0, W, H), img.CGImage);
        CGContextRelease(c);
        CGColorSpaceRelease(cs);
        CGRect box = [sv convertRect:sv.bounds toView:nil];
        int end = (int)lround([sv convertPoint:CGPointMake(0, sv.contentSize.height) toView:nil].y);
        size_t ground = (size_t)CGRectGetMinX(box) + 3, card = (size_t)CGRectGetMidX(box);
        gap = 0;
        for (int y = MIN(end, (int)H) - 1; y > (int)CGRectGetMinY(box); y--, gap++) {
            const uint8_t *a = (const uint8_t *)px.bytes + ((size_t)y * W + ground) * 4, *b = (const uint8_t *)px.bytes + ((size_t)y * W + card) * 4;
            if (abs(a[0] - b[0]) + abs(a[1] - b[1]) + abs(a[2] - b[2]) > 8 && b[0] + b[1] + b[2] > 750) break; // the card is white, the bar's edge is not
        }
    });
    if (gap < 0) { check(NO, [NSString stringWithFormat:@"%@: no snapshot of the active canvas", what]); return; }
    check(abs(gap - 20) <= 2, [NSString stringWithFormat:@"%@: %d points from the last card to the end", what, gap]);
}

static void shot(NSString *name) {
    const NSUInteger i = [NSProcessInfo.processInfo.arguments indexOfObject:@"--shots"];
    if (i == NSNotFound) return;
    NSString *to = [NSProcessInfo.processInfo.arguments[i + 1] stringByAppendingPathComponent:[NSString stringWithFormat:@"ios-%@.png", name]];
    onMain(^{
        UIWindow *w = window();
        UIViewController *top = w.rootViewController;
        while (top.presentedViewController) top = top.presentedViewController;
        UIView *v = top.view.window ?: w;
        [[[[UIGraphicsImageRenderer alloc] initWithSize:v.bounds.size] PNGDataWithActions:^(UIGraphicsImageRendererContext *x) { (void)x; [v drawViewHierarchyInRect:v.bounds afterScreenUpdates:NO]; }] writeToFile:to atomically:YES];
    });
}

// MARK: Fields and the keyboard

static UIView *findFirst(UIView *v) {
    if (v.isFirstResponder) return v;
    for (UIView *s in v.subviews) { UIView *f = findFirst(s); if (f) return f; }
    return nil;
}
static UIView *typing(void) {
    for (UIViewController *vc = window().rootViewController; vc; vc = vc.presentedViewController) {
        UIView *f = findFirst(vc.view);
        if ([f conformsToProtocol:@protocol(UITextInput)]) return f;
    }
    return nil;
}
static NSString *who(void) {
    __block NSString *s = @"nobody";
    onMain(^{ UIView *v = typing(); if (v) s = [[v valueForKey:@"text"] copy]; });
    return s;
}
static void whoIs(NSString *what, NSString *want) {
    NSString *w = nil;
    for (int i = 0; i < 100; i++) { w = who(); if ([w isEqualToString:want]) break; rest(0.03); }
    check([w isEqualToString:want], [NSString stringWithFormat:@"%@: the keyboard is with \"%@\"%@", what, w, [w isEqualToString:want] ? @"" : [NSString stringWithFormat:@", not \"%@\"", want]]);
}
/// At the end of what is there, where a tap on a phone puts the cursor. A Mac selects the text instead.
static void type(NSString *s) {
    onMain(^{ id<UITextInput> t = (id<UITextInput>)typing(); t.selectedTextRange = [t textRangeFromPosition:t.endOfDocument toPosition:t.endOfDocument]; });
    for (NSUInteger i = 0; i < s.length; i++) {
        onMain(^{ [(id<UITextInput>)typing() insertText:[s substringWithRange:NSMakeRange(i, 1)]]; });
        rest(0.02);
    }
}
static void keyboardNow(double height) {
    UIWindow *w = window();
    CGRect f = CGRectMake(0, w.bounds.size.height - height, w.bounds.size.width, height);
    [NSNotificationCenter.defaultCenter postNotificationName:height > 0 ? UIKeyboardWillChangeFrameNotification : UIKeyboardWillHideNotification
        object:nil userInfo:@{ UIKeyboardAnimationDurationUserInfoKey: @0.25, UIKeyboardFrameEndUserInfoKey: [NSValue valueWithCGRect:f] }];
}
static void aboveKeyboard(NSString *what, double height) {
    untilStill();
    onMain(^{
        UIView *t = typing();
        CGRect r = [t convertRect:t.bounds toView:nil];
        double room = window().bounds.size.height - height - CGRectGetMaxY(r);
        check(t && room >= 0.0 && r.origin.y > 60.0, [NSString stringWithFormat:@"%@: the field is %.0f points above the keyboard, %.0f from the top", what, room, r.origin.y]);
    });
}

static void findButtons(UIView *v, NSString *name, NSMutableArray<UIButton *> *into) {
    if (v.hidden) return;
    if ([v isKindOfClass:UIButton.class] && ([v.accessibilityLabel isEqualToString:name] || [((UIButton *)v).currentTitle isEqualToString:name])) [into addObject:(UIButton *)v];
    for (UIView *k in v.subviews) findButtons(k, name, into);
}
static UIViewController *presented(int depth) {
    UIViewController *vc = window().rootViewController;
    for (int i = 0; i < depth; i++) vc = vc.presentedViewController;
    return vc.isBeingPresented || vc.isBeingDismissed ? nil : vc;
}
static BOOL stands(int depth) {
    __block BOOL ok = NO;
    for (int i = 0; i < 120 && !ok; i++) { rest(0.05); onMain(^{ ok = presented(depth) != nil && window().rootViewController != nil && presented(depth).presentedViewController == nil; }); }
    rest(0.3);
    return ok;
}
/// Drawn buttons take a tap as VoiceOver gives one.
static id findElement(UIView *v, NSString *name) {
    if (v.hidden) return nil;
    NSMutableArray<UIButton *> *a = [NSMutableArray array];
    findButtons(v, name, a);
    if (a.count) return a.firstObject;
    for (id e in v.accessibilityElements) if (![e isKindOfClass:UIView.class] && [[e accessibilityLabel] isEqualToString:name] && ([e accessibilityTraits] & UIAccessibilityTraitButton)) return e;
    for (UIView *s in v.subviews) { id e = findElement(s, name); if (e) return e; }
    return nil;
}
/// What VoiceOver reads in what is presented, in its order: "name (what it is)".
static NSString *spoken(int depth) {
    NSMutableArray *out = [NSMutableArray array];
    onMain(^{
        NSMutableArray<UIView *> *todo = [NSMutableArray arrayWithObject:presented(depth).view];
        while (todo.count) {
            UIView *v = todo.firstObject;
            [todo removeObjectAtIndex:0];
            [todo addObjectsFromArray:v.subviews];
            if (![v isKindOfClass:NSClassFromString(@"BKIOSCanvasView")] || v.hidden) continue;
            for (id e in v.accessibilityElements) [out addObject:[NSString stringWithFormat:@"%@%@", [e accessibilityLabel], [e conformsToProtocol:@protocol(UITextInput)] ? @" (field)" : ([e accessibilityTraits] & UIAccessibilityTraitButton) ? @" (button)" : @""]];
        }
    });
    return [out componentsJoinedByString:@", "];
}
static void pressIn(int depth, NSString *name) {
    onMain(^{
        id e = findElement(presented(depth).view, name);
        if ([e isKindOfClass:UIButton.class]) [(UIButton *)e sendActionsForControlEvents:UIControlEventTouchUpInside]; else (void)[e accessibilityActivate];
        if (!e) check(NO, [NSString stringWithFormat:@"no %@ to press", name]);
    });
    rest(0.2);
}
static UINavigationController *navigation(UIViewController *vc) {
    if ([vc isKindOfClass:UINavigationController.class]) return (UINavigationController *)vc;
    for (UIViewController *c in vc.childViewControllers)
        if ([c isKindOfClass:UINavigationController.class]) return (UINavigationController *)c;
    return nil;
}
static void sendBarButton(UIBarButtonItem *b) {
    if (b.primaryAction) [b.primaryAction performWithSender:nil target:nil];
    else if (b.target) ((void (*)(id, SEL, id))objc_msgSend)(b.target, b.action, b);
    else check(NO, @"missing bar button action");
}
static void barButton(int depth, BOOL right) {
    __block __weak UINavigationController *stack = nil;
    __block __weak UIViewController *content = nil;
    __block __weak UIView *canvas = nil;
    onMain(^{
        stack = navigation(presented(depth));
        content = stack.topViewController;
        for (UIView *v in content.view.subviews) if ([v isKindOfClass:NSClassFromString(@"BKIOSCanvasView")]) canvas = v;
        check(stack && content && canvas, @"the presented stack owns its page and canvas");
        UINavigationItem *it = content.navigationItem;
        sendBarButton(right ? it.rightBarButtonItem : it.leftBarButtonItem);
    });
    // UIKit retains the presentation through the animation. It must go away afterwards,
    // including when a sheet with the same ID is opened again over a full-screen cover.
    __block BOOL released = NO;
    for (int i = 0; i < 120 && !released; i++) {
        rest(0.05);
        onMain(^{ released = !stack && !content && !canvas; });
    }
    check(released, @"dismissal releases the navigation stack, page and canvas");
}

// MARK: The steps

static void scrolling(void) {
    noGaps(@"opened", 3);
    shot(@"open");
    command("row"); rest(0.6);
    rowIs(@"animated to a row of the first list", 200, 0.5);
    command("more"); rest(0.6);
    rowIs(@"animated to a row of the second list, past the first", 1150, 0.0);
    noGaps(@"there", 4);
    shot(@"second-list");
    command("row"); rest(0.6);
    rowIs(@"animated back into the first", 200, 0.5);
    command("end");
    untilStill();
    onMain(^{ Row r = {-1, 0, 0}; for (NSValue *v in rows()) if (rowOf(v).n == 1299) r = rowOf(v); check(r.n == 1299 && r.y + r.h < viewH() + 1.1 && r.y > 0.0, [NSString stringWithFormat:@"to the last row: %.1f to %.1f of %.1f", r.y, r.y + r.h, viewH()]); });
    __block double end = 0.0;
    for (int i = 0; i < 4; i++) { onMain(^{ end = endOffset(); }); jump(end); }
    endsRight(@"the page");
    shot(@"end");
    onMain(^{
        SEL s = NSSelectorFromString(@"_scrollToTopIfPossible:");
        if ([list() respondsToSelector:s]) ((void (*)(id, SEL, BOOL))objc_msgSend)(list(), s, YES);
    });
    rest(1.6);
    untilStill();
    onMain(^{ check(fabs(list().contentOffset.y + topInset()) < 0.6 && rowOf(rows().firstObject).n == 0, [NSString stringWithFormat:@"a tap on the status bar: line %ld first, %.1f from the top", rowOf(rows().firstObject).n, list().contentOffset.y + topInset()]); });
    noGaps(@"at the top", 3);
}

static void keyboard(void) {
    __block int came = 0;
    id seen = [NSNotificationCenter.defaultCenter addObserverForName:nil object:nil queue:nil usingBlock:^(NSNotification *n) {
        if (![n.name isEqualToString:UITextFieldTextDidBeginEditingNotification] && ![n.name isEqualToString:UITextViewTextDidBeginEditingNotification]) return;
        came++;
        keyboardNow(336.0);
    }];
    command("last"); // at the very end, while the page stands at its top
    whoIs(@"focus_field far down the page", @"L");
    rest(0.6);
    aboveKeyboard(@"the last form", 336.0);
    type(@"ast");
    expect(@"typed while the worker sends", @"last", @"Last");
    aboveKeyboard(@"after typing", 336.0);
    shot(@"typing");
    command("focus");
    whoIs(@"back to the first form", @"P");
    rest(0.6);
    aboveKeyboard(@"the first form", 336.0);
    type(@"age");
    expect(@"typed there", @"name", @"Page");
    command("unfocus");
    onMain(^{ keyboardNow(0.0); });
    whoIs(@"unfocus", @"nobody");
    [NSNotificationCenter.defaultCenter removeObserver:seen];
    check(came == 2, [NSString stringWithFormat:@"the keyboard came %d times", came]);
    noGaps(@"the keyboard gone", 3);
}

static UISwitch *findSwitch(UIView *v) {
    if ([v isKindOfClass:UISwitch.class]) return (UISwitch *)v;
    for (UIView *child in v.subviews) { UISwitch *s = findSwitch(child); if (s) return s; }
    return nil;
}
static void controls(void) {
    command("controls");
    check(stands(1), @"the controls sheet is open");
    onMain(^{
        UISwitch *mark = findSwitch(presented(1).view);
        check(mark != nil, @"the sheet has a UIKit switch");
        mark.on = YES;
        [mark sendActionsForControlEvents:UIControlEventValueChanged];
        sendBarButton(navigation(presented(1)).topViewController.navigationItem.rightBarButtonItem);
    });
    expect(@"Save captures the new value", @"said", @"On");
    rest(0.2);
    onMain(^{
        UISwitch *mark = findSwitch(presented(1).view);
        check(mark && !mark.isOn, @"Save reset the UIKit switch");
        UIBarButtonItem *save = navigation(presented(1)).topViewController.navigationItem.rightBarButtonItem;
        sendBarButton(save);
        mark.on = YES;
        [mark sendActionsForControlEvents:UIControlEventValueChanged];
        sendBarButton(save);
        mark.on = NO;
        [mark sendActionsForControlEvents:UIControlEventValueChanged];
        mark.on = YES;
        [mark sendActionsForControlEvents:UIControlEventValueChanged];
    });
    expect(@"two saves see their own values", @"said", @"OnOffOn");
    expect(@"the last edit survives the reset", @"loud", @"true,false");
    onMain(^{ sendBarButton(navigation(presented(1)).topViewController.navigationItem.rightBarButtonItem); });
    expect(@"save that edit once", @"said", @"OnOffOnOn");
    expect(@"the draft stays reset", @"loud", @"false,false");
    command("neither");
    check(stands(0), @"the controls sheet has closed");
}

static void sheet(void) {
    command("row"); rest(0.6);
    __block double was = 0.0;
    untilStill();
    onMain(^{ was = list().contentOffset.y; });
    command("sheet");
    expect(@"the sheet", @"open", @"true,false");
    check(stands(1), @"it is there");
    whoIs(@"focus_field with the sheet it opens", @"H");
    type(@"i");
    expect(@"typed in the sheet", @"sheet", @"Hi");
    expect(@"not in the page's field of that id", @"name", @"Page");
    shot(@"sheet");
    NSString *heard = spoken(1);
    check([heard isEqualToString:@"Same names, First (field), Name (field), Go (button)"], [@"VoiceOver reads each once, by its name: " stringByAppendingString:heard]);
    pressIn(1, @"Go");
    expect(@"the button in the sheet", @"said", @"sheet");
    command("more"); // beneath the sheet
    rest(0.8);
    rowIs(@"the page beneath can be scrolled by the app", 1150, 0.0);
    command("row"); rest(0.8);
    barButton(1, YES);
    expect(@"its check mark", @"said", @"confirmed");
    expect(@"closes it", @"open", @"false,false");
    check(stands(0), @"it is gone");
    onMain(^{ check(fabs(list().contentOffset.y - was) < 1.1, [NSString stringWithFormat:@"the page is where it was, off by %.1f", list().contentOffset.y - was]); });
}

static void cover(void) {
    command("cover");
    expect(@"the cover", @"open", @"false,true");
    check(stands(1), @"it is there");
    whoIs(@"focus_field with the cover it opens", @"C");
    type(@"o");
    expect(@"typed in the cover", @"cover", @"Co");
    pressIn(1, @"Go");
    expect(@"the button in the cover", @"said", @"cover");
    shot(@"cover");
    command("sheet");
    check(stands(2), @"a sheet on the cover");
    expect(@"both", @"open", @"true,true");
    whoIs(@"focus_field in it", @"Hi");
    type(@"!");
    expect(@"typed there", @"sheet", @"Hi!");
    expect(@"not in the cover", @"cover", @"Co");
    barButton(2, NO);
    expect(@"cancelled", @"said", @"cancelled");
    check(stands(1), @"the cover is there without it");
    expect(@"the cover stays", @"open", @"false,true");
    command("focus");
    whoIs(@"focus_field in the cover, the sheet gone", @"Co");
    barButton(1, NO);
    expect(@"Close", @"said", @"closed");
    check(stands(0), @"it is gone");
    noGaps(@"the page after the cover", 4);
    command("unfocus");
}

// The app has just one slot for each kind of presentation. Changing its ID should
// replace the controller, even when the other slot is occupied.
static BOOL shows(const char *change, int depth, NSString *title, NSString *parent) {
    __block __weak UIViewController *old = nil;
    if (change) {
        onMain(^{ old = presented(depth); });
        command(change);
    }
    __block BOOL ok = NO;
    for (int i = 0; i < 120 && !ok; i++) {
        rest(0.05);
        onMain(^{
            UINavigationController *nav = (id)presented(depth);
            UINavigationController *below = (id)presented(depth - 1);
            ok = !old && [nav isKindOfClass:UINavigationController.class] && !nav.presentedViewController &&
                 [nav.topViewController.navigationItem.title isEqualToString:title] &&
                 (!parent || ([below isKindOfClass:UINavigationController.class] &&
                              [below.topViewController.navigationItem.title isEqualToString:parent]));
        });
    }
    check(ok, [NSString stringWithFormat:@"%@ is on top at depth %d and the old stack is gone", title, depth]);
    return ok;
}

// Leave the dialog unanswered. Changing the presentation removes it with its sheet.
static BOOL askToDiscard(int depth) {
    onMain(^{
        UIPresentationController *presentation = presented(depth).presentationController;
        if ([presentation.delegate respondsToSelector:@selector(presentationControllerDidAttemptToDismiss:)]) {
            [presentation.delegate presentationControllerDidAttemptToDismiss:presentation];
        }
    });
    __block BOOL ok = NO;
    if (stands(depth + 1)) onMain(^{
        UIAlertController *dialog = (id)presented(depth + 1);
        ok = [dialog isKindOfClass:UIAlertController.class] &&
             [dialog.actions.firstObject.title isEqualToString:@"Discard Changes"];
    });
    check(ok, @"the current sheet gets its own discard dialog");
    return ok;
}

static void replacements(void) {
    if (!shows("sheet", 1, @"Sheet", nil) || !shows("quick", 1, @"Quick Edit", nil)) return;
    whoIs(@"the replacement gets focus", @"Hi!");
    onMain(^{
        check([presented(1).sheetPresentationController.selectedDetentIdentifier isEqualToString:UISheetPresentationControllerDetentIdentifierMedium],
              @"the new sheet starts at its own detent");
    });
    expect(@"no extra cancel", @"said", @"swapped");
    barButton(1, NO);
    check(stands(0), @"closing the replacement returns to the page");

    command("cover");
    check(stands(1), @"the first cover");
    __block UIAction *oldClose;
    __block __weak UIViewController *old;
    __block uint64_t handle = 0, throughClose = 0;
    onMain(^{
        old = presented(1);
        oldClose = ((UINavigationController *)old).topViewController.navigationItem.leftBarButtonItem.primaryAction;
        handle = [[window().rootViewController valueForKey:@"bkHandle"] unsignedLongLongValue];
        BkWindowSlot *slot = bk_slot_get(handle);
        if (!slot || !oldClose) return;
        // Change covers in the first poll. Queue a genuine Close while the old
        // cover is still attached, with a full poll of harmless events ahead of it.
        bk_post_user_message(0, 900u, 0u, (const uint8_t *)"album", 5);
        uint64_t before = slot->ev_pushed;
        BkEvent up = {.kind = BK_EV_KEY_UP};
        for (int i = 0; i < 64; i++) bk_slot_push_event(slot, up);
        [oldClose performWithSender:nil target:nil];
        throughClose = slot->ev_polled + (slot->ev_head + slot->ev_cap - slot->ev_tail) % slot->ev_cap;
        check(slot->ev_pushed == before + 65, @"Close queued beyond the first poll");
    });
    if (!shows(NULL, 1, @"Album", nil)) return;
    onMain(^{
        BkWindowSlot *slot = bk_slot_get(handle);
        check(!old && slot && throughClose && slot->ev_polled >= throughClose, @"the old stack is gone and its queued Close was read");
        [oldClose performWithSender:nil target:nil];
    });
    // Wait for a subsequent draw so the state below cannot predate the action.
    int before = is(@"got").intValue;
    for (int i = 0; i < 100 && is(@"got").intValue <= before; i++) rest(0.03);
    check(is(@"got").intValue > before, @"the app drew again after the old Close");
    expect(@"the old Close cannot dismiss the new cover", @"open", @"false,true");
    expect(@"no extra dismiss", @"said", @"swapped");
    barButton(1, NO);
    check(stands(0), @"closing the new cover returns to the page");
    expect(@"the new Close still works", @"said", @"closed");

    if (!shows("both", 2, @"Sheet", nil) || !shows("quick", 2, @"Quick Edit", nil)) return;
    if (!shows("album", 2, @"Quick Edit", @"Album")) return;
    barButton(2, NO);
    if (!shows(NULL, 1, @"Album", nil)) return;
    if (!shows("sheet", 2, @"Quick Edit", @"Album")) return;
    command("neither");
    check(stands(0), @"the app can close both together");
    onMain(^{ check(!window().rootViewController.view.accessibilityElementsHidden, @"the page is accessible again"); });

    // Both changes reach the app in the same turn. When UIKit dismisses the
    // sheet, moving it to the new cover must not bring it back.
    if (!shows("both", 2, @"Sheet", nil)) return;
    onMain(^{
        bk_post_user_message(0, 900u, 0u, (const uint8_t *)"album", 5);
        [presented(1) dismissViewControllerAnimated:NO completion:nil];
    });
    if (!shows(NULL, 1, @"Album", nil)) return;
    expect(@"the dismissal reaches the sheet", @"said", @"cancelled");
    barButton(1, NO);
    check(stands(0), @"only the new cover was left");

    if (!shows("dirty", 1, @"Sheet", nil) || !askToDiscard(1)) return;
    if (!shows("quick", 1, @"Quick Edit", nil) || !askToDiscard(1)) return;
    // The same sheet ID on a new cover also gets a new native surface.
    if (!shows("cover", 2, @"Quick Edit", @"Album") || !askToDiscard(2)) return;
    command("neither");
    check(stands(0), @"the unanswered dialog leaves with its sheet");
}

static void pages(void) {
    __block double was = 0.0;
    onMain(^{ was = list().contentOffset.y; });
    command("push"); rest(0.8);
    noGaps(@"a pushed page with a list of the same id", 3);
    command("focus");
    whoIs(@"focus_field there", @"U");
    type(@"p");
    expect(@"typed there", @"push", @"Up");
    expect(@"not on the page below", @"name", @"Page");
    command("unfocus");
    command("pop"); rest(0.8);
    untilStill();
    onMain(^{ check(fabs(list().contentOffset.y - was) < 1.1, [NSString stringWithFormat:@"back where the page was, off by %.1f", list().contentOffset.y - was]); });
    noGaps(@"back", 4);

    command("mix"); rest(0.8);
    command("more"); rest(0.8);
    rowIs(@"a list below a form and a grid", 1150, 0.0);
    __block double end = 0.0;
    for (int i = 0; i < 4; i++) { onMain(^{ end = endOffset(); }); jump(end); }
    endsRight(@"a page that ends with a list");
    shot(@"mix-end");
    command("songs"); rest(0.8);
    noGaps(@"100,000 lines", 4);
    command("row"); rest(0.8);
    jump(3000000.0);
    noGaps(@"far down in them", 4);
    shot(@"far");
    command("page"); rest(0.8);
    onMain(^{ check(fabs(list().contentOffset.y - was) < 1.1, [NSString stringWithFormat:@"the first tab is where it was, off by %.1f", list().contentOffset.y - was]); });
    noGaps(@"the first tab", 4);
}

static void size(double w, double h) {
    onMain(^{ window().windowScene.sizeRestrictions.minimumSize = window().windowScene.sizeRestrictions.maximumSize = CGSizeMake(w, h); });
    rest(1.2);
}

// A full-screen presentation detaches the page. The app should still see the
// window size, even when the topmost controller is a narrower sheet.
static void checkViewport(int depth, BOOL wide) {
    double width = is(@"vw").doubleValue, height = is(@"vh").doubleValue;
    onMain(^{
        UIWindow *win = window();
        CGSize actual = win.bounds.size, top = presented(depth).view.bounds.size;
        UIView *root = win.rootViewController.view;
        if (depth == 1 && wide) check(!root.window, @"the full-screen cover has detached the root");
        check(top.width > 0 && (actual.width > 660) == wide && (depth != 2 || top.width < actual.width) &&
              fabs(width - actual.width) < 0.01 && fabs(height - actual.height) < 0.01,
              [NSString stringWithFormat:@"viewport %.1fx%.1f, window %@, top %@, root %@ (detached %d)",
               width, height, NSStringFromCGSize(actual), NSStringFromCGSize(top), NSStringFromCGSize(root.bounds.size), !root.window]);

        uint64_t handle = [[win.rootViewController valueForKey:@"bkHandle"] unsignedLongLongValue];
        float scale = 0;
        BkEdgeInsets sa;
        bk_window_get_size(handle, NULL, NULL, &scale);
        bk_window_get_safe_area(handle, &sa);
        UIEdgeInsets expected = (root.window ? root : win).safeAreaInsets;
        check(fabs(scale - win.traitCollection.displayScale) < 0.01 && fabs(sa.top - expected.top) < 0.01 &&
              fabs(sa.left - expected.left) < 0.01 && fabs(sa.bottom - expected.bottom) < 0.01 &&
              fabs(sa.right - expected.right) < 0.01, @"window scale and safe area follow the visible layout");
    });
}

static void resizeCover(void) {
    command("both");
    check(stands(2), @"a sheet over a cover before resizing");
    size(960, 680);
    checkViewport(2, YES);
    barButton(2, NO);
    check(stands(1), @"the cover remains after closing the sheet");
    size(420, 860);
    checkViewport(1, NO);
    size(960, 680);
    checkViewport(1, YES);
    onMain(^{ window().traitOverrides.horizontalSizeClass = UIUserInterfaceSizeClassCompact; });
    expect(@"the cover hears a size class change without a resize", @"compact", @"true");
    onMain(^{ [window().traitOverrides removeTrait:UITraitHorizontalSizeClass.class]; });
    expect(@"the wide window is regular again", @"compact", @"false");
    barButton(1, NO);
    check(stands(0), @"the cover closes after resizing");
    checkViewport(0, YES);
    size(420, 860);
    checkViewport(0, NO);
}

static Row firstVisibleRow(void) {
    for (NSValue *v in rows()) {
        Row r = rowOf(v);
        if (r.h > 0.0 && r.y + r.h > 1.0 && r.y < viewH()) return r;
    }
    return (Row){-1, 0, 0};
}

static void run(void) {
    __block BOOL up = NO;
    for (int i = 0; i < 400 && !up; i++) { rest(0.05); onMain(^{ up = window() && list(); }); }
    if (!up) { check(NO, @"no page"); fprintf(g_out, "TOGETHER_FAIL\n"); exit(1); }
    onMain(^{ window().overrideUserInterfaceStyle = UIUserInterfaceStyleLight; }); // it looks for white cards
    size(420.0, 860.0);
    part(@"scrolling"); scrolling();
    part(@"the keyboard"); keyboard();
    part(@"a sheet"); sheet();
    part(@"controls in an open sheet"); controls();
    part(@"a cover"); cover();
    part(@"changing a sheet or cover"); replacements();
    part(@"resizing under a cover"); resizeCover();
    part(@"pages and tabs"); pages();
    part(@"another width");
    __block Row a;
    __block double narrow;
    onMain(^{ a = firstVisibleRow(); narrow = list().bounds.size.width; });
    size(620.0, 860.0);
    noGaps(@"wider", 4);
    onMain(^{
        Row b = firstVisibleRow();
        // When a title wraps onto fewer lines, the same fraction of its row stays above the bar.
        double expected = a.y < -0.5 && a.h > 0.0 ? a.y * b.h / a.h : a.y;
        check(list().bounds.size.width > narrow && a.n >= 0 && b.n == a.n &&
              fabs(expected - a.y) > 1.1 && fabs(b.y - expected) < 1.1,
              [NSString stringWithFormat:@"wider: first line %ld, expected %ld, height %.1f to %.1f, off by %.2f",
               b.n, a.n, a.h, b.h, b.y - expected]);
    });
    size(420.0, 860.0);
    noGaps(@"narrow again", 4);
    onMain(^{
        Row c = firstVisibleRow();
        check(fabs(list().bounds.size.width - narrow) < 1.1 && a.n >= 0 && c.n == a.n &&
              fabs(c.h - a.h) < 1.1 && fabs(c.y - a.y) < 1.1,
              [NSString stringWithFormat:@"narrow again: first line %ld, expected %ld, height %.1f to %.1f, off by %.2f",
               c.n, a.n, a.h, c.h, c.y - a.y]);
    });
    NSString *bad = is(@"bad"), *got = is(@"got");
    check([bad isEqualToString:@"0"] && got.intValue > 1000, [NSString stringWithFormat:@"%@ messages of the worker, %@ of them lost, doubled or out of order", got, bad]);
    fprintf(g_out, "%s\n", g_bad == 0 ? "TOGETHER_PASS" : "TOGETHER_FAIL");
    fflush(g_out);
    onMain(^{ exit(0); });
}

__attribute__((constructor)) static void start(void) {
    NSArray<NSString *> *a = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [a indexOfObject:@"--test-out"];
    if (i == NSNotFound || i + 1 >= a.count) return;
    g_out = fopen(a[i + 1].fileSystemRepresentation, "w");
    bk_tiled_scroll_set_enabled(true);
    [NSThread detachNewThreadWithBlock:^{ run(); }];
}
