// Loaded into the app of scripts/test-together.sh on the Mac, which has everything a page can have at once while its worker
// never stops sending. Works the window as a person does: the arrow keys and typing in two lists between forms, dragging
// what they selected, Undo of typing and then of the move, a sheet over the player bar, a cover with a sheet on it,
// Settings with the same ids, and windows that open and close. Never comes to the front and never touches the clipboard.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <objc/runtime.h>

@interface NSView (BKCanvasView)
- (BOOL)isDisplayLinkPaused;
@end

static int g_bad;
static void (*post)(uint64_t, uint32_t, uint32_t, const uint8_t *, size_t);
static __weak NSWindow *g_win; // the window being worked
static __weak NSWindow *g_key; // what AppKit says is the key window, which a test in the background never has
static int g_active;

static void rest(double s) { usleep((useconds_t)(s * 1e6)); }
static void check(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    printf("%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(stdout);
}
/// From the run loop itself, as a click comes: a block of the main queue would keep all others waiting.
static void on(dispatch_block_t b) {
    if (NSThread.isMainThread) { b(); return; }
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{ b(); dispatch_semaphore_signal(done); });
    CFRunLoopWakeUp(CFRunLoopGetMain());
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}

// ---------------------------------------------------------------------------- What the window says

static NSArray<NSWindow *> *windows(void) {
    NSMutableArray *a = [NSMutableArray array];
    for (NSWindow *w in NSApp.windows) if ([w.title hasPrefix:@"got="] && w.visible && !w.isSheet) [a addObject:w];
    [a sortUsingComparator:^(NSWindow *x, NSWindow *y) { return [@(x.windowNumber) compare:@(y.windowNumber)]; }];
    return a;
}
static NSView *find(NSView *v, NSString *cls) {
    if (v.hidden) return nil;
    if ([v isKindOfClass:NSClassFromString(cls)]) return v;
    for (NSView *k in v.subviews) { NSView *f = find(k, cls); if (f) return f; }
    return nil;
}
static NSString *is(NSString *key) {
    __block NSString *t = nil;
    on(^{
        t = g_win.title;
        // Under a cover the window keeps its title, and the cover shows its own
        for (NSView *v in find(g_win.contentView, @"BKMacCoverHeaderView").subviews) if ([v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue hasPrefix:@"got="]) t = ((NSTextField *)v).stringValue;
    });
    for (NSString *part in [t componentsSeparatedByString:@"|"]) if ([part hasPrefix:[key stringByAppendingString:@"="]]) return [part substringFromIndex:key.length + 1u];
    return @"?";
}
/// Waits until the window says so.
static BOOL says(NSString *key, NSString *want) {
    for (int i = 0; i < 100; i++) { if ([is(key) isEqualToString:want]) return YES; rest(0.03); }
    return NO;
}
static void expect(NSString *what, NSString *key, NSString *want) {
    BOOL ok = says(key, want);
    check(ok, ok ? [NSString stringWithFormat:@"%@: %@ %@", what, key, want] : [NSString stringWithFormat:@"%@: %@ is \"%@\", not \"%@\"", what, key, is(key), want]);
}
static void command(const char *c) { post(0, 900u, 0u, (const uint8_t *)c, strlen(c)); rest(0.35); }

static NSView *canvas(void) { return find(g_win.contentView, @"BKCanvasView"); }
static NSScrollView *findPage(NSView *v) {
    if (v.hidden) return nil;
    if ([v isKindOfClass:NSScrollView.class] && ((NSScrollView *)v).documentView.frame.size.height > 1500.0 && v.frame.size.width > 300.0) return (NSScrollView *)v;
    for (NSView *k in v.subviews) { NSScrollView *f = findPage(k); if (f) return f; }
    return nil;
}
static NSScrollView *page(void) { return findPage(g_win.contentView.superview); }

static void untilStill(void) {
    double last = NAN;
    for (int i = 0, same = 0; i < 80 && same < 4; i++) {
        __block double now = 0.0;
        on(^{ now = page().contentView.bounds.origin.y; });
        same = now == last ? same + 1 : 0;
        last = now;
        rest(0.05);
    }
}

typedef struct { long n; double y, h; } Row; // y from the top of the page's visible part
static NSArray<NSValue *> *rows(void) {
    NSScrollView *sv = page();
    double top = NSMaxY([sv convertRect:sv.bounds toView:nil]) - sv.contentInsets.top;
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (id e in canvas().accessibilityChildren) {
        if (![e respondsToSelector:NSSelectorFromString(@"bkLabel")]) continue;
        NSString *l = [e valueForKey:@"bkLabel"];
        if (![l hasPrefix:@"Line "]) continue;
        NSRect f = [g_win convertRectFromScreen:[e accessibilityFrame]];
        Row r = {[l substringFromIndex:5].integerValue, top - NSMaxY(f) - 1.0, f.size.height + 2.0};
        out[@(r.n)] = [NSValue valueWithBytes:&r objCType:@encode(Row)];
    }
    return [out.allValues sortedArrayUsingComparator:^(NSValue *a, NSValue *b) { Row x, y; [a getValue:&x size:sizeof x]; [b getValue:&y size:sizeof y]; return x.y < y.y ? NSOrderedAscending : NSOrderedDescending; }];
}
static Row row(long n) {
    __block Row r = {-1, 0, 0};
    on(^{ for (NSValue *v in rows()) { Row x; [v getValue:&x size:sizeof x]; if (x.n == n) r = x; } });
    return r;
}
static double viewH(void) { __block double h = 0; on(^{ h = page().contentView.bounds.size.height - page().contentInsets.top; }); return h; }
static void inSight(NSString *what, long n) {
    untilStill();
    Row r = row(n);
    double h = viewH();
    check(r.n == n && r.y > -0.7 && r.y + r.h < h + 0.7, [NSString stringWithFormat:@"%@: line %ld at %.1f to %.1f of %.1f", what, n, r.y, r.y + r.h, h]);
}
/// Rows on screen follow each other without a gap, one list and then the other.
static void noGaps(NSString *what) {
    untilStill();
    __block int gaps = 0, n = 0;
    on(^{
        Row last = {-1, 0, 0};
        for (NSValue *v in rows()) {
            Row r; [v getValue:&r size:sizeof r];
            if (last.n >= 0 && (last.n < 1000) == (r.n < 1000) && fabs(r.y - last.y - last.h) > 0.7) gaps++;
            last = r; n++;
        }
    });
    check(n > 2 && gaps == 0, [NSString stringWithFormat:@"%@: %d rows, %d gaps", what, n, gaps]);
}

// ---------------------------------------------------------------------------- The mouse and the keys

static NSPoint at(double y) {
    NSRect vis = [page() convertRect:page().bounds toView:nil];
    return NSMakePoint(NSMidX(vis), NSMaxY(vis) - page().contentInsets.top - y);
}
static void mouse(NSEventType type, double y, NSEventModifierFlags mods) {
    on(^{
        NSEvent *e = [NSEvent mouseEventWithType:type location:at(y) modifierFlags:mods timestamp:NSProcessInfo.processInfo.systemUptime
                                    windowNumber:g_win.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1.0f];
        NSView *c = canvas();
        if (type == NSEventTypeLeftMouseDown) [c mouseDown:e]; else if (type == NSEventTypeLeftMouseUp) [c mouseUp:e]; else [c mouseDragged:e];
    });
    rest(0.04);
}
static void click(long n, NSEventModifierFlags mods) {
    Row r = row(n);
    if (r.n != n) { check(NO, [NSString stringWithFormat:@"line %ld is not there to be clicked", n]); return; }
    mouse(NSEventTypeLeftMouseDown, r.y + r.h / 2.0, mods);
    mouse(NSEventTypeLeftMouseUp, r.y + r.h / 2.0, mods);
    rest(0.2);
}
/// To the window that has the keyboard: the sheet, if one is open.
static NSWindow *keysTo(void) { return g_key.attachedSheet ?: g_key; }
static void press(NSString *s, unsigned short code, NSEventModifierFlags mods) {
    on(^{
        for (int up = 0; up < 2; up++)
            [keysTo() sendEvent:[NSEvent keyEventWithType:up ? NSEventTypeKeyUp : NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods timestamp:NSProcessInfo.processInfo.systemUptime
                                             windowNumber:keysTo().windowNumber context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:code]];
    });
    rest(0.06);
}
/// Escape in a cover comes through the queue, where the cover waits for it.
static void escape(void) {
    if (keysTo().isSheet) { press(@"\x1b", 53, 0); return; }
    on(^{
        [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:keysTo().windowNumber
                                           context:nil characters:@"\x1b" charactersIgnoringModifiers:@"\x1b" isARepeat:NO keyCode:53] atStart:NO];
    });
    rest(0.1);
}
static void fn(unichar c, unsigned short code, NSEventModifierFlags mods) { press([NSString stringWithCharacters:&c length:1], code, NSEventModifierFlagFunction | mods); }
static void down(int n, NSEventModifierFlags mods) { for (int i = 0; i < n; i++) fn(NSDownArrowFunctionKey, 125, mods); }
static void up(int n, NSEventModifierFlags mods) { for (int i = 0; i < n; i++) fn(NSUpArrowFunctionKey, 126, mods); }
static void letters(NSString *s) { for (NSUInteger i = 0; i < s.length; i++) press([s substringWithRange:NSMakeRange(i, 1)], 0, 0); }

/// Who has the keyboard: the text of the field, or a class.
static NSString *who(void) {
    __block NSString *s = nil;
    on(^{
        NSResponder *r = keysTo().firstResponder;
        if ([r isKindOfClass:NSTextView.class]) { NSTextView *t = (NSTextView *)r; s = t.isFieldEditor ? [@"field " stringByAppendingString:((NSTextField *)t.delegate).stringValue] : [@"area " stringByAppendingString:t.string]; }
        else s = r.className;
    });
    return s;
}
static void whoIs(NSString *what, NSString *want) {
    NSString *w = nil;
    for (int i = 0; i < 60; i++) { w = who(); if ([w isEqualToString:want]) break; rest(0.03); }
    check([w isEqualToString:want], [NSString stringWithFormat:@"%@: the keyboard is with %@%@", what, w, [w isEqualToString:want] ? @"" : [@", not " stringByAppendingString:want]]);
}
/// Typed letter by letter, as the frames of the worker come in between.
static void type(NSString *s) {
    for (NSUInteger i = 0; i < s.length; i++) {
        on(^{ NSTextView *t = (NSTextView *)keysTo().firstResponder; if ([t isKindOfClass:NSTextView.class]) [t insertText:[s substringWithRange:NSMakeRange(i, 1)] replacementRange:t.selectedRange]; });
        rest(0.02);
    }
}
static NSString *undoTitle(SEL a) {
    __block NSString *t = nil;
    on(^{
        NSMenuItem *m = [[NSMenuItem alloc] initWithTitle:a == @selector(undo:) ? @"Undo" : @"Redo" action:a keyEquivalent:@""];
        id target = [NSApp targetForAction:a to:nil from:m] ?: canvas();
        t = [target validateUserInterfaceItem:m] ? m.title : [m.title stringByAppendingString:@" (off)"];
    });
    return t;
}
static void doUndo(SEL a) { on(^{ [keysTo().firstResponder tryToPerform:a with:nil]; }); rest(0.3); }

static void findButtons(NSView *v, NSString *name, NSMutableArray<NSButton *> *into) {
    if (v.hidden) return;
    if ([v isKindOfClass:NSButton.class] && ([v.accessibilityLabel isEqualToString:name] || [((NSButton *)v).title isEqualToString:name])) [into addObject:(NSButton *)v];
    for (NSView *k in v.subviews) findButtons(k, name, into);
}
static NSArray<NSButton *> *buttons(NSWindow *w, NSString *name) {
    NSMutableArray *a = [NSMutableArray array];
    findButtons(w.contentView.superview, name, a);
    return a;
}

/// Stands in for AppKit's drag, which would follow the real pointer.
@interface TogetherDrag : NSObject
@property (nonatomic, strong) NSPasteboard *draggingPasteboard;
@property (nonatomic, weak) NSWindow *draggingDestinationWindow;
@property (nonatomic) NSPoint draggingLocation;
@property (nonatomic) NSInteger numberOfValidItemsForDrop;
@end
@implementation TogetherDrag
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationMove; }
- (id)draggingSource { return nil; }
- (NSInteger)draggingSequenceNumber { return 1; }
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)o forView:(NSView *)v classes:(NSArray<Class> *)c searchOptions:(NSDictionary *)s usingBlock:(id)b { (void)o; (void)v; (void)c; (void)s; (void)b; }
@end
@interface TogetherSession : NSObject
@property NSInteger draggingLeaderIndex;
@property NSDraggingFormation draggingFormation;
@property BOOL animatesToStartingPositionsOnCancelOrFail;
@end
@implementation TogetherSession
@end
static NSArray<NSDraggingItem *> *g_items;
static id g_source;
static id beginDrag(id self, SEL _cmd, NSArray<NSDraggingItem *> *items, NSEvent *e, id source) { (void)self; (void)_cmd; (void)e; g_items = items; g_source = source; return [TogetherSession new]; }

/// Drags line `n`, and what is selected with it, to the upper edge of line `to`.
static void drag(long n, long to, NSUInteger lifted) {
    Row r = row(n), t = row(to);
    on(^{ g_items = nil; class_replaceMethod(canvas().class, @selector(beginDraggingSessionWithItems:event:source:), (IMP)beginDrag, "@@:@@@"); });
    mouse(NSEventTypeLeftMouseDown, r.y + r.h / 2.0, 0);
    for (int i = 1; i <= 6; i++) mouse(NSEventTypeLeftMouseDragged, r.y + r.h / 2.0 + i * 3.0, 0);
    rest(0.2);
    on(^{
        check(g_items.count == lifted && r.n == n && t.n == to, [NSString stringWithFormat:@"%lu rows lifted from line %ld to line %ld", (unsigned long)g_items.count, n, to]);
        if (g_items.count == 0) return;
        TogetherDrag *d = [TogetherDrag new];
        d.draggingPasteboard = [NSPasteboard pasteboardWithUniqueName];
        NSMutableArray *w = [NSMutableArray array];
        for (NSDraggingItem *i in g_items) [w addObject:i.item];
        [d.draggingPasteboard writeObjects:w];
        d.draggingDestinationWindow = g_win;
        d.draggingLocation = at(t.y + 3.0);
        NSDragOperation op = [(id<NSDraggingDestination>)canvas() draggingUpdated:(id<NSDraggingInfo>)d];
        BOOL ok = [(id<NSDraggingDestination>)canvas() performDragOperation:(id<NSDraggingInfo>)d];
        check(op == NSDragOperationMove && ok, @"and dropped there");
        if ([g_source respondsToSelector:@selector(draggingSession:endedAtPoint:operation:)]) {
            NSDraggingSession *none = nil; // ours has none
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnonnull"
            [g_source draggingSession:none endedAtPoint:NSZeroPoint operation:NSDragOperationMove];
#pragma clang diagnostic pop
        }
        [d.draggingPasteboard releaseGlobally];
    });
    mouse(NSEventTypeLeftMouseUp, t.y + 3.0, 0);
    rest(0.4);
}

static void shot(NSString *name) {
    const char *dir = getenv("BK_TOGETHER_SHOTS");
    if (!dir) return;
    CGImageRef (*picture)(CGRect, uint32_t, uint32_t, uint32_t) = (CGImageRef (*)(CGRect, uint32_t, uint32_t, uint32_t))dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    on(^{
        CGImageRef img = picture ? picture(CGRectNull, 1u << 3, (uint32_t)g_win.windowNumber, 1u) : NULL;
        if (!img) return;
        NSString *path = [NSString stringWithFormat:@"%s/%s-%@.png", dir, atoi(getenv("BK_TILED_SCROLL") ?: "0") ? "tiles" : "plain", name];
        [[[[NSBitmapImageRep alloc] initWithCGImage:img] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
        CGImageRelease(img);
    });
}

// ---------------------------------------------------------------------------- The steps

static NSString *const kCanvas = @"BKCanvasView";

static void lists(void) {
    click(1, 0);
    expect(@"a click", @"notes", @"line1");
    whoIs(@"a click", kCanvas);
    down(12, 0);
    expect(@"twelve times Down", @"notes", @"line13");
    inSight(@"twelve times Down", 13);
    up(3, 0);
    expect(@"three times Up", @"notes", @"line10");
    letters(@"line 250");
    expect(@"typing a row's name", @"notes", @"line250");
    inSight(@"typing a row's name", 250);
    rest(1.2);
    fn(NSDownArrowFunctionKey, 125, NSEventModifierFlagOption);
    expect(@"Option+Down", @"notes", @"line399");
    inSight(@"Option+Down", 399);
    noGaps(@"at the end of the first list");
    shot(@"end-of-first");

    // The second list, further down the same page
    command("more");
    inSight(@"scrolled to a row of the second list", 1150);
    click(1151, 0);
    expect(@"a click in the second list", @"more", @"line1151");
    expect(@"which leaves the first alone", @"notes", @"line399");
    down(9, 0);
    expect(@"nine times Down there", @"more", @"line1160");
    inSight(@"nine times Down there", 1160);
    down(2, NSEventModifierFlagShift);
    expect(@"with Shift", @"more", @"line1160 line1161 line1162");
    letters(@"line 1003");
    expect(@"typing there", @"more", @"line1003");
    inSight(@"typing there", 1003);
    expect(@"typing there", @"notes", @"line399");
    fn(NSUpArrowFunctionKey, 126, NSEventModifierFlagOption);
    expect(@"Option+Up", @"more", @"line1000");
    inSight(@"Option+Up", 1000);
    on(^{ [keysTo().firstResponder tryToPerform:@selector(selectAll:) with:nil]; });
    expect(@"Select All is for the list used last", @"more", @"300 rows");
    expect(@"and leaves the first", @"notes", @"line399");
    shot(@"second-list");
}

static void dragAndUndo(void) {
    command("top");
    untilStill();
    click(2, 0);
    down(1, 0);
    down(2, NSEventModifierFlagShift);
    expect(@"Down, then Shift+Down twice", @"notes", @"line3 line4 line5");
    drag(4, 1, 3);
    expect(@"the three selected rows moved", @"order", @" 0 3 4 5 1 2 6 7 8 9 10 11");
    expect(@"and are still selected", @"notes", @"line3 line4 line5");
    noGaps(@"after the drop");
    down(1, 0);
    expect(@"Down goes on from where they are now", @"notes", @"line1");
    down(1, 0);
    expect(@"and on", @"notes", @"line2");
    check([undoTitle(@selector(undo:)) isEqualToString:@"Undo Move"], [@"the menu says " stringByAppendingString:undoTitle(@selector(undo:))]);

    // Typing in a field comes back first, and the move after it
    command("focus");
    whoIs(@"focus_field", @"field P");
    type(@"abc");
    expect(@"typed while the worker sends", @"name", @"abc");
    shot(@"typed");
    check([undoTitle(@selector(undo:)) isEqualToString:@"Undo Typing"], [@"the menu says " stringByAppendingString:undoTitle(@selector(undo:))]);
    doUndo(@selector(undo:));
    expect(@"Undo in the field", @"name", @"P");
    expect(@"leaves the rows", @"order", @" 0 3 4 5 1 2 6 7 8 9 10 11");
    check([undoTitle(@selector(undo:)) isEqualToString:@"Undo Move"], [@"the menu says " stringByAppendingString:undoTitle(@selector(undo:))]);
    doUndo(@selector(undo:));
    expect(@"Undo again", @"order", @" 0 1 2 3 4 5 6 7 8 9 10 11");
    check([undoTitle(@selector(redo:)) isEqualToString:@"Redo Move"], [@"the menu says " stringByAppendingString:undoTitle(@selector(redo:))]);
    command("unfocus");
    whoIs(@"unfocus", kCanvas);
    doUndo(@selector(redo:));
    expect(@"Redo from the page", @"order", @" 0 3 4 5 1 2 6 7 8 9 10 11");
    doUndo(@selector(undo:));
    expect(@"and Undo", @"order", @" 0 1 2 3 4 5 6 7 8 9 10 11");
    down(1, 0);
    expect(@"Down goes on after Undo", @"notes", @"line3");
    inSight(@"Down goes on after Undo", 3);
}

/// A page with a form, a grid and a list, while the player bar's clock runs.
static void gridAndList(void) {
    command("clock");
    command("mix");
    rest(0.5);
    whoIs(@"a tab with a grid", kCanvas);
    fn(NSRightArrowFunctionKey, 124, 0);
    fn(NSRightArrowFunctionKey, 124, 0);
    down(1, 0);
    NSString *tile = is(@"grid"); // the keys arrive one by one, late on a busy Mac
    for (int i = 0, same = 0; i < 100 && same < 10; i++) {
        rest(0.05);
        NSString *now = is(@"grid");
        same = [now isEqualToString:tile] && ![now isEqualToString:@"tile1"] ? same + 1 : 0;
        tile = now;
    }
    check([tile hasPrefix:@"tile"] && tile.integerValue == 0 && ![tile isEqualToString:@"tile1"], [@"the arrow keys go through the grid: " stringByAppendingString:tile]);
    letters(@"line 1100");
    check([is(@"more") isEqualToString:@"300 rows"] && [is(@"grid") isEqualToString:tile], @"typing does nothing in a grid");
    press(@"\t", 48, 0);
    command("more");
    untilStill();
    click(1150, 0);
    down(2, 0);
    expect(@"the list below the grid", @"more", @"line1152");
    inSight(@"the list below the grid", 1152);
    expect(@"leaves the grid", @"grid", tile);
    letters(@"line 1020");
    expect(@"typing there", @"more", @"line1020");
    inSight(@"typing there", 1020);
    on(^{ NSRect f = g_win.frame; f.size.width = 760; [g_win setFrame:f display:YES]; });
    rest(0.6);
    down(1, 0);
    expect(@"in a narrower window", @"more", @"line1021");
    inSight(@"in a narrower window", 1021);
    noGaps(@"in a narrower window");
    on(^{ NSRect f = g_win.frame; f.size.width = 1000; [g_win setFrame:f display:YES]; });
    rest(0.6);
    command("page");
    rest(0.4);
    command("stop");
}

/// Rows that go while they are selected, a jump that is still on its way, and keys with nothing to go to.
static void hurried(void) {
    command("top");
    untilStill();
    click(2, 0);
    down(1, NSEventModifierFlagShift);
    expect(@"two rows", @"notes", @"line2 line3");
    command("remove");
    expect(@"they are gone", @"order", @" 0 1 4 5 6 7 8 9 10 11 12 13");
    noGaps(@"without them");
    down(1, 0);
    expect(@"Down starts at the first row, as nothing that is there is selected", @"notes", @"line0");
    click(4, 0);
    down(2, 0);
    expect(@"the keys go on after a click", @"notes", @"line6");
    post(0, 900u, 0u, (const uint8_t *)"row", 3); // animated, and a key right after
    rest(0.12);
    down(1, 0);
    expect(@"Down during an animated scroll", @"notes", @"line7");
    inSight(@"Down during an animated scroll", 7);
    post(0, 900u, 0u, (const uint8_t *)"sheet", 5);
    rest(0.5);
    command("more"); // the page beneath a sheet can be scrolled by the app
    rest(0.8);
    inSight(@"scrolled under a sheet", 1150);
    command("cover"); // and a cover can come up under it
    rest(0.6);
    expect(@"both", @"open", @"true,true");
    __block BOOL there = NO;
    on(^{ there = g_win.attachedSheet.visible; });
    check(there, @"the sheet stays when a cover comes up beneath it");
    escape();
    rest(0.6);
    expect(@"Escape is the sheet's", @"open", @"false,true");
    command("unfocus");
    down(2, 0); up(2, 0);
    on(^{ [keysTo().firstResponder tryToPerform:@selector(selectAll:) with:nil]; });
    letters(@"line 300");
    fn(NSPageDownFunctionKey, 121, 0);
    expect(@"keys in a cover without a field do nothing beneath", @"notes", @"line7");
    // An input method's own Escape: what is composed goes, and the cover stays
    command("focus");
    on(^{ [(NSTextView *)keysTo().firstResponder setMarkedText:@"ni" selectedRange:NSMakeRange(2, 0) replacementRange:NSMakeRange(NSNotFound, 0)]; });
    __block BOOL marked = NO;
    on(^{ marked = ((NSTextView *)keysTo().firstResponder).hasMarkedText; });
    escape();
    rest(0.4);
    check(marked && [is(@"open") isEqualToString:@"false,true"], @"Escape while composing does not close the cover");
    on(^{ id r = keysTo().firstResponder; if ([r isKindOfClass:NSTextView.class]) [r unmarkText]; });
    escape();
    expect(@"and closes it afterwards", @"open", @"false,false");
    rest(0.6);
    command("unfocus");
    command("top");
    untilStill();
    down(1, 0);
    expect(@"back in the list", @"notes", @"line8");
    inSight(@"back in the list", 8);
    command("restore");
    expect(@"all lines again", @"order", @" 0 1 2 3 4 5 6 7 8 9 10 11");
}

static NSView *bar(void) { return find(g_win.contentView.superview, @"BKMacBarProgressView"); }

static void controls(void) {
    command("controls");
    rest(0.6);
    __block NSSwitch *mark;
    __block NSButton *save;
    on(^{
        mark = (NSSwitch *)find(g_win.attachedSheet.contentView, @"NSSwitch");
        save = buttons(g_win.attachedSheet, @"Save").firstObject;
    });
    check(mark && save.enabled, @"the sheet has a switch and a Save button");
    if (mark && save) {
        void (^set)(BOOL) = ^(BOOL value) {
            mark.state = value ? NSControlStateValueOn : NSControlStateValueOff;
            [mark sendAction:mark.action to:mark.target];
        };
        dispatch_block_t pressSave = ^{ [save sendAction:save.action to:save.target]; };
        on(^{ set(YES); pressSave(); });
        expect(@"Save captures the new value", @"said", @"On");
        rest(0.2);
        on(^{ check(mark.state == NSControlStateValueOff, @"Save reset the AppKit switch"); });
        on(^{ pressSave(); set(YES); pressSave(); set(NO); set(YES); });
        expect(@"two saves see their own values", @"said", @"OnOffOn");
        expect(@"the last edit survives the reset", @"loud", @"true,false");
        on(^{ pressSave(); });
        expect(@"save that edit once", @"said", @"OnOffOnOn");
        expect(@"the draft stays reset", @"loud", @"false,false");
    }
    command("neither");
    rest(0.6);
}

static void sheet(void) {
    expect(@"before the sheet", @"open", @"false,false");
    command("sheet");
    expect(@"the sheet", @"open", @"true,false");
    rest(0.6);
    whoIs(@"focus_field with the sheet it opens", @"field H");
    __block BOOL real = NO, barThere = NO;
    __block NSUInteger go = 0;
    on(^{ real = g_win.attachedSheet.visible && g_win.attachedSheet.isSheet; barThere = bar() != nil; go = buttons(g_win.attachedSheet, @"Go").count; });
    check(real && barThere && go == 1, @"it is a real sheet, and the player bar stays in sight");
    type(@"xyz");
    expect(@"typed in the sheet", @"sheet", @"xyz");
    expect(@"not in the page's field of that id", @"name", @"P");
    down(3, 0);
    expect(@"the arrow keys do not reach the list below", @"notes", @"line3");
    press(@"\t", 48, 0);
    whoIs(@"Tab goes round the sheet's fields", @"field ");
    type(@"first");
    expect(@"typed there", @"sheettext", @"first");
    doUndo(@selector(undo:));
    expect(@"Undo in the sheet", @"sheettext", @"");
    doUndo(@selector(undo:));
    expect(@"never undoes a step of the app", @"order", @" 0 1 2 3 4 5 6 7 8 9 10 11");
    on(^{ [buttons(g_win.attachedSheet, @"Go").firstObject performClick:nil]; });
    expect(@"the button in the sheet", @"said", @"sheet");
    // A click on the page beneath, at its list and at the bar
    Row r = row(2);
    on(^{
        for (int up = 0; up < 2; up++)
            [g_win sendEvent:[NSEvent mouseEventWithType:up ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDown location:at(r.y + 10.0) modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                            windowNumber:g_win.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1.0f]];
    });
    rest(0.3);
    expect(@"a click on the list beneath does nothing", @"notes", @"line3");
    press(@"\r", 36, 0);
    expect(@"Return confirms", @"said", @"confirmed");
    expect(@"and closes it", @"open", @"false,false");
    rest(0.8);
    __block BOOL gone = NO;
    on(^{ gone = g_win.attachedSheet == nil; });
    check(gone, @"the sheet has left");
    whoIs(@"after the sheet", kCanvas);
    down(1, 0);
    expect(@"the arrow keys go on in the list", @"notes", @"line4");
    on(^{ [buttons(g_win, @"Play").firstObject performClick:nil]; });
    expect(@"the player bar's button", @"said", @"bar");
}

static void cover(void) {
    command("cover");
    rest(0.6);
    expect(@"the cover", @"open", @"false,true");
    whoIs(@"focus_field with the cover it opens", @"field C");
    type(@"song");
    expect(@"typed in the cover", @"cover", @"song");
    down(2, 0);
    expect(@"the arrow keys do not reach the list beneath", @"notes", @"line4");
    press(@"\t", 48, NSEventModifierFlagShift);
    whoIs(@"Shift+Tab stays in the cover", @"field ");
    type(@"one");
    expect(@"typed there", @"covertext", @"one");
    shot(@"cover");
    on(^{ [buttons(g_win, @"Go").firstObject performClick:nil]; });
    expect(@"the button in the cover", @"said", @"cover");
    command("sheet");
    rest(0.6);
    expect(@"a sheet on the cover", @"open", @"true,true");
    whoIs(@"focus_field in it", @"field xyz");
    type(@"over");
    expect(@"typed there", @"sheet", @"over");
    expect(@"not in the cover", @"cover", @"song");
    shot(@"sheet-on-cover");
    escape();
    expect(@"Escape", @"open", @"false,true");
    rest(0.8);
    command("focus");
    whoIs(@"focus_field in the cover, the sheet gone", @"field song");
    escape();
    expect(@"Escape again", @"open", @"false,false");
    rest(0.6);
    command("unfocus");
    whoIs(@"after the cover", kCanvas);
    down(1, 0);
    expect(@"the arrow keys are the list's again", @"notes", @"line5");
    inSight(@"after the cover", 5);
}

static void panes(void) {
    command("detail");
    rest(0.6);
    command("focus");
    whoIs(@"with the inspector open, the page's field is meant", @"field P");
    __block NSUInteger n = 0;
    on(^{ n = buttons(g_win, @"Go").count; });
    check(n >= 2, [NSString stringWithFormat:@"%lu buttons with one id", (unsigned long)n]);
    on(^{ [buttons(g_win, @"Go").lastObject performClick:nil]; });
    rest(0.2);
    NSString *a = is(@"said");
    on(^{ [buttons(g_win, @"Go").firstObject performClick:nil]; });
    rest(0.2);
    NSString *b = is(@"said");
    check(![a isEqualToString:b] && [@[@"page", @"inspector", @"toolbar"] containsObject:a] && [@[@"page", @"inspector", @"toolbar"] containsObject:b], [NSString stringWithFormat:@"each says who it is: %@ and %@", a, b]);
    click(3, 0);
    expect(@"with the inspector open", @"notes", @"line3");
    down(1, 0);
    expect(@"Down", @"notes", @"line4");
    noGaps(@"in a narrower page");
    command("detail");
    rest(0.6);
    noGaps(@"in the wide page again");

    command("push");
    rest(0.5);
    noGaps(@"a page pushed on this one, with a list of the same id");
    command("focus");
    whoIs(@"focus_field on the pushed page", @"field U");
    type(@"deep");
    expect(@"typed there", @"push", @"deep");
    expect(@"not on the page below", @"name", @"P");
    command("pop");
    rest(0.5);
    expect(@"back", @"notes", @"line4");
    click(5, 0);
    down(1, 0);
    expect(@"the keys are the first page's again", @"notes", @"line6");
}

static NSWindow *settings(void) {
    __block NSWindow *s = nil;
    on(^{ for (NSWindow *w in NSApp.windows) if ([w.title isEqualToString:@"Settings"] && w.visible) s = w; });
    return s;
}
static void settingsWindow(void) {
    command("settings");
    rest(0.8);
    NSWindow *s = settings();
    check(s != nil, @"Settings opens");
    g_key = s;
    whoIs(@"focus_field with open_settings", @"field S");
    type(@"set");
    expect(@"typed in Settings", @"set", @"set");
    expect(@"not in the page", @"name", @"P");
    on(^{ [buttons(s, @"Go").firstObject performClick:nil]; });
    expect(@"its button", @"said", @"settings");
    on(^{ NSSwitch *w = (NSSwitch *)find(s.contentView, @"NSSwitch"); [w performClick:nil]; });
    expect(@"its switch", @"loud", @"false,true");
    doUndo(@selector(undo:));
    expect(@"Undo in Settings", @"set", @"S");
    expect(@"leaves the lists", @"order", @" 0 1 2 3 4 5 6 7 8 9 10 11");
    g_key = g_win;
    down(1, 0);
    expect(@"the page's list goes on beside Settings", @"notes", @"line7");
    on(^{ [s performClose:nil]; });
    rest(0.4);
    check(settings() == nil, @"Settings closes");
}

static void onlyList(void) {
    command("songs");
    rest(0.5);
    noGaps(@"a list alone on its page");
    click(200001, 0);
    down(20, 0);
    expect(@"twenty times Down", @"songs", @"line200021");
    inSight(@"twenty times Down", 200021);
    letters(@"line 250000");
    expect(@"typing a name far away", @"songs", @"line250000");
    inSight(@"typing a name far away", 250000);
    noGaps(@"there");
    shot(@"far");
    rest(1.2);
    letters(@"line 200000");
    expect(@"and back", @"songs", @"line200000");
    inSight(@"and back", 200000);
    down(1, NSEventModifierFlagShift);
    drag(200001, 200004, 2);
    expect(@"rows moved", @"songorder", @" 200002 200003 200000 200001 200004 200005 200006 200007 200008 200009 200010 200011");
    down(1, 0);
    expect(@"Down goes on", @"songs", @"line200004");
    doUndo(@selector(undo:));
    expect(@"Undo", @"songorder", @" 200000 200001 200002 200003 200004 200005 200006 200007 200008 200009 200010 200011");
    command("page");
    rest(0.5);
    expect(@"the other page kept its selection", @"notes", @"line7");
    whoIs(@"another tab", kCanvas);
    down(1, 0);
    expect(@"and its place for the keys", @"notes", @"line8");
}

static void moreWindows(void) {
    NSWindow *first = g_win;
    command("window");
    rest(1.2);
    __block NSArray<NSWindow *> *all = nil;
    on(^{ all = windows(); });
    check(all.count == 2, [NSString stringWithFormat:@"%lu windows", (unsigned long)all.count]);
    if (all.count != 2) return;
    NSWindow *second = all[0] == first ? all[1] : all[0];
    g_win = g_key = second;
    expect(@"the second has its own selection", @"notes", @"");
    click(2, 0);
    down(2, 0);
    expect(@"and its own keys", @"notes", @"line4");
    drag(4, 1, 1);
    expect(@"a move there", @"order", @" 0 4 1 2 3 5 6 7 8 9 10 11");
    g_win = g_key = first;
    expect(@"shows in the first window too", @"order", @" 0 4 1 2 3 5 6 7 8 9 10 11");
    expect(@"whose selection stays", @"notes", @"line8");
    command("sheet"); // goes to the key window
    rest(0.6);
    __block BOOL one = NO, two = NO;
    on(^{ one = first.attachedSheet != nil; two = second.attachedSheet != nil; });
    check(one != two, @"one of them opens a sheet");
    NSWindow *with = one ? first : second, *without = one ? second : first;
    g_win = g_key = without;
    click(5, 0);
    down(1, 0);
    expect(@"the other goes on", @"notes", @"line6");
    // Closing the window takes its sheet along, and the worker goes on
    int got = is(@"got").intValue;
    on(^{ [with performClose:nil]; });
    rest(0.3);
    on(^{
        check(with.visible && with.attachedSheet, @"its close button waits for the sheet");
        // Ask BloodKit to close it anyway. NSWindow.close skips the delegate and leaves the host and sheet alive.
        [with.delegate windowShouldClose:with];
    });
    rest(0.8);
    on(^{
        all = windows();
        check(!with.visible && !with.attachedSheet && all.count == 1 && all[0] == without,
              @"the window closes and takes its sheet with it");
    });
    down(1, 0);
    expect(@"and the keys go on in the one that is left", @"notes", @"line7");
    rest(0.5);
    check(is(@"got").intValue > got + 50, [NSString stringWithFormat:@"the worker goes on: %d messages, then %@", got, is(@"got")]);
    doUndo(@selector(undo:));
    NSString *o = is(@"order");
    check([o isEqualToString:@" 0 1 2 3 4 5 6 7 8 9 10 11"] || [o isEqualToString:@" 0 4 1 2 3 5 6 7 8 9 10 11"], [@"Undo there: " stringByAppendingString:o]);
    command("focus");
    type(@"end");
    expect(@"and a field takes what is typed", @"name", @"end");
    command("unfocus");
}

/// The word that the worker has sent something is on its way to one window. If that one closes, another must get it: nothing
/// else happens in this app that would make it look.
static void closingWindows(void) {
    int ok = 0;
    const int newer[8] = {0, 1, 1, 1, 0, 0, 1, 1};
    for (int i = 0; i < 8; i++) {
        command("window");
        rest(0.8);
        __block NSArray<NSWindow *> *all = nil;
        on(^{ all = windows(); });
        if (all.count != 2) { check(NO, [NSString stringWithFormat:@"%lu windows", (unsigned long)all.count]); return; }
        g_win = g_key = all[newer[i] ? 0 : 1];
        NSWindow *goes = all[newer[i]];
        on(^{ [goes performClose:nil]; });
        rest(0.7);
        on(^{ all = windows(); });
        if (all.count != 1 || all.firstObject != g_win) {
            check(NO, [NSString stringWithFormat:@"window %d did not close, %lu windows left", i, (unsigned long)all.count]);
            return;
        }
        int a = is(@"got").intValue;
        rest(0.4);
        int b = is(@"got").intValue;
        if (b > a + 20) ok++; else printf("     window %d closed: %d messages, then %d\n", i, a, b);
    }
    check(ok == 8, [NSString stringWithFormat:@"the worker is heard after %d of 8 windows closed", ok]);
}

static void run(void) {
    for (int i = 0; i < 400 && !g_win; i++) { rest(0.05); on(^{ g_win = windows().firstObject; }); }
    if (!g_win) { check(NO, @"no window"); _exit(1); }
    g_key = g_win;
    on(^{
        // AppKit asks for the key window before it moves the keyboard, and the real one would be in front
        method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(keyWindow)), imp_implementationWithBlock(^NSWindow *(id a) { (void)a; return keysTo(); }));
        method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(mouseLocationOutsideOfEventStream)), imp_implementationWithBlock(^NSPoint(id a) { (void)a; return NSMakePoint(-100.0, -100.0); }));
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *n) { (void)n; g_active++; }];
        [g_win setFrame:NSMakeRect(60, 60, 1000, 640) display:YES];
        [g_win orderBack:nil];
    });
    rest(1.0);
    printf("---- lists\n"); lists();
    printf("---- dragging and Undo\n"); dragAndUndo();
    printf("---- a sheet\n"); sheet();
    printf("---- controls in an open sheet\n"); controls();
    printf("---- a cover\n"); cover();
    printf("---- an inspector and a pushed page\n"); panes();
    printf("---- Settings\n"); settingsWindow();
    printf("---- a list alone\n"); onlyList();
    printf("---- a grid and a list\n"); gridAndList();
    printf("---- in a hurry\n"); hurried();
    printf("---- windows\n"); moreWindows();
    printf("---- closing windows\n"); closingWindows();
    NSString *bad = is(@"bad"), *got = is(@"got");
    check([bad isEqualToString:@"0"] && got.intValue > 1000, [NSString stringWithFormat:@"%@ messages of the worker, %@ of them lost, doubled or out of order", got, bad]);
    check(g_active == 0, @"the app never came to the front");
    printf("%s\n", g_bad == 0 ? "TOGETHER_PASS" : "TOGETHER_FAIL");
    fflush(stdout);
    command("quit");
    rest(4.0);
    printf("BAD  the app did not quit\nTOGETHER_FAIL\n");
    fflush(stdout);
    _exit(1);
}

__attribute__((constructor)) static void start(void) {
    post = dlsym(RTLD_MAIN_ONLY, "bk_post_user_message");
    if (!post) { printf("BAD  bk_post_user_message is not there\nTOGETHER_FAIL\n"); fflush(stdout); _exit(1); }
    // With no other window in front, the system itself brings a regular app forward
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(setActivationPolicy:)), imp_implementationWithBlock(^BOOL(id a, NSApplicationActivationPolicy p) { (void)a; (void)p; return YES; }));
    dispatch_async(dispatch_get_main_queue(), ^{ (void)0; });
    [NSThread detachNewThreadWithBlock:^{ usleep(500000); run(); }];
}
