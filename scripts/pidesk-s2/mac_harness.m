// Loaded into the app of scripts/test-pidesk-s2.sh on the Mac. Presses keys, clicks and sends commands, and looks at the real
// AppKit views. The app stays in the background: `active` below only pretends, and secure input is counted, never switched on.
#include <stdatomic.h>
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <UserNotifications/UserNotifications.h>
#import <objc/runtime.h>
#import <dlfcn.h>

static int g_shot = 0, g_bad = 0, g_secure = 0, g_secureOn = 0;
static BOOL g_active = NO;
static NSEvent *g_event;
static NSMutableArray<NSURL *> *g_opened;
static NSMutableArray<UNNotificationRequest *> *g_asked;
static NSSet<UNNotificationCategory *> *g_categories;
static void (*post)(uint64_t, uint32_t, uint32_t, const uint8_t *, size_t);

static OSStatus countOn(void) { g_secure++; g_secureOn++; return 0; }
static OSStatus countOff(void) { g_secure--; return 0; }
extern OSStatus EnableSecureEventInput(void);
extern OSStatus DisableSecureEventInput(void);
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *now, *was; } swaps[] = {
    { (const void *)countOn, (const void *)EnableSecureEventInput }, { (const void *)countOff, (const void *)DisableSecureEventInput },
};

static void check(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    printf("%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(stdout);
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
    swap(NSWorkspace.class, @selector(openURL:), ^BOOL(id me, NSURL *u) { (void)me; [g_opened addObject:u]; return YES; });
    swap(object_getClass(NSApp), @selector(isActive), ^BOOL(id me) { (void)me; return g_active; });
    Method current = class_getInstanceMethod(object_getClass(NSApp), @selector(currentEvent));
    NSEvent *(*was)(id, SEL) = (void *)method_getImplementation(current);
    swap(object_getClass(NSApp), @selector(currentEvent), ^NSEvent *(id me) { return g_event ?: was(me, @selector(currentEvent)); });
}

// --- Steps on the main thread ---

static void step(double delay, dispatch_block_t b) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ b(); dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}
static NSWindow *mainWindow(void) {
    for (NSWindow *w in NSApp.windows) if ([w.title hasPrefix:@"n="]) return w;
    return nil;
}
static NSString *title(void) {
    __block NSString *t;
    step(0.0, ^{ t = [mainWindow().title copy]; });
    return t ?: @"";
}
static BOOL waits(BOOL (^is)(void)) {
    for (int i = 0; i < 300; i++) {
        __block BOOL ok;
        step(0.01, ^{ ok = is(); });
        if (ok) return YES;
    }
    return NO;
}
static BOOL says(NSString *text) { return waits(^{ return [mainWindow().title containsString:text]; }); }
static int count(void) { return [[title() substringFromIndex:2] intValue]; }
static void command(const char *c) {
    int before = count();
    post(0, 900u, 0u, (const uint8_t *)c, strlen(c));
    waits(^BOOL { return [[mainWindow().title substringFromIndex:2] intValue] > before; });
}

static NSView *find(NSView *in, BOOL (^is)(NSView *)) {
    if (is(in)) return in;
    for (NSView *v in in.subviews) { NSView *f = find(v, is); if (f) return f; }
    return nil;
}
static NSTextView *area(NSString *label) {
    __block NSView *v;
    step(0.0, ^{ v = find(mainWindow().contentView, ^BOOL(NSView *x) { return [x isKindOfClass:NSTextView.class] && [x.accessibilityLabel isEqualToString:label]; }); });
    return (NSTextView *)v;
}
static void focus(NSView *v) { step(0.0, ^{ [mainWindow() makeFirstResponder:v]; }); step(0.1, ^{}); }
/// A key as the window gives it to the view with the keyboard.
static void key(NSString *chars, unsigned short code, NSEventModifierFlags mods) {
    step(0.0, ^{
        g_event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods timestamp:CACurrentMediaTime()
                               windowNumber:mainWindow().windowNumber context:nil characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code];
        [mainWindow().firstResponder keyDown:g_event];
        g_event = nil;
    });
    step(0.05, ^{});
}
static NSString *const UP = @"\uF700", *const DOWN = @"\uF701";

/// How many pixels of the view have much more of the accent colour's blue than of red.
static int accentPixels(NSView *v) {
    __block int n = 0;
    step(0.1, ^{
        NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
        [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
        if (getenv("BK_SHOT")) [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[NSString stringWithFormat:@"%s-%d.png", getenv("BK_SHOT"), ++g_shot] atomically:YES];
        for (NSInteger y = 0; y < rep.pixelsHigh; y++) for (NSInteger x = 0; x < rep.pixelsWide; x++) {
            NSColor *c = [[rep colorAtX:x y:y] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            if (c.alphaComponent > 0.5 && c.blueComponent - c.redComponent > 0.35) n++;
        }
    });
    return n;
}

static NSSplitViewItem *inspector(void) {
    __block NSSplitViewItem *item;
    step(0.0, ^{
        NSMutableArray *todo = [NSMutableArray arrayWithObject:mainWindow().contentViewController ?: (id)NSNull.null];
        NSSplitView *sv = (NSSplitView *)find(mainWindow().contentView, ^BOOL(NSView *x) { return [x isKindOfClass:NSSplitView.class]; });
        if ([sv.delegate isKindOfClass:NSSplitViewController.class]) [todo addObject:sv.delegate];
        for (id vc in todo) if ([vc isKindOfClass:NSSplitViewController.class])
            for (NSSplitViewItem *i in ((NSSplitViewController *)vc).splitViewItems) if (i.behavior == NSSplitViewItemBehaviorInspector) item = i;
    });
    return item;
}

static void testDetail(void) {
    check(inspector() != nil, @"show_detail: the page has an inspector");
    command("show");
    step(0.8, ^{});
    check(!inspector().isCollapsed, @"show_detail: open after the first request");
    NSSplitViewItem *item = inspector();
    step(0.0, ^{ item.collapsed = YES; });
    step(0.6, ^{});
    check(inspector().isCollapsed, @"show_detail: stays closed when the person closes it");
    command("other");
    step(0.4, ^{});
    check(inspector().isCollapsed, @"show_detail: another update leaves it closed");
    command("show");
    step(0.8, ^{});
    check(!inspector().isCollapsed, @"show_detail: the next request opens it again");
}

// --- Tabs and buttons over the inspector ---

static _Atomic uint64_t g_frames, g_wakes, g_steps;
static uint64_t all(void) { return atomic_load(&g_frames) + atomic_load(&g_wakes) + atomic_load(&g_steps); }
static _Atomic BOOL g_pretends;
static CGFloat g_shown;

static id splits(void) {
    NSView *canvas = find(mainWindow().contentView, ^BOOL(NSView *x) { return [x respondsToSelector:NSSelectorFromString(@"splitManager")]; });
    return [canvas valueForKey:@"splitManager"];
}
static CGFloat shownNow(void) { return [[splits() valueForKey:@"inspectorShown"] doubleValue]; }
static NSToolbarItem *barItem(NSString *label) {
    for (NSToolbarItem *i in mainWindow().toolbar.items) if ([i.label isEqualToString:label]) return i;
    return nil;
}
static NSView *viewerOf(NSToolbarItem *item) {
    return item ? find(mainWindow().contentView.superview, ^BOOL(NSView *x) {
        return [NSStringFromClass(x.class) isEqualToString:@"NSToolbarItemViewer"] && [x valueForKey:@"item"] == item;
    }) : nil;
}
static NSRect placeOf(NSString *label) {
    NSView *v = viewerOf(barItem(label));
    return v ? [v convertRect:v.bounds toView:nil] : NSZeroRect;
}
static NSSegmentedControl *tabs(void) { return (NSSegmentedControl *)find(barItem(@"Info").view, ^BOOL(NSView *x) { return [x isKindOfClass:NSSegmentedControl.class]; }); }
/// Whether a flexible space stands right of the last item over the inspector, and holds the button at the window's edge.
static BOOL spaceAtEdge(void) {
    NSArray<NSToolbarItem *> *all = mainWindow().toolbar.items;
    return all.count > 1u && [all[all.count - 2u].itemIdentifier isEqualToString:NSToolbarFlexibleSpaceItemIdentifier];
}
/// The toolbar as it is when so much of the inspector is in the window.
static void pretend(CGFloat shown) {
    g_shown = shown;
    atomic_store(&g_pretends, shown >= 0.0);
    NSView *canvas = find(mainWindow().contentView, ^BOOL(NSView *x) { return [x respondsToSelector:NSSelectorFromString(@"toolbarFollowsInspector")]; });
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    [canvas performSelector:NSSelectorFromString(@"toolbarFollowsInspector")];
#pragma clang diagnostic pop
    [mainWindow().contentView.superview layoutSubtreeIfNeeded];
}

/// Follows one slide until it rests, turned round once so much of the pane is left (or never, below 0).
static void slide(NSString *what, const char *request, BOOL opens, CGFloat turnAt) {
    __block CGFloat last = -1.0, edge = NSMinX(placeOf(@"Page")), worst = 0.0, corner = 0.0;
    __block BOOL inside = YES, faded = NO, turned = NO, jumped = NO, moved = NO;
    __block int still = 0, between = 0;
    step(0.0, ^{ last = shownNow(); corner = NSMaxX(placeOf(@"Inspector")); });
    post(0, 900u, 0u, (const uint8_t *)request, strlen(request));
    for (int i = 0; i < 400 && still < 15; i++) step(0.008, ^{
        CGFloat now = shownNow(), wide = mainWindow().frame.size.width;
        still = moved && now == last ? still + 1 : 0;
        if (now != last) moved = YES;
        CGFloat at = NSMinX(placeOf(@"Page"));
        // The page's own button goes with the pane: never further in one step than the pane did, but for the last few points
        CGFloat extra = fabs(at - edge) - fabs(now - last);
        worst = fmax(worst, extra);
        if (extra > 24.0) jumped = YES;
        edge = at;
        last = now;
        if (now > 0.0 && now < 289.0) between++;
        for (NSString *label in @[@"Info", @"Pin", @"More"]) {
            NSRect r = placeOf(label);
            if (NSIsEmptyRect(r)) continue;
            // Over the pane, and clear of the button at the window's edge. The glass reaches a few points past the item.
            if (now < 289.0 && (NSMinX(r) < wide - now - 4.0 || NSMaxX(r) > wide - 40.0)) inside = NO;
            NSView *seen = [label isEqualToString:@"Info"] ? tabs() : viewerOf(barItem(label)).subviews.firstObject;
            if (seen.alphaValue < 0.95) faded = YES;
        }
        if (turnAt >= 0.0 && !turned && moved && (opens ? now > turnAt : now < turnAt)) {
            turned = YES;
            post(0, 900u, 0u, (const uint8_t *)"toggle", 6u);
        }
    });
    BOOL open = turnAt >= 0.0 ? !opens : opens;
    step(0.3, ^{
        check(between > 3 && (turnAt < 0.0 || turned), [NSString stringWithFormat:@"%@: seen in %d steps on the way", what, between]);
        check(open ? shownNow() > 289.0 : shownNow() == 0.0, [NSString stringWithFormat:@"%@: ends %@ (%.0f pt)", what, open ? @"open" : @"closed", shownNow()]);
        check(inside && !jumped, [NSString stringWithFormat:@"%@: the items stay over the pane, and the page's button beside it (%.0f pt off at most)", what, worst]);
        check(faded, [what stringByAppendingString:@": they fade"]);
        check((barItem(@"Info") != nil) == open && (barItem(@"Pin") != nil) == open && (barItem(@"More") != nil) == open, [what stringByAppendingString:open ? @": all of them are there" : @": none is left"]);
        check(fabs(NSMaxX(placeOf(@"Inspector")) - corner) < 1.0, [what stringByAppendingString:@": the button at the window's edge stays"]);
    });
}

static void testTabs(void) {
    step(0.0, ^{ check(shownNow() > 289.0, @"tabs: the inspector is open"); });
    step(0.0, ^{
        NSSegmentedControl *t = tabs();
        check(t.segmentCount == 3 && t.selectedSegment == 0 && [t imageForSegment:1] != nil, @"tabs: three symbols in the toolbar, the first chosen");
        check([[t imageForSegment:1].accessibilityDescription isEqualToString:@"Files"] && [[t toolTipForSegment:1] isEqualToString:@"Files"], @"tabs: a name for VoiceOver and the pointer");
        NSRect i = placeOf(@"Info"), p = placeOf(@"Pin"), m = placeOf(@"More");
        CGFloat left = mainWindow().frame.size.width - shownNow();
        check(NSMinX(i) >= left - 1.0 && NSMinX(p) >= NSMaxX(i) && NSMinX(m) >= NSMaxX(p) && NSMinX(placeOf(@"Page")) < left, @"tabs: over the inspector, then its buttons, and the page's own button left of it");
        t.selectedSegment = 1;
        [t sendAction:t.action to:t.target];
    });
    check(says(@"last=tab ") && says(@"tab=1 "), [@"tabs: a pick reaches the app: " stringByAppendingString:title()]);
    step(0.1, ^{ check(tabs().selectedSegment == 1, @"tabs: and stays"); });
    step(0.0, ^{ NSToolbarItem *pin = barItem(@"Pin"); [NSApp sendAction:pin.action to:pin.target from:pin]; });
    check(says(@"last=pin "), @"tabs: the button beside them too");

    // Every step of the way, whatever the display and the spring make of it
    Class c = NSClassFromString(@"BKMacHostedSplitManager");
    Method m = class_getInstanceMethod(c, NSSelectorFromString(@"inspectorShown"));
    CGFloat (*was)(id, SEL) = (void *)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^CGFloat(id me) { return atomic_load(&g_pretends) ? g_shown : was(me, NSSelectorFromString(@"inspectorShown")); }));
    command("tabs");
    step(0.2, ^{
        CGFloat whole = tabs().intrinsicContentSize.width;
        struct { CGFloat shown; BOOL tabs, space; } at[] = {
            {260, YES, YES}, {130, YES, YES}, {96, YES, YES}, {95, NO, YES}, {45, NO, YES}, {44, NO, NO}, {43, NO, NO}, {36, NO, NO}, {35, NO, NO}, {0, NO, NO},
            {35, NO, NO}, {36, NO, NO}, {43, NO, NO}, {44, NO, NO}, {45, NO, YES}, {95, NO, YES}, {96, YES, YES}, {130, YES, YES}, {260, YES, YES},
        };
        for (size_t i = 0; i < sizeof(at) / sizeof(at[0]); i++) {
            pretend(at[i].shown);
            CGFloat w = tabs().superview.frame.size.width, want = fmin(whole, at[i].shown - 60.0);
            check((barItem(@"Info") != nil) == at[i].tabs && spaceAtEdge() == at[i].space && (!at[i].tabs || fabs(w - want) < 0.6),
                  [NSString stringWithFormat:@"%.0f pt of the inspector: %@%@ (%.0f pt of %.0f)", at[i].shown, at[i].tabs ? @"tabs" : @"no tabs", at[i].space ? @" and the space" : @", no space", w, whole]);
        }
        pretend(110.0);
        NSView *glass = tabs();
        while (glass && ![NSStringFromClass(glass.class) isEqualToString:@"NSToolbarPlatterView"]) glass = glass.superview;
        check(tabs().alphaValue < 0.2 && (!glass || (glass.alphaValue > tabs().alphaValue && glass.alphaValue < 0.5)),
              [NSString stringWithFormat:@"110 pt: the symbols fade before their glass (%.2f, %.2f)", tabs().alphaValue, glass ? glass.alphaValue : 1.0]);
        pretend(-1.0);
        check(tabs().alphaValue == 1.0 && fabs(tabs().superview.frame.size.width - whole) < 0.6, @"and whole again at rest");
    });
    command("buttons");
    step(0.2, ^{
        check(barItem(@"Info") == nil && barItem(@"Pin") && barItem(@"More"), @"buttons without tabs");
        BOOL before = YES;
        int leaves = 0;
        for (CGFloat w = 289.0; w >= 0.0; w -= 1.0) {
            pretend(w);
            BOOL pin = barItem(@"Pin") != nil, more = barItem(@"More") != nil;
            if (more && !pin) before = NO; // they leave from the right
            NSRect last = placeOf(more ? @"More" : @"Pin");
            if ((pin || more) && NSMaxX(last) > mainWindow().frame.size.width - 40.0) before = NO;
            if (!pin && !more && !leaves) leaves = (int)w;
        }
        check(before && leaves > 44 && leaves < 130, [NSString stringWithFormat:@"buttons: they leave from the right, the last at %d pt, before they would touch the one at the edge", leaves]);
        pretend(-1.0);
        check(barItem(@"Pin") && barItem(@"More"), @"buttons: back again");
    });
    command("both");
    step(0.2, ^{});
    command("other");

    slide(@"toggle_detail closes", "toggle", NO, -1.0);
    command("other");
    step(0.3, ^{ check(shownNow() == 0.0, @"toggle_detail: another update leaves it closed"); });
    slide(@"toggle_detail opens", "toggle", YES, -1.0);
    slide(@"turned round while it closes", "toggle", NO, 150.0);
    step(0.0, ^{ check(tabs().alphaValue == 1.0 && tabs().selectedSegment == 1, @"turned round: the tabs are whole, on the same tab"); });
    slide(@"closes again", "toggle", NO, -1.0);
    slide(@"turned round while it opens", "toggle", YES, 150.0);
    command("show");
    step(0.8, ^{ check(shownNow() > 289.0 && barItem(@"Info") != nil, [NSString stringWithFormat:@"show_detail opens it with its tabs (%.0f pt, %@)", shownNow(), mainWindow().title]); });

    // Nothing at rest: no frame, and nothing that asks for one. The last two count also behind a locked screen, where macOS
    // refreshes no window. The system may flush once by itself.
    uint64_t busy = atomic_load(&g_wakes), steps = atomic_load(&g_steps);
    check(busy > 0u && steps > 20u, [NSString stringWithFormat:@"the slides asked for frames %llu times and moved the toolbar in %llu steps", busy, steps]);
    uint64_t stray = 1;
    for (int attempt = 0; attempt < 2 && stray; attempt++) {
        uint64_t before = all();
        for (int i = 0, still = 0; i < 100 && still < 10; i++) {
            step(0.1, ^{});
            still = all() == before ? still + 1 : 0;
            before = all();
        }
        step(3.0, ^{});
        stray = all() - before;
    }
    check(stray == 0u, [NSString stringWithFormat:@"at rest: %llu frames, wakes and steps in 3 s (%llu frames before)", stray, atomic_load(&g_frames)]);
}

static void testBare(void) {
    NSTextView *note = area(@"Note"), *usual = area(@"Usual");
    step(0.0, ^{
        check(!note.drawsBackground && !note.enclosingScrollView.drawsBackground && !note.usesFindBar, @"bare: no background and no find bar");
        check(note.continuousSpellCheckingEnabled && note.automaticSpellingCorrectionEnabled && note.automaticQuoteSubstitutionEnabled, @"bare: spell check, autocorrect and smart quotes stay");
        check(usual.drawsBackground && usual.usesFindBar, @"a usual area keeps its background and find bar");
    });
}

static NSString *copied(NSTextView *tv) {
    NSPasteboard *pb = [NSPasteboard pasteboardWithUniqueName];
    [tv selectAll:nil];
    NSArray *types = tv.writablePasteboardTypes.count ? tv.writablePasteboardTypes : @[NSPasteboardTypeString];
    BOOL ok = [tv writeSelectionToPasteboard:pb types:types];
    NSString *s = ok ? [pb stringForType:NSPasteboardTypeString] : nil;
    [pb releaseGlobally];
    return s;
}
/// The glyph for a character, and whether it is the one of a bullet.
static BOOL dot(NSTextView *tv, NSUInteger i) {
    UniChar c = 0x2022;
    CGGlyph g = 0;
    CTFontGetGlyphsForCharacters((__bridge CTFontRef)tv.font, &c, &g, 1);
    [tv.layoutManager ensureLayoutForTextContainer:tv.textContainer];
    return [tv.layoutManager CGGlyphAtIndex:[tv.layoutManager glyphIndexForCharacterAtIndex:i]] == g;
}
static void testSecret(void) {
    NSTextView *tv = area(@"Key"), *note = area(@"Note");
    NSScrollView *sv = tv.enclosingScrollView;
    step(0.0, ^{
        check([NSStringFromClass(tv.class) isEqualToString:@"BKMacSecretTextView"] && tv.allowsUndo, @"secret: its own text view");
        BOOL all = YES;
        for (NSUInteger i = 0; i < tv.string.length; i++) if ([tv.string characterAtIndex:i] != '\n') all = all && dot(tv, i);
        check(all && [tv.string containsString:@"\n"], @"secret: dots on both lines");
        check(!tv.inlinePredictionType || tv.inlinePredictionType == NSTextInputTraitTypeNo, @"secret: no predictions, so its initializer ran");
        check(![tv.accessibilityValue containsString:@"first"] && [tv.accessibilityValue containsString:@"•"], @"secret: VoiceOver gets dots");
        check([copied(note) isEqualToString:note.string], [@"a usual area's text can be copied: " stringByAppendingString:copied(note) ?: @"nothing"]);
        check(copied(tv) == nil, @"secret: nothing to copy, cut or drag");
        NSMenuItem *copy = [[NSMenuItem alloc] initWithTitle:@"" action:@selector(copy:) keyEquivalent:@""];
        check(![tv validateUserInterfaceItem:copy], @"secret: Copy is off in the menu");
        check(!tv.usesFindBar && !tv.continuousSpellCheckingEnabled, @"secret: no find bar and no spell check");
    });
    check(g_secureOn == 0, @"secret: no secure input without the keyboard");
    step(0.0, ^{ g_active = YES; });
    focus(tv);
    check(g_secure == 1, @"secret: secure input while it has the keyboard");
    step(0.0, ^{ tv.selectedRange = NSMakeRange(tv.string.length, 0); });
    key(@"z", 6, 0);
    step(0.0, ^{ check(!dot(tv, tv.string.length - 1u) && dot(tv, tv.string.length - 2u), @"secret: the typed character shows, the one before it doesn't"); });
    step(1.2, ^{ check(dot(tv, tv.string.length - 1u), @"secret: and is a dot a second later"); });
    NSButton *eye = (NSButton *)find(sv, ^BOOL(NSView *x) { return [x isKindOfClass:NSButton.class]; });
    step(0.0, ^{
        check(eye && !eye.hidden && [eye.accessibilityLabel isEqualToString:@"Show"], @"secret: an eye button that says Show");
        [eye performClick:nil];
        check(!dot(tv, 0) && [eye.accessibilityLabel isEqualToString:@"Hide"] && tv.font.isFixedPitch, @"secret: the eye shows the text in a monospaced font");
        check([copied(tv) hasPrefix:@"first line"], @"secret: what it shows can be copied");
    });
    step(0.1, ^{});
    check(g_secure == 0, @"secret: no secure input while it is shown");
    command("other");
    step(0.0, ^{ check(!dot(tv, 0), @"secret: the eye's word counts until the app says otherwise"); [eye performClick:nil]; });
    step(0.1, ^{});
    check(g_secure == 1, @"secret: hidden again, secure input again");
    command("reveal");
    step(0.2, ^{ check(!dot(tv, 0), @"secret: with_revealed(true) shows it"); });
    command("reveal");
    step(0.2, ^{ check(dot(tv, 0), @"secret: with_revealed(false) hides it"); });
    step(0.0, ^{ g_active = NO; [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidResignActiveNotification object:NSApp]; });
    check(g_secure == 0, @"secret: secure input ends when the app goes to the background");
    focus(area(@"Note"));
    check(g_secure == 0 && g_secureOn >= 2, @"secret: every start of secure input had its end");
    check(![title() containsString:@"first"], @"secret: not in the title");
}

static void testEscapes(void) {
    NSTextView *note = area(@"Note");
    focus(note);
    int n = count();
    key(@"\e", 53, 0);
    check(says(@"last=closed") && count() == n + 1, @"Escape in an area with `escapes` runs the page's command once");
    command("other");
    __block NSView *find_;
    step(0.0, ^{ find_ = find(mainWindow().contentView, ^BOOL(NSView *x) { return [x isKindOfClass:NSTextField.class] && ((NSTextField *)x).isEditable && [x.accessibilityLabel isEqualToString:@"Find"]; }); });
    focus(find_);
    key(@"\e", 53, 0);
    check(find_ && says(@"last=closed"), @"Escape in a field with `text_field_escapes` too");
    command("other");
    focus(area(@"Usual"));
    key(@"\e", 53, 0);
    step(0.2, ^{});
    check([title() containsString:@"last=other"], @"and from no other field");
}

static void testLists(void) {
    NSTextView *note = area(@"Note");
    focus(note);
    step(0.0, ^{ note.selectedRange = NSMakeRange(note.string.length, 0); });
    key(@"!", 18, 0);
    check(says(@"last=typed caret=18") && says(@"@anna!]"), [@"on_typed: the caret after a key: " stringByAppendingString:title()]);
    step(0.0, ^{ note.selectedRange = NSMakeRange(3, 0); });
    key(@"é", 14, 0);
    check(says(@"caret=5 "), [@"on_typed: in bytes, in the middle of the text: " stringByAppendingString:title()]);
    key(@"\x7f", 51, 0);
    check(says(@"caret=3 "), @"on_typed: and after a deletion");
    step(0.0, ^{ note.selectedRange = NSMakeRange(note.string.length, 0); });
    key(@"\x7f", 51, 0);

    command("lists");
    NSString *before = title();
    NSArray *keys = @[@[UP, @126, @"up"], @[DOWN, @125, @"down"], @[@"\r", @36, @"return"], @[@"\t", @48, @"tab"], @[@"\e", @53, @"escape"]];
    for (NSArray *k in keys) {
        key(k[0], [k[1] unsignedShortValue], 0);
        check(says([NSString stringWithFormat:@"last=key:%@ ", k[2]]), [NSString stringWithFormat:@"with_lists: %@ goes to the page", k[2]]);
    }
    check([[title() componentsSeparatedByString:@"note="].lastObject isEqualToString:[before componentsSeparatedByString:@"note="].lastObject], @"with_lists: the text is as it was");
    key(@"\r", 36, NSEventModifierFlagShift);
    check(says(@"@anna|]"), [@"with_lists: Shift+Return breaks the line: " stringByAppendingString:title()]);
    key(@"\r", 36, NSEventModifierFlagOption);
    check(says(@"@anna||]"), @"with_lists: Option+Return too");
    key(@"\x7f", 51, 0);
    key(@"\x7f", 51, 0);
    command("lists");
    key(@"\r", 36, 0);
    check(says(@"@anna|]"), @"without a list Return breaks the line");
    key(@"\x7f", 51, 0);
}

static void testReplace(void) {
    NSTextView *note = area(@"Note");
    focus(note);
    check(says(@"note=[Hi @ann and @anna]"), title());
    command("take");
    check(says(@"note=[Hi @béa  and @anna] ") || says(@"note=[Hi @béa  and @anna]"), [@"text_replace: " stringByAppendingString:title()]);
    check(says(@"last=typed caret=9 "), @"text_replace: the app hears of it as of any edit, with the caret after the text");
    step(0.0, ^{ check(note.selectedRange.location == 8u && note.selectedRange.length == 0u, @"text_replace: the caret stands after it"); });
    command("far");
    check([title() containsString:@"last=far"] && [title() containsString:@"@béa  and"], @"text_replace: nothing past the end");
    command("split");
    check([title() containsString:@"last=split"] && [title() containsString:@"@béa  and"], [@"text_replace: nothing inside a character: " stringByAppendingString:title()]);
    step(0.0, ^{ [note.undoManager undo]; });
    step(0.0, ^{ [note didChangeText]; });
    check(says(@"note=[Hi @ann and @anna]"), [@"text_replace: one Undo takes it back: " stringByAppendingString:title()]);
    step(0.0, ^{ [note.undoManager redo]; [note didChangeText]; });
    check(says(@"note=[Hi @béa  and @anna]"), @"text_replace: and Redo brings it again");
    step(0.0, ^{ [note.undoManager undo]; [note didChangeText]; });
    command("find");
    check(says(@"find=abc "), [@"text_replace: in a one-line field: " stringByAppendingString:title()]);
}

static void testMarks(void) {
    NSTextView *note = area(@"Note");
    check(says(@"note=[Hi @ann and @anna]"), title());
    focus(area(@"Usual"));
    int before = accentPixels(note);
    command("marks");
    int with = accentPixels(note);
    check(before == 0 && with > 20, [NSString stringWithFormat:@"with_marks: coloured pixels %d, then %d", before, with]);
    step(0.0, ^{
        NSTextLayoutManager *lm = note.textLayoutManager;
        __block int runs = 0, at = -1, length = 0;
        [lm enumerateRenderingAttributesFromLocation:lm.documentRange.location reverse:NO usingBlock:^BOOL(NSTextLayoutManager *m, NSDictionary *a, NSTextRange *r) {
            if (a[NSForegroundColorAttributeName]) {
                runs++;
                at = (int)[m offsetFromLocation:m.documentRange.location toLocation:r.location];
                length = (int)[m offsetFromLocation:r.location toLocation:r.endLocation];
            }
            return YES;
        }];
        check(runs == 1 && at == 3 && length == 4, [NSString stringWithFormat:@"with_marks: @ann and not @anna (%d at %d, %d long)", runs, at, length]);
        __block BOOL plain = YES;
        NSColor *first = [note.textStorage attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL];
        [note.textStorage enumerateAttribute:NSForegroundColorAttributeName inRange:NSMakeRange(0, note.string.length) options:0
                                  usingBlock:^(NSColor *c, NSRange r, BOOL *stop) { (void)r; (void)stop; plain = plain && [c isEqual:first]; }];
        check(plain, @"with_marks: the text itself has no colour");
    });
    focus(note);
    step(0.0, ^{ note.selectedRange = NSMakeRange(0, 0); });
    key(@"\r", 36, 0);
    focus(area(@"Usual"));
    int moved = accentPixels(note);
    check(says(@"note=[|Hi") && abs(moved - with) < with / 4 + 8, [NSString stringWithFormat:@"with_marks: still there after an edit and a new layout (%d)", moved]);
    command("marks");
    check(accentPixels(note) == 0, @"with_marks: gone with the words");
}

static void testEffects(void) {
    command("settings");
    check(waits(^{ return (BOOL)(g_opened.count == 1u); }) && [g_opened[0].absoluteString isEqualToString:
        @"x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=dev.bloodkit.test.smalls.mac"], [@"open_notification_settings: " stringByAppendingString:g_opened.firstObject.absoluteString ?: @"nothing"]);
    command("notify");
    check(waits(^{ return (BOOL)(g_asked.count == 1u); }), @"notify_with_actions: a request");
    UNNotificationRequest *r = g_asked.firstObject;
    check([r.identifier containsString:@"smalls://run/7"] && [r.content.title isEqualToString:@"Run"] && r.content.categoryIdentifier.length > 0u, [@"notify_with_actions: its URL is its id: " stringByAppendingString:r.identifier ?: @""]);
    UNNotificationCategory *c = g_categories.anyObject;
    check(c.actions.count == 1u && [c.actions[0] isKindOfClass:UNTextInputNotificationAction.class], @"notify_with_actions: a button that asks for text");

    command("pictures");
    __block NSString *said = nil;
    check(waits(^BOOL {
        for (NSWindow *w in NSApp.windows) {
            NSView *v = w.contentView ? find(w.contentView.superview ?: w.contentView, ^BOOL(NSView *x) { return [x.accessibilityLabel containsString:@"2 of 2"] || ([x isKindOfClass:NSTextField.class] && [((NSTextField *)x).stringValue containsString:@"2 of 2"]); }) : nil;
            if (v) { said = NSStringFromClass(w.class); return YES; }
        }
        return NO;
    }), [NSString stringWithFormat:@"show_pictures: the viewer opens at the second of two (%@)", said]);
}

static void run(void) {
    __block BOOL up = NO;
    for (int i = 0; i < 300 && !up; i++) step(0.05, ^{ up = mainWindow() != nil; });
    if (!up) { check(NO, @"no window"); goto done; }
    step(0.0, ^{
        takeOver();
        swap(object_getClass(mainWindow()), @selector(isKeyWindow), ^BOOL(id me) { return g_active && me == mainWindow(); });
    });
    step(0.5, ^{});
    testDetail();
    testTabs();
    testBare();
    testEscapes();
    testLists();
    testReplace();
    testMarks();
    testSecret();
    testEffects();
done:
    printf("%s\n", g_bad == 0 ? "SMALLS_PASS" : "SMALLS_FAIL");
    fflush(stdout);
    _exit(g_bad ? 1 : 0);
}

__attribute__((constructor)) static void start(void) {
    post = dlsym(RTLD_MAIN_ONLY, "bk_post_user_message");
    if (!post) { printf("BAD  bk_post_user_message is not there\nSMALLS_FAIL\n"); fflush(stdout); _exit(1); }
    // Whatever lies over the window: AppKit's idea of a window nobody sees would make "no frame at rest" easy
    swap(NSWindow.class, @selector(occlusionState), ^NSWindowOcclusionState(id me) { (void)me; return NSWindowOcclusionStateVisible; });
    Method m = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
    id (*was)(id, SEL) = (void *)method_getImplementation(m);
    swap(CAMetalLayer.class, @selector(nextDrawable), ^id(id me) { atomic_fetch_add(&g_frames, 1u); return was(me, @selector(nextDrawable)); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120ll * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        printf("BAD  stuck for two minutes\nSMALLS_FAIL\n");
        fflush(stdout);
        _exit(1);
    });
    Class canvas = NSClassFromString(@"BKCanvasView");
    SEL wake = NSSelectorFromString(@"requestDisplayLinkWake:"), follow = NSSelectorFromString(@"toolbarFollowsInspector");
    void (*wakes)(id, SEL, BOOL) = (void *)method_getImplementation(class_getInstanceMethod(canvas, wake));
    void (*follows)(id, SEL) = (void *)method_getImplementation(class_getInstanceMethod(canvas, follow));
    swap(canvas, wake, ^(id me, BOOL app) { atomic_fetch_add(&g_wakes, 1u); wakes(me, wake, app); });
    swap(canvas, follow, ^(id me) { atomic_fetch_add(&g_steps, 1u); follows(me, follow); });
    [NSThread detachNewThreadWithBlock:^{ usleep(500000); run(); }];
}
