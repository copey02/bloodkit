// Loaded into an app by scripts/look-mac.sh. Puts the app's window through poses and writes a picture of each. The window
// stays behind the others and never becomes active, and an app may take pictures of its own windows without a permission.
//
// BK_LOOK_DIR=DIR             where the pictures go, as <name>.png
// BK_LOOK_POSES="NAME:light|dark:WxH[@main|@sheet|@popover] ..."
//                             @sheet is the window's sheet or alert, @popover what is open beside it. Both have a size of
//                             their own: WxH is the window's below them.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <dlfcn.h>

@interface NSView (BKCanvasView)
- (BOOL)isDisplayLinkPaused;
- (double)bkLastPresentTime;
- (void)requestDisplayLinkWake:(BOOL)immediate;
@end

typedef CGImageRef (*TakePicture)(CGRect, uint32_t, uint32_t, uint32_t);

static BOOL g_was_active;
static NSHashTable<NSPopover *> *g_openingPopovers;
static char kPresented;                             // of a canvas: when it showed a frame last
static const double REFRESH = 1.0 / 60.0;
static const double QUIET = 0.04, QUIET_FIRST = 0.15; // without a frame; when the app starts it may still read its data

static void stop(int code, NSString *why) {
    if (why) fprintf(stderr, "bk look: %s\n", why.UTF8String);
    fflush(NULL);
    _exit(code);
}

static void onMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }

static NSView *canvasIn(NSView *v) {
    if ([v isKindOfClass:NSClassFromString(@"BKCanvasView")]) return v;
    for (NSView *s in v.subviews) {
        NSView *found = canvasIn(s);
        if (found) return found;
    }
    return nil;
}

static NSWindow *appWindow(void) {
    for (NSWindow *w in NSApp.windows) if (w.visible && !w.sheetParent && !w.parentWindow && canvasIn(w.contentView)) return w;
    return nil;
}

/// The window of what a pose names, or nil as long as it isn't open.
static NSWindow *surface(NSWindow *win, NSString *name) {
    if ([name isEqual:@"main"]) return win;
    NSWindow *sheet = win.attachedSheet.visible ? win.attachedSheet : nil;
    if ([name isEqual:@"sheet"]) return sheet;
    for (NSWindow *owner in sheet ? @[ sheet, win ] : @[ win ])
        for (NSWindow *w in owner.childWindows.reverseObjectEnumerator) if (w.visible && !w.sheetParent && canvasIn(w.contentView)) return w;
    return nil;
}

/// A sheet and a popover are drawn by their window's canvas, whose `bkLastPresentTime` counts all three as one. So each canvas
/// notes its own frames here.
static void notePresents(void) {
    Class canvas = NSClassFromString(@"BKCanvasView");
    SEL sel = NSSelectorFromString(@"notePresent:");
    Method m = class_getInstanceMethod(canvas, sel);
    if (!m) return;
    void (*was)(id, SEL, BOOL) = (void (*)(id, SEL, BOOL))method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^(NSView *me, BOOL shown) {
        was(me, sel, shown);
        if (shown) objc_setAssociatedObject(me, &kPresented, @(CACurrentMediaTime()), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }));
}

static double presented(NSView *canvas) {
    NSNumber *own = objc_getAssociatedObject(canvas, &kPresented);
    return own ? own.doubleValue : canvas.bkLastPresentTime;
}

static NSBitmapImageRep *picture(NSWindow *w, TakePicture take) {
    CGImageRef img = NULL;
    CGImageRef (*several)(CGRect, CFArrayRef, uint32_t) = (CGImageRef (*)(CGRect, CFArrayRef, uint32_t))dlsym(RTLD_DEFAULT, "CGWindowListCreateImageFromArray");
    if (w.parentWindow && !w.sheetParent && several) {
        // The glass of a popover shows what is behind it, so its window goes in the picture too
        const void *ids[8];
        CFIndex n = 0;
        for (NSWindow *v = w; v && n < 8; v = v.parentWindow ?: v.sheetParent) ids[n++] = (const void *)(uintptr_t)v.windowNumber;
        CGRect r = NSRectToCGRect(w.frame);
        r.origin.y = NSMaxY(NSScreen.screens.firstObject.frame) - NSMaxY(w.frame);
        CFArrayRef list = CFArrayCreate(NULL, ids, n, NULL);
        img = several(r, list, 1u);
        CFRelease(list);
    } else {
        img = take(CGRectNull, 1u << 3, (uint32_t)w.windowNumber, 1u);  // this window alone, without its shadow
    }
    if (!img) return nil;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
    CGImageRelease(img);
    return rep;
}

static BOOL same(NSBitmapImageRep *a, NSBitmapImageRep *b) {
    return a && b && a.pixelsWide == b.pixelsWide && a.pixelsHigh == b.pixelsHigh && a.bytesPerRow == b.bytesPerRow
        && !memcmp(a.bitmapData, b.bitmapData, (size_t)(a.bytesPerRow * a.pixelsHigh));
}

static void look(void) {
    TakePicture take = (TakePicture)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");  // no longer in the headers, and still there
    const char *dir = getenv("BK_LOOK_DIR"), *poses = getenv("BK_LOOK_POSES");
    if (!take) stop(3, @"this macOS has no CGWindowListCreateImage.");
    if (!dir || !poses) stop(3, @"BK_LOOK_DIR and BK_LOOK_POSES are missing.");
    __block NSWindow *win = nil;
    for (int i = 0; i < 400 && !win; i++) { rest(0.025); onMain(^{ win = appWindow(); }); }
    if (!win) stop(3, @"the app showed no window in 10 seconds.");

    onMain(^{ notePresents(); });
    double quiet = QUIET_FIRST;
    for (NSString *pose in [@(poses) componentsSeparatedByString:@" "]) {
        NSArray<NSString *> *at = [pose componentsSeparatedByString:@"@"];
        NSArray<NSString *> *part = [at[0] componentsSeparatedByString:@":"];
        NSArray<NSString *> *size = part.count == 3 ? [part[2] componentsSeparatedByString:@"x"] : nil;
        NSString *which = at.count > 1 ? at[1] : @"main";
        if (size.count != 2 || at.count > 2 || ![@[ @"main", @"sheet", @"popover" ] containsObject:which])
            stop(3, [@"a pose is NAME:light|dark:WxH[@main|@sheet|@popover], not " stringByAppendingString:pose]);
        NSAppearance *look = [NSAppearance appearanceNamed:[part[1] isEqual:@"dark"] ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
        __block double before = 0;
        onMain(^{
            NSView *canvas = canvasIn(win.contentView);
            if (![canvas respondsToSelector:@selector(bkLastPresentTime)])
                stop(3, @"update the app's BloodKit to verify that each picture has a fresh frame.");
            before = CACurrentMediaTime();
            NSApp.appearance = look;
            win.appearance = look;
            win.attachedSheet.appearance = look;
            [win setContentSize:NSMakeSize(size[0].doubleValue, size[1].doubleValue)];
            [win orderBack:nil];
            [canvas requestDisplayLinkWake:YES];
        });
        // Done when a frame of this pose is on screen, the app has come to rest, and two pictures a refresh apart are the same:
        // AppKit's own views change without a frame.
        __block NSBitmapImageRep *last = nil;
        __block BOOL still = NO, there = NO;
        double began = CACurrentMediaTime(), most = 4.0;
        while (!still && CACurrentMediaTime() - began < most) {
            onMain(^{
                if (NSApp.active) g_was_active = YES;
                NSWindow *w = surface(win, which);
                if (!w) return;
                there = YES;
                if (w != win && ![w.appearance.name isEqual:look.name]) w.appearance = look; // it opened just now
                NSView *master = canvasIn(win.contentView), *canvas = canvasIn(w.contentView) ?: master; // an alert has none
                double shown = presented(canvas), now = CACurrentMediaTime();
                BOOL rests = ![master respondsToSelector:@selector(isDisplayLinkPaused)] || master.isDisplayLinkPaused;
                if (shown <= before || !rests || now - MAX(shown, master.bkLastPresentTime) < quiet) { last = nil; return; }
                // The window server can repeat a frame while the popover is still opening.
                for (NSPopover *pop in g_openingPopovers) {
                    if (pop.contentViewController.isViewLoaded && pop.contentViewController.view.window == w) { last = nil; return; }
                }
                [CATransaction flush];
                NSBitmapImageRep *next = picture(w, take);
                still = same(last, next);
                last = next;
            });
            rest(last ? REFRESH : 0.008);
        }
        if (!there) stop(3, [NSString stringWithFormat:@"%@: the app has no %@ open. Open it in init_win for a --scene.", part[0], which]);
        if (!last) onMain(^{ // it never rests
            NSWindow *w = surface(win, which);
            NSView *canvas = canvasIn(w.contentView);
            if (w && (!canvas || presented(canvas) > before)) last = picture(w, take);
        });
        if (!last) stop(3, [NSString stringWithFormat:@"%@: no fresh frame could be captured.", part[0]]);
        if (!still) fprintf(stderr, "bk look: %s: the picture is still moving, so this is one moment of it.\n", part[0].UTF8String);
        NSString *path = [NSString stringWithFormat:@"%s/%@.png", dir, part[0]];
        if (![[last representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES]) stop(3, [@"cannot write " stringByAppendingString:path]);
        __block NSSize got;
        __block BOOL sheet = NO;
        onMain(^{
            got = (surface(win, which) ?: win).contentLayoutRect.size;
            sheet = win.attachedSheet.visible;
        });
        printf("%s %.0fx%.0f%s\n", part[0].UTF8String, got.width, got.height, sheet && [which isEqual:@"main"] ? " with a sheet" : "");
        quiet = QUIET;
    }
    if (g_was_active) stop(4, @"the app became active and may have taken the keyboard.");
    stop(0, nil);
}

__attribute__((constructor)) static void start(void) {
    unsetenv("DYLD_INSERT_LIBRARIES");  // not for what the app starts itself
    g_openingPopovers = [NSHashTable weakObjectsHashTable];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[NSPopoverWillShowNotification, NSPopoverDidShowNotification, NSPopoverDidCloseNotification]) {
        [nc addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) {
            if ([n.name isEqual:NSPopoverWillShowNotification]) [g_openingPopovers addObject:n.object];
            else [g_openingPopovers removeObject:n.object];
        }];
    }
    [nc addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:nil
               usingBlock:^(NSNotification *n) { (void)n; g_was_active = YES; }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ look(); });
}
