// Loaded into the app of scripts/test-v080-canvas-and-fixes.sh on the Mac. Clicks and drags on canvases, opens and closes the
// inspector, and copies drawn text with the keyboard elsewhere. The app stays in the background, and the clipboard is one of
// the test's own.
#import <Cocoa/Cocoa.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <stdatomic.h>

static int g_bad, g_shot;
static _Atomic int g_frames, g_commands, g_decodes;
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

/// Every picture that is decoded, by whoever does it.
static CGImageRef countedThumbnail(CGImageSourceRef s, size_t i, CFDictionaryRef o) { atomic_fetch_add(&g_decodes, 1); return CGImageSourceCreateThumbnailAtIndex(s, i, o); }
static CGImageRef countedImage(CGImageSourceRef s, size_t i, CFDictionaryRef o) { atomic_fetch_add(&g_decodes, 1); return CGImageSourceCreateImageAtIndex(s, i, o); }
__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *mine, *theirs; } interposed[] = {
    {(const void *)countedThumbnail, (const void *)CGImageSourceCreateThumbnailAtIndex},
    {(const void *)countedImage, (const void *)CGImageSourceCreateImageAtIndex},
};

// --- What the window shows ---

static NSWindow *window(void) {
    for (NSWindow *w in NSApp.windows) if ([w.title hasPrefix:@"n="]) return w;
    return nil;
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
    // The menus ask these whose first responder an item is for. The app is never in front, so the real answer is none.
    swap(NSApplication.class, @selector(keyWindow), ^NSWindow *(id me) { (void)me; return window(); });
    swap(NSApplication.class, @selector(mainWindow), ^NSWindow *(id me) { (void)me; return window(); });
    SEL next = @selector(nextDrawable);
    id<CAMetalDrawable> (*was)(id, SEL) = (void *)class_getMethodImplementation(CAMetalLayer.class, next);
    swap(CAMetalLayer.class, next, ^id(CAMetalLayer *me) { atomic_fetch_add(&g_frames, 1); return was(me, next); });
    Class queue = object_getClass([MTLCreateSystemDefaultDevice() newCommandQueue]);
    SEL buffer = @selector(commandBuffer);
    id (*wasBuffer)(id, SEL) = (void *)class_getMethodImplementation(queue, buffer);
    swap(queue, buffer, ^id(id me) { atomic_fetch_add(&g_commands, 1); return wasBuffer(me, buffer); });
}

static NSView *find(NSView *in, BOOL (^is)(NSView *)) {
    if (in.hidden) return nil;
    if (is(in)) return in;
    for (NSView *v in in.subviews) { NSView *f = find(v, is); if (f) return f; }
    return nil;
}
static NSView *canvas(void) { return find(window().contentView, ^BOOL(NSView *v) { return [NSStringFromClass(v.class) isEqualToString:@"BKCanvasView"]; }); }
/// How the app says it stands: in the window's title, or over it in a cover's.
static NSString *titleNow(void) {
    NSView *over = find(window().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue hasPrefix:@"n="]; });
    return over ? ((NSTextField *)over).stringValue : window().title;
}
static NSString *title(void) { __block NSString *t; on(^{ t = [titleNow() copy]; }); return t ?: @""; }
static BOOL waits(BOOL (^is)(void)) {
    for (int i = 0; i < 200; i++) {
        __block BOOL ok;
        on(^{ ok = is(); });
        if (ok) return YES;
        rest(0.015);
    }
    return NO;
}
static BOOL says(NSString *text) { return waits(^{ return [titleNow() containsString:text]; }); }
static void command(const char *c) {
    int before = [[title() substringFromIndex:2] intValue];
    post(0, 900u, 0u, (const uint8_t *)c, strlen(c));
    waits(^BOOL { return [[titleNow() substringFromIndex:2] intValue] > before; });
    rest(0.15);
}
static void go(const char *tab) { command([@"go:" stringByAppendingString:@(tab)].UTF8String); rest(0.2); }

/// What VoiceOver has with this role and label, in any canvas of the window.
static id element(NSAccessibilityRole role, NSString *label) {
    __block id found = nil;
    on(^{
        NSMutableArray<NSView *> *todo = [NSMutableArray arrayWithObject:window().contentView];
        for (NSUInteger i = 0; i < todo.count && !found; i++) {
            if (todo[i].hidden) continue;
            if ([NSStringFromClass(todo[i].class) isEqualToString:@"BKCanvasView"])
                for (id e in todo[i].accessibilityChildren) if ([[e accessibilityRole] isEqualToString:role] && [[e accessibilityLabel] containsString:label]) { found = e; break; }
            [todo addObjectsFromArray:todo[i].subviews];
        }
    });
    return found;
}
static BOOL has(NSAccessibilityRole role, NSString *label) { for (int i = 0; i < 60; i++) { if (element(role, label)) return YES; rest(0.03); } return NO; }
static NSRect place(id e) { __block NSRect r = NSZeroRect; if (e) on(^{ r = [window() convertRectFromScreen:[e accessibilityFrame]]; }); return r; }
static NSRect button(NSString *label) { has(NSAccessibilityButtonRole, label); return place(element(NSAccessibilityButtonRole, label)); }
static NSString *what(void) {
    NSMutableString *s = [NSMutableString string];
    on(^{ for (id e in canvas().accessibilityChildren) [s appendFormat:@"     %@ \"%@\" %@\n", [e accessibilityRole], [e accessibilityLabel], NSStringFromRect([window() convertRectFromScreen:[e accessibilityFrame]])]; });
    return s;
}
static NSPoint middle(NSRect r) { return NSMakePoint(NSMidX(r), NSMidY(r)); }

/// This window alone, as it is on screen. BK_SHOT=/path/name keeps them.
static NSBitmapImageRep *shot(void) {
    static CGImageRef (*picture)(CGRect, uint32_t, uint32_t, uint32_t);
    if (!picture) picture = (CGImageRef (*)(CGRect, uint32_t, uint32_t, uint32_t))dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    rest(0.4);
    __block NSBitmapImageRep *rep = nil;
    on(^{
        CGImageRef img = picture ? picture(CGRectNull, 1u << 3, (uint32_t)window().windowNumber, 1u) : NULL;
        if (!img) return;
        rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
        CGImageRelease(img);
        if (getenv("BK_SHOT")) [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[NSString stringWithFormat:@"%s-%d.png", getenv("BK_SHOT"), ++g_shot] atomically:YES];
    });
    return rep;
}
/// The colour at a point of the window.
static NSColor *colour(NSBitmapImageRep *rep, NSPoint p) {
    __block NSSize size;
    on(^{ size = window().frame.size; });
    double scale = rep.pixelsWide / size.width;
    return [[rep colorAtX:(NSInteger)(p.x * scale) y:(NSInteger)((size.height - p.y) * scale)] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
}
static BOOL red(NSColor *c) { return c.redComponent > 0.7 && c.greenComponent < 0.35 && c.blueComponent < 0.35; }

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
        else if (type == NSEventTypeLeftMouseUp) [held mouseUp:e];
        else [[window().contentView.superview hitTest:p] mouseMoved:e];
    });
    rest(0.05);
}
static void click(NSPoint p) {
    // In the window's corner AppKit would wait for the user to resize it
    if (p.x < 1.0 && p.y < 1.0) { check(NO, @"nothing is there to click"); return; }
    mouse(NSEventTypeLeftMouseDown, p); mouse(NSEventTypeLeftMouseUp, p);
    rest(0.1);
}
static void drag(NSPoint from, NSPoint to, int steps) {
    if (from.x < 1.0 && from.y < 1.0) { check(NO, @"nothing is there to drag"); return; }
    mouse(NSEventTypeLeftMouseDown, from);
    for (int i = 1; i <= steps; i++) mouse(NSEventTypeLeftMouseDragged, NSMakePoint(from.x + (to.x - from.x) * i / steps, from.y + (to.y - from.y) * i / steps));
    mouse(NSEventTypeLeftMouseUp, to);
    rest(0.1);
}
static NSString *board(void) { __block NSString *s; on(^{ s = [g_board stringForType:NSPasteboardTypeString]; }); return s ?: @""; }
/// Cmd+C as AppKit does it: the menu bar finds the item, and the item its target. Returns what is copied then.
static NSString *copies(void) {
    __block BOOL took = NO;
    on(^{
        [g_board clearContents];
        g_event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand timestamp:NSProcessInfo.processInfo.systemUptime
                               windowNumber:window().windowNumber context:nil characters:@"c" charactersIgnoringModifiers:@"c" isARepeat:NO keyCode:8];
        took = [NSApp.mainMenu performKeyEquivalent:g_event];
        g_event = nil;
    });
    rest(0.12);
    return took ? board() : @"(the menu has nothing for it)";
}

static NSTextView *area(NSString *label) {
    __block NSView *v;
    on(^{ v = find(window().contentView, ^BOOL(NSView *x) { return [x isKindOfClass:NSTextView.class] && [x.accessibilityLabel isEqualToString:label]; }); });
    return (NSTextView *)v;
}
static NSTextField *line(NSString *label) {
    __block NSView *v;
    on(^{ v = find(window().contentView, ^BOOL(NSView *x) { return [x isKindOfClass:NSTextField.class] && ((NSTextField *)x).editable && [x.accessibilityLabel isEqualToString:label]; }); });
    return (NSTextField *)v;
}
static NSView *sidebar(void) { __block NSView *v; on(^{ v = find(window().contentView, ^BOOL(NSView *x) { return [x isKindOfClass:NSOutlineView.class]; }); }); return v; }
static BOOL focus(NSView *v) {
    __block BOOL ok = NO;
    on(^{ ok = v && [window() makeFirstResponder:v]; });
    rest(0.1);
    return ok;
}
static NSString *whoTypes(void) { __block NSString *s; on(^{ s = NSStringFromClass(window().firstResponder.class); }); return s; }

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

// --- Canvases ---

/// How large the drawing is, which the name of its pad says.
static NSSize drawn(void) {
    has(NSAccessibilityGroupRole, @"Pad ");
    id e = element(NSAccessibilityGroupRole, @"Pad ");
    __block NSArray *n;
    on(^{ n = [[e accessibilityLabel] componentsSeparatedByString:@" "]; });
    return n.count == 4 ? NSMakeSize([n[1] doubleValue], [n[3] doubleValue]) : NSZeroSize;
}
static double at(void) { NSRange r = [title() rangeOfString:@" at="]; return r.location == NSNotFound ? -1.0 : [[title() substringFromIndex:NSMaxRange(r)] doubleValue]; }

static void testPlayer(void) {
    const char *art = getenv("BK_ART");
    NSRect play = button(@"Play"), back = button(@"Back");
    check(play.size.width == 44.0 && play.size.height == 44.0 && fabs(NSMinX(play) - NSMinX(back) - 60.0) < 0.5, [@"a tap region is a button where it was put: " stringByAppendingString:NSStringFromRect(play)]);
    NSRect scrub = place(element(NSAccessibilitySliderRole, @"Position")), pad = place(element(NSAccessibilityGroupRole, @"Pad"));
    __block NSRect inner;
    on(^{ inner = window().contentView.bounds; });
    check(scrub.size.width > 300.0 && fabs(NSMinY(pad) - 20.0) < 1.0 && fabs(drawn().width - scrub.size.width - 40.0) < 1.0, [NSString stringWithFormat:@"the canvas fills the page to its bottom: %@ of %@", NSStringFromSize(drawn()), NSStringFromSize(inner.size)]);
    // The top left corner of the drawing is 160 points above and 20 left of Back
    NSPoint origin = NSMakePoint(NSMinX(back) - 20.0, NSMaxY(back) + 180.0);
    NSPoint inArt = NSMakePoint(origin.x + 80.0, origin.y - 80.0), corner = NSMakePoint(origin.x + 21.5, origin.y - 21.5), missing = NSMakePoint(origin.x + 180.0, origin.y - 40.0);
    NSBitmapImageRep *before = shot();
    check(before && !red(colour(before, inArt)), @"without a file there is no picture");
    command([@"art:" stringByAppendingString:@(art)].UTF8String);
    __block BOOL shows = NO;
    NSBitmapImageRep *rep = nil;
    for (int i = 0; i < 10 && !shows; i++) { rep = shot(); shows = red(colour(rep, inArt)); }
    check(shows, [NSString stringWithFormat:@"the picture of the file is drawn: %@", colour(rep, inArt)]);
    check(!red(colour(rep, corner)), @"with round corners");
    NSColor *hole = colour(rep, missing), *paper = colour(rep, NSMakePoint(origin.x + 300.0, origin.y - 40.0));
    check(!red(hole) && fabs(hole.redComponent - paper.redComponent) > 0.01, @"one that is missing has a quiet box in its place");
    int decoded = g_decodes;
    check(decoded > 0, [NSString stringWithFormat:@"%d pictures were decoded for it", decoded]);

    click(middle(play));
    check(says(@"last=play:stage "), [@"a click on a tap region goes to the app: " stringByAppendingString:title()]);
    id e = element(NSAccessibilityButtonRole, @"Back");
    on(^{ [e accessibilityPerformPress]; });
    check(says(@"last=back "), @"so does VoiceOver's press");
    mouse(NSEventTypeMouseMoved, middle(play));
    check(waits(^BOOL { return [[canvas() valueForKey:@"currentCursor"] unsignedIntValue] == 1u; }), @"the pointer is a hand over it");
    mouse(NSEventTypeMouseMoved, NSMakePoint(NSMaxX(play) + 60.0, NSMidY(play)));
    check(waits(^BOOL { return [[canvas() valueForKey:@"currentCursor"] unsignedIntValue] == 0u; }), @"and an arrow beside it");

    double y = NSMidY(scrub);
    int frames = g_frames;
    mouse(NSEventTypeLeftMouseDown, NSMakePoint(NSMinX(scrub) + scrub.size.width * 0.5, y));
    check(says(@" at=50 drags=[b]"), [@"a press on the scrubber goes there at once: " stringByAppendingString:title()]);
    BOOL follows = YES;
    for (int i = 1; i <= 8; i++) {
        mouse(NSEventTypeLeftMouseDragged, NSMakePoint(NSMinX(scrub) + scrub.size.width * (0.5 + 0.05 * i), y - 10.0 * i));
        follows = follows && says([NSString stringWithFormat:@" at=%d ", 50 + 5 * i]);
    }
    check(follows && says(@"drags=[bcccccccc]"), [@"each move is a step, also far below the track: " stringByAppendingString:title()]);
    // One for each step on a visible window. macOS throttles covered or asleep windows to ~1–2 Hz.
    __block BOOL visible = NO;
    on(^{ visible = (window().occlusionState & NSWindowOcclusionStateVisible) != 0; });
    int need = visible ? 4 : 1;
    check(g_frames - frames >= need, [NSString stringWithFormat:@"with frames on the way: %d for 9 steps%s", g_frames - frames, visible ? "" : " (occluded)"]);
    mouse(NSEventTypeLeftMouseDragged, NSMakePoint(NSMaxX(scrub) + 15.0, y));
    check(says(@" at=100 "), @"past the end it stays at the end");
    mouse(NSEventTypeLeftMouseUp, NSMakePoint(NSMinX(scrub) + scrub.size.width * 0.3, y));
    check(says(@" at=30 drags=[bccccccccce]"), [@"it ends where the mouse went up: " stringByAppendingString:title()]);
    e = element(NSAccessibilitySliderRole, @"Position");
    __block NSString *value;
    on(^{ value = [NSString stringWithFormat:@"%@", [e accessibilityValue]]; [e accessibilityPerformIncrement]; });
    check([value isEqualToString:@"30 percent"] && says(@" at=40 drags=[be]"), [NSString stringWithFormat:@"VoiceOver reads its value and moves it by a tenth: %@, then %.0f", value, at()]);
    drag(NSMakePoint(NSMinX(pad) + 10.0, NSMinY(pad) + 40.0), NSMakePoint(NSMinX(pad) + 90.0, NSMinY(pad) + 10.0), 4);
    check(says(@"spot=[90,80]") && says(@"drags=[bcccce]"), [@"the pad is dragged both ways: " stringByAppendingString:title()]);
    check(g_decodes == decoded, [NSString stringWithFormat:@"and no picture was decoded again: %d", g_decodes]);
    testRest(@"a page canvas at rest");
}

static void testTall(void) {
    go("tall");
    __block double doc, clip;
    on(^{ doc = page().documentView.frame.size.height; clip = page().contentView.bounds.size.height; });
    check(fabs(doc - 2000.0) < 2.0 && clip < 1000.0, [NSString stringWithFormat:@"one with a height scrolls in AppKit's scroll view: %.0f points in %.0f", doc, clip]);
    click(middle(button(@"Play")));
    check(says(@"last=play:tall "), @"its button works at the top");
    on(^{ NSScrollView *s = page(); [s.contentView scrollToPoint:NSMakePoint(0.0, doc - clip)]; [s reflectScrolledClipView:s.contentView]; });
    rest(0.3);
    NSRect pad = place(element(NSAccessibilityGroupRole, @"Pad"));
    check(fabs(NSMinY(pad) - 20.0) < 2.0 && drawn().height == 2000.0, [@"its last part is at the bottom of the window then: " stringByAppendingString:NSStringFromRect(pad)]);
    drag(NSMakePoint(NSMinX(pad) + 20.0, NSMidY(pad)), NSMakePoint(NSMinX(pad) + 70.0, NSMidY(pad)), 3);
    check(says(@"spot=[70,50]"), [@"and is dragged there: " stringByAppendingString:title()]);
    shot();
    testRest(@"a tall canvas at rest");
}

static void testCover(void) {
    go("stage");
    command("push");
    check(says(@"depth=1 ") && drawn().height > 300.0, [@"a pushed page has a canvas of its own: " stringByAppendingString:title()]);
    click(middle(button(@"Play")));
    check(says(@"last=play:deep "), @"with its button");
    command("pop");
    command("cover");
    rest(0.5);
    if (getenv("BK_LIST")) printf("%s", what().UTF8String);
    NSSize s = drawn();
    __block NSSize all;
    on(^{ all = window().contentView.bounds.size; });
    check(fabs(s.width - all.width) < 1.0 && s.height > all.height - 90.0, [NSString stringWithFormat:@"a cover's canvas has the window: %@ of %@", NSStringFromSize(s), NSStringFromSize(all)]);
    click(middle(button(@"Play")));
    check(says(@"last=play:cover "), @"its button works");
    NSRect scrub = place(element(NSAccessibilitySliderRole, @"Position"));
    drag(NSMakePoint(NSMinX(scrub) + scrub.size.width * 0.1, NSMidY(scrub)), NSMakePoint(NSMinX(scrub) + scrub.size.width * 0.8, NSMidY(scrub)), 6);
    check(says(@" at=80 drags=[bcccccce]"), [@"and its scrubber: " stringByAppendingString:title()]);
    shot();
    testRest(@"a cover's canvas at rest");
    __block NSButton *close;
    on(^{ close = (NSButton *)find(window().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [v.accessibilityLabel isEqualToString:@"Close"]; }); [close performClick:nil]; });
    check(close && says(@"last=closed "), @"AppKit's button closes it");
    rest(0.5);
}

// --- The inspector ---

static NSSplitViewController *split(void) {
    NSView *sv = find(window().contentView, ^BOOL(NSView *x) { return [x isKindOfClass:NSSplitView.class]; });
    id d = ((NSSplitView *)sv).delegate;
    return [d isKindOfClass:NSSplitViewController.class] ? d : nil;
}
static NSSplitViewItem *inspector(void) {
    __block NSSplitViewItem *item;
    on(^{ for (NSSplitViewItem *i in split().splitViewItems) if (i.behavior == NSSplitViewItemBehaviorInspector) item = i; });
    return item;
}
static BOOL isOpen(void) { __block BOOL yes; NSSplitViewItem *i = inspector(); on(^{ yes = i && !i.collapsed && i.viewController.view.frame.size.width > 100.0; }); return yes; }
static double thick(void) { __block double w; NSSplitViewItem *i = inspector(); on(^{ w = i.viewController.view.frame.size.width; }); return w; }
static BOOL hasToggle(void) {
    __block BOOL yes = NO;
    on(^{ for (NSToolbarItem *i in window().toolbar.items) if ([i.label isEqualToString:@"Inspector"] && i.isVisible) yes = YES; });
    return yes;
}
static void toggle(void) { on(^{ [split() toggleInspector:nil]; }); }
static void settles(void) { rest(0.9); }

static void testKept(void) {
    // Looked at before anything else happened
    check(!isOpen() && hasToggle(), @"keep_detail: closed at launch, with its button in the toolbar");
    go("tall"); settles();
    check(!isOpen() && hasToggle(), @"keep_detail: and on the next destination");
    toggle(); settles();
    check(isOpen(), @"keep_detail: the button opens it");
    go("stage"); settles();
    check(isOpen() && hasToggle(), @"keep_detail: it stays open on another destination");
    click(middle(button(@"Waveform")));
    check(says(@"last=wave "), @"the canvas in the inspector has its button");
    go("notes"); settles();
    check(!isOpen() && !hasToggle(), @"keep_detail: a destination without details has neither");
    go("tall"); settles();
    check(isOpen(), @"keep_detail: coming back from it, it is open as before");
    toggle(); settles();
    go("stage"); settles();
    check(!isOpen() && hasToggle(), @"keep_detail: closed on one, it is closed on the other");
    command("ask"); settles();
    check(isOpen(), @"keep_detail: the app can still ask for it once");
}

/// Four presses that turn the slide round each time end where they began, whenever they come.
static void testTurns(void) {
    if (!isOpen()) { toggle(); settles(); }
    on(^{ NSSplitView *v = split().splitView; [v setPosition:v.bounds.size.width - 333.0 ofDividerAtIndex:(NSInteger)split().splitViewItems.count - 2]; });
    rest(0.5);
    double saved = thick();
    check(fabs(saved - 333.0) < 2.0, [NSString stringWithFormat:@"turns: the inspector is %.0f points wide", saved]);
    const double times[][3] = {{0.1, 0.25, 0.4}, {0.24, 0.26, 0.5}};
    for (int k = 0; k < 2; k++) {
        int ok = 0;
        for (int round = 0; round < 5; round++) {
            double t0 = CACurrentMediaTime();
            toggle();
            for (int i = 0; i < 3; i++) { double wait = times[k][i] - (CACurrentMediaTime() - t0); if (wait > 0.0) rest(wait); toggle(); }
            rest(1.1);
            if (isOpen() && fabs(thick() - saved) < 1.0) { ok++; continue; }
            printf("     round %d: open %d, %.0f points\n", round, isOpen(), thick());
            if (!isOpen()) { toggle(); settles(); }
        }
        check(ok == 5, [NSString stringWithFormat:@"turns at 0, %.2f, %.2f and %.2f s: %d of 5 rounds end open and %.0f wide", times[k][0], times[k][1], times[k][2], ok, saved]);
    }
    toggle(); settles();
    check(!isOpen(), @"turns: a single press closes it as ever");
    testRest(@"the inspector at rest");
}

// --- Copying ---

/// Across the middle of a line of drawn text.
static void selectDrawn(NSString *label) {
    has(NSAccessibilityStaticTextRole, label);
    NSRect r = place(element(NSAccessibilityStaticTextRole, label));
    // Code and answers are higher than one line, which is their first
    double y = r.size.height > 40.0 ? NSMaxY(r) - 14.0 : NSMidY(r);
    drag(NSMakePoint(NSMinX(r) + 2.0, y), NSMakePoint(NSMaxX(r) + 30.0, y), 4);
}

static void testCopies(NSString *field, NSArray<NSArray<NSString *> *> *blocks) {
    for (NSArray<NSString *> *b in blocks) {
        NSString *name = b[0], *label = b[1], *want = b[2];
        NSTextView *t = area(field);
        __block NSUInteger left = 1;
        BOOL had = focus(t);
        on(^{ [t setSelectedRange:NSMakeRange(0, 5)]; });
        selectDrawn(label);
        on(^{ left = t.selectedRange.length; });
        NSString *got = copies();
        check(had && [got containsString:want] && left == 0, [NSString stringWithFormat:@"%@ with the keyboard in a text area: Cmd+C has \"%@\", and the area's own selection is gone", name, got]);
        // Back in the text area, without a click that would end the selection
        focus(t);
        got = copies();
        check([got containsString:want] && [whoTypes() containsString:@"Text"], [NSString stringWithFormat:@"%@ while the text area has the keyboard again: \"%@\"", name, got]);
        on(^{ [t setSelectedRange:NSMakeRange(0, 5)]; });
        got = copies();
        check([got isEqualToString:@"Words"], [NSString stringWithFormat:@"%@: what is selected in the area itself comes first: \"%@\"", name, got]);
        on(^{ [t setSelectedRange:NSMakeRange(0, 0)]; });

        NSView *side = sidebar();
        had = focus(side) && [whoTypes() isEqualToString:NSStringFromClass(side.class)];
        selectDrawn(label);
        got = copies();
        check(had && [got containsString:want] && [whoTypes() isEqualToString:@"BKCanvasView"], [NSString stringWithFormat:@"%@ with the keyboard in the sidebar: the page takes it, and Cmd+C has \"%@\"", name, got]);
    }
}

static void testCopying(void) {
    go("notes"); settles();
    if (getenv("BK_LIST")) printf("%s", what().UTF8String);
    testCopies(@"Draft", @[@[@"markdown", @"Markdown words", @"arkdown words to copy"], @[@"code", @"let copied", @"copied = true"], @[@"a diff", @"before the change", @"a/one.txt"]]);
    NSTextField *name = line(@"Name");
    BOOL had = focus(name);
    selectDrawn(@"Markdown words");
    NSString *got = copies();
    check(had && [got containsString:@"arkdown words to copy"], [NSString stringWithFormat:@"with the keyboard in a field of one line: \"%@\"", got]);
    shot();
    go("talk"); settles();
    if (getenv("BK_LIST")) printf("%s", what().UTF8String);
    testCopies(@"Message", @[@[@"a chat", @"Chat words", @"hat words to copy"]]);
    testRest(@"copying at rest");
}

static void run(void) {
    if (!waits(^{ return (BOOL)(window() != nil && canvas().accessibilityChildren.count > 3u); })) { check(NO, @"no window"); goto done; }
    on(^{ NSApp.appearance = window().appearance = [NSAppearance appearanceNamed:getenv("BK_DARK") ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua]; });
    rest(0.8);
    if (getenv("BK_LIST")) printf("%s", what().UTF8String);
    // BK_ONLY=player,tall runs only those. `kept` looks at how the app starts, so it is first.
    struct { const char *name; void (*run)(void); } tests[] = {
        {"kept", testKept}, {"turns", testTurns}, {"player", testPlayer}, {"tall", testTall}, {"cover", testCover}, {"copying", testCopying},
    };
    const char *only = getenv("BK_ONLY");
    for (size_t i = 0; i < sizeof tests / sizeof *tests; i++) if (!only || strstr(only, tests[i].name)) tests[i].run();
done:
    on(^{ [g_board releaseGlobally]; });
    printf("%s\n", g_bad == 0 ? "STUDIO_PASS" : "STUDIO_FAIL");
    fflush(stdout);
    _exit(g_bad ? 1 : 0);
}

__attribute__((constructor)) static void start(void) {
    post = dlsym(RTLD_MAIN_ONLY, "bk_post_user_message");
    if (!post) { printf("BAD  bk_post_user_message is not there\nSTUDIO_FAIL\n"); fflush(stdout); _exit(1); }
    takeOver();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 110 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{ printf("BAD  no end after 110 seconds\nSTUDIO_FAIL\n"); fflush(stdout); _exit(1); });
    [NSThread detachNewThreadWithBlock:^{ usleep(500000); run(); }];
}
