// Loaded into the app of scripts/test-pidesk-s2.sh on the Mac. Presses keys, clicks and sends commands, and looks at the real
// AppKit views. The app stays in the background: `active` below only pretends, and secure input is counted, never switched on.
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
    [NSThread detachNewThreadWithBlock:^{ usleep(500000); run(); }];
}
