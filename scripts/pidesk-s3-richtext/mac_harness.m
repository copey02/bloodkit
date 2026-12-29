// Loaded into the app of scripts/test-pidesk-s3-richtext.sh on the Mac. Drags over the text, clicks and sends commands, and
// looks at what AppKit, the services, VoiceOver and the screen get. The app stays in the background, the clipboard is one of
// the test's own, and no link leaves the app.
#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <stdatomic.h>

static int g_bad, g_shot;
static _Atomic int g_frames, g_commands;
static NSPasteboard *g_board;
static NSMutableArray<NSURL *> *g_opened;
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
    g_opened = [NSMutableArray array];
    g_board = [NSPasteboard pasteboardWithUniqueName];
    swap(object_getClass(NSPasteboard.class), @selector(generalPasteboard), ^id(id me) { (void)me; return g_board; });
    swap(NSWorkspace.class, @selector(openURL:), ^BOOL(id me, NSURL *u) { (void)me; [g_opened addObject:u]; return YES; });
    SEL next = @selector(nextDrawable);
    id<CAMetalDrawable> (*was)(id, SEL) = (void *)class_getMethodImplementation(CAMetalLayer.class, next);
    swap(CAMetalLayer.class, next, ^id(CAMetalLayer *me) {
        atomic_fetch_add(&g_frames, 1);
        return was(me, next);
    });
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
static NSView *find(NSView *v, NSString *cls) {
    if (v.hidden) return nil;
    if ([NSStringFromClass(v.class) isEqualToString:cls]) return v;
    for (NSView *k in v.subviews) { NSView *f = find(k, cls); if (f) return f; }
    return nil;
}
static NSView<NSServicesMenuRequestor> *canvas(void) { return (id)find(window().contentView, @"BKCanvasView"); }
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
/// What VoiceOver has with this role and label. Its frame is where it is on screen.
static id element(NSAccessibilityRole role, NSString *label) {
    __block id found = nil;
    on(^{ for (id e in canvas().accessibilityChildren) if ([[e accessibilityRole] isEqualToString:role] && [[e accessibilityLabel] containsString:label]) { found = e; break; } });
    return found;
}
/// The element's place in its window.
static NSRect place(id e) { __block NSRect r = NSZeroRect; if (e) on(^{ r = [window() convertRectFromScreen:[e accessibilityFrame]]; }); return r; }
static NSRect text(NSString *label) { return place(element(NSAccessibilityStaticTextRole, label)); }
static NSString *what(void) {
    NSMutableString *s = [NSMutableString string];
    on(^{ for (id e in canvas().accessibilityChildren) [s appendFormat:@"%@ \"%@\" %@\n", [e accessibilityRole], [e accessibilityLabel], NSStringFromRect([e accessibilityFrame])]; });
    return s;
}
static NSPoint topLeft(NSRect r) { return NSMakePoint(NSMinX(r) + 2.0, NSMaxY(r) - 8.0); }
static NSPoint lowRight(NSRect r) { return NSMakePoint(NSMaxX(r) - 2.0, NSMinY(r) + 4.0); }
static NSPoint middle(NSRect r) { return NSMakePoint(NSMidX(r), NSMidY(r)); }

// --- The mouse ---

static NSEvent *event(NSEventType type, NSPoint p, NSInteger clicks) {
    return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                          windowNumber:window().windowNumber context:nil eventNumber:0 clickCount:clicks pressure:1.0f];
}
/// To the view that is there: the window itself would keep the first click, as its app isn't in front.
static void mouse(NSEventType type, NSPoint p, NSInteger clicks) {
    static NSView *held;
    on(^{
        NSEvent *e = event(type, p, clicks);
        if (type == NSEventTypeLeftMouseDown) { held = [window().contentView.superview hitTest:p]; [held mouseDown:e]; }
        else if (type == NSEventTypeLeftMouseDragged) [held mouseDragged:e];
        else [held mouseUp:e];
    });
    rest(0.06);
}
static void click(NSPoint p, int times) {
    for (int i = 1; i <= times; i++) { mouse(NSEventTypeLeftMouseDown, p, i); mouse(NSEventTypeLeftMouseUp, p, i); }
    rest(0.1);
}
static void drag(NSPoint from, NSPoint to) {
    mouse(NSEventTypeLeftMouseDown, from, 1);
    for (int i = 1; i <= 4; i++) mouse(NSEventTypeLeftMouseDragged, NSMakePoint(from.x + (to.x - from.x) * i / 4.0, from.y + (to.y - from.y) * i / 4.0), 1);
    mouse(NSEventTypeLeftMouseUp, to, 1);
    rest(0.1);
}

// --- What is selected ---

/// The text a service gets, as AppKit asks for it, or nil when there is none.
static NSString *served(void) {
    __block NSString *s = nil;
    on(^{
        id<NSServicesMenuRequestor> r = [canvas() validRequestorForSendType:NSPasteboardTypeString returnType:nil];
        NSPasteboard *pb = [NSPasteboard pasteboardWithUniqueName];
        if (r && [r writeSelectionToPasteboard:pb types:@[NSPasteboardTypeString]]) s = [pb stringForType:NSPasteboardTypeString];
        [pb releaseGlobally];
    });
    return s;
}
static NSMenuItem *menuItem(NSMenu *m, SEL action) {
    for (NSMenuItem *i in m.itemArray) {
        if (i.action == action) return i;
        NSMenuItem *f = menuItem(i.submenu, action);
        if (f) return f;
    }
    return nil;
}
/// Chooses an item of the Edit menu, as Cmd+C and Cmd+A do. Returns whether it is on.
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

/// The items of the menu that a right click opens.
static NSMenu *menuAt(NSPoint p) {
    __block NSMenu *m;
    on(^{ m = [canvas() menuForEvent:event(NSEventTypeRightMouseDown, p, 1)]; });
    return m;
}
static NSString *titles(NSMenu *m) { return [[m.itemArray valueForKey:@"title"] componentsJoinedByString:@"|"]; }
static void pick(NSMenu *m, NSString *name) {
    on(^{
        NSInteger i = [m indexOfItemWithTitle:name];
        if (i >= 0) [m performActionForItemAtIndex:i];
    });
    rest(0.15);
}

// --- The picture ---

/// The colour in the first line of a block, between two of its letters' tops: the card's, or that of the selection.
typedef struct { int r, g, b; } Ink;
static uint8_t *g_px;
static size_t g_w, g_h;
static Ink ink(NSRect block) {
    size_t scale = g_w > 1500 ? 2 : 1, x = (size_t)(NSMinX(block) + 1.0) * scale, y = g_h - (size_t)(NSMaxY(block) - 2.0) * scale;
    if (!g_px || x >= g_w || y >= g_h) return (Ink){-1, -1, -1};
    const uint8_t *p = g_px + (y * g_w + x) * 4;
    return (Ink){p[0], p[1], p[2]};
}
static BOOL differ(Ink a, Ink b) { return a.r >= 0 && b.r >= 0 && abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b) > 24; }

typedef struct { int marked, strong; } Marks;
/// How many pixels of the window have the colour of a match, and how many that of the active one. BK_SHOT=/path/name keeps
/// the pictures.
static Marks marks(void) {
    static CGImageRef (*picture)(CGRect, uint32_t, uint32_t, uint32_t);
    if (!picture) picture = (CGImageRef (*)(CGRect, uint32_t, uint32_t, uint32_t))dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    __block Marks n = {0, 0};
    rest(0.4);
    on(^{
        CGImageRef img = picture ? picture(CGRectNull, 1u << 3, (uint32_t)window().windowNumber, 1u) : NULL; // this window alone
        if (!img) return;
        if (getenv("BK_SHOT")) [[[[NSBitmapImageRep alloc] initWithCGImage:img] representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
            writeToFile:[NSString stringWithFormat:@"%s-%d.png", getenv("BK_SHOT"), ++g_shot] atomically:YES];
        size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
        uint8_t *px = calloc(w * h, 4);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef c = CGBitmapContextCreate(px, w, h, 8, w * 4, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        CGContextDrawImage(c, CGRectMake(0, 0, w, h), img);
        for (size_t i = 0; i < w * h; i++) {
            int r = px[i * 4], g = px[i * 4 + 1], b = px[i * 4 + 2];
            if (r > 200 && g > 130 && r - b > 70 && g - b > 40) { n.marked++; if (r - b > 140) n.strong++; }
        }
        CGContextRelease(c);
        CGColorSpaceRelease(cs);
        CGImageRelease(img);
        free(g_px);
        g_px = px;
        g_w = w;
        g_h = h;
    });
    return n;
}

// --- The tests ---

static void testSelection(void) {
    NSRect own = text(@"Hello brave"), code = text(@"print(total)");
    check(own.size.height > 20.0 && code.size.height > 20.0, [NSString stringWithFormat:@"VoiceOver reads the blocks: %@ %@", NSStringFromRect(own), NSStringFromRect(code)]);
    check(served() == nil && !choose(@selector(copy:)), @"nothing selected: no service, and Edit > Copy is off");
    NSRect web = text(@"See the web");
    (void)marks();
    Ink plain[2] = {ink(own), ink(web)};
    NSPoint end = lowRight(own);
    drag(topLeft(own), end);
    check([served() isEqualToString:@"Hello brave own link again\n\nSecond paragraph here"], [@"a drag through two paragraphs, for the services: " stringByAppendingString:served() ?: @"nothing"]);
    drag(topLeft(own), lowRight(code));
    NSString *across = served() ?: @"nothing";
    check([across hasPrefix:@"Hello brave own link again\n\nSecond paragraph here\n\nSee the web page\n\n"] && [across hasSuffix:@"let total = 1\nprint(total)"],
          [@"a drag through three blocks: " stringByAppendingString:across]);
    (void)marks();
    check(differ(plain[0], ink(own)) && differ(plain[1], ink(web)), [NSString stringWithFormat:@"it shows in each of them: %d and %d on screen, before %d and %d", ink(own).g, ink(web).g, plain[0].g, plain[1].g]);
    clearBoard();
    check(choose(@selector(copy:)) && [board() isEqualToString:across], @"Edit > Copy has the same text");
    check([title() containsString:@"last=start"], @"none of it is a click for the app");
    click(topLeft(own), 2);
    check([served() isEqualToString:@"Hello"], [@"two clicks take a word: " stringByAppendingString:served() ?: @"nothing"]);
    click(topLeft(own), 3);
    check([served() hasPrefix:@"Hello brave own link again"] && ![served() containsString:@"Second"], [@"three take the paragraph: " stringByAppendingString:served() ?: @"nothing"]);
    check(choose(@selector(selectAll:)) && [served() hasPrefix:@"Hello brave"] && [served() hasSuffix:@"The needle is here, a second needle too"],
          @"Edit > Select All takes all blocks of the page, also those out of sight");
    __block NSUInteger before;
    on(^{ before = [canvas() validRequestorForSendType:NSPasteboardTypeString returnType:NSPasteboardTypeString] != nil; });
    check(before == 0, @"no service may replace the text");
    click(topLeft(own), 1);
    check(served() == nil && !choose(@selector(copy:)), @"a click elsewhere ends it, for AppKit as well");
}

static void testLinks(void) {
    id own = element(NSAccessibilityLinkRole, @"own link"), web = element(NSAccessibilityLinkRole, @"the web");
    check(own && web, @"VoiceOver has both links as links");
    click(middle(place(own)), 1);
    check(says(@"last=link:app://one"), [@"a click on the app's link goes to the app: " stringByAppendingString:title()]);
    NSString *before = title();
    click(middle(place(web)), 1);
    __block NSString *url;
    on(^{ url = g_opened.firstObject.absoluteString; });
    check([url isEqualToString:@"https://example.com/x"] && [title() isEqualToString:before], [@"any other opens in the browser: " stringByAppendingString:url ?: @"nothing"]);
    on(^{ [web accessibilityPerformPress]; });
    check(waits(^{ return (BOOL)(g_opened.count == 2u); }), @"VoiceOver's press opens it too");
    // The menu
    NSMenu *m = menuAt(middle(place(web)));
    check([titles(m) containsString:@"Copy Link"] && [titles(m) containsString:@"Open Link"], [@"the menu of a link: " stringByAppendingString:titles(m) ?: @"none"]);
    clearBoard();
    pick(m, @"Copy Link");
    check([board() isEqualToString:@"https://example.com/x"], [@"Copy Link: " stringByAppendingString:board()]);
    NSRect r = text(@"Hello brave");
    m = menuAt(topLeft(r));
    check([titles(m) containsString:@"Copy"] && ![titles(m) containsString:@"Link"] && [served() isEqualToString:@"Hello"], [@"a right click on text takes the word: " stringByAppendingString:titles(m) ?: @"none"]);
    clearBoard();
    pick(m, @"Copy");
    check([board() isEqualToString:@"Hello"], [@"Copy in the menu: " stringByAppendingString:board()]);
    click(topLeft(r), 1);
}

static void testButtons(void) {
    id copy = element(NSAccessibilityButtonRole, @"Copy code");
    check(copy != nil, @"VoiceOver has the Copy button without the pointer over it");
    clearBoard();
    click(middle(place(copy)), 1);
    check([board() isEqualToString:@"let total = 1\nprint(total)"], [@"it copies the code: " stringByAppendingString:board()]);
    check(waits(^BOOL { for (id e in canvas().accessibilityChildren) if ([[e accessibilityLabel] isEqualToString:@"Copy code"]) return [[e accessibilityValue] isEqual:@"Copied"]; return NO; }), @"and says so");
    check(waits(^BOOL { for (id e in canvas().accessibilityChildren) if ([[e accessibilityLabel] isEqualToString:@"Copy code"]) return ![[e accessibilityValue] isEqual:@"Copied"]; return NO; }), @"for a moment");
    id head = element(NSAccessibilityButtonRole, @"src/f.txt, 2 added, 1 removed");
    check(head != nil, @"VoiceOver has the header of the diff with its counts");
    double open = NSMinY(text(@"Step"));
    click(middle(place(head)), 1);
    check(says(@"open=false"), @"a click closes the diff");
    double closed = NSMinY(text(@"Step"));
    check(closed > open + 40.0, [NSString stringWithFormat:@"what is under it moves up by %.0f points", closed - open]);
    head = element(NSAccessibilityButtonRole, @"src/f.txt");
    on(^{ [head accessibilityPerformPress]; });
    check(says(@"open=true"), @"VoiceOver's press opens it");
}

static double scrolled(void) {
    __block double y = 0.0;
    on(^{
        NSMutableArray<NSView *> *todo = [NSMutableArray arrayWithObject:window().contentView];
        for (NSUInteger i = 0; i < todo.count; i++) {
            if ([todo[i] isKindOfClass:NSScrollView.class]) y = MAX(y, ((NSScrollView *)todo[i]).contentView.bounds.origin.y);
            [todo addObjectsFromArray:todo[i].subviews];
        }
    });
    return y;
}
static void testFind(void) {
    Marks none = marks();
    command("find:total");
    check(says(@"find=1 of 2 "), [@"the matches are counted: " stringByAppendingString:title()]);
    Marks two = marks();
    check(two.marked > none.marked + 200 && two.strong > none.strong + 80, [NSString stringWithFormat:@"both are marked on screen, one stronger: %d and %d pixels, before %d and %d", two.marked, two.strong, none.marked, none.strong]);
    command("next");
    check(says(@"find=2 of 2 "), @"the next one");
    command("next");
    check(says(@"find=1 of 2 "), @"and round to the first");
    command("prev");
    check(says(@"find=2 of 2 "), @"back round to the last");
    double at = scrolled();
    command("find:NEEDLE");
    check(says(@"find=1 of 2 ") && waits(^{ return YES; }), @"in any case");
    rest(1.0);
    check(at < 50.0 && scrolled() > at + 400.0, [NSString stringWithFormat:@"the page goes to a match out of sight: from %.0f to %.0f", at, scrolled()]);
    Marks end = marks();
    check(end.strong > none.strong + 80, [NSString stringWithFormat:@"where it is marked: %d", end.strong]);
    command("clear");
    Marks after = marks();
    check(after.marked < 50, [NSString stringWithFormat:@"no mark is left: %d", after.marked]);
}

/// Neither a frame nor work for the GPU once nothing changes.
static void testRest(NSString *when) {
    int frames = 0, commands = 0;
    for (int i = 0; i < 100; i++) {
        frames = g_frames; commands = g_commands;
        rest(0.5);
        if (frames == g_frames && commands == g_commands) break;
    }
    rest(3.0);
    check(g_frames > 0 && frames == g_frames && commands == g_commands, [NSString stringWithFormat:@"%@: %d frames and %d command buffers in 3 seconds", when, g_frames - frames, g_commands - commands]);
}

static void run(void) {
    if (!waits(^{ return (BOOL)(window() != nil && canvas().accessibilityChildren.count > 4u); })) { check(NO, @"no window"); goto done; }
    // The colours below are those of the light look
    on(^{ NSApp.appearance = window().appearance = [NSAppearance appearanceNamed:getenv("BK_DARK") ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua]; });
    rest(0.5);
    if (getenv("BK_LIST")) printf("%s", what().UTF8String);
    testSelection();
    testRest(@"at rest after a selection");
    testLinks();
    testButtons();
    testRest(@"at rest after the checkmark");
    command("stream");
    check(element(NSAccessibilityStaticTextRole, @"Now bo") && !element(NSAccessibilityStaticTextRole, @"**"), @"text that streams in shows no marks");
    command("stream");
    check(element(NSAccessibilityStaticTextRole, @"Now bold and co") && !element(NSAccessibilityStaticTextRole, @"`"), @"nor does the next piece");
    command("stream");
    check(element(NSAccessibilityStaticTextRole, @"Now bold and code is done."), @"and ends as the plain text");
    testFind();
    testRest(@"at rest at the end");
done:
    on(^{ [g_board releaseGlobally]; });
    printf("%s\n", g_bad == 0 ? "RICHTEXT_PASS" : "RICHTEXT_FAIL");
    fflush(stdout);
    _exit(g_bad ? 1 : 0);
}

__attribute__((constructor)) static void start(void) {
    post = dlsym(RTLD_MAIN_ONLY, "bk_post_user_message");
    if (!post) { printf("BAD  bk_post_user_message is not there\nRICHTEXT_FAIL\n"); fflush(stdout); _exit(1); }
    takeOver();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{ printf("BAD  no end after 80 seconds\nRICHTEXT_FAIL\n"); fflush(stdout); _exit(1); });
    [NSThread detachNewThreadWithBlock:^{ usleep(500000); run(); }];
}
