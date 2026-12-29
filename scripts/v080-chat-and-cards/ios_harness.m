// Linked into the app of scripts/test-v080-chat-and-cards.sh --ios. The iPhone half of mac_harness.m, on the real UIKit views:
// cards, following the end, the composer over the keyboard, completions, questions, find, a long press across messages, and rest.
// Nothing comes to the front, no menu opens, the clipboard is one of the test's own, and the keyboard is one that UIKit only
// says is there.
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#include <objc/runtime.h>
#include <stdatomic.h>
#include "bloodkit_abi.h"

static int g_bad, g_shot;
static double g_keyboard; // how high the keyboard is that UIKit reports
static FILE *g_out;
static _Atomic int g_frames, g_commands;
static UIPasteboard *g_board;
static UIEditMenuConfiguration *g_menu; // the last one that was to open
static UIEditMenuInteraction *g_menuFrom;

@interface UIView (BKIOSCanvasView)
- (void)onTextSelectPress:(UIGestureRecognizer *)gr;
- (UIImage *)snapshotPreviewImageForRect:(CGRect)rectPt;
- (UIContextMenuConfiguration *)contextMenuConfigurationForCanvasPoint:(CGPoint)location;
@end

static void check(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    fprintf(g_out, "%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(g_out);
}
static void swap(Class c, SEL s, id block) {
    Method m = class_getInstanceMethod(c, s);
    if (!m || !class_addMethod(c, s, imp_implementationWithBlock(block), method_getTypeEncoding(m)))
        method_setImplementation(m, imp_implementationWithBlock(block));
}
static void takeOver(void) {
    g_board = [UIPasteboard pasteboardWithUniqueName];
    swap(object_getClass(UIPasteboard.class), @selector(generalPasteboard), ^id(id me) { (void)me; return g_board; });
    swap(UIEditMenuInteraction.class, @selector(presentEditMenuWithConfiguration:), ^(id me, UIEditMenuConfiguration *c) { g_menuFrom = me; g_menu = c; });
    CGRect (*guide)(id, SEL) = (void *)class_getMethodImplementation(UIKeyboardLayoutGuide.class, @selector(layoutFrame));
    swap(UIKeyboardLayoutGuide.class, @selector(layoutFrame), ^CGRect(UIKeyboardLayoutGuide *me) {
        CGRect b = me.owningView.bounds;
        return g_keyboard > 0.0 ? CGRectMake(0.0, b.size.height - g_keyboard, b.size.width, g_keyboard) : guide(me, @selector(layoutFrame));
    });
    SEL next = @selector(nextDrawable);
    id (*was)(id, SEL) = (void *)class_getMethodImplementation(CAMetalLayer.class, next);
    swap(CAMetalLayer.class, next, ^id(id me) { atomic_fetch_add(&g_frames, 1); return was(me, next); });
    Class queue = object_getClass([MTLCreateSystemDefaultDevice() newCommandQueue]);
    SEL buffer = @selector(commandBuffer);
    id (*wasBuffer)(id, SEL) = (void *)class_getMethodImplementation(queue, buffer);
    swap(queue, buffer, ^id(id me) { atomic_fetch_add(&g_commands, 1); return wasBuffer(me, buffer); });
}

// --- Steps on the main thread ---

static void rest(double s) { usleep((useconds_t)(s * 1e6)); }
static void on(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static UIWindow *mainWindow(void) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w.rootViewController) return w;
    }
    return nil;
}
static NSString *titleIn(UIViewController *vc) {
    if ([vc.navigationItem.title hasPrefix:@"n="]) return vc.navigationItem.title;
    for (UIViewController *c in vc.childViewControllers) { NSString *t = titleIn(c); if (t) return t; }
    return nil;
}
static NSString *title(void) { __block NSString *t; on(^{ t = titleIn(mainWindow().rootViewController); }); return t ?: @""; }
static BOOL waits(BOOL (^is)(void)) {
    for (int i = 0; i < 200; i++) {
        __block BOOL ok;
        on(^{ ok = is(); });
        if (ok) return YES;
        rest(0.015);
    }
    return NO;
}
static BOOL says(NSString *text) { return waits(^{ return [titleIn(mainWindow().rootViewController) containsString:text]; }); }
static int count(NSString *t) { return t.length > 2u ? [[t substringFromIndex:2] intValue] : -1; }
static void command(const char *c) {
    int before = count(title());
    bk_post_user_message(0, 900u, 0u, (const uint8_t *)c, strlen(c));
    waits(^BOOL { return count(titleIn(mainWindow().rootViewController)) > before; });
    rest(0.2);
}

static UIView *find(UIView *in, BOOL (^is)(UIView *)) {
    if (in.hidden) return nil;
    if (is(in)) return in;
    for (UIView *v in in.subviews) { UIView *f = find(v, is); if (f) return f; }
    return nil;
}

// --- What VoiceOver finds on the page ---

static UIView *canvas(void) { return find(mainWindow(), ^BOOL(UIView *v) { return [NSStringFromClass(v.class) isEqualToString:@"BKIOSCanvasView"] && v.accessibilityElements.count > 0u; }); }
static NSArray<UIAccessibilityElement *> *elements(UIAccessibilityTraits trait, NSString *label) {
    __block NSMutableArray *all = [NSMutableArray array];
    on(^{
        for (id e in canvas().accessibilityElements)
            if ([e isKindOfClass:UIAccessibilityElement.class] && ([e accessibilityTraits] & trait) != 0 && [[e accessibilityLabel] containsString:label]) [all addObject:e];
    });
    return all;
}
static UIAccessibilityElement *element(UIAccessibilityTraits trait, NSString *label) { return elements(trait, label).firstObject; }
static UIAccessibilityElement *button(NSString *label) { return element(UIAccessibilityTraitButton, label); }
static UIAccessibilityElement *text(NSString *label) { return element(UIAccessibilityTraitStaticText, label); }
static BOOL has(UIAccessibilityTraits trait, NSString *label) { for (int i = 0; i < 60; i++) { if (element(trait, label)) return YES; rest(0.03); } return NO; }
static BOOL lacks(UIAccessibilityTraits trait, NSString *label) { for (int i = 0; i < 60; i++) { if (!element(trait, label)) return YES; rest(0.03); } return NO; }
static CGRect place(UIAccessibilityElement *e) { __block CGRect r = CGRectZero; if (e) on(^{ r = e.accessibilityFrameInContainerSpace; }); return r; }
static CGPoint middle(CGRect r) { return CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)); }
/// VoiceOver's double tap, which is the page's tap.
static void tap(NSString *label) {
    UIAccessibilityElement *e = has(UIAccessibilityTraitButton, label) ? button(label) : nil;
    if (!e) { check(NO, [@"there is no button " stringByAppendingString:label]); return; }
    on(^{ [e accessibilityActivate]; });
    rest(0.15);
}
static NSString *what(void) {
    NSMutableString *s = [NSMutableString string];
    on(^{ for (UIAccessibilityElement *e in canvas().accessibilityElements) [s appendFormat:@"     %llx \"%@\" %@\n", (unsigned long long)e.accessibilityTraits, e.accessibilityLabel, NSStringFromCGRect([e isKindOfClass:UIAccessibilityElement.class] ? e.accessibilityFrameInContainerSpace : CGRectZero)]; });
    return s;
}

/// BK_SHOT=/path/name keeps pictures of what the page draws. The window server has none of a Catalyst window that was never in
/// front, and the native fields aren't in them.
static void shot(void) {
    if (!getenv("BK_SHOT")) return;
    rest(0.4);
    on(^{ [UIImagePNGRepresentation([canvas() snapshotPreviewImageForRect:canvas().bounds]) writeToFile:[NSString stringWithFormat:@"%s-%d.png", getenv("BK_SHOT"), ++g_shot] atomically:YES]; });
}

// --- Fields and keys ---

/// A key of a hardware keyboard.
@interface TestKey : UIKey
@property (nonatomic) UIKeyboardHIDUsage code;
@property (nonatomic) UIKeyModifierFlags mods;
@end
@implementation TestKey
- (UIKeyboardHIDUsage)keyCode { return _code; }
- (UIKeyModifierFlags)modifierFlags { return _mods; }
@end
@interface TestKeyPress : UIPress
@property (nonatomic, strong) TestKey *testKey;
@end
@implementation TestKeyPress
- (UIKey *)key { return _testKey; }
@end

static UIView<UITextInput> *field(NSString *label) {
    __block UIView *v;
    on(^{ v = find(mainWindow(), ^BOOL(UIView *x) { return [x conformsToProtocol:@protocol(UITextInput)] && [x.accessibilityLabel isEqualToString:label]; }); });
    return (UIView<UITextInput> *)v;
}
static BOOL typesInto(NSString *label) { return waits(^BOOL { UIView *v = find(mainWindow(), ^BOOL(UIView *x) { return x.isFirstResponder; }); return [v.accessibilityLabel isEqualToString:label]; }); }
static BOOL typesNow(void) { __block BOOL yes; on(^{ yes = find(mainWindow(), ^BOOL(UIView *x) { return x.isFirstResponder && [x conformsToProtocol:@protocol(UITextInput)] && x.accessibilityLabel.length > 0u; }) != nil; }); return yes; }
static void focus(NSString *label) { UIView *v = field(label); on(^{ [v becomeFirstResponder]; }); rest(0.15); }
static void type(NSString *label, NSString *s) {
    UIView<UITextInput> *v = field(label);
    for (NSUInteger i = 0; i < s.length; i++) { on(^{ [v insertText:[s substringWithRange:NSMakeRange(i, 1)]]; }); rest(0.03); }
    rest(0.1);
}
static void key(NSString *label, UIKeyboardHIDUsage code) {
    UIView *v = field(label);
    on(^{
        TestKeyPress *p = [TestKeyPress new];
        p.testKey = [TestKey new];
        p.testKey.code = code;
        [v pressesBegan:[NSSet setWithObject:p] withEvent:nil];
    });
    rest(0.12);
}
/// Where the field stands in the window.
static CGRect fieldRect(NSString *label) { UIView *v = field(label); __block CGRect r = CGRectZero; if (v) on(^{ r = [v convertRect:v.bounds toView:nil]; }); return r; }
static void keyboard(double h) {
    on(^{
        g_keyboard = h;
        [NSNotificationCenter.defaultCenter postNotificationName:h > 0.0 ? UIKeyboardWillChangeFrameNotification : UIKeyboardWillHideNotification object:nil userInfo:nil];
    });
    rest(0.6);
}

// --- Scrolling ---

/// The page's own scroll view: the highest one there is that no text is typed in.
static UIScrollView *page(void) {
    NSMutableArray<UIView *> *todo = [NSMutableArray arrayWithObject:mainWindow()];
    UIScrollView *best = nil;
    for (NSUInteger i = 0; i < todo.count; i++) {
        if (todo[i].hidden) continue;
        if ([todo[i] isKindOfClass:UIScrollView.class] && ![todo[i] isKindOfClass:UITextView.class] && (!best || todo[i].bounds.size.height > best.bounds.size.height)) best = (UIScrollView *)todo[i];
        [todo addObjectsFromArray:todo[i].subviews];
    }
    return best;
}
static double offset(void) { __block double y; on(^{ y = page().contentOffset.y; }); return y; }
static double most(void) { __block double y; on(^{ UIScrollView *s = page(); y = s.contentSize.height - s.bounds.size.height + s.adjustedContentInset.bottom; }); return y; }
static void scrollTo(double y) { on(^{ page().contentOffset = CGPointMake(0.0, y); }); rest(0.3); }
static BOOL atEnd(void) { for (int i = 0; i < 80; i++) { if (fabs(offset() - most()) < 1.5) return YES; rest(0.03); } return NO; }

// --- Fingers and menus ---

@interface TestPress : UILongPressGestureRecognizer
@property (nonatomic) CGPoint at;
@property (nonatomic) UIGestureRecognizerState now;
@end
@implementation TestPress
- (UIGestureRecognizerState)state { return _now; }
- (CGPoint)locationInView:(UIView *)view { (void)view; return _at; }
@end
static void press(UIGestureRecognizerState state, CGPoint p) {
    on(^{
        TestPress *g = [TestPress new];
        g.at = p;
        g.now = state;
        [canvas() onTextSelectPress:g];
    });
    rest(0.06);
}
/// The app's own items in the edit menu that is to open.
static NSArray<UIMenuElement *> *menuItems(void) {
    __block NSMutableArray *all = [NSMutableArray array];
    on(^{
        UIMenu *m = g_menu ? [g_menuFrom.delegate editMenuInteraction:g_menuFrom menuForConfiguration:g_menu suggestedActions:@[]] : nil;
        if (m) [all addObject:m];
        for (NSUInteger i = 0; i < all.count; i++) if ([all[i] isKindOfClass:UIMenu.class]) [all addObjectsFromArray:[all[i] children]];
        [all filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id e, NSDictionary *b) { (void)b; return [e isKindOfClass:UIAction.class]; }]];
    });
    return all;
}
static NSString *titles(NSArray<UIMenuElement *> *items) { return items.count ? [[items valueForKey:@"title"] componentsJoinedByString:@"|"] : @"none"; }
/// What Copy puts on the clipboard: the action of the edit menu and of Cmd+C.
static NSString *copied(void) {
    __block NSString *s;
    on(^{ g_board.items = @[]; if ([canvas() canPerformAction:@selector(copy:) withSender:nil]) [canvas() copy:nil]; });
    rest(0.15);
    on(^{ s = g_board.string; });
    return s ?: @"nothing";
}

// --- The tests ---

/// Neither a frame nor work for the GPU once nothing changes.
static void testRest(NSString *when) {
    int frames = 0, commands = 0;
    for (int i = 0; i < 60; i++) {
        frames = g_frames; commands = g_commands;
        rest(0.5);
        if (frames == g_frames && commands == g_commands) break;
    }
    rest(2.0);
    check(g_commands > 0 && frames == g_frames && commands == g_commands, [NSString stringWithFormat:@"%@: %d frames and %d command buffers in 2 seconds", when, g_frames - frames, g_commands - commands]);
}

static void testCards(void) {
    __block NSUInteger n;
    on(^{ n = canvas().accessibilityElements.count; });
    UIAccessibilityElement *first = button(@"Session 0 ");
    CGRect r = place(first);
    check(n > 2 && n < 120, [NSString stringWithFormat:@"of a thousand cards only those near the screen are there: %lu", (unsigned long)n]);
    check(fabs(r.size.height - 150.0) < 1.0 && r.size.width >= 160.0, [@"a card has its size: " stringByAppendingString:NSStringFromCGRect(r)]);
    check([first.accessibilityLabel containsString:@"The first words"] && [first.accessibilityLabel containsString:@"0 min"] && [first.accessibilityLabel containsString:@"project-0"], [@"VoiceOver reads all of it: " stringByAppendingString:first.accessibilityLabel ?: @"nothing"]);
    shot();
    tap(@"Session 1 ");
    check(says(@"last=card:card1 "), [@"a tap goes to the app: " stringByAppendingString:title()]);
    __block UIContextMenuConfiguration *m;
    CGPoint p = middle(place(button(@"Session 2 ")));
    on(^{ m = [canvas() contextMenuConfigurationForCanvasPoint:p]; });
    check(m != nil, @"a long press on a card opens its menu");
    testRest(@"cards at rest");
    command("busy");
    check(waits(^BOOL { return find(mainWindow(), ^BOOL(UIView *v) { return [NSStringFromClass(v.class) isEqualToString:@"BKIOSPulseGridView"]; }) != nil; }), @"a card at work has UIKit's moving grid");
    testRest(@"cards while one is at work");
    command("busy");
    scrollTo(20000.0);
    check(!button(@"Session 0 ") && button(@"Session"), @"far down there are other cards");
    scrollTo(0.0);
}

static void testFollowing(void) {
    command("chat");
    check(has(UIAccessibilityTraitStaticText, @"The model was changed.") && atEnd() && most() > 1000.0, [NSString stringWithFormat:@"the chat opens at its end: %.0f of %.0f", offset(), most()]);
    check(!button(@"Jump to latest"), @"without a button that leads there");
    shot();
    testRest(@"the chat at rest");
    double before = most();
    command("busy");
    for (int i = 0; i < 6; i++) command("stream");
    check(atEnd() && most() > before + 100.0, [NSString stringWithFormat:@"it follows an answer that is being written: %.0f to %.0f", before, most()]);
    testRest(@"work under way without new text");
    scrollTo(most() - 400.0);
    double at = offset();
    check(has(UIAccessibilityTraitButton, @"Jump to latest"), @"scrolled up there is a button to the end");
    CGRect jump = place(button(@"Jump to latest"));
    check(jump.size.height >= 43.9, [@"as large as a finger: " stringByAppendingString:NSStringFromCGRect(jump)]);
    shot();
    for (int i = 0; i < 3; i++) command("stream");
    check(fabs(offset() - at) < 1.5 && most() > at + 420.0, [NSString stringWithFormat:@"and more of the answer leaves the page alone: %.0f, then %.0f", at, offset()]);
    tap(@"Jump to latest");
    check(atEnd() && lacks(UIAccessibilityTraitButton, @"Jump to latest"), @"the button leads to the end and is gone");
    command("stream");
    check(atEnd(), @"where it follows again");
    command("busy");
    testRest(@"after the answer");
}

static void testComposer(void) {
    focus(@"Message");
    check(typesInto(@"Message"), @"the composer has the keyboard");
    __block double high;
    on(^{ high = mainWindow().bounds.size.height; });
    CGRect low = fieldRect(@"Message");
    keyboard(320.0);
    CGRect up = fieldRect(@"Message");
    check(CGRectGetMaxY(up) < high - 320.0 && CGRectGetMaxY(up) > high - 320.0 - 90.0 && atEnd(), [NSString stringWithFormat:@"it stands on the keyboard, from %.0f to %.0f of %.0f, and the end of the conversation comes along", CGRectGetMaxY(low), CGRectGetMaxY(up), high]);
    shot();
    type(@"Message", @"Hello");
    check(says(@"draft=[Hello]") && fabs(fieldRect(@"Message").size.height - low.size.height) < 1.0, @"typing goes to the app");
    type(@"Message", @"\nx\nx\nx");
    check(says(@"draft=[Hello|x|x|x]"), [@"Return begins a line: " stringByAppendingString:title()]);
    CGRect four = fieldRect(@"Message");
    check(four.size.height > low.size.height + 55.0 && fabs(CGRectGetMaxY(four) - CGRectGetMaxY(up)) < 1.5 && atEnd(), [NSString stringWithFormat:@"it grows upwards from %.0f to %.0f points, and the conversation gives way at its end", low.size.height, four.size.height]);
    for (int i = 0; i < 16; i++) type(@"Message", @"\n");
    double full = fieldRect(@"Message").size.height;
    for (int i = 0; i < 4; i++) type(@"Message", @"\n");
    __block double inner;
    UIScrollView *t = (UIScrollView *)field(@"Message");
    on(^{ inner = t.contentSize.height; });
    check(fabs(fieldRect(@"Message").size.height - full) < 1.0 && inner > full + 20.0, [NSString stringWithFormat:@"up to %.0f points, and then scrolls %.0f by itself", full, inner]);
    shot();
    tap(@"Send");
    check(says(@"last=send ") && says(@"draft=[]") && fabs(fieldRect(@"Message").size.height - low.size.height) < 1.0, @"the button sends, and it is as low as before");
    check(typesInto(@"Message"), @"and the keyboard stays in the composer");
    keyboard(0.0);
    check(fabs(CGRectGetMaxY(fieldRect(@"Message")) - CGRectGetMaxY(low)) < 1.5 && atEnd(), @"without a keyboard it is where it was");
    command("files");
    check(has(UIAccessibilityTraitButton, @"Remove notes-0.txt") && has(UIAccessibilityTraitButton, @"Send now: Waiting message 1"), @"files and messages that wait have their buttons");
    shot();
    tap(@"Remove notes-1.txt");
    check(says(@"last=detach 1 "), @"one takes a file away");
    tap(@"Edit: Waiting message 0");
    check(says(@"last=edit 0 "), @"one edits a message");
    command("bare");
    __block UISwitch *web;
    on(^{ web = (UISwitch *)find(mainWindow(), ^BOOL(UIView *v) { return [v isKindOfClass:UISwitch.class]; }); [web setOn:YES animated:NO]; [web sendActionsForControlEvents:UIControlEventValueChanged]; });
    check(web && says(@"web=true"), @"the switch is UIKit's");
}

static void testCompletions(void) {
    focus(@"Message");
    type(@"Message", @"@");
    check(has(UIAccessibilityTraitButton, @"Name 0, person"), @"an @ opens the list over the composer");
    CGRect row = place(button(@"Name 0, person"));
    check(row.size.height >= 43.9, [@"with rows as large as a finger: " stringByAppendingString:NSStringFromCGRect(row)]);
    shot();
    key(@"Message", UIKeyboardHIDUsageKeyboardDownArrow);
    key(@"Message", UIKeyboardHIDUsageKeyboardDownArrow);
    check(says(@"choice=2 ") && says(@"draft=[@]"), [@"Down goes through it: " stringByAppendingString:title()]);
    key(@"Message", UIKeyboardHIDUsageKeyboardUpArrow);
    key(@"Message", UIKeyboardHIDUsageKeyboardReturnOrEnter);
    check(says(@"last=pick:Name1 ") && says(@"draft=[@Name1 ]") && lacks(UIAccessibilityTraitButton, @"Name 0, person"), [@"Return picks, and breaks no line: " stringByAppendingString:title()]);
    type(@"Message", @"@");
    has(UIAccessibilityTraitButton, @"Name 0, person");
    key(@"Message", UIKeyboardHIDUsageKeyboardUpArrow);
    check(says(@"choice=29 ") && has(UIAccessibilityTraitButton, @"Name 29, person"), [@"Up from the first row shows the last one: " stringByAppendingString:title()]);
    shot();
    key(@"Message", UIKeyboardHIDUsageKeyboardEscape);
    check(says(@"last=pick: ") && lacks(UIAccessibilityTraitButton, @"Name 0, person"), @"Escape closes it");
    type(@"Message", @"@");
    tap(@"Name 3, person");
    check(says(@"last=pick:Name3 "), @"a tap picks a row");
    tap(@"Send");
}

static void testQuestions(void) {
    command("asks:choice");
    check(has(UIAccessibilityTraitButton, @"Run them"), @"a question has its answers");
    shot();
    tap(@"Not now");
    check(says(@"last=no "), @"one of them goes to the app");
    command("asks:words");
    focus(@"A name");
    type(@"A name", @"parser");
    tap(@"Answer");
    check(says(@"last=answered ") && says(@"answer=[parser]"), [@"another is answered in words: " stringByAppendingString:title()]);
    command("asks:secret");
    focus(@"Password");
    type(@"Password", @"hunter2");
    UIView *t = field(@"Password");
    __block NSString *kind, *value;
    on(^{ kind = NSStringFromClass(t.class); value = t.accessibilityValue; });
    check(says(@"answer=[7 letters]") && [kind isEqualToString:@"BKIOSSecretTextView"] && ![value containsString:@"hunter"], [NSString stringWithFormat:@"a secret one is in dots, also for VoiceOver: %@ %@", kind, value]);
    tap(@"Answer");
    check(says(@"last=unlocked "), @"and the button sends it");
    command("asks:");
}

static void testFind(void) {
    scrollTo(most());
    double at = offset();
    command("find");
    check(typesInto(@"Find in conversation"), @"the find bar gets the keyboard");
    type(@"Find in conversation", @"needle");
    check(says(@"find=1 of 12 ") && has(UIAccessibilityTraitButton, @"Next match"), [@"it counts the matches: " stringByAppendingString:title()]);
    rest(0.8);
    double first = offset();
    check(first < at - 500.0, [NSString stringWithFormat:@"and goes to the first: from %.0f to %.0f", at, first]);
    shot();
    tap(@"Next match");
    check(says(@"find=2 of 12 "), @"the button goes to the next one");
    tap(@"Next match");
    tap(@"Previous match");
    check(says(@"find=2 of 12 "), @"and the other one back");
    rest(0.8);
    double there = offset();
    check(there > first + 100.0, [NSString stringWithFormat:@"the page goes along: %.0f", there]);
    command("stream");
    check(fabs(offset() - there) < 1.5, @"new text doesn't take it away from the match");
    testRest(@"finding at rest");
    tap(@"Close");
    check(says(@"find= ") && lacks(UIAccessibilityTraitButton, @"Next match"), [@"it closes: " stringByAppendingString:title()]);
}

static void testCopying(void) {
    scrollTo(most());
    focus(@"Message");
    check(typesInto(@"Message"), @"the composer has the keyboard");
    CGRect err = place(text(@"The connection was lost.")), note = place(text(@"The model was changed."));
    check(err.size.height > 10.0 && note.size.height > 10.0, @"two notes are in sight");
    CGPoint from = CGPointMake(CGRectGetMinX(err) + 36.0, CGRectGetMidY(err)), to = CGPointMake(CGRectGetMaxX(note) - 4.0, CGRectGetMaxY(note) - 6.0);
    press(UIGestureRecognizerStateBegan, from);
    press(UIGestureRecognizerStateChanged, middle(note));
    press(UIGestureRecognizerStateChanged, to);
    press(UIGestureRecognizerStateEnded, to);
    check(waits(^{ return (BOOL)(g_menu != nil); }) && !typesNow(), @"the edit menu opens, for which the composer gives the keyboard up");
    NSString *across = copied();
    check([across hasSuffix:@"connection was lost.\n\nThe model was changed."], [@"a long press goes on into the next message: " stringByAppendingString:across]);
    shot();
    UIAccessibilityElement *answer = elements(UIAccessibilityTraitStaticText, @"That is all of it.").lastObject;
    scrollTo(offset() + CGRectGetMinY(place(answer)) - 200.0);
    answer = elements(UIAccessibilityTraitStaticText, @"That is all of it.").lastObject;
    UIEditMenuConfiguration *last = g_menu;
    CGPoint word = CGPointMake(CGRectGetMinX(place(answer)) + 8.0, CGRectGetMinY(place(answer)) + 10.0);
    press(UIGestureRecognizerStateBegan, word);
    press(UIGestureRecognizerStateEnded, word);
    waits(^{ return (BOOL)(g_menu != last); });
    NSArray<UIMenuElement *> *items = menuItems();
    check([titles(items) containsString:@"Branch"] && [copied() isEqualToString:@"Here"], [NSString stringWithFormat:@"the menu of an answer has the app's items too: %@, for %@", titles(items), copied()]);
    for (UIAction *a in items) if ([a.title isEqualToString:@"Branch"]) on(^{ [a performWithSender:nil target:nil]; });
    check(says(@"last=branch "), [@"they go to the app: " stringByAppendingString:title()]);
    UIAccessibilityElement *copy = elements(UIAccessibilityTraitButton, @"Copy message").lastObject;
    on(^{ g_board.items = @[]; [copy accessibilityActivate]; });
    check(copy && waits(^BOOL { return [g_board.string containsString:@"Here is **what** I found."]; }), @"the button under an answer copies it as it was written");
    scrollTo(most());
    double top = CGRectGetMinY(place(button(@"Ran the tests")));
    tap(@"Ran the tests");
    check(says(@"step=true") && has(UIAccessibilityTraitStaticText, @"All tests passed") && fabs(CGRectGetMinY(place(button(@"Ran the tests"))) - top) < 1.5, @"a step opens where it is");
    shot();
    rest(2.0); // the tick on the button that copied goes away by itself, which is one more frame
}

static void run(void) {
    check(says(@"n=0 "), @"the app is up");
    on(^{ mainWindow().overrideUserInterfaceStyle = getenv("BK_DARK") ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight; });
    rest(0.5);
    // BK_ONLY=copying runs one of them
    struct { const char *name; void (*run)(void); } tests[] = {
        {"cards", testCards}, {"following", testFollowing}, {"composer", testComposer}, {"completions", testCompletions},
        {"questions", testQuestions}, {"find", testFind}, {"copying", testCopying},
    };
    const char *only = getenv("BK_ONLY");
    if (only && strcmp(only, "cards") && strcmp(only, "following")) command("chat");
    if (getenv("BK_LIST")) fprintf(g_out, "%s", what().UTF8String);
    for (size_t i = 0; i < sizeof tests / sizeof *tests; i++) if (!only || !strcmp(only, tests[i].name)) tests[i].run();
    testRest(@"at rest at the end");
    on(^{ [UIPasteboard removePasteboardWithName:g_board.name]; });
    fprintf(g_out, "%s\n", g_bad == 0 ? "TALK_PASS" : "TALK_FAIL");
    fflush(g_out);
    _exit(g_bad ? 1 : 0);
}

__attribute__((constructor)) static void start(void) {
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    NSUInteger at = [args indexOfObject:@"--test-out"];
    g_out = at != NSNotFound && at + 1u < args.count ? fopen(args[at + 1u].fileSystemRepresentation, "w") : stdout;
    if (!g_out) _exit(2);
    takeOver();
    [NSThread detachNewThreadWithBlock:^{ usleep(1500000); run(); }];
}
