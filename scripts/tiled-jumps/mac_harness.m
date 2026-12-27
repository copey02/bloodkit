// Loaded into the app of scripts/test-mac-tiled-jumps.sh. The Mac half of harness.m: moves the list by a long
// way and looks at the pixels of the tiles, in every frame on the way and once more at rest. At rest the row that
// shows is also the row a click finds, and no more frames come. Without tiles only that last part is looked at.
// A window that others cover gives its tiles away, so the test window goes where the screen is free: it never comes to
// the front and moves no other window. Ends with 0 (pass), 1 (a fault) or 77 (no fault, but too little of it was seen).
#import <Cocoa/Cocoa.h>
#import <IOSurface/IOSurfaceRef.h>
#import <QuartzCore/QuartzCore.h>

static int g_frames, g_blankFrames, g_bad, g_checks, g_covered;
static _Atomic int g_ticks;
static BOOL g_tiled, g_alwaysCovered;

@interface NSView (BKCanvasView)
- (BOOL)isDisplayLinkPaused;
@end

static void collect(NSView *v, NSMutableArray *out) {
    if (v.hidden) return;
    if ([v isKindOfClass:NSScrollView.class] && ((NSScrollView *)v).documentView.frame.size.height > 1000.0 && v.frame.size.width > 200.0) [out addObject:v];
    for (NSView *s in v.subviews) collect(s, out);
}

static NSArray<NSScrollView *> *lists(void) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSWindow *w in NSApp.windows) if (w.visible) collect(w.contentView.superview, out);
    return out;
}

/// Another window, of this app or any other, lies over the whole window of this list. The app gives the tiles of such a
/// window away, and AppKit says a few frames late that the window shows again.
static BOOL covered(NSScrollView *sv) {
    static NSMapTable<NSWindow *, NSNumber *> *since;
    if (!since) since = [NSMapTable weakToStrongObjectsMapTable];
    NSWindow *w = sv.window;
    double now = CACurrentMediaTime();
    if (!(w.occlusionState & NSWindowOcclusionStateVisible)) { [since setObject:@(now) forKey:w]; return YES; }
    NSNumber *last = [since objectForKey:w];
    return last && now - last.doubleValue < 0.4;
}

enum { CELL = 20, ENOUGH = 9 }; // the screen is looked at in cells of 20 pt, and nine of them in sight are enough

/// The other windows on screen, front to back, in AppKit's coordinates. Those above the ordinary levels (the Dock, the
/// menu bar, notifications) are left out: they lie over the whole screen and are see-through.
static NSArray<NSValue *> *othersOnScreen(NSWindow *mine) {
    NSMutableArray *out = [NSMutableArray array];
    double top = NSMaxY(NSScreen.screens.firstObject.frame);
    for (NSDictionary *d in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID))) {
        int level = [d[(id)kCGWindowLayer] intValue];
        if ([d[(id)kCGWindowNumber] integerValue] == mine.windowNumber || level < 0 || level >= NSMainMenuWindowLevel - 4) continue;
        if ([d[(id)kCGWindowAlpha] doubleValue] < 0.05) continue;
        CGRect r;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)d[(id)kCGWindowBounds], &r)) continue;
        r.origin.y = top - CGRectGetMaxY(r);
        [out addObject:[NSValue valueWithRect:r]];
    }
    return out;
}

/// The cells of a window with this frame that no other window covers.
static int cellsInSight(NSRect frame, NSArray<NSValue *> *others) {
    int n = 0;
    for (NSScreen *s in NSScreen.screens) {
        NSRect r = NSIntersectionRect(frame, s.visibleFrame);
        for (double y = r.origin.y; y + CELL <= NSMaxY(r); y += CELL) {
            for (double x = r.origin.x; x + CELL <= NSMaxX(r); x += CELL) {
                NSRect cell = NSMakeRect(x, y, CELL, CELL);
                BOOL free = YES;
                for (NSValue *o in others) if (NSIntersectsRect(cell, o.rectValue)) { free = NO; break; }
                n += free;
            }
        }
    }
    return n;
}

/// The frame itself when enough of it is in sight, and else the place on any display where the most of it is. It may
/// hang over the edge of the screen: the app draws a window whole as soon as a part of it shows.
static NSRect placeInSight(NSWindow *w, NSRect frame) {
    NSArray *others = othersOnScreen(w);
    int best = cellsInSight(frame, others);
    if (best >= ENOUGH || g_alwaysCovered) return frame;
    NSRect found = frame;
    for (NSScreen *s in NSScreen.screens) {
        NSRect v = s.visibleFrame;
        for (double top = NSMaxY(v); top > v.origin.y + 100.0; top -= 40.0) {
            for (double x = v.origin.x - frame.size.width + 100.0; x < NSMaxX(v) - 60.0; x += 40.0) {
                NSRect r = NSMakeRect(x, top - frame.size.height, frame.size.width, frame.size.height);
                int n = cellsInSight(r, others);
                if (n > best) { best = n; found = r; }
            }
        }
    }
    return found;
}

/// Moves the windows whose lists are covered to where they can be seen. Waits until AppKit says that they show, or not.
static BOOL allInSight(void) {
    __block BOOL seen = NO;
    for (int k = 0; k < 30 && !seen; k++) {
        dispatch_sync(dispatch_get_main_queue(), ^{
            seen = YES;
            for (NSScrollView *sv in lists()) {
                if (!covered(sv)) continue;
                seen = NO;
                if (k % 10 != 0 || sv.window.sheetParent) continue;
                NSRect to = placeInSight(sv.window, sv.window.frame);
                if (NSEqualPoints(to.origin, sv.window.frame.origin)) continue;
                [sv.window setFrameOrigin:to.origin];
                printf("     covered: the test window moves to %.0f,%.0f\n", to.origin.x, to.origin.y);
            }
        });
        if (!seen) usleep(100000);
    }
    return seen;
}

/// For the test of this test: a window of its own right above the list's, which either covers it wherever it goes, or
/// stays where the list's window opened.
static void coverWindow(BOOL follow) {
    NSWindow *w = NSApp.windows.firstObject;
    NSRect r = follow ? w.frame : NSInsetRect(w.frame, -100.0, -100.0);
    NSWindow *lid = [[NSWindow alloc] initWithContentRect:r styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    lid.releasedWhenClosed = NO;
    lid.backgroundColor = NSColor.grayColor;
    if (!follow) { [lid orderWindow:NSWindowAbove relativeTo:w.windowNumber]; return; }
    [w addChildWindow:lid ordered:NSWindowAbove];
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResizeNotification object:w queue:nil usingBlock:^(NSNotification *n) {
        (void)n;
        [lid setFrame:w.frame display:YES];
    }];
}

typedef struct { int strips, missing, blank; } Look;

/// Cuts the list on screen into 60 pt strips (a row is 52 pt) and counts those without a tile and without text.
static Look look(NSScrollView *sv) {
    Look r = {0, 0, 0};
    NSRect vis = sv.contentView.bounds;
    double scale = sv.window.backingScaleFactor, end = fmin(NSMaxY(vis), sv.documentView.frame.size.height - 40.0);
    for (double y = vis.origin.y + 10.0; y + 60.0 <= end; y += 60.0) {
        uint32_t hist[256] = {0}, ink = 0;
        double covered = 0.0;
        for (CALayer *t in sv.documentView.layer.sublayers) {
            if (t.hidden || !t.contents || CFGetTypeID((__bridge CFTypeRef)t.contents) != IOSurfaceGetTypeID()) continue;
            double a = fmax(y, t.frame.origin.y), b = fmin(y + 60.0, CGRectGetMaxY(t.frame));
            if (b <= a || t.frame.origin.x > 1.0) continue;
            covered += b - a;
            IOSurfaceRef surf = (__bridge IOSurfaceRef)t.contents;
            IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL);
            const uint8_t *base = IOSurfaceGetBaseAddress(surf);
            size_t stride = IOSurfaceGetBytesPerRow(surf);
            int w = (int)IOSurfaceGetWidth(surf) * 6 / 10, h = (int)IOSurfaceGetHeight(surf);
            for (int yy = (int)((a - t.frame.origin.y) * scale); yy < (int)((b - t.frame.origin.y) * scale) && yy < h; yy++) {
                for (int x = (int)(20.0 * scale); x < w; x++) hist[base[(size_t)yy * stride + (size_t)x * 4u + 1u]]++;
            }
            IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
        }
        r.strips++;
        if (covered < 59.0) { r.missing++; continue; }
        int mode = 0;
        for (int i = 1; i < 256; i++) if (hist[i] > hist[mode]) mode = i;
        for (int i = 0; i < 256; i++) if (abs(i - mode) > 70) ink += hist[i];
        if (ink < 40u) r.blank++;
    }
    return r;
}

static NSView *find(NSView *v, NSString *cls) {
    if ([v isKindOfClass:NSClassFromString(cls)]) return v;
    for (NSView *s in v.subviews) {
        NSView *f = find(s, cls);
        if (f) return f;
    }
    return nil;
}

/// Counts the rows on screen that a click would miss or take for another one: it finds what the app last drew.
static int wrongRows(NSScrollView *sv) {
    NSView *canvas = find(sv.window.contentView, @"BKCanvasView");
    NSRect vis = sv.contentView.bounds;
    double rows = floor((sv.documentView.frame.size.height - 20.0) / 52.0);
    int wrong = 0;
    for (double n = ceil(fmax(0.0, vis.origin.y - 8.0) / 52.0); n < rows && 8.0 + (n + 1.0) * 52.0 <= NSMaxY(vis); n++) {
        NSPoint p = [sv.documentView convertPoint:NSMakePoint(60.0, 8.0 + n * 52.0 + 26.0) toView:nil];
        id hit = [canvas accessibilityHitTest:[sv.window convertPointToScreen:p]];
        NSString *want = [NSString stringWithFormat:@"Row number %.0f title", n];
        NSString *got = [hit respondsToSelector:NSSelectorFromString(@"bkLabel")] ? [hit valueForKey:@"bkLabel"] : nil;
        if (![got hasPrefix:want]) wrong++;
    }
    return wrong;
}

@interface TileJumpWatcher : NSObject
@end
@implementation TileJumpWatcher
- (void)frame:(CADisplayLink *)l {
    (void)l;
    g_ticks++;
    if (!g_tiled) return;
    BOOL bad = NO;
    for (NSScrollView *sv in lists()) { if (covered(sv)) continue; Look r = look(sv); if (r.missing + r.blank > 0) bad = YES; }
    g_frames++;
    if (bad) g_blankFrames++;
}
@end

static void onMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }

static void check(const char *name) {
    int before = g_ticks;
    rest(0.5);
    // Half a second of an app that runs: on a busy Mac it may have stood still for most of it.
    for (int k = 0; k < 30 && g_ticks - before < 25; k++) rest(0.1);
    // Shown again, a window gets new tiles: they are looked at, but they no longer say what the last move did.
    __block BOOL unseen = NO;
    onMain(^{ for (NSScrollView *sv in lists()) if (covered(sv)) unseen = YES; });
    if (unseen && allInSight()) rest(0.5);
    onMain(^{
        NSArray *ls = lists();
        if (ls.count == 0) { g_bad++; printf("BAD  %s: no list on screen\n", name); }
        for (NSScrollView *sv in ls) {
            Look r = look(sv);
            BOOL hidden = covered(sv);
            g_checks++;
            if (hidden || unseen) g_covered++;
            if (!g_tiled || hidden) r.missing = r.blank = 0;
            BOOL awake = ![find(sv.window.contentView, @"BKCanvasView") isDisplayLinkPaused];
            int wrong = wrongRows(sv);
            // Two frames: the window server may still show a list that a search has just replaced.
            BOOL ok = r.strips > 0 && r.missing + r.blank + wrong == 0 && !awake && g_blankFrames <= 2;
            if (!ok) g_bad++;
            printf("%s %s: offset=%.0f strips=%d no_tile=%d no_text=%d wrong_rows=%d%s%s frames_blank_on_the_way=%d/%d\n", ok ? "ok  " : "BAD ", name,
                   sv.contentView.bounds.origin.y, r.strips, r.missing, r.blank, wrong, awake ? " still_drawing" : "", hidden ? " covered" : unseen ? " was_covered" : "", g_blankFrames, g_frames);
        }
        g_frames = g_blankFrames = 0;
        fflush(stdout);
    });
}

static void jump(double y, BOOL animated) {
    onMain(^{
        NSScrollView *sv = lists().firstObject;
        if (animated) {
            [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
                c.duration = 0.5;
                [sv.contentView.animator setBoundsOrigin:NSMakePoint(0, y)];
            }];
        } else {
            [sv.contentView scrollToPoint:NSMakePoint(0, y)];
            [sv reflectScrolledClipView:sv.contentView];
        }
    });
}

static void search(NSString *text) {
    onMain(^{
        for (NSToolbarItem *t in NSApp.windows.firstObject.toolbar.items) {
            if (![t isKindOfClass:NSSearchToolbarItem.class]) continue;
            NSSearchField *f = ((NSSearchToolbarItem *)t).searchField;
            f.stringValue = text;
            [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:f];
            if (f.action) [f sendAction:f.action to:f.target];
            return;
        }
        g_bad++;
        printf("BAD  no search field\n");
    });
}

/// Presses the toolbar button with this label.
static void press(NSString *label) {
    onMain(^{
        for (NSToolbarItem *t in NSApp.windows.firstObject.toolbar.items) {
            if (![t.label isEqualToString:label] && ![t.toolTip isEqualToString:label]) continue;
            if (t.action) [NSApp sendAction:t.action to:t.target from:t];
            else if ([t.view isKindOfClass:NSControl.class]) [(NSControl *)t.view performClick:nil];
            return;
        }
        g_bad++;
        printf("BAD  no %s button\n", label.UTF8String);
    });
}

/// Picks a command from the menu bar.
static void menu(NSString *title) {
    onMain(^{
        for (NSMenuItem *m in NSApp.mainMenu.itemArray) {
            NSInteger i = [m.submenu indexOfItemWithTitle:title];
            if (i >= 0) { [m.submenu performActionForItemAtIndex:i]; return; }
        }
        g_bad++;
        printf("BAD  no %s command\n", title.UTF8String);
    });
}

/// Picks a row of the sidebar.
static void page(NSInteger row) {
    onMain(^{
        NSOutlineView *o = (NSOutlineView *)find(NSApp.windows.firstObject.contentView, @"NSOutlineView");
        NSInteger first = [o parentForItem:[o itemAtRow:0]] || ![o isExpandable:[o itemAtRow:0]] ? 0 : 1; // under a heading
        [o selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)(first + row)] byExtendingSelection:NO];
    });
}

static void wheelStep(NSScrollView *sv, int32_t lines) {
    CGEventRef cg = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 1, lines);
    if (!cg) return;
    NSEvent *ev = [NSEvent eventWithCGEvent:cg];
    CFRelease(cg);
    if (ev) [sv scrollWheel:ev];
}

static void countTiles(NSScrollView *sv, int *outLayers, int *outFree) {
    int layers = 0, freeN = 0;
    for (CALayer *t in sv.documentView.layer.sublayers) {
        if (!t.hidden && t.contents && CFGetTypeID((__bridge CFTypeRef)t.contents) == IOSurfaceGetTypeID()) layers++;
    }
    NSView *canvas = find(sv.window.contentView, @"BKCanvasView");
    NSDictionary *scrolls = [canvas valueForKey:@"_hostedScrolls"];
    for (id entry in scrolls.allValues) {
        if ([entry valueForKey:@"scrollView"] == sv) {
            id pool = [entry valueForKey:@"tilePool"];
            if (pool) {
                NSArray *fp = [pool valueForKey:@"_freePool"];
                freeN = (int)fp.count;
            }
            break;
        }
    }
    if (outLayers) *outLayers = layers;
    if (outFree) *outFree = freeN;
}

static BOOL listCovered(void) {
    __block BOOL c = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{ NSScrollView *sv = lists().firstObject; c = sv && covered(sv); });
    return c;
}

/// A covered window has no tiles to free, so nothing is said about it.
static void judgeTrim(const char *after, BOOL ok, BOOL hidden, int layers0, int free0, int layers1, int free1) {
    g_checks++;
    if (hidden) g_covered++;
    else if (!ok) g_bad++;
    printf("%s idle trim after %s: tiles %d+%d -> %d+%d%s\n", ok || hidden ? "ok  " : "BAD ", after, layers0, free0, layers1, free1, hidden ? " covered" : "");
    fflush(stdout);
}

static void resize(double w, double h) {
    onMain(^{
        NSWindow *win = NSApp.windows.firstObject;
        NSRect f = win.frame;
        f.size = NSMakeSize(w, h);
        [win setFrame:placeInSight(win, f) display:YES];
    });
}

/// Prints the result and ends the app. Found faults count however little was seen.
static void end(const char *unseen) {
    if (g_bad) printf("TILE_JUMPS_FAIL\n");
    else if (unseen) printf("TILE_JUMPS_SKIPPED %s\n", unseen);
    else printf("TILE_JUMPS_PASS\n");
    fflush(stdout);
    _exit(g_bad ? 1 : unseen ? 77 : 0);
}

static void run(void) {
    g_tiled = getenv("BK_TILED_SCROLL") && atoi(getenv("BK_TILED_SCROLL"));
    const char *cover = getenv("BK_TILE_JUMPS_COVER"); // follows, stays
    g_alwaysCovered = cover && strcmp(cover, "follows") == 0;
    rest(2.0);
    if (cover) { onMain(^{ coverWindow(g_alwaysCovered); }); rest(0.5); }
    if (!allInSight() && !g_alwaysCovered) end("no part of the screen is free for the test window");
    __block CADisplayLink *link;
    onMain(^{
        link = [NSApp.windows.firstObject displayLinkWithTarget:[TileJumpWatcher new] selector:@selector(frame:)];
        [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    });
    check("launch");
    jump(2600000.0, NO); check("jump over 50,000 rows");
    jump(0.0, NO); check("jump to the top");
    jump(5199000.0, NO); check("jump to the end");
    jump(0.0, YES); rest(0.6); check("animated scroll to the top");
    for (int k = 0; k < 40; k++) { jump((double)((k * 7919 * 331) % 5190000), NO); rest(0.009); }
    check("40 moves of the scroll bar");
    for (double y = 1000000.0, v = 300.0; v > 1.0; v *= 0.95) { y += v; jump(y, NO); rest(0.008); }
    check("hard flick");
    jump(3000000.0, NO); rest(0.3); search(@"abc"); check("search shortens the list far down");
    search(@""); check("search cleared");
    jump(3000000.0, NO); rest(0.3); search(@"nothing"); rest(0.6); search(@"abc"); check("no rows, then a few, from far down");
    search(@""); rest(0.5); jump(2000000.0, NO); rest(0.3); press(@"Top"); rest(0.8); check("the app scrolls to the top");
    onMain(^{
        double y = lists().firstObject.contentView.bounds.origin.y;
        if (y > 1.0) { g_bad++; printf("BAD  the list did not reach the top (offset %.0f)\n", y); }
    });
    jump(3000000.0, NO); rest(0.2); resize(800.0, 900.0); check("resized far down");
    resize(1200.0, 600.0); check("resized back");
    jump(2000000.0, NO); rest(0.3); jump(2000400.0, YES); rest(0.6); search(@"abc"); check("search after an animated scroll");
    search(@""); rest(0.3); jump(2000000.0, NO); rest(0.3); page(1); check("another page");
    page(0); check("back on the page, far down");
    page(1); rest(0.3); menu(@"Fewer"); rest(0.3); page(0); check("back on a page that got shorter");
    menu(@"Fewer"); rest(0.3); jump(2000000.0, NO); rest(0.3); menu(@"Fewer"); check("shorter far down");
    menu(@"Fewer"); rest(0.3); jump(2000000.0, NO); rest(0.3); menu(@"Sheet"); rest(0.4); menu(@"Fewer"); rest(0.4); menu(@"Sheet");
    check("shorter under a sheet");
    menu(@"Fewer"); rest(0.3); jump(2000000.0, NO); rest(0.3);
    onMain(^{ [NSApp.windows.firstObject orderOut:nil]; }); rest(0.6); menu(@"Fewer"); rest(0.3);
    onMain(^{ [NSApp.windows.firstObject orderFront:nil]; }); rest(0.6); check("shorter while hidden");
    menu(@"Fewer"); rest(0.3); jump(2000000.0, NO); rest(0.3); menu(@"New Window"); rest(0.8); menu(@"Fewer"); check("shorter from another window");
    menu(@"Fewer"); rest(0.3); jump(5199000.0, NO); rest(0.3); resize(1200.0, 900.0); check("taller at the end");
    menu(@"Fewer"); rest(0.3); jump(5199000.0, NO); rest(0.3); resize(1200.0, 600.0); rest(0.3); resize(1200.0, 1000.0); check("40 rows, taller at the end");
    resize(1200.0, 600.0); menu(@"Fewer"); rest(0.3); jump(2000000.0, NO); rest(0.3);
    // Wheel scroll without DidEndLiveScroll -> wait for idle trim -> verify tile count fell -> scroll & jump with 0 bad.
    if (g_tiled) {
        for (int k = 0; k < 12; k++) {
            onMain(^{ NSScrollView *sv = lists().firstObject; if (sv) wheelStep(sv, -8); });
            rest(0.03);
        }
        __block int beforeLayers = 0, beforeFree = 0, afterLayers = 0, afterFree = 0;
        onMain(^{ NSScrollView *sv = lists().firstObject; if (sv) countTiles(sv, &beforeLayers, &beforeFree); });
        BOOL hid0 = listCovered();
        rest(0.75);
        onMain(^{ NSScrollView *sv = lists().firstObject; if (sv) countTiles(sv, &afterLayers, &afterFree); });
        int beforeTot = beforeLayers + beforeFree, afterTot = afterLayers + afterFree;
        BOOL trimmed = (afterTot < beforeTot) && (afterFree == 0);
        judgeTrim("wheel", trimmed, hid0 || listCovered(), beforeLayers, beforeFree, afterLayers, afterFree);
        fflush(stdout);
        // First wheel scroll after trim, then long jump: must show 0 blank frames!
        onMain(^{ g_frames = g_blankFrames = 0; });
        for (int k = 0; k < 6; k++) {
            onMain(^{ NSScrollView *sv = lists().firstObject; if (sv) wheelStep(sv, -8); });
            rest(0.03);
        }
        check("wheel scroll after idle trim");
        jump(3500000.0, NO);
        check("jump after idle trim");
        // Shrink window smaller -> wait for idle trim -> tile count must fall further!
        resize(1200.0, 900.0); rest(0.75);
        __block int tallLayers = 0, tallFree = 0, shortLayers = 0, shortFree = 0;
        onMain(^{ NSScrollView *sv = lists().firstObject; if (sv) countTiles(sv, &tallLayers, &tallFree); });
        hid0 = listCovered();
        resize(1200.0, 380.0); rest(0.75);
        onMain(^{ NSScrollView *sv = lists().firstObject; if (sv) countTiles(sv, &shortLayers, &shortFree); });
        BOOL shrinkTrimmed = (shortLayers < tallLayers) && (shortFree == 0);
        judgeTrim("shrink", shrinkTrimmed, hid0 || listCovered(), tallLayers, tallFree, shortLayers, shortFree);
        fflush(stdout);
        resize(1200.0, 600.0); rest(0.3);
    }
    onMain(^{ [NSApp.windows.firstObject orderOut:nil]; }); rest(1.5);
    // Only at rest: a hidden window gives its tiles away, and AppKit says a few frames late that it shows again.
    onMain(^{ [NSApp.windows.firstObject orderFront:nil]; }); rest(0.6); onMain(^{ g_blankFrames = 0; }); check("hidden and back");
    onMain(^{ [link invalidate]; });
    // A covered window has no tiles and stands still, so a run that was covered too often proves nothing.
    char why[100];
    snprintf(why, sizeof why, "covered by other windows in %d of %d checks", g_covered, g_checks);
    if (g_covered > 0) printf("     %s\n", why);
    end(g_covered * 4 > g_checks ? why : NULL);
}

__attribute__((constructor)) static void start(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ run(); });
}
