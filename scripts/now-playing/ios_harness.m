// Linked into the app of scripts/test-now-playing.sh: the full player, with fingers and VoiceOver played by this file.
#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

static int g_bad = 0;
static FILE *g_out;
static NSString *g_dir;

static void check(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    fprintf(g_out, "%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(g_out);
}
/// The app reads one of these a frame.
static void command(const char *c) {
    bk_post_user_message(0, 900u, 0u, (const uint8_t *)c, strlen(c));
    usleep(60000);
}
static void onMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
/// Waits until `now` holds on the main thread, at most `s` seconds.
static BOOL until(double s, BOOL (^now)(void)) {
    __block BOOL ok = NO;
    for (double t = 0.0; t < s && !ok; t += 0.03) {
        usleep(30000);
        onMain(^{ ok = now(); });
    }
    return ok;
}
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }

static UIWindow *window(void) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w.rootViewController) return w;
    }
    return nil;
}
static UIView *find(UIView *in, BOOL (^is)(UIView *)) {
    if (!in || in.hidden) return nil;
    if (is(in)) return in;
    for (UIView *v in in.subviews) { UIView *f = find(v, is); if (f) return f; }
    return nil;
}
static UIView *ofClass(UIView *in, NSString *name) {
    Class c = NSClassFromString(name);
    return find(in, ^(UIView *v) { return [v isKindOfClass:c]; });
}
static UIViewController *up(void) {
    UIViewController *p = window().rootViewController.presentedViewController;
    return p.isBeingPresented || p.isBeingDismissed ? nil : p;
}
static UIView *player(void) { return ofClass(up().view, @"BKIOSNowPlayingView"); }
static double where(UIView *p) {
    // `_top`, a spring: how far the player is up
    double top = 0.0;
    Ivar i = class_getInstanceVariable(p.class, "_top");
    if (p && i) memcpy(&top, (uint8_t *)(__bridge void *)p + ivar_getOffset(i), sizeof top);
    return top;
}
static BOOL isUp(void) { return player() && fabs(where(player()) - 1.0) < 0.01; }
static UIButton *button(NSString *name) {
    return (UIButton *)find(player(), ^BOOL(UIView *v) { return [v isKindOfClass:UIButton.class] && [v.accessibilityLabel isEqualToString:name]; });
}
static void press(NSString *name) { [button(name) sendActionsForControlEvents:UIControlEventTouchUpInside]; }
static NSString *title(UIViewController *vc) {
    if ([vc.navigationItem.title hasPrefix:@"said="]) return [vc.navigationItem.title substringFromIndex:5];
    for (UIViewController *c in vc.childViewControllers) { NSString *t = title(c); if (t) return t; }
    return nil;
}
static BOOL says(NSString *want) {
    __block NSString *is = nil;
    BOOL ok = until(3.0, ^{ is = title(window().rootViewController); return [is isEqualToString:want]; });
    if (!ok) fprintf(g_out, "     it said \"%s\"\n", is.UTF8String);
    return ok;
}

@protocol Bar - (void)onLift:(UIPanGestureRecognizer *)g; @end
/// A finger on the player bar.
@interface Lift : UIPanGestureRecognizer
@property (nonatomic) UIGestureRecognizerState at;
@property (nonatomic) CGFloat dy, vy;
@end
@implementation Lift
- (UIGestureRecognizerState)state { return _at; }
- (CGPoint)translationInView:(UIView *)v { (void)v; return CGPointMake(0, _dy); }
- (CGPoint)velocityInView:(UIView *)v { (void)v; return CGPointMake(0, _vy); }
- (CGPoint)locationInView:(UIView *)v { return CGPointMake(CGRectGetMidX(v.bounds), 600.0 + _dy); }
@end
static void lift(CGFloat far) {
    __block Lift *g = nil;
    __block UIView *bar = nil;
    void (^go)(UIGestureRecognizerState, CGFloat) = ^(UIGestureRecognizerState s, CGFloat dy) {
        g.at = s; g.dy = dy; g.vy = 0.0;
        [(id<Bar>)bar onLift:g];
    };
    onMain(^{
        g = [[Lift alloc] init];
        bar = ofClass(window(), @"BKIOSAccessoryContentView");
        [bar addGestureRecognizer:g];
        go(UIGestureRecognizerStateBegan, -4.0);
    });
    for (int i = 1; i <= 12; i++) { rest(0.03); onMain(^{ go(UIGestureRecognizerStateChanged, -far * i / 12.0); }); }
    onMain(^{ go(UIGestureRecognizerStateEnded, -far); [bar removeGestureRecognizer:g]; });
}

/// A finger on the slider, as far as the slider asks one.
@interface Finger : NSObject
@property (nonatomic) CGFloat x;
@end
@implementation Finger
- (CGPoint)locationInView:(UIView *)v { (void)v; return CGPointMake(_x, 9.0); }
@end
static UIControl *slider(void) { return (UIControl *)ofClass(player(), @"BKIOSNowSlider"); }
static double at(NSString *key) { return [[slider() valueForKey:key] doubleValue]; }
/// Puts a finger down and moves it by half of the slider.
static BOOL drag(Finger *f) {
    f.x = 0.0;
    BOOL ok = [slider() beginTrackingWithTouch:(UITouch *)f withEvent:nil];
    f.x = slider().bounds.size.width * 0.5;
    return ok && [slider() continueTrackingWithTouch:(UITouch *)f withEvent:nil];
}
static void let_go(Finger *f) { [slider() endTrackingWithTouch:(UITouch *)f withEvent:nil]; }

static void put(NSString *name, UIColor *c) {
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat defaultFormat];
    f.scale = 1.0;
    UIImage *img = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(300, 200) format:f] imageWithActions:^(UIGraphicsImageRendererContext *x) {
        [c setFill];
        [x fillRect:CGRectMake(0, 0, 300, 200)];
    }];
    [UIImagePNGRepresentation(img) writeToFile:[g_dir stringByAppendingPathComponent:name] atomically:YES];
}
/// Whether the player's picture, and the smallest copy of it, are red, green or blue (0, 1, 2).
static BOOL shows(int want) {
    id<MTLTexture> t = [player() valueForKey:@"_artNew"];
    if (!t || t.width != 200 || t.height != 200 || t.mipmapLevelCount < 7) return NO;
    BOOL bgr = t.pixelFormat == MTLPixelFormatBGRA8Unorm || t.pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB;
    for (NSUInteger level = 0; level < t.mipmapLevelCount; level++) {
        uint8_t px[4] = {0};
        NSUInteger mid = (t.width >> level) / 2;
        [t getBytes:px bytesPerRow:4 fromRegion:MTLRegionMake2D(mid, mid, 1, 1) mipmapLevel:level];
        int rgb[3] = { px[bgr ? 2 : 0], px[1], px[bgr ? 0 : 2] };
        for (int k = 0; k < 3; k++) if (k == want ? rgb[k] < 200 : rgb[k] > 60) return NO;
    }
    return YES;
}

/// How much larger than usual iOS makes text of the notice's style. Dynamic Type doesn't change fonts on the Mac, so the player's
/// own `font:weight:style:` does it here.
static const double g_large = 22.0 / 14.0; // Accessibility Medium, the most the player allows itself
static const double g_larger = 41.0 / 14.0; // Accessibility XXXL
static void textSize(double k) {
    static UIFont *(*real)(id, SEL, CGFloat, UIFontWeight, UIFontTextStyle);
    SEL sel = NSSelectorFromString(@"font:weight:style:");
    Method m = class_getInstanceMethod(NSClassFromString(@"BKIOSNowPlayingView"), sel);
    if (!real) real = (UIFont *(*)(id, SEL, CGFloat, UIFontWeight, UIFontTextStyle))method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^UIFont *(id me, CGFloat size, UIFontWeight weight, UIFontTextStyle style) {
        return real(me, sel, size * k, weight, style);
    }));
}
/// Lays the player out at `size` with text `k` times as large, and says whether the picture is about `side` wide and the notice
/// keeps `action` inside the pill, where a finger can reach it, with the pill's insets around the text. Everything is put back
/// before the next frame.
static BOOL noteFits(CGSize size, CGFloat side, double k, NSString *want, NSString *action, NSString **shown) {
    UIView *p = player();
    UIButton *n = [p valueForKey:@"_note"];
    CGRect frame = p.frame;
    textSize(k);
    p.frame = (CGRect){ frame.origin, size };
    [p setNeedsLayout];
    [p layoutIfNeeded];
    [n setNeedsLayout];
    [n layoutIfNeeded];
    CGRect art = [[p valueForKey:@"_artPlace"] CGRectValue], label = n.titleLabel.frame;
    NSAttributedString *text = n.titleLabel.attributedText;
    NSString *is = text.string ?: @"";
    // The height the text needs at the label's width, not the height the button gave the label
    CGFloat need = [text boundingRectWithSize:CGSizeMake(label.size.width + 1.0, CGFLOAT_MAX)
                                      options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading context:nil].size.height;
    NSParagraphStyle *style = is.length ? [text attribute:NSParagraphStyleAttributeName atIndex:0 effectiveRange:NULL] : nil;
    BOOL ok = is.length && fabs(art.size.width - side) <= 4.0
        && n.bounds.size.width <= art.size.width - 24.0 && n.bounds.size.height <= art.size.height - 28.0
        && CGRectContainsRect(CGRectInset(n.bounds, 15.5, 8.5), label) && need <= label.size.height + 1.0
        && (!action.length || [is hasSuffix:action]) && [n.accessibilityLabel isEqualToString:want] && style.alignment == NSTextAlignmentCenter;
    NSString *line = [is stringByReplacingOccurrencesOfString:@"\n" withString:@" / "];
    if (line.length > 100) line = [NSString stringWithFormat:@"(%lu) ... %@", (unsigned long)line.length, [line substringFromIndex:[line rangeOfComposedCharacterSequenceAtIndex:line.length - 60].location]];
    fprintf(g_out, "     picture %g, text x%.2f: pill %gx%g, label %gx%g at %g needs %g, \"%s\"\n", art.size.width, k,
            n.bounds.size.width, n.bounds.size.height, label.size.width, label.size.height, label.origin.y, need, line.UTF8String);
    if (shown) *shown = is;
    textSize(1.0);
    p.frame = frame;
    [p setNeedsLayout];
    [p layoutIfNeeded];
    return ok;
}
static BOOL noted(NSString *label) {
    return until(3.0, ^BOOL{ UIButton *n = [player() valueForKey:@"_note"]; return !n.hidden && [n.accessibilityLabel isEqualToString:label]; });
}

static BOOL open_(void) { command("player"); return until(5.0, ^{ return isUp(); }); }
static BOOL gone(void) { return until(4.0, ^BOOL{ return window().rootViewController.presentedViewController == nil; }); }

static void run(void) {
    until(10.0, ^BOOL{ return title(window().rootViewController) != nil && ofClass(window(), @"BKIOSAccessoryContentView").window != nil; });
    [NSFileManager.defaultManager createDirectoryAtPath:g_dir withIntermediateDirectories:YES attributes:nil error:nil];
    put(@"red.png", [UIColor colorWithRed:1 green:0 blue:0 alpha:1]);
    put(@"green.png", [UIColor colorWithRed:0 green:1 blue:0 alpha:1]);
    put(@"blue.png", [UIColor colorWithRed:0 green:0 blue:1 alpha:1]);
    rest(0.5);

    command("art red.png");
    check(open_(), @"the bar turns into the player");
    check(until(3.0, ^{ return shows(0); }), @"the middle square of its picture, and every smaller copy of it");

    // Presses
    onMain(^{ press(@"Next"); press(@"Next"); press(@"Back"); press(@"Pause"); });
    check(says(@" next next back play"), @"four presses at once are four, in their order");
    command("forget");
    __block BOOL menu = NO, plain = NO, lit = NO;
    onMain(^{ UIButton *b = button(@"Either"); menu = b.menu.children.count == 1 && b.showsMenuAsPrimaryAction && (b.accessibilityTraits & UIAccessibilityTraitSelected) == 0; });
    command("button");
    plain = until(2.0, ^BOOL{ UIButton *b = button(@"Either"); return b && !b.menu && !b.showsMenuAsPrimaryAction; });
    onMain(^{ lit = (button(@"Either").accessibilityTraits & UIAccessibilityTraitSelected) != 0; press(@"Either"); });
    check(menu && plain && says(@" button"), @"a menu that becomes a button under the same id is one");
    check(lit, @"VoiceOver hears that a lit button is selected");
    command("menu");
    check(until(2.0, ^BOOL{ return button(@"Either").menu != nil; }), @"and it becomes a menu again");
    BOOL (^icon)(NSString *) = ^BOOL(NSString *name) {
        UIMenuElement *e = button(@"Either").menu;
        while ([e isKindOfClass:UIMenu.class]) e = ((UIMenu *)e).children.firstObject;
        return [e.title isEqualToString:@"Slow"] && [e.image isEqual:[UIImage systemImageNamed:name]];
    };
    BOOL star = until(2.0, ^BOOL{ return icon(@"star"); });
    command("icon heart");
    check(star && until(2.0, ^BOOL{ return icon(@"heart.fill"); }), @"an option of a menu gets another symbol");
    command("forget");
    check(says(@""), @"nothing else was said");

    // The slider, and another song that starts under the finger or right after it
    Finger *f = [[Finger alloc] init];
    __block BOOL moves = NO, over = NO, stops = NO;
    onMain(^{ moves = drag(f) && fabs(at(@"at") - 110.0) < 0.5; let_go(f); });
    check(moves && says(@" Song 110"), @"a finger that lets go of the slider seeks");
    command("song Other");
    over = until(0.6, ^BOOL{ return at(@"length") == 300.0 && at(@"at") == 50.0; });
    check(over, @"the next song is at its own place at once, right after a seek in the last one");
    command("forget");
    onMain(^{ moves = drag(f) && fabs(at(@"at") - 200.0) < 0.5; });
    command("song Song");
    over = until(0.6, ^BOOL{ return at(@"length") == 200.0 && at(@"at") == 10.0 && at(@"held") == 0.0; });
    onMain(^{
        f.x += 20.0;
        stops = ![slider() continueTrackingWithTouch:(UITouch *)f withEvent:nil] && at(@"at") == 10.0;
        let_go(f);
    });
    rest(0.3);
    check(moves && over && stops && says(@""), @"a finger that was on the slider when the song changed moves nothing in the next one");
    onMain(^{ moves = drag(f); let_go(f); });
    check(moves && says(@" Song 110"), @"and the next finger does");
    rest(1.3); // the slider waits that long for the app to follow a seek
    command("forget");
    moves = until(1.0, ^BOOL{ return at(@"at") == 10.0; });
    onMain(^{ moves = moves && drag(f); });
    command("art green.png");
    BOOL drawn = until(3.0, ^{ return shows(1); });
    onMain(^{ over = at(@"held") == 1.0 && fabs(at(@"at") - 110.0) < 0.5; let_go(f); });
    check(moves && drawn && over && says(@" Song 110"), @"a picture that comes for the same song leaves the finger on the slider alone");
    command("art red.png");
    command("song Twin 1");
    command("forget");
    moves = until(1.0, ^BOOL{ return at(@"at") == 10.0 && at(@"length") == 200.0; });
    onMain(^{ moves = moves && drag(f) && fabs(at(@"at") - 110.0) < 0.5; });
    command("song Twin 2");
    over = until(0.6, ^BOOL{ return at(@"length") == 300.0 && at(@"at") == 50.0 && at(@"held") == 0.0; });
    onMain(^{ let_go(f); });
    rest(0.3);
    check(moves && over && says(@""), @"nor does it when the next song looks the same and only has another id");
    onMain(^{ moves = drag(f); let_go(f); });
    check(moves && says(@" Twin 2 200"), @"whose own slider works");
    command("song Song");
    command("forget");

    // The picture, while iOS allows no work on the GPU
    onMain(^{ bk_metal_allow_gpu(NO); });
    command("art green.png");
    check(until(3.0, ^{ return shows(1); }), @"another picture is made ready in the background, without the GPU");
    onMain(^{ bk_metal_allow_gpu(YES); });
    for (int i = 0; i < 6; i++) { command(i % 2 ? "art red.png" : "art green.png"); }
    command("art blue.png");
    check(until(3.0, ^{ return shows(2); }), @"of many pictures in a row the last one stays");
    rest(1.4);
    __block BOOL still = NO, let = NO;
    onMain(^{ still = shows(2); let = [player() valueForKey:@"_artOld"] == nil && [player() valueForKey:@"_colOld"] == nil; });
    check(still && let, @"and those before it are let go once they have faded");
    command("art ");
    check(until(3.0, ^BOOL{ return [player() valueForKey:@"_artNew"] == nil && [player() valueForKey:@"_artOld"] == nil; }), @"a song without a picture keeps none");

    // A notice
    NSString *action = @"Retry File", *text = @"Can't open this audio file. Check that it exists and is in a supported format.";
    NSString *all = [NSString stringWithFormat:@"%@, %@", text, action], *whole = [NSString stringWithFormat:@"%@\n%@", text, action];
    CGSize phone = CGSizeMake(394, 852), tight = CGSizeMake(568, 296); // pictures of 334 and 199 points
    __block BOOL fit = NO;
    __block NSString *shown = nil;
    BOOL (^isCut)(NSString *) = ^BOOL(NSString *of) {
        NSString *end = [@"…\n" stringByAppendingString:action];
        return [shown hasSuffix:end] && shown.length > end.length && [of hasPrefix:[shown substringToIndex:shown.length - end.length]];
    };
    command("action Retry File");
    command("note Offline");
    BOOL there = noted(@"Offline, Retry File");
    onMain(^{ fit = noteFits(phone, 334, 1.0, @"Offline, Retry File", action, &shown); });
    check(there && fit && [shown isEqualToString:@"Offline   Retry File"], @"a short notice and its button share a line");
    command([@"note " stringByAppendingString:text].UTF8String);
    there = noted(all);
    onMain(^{
        fit = noteFits(phone, 334, 1.0, all, action, &shown) && [shown isEqualToString:whole];
        fit = noteFits(tight, 199, 1.0, all, action, &shown) && [shown isEqualToString:whole] && fit;
        fit = noteFits(phone, 334, g_large, all, action, &shown) && [shown isEqualToString:whole] && fit;
        fit = noteFits(CGSizeMake(736, 420), 312, g_large, all, action, &shown) && [shown isEqualToString:whole] && fit;
        fit = noteFits(CGSizeMake(652, 420), 270, g_large, all, action, &shown) && [shown isEqualToString:whole] && fit;
    });
    check(there && fit, @"a long one is shown whole where it fits, also with the largest text, with its button below");
    onMain(^{ fit = noteFits(tight, 199, g_large, all, action, &shown) && isCut(text); });
    check(there && fit, @"in a small picture only the message is cut short, and its button stays inside the pill");
    onMain(^{
        // Larger text than the player allows itself
        fit = noteFits(tight, 199, g_larger, all, action, &shown);
        fit = noteFits(phone, 334, g_larger, all, action, &shown) && fit;
    });
    check(there && fit, @"with text larger still the button stays inside too");
    command("forget");
    onMain(^{ press(all); });
    check(says(@" retry"), @"a press on it is told");
    rest(0.3);
    check(says(@" retry"), @"and only once");
    NSString *longer = [[@"" stringByPaddingToLength:text.length * 12 withString:[text stringByAppendingString:@" 👩‍👩‍👧 "] startingAtIndex:0] stringByAppendingString:@"."];
    NSString *longerAll = [NSString stringWithFormat:@"%@, %@", longer, action];
    command([@"note " stringByAppendingString:longer].UTF8String);
    there = noted(longerAll);
    onMain(^{
        fit = noteFits(phone, 334, 1.0, longerAll, action, &shown) && isCut(longer);
        fit = noteFits(phone, 334, g_large, longerAll, action, &shown) && isCut(longer) && fit;
    });
    check(there && fit, @"a very long one is cut short in a large picture too");
    command("action ");
    there = noted(longer);
    onMain(^{ fit = noteFits(phone, 334, g_large, longer, @"", &shown) && [shown hasSuffix:@"…"]; });
    check(there && fit, @"and so is one without a button");
    command("note ");
    check(until(3.0, ^BOOL{ return [[player() valueForKey:@"_note"] isHidden]; }), @"the notice goes away");
    command("forget");

    // Close and Escape
    onMain(^{ (void)[player() accessibilityPerformEscape]; });
    check(gone() && says(@" closed"), @"Escape asks the app, which takes the player away");
    command("forget");
    open_();
    __block BOOL closing = NO;
    command("close");
    closing = until(1.0, ^BOOL{ return player() && [player() valueForKey:@"_closed"] != nil; });
    onMain(^{ UIView *p = player(); (void)[p accessibilityPerformEscape]; press(@"Close"); press(@"Next"); });
    command("sheet");
    check(closing && until(4.0, ^BOOL{ return up() && !player() && up().sheetPresentationController; }), @"Escape while the app closes it does not keep the next sheet away");
    check(says(@""), @"and what is pressed in it then says nothing");
    command("sheet off");
    check(gone(), @"the sheet closes");

    // A finger on the bar
    lift(10.0);
    rest(1.2);
    check(gone(), @"a short pull at the bar lets it fall back");
    command("forget");
    command("locked");
    lift(10.0);
    check(until(3.0, ^{ return isUp(); }), @"a short pull at the bar opens a player that may not be pulled away");
    rest(0.8);
    __block BOOL stays = NO;
    onMain(^{ stays = isUp(); });
    check(stays && says(@""), @"and it stays");
    onMain(^{ (void)[player() accessibilityPerformEscape]; });
    check(says(@" closed"), @"Escape asks the app there too");
    onMain(^{ stays = isUp(); });
    check(stays, @"which keeps it");
    command("unlocked");
    command("forget");

    // A form under the same id
    command("form");
    check(until(4.0, ^BOOL{ return up() && !player() && up().modalPresentationStyle == UIModalPresentationFullScreen; }), @"a form in the place of the player is a cover of its own");
    command("player");
    check(until(4.0, ^{ return isUp(); }), @"and the player comes back in its place");
    check(says(@""), @"without the app hearing that either was closed");
    command("close");
    check(gone(), @"the player goes back into the bar");
}

__attribute__((constructor)) static void start(void) {
    NSArray<NSString *> *a = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [a indexOfObject:@"--test-out"], k = [a indexOfObject:@"--pics"];
    if (i == NSNotFound || i + 1 >= a.count || k == NSNotFound || k + 1 >= a.count) return;
    g_out = fopen(a[i + 1].fileSystemRepresentation, "w");
    g_dir = a[k + 1];
    [NSThread detachNewThreadWithBlock:^{
        run();
        fprintf(g_out, "%s\n", g_bad == 0 ? "NOW_PASS" : "NOW_FAIL");
        fflush(g_out);
        onMain(^{ exit(0); });
    }];
}
