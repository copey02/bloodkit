// Linked into the app of scripts/test-pidesk-s2.sh --ios. The iPhone half of mac_harness.m, on the real UIKit views.
#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#import <UserNotifications/UserNotifications.h>
#import <objc/runtime.h>
#include "bloodkit_abi.h"

static int g_bad = 0;
static FILE *g_out;
static NSMutableArray<NSURL *> *g_opened;
static NSMutableArray<UNNotificationRequest *> *g_asked;
static NSSet<UNNotificationCategory *> *g_categories;

static void check(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    fprintf(g_out, "%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(g_out);
}

// --- What the app must not reach in a test ---

@interface FakeSettings : NSObject
@end
@implementation FakeSettings
- (UNAuthorizationStatus)authorizationStatus { return UNAuthorizationStatusAuthorized; }
@end
@interface FakeCenter : NSObject
@property (strong) id delegate;
@end
@implementation FakeCenter
- (void)getNotificationSettingsWithCompletionHandler:(void (^)(id))done { done([FakeSettings new]); }
- (void)requestAuthorizationWithOptions:(UNAuthorizationOptions)o completionHandler:(void (^)(BOOL, NSError *))done { (void)o; done(YES, nil); }
- (void)addNotificationRequest:(UNNotificationRequest *)r withCompletionHandler:(void (^)(NSError *))done { [g_asked addObject:r]; if (done) done(nil); }
- (void)removePendingNotificationRequestsWithIdentifiers:(NSArray *)ids { (void)ids; }
- (void)removeDeliveredNotificationsWithIdentifiers:(NSArray *)ids { (void)ids; }
- (void)getNotificationCategoriesWithCompletionHandler:(void (^)(NSSet *))done { done(g_categories ?: [NSSet set]); }
- (void)setNotificationCategories:(NSSet *)all { g_categories = all; }
- (void)setBadgeCount:(NSInteger)n withCompletionHandler:(void (^)(NSError *))done { (void)n; (void)done; }
@end
static void swap(Class c, SEL s, id block) {
    Method m = class_getInstanceMethod(c, s);
    if (!m || !class_addMethod(c, s, imp_implementationWithBlock(block), method_getTypeEncoding(m)))
        method_setImplementation(m, imp_implementationWithBlock(block));
}
static void takeOver(void) {
    g_opened = [NSMutableArray array];
    g_asked = [NSMutableArray array];
    FakeCenter *center = [FakeCenter new];
    swap(object_getClass(UNUserNotificationCenter.class), @selector(currentNotificationCenter), ^id(id me) { (void)me; return center; });
    // The first of the two pages is refused, as before iOS had it
    swap(UIApplication.class, @selector(openURL:options:completionHandler:), ^(id me, NSURL *u, NSDictionary *o, void (^done)(BOOL)) {
        (void)me; (void)o;
        [g_opened addObject:u];
        if (done) done(NO);
    });
}

/// A key of a hardware keyboard.
@interface TestKey : UIKey
@property (nonatomic) UIKeyboardHIDUsage code;
@property (nonatomic) UIKeyModifierFlags mods;
@end
@implementation TestKey
- (UIKeyboardHIDUsage)keyCode { return _code; }
- (UIKeyModifierFlags)modifierFlags { return _mods; }
@end
@interface TestPress : UIPress
@property (nonatomic, strong) TestKey *testKey;
@end
@implementation TestPress
- (UIKey *)key { return _testKey; }
@end

// --- Steps on the main thread ---

static void step(double delay, dispatch_block_t b) {
    if (delay > 0.0) usleep((useconds_t)(delay * 1e6));
    dispatch_sync(dispatch_get_main_queue(), b);
}
static UIWindow *mainWindow(void) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w.rootViewController) return w;
    }
    return nil;
}
static NSString *titleIn(UIViewController *vc) {
    if ([vc.navigationItem.title hasPrefix:@"n="]) return vc.navigationItem.title;
    for (UIViewController *c in vc.childViewControllers) {
        NSString *t = titleIn(c);
        if (t) return t;
    }
    return nil;
}
static NSString *title(void) {
    __block NSString *t;
    step(0.0, ^{ t = titleIn(mainWindow().rootViewController); });
    return t ?: @"";
}
static BOOL waits(BOOL (^is)(void)) {
    for (int i = 0; i < 200; i++) {
        __block BOOL ok;
        step(0.01, ^{ ok = is(); });
        if (ok) return YES;
    }
    return NO;
}
static BOOL says(NSString *text) { return waits(^{ return [titleIn(mainWindow().rootViewController) containsString:text]; }); }
static int count(NSString *t) { return t.length > 2u ? [[t substringFromIndex:2] intValue] : -1; }
static void command(const char *c) {
    int before = count(title());
    bk_post_user_message(0, 900u, 0u, (const uint8_t *)c, strlen(c));
    waits(^BOOL { return count(titleIn(mainWindow().rootViewController)) > before; });
}
static UIView *find(UIView *in, BOOL (^is)(UIView *)) {
    if (is(in)) return in;
    for (UIView *v in in.subviews) { UIView *f = find(v, is); if (f) return f; }
    return nil;
}
static UIView<UITextInput> *text(Class c, NSString *label) {
    __block UIView *v;
    step(0.0, ^{ v = find(mainWindow(), ^BOOL(UIView *x) { return [x isKindOfClass:c] && [x.accessibilityLabel isEqualToString:label]; }); });
    return (UIView<UITextInput> *)v;
}
static UITextView *area(NSString *label) { return (UITextView *)text(UITextView.class, label); }
static void focus(UIView *v) { step(0.0, ^{ [v becomeFirstResponder]; }); step(0.15, ^{}); }
static void key(UIView *v, UIKeyboardHIDUsage code, UIKeyModifierFlags mods) {
    step(0.0, ^{
        TestPress *p = [TestPress new];
        p.testKey = [TestKey new];
        p.testKey.code = code;
        p.testKey.mods = mods;
        [v pressesBegan:[NSSet setWithObject:p] withEvent:nil];
    });
    step(0.05, ^{});
}
/// How many pixels of the view have much more blue than red, as the app's tint does.
static int accentPixels(UIView *v) {
    __block int n = 0;
    step(0.15, ^{
        int w = (int)v.bounds.size.width, h = (int)v.bounds.size.height;
        uint8_t *px = calloc((size_t)w * (size_t)h, 4);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef ctx = CGBitmapContextCreate(px, (size_t)w, (size_t)h, 8, (size_t)w * 4, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        CGContextTranslateCTM(ctx, 0, h);
        CGContextScaleCTM(ctx, 1, -1);
        [v.layer renderInContext:ctx];
        for (int i = 0; i < w * h; i++) if (px[i * 4 + 3] > 120 && px[i * 4 + 2] > px[i * 4] + 90) n++;
        CGContextRelease(ctx);
        CGColorSpaceRelease(cs);
        free(px);
    });
    return n;
}

static void testAreas(void) {
    UITextView *note = area(@"Note"), *usual = area(@"Usual");
    step(0.0, ^{
        check(note.spellCheckingType != UITextSpellCheckingTypeNo && note.autocorrectionType != UITextAutocorrectionTypeNo && note.smartQuotesType != UITextSmartQuotesTypeNo,
              @"bare: spell check, autocorrect and smart quotes stay");
        check(!note.isFindInteractionEnabled && CGColorGetAlpha(note.backgroundColor.CGColor) == 0.0, @"bare: no background and no find bar");
        check(usual != nil && usual != note, @"a usual area beside it");
    });
    focus(note);
    command("other");
    key(note, UIKeyboardHIDUsageKeyboardEscape, 0);
    check(says(@"last=closed"), @"Escape in an area with `escapes` runs the page's command");
    UIView *field = text(UITextField.class, @"Find");
    command("other");
    focus(field);
    key(field, UIKeyboardHIDUsageKeyboardEscape, 0);
    check(field && says(@"last=closed"), @"Escape in a field with `text_field_escapes` too");
}

static void testLists(void) {
    UITextView *note = area(@"Note");
    focus(note);
    step(0.0, ^{ note.selectedRange = NSMakeRange(note.text.length, 0); [note insertText:@"!"]; });
    check(says(@"last=typed caret=18") && says(@"@anna!]"), [@"on_typed: the caret after a key: " stringByAppendingString:title()]);
    step(0.0, ^{ note.selectedRange = NSMakeRange(3, 0); [note insertText:@"é"]; });
    check(says(@"caret=5 "), [@"on_typed: in bytes, in the middle of the text: " stringByAppendingString:title()]);
    step(0.0, ^{ [note deleteBackward]; });
    check(says(@"caret=3 "), @"on_typed: and after a deletion");
    step(0.0, ^{ note.selectedRange = NSMakeRange(note.text.length, 0); [note deleteBackward]; });
    check(says(@"note=[Hi @ann and @anna]"), title());

    command("lists");
    NSArray *keys = @[@[@(UIKeyboardHIDUsageKeyboardUpArrow), @"up"], @[@(UIKeyboardHIDUsageKeyboardDownArrow), @"down"], @[@(UIKeyboardHIDUsageKeyboardReturnOrEnter), @"return"],
                      @[@(UIKeyboardHIDUsageKeyboardTab), @"tab"], @[@(UIKeyboardHIDUsageKeyboardEscape), @"escape"]];
    for (NSArray *k in keys) {
        key(note, [k[0] integerValue], 0);
        check(says([NSString stringWithFormat:@"last=key:%@ ", k[1]]), [NSString stringWithFormat:@"with_lists: %@ goes to the page", k[1]]);
    }
    // UIKit asks the area itself for its key commands: those that come before its own arrows, Tab and Return
    __block NSArray<UIKeyCommand *> *first;
    step(0.0, ^{ first = [note.keyCommands filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(UIKeyCommand *c, NSDictionary *b) { (void)b; return c.wantsPriorityOverSystemBehavior && c.modifierFlags == 0; }]]; });
    NSDictionary *inputs = @{UIKeyInputUpArrow : @"up", UIKeyInputDownArrow : @"down", @"\r" : @"return", @"\t" : @"tab", UIKeyInputEscape : @"escape"};
    check(first.count == inputs.count, @"with_lists: key commands for the five keys come before the text's own");
    for (UIKeyCommand *c in first) {
        command("other");
        step(0.0, ^{ [UIApplication.sharedApplication sendAction:c.action to:note from:c forEvent:nil]; });
        check(inputs[c.input] && says([NSString stringWithFormat:@"last=key:%@ ", inputs[c.input]]), [NSString stringWithFormat:@"with_lists: the command for %@ goes to the page", inputs[c.input]]);
    }
    step(0.1, ^{});
    int sent = count(title());
    key(note, UIKeyboardHIDUsageKeyboardDownArrow, 0);
    step(0.1, ^{});
    int each = count(title()) - sent;
    step(0.0, ^{
        TestPress *p = [TestPress new];
        p.testKey = [TestKey new];
        p.testKey.code = UIKeyboardHIDUsageKeyboardDownArrow;
        [note pressesBegan:[NSSet setWithObject:p] withEvent:nil];
        for (UIKeyCommand *c in first) if ([c.input isEqualToString:UIKeyInputDownArrow]) [UIApplication.sharedApplication sendAction:c.action to:note from:c forEvent:nil];
    });
    step(0.1, ^{});
    check(each > 0 && count(title()) - sent == 2 * each, [NSString stringWithFormat:@"with_lists: a key that comes both ways counts once (%d, %d)", each, count(title()) - sent]);
    command("other");
    step(0.0, ^{ check(![note.delegate textView:note shouldChangeTextInRange:note.selectedRange replacementText:@"\n"], @"with_lists: the screen's Return isn't typed"); });
    check(says(@"last=key:return") && says(@"@anna]"), @"with_lists: it goes to the page");
    key(note, UIKeyboardHIDUsageKeyboardReturnOrEnter, UIKeyModifierShift);
    check(says(@"@anna|]"), [@"with_lists: Shift+Return breaks the line: " stringByAppendingString:title()]);
    key(note, UIKeyboardHIDUsageKeyboardReturnOrEnter, UIKeyModifierAlternate);
    check(says(@"@anna||]"), @"with_lists: Option+Return too");
    step(0.0, ^{ [note deleteBackward]; [note deleteBackward]; });
    command("lists");
    step(0.0, ^{
        BOOL none = YES;
        for (UIKeyCommand *c in note.keyCommands) none = none && ![c.input isEqualToString:UIKeyInputUpArrow];
        check(none, @"without a list the arrows are the text's");
    });
    step(0.0, ^{ check([note.delegate textView:note shouldChangeTextInRange:note.selectedRange replacementText:@"\n"], @"without a list Return breaks the line"); });
}

static void testReplace(void) {
    UITextView *note = area(@"Note");
    check(says(@"note=[Hi @ann and @anna]"), title());
    step(0.0, ^{ [note.undoManager removeAllActions]; });
    int n = count(title());
    command("take");
    check(says(@"note=[Hi @béa  and @anna]"), [@"text_replace: " stringByAppendingString:title()]);
    check(says(@"last=typed caret=9 ") && count(title()) == n + 2, @"text_replace: the app hears of it once, with the caret after the text");
    step(0.0, ^{ check(note.selectedRange.location == 8u && note.selectedRange.length == 0u, @"text_replace: the caret stands after it"); });
    command("far");
    check([title() containsString:@"last=far"] && [title() containsString:@"@béa  and"], @"text_replace: nothing past the end");
    command("split");
    check([title() containsString:@"last=split"] && [title() containsString:@"@béa  and"], @"text_replace: nothing inside a character");
    step(0.0, ^{ check(note.undoManager.canUndo, @"text_replace: there is something to undo"); [note.undoManager undo]; });
    check(says(@"note=[Hi @ann and @anna]"), [@"text_replace: one Undo takes it back: " stringByAppendingString:title()]);
    step(0.0, ^{ [note.undoManager redo]; });
    check(says(@"note=[Hi @béa  and @anna]"), @"text_replace: and Redo brings it again");
    step(0.0, ^{ [note.undoManager undo]; });
    command("find");
    check(says(@"find=abc "), [@"text_replace: in a one-line field: " stringByAppendingString:title()]);
}

static void testMarks(void) {
    UITextView *note = area(@"Note");
    check(says(@"note=[Hi @ann and @anna]"), title());
    focus(area(@"Usual"));
    int before = accentPixels(note);
    command("marks");
    int with = accentPixels(note);
    check(before == 0 && with > 20, [NSString stringWithFormat:@"with_marks: coloured pixels %d, then %d", before, with]);
    step(0.0, ^{
        __block BOOL plain = YES;
        UIColor *first = [note.textStorage attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL];
        [note.textStorage enumerateAttribute:NSForegroundColorAttributeName inRange:NSMakeRange(0, note.text.length) options:0
                                  usingBlock:^(UIColor *c, NSRange r, BOOL *stop) { (void)r; (void)stop; plain = plain && [c isEqual:first]; }];
        check(plain, @"with_marks: the text itself has no colour");
    });
    step(0.0, ^{ note.selectedRange = NSMakeRange(0, 0); [note insertText:@"\n"]; });
    int moved = accentPixels(note);
    check(says(@"note=[|Hi") && abs(moved - with) < with / 4 + 8, [NSString stringWithFormat:@"with_marks: still there after an edit and a new layout (%d)", moved]);
    command("marks");
    check(accentPixels(note) == 0, @"with_marks: gone with the words");
}

static BOOL dot(UITextView *tv, NSUInteger i) {
    UniChar c = 0x2022;
    CGGlyph g = 0;
    CTFontGetGlyphsForCharacters((__bridge CTFontRef)tv.font, &c, &g, 1);
    [tv.layoutManager ensureLayoutForTextContainer:tv.textContainer];
    return [tv.layoutManager CGGlyphAtIndex:[tv.layoutManager glyphIndexForCharacterAtIndex:i]] == g;
}
static void testSecret(void) {
    UITextView *tv = area(@"Key");
    __block UIButton *eye;
    step(0.0, ^{
        eye = (UIButton *)find(tv, ^BOOL(UIView *x) { return [x isKindOfClass:UIButton.class]; });
        BOOL all = YES;
        for (NSUInteger i = 0; i < tv.text.length; i++) if ([tv.text characterAtIndex:i] != '\n') all = all && dot(tv, i);
        check(all && [tv.text containsString:@"\n"], @"secret: dots on both lines");
        check(![tv.accessibilityValue containsString:@"first"] && [tv.accessibilityValue containsString:@"•"], @"secret: VoiceOver gets dots");
        check(tv.secureTextEntry && tv.autocorrectionType == UITextAutocorrectionTypeNo, @"secret: a secure keyboard that learns nothing");
    });
    focus(tv);
    step(0.0, ^{
        tv.selectedRange = NSMakeRange(0, 5);
        check(![tv canPerformAction:@selector(copy:) withSender:nil] && ![tv canPerformAction:@selector(cut:) withSender:nil], @"secret: no Copy and no Cut");
        tv.selectedRange = NSMakeRange(tv.text.length, 0);
        [tv insertText:@"z"];
        check(!dot(tv, tv.text.length - 1u) && dot(tv, tv.text.length - 2u), @"secret: the typed character shows, the one before it doesn't");
    });
    step(1.2, ^{ check(dot(tv, tv.text.length - 1u), @"secret: and is a dot a second later"); });
    step(0.0, ^{
        check([eye.accessibilityLabel isEqualToString:@"Show"] && eye.frame.size.width >= 44.0, @"secret: an eye button that says Show");
        [eye sendActionsForControlEvents:UIControlEventTouchUpInside];
        tv.selectedRange = NSMakeRange(0, 5);
        check(!dot(tv, 0) && [eye.accessibilityLabel isEqualToString:@"Hide"] && (tv.font.fontDescriptor.symbolicTraits & UIFontDescriptorTraitMonoSpace), @"secret: the eye shows the text in a monospaced font");
        check([tv canPerformAction:@selector(copy:) withSender:nil], @"secret: what it shows can be copied");
    });
    command("other");
    step(0.0, ^{ check(!dot(tv, 0), @"secret: the eye's word counts until the app says otherwise"); [eye sendActionsForControlEvents:UIControlEventTouchUpInside]; check(dot(tv, 0), @"secret: the eye hides it again"); });
    command("reveal");
    step(0.2, ^{ check(!dot(tv, 0), @"secret: with_revealed(true) shows it"); });
    command("reveal");
    step(0.2, ^{ check(dot(tv, 0) && tv.secureTextEntry, @"secret: with_revealed(false) hides it"); });
}

// --- Tabs in the bar, and the detail beside the list ---

static UISplitViewController *splitIn(UIViewController *vc) {
    if ([vc isKindOfClass:UISplitViewController.class]) return (UISplitViewController *)vc;
    for (UIViewController *c in vc.childViewControllers) { UISplitViewController *s = splitIn(c); if (s) return s; }
    return nil;
}
static UISplitViewController *split(void) { return splitIn(mainWindow().rootViewController); }
static UINavigationItem *detailItem(void) {
    UIViewController *vc = [split() viewControllerForColumn:UISplitViewControllerColumnSecondary];
    UINavigationController *nav = [vc isKindOfClass:UINavigationController.class] ? (UINavigationController *)vc : vc.navigationController;
    return nav.topViewController.navigationItem;
}
static UISegmentedControl *tabs(void) {
    UIView *v = detailItem().titleView;
    return [v isKindOfClass:UISegmentedControl.class] ? (UISegmentedControl *)v : nil;
}

static void testTabs(void) {
    check(waits(^BOOL { return tabs() != nil; }), @"tabs: a segmented control in place of the detail's title");
    __block UISegmentedControl *t;
    step(0.0, ^{
        t = tabs();
        check(t.numberOfSegments == 3u && t.selectedSegmentIndex == 0 && [t imageForSegmentAtIndex:1] != nil, @"tabs: three symbols, the first chosen");
        check([[t imageForSegmentAtIndex:1].accessibilityLabel isEqualToString:@"Files"], @"tabs: a name for VoiceOver");
        check([detailItem().title isEqualToString:@"Info"] && detailItem().rightBarButtonItems.count + detailItem().leftBarButtonItems.count == 2u, @"tabs: the page keeps its title and its two buttons");
        check(t.window != nil && t.bounds.size.width > 90.0, [NSString stringWithFormat:@"tabs: they show, %.0f pt wide", t.bounds.size.width]);
        t.selectedSegmentIndex = 1;
        [t sendActionsForControlEvents:UIControlEventValueChanged];
    });
    __block BOOL back = NO;
    check(waits(^BOOL { if (tabs().selectedSegmentIndex != 1) back = YES; return [titleIn(mainWindow().rootViewController) containsString:@"tab=1 "]; }) && says(@"last=tab "), [@"tabs: a pick reaches the app: " stringByAppendingString:title()]);
    step(0.2, ^{ check(!back && tabs() == t && t.selectedSegmentIndex == 1, @"tabs: the pick stays all the while, in the same control"); });
    command("buttons");
    check(waits(^BOOL { return detailItem().titleView == nil; }), @"tabs: gone when the page has none, and the title is back");
    command("tabs");
    check(waits(^BOOL { return tabs() != nil && detailItem().rightBarButtonItems.count + detailItem().leftBarButtonItems.count == 0u; }), @"tabs: back without buttons");
    step(0.0, ^{ check(tabs().selectedSegmentIndex == 1, @"tabs: on the tab the app has"); });
    command("both");

    // The detail is always there: the list goes over it and away
    step(0.0, ^{
        check(split() && !split().isCollapsed, @"toggle_detail: a list beside its detail");
        fprintf(g_out, "     display mode %ld\n", (long)split().displayMode);
    });
    __block UISplitViewControllerDisplayMode mode;
    step(0.0, ^{ mode = split().displayMode; });
    command("toggle");
    step(0.6, ^{ check(split().displayMode == mode, @"toggle_detail: beside each other both stay"); });
    step(0.0, ^{ split().preferredSplitBehavior = UISplitViewControllerSplitBehaviorOverlay; split().preferredDisplayMode = UISplitViewControllerDisplayModeSecondaryOnly; });
    check(waits(^BOOL { return split().displayMode == UISplitViewControllerDisplayModeSecondaryOnly; }), @"toggle_detail: a list that is away");
    command("toggle");
    check(waits(^BOOL { return split().displayMode == UISplitViewControllerDisplayModeOneOverSecondary; }), @"toggle_detail: comes over the detail");
    step(0.6, ^{});
    command("toggle");
    check(waits(^BOOL { return split().displayMode == UISplitViewControllerDisplayModeSecondaryOnly; }), @"toggle_detail: and goes away again");
    step(0.0, ^{ split().preferredSplitBehavior = UISplitViewControllerSplitBehaviorTile; split().preferredDisplayMode = UISplitViewControllerDisplayModeOneBesideSecondary; });
    check(waits(^BOOL { return split().displayMode == mode; }), @"toggle_detail: beside each other again");
}

static void testEffects(void) {
    command("settings");
    check(waits(^{ return (BOOL)(g_opened.count == 2u); }) && [g_opened[0].absoluteString isEqualToString:UIApplicationOpenNotificationSettingsURLString] &&
          [g_opened[1].absoluteString isEqualToString:UIApplicationOpenSettingsURLString], @"open_notification_settings: the app's page, or else its settings");
    command("notify");
    check(waits(^{ return (BOOL)(g_asked.count == 1u); }), @"notify_with_actions: a request");
    UNNotificationRequest *r = g_asked.firstObject;
    check([r.identifier containsString:@"smalls://run/7"] && r.content.categoryIdentifier.length > 0u, @"notify_with_actions: its URL is its id");
    check([g_categories.anyObject.actions.firstObject isKindOfClass:UNTextInputNotificationAction.class], @"notify_with_actions: a button that asks for text");

    command("pictures");
    __block UIViewController *viewer;
    check(waits(^BOOL { viewer = mainWindow().rootViewController.presentedViewController; return viewer != nil; }) && viewer.modalPresentationStyle == UIModalPresentationFullScreen, @"show_pictures: a full screen");
    NSString *(^counter)(void) = ^{
        __block UILabel *l;
        step(0.05, ^{ l = (UILabel *)find(viewer.view, ^BOOL(UIView *x) { return [x isKindOfClass:UILabel.class] && [((UILabel *)x).text hasPrefix:@"Image "]; }); });
        return l.text ?: @"";
    };
    check([counter() isEqualToString:@"Image 2 of 2"], [@"show_pictures: at the second of two: " stringByAppendingString:counter()]);
    step(0.0, ^{
        int ways = 0;
        for (UIGestureRecognizer *g in viewer.view.gestureRecognizers) if ([g isKindOfClass:UISwipeGestureRecognizer.class]) ways |= (int)((UISwipeGestureRecognizer *)g).direction;
        check(ways == (UISwipeGestureRecognizerDirectionLeft | UISwipeGestureRecognizerDirectionRight), @"show_pictures: takes swipes both ways");
        check([viewer accessibilityScroll:UIAccessibilityScrollDirectionRight], @"show_pictures: VoiceOver's scroll turns back");
        check(![viewer accessibilityScroll:UIAccessibilityScrollDirectionRight], @"show_pictures: and stops at the first");
    });
    check([counter() isEqualToString:@"Image 1 of 2"], counter());
}

static void run(void) {
    check(says(@"n=0 "), @"the app is up");
    step(0.0, ^{ takeOver(); });
    testAreas();
    testLists();
    testReplace();
    testMarks();
    testSecret();
    command("show");
    check(says(@"last=show"), @"show_detail: another count is no harm on a page without a hidden detail");
    testTabs();
    testEffects();
    fprintf(g_out, "%s\n", g_bad == 0 ? "SMALLS_PASS" : "SMALLS_FAIL");
    fflush(g_out);
    _exit(g_bad ? 1 : 0);
}

__attribute__((constructor)) static void start(void) {
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    NSUInteger at = [args indexOfObject:@"--test-out"];
    g_out = at != NSNotFound && at + 1u < args.count ? fopen(args[at + 1u].fileSystemRepresentation, "w") : stdout;
    if (!g_out) _exit(2);
    [NSThread detachNewThreadWithBlock:^{ usleep(1500000); run(); }];
}
