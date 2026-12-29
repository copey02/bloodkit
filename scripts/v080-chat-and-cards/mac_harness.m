// Loaded into the app of scripts/test-v080-chat-and-cards.sh on the Mac. Clicks cards, scrolls and types in the chat, and looks
// at what AppKit, VoiceOver and the screen get. The app stays in the background, and the clipboard is one of the test's own.
#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <stdatomic.h>

static int g_bad, g_shot;
static _Atomic int g_frames, g_commands;
static NSPasteboard *g_board;
static NSEvent *g_event;
static void (*post)(uint64_t, uint32_t, uint32_t, const uint8_t *, size_t);

static void rest(double s) { usleep((useconds_t)(s * 1e6)); }
static void check(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    printf("%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(stdout);
}
/// From the run loop itself, as a click comes.
static void on(dispatch_block_t b) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{ b(); dispatch_semaphore_signal(done); });
    CFRunLoopWakeUp(CFRunLoopGetMain());
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}
static void swap(Class c, SEL s, id block) {
    Method m = class_getInstanceMethod(c, s);
    if (!m || !class_addMethod(c, s, imp_implementationWithBlock(block), method_getTypeEncoding(m)))
        method_setImplementation(m, imp_implementationWithBlock(block));
}
static void takeOver(void) {
    g_board = [NSPasteboard pasteboardWithUniqueName];
    swap(object_getClass(NSPasteboard.class), @selector(generalPasteboard), ^id(id me) { (void)me; return g_board; });
    NSEvent *(*current)(id, SEL) = (void *)class_getMethodImplementation(NSApplication.class, @selector(currentEvent));
    swap(NSApplication.class, @selector(currentEvent), ^NSEvent *(id me) { return g_event ?: current(me, @selector(currentEvent)); });
    SEL next = @selector(nextDrawable);
    id<CAMetalDrawable> (*was)(id, SEL) = (void *)class_getMethodImplementation(CAMetalLayer.class, next);
    swap(CAMetalLayer.class, next, ^id(CAMetalLayer *me) { atomic_fetch_add(&g_frames, 1); return was(me, next); });
    Class queue = object_getClass([MTLCreateSystemDefaultDevice() newCommandQueue]);
    SEL buffer = @selector(commandBuffer);
    id (*wasBuffer)(id, SEL) = (void *)class_getMethodImplementation(queue, buffer);
    swap(queue, buffer, ^id(id me) { atomic_fetch_add(&g_commands, 1); return wasBuffer(me, buffer); });
}

// --- What the window shows ---

static NSWindow *window(void) {
    for (NSWindow *w in NSApp.windows) if ([w.title hasPrefix:@"n="]) return w;
    return nil;
}
static NSView *find(NSView *in, BOOL (^is)(NSView *)) {
    if (in.hidden) return nil;
    if (is(in)) return in;
    for (NSView *v in in.subviews) { NSView *f = find(v, is); if (f) return f; }
    return nil;
}
static NSView *canvas(void) { return find(window().contentView, ^BOOL(NSView *v) { return [NSStringFromClass(v.class) isEqualToString:@"BKCanvasView"]; }); }
static NSString *title(void) { __block NSString *t; on(^{ t = [window().title copy]; }); return t ?: @""; }
static BOOL waits(BOOL (^is)(void)) {
    for (int i = 0; i < 200; i++) {
        __block BOOL ok;
        on(^{ ok = is(); });
        if (ok) return YES;
        rest(0.015);
    }
    return NO;
}
static BOOL says(NSString *text) { return waits(^{ return [window().title containsString:text]; }); }
static void command(const char *c) {
    int before = [[title() substringFromIndex:2] intValue];
    post(0, 900u, 0u, (const uint8_t *)c, strlen(c));
    waits(^BOOL { return [[window().title substringFromIndex:2] intValue] > before; });
    rest(0.15);
}
/// What VoiceOver has with this role and label.
static id element(NSAccessibilityRole role, NSString *label) {
    __block id found = nil;
    on(^{ for (id e in canvas().accessibilityChildren) if ([[e accessibilityRole] isEqualToString:role] && [[e accessibilityLabel] containsString:label]) { found = e; break; } });
    return found;
}
/// The lowest one that is all in sight: most of a conversation is above the window.
static id shown(NSAccessibilityRole role, NSString *label) {
    __block id found = nil;
    on(^{
        double low = INFINITY;
        for (id e in canvas().accessibilityChildren) {
            NSRect r = [window() convertRectFromScreen:[e accessibilityFrame]];
            if (![[e accessibilityRole] isEqualToString:role] || ![[e accessibilityLabel] containsString:label] || NSMinY(r) < 0.0 || NSMaxY(r) > window().contentView.bounds.size.height - 60.0 || NSMinY(r) >= low) continue;
            found = e;
            low = NSMinY(r);
        }
    });
    return found;
}
static BOOL has(NSAccessibilityRole role, NSString *label) { for (int i = 0; i < 60; i++) { if (element(role, label)) return YES; rest(0.03); } return NO; }
static BOOL lacks(NSAccessibilityRole role, NSString *label) { for (int i = 0; i < 60; i++) { if (!element(role, label)) return YES; rest(0.03); } return NO; }
static NSRect place(id e) { __block NSRect r = NSZeroRect; if (e) on(^{ r = [window() convertRectFromScreen:[e accessibilityFrame]]; }); return r; }
static NSRect button(NSString *label) { return place(element(NSAccessibilityButtonRole, label)); }
static NSRect text(NSString *label) { return place(element(NSAccessibilityStaticTextRole, label)); }
static NSString *what(void) {
    NSMutableString *s = [NSMutableString string];
    on(^{ for (id e in canvas().accessibilityChildren) [s appendFormat:@"%@ \"%@\" %@\n", [e accessibilityRole], [e accessibilityLabel], NSStringFromRect([e accessibilityFrame])]; });
    return s;
}
static NSPoint middle(NSRect r) { return NSMakePoint(NSMidX(r), NSMidY(r)); }

/// BK_SHOT=/path/name keeps pictures of this window alone.
static void shot(void) {
    static CGImageRef (*picture)(CGRect, uint32_t, uint32_t, uint32_t);
    if (!getenv("BK_SHOT")) return;
    if (!picture) picture = (CGImageRef (*)(CGRect, uint32_t, uint32_t, uint32_t))dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    rest(0.4);
    on(^{
        CGImageRef img = picture ? picture(CGRectNull, 1u << 3, (uint32_t)window().windowNumber, 1u) : NULL;
        if (!img) return;
        [[[[NSBitmapImageRep alloc] initWithCGImage:img] representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
            writeToFile:[NSString stringWithFormat:@"%s-%d.png", getenv("BK_SHOT"), ++g_shot] atomically:YES];
        CGImageRelease(img);
    });
}

// --- The mouse and the keyboard ---

static NSEvent *event(NSEventType type, NSPoint p, NSInteger clicks) {
    return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                          windowNumber:window().windowNumber context:nil eventNumber:0 clickCount:clicks pressure:1.0f];
}
/// To the view that is there: the window itself would keep the first click, as its app isn't in front.
static void mouse(NSEventType type, NSPoint p) {
    static NSView *held;
    on(^{
        NSEvent *e = event(type, p, 1);
        if (type == NSEventTypeLeftMouseDown) { held = [window().contentView.superview hitTest:p]; [held mouseDown:e]; }
        else if (type == NSEventTypeLeftMouseDragged) [held mouseDragged:e];
        else [held mouseUp:e];
    });
    rest(0.06);
}
static void click(NSPoint p) {
    // In the window's corner AppKit would wait for the user to resize it
    if (p.x < 1.0 && p.y < 1.0) { check(NO, @"nothing is there to click"); return; }
    mouse(NSEventTypeLeftMouseDown, p); mouse(NSEventTypeLeftMouseUp, p);
    rest(0.1);
}
static void drag(NSPoint from, NSPoint to) {
    mouse(NSEventTypeLeftMouseDown, from);
    for (int i = 1; i <= 4; i++) mouse(NSEventTypeLeftMouseDragged, NSMakePoint(from.x + (to.x - from.x) * i / 4.0, from.y + (to.y - from.y) * i / 4.0));
    mouse(NSEventTypeLeftMouseUp, to);
    rest(0.1);
}
/// A key as the window gives it to the view with the keyboard.
static void key(NSString *chars, unsigned short code, NSEventModifierFlags mods) {
    on(^{
        g_event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods timestamp:NSProcessInfo.processInfo.systemUptime
                               windowNumber:window().windowNumber context:nil characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code];
        [window().firstResponder keyDown:g_event];
        g_event = nil;
    });
    rest(0.12);
}
static NSString *const UP = @"\uF700", *const DOWN = @"\uF701", *const ESCAPE = @"\x1b", *const RETURN = @"\r";

static NSTextView *area(NSString *label) {
    __block NSView *v;
    on(^{ v = find(window().contentView, ^BOOL(NSView *x) { return [x isKindOfClass:NSTextView.class] && [x.accessibilityLabel isEqualToString:label]; }); });
    return (NSTextView *)v;
}
static BOOL typesInto(NSString *label) {
    return waits(^BOOL { NSResponder *r = window().firstResponder; return [r isKindOfClass:NSTextView.class] && [((NSTextView *)r).accessibilityLabel isEqualToString:label]; });
}
static void focus(NSString *label) { NSTextView *t = area(label); on(^{ [window() makeFirstResponder:t]; }); rest(0.1); }
/// Letter by letter into what has the keyboard, with a frame after each.
static void type(NSString *s) {
    for (NSUInteger i = 0; i < s.length; i++) {
        on(^{ NSTextView *t = (NSTextView *)window().firstResponder; if ([t isKindOfClass:NSTextView.class]) [t insertText:[s substringWithRange:NSMakeRange(i, 1)] replacementRange:t.selectedRange]; });
        rest(0.03);
    }
    rest(0.1);
}
/// The scroll view the field's text is in, on screen.
static NSRect fieldRect(NSString *label) { NSTextView *t = area(label); __block NSRect r = NSZeroRect; on(^{ NSView *v = t.enclosingScrollView ?: (NSView *)t; r = [v convertRect:v.bounds toView:nil]; }); return r; }

static NSMenuItem *menuItem(NSMenu *m, SEL action) {
    for (NSMenuItem *i in m.itemArray) {
        if (i.action == action) return i;
        NSMenuItem *f = menuItem(i.submenu, action);
        if (f) return f;
    }
    return nil;
}
/// Chooses an item of the Edit menu for the page, as Cmd+C does. Returns whether it is on.
static BOOL choose(SEL action) {
    __block BOOL can = NO;
    on(^{
        NSMenuItem *item = menuItem(NSApp.mainMenu, action);
        can = item && [(id<NSUserInterfaceValidations>)canvas() validateUserInterfaceItem:item];
        if (can) [canvas() tryToPerform:action with:item];
    });
    rest(0.15);
    return can;
}
static NSString *board(void) { __block NSString *s; on(^{ s = [g_board stringForType:NSPasteboardTypeString]; }); return s ?: @""; }
static void clearBoard(void) { on(^{ [g_board clearContents]; }); }
static NSMenu *menuAt(NSPoint p) { __block NSMenu *m; on(^{ m = [canvas() menuForEvent:event(NSEventTypeRightMouseDown, p, 1)]; }); return m; }
static NSString *titles(NSMenu *m) { return [[m.itemArray valueForKey:@"title"] componentsJoinedByString:@"|"] ?: @"none"; }
static void pick(NSMenu *m, NSString *name) {
    on(^{ NSInteger i = [m indexOfItemWithTitle:name]; if (i >= 0) [m performActionForItemAtIndex:i]; });
    rest(0.15);
}

// --- Scrolling ---

/// The page's own scroll view: the largest one there is.
static NSScrollView *page(void) {
    NSMutableArray<NSView *> *todo = [NSMutableArray arrayWithObject:window().contentView];
    NSScrollView *best = nil;
    for (NSUInteger i = 0; i < todo.count; i++) {
        if (todo[i].hidden) continue;
        if ([todo[i] isKindOfClass:NSScrollView.class] && (!best || todo[i].bounds.size.height * todo[i].bounds.size.width > best.bounds.size.height * best.bounds.size.width)) best = (NSScrollView *)todo[i];
        [todo addObjectsFromArray:todo[i].subviews];
    }
    return best;
}
static double offset(void) { __block double y; on(^{ y = page().contentView.bounds.origin.y; }); return y; }
static double most(void) { __block double y; on(^{ y = page().documentView.frame.size.height - page().contentView.bounds.size.height; }); return y; }
static double high(void) { __block double y; on(^{ y = page().contentView.bounds.size.height; }); return y; }
static void scrollTo(double y) {
    on(^{ NSScrollView *s = page(); [s.contentView scrollToPoint:NSMakePoint(0.0, y)]; [s reflectScrolledClipView:s.contentView]; });
    rest(0.25);
}
static BOOL atEnd(void) { for (int i = 0; i < 80; i++) { if (fabs(offset() - most()) < 1.5) return YES; rest(0.03); } return NO; }

// --- The tests ---

/// Neither a frame nor work for the GPU once nothing changes. A window that macOS covers or uncovers meanwhile draws anew, and
/// is measured again.
static void testRest(NSString *when) {
    static _Atomic int uncovered;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidChangeOcclusionStateNotification object:nil queue:nil usingBlock:^(NSNotification *n) { (void)n; atomic_fetch_add(&uncovered, 1); }];
    });
    int frames = 0, commands = 0, was = 0;
    for (int k = 0; k < 5; k++) {
        for (int i = 0; i < 60; i++) {
            frames = g_frames; commands = g_commands;
            rest(0.4);
            if (frames == g_frames && commands == g_commands) break;
        }
        was = uncovered;
        rest(2.0);
        if (was == uncovered) break;
    }
    check(g_commands > 0 && frames == g_frames && commands == g_commands, [NSString stringWithFormat:@"%@: %d frames and %d command buffers in 2 seconds", when, g_frames - frames, g_commands - commands]);
}

static void testCards(void) {
    __block NSUInteger n;
    on(^{ n = canvas().accessibilityChildren.count; });
    NSRect first = button(@"Session 0 ");
    check(n > 4 && n < 120, [NSString stringWithFormat:@"of a thousand cards only those near the screen are there: %lu", (unsigned long)n]);
    check(fabs(first.size.height - 150.0) < 1.0 && first.size.width >= 220.0, [@"a card has its size: " stringByAppendingString:NSStringFromRect(first)]);
    __block NSString *said;
    id card = element(NSAccessibilityButtonRole, @"Session 0 ");
    on(^{ said = [card accessibilityLabel]; });
    check([said containsString:@"The first words"] && [said containsString:@"0 min"] && [said containsString:@"project-0"], [@"VoiceOver reads all of it: " stringByAppendingString:said ?: @"nothing"]);
    shot();
    click(middle(button(@"Session 1 ")));
    check(says(@"last=card:card1 "), [@"a click goes to the app: " stringByAppendingString:title()]);
    NSMenu *m = menuAt(middle(button(@"Session 2 ")));
    check([titles(m) containsString:@"Archive"], [@"a right click opens the card's menu: " stringByAppendingString:titles(m)]);
    pick(m, @"Archive");
    check(says(@"last=menu:card2 "), @"and its item goes to the app");
    testRest(@"cards at rest");
    command("busy");
    check(waits(^BOOL { return find(window().contentView, ^BOOL(NSView *v) { return [NSStringFromClass(v.class) containsString:@"Pulse"]; }) != nil; }), @"a card at work has AppKit's moving grid");
    shot();
    testRest(@"cards while one is at work");
    command("busy");
    scrollTo(20000.0);
    check(!element(NSAccessibilityButtonRole, @"Session 0 ") && element(NSAccessibilityButtonRole, @"Session"), @"far down there are other cards");
    scrollTo(0.0);
}

static void testFollowing(void) {
    command("chat");
    check(has(NSAccessibilityStaticTextRole, @"The model was changed.") && atEnd() && most() > 1000.0, [NSString stringWithFormat:@"the chat opens at its end: %.0f of %.0f", offset(), most()]);
    check(!element(NSAccessibilityButtonRole, @"Jump to latest"), @"without a button that leads there");
    shot();
    testRest(@"the chat at rest");
    double before = most();
    command("busy");
    for (int i = 0; i < 6; i++) command("stream");
    check(atEnd() && most() > before + 100.0, [NSString stringWithFormat:@"it follows an answer that is being written: %.0f to %.0f", before, most()]);
    testRest(@"work under way without new text");
    scrollTo(most() - 400.0);
    double at = offset();
    check(has(NSAccessibilityButtonRole, @"Jump to latest"), @"scrolled up there is a button to the end");
    shot();
    for (int i = 0; i < 3; i++) command("stream");
    check(fabs(offset() - at) < 1.5 && most() > at + 420.0, [NSString stringWithFormat:@"and more of the answer leaves the page alone: %.0f, then %.0f", at, offset()]);
    click(middle(button(@"Jump to latest")));
    check(atEnd() && lacks(NSAccessibilityButtonRole, @"Jump to latest"), @"the button leads to the end and is gone");
    command("stream");
    check(atEnd(), @"where it follows again");
    scrollTo(0.0);
    id jump = element(NSAccessibilityButtonRole, @"Jump to latest");
    on(^{ [jump accessibilityPerformPress]; });
    check(jump && atEnd(), @"VoiceOver's press does the same");
    command("busy");
    testRest(@"after the answer");
}

static void testComposer(void) {
    focus(@"Message");
    check(typesInto(@"Message"), @"the composer has the keyboard");
    double low = fieldRect(@"Message").size.height, page0 = high();
    type(@"Hello");
    check(says(@"draft=[Hello]") && fabs(fieldRect(@"Message").size.height - low) < 1.0, @"typing goes to the app");
    for (int i = 0; i < 4; i++) { key(RETURN, 36, NSEventModifierFlagShift); type(@"x"); }
    check(says(@"draft=[Hello|x|x|x|x]"), [@"Shift+Return begins a line: " stringByAppendingString:title()]);
    double five = fieldRect(@"Message").size.height;
    check(five > low + 55.0 && high() < page0 - 55.0 && atEnd(), [NSString stringWithFormat:@"it grows from %.0f to %.0f points, and the conversation gives way at its end", low, five]);
    shot();
    for (int i = 0; i < 12; i++) key(RETURN, 36, NSEventModifierFlagShift);
    double full = fieldRect(@"Message").size.height;
    for (int i = 0; i < 4; i++) key(RETURN, 36, NSEventModifierFlagShift);
    __block double inner;
    NSTextView *t = area(@"Message");
    on(^{ inner = t.frame.size.height; });
    check(fabs(fieldRect(@"Message").size.height - full) < 1.0 && inner > full + 20.0, [NSString stringWithFormat:@"up to %.0f points, and then scrolls %.0f by itself", full, inner]);
    key(RETURN, 36, 0);
    check(says(@"last=send ") && says(@"draft=[]") && fabs(fieldRect(@"Message").size.height - low) < 1.0, @"Return sends, and it is as low as before");
    type(@"Later");
    key(RETURN, 36, NSEventModifierFlagOption);
    check(says(@"last=queue "), [@"Option+Return is the second way: " stringByAppendingString:title()]);
    type(@"Again");
    click(middle(button(@"Send")));
    check(says(@"last=send "), @"the button sends too");
    check(typesInto(@"Message"), @"and the keyboard stays in the composer");
    command("files");
    check(has(NSAccessibilityButtonRole, @"Remove notes-0.txt") && has(NSAccessibilityButtonRole, @"Send now: Waiting message 1"), @"files and messages that wait have their buttons");
    shot();
    click(middle(button(@"Remove notes-1.txt")));
    check(says(@"last=detach 1 "), @"one takes a file away");
    click(middle(button(@"Edit: Waiting message 0")));
    check(says(@"last=edit 0 "), @"one edits a message");
    command("bare");
    __block NSSwitch *web;
    on(^{ web = (NSSwitch *)find(window().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSSwitch.class]; }); });
    on(^{ [web performClick:nil]; });
    check(web && says(@"web=true"), @"the switch is AppKit's");
}

static void testCompletions(void) {
    focus(@"Message");
    type(@"@");
    check(has(NSAccessibilityButtonRole, @"Name 0, person"), @"an @ opens the list over the composer");
    shot();
    key(DOWN, 125, 0);
    key(DOWN, 125, 0);
    check(says(@"choice=2 ") && says(@"draft=[@]"), [@"Down goes through it: " stringByAppendingString:title()]);
    key(UP, 126, 0);
    key(RETURN, 36, 0);
    check(says(@"last=pick:Name1 ") && says(@"draft=[@Name1 ]") && lacks(NSAccessibilityButtonRole, @"Name 0, person"), [@"Return picks, and doesn't send: " stringByAppendingString:title()]);
    type(@"@");
    has(NSAccessibilityButtonRole, @"Name 0, person");
    key(UP, 126, 0);
    check(says(@"choice=29 ") && has(NSAccessibilityButtonRole, @"Name 29, person"), [@"Up from the first row shows the last one: " stringByAppendingString:title()]);
    shot();
    key(@"\t", 48, 0);
    check(says(@"last=pick:Name29 "), @"Tab picks too");
    type(@"@");
    has(NSAccessibilityButtonRole, @"Name 0, person");
    key(ESCAPE, 53, 0);
    check(says(@"last=pick: ") && lacks(NSAccessibilityButtonRole, @"Name 0, person"), @"Escape closes it");
    type(@"@");
    has(NSAccessibilityButtonRole, @"Name 0, person");
    click(middle(button(@"Name 3, person")));
    check(says(@"last=pick:Name3 "), @"a click picks a row");
    key(RETURN, 36, 0);
}

static void testQuestions(void) {
    command("asks:choice");
    check(has(NSAccessibilityButtonRole, @"Run them"), @"a question has its answers");
    shot();
    click(middle(button(@"Not now")));
    check(says(@"last=no "), @"one of them goes to the app");
    command("asks:words");
    focus(@"A name");
    type(@"parser");
    key(RETURN, 36, 0);
    check(says(@"last=answered ") && says(@"answer=[parser]"), [@"another is answered in words: " stringByAppendingString:title()]);
    command("asks:secret");
    focus(@"Password");
    type(@"hunter2");
    __block NSString *kind, *value;
    NSTextView *t = area(@"Password");
    on(^{ kind = NSStringFromClass(t.class); value = t.accessibilityValue; });
    check(says(@"answer=[7 letters]") && [kind isEqualToString:@"BKMacSecretTextView"] && ![value containsString:@"hunter"], [NSString stringWithFormat:@"a secret one is in dots, also for VoiceOver: %@ %@", kind, value]);
    shot();
    key(RETURN, 36, 0);
    check(says(@"last=unlocked "), @"and Return sends it");
    command("asks:");
}

static void testFind(void) {
    scrollTo(most());
    double at = offset();
    command("find");
    check(typesInto(@"Find in conversation"), @"the find bar gets the keyboard");
    type(@"needle");
    check(says(@"find=1 of 12 ") && has(NSAccessibilityButtonRole, @"Next match"), [@"it counts the matches: " stringByAppendingString:title()]);
    rest(0.8);
    double first = offset();
    check(first < at - 500.0, [NSString stringWithFormat:@"and goes to the first: from %.0f to %.0f", at, first]);
    shot();
    key(RETURN, 36, 0);
    check(says(@"find=2 of 12 "), @"Return goes to the next one");
    click(middle(button(@"Next match")));
    check(says(@"find=3 of 12 "), @"so does the button");
    key(UP, 126, 0);
    check(says(@"find=2 of 12 "), @"Up goes back");
    rest(0.8);
    double there = offset();
    check(there > first + 100.0, [NSString stringWithFormat:@"the page goes along: %.0f", there]);
    command("stream");
    check(fabs(offset() - there) < 1.5, @"new text doesn't take it away from the match");
    testRest(@"finding at rest");
    key(ESCAPE, 53, 0);
    check(says(@"find= ") && lacks(NSAccessibilityButtonRole, @"Next match") && typesInto(@"Message"), [@"Escape closes the bar, and the composer has the keyboard: " stringByAppendingString:title()]);
}

static void testCopying(void) {
    scrollTo(most());
    // The keyboard is still in the composer
    NSRect err = text(@"The connection was lost."), note = text(@"The model was changed.");
    check(err.size.height > 10.0 && note.size.height > 10.0, @"two notes are in sight");
    drag(NSMakePoint(NSMinX(err) + 36.0, NSMidY(err)), NSMakePoint(NSMaxX(note) - 4.0, NSMinY(note) + 6.0));
    clearBoard();
    BOOL can = choose(@selector(copy:));
    NSString *across = board();
    check(can && [across hasSuffix:@"connection was lost.\n\nThe model was changed."], [@"Edit > Copy has the text of both: " stringByAppendingString:across]);
    clearBoard();
    on(^{ [NSApp sendAction:@selector(copy:) to:window().firstResponder from:nil]; });
    rest(0.15);
    check(across.length > 0 && [board() isEqualToString:across], [@"so does copy: to what has the keyboard after the drag: " stringByAppendingString:board()]);
    __block BOOL page = NO;
    on(^{ page = window().firstResponder == canvas(); });
    clearBoard();
    key(@"c", 8, NSEventModifierFlagCommand);
    check(page && [board() isEqualToString:across], @"and Cmd+C, as the page has the keyboard now");
    scrollTo(most() - 260.0);
    NSRect r = place(shown(NSAccessibilityStaticTextRole, @"That is all of it."));
    NSMenu *m = menuAt(NSMakePoint(NSMinX(r) + 6.0, NSMinY(r) + (r.size.height > 60.0 ? 44.0 : 10.0)));
    check([titles(m) containsString:@"Copy"] && [titles(m) containsString:@"Branch"], [@"the menu of an answer has the text's items and the app's: " stringByAppendingString:titles(m)]);
    pick(m, @"Branch");
    check(says(@"last=branch "), @"the app's goes to the app");
    clearBoard();
    id copy = shown(NSAccessibilityButtonRole, @"Copy message");
    on(^{ [copy accessibilityPerformPress]; });
    rest(0.2);
    check(copy && [board() containsString:@"Here is **what** I found."], [@"the button under an answer copies it as it was written: " stringByAppendingString:[board() substringToIndex:MIN(40u, board().length)]]);
    scrollTo(most());
    id step = element(NSAccessibilityButtonRole, @"Ran the tests");
    double top = NSMaxY(place(step));
    click(middle(place(step)));
    check(says(@"step=true") && has(NSAccessibilityStaticTextRole, @"All tests passed") && fabs(NSMaxY(button(@"Ran the tests")) - top) < 1.5, @"a step opens where it is");
    shot();
    rest(2.0); // the tick on the button that copied goes away by itself, which is one more frame
}

static void run(void) {
    if (!waits(^{ return (BOOL)(window() != nil && canvas().accessibilityChildren.count > 4u); })) { check(NO, @"no window"); goto done; }
    on(^{ NSApp.appearance = window().appearance = [NSAppearance appearanceNamed:getenv("BK_DARK") ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua]; });
    rest(0.5);
    if (getenv("BK_LIST")) printf("%s", what().UTF8String);
    // BK_ONLY=copying runs one of them
    struct { const char *name; void (*run)(void); } tests[] = {
        {"cards", testCards}, {"following", testFollowing}, {"composer", testComposer}, {"completions", testCompletions},
        {"questions", testQuestions}, {"find", testFind}, {"copying", testCopying},
    };
    const char *only = getenv("BK_ONLY");
    if (only && strcmp(only, "cards") && strcmp(only, "following")) command("chat");
    for (size_t i = 0; i < sizeof tests / sizeof *tests; i++) if (!only || !strcmp(only, tests[i].name)) tests[i].run();
    testRest(@"at rest at the end");
done:
    on(^{ [g_board releaseGlobally]; });
    printf("%s\n", g_bad == 0 ? "TALK_PASS" : "TALK_FAIL");
    fflush(stdout);
    _exit(g_bad ? 1 : 0);
}

__attribute__((constructor)) static void start(void) {
    post = dlsym(RTLD_MAIN_ONLY, "bk_post_user_message");
    if (!post) { printf("BAD  bk_post_user_message is not there\nTALK_FAIL\n"); fflush(stdout); _exit(1); }
    takeOver();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 110 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{ printf("BAD  no end after 110 seconds\nTALK_FAIL\n"); fflush(stdout); _exit(1); });
    [NSThread detachNewThreadWithBlock:^{ usleep(500000); run(); }];
}
