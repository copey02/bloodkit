// Loaded into an app by scripts/look-mac.sh. Puts the app's window through poses and writes a picture of each. The window
// stays behind the others and never becomes active, and an app may take pictures of its own windows without a permission.
//
// BK_LOOK_DIR=DIR             where the pictures go, as <name>.png
// BK_LOOK_POSES="NAME:light|dark:WxH ..."
#import <Cocoa/Cocoa.h>
#include <dlfcn.h>

@interface NSView (BKCanvasView)
- (BOOL)isDisplayLinkPaused;
- (double)bkLastPresentTime;
- (void)requestDisplayLinkWake:(BOOL)immediate;
@end

typedef CGImageRef (*TakePicture)(CGRect, uint32_t, uint32_t, uint32_t);

static BOOL g_was_active;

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
    for (NSWindow *w in NSApp.windows) if (w.visible && !w.sheetParent && canvasIn(w.contentView)) return w;
    return nil;
}

static NSBitmapImageRep *picture(NSWindow *w, TakePicture take) {
    CGImageRef img = take(CGRectNull, 1u << 3, (uint32_t)w.windowNumber, 1u);  // this window alone, without its shadow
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

    for (NSString *pose in [@(poses) componentsSeparatedByString:@" "]) {
        NSArray<NSString *> *part = [pose componentsSeparatedByString:@":"];
        NSArray<NSString *> *size = part.count == 3 ? [part[2] componentsSeparatedByString:@"x"] : nil;
        if (size.count != 2) stop(3, [@"a pose is NAME:light|dark:WxH, not " stringByAppendingString:pose]);
        __block double before = 0;
        onMain(^{
            NSView *canvas = canvasIn(win.contentView);
            if (![canvas respondsToSelector:@selector(bkLastPresentTime)])
                stop(3, @"update the app's BloodKit to verify that each picture has a fresh frame.");
            before = canvas.bkLastPresentTime;
            NSAppearance *look = [NSAppearance appearanceNamed:[part[1] isEqual:@"dark"] ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
            NSApp.appearance = look;
            win.appearance = look;
            [win setContentSize:NSMakeSize(size[0].doubleValue, size[1].doubleValue)];
            [win orderBack:nil];
            [canvas requestDisplayLinkWake:YES];
        });
        rest(0.15);
        // At rest, and the same picture three times in a row
        __block NSBitmapImageRep *last = nil;
        __block int still = 0;
        for (int i = 0; i < 100 && still < 2; i++) {
            onMain(^{
                NSView *canvas = canvasIn(win.contentView);
                if (canvas.bkLastPresentTime <= before) return;
                BOOL paused = ![canvas respondsToSelector:@selector(isDisplayLinkPaused)] || canvas.isDisplayLinkPaused;
                NSBitmapImageRep *now = picture(win, take);
                still = paused && same(last, now) ? still + 1 : 0;
                last = now;
                if (NSApp.active) g_was_active = YES;
            });
            rest(0.05);
        }
        if (!last) stop(3, [NSString stringWithFormat:@"%@: no fresh frame could be captured.", part[0]]);
        if (still < 2) fprintf(stderr, "bk look: %s: the picture is still moving, so this is one moment of it.\n", part[0].UTF8String);
        NSString *path = [NSString stringWithFormat:@"%s/%@.png", dir, part[0]];
        if (![[last representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES]) stop(3, [@"cannot write " stringByAppendingString:path]);
        __block NSSize got;
        onMain(^{ got = win.contentLayoutRect.size; });
        printf("%s %.0fx%.0f\n", part[0].UTF8String, got.width, got.height);
    }
    if (g_was_active) stop(4, @"the app became active and may have taken the keyboard.");
    stop(0, nil);
}

__attribute__((constructor)) static void start(void) {
    unsetenv("DYLD_INSERT_LIBRARIES");  // not for what the app starts itself
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *n) { (void)n; g_was_active = YES; }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ look(); });
}
