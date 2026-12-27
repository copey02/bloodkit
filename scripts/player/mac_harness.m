// Loaded into the app of scripts/test-player.sh on the Mac. Writes and changes the files of pictures while the app shows
// them, and looks at the window's own pixels: every place must show the new picture by itself, and soon. Also counts what
// watching costs at rest. Each place has a colour of its own. Then it presses buttons in rows, on the page, in the inspector
// and in a sheet, measures fitted pictures in a wide and a narrow window, and
// drags the progress of the player bar.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <libproc.h>
#import <sys/stat.h>

static int g_bad = 0;
static NSString *g_dir;
static void (*post)(uint64_t, uint32_t, uint32_t, const uint8_t *, size_t);

static void check(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    printf("%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(stdout);
}
static void command(const char *c) { post(0, 900u, 0u, (const uint8_t *)c, strlen(c)); }
static void onMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }
static NSWindow *mainWindow(void) {
    for (NSWindow *w in NSApp.windows) if ([w.title hasPrefix:@"draws="]) return w;
    return nil;
}
static int draws(void) {
    __block int n = 0;
    onMain(^{ n = [[mainWindow().title substringFromIndex:6] intValue]; });
    return n;
}

typedef struct { uint8_t r, g, b; } Rgb;

/// The window as it is on screen, also when other windows cover it. An app may not take that picture itself, so
/// cua-driver does, which has the permission.
static CGImageRef windowImage(void) {
    __block NSInteger num = 0;
    onMain(^{ num = mainWindow().windowNumber; });
    NSString *file = [g_dir.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"window.png"];
    NSTask *t = [[NSTask alloc] init];
    t.launchPath = @"/usr/bin/env";
    t.arguments = @[@"cua-driver", @"call", @"get_window_state",
                    [NSString stringWithFormat:@"{\"pid\":%d,\"window_id\":%ld,\"session\":\"bktest\",\"max_elements\":1,\"screenshot_out_file\":\"%@\"}", getpid(), (long)num, file]];
    NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
    [env removeObjectForKey:@"DYLD_INSERT_LIBRARIES"];
    t.environment = env;
    t.standardOutput = t.standardError = NSFileHandle.fileHandleWithNullDevice;
    [t launch];
    [t waitUntilExit];
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:file], NULL);
    CGImageRef img = src ? CGImageSourceCreateImageAtIndex(src, 0, (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCacheImmediately: @YES}) : NULL;
    if (src) CFRelease(src);
    [NSFileManager.defaultManager removeItemAtPath:file error:nil];
    return img;
}

/// Whether `p` is `c` mixed with some grey: the system makes the sidebar's pictures paler when the window isn't in front.
static BOOL sameHue(const uint8_t *p, Rgb c) {
    double pLow = MIN(p[0], MIN(p[1], p[2])), pUp = MAX(p[0], MAX(p[1], p[2])) - pLow;
    double cLow = MIN(c.r, MIN(c.g, c.b)), cUp = MAX(c.r, MAX(c.g, c.b)) - cLow;
    return pUp > 25.0 && fabs((p[0] - pLow) / pUp - (c.r - cLow) / cUp) + fabs((p[1] - pLow) / pUp - (c.g - cLow) / cUp)
        + fabs((p[2] - pLow) / pUp - (c.b - cLow) / cUp) < 0.2;
}

/// How many pixels of the window have about this colour. `sidebar`: only there, and however pale.
static long count(Rgb c, BOOL sidebar) {
    CGImageRef img = windowImage();
    if (!img) return -1;
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    NSMutableData *px = [NSMutableData dataWithLength:w * h * 4u];
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(px.mutableBytes, w, h, 8, w * 4u, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), img);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    CGImageRelease(img);
    long n = 0;
    const uint8_t *p = px.bytes;
    for (size_t i = 0; i < w * h; i++, p += 4) {
        if (sidebar ? (i % w) * 1100u / w < 200u && sameHue(p, c) : abs(p[0] - c.r) + abs(p[1] - c.g) + abs(p[2] - c.b) < 36) n++;
    }
    return n;
}

static NSData *picture(Rgb c) {
    enum { N = 200 };
    static uint8_t px[N * N * 4];
    for (int i = 0; i < N * N; i++) { px[i * 4] = c.r; px[i * 4 + 1] = c.g; px[i * 4 + 2] = c.b; px[i * 4 + 3] = 255; }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(px, N, N, 8, N * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    NSData *d = [[[NSBitmapImageRep alloc] initWithCGImage:img] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    CGImageRelease(img);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    return d;
}

enum How { Replace, WriteOver, Slowly };
static void put(NSString *name, Rgb c, enum How how) {
    NSString *path = [g_dir stringByAppendingPathComponent:name];
    NSData *d = picture(c);
    if (how == Replace) { [d writeToFile:path atomically:YES]; return; }
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    size_t step = how == Slowly ? d.length / 8u + 1u : d.length;
    for (size_t at = 0; at < d.length; at += step) {
        write(fd, (const uint8_t *)d.bytes + at, MIN(step, d.length - at));
        if (how == Slowly) rest(0.06);
    }
    close(fd);
}

/// Waits until the window shows `c` on at least `least` pixels.
static void appears(NSString *what, Rgb c, long least) {
    double t0 = CACurrentMediaTime();
    long n = 0;
    while (CACurrentMediaTime() - t0 < 4.0) {
        n = count(c, [what hasPrefix:@"the sidebar"]);
        if (n >= least) break;
        rest(0.03);
    }
    check(n >= least, [NSString stringWithFormat:@"%@: %ld pixels after %.0f ms", what, n, (CACurrentMediaTime() - t0) * 1000.0]);
}

static struct rusage_info_v4 usage(void) {
    struct rusage_info_v4 r;
    proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r);
    return r;
}
/// How many files (or folders) of the pictures the app holds open.
static int held(BOOL folders) {
    int n = 0;
    char path[PATH_MAX];
    struct stat st;
    for (int fd = 0; fd < 1024; fd++) {
        if (fcntl(fd, F_GETPATH, path) != 0 || !strstr(path, "/bk_player.") || strstr(path, "/out/") || fstat(fd, &st) != 0) continue;
        if (S_ISDIR(st.st_mode) == folders) n++;
    }
    return n;
}
static void atRest(NSString *what) {
    rest(1.5);
    int d0 = draws();
    struct rusage_info_v4 a = usage();
    rest(3.0);
    struct rusage_info_v4 b = usage();
    int d1 = draws();
    uint64_t di = b.ri_instructions - a.ri_instructions;
    check(d1 == d0 && di < 30000000ull, [NSString stringWithFormat:@"%@: %d frames and %llu thousand instructions in three seconds, %d files and %d folders watched",
                                          what, d1 - d0, di / 1000ull, held(NO), held(YES)]);
}

static const struct { const char *file; const char *place; long least; } kPlaces[] = {
    { "sidebar.png", "the sidebar", 60 }, { "row0.png", "a row", 400 }, { "row5.png", "another row", 400 },
    { "hero.png", "the hero", 20000 }, { "form.png", "a form", 5000 }, { "bar.png", "the player bar", 400 },
};
static Rgb colour(int place, int turn) {
    static const Rgb k[] = { {200, 80, 80}, {80, 170, 90}, {90, 90, 200}, {200, 180, 80}, {180, 90, 180}, {80, 170, 180}, {210, 130, 80}, {130, 90, 160} };
    return k[(place + turn) % 8];
}

static void pictures(void) {
    enum { N = sizeof kPlaces / sizeof *kPlaces };
    NSFileManager *fm = NSFileManager.defaultManager;
    atRest(@"no picture is there, not even their folder");
    [fm createDirectoryAtPath:g_dir withIntermediateDirectories:YES attributes:nil error:nil];
    rest(0.3);
    for (int turn = 0; turn < 3; turn++) {
        NSString *how = @[@"its file came later", @"its file was replaced", @"its file was written over, slowly"][(NSUInteger)turn];
        for (int i = 0; i < N; i++) put(@(kPlaces[i].file), colour(i, turn), turn == 2 ? Slowly : Replace);
        for (int i = 0; i < N; i++) appears([NSString stringWithFormat:@"%s, %@", kPlaces[i].place, how], colour(i, turn), kPlaces[i].least);
    }
    [fm removeItemAtPath:[g_dir stringByAppendingPathComponent:@"hero.png"] error:nil];
    rest(0.4);
    appears(@"a file is gone, its picture stays", colour(3, 2), 20000);
    put(@"hero.png", (Rgb){60, 100, 100}, WriteOver);
    appears(@"and it comes again", (Rgb){60, 100, 100}, 20000);
    [fm removeItemAtPath:g_dir error:nil];
    rest(0.3);
    [fm createDirectoryAtPath:g_dir withIntermediateDirectories:YES attributes:nil error:nil];
    put(@"hero.png", (Rgb){200, 120, 120}, WriteOver);
    appears(@"the whole folder went and came back", (Rgb){200, 120, 120}, 20000);
    atRest(@"some are there and some are missing");

    command("grid");
    rest(0.8);
    for (int i = 0; i < 8; i++) put([NSString stringWithFormat:@"grid%d.png", i], colour(i, 0), i % 2 ? Replace : WriteOver);
    for (int i = 0; i < 4; i++) appears([NSString stringWithFormat:@"tile %d of a grid, its file came later", i], colour(i, 0), 5000);
    put(@"grid1.png", (Rgb){60, 100, 100}, WriteOver);
    appears(@"a tile, its file was written over", (Rgb){60, 100, 100}, 5000);
    command("list");
    rest(0.5);
    for (int i = 0; i < 12; i++) put([NSString stringWithFormat:@"row%d.png", i], colour(i, 3), Replace);
    appears(@"a row after the list came back", colour(3, 3), 400);
    atRest(@"every picture of the list is there");
}

static NSString *said(void) {
    __block NSString *t = nil;
    onMain(^{ t = mainWindow().title; });
    NSRange r = [t rangeOfString:@"said="];
    return r.location == NSNotFound ? @"" : [t substringFromIndex:NSMaxRange(r)];
}
static void findButtons(NSView *v, NSString *name, NSMutableArray<NSButton *> *into) {
    if (v.hidden) return;
    if ([v isKindOfClass:NSButton.class] && [[v accessibilityLabel] ?: @"" isEqualToString:name]) [into addObject:(NSButton *)v];
    for (NSView *k in v.subviews) findButtons(k, name, into);
}
/// The buttons called `name` in the window, or in the sheet that hangs from it, from left to right.
static NSArray<NSButton *> *buttons(NSString *name) {
    NSMutableArray<NSButton *> *a = [NSMutableArray array];
    findButtons((mainWindow().attachedSheet ?: mainWindow()).contentView.superview, name, a);
    [a sortUsingComparator:^(NSButton *x, NSButton *y) { return [@([x convertRect:x.bounds toView:nil].origin.x) compare:@([y convertRect:y.bounds toView:nil].origin.x)]; }];
    return a;
}

/// Buttons side by side: their names, tooltips and places, and one message for each click.
static void buttonRows(void) {
    command("player");
    rest(0.8);
    __block NSRect back, play, forward;
    __block NSButton *off = nil;
    __block NSString *tip = nil;
    __block NSUInteger n = 0;
    onMain(^{
        NSButton *b = buttons(@"Back 15 Seconds").firstObject, *p = buttons(@"Play")[1], *f = buttons(@"Forward 30 Seconds").firstObject;
        n = buttons(@"Back 15 Seconds").count;
        back = [b convertRect:b.bounds toView:nil]; play = [p convertRect:p.bounds toView:nil]; forward = [f convertRect:f.bounds toView:nil];
        tip = b.toolTip;
        off = buttons(@"Remove").firstObject;
    });
    check(n == 2, [NSString stringWithFormat:@"the page and the inspector have the row: %lu", (unsigned long)n]);
    check(NSMinY(back) == NSMinY(play) && NSMinY(play) == NSMinY(forward) && NSHeight(back) == 24.0, @"its buttons stand on one line, 24 points high");
    check(fabs(NSMinX(play) - NSMaxX(back) - 8.0) < 0.6 && fabs(NSMinX(forward) - NSMaxX(play) - 8.0) < 0.6,
          [NSString stringWithFormat:@"8 points apart: %.1f and %.1f", NSMinX(play) - NSMaxX(back), NSMinX(forward) - NSMaxX(play)]);
    check(fabs(NSWidth(back) - 39.0) < 1.1 && fabs(NSWidth(play) - 76.0) < 1.1, [NSString stringWithFormat:@"as wide as SwiftUI's: %.1f and %.1f", NSWidth(back), NSWidth(play)]);
    check([tip isEqualToString:@"Back 15 Seconds"], @"a symbol alone tells its name as a tooltip");
    __block BOOL on = YES;
    onMain(^{ on = off.enabled; tip = off.toolTip; });
    check(!on && [tip isEqualToString:@"Not in the queue"], @"a disabled one can't be pressed and says why");
    static const struct { const char *name; NSUInteger at; const char *says; } kClicks[] = {
        { "Back 15 Seconds", 0, "p back" }, { "Forward 30 Seconds", 0, "p forward" }, { "Queue", 0, "p queue" }, { "Share", 0, "p share" },
        { "Back 15 Seconds", 1, "i back" }, { "Download", 1, "i load" },
    };
    for (size_t i = 0; i < sizeof kClicks / sizeof *kClicks; i++) {
        onMain(^{ [buttons(@(kClicks[i].name))[kClicks[i].at] performClick:nil]; });
        rest(0.25);
        check([said() isEqualToString:@(kClicks[i].says)], [NSString stringWithFormat:@"%s %lu says \"%@\"", kClicks[i].name, (unsigned long)kClicks[i].at, said()]);
    }
    // A narrow inspector: every button stays in its row
    onMain(^{ [mainWindow() setFrame:NSMakeRect(100, 100, 700, 700) display:YES]; });
    rest(0.8);
    __block NSRect load, share, box;
    onMain(^{
        NSButton *l = buttons(@"Download").lastObject, *s = buttons(@"Share").lastObject;
        load = [l convertRect:l.bounds toView:nil]; share = [s convertRect:s.bounds toView:nil]; box = mainWindow().contentView.bounds;
    });
    check(NSMaxX(load) < NSMinX(share) && NSMaxX(share) <= NSMaxX(box) - 28.0 && NSWidth(share) > 60.0,
          [NSString stringWithFormat:@"narrow: %.0f and %.0f wide, %.0f points from the edge", NSWidth(load), NSWidth(share), NSMaxX(box) - NSMaxX(share)]);
    onMain(^{ [mainWindow() setFrame:NSMakeRect(100, 100, 1100, 700) display:YES]; });

    command("list");
    rest(0.5);
    command("sheet");
    rest(0.8);
    __block NSUInteger inSheet = 0;
    onMain(^{ inSheet = buttons(@"Queue").count; if (inSheet) [buttons(@"Queue").firstObject performClick:nil]; });
    rest(0.3);
    check(inSheet == 1 && [said() isEqualToString:@"s queue"], [NSString stringWithFormat:@"a sheet has the row too: %lu, \"%@\"", (unsigned long)inSheet, said()]);
}

static NSView *findProgress(NSView *v) {
    if ([NSStringFromClass(v.class) isEqualToString:@"BKMacBarProgressView"]) return v;
    for (NSView *k in v.subviews) { NSView *f = findProgress(k); if (f) return f; }
    return nil;
}
static NSString *seeks(void) {
    __block NSString *t = nil;
    onMain(^{ t = mainWindow().title; });
    NSRange a = [t rangeOfString:@"seeks="], b = [t rangeOfString:@" said="];
    return a.location == NSNotFound ? @"" : [t substringWithRange:NSMakeRange(NSMaxRange(a), b.location - NSMaxRange(a))];
}
static double shown(void) {
    __block double f = 0.0;
    onMain(^{ f = [[findProgress(mainWindow().contentView.superview) accessibilityValue] doubleValue]; });
    return f;
}
/// A mouse event on the bar's line, `at` of the way along it, for the view that is found there. The window itself would keep
/// the first click, as its app isn't in front.
static void mouse(NSEventType type, double at) {
    onMain(^{
        NSWindow *w = mainWindow();
        NSView *v = findProgress(w.contentView.superview);
        NSPoint p = [v convertPoint:NSMakePoint(v.bounds.size.width * at, 4.0) toView:nil];
        NSEvent *e = [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                    windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1.0f];
        static NSView *held;
        if (type == NSEventTypeLeftMouseDown) { held = [w.contentView.superview hitTest:p]; [held mouseDown:e]; }
        else if (type == NSEventTypeLeftMouseDragged) [held mouseDragged:e];
        else [held mouseUp:e];
    });
}

/// Whether VoiceOver finds something with this role in the window's page.
static BOOL spoken(NSAccessibilityRole role) {
    __block BOOL found = NO;
    onMain(^{
        NSMutableArray *todo = [NSMutableArray array];
        for (NSView *v = findProgress(mainWindow().contentView.superview); v; v = v.superview) if ([NSStringFromClass(v.class) isEqualToString:@"BKCanvasView"]) [todo addObject:v];
        for (NSUInteger i = 0; i < todo.count && i < 2000 && !found; i++) {
            id e = todo[i];
            if ([[e accessibilityRole] isEqualToString:role]) found = YES;
            [todo addObjectsFromArray:[e accessibilityChildren] ?: @[]];
        }
    });
    return found;
}

/// The line of the player bar is dragged while the app's clock moves it too.
static void seeking(void) {
    command("list");
    rest(0.6);
    check(fabs(shown() - 0.25) < 0.001, @"the bar's line shows what the app says");
    check(spoken(NSAccessibilityButtonRole) && spoken(NSAccessibilitySliderRole), @"VoiceOver finds the bar on a page without other controls");
    command("tick");
    rest(0.5);
    check(shown() > 0.253, @"and goes on with its clock");
    mouse(NSEventTypeLeftMouseDown, 0.40);
    rest(0.3);
    check(fabs(shown() - 0.40) < 0.002, [NSString stringWithFormat:@"held at 40 %%, it stays there: %.3f", shown()]);
    mouse(NSEventTypeLeftMouseDragged, 0.60);
    rest(0.3);
    check(fabs(shown() - 0.60) < 0.002, [NSString stringWithFormat:@"dragged to 60 %%, the clock does not take it back: %.3f", shown()]);
    mouse(NSEventTypeLeftMouseDragged, 1.40);
    rest(0.1);
    mouse(NSEventTypeLeftMouseDragged, 0.80);
    rest(0.1);
    command("rest");
    rest(0.2);
    mouse(NSEventTypeLeftMouseUp, 0.80);
    rest(0.2);
    check([seeks() isEqualToString:@",40,60,100,80,80!"], [NSString stringWithFormat:@"each move and the end arrive once: %@", seeks()]);
    check(fabs(shown() - 0.80) < 0.002, [NSString stringWithFormat:@"let go, it is where it was dragged to: %.3f", shown()]);
    command("tick");
    rest(0.4);
    command("rest");
    rest(0.2);
    check(shown() > 0.803, @"and the app's clock moves it on from there");

    command("still");
    rest(0.2);
    mouse(NSEventTypeLeftMouseDown, 0.10);
    rest(0.2);
    struct rusage_info_v4 a = usage();
    for (int i = 1; i <= 100; i++) { mouse(NSEventTypeLeftMouseDragged, 0.1 + 0.005 * i); rest(0.012); }
    struct rusage_info_v4 b = usage();
    mouse(NSEventTypeLeftMouseUp, 0.60);
    command("still");
    rest(0.3);
    double each = (double)(b.ri_instructions - a.ri_instructions) / 1e8;
    check([seeks() hasSuffix:@",60!"] && each < 6.0, [NSString stringWithFormat:@"100 moves that change nothing but the bar cost %.2f million instructions each", each]);

    __block NSString *role = nil, *says = nil;
    onMain(^{
        NSView *v = findProgress(mainWindow().contentView.superview);
        role = v.accessibilityRole;
        says = [(id)v accessibilityValueDescription];
        [v accessibilityPerformIncrement];
    });
    rest(0.2);
    check([role isEqualToString:NSAccessibilitySliderRole] && [seeks() hasSuffix:@",65!"], [NSString stringWithFormat:@"VoiceOver has a slider at %@ and moves it by 5 %%", says]);
}

/// How many points of the window have the colour of the art.
static double area(Rgb c) {
    __block double w = 0;
    onMain(^{ w = mainWindow().frame.size.width; });
    CGImageRef img = windowImage();
    double k = img ? (double)CGImageGetWidth(img) / w : 1.0;
    if (img) CGImageRelease(img);
    return (double)count(c, NO) / (k * k);
}

/// A fitted picture is a square in the middle, as large as asked for or as wide as there is room.
static void fitted(void) {
    Rgb c = {60, 100, 100};
    put(@"art.png", c, Replace);
    command("hero");
    appears(@"a fitted hero, its file came later", c, 40000);
    double a = area(c), want = 260.0 * 260.0 + 230.0 * 230.0;
    check(fabs(a - want) < want * 0.02, [NSString stringWithFormat:@"260 points on the page and 230 in the inspector: %.0f of %.0f", a, want]);
    onMain(^{ [mainWindow() setFrame:NSMakeRect(100, 100, 700, 700) display:YES]; });
    rest(0.8);
    double b = area(c);
    check(b < a * 0.8 && b > a * 0.4, [NSString stringWithFormat:@"smaller where the window is narrow: %.0f", b]);
    onMain(^{ [mainWindow() setFrame:NSMakeRect(100, 100, 1100, 700) display:YES]; });
    command("player");
    rest(1.0);
    a = area(c); want = 2.0 * 200.0 * 200.0;
    // A picture's outermost points may be mixed with what is behind them, as the screen's scale has it
    check(fabs(a - want) < want * 0.03, [NSString stringWithFormat:@"200 points in both forms: %.0f of %.0f", a, want]);
    command("cover");
    rest(1.0);
    a = area(c); want = 240.0 * 240.0;
    check(fabs(a - want) < want * 0.03, [NSString stringWithFormat:@"240 points above a cover's form: %.0f of %.0f", a, want]);
    command("close");
    rest(0.8);
}

static void run(void) {
    __block BOOL up = NO;
    for (int i = 0; i < 200 && !up; i++) { rest(0.05); onMain(^{ up = mainWindow() != nil; }); }
    onMain(^{ [mainWindow() setFrame:NSMakeRect(100, 100, 1100, 700) display:YES]; });
    rest(1.0);
    if (count((Rgb){1, 2, 3}, NO) < 0) { printf("BAD  the window's pixels can't be read: this test needs cua-driver\nPLAYER_FAIL\n"); fflush(stdout); _exit(1); }
    pictures();
    buttonRows();
    fitted();
    seeking();
    printf("%s\n", g_bad == 0 ? "PLAYER_PASS" : "PLAYER_FAIL");
    fflush(stdout);
    command("quit");
}

__attribute__((constructor)) static void start(void) {
    NSArray<NSString *> *a = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [a indexOfObject:@"--pics"];
    g_dir = i != NSNotFound && i + 1 < a.count ? a[i + 1] : nil;
    post = dlsym(RTLD_MAIN_ONLY, "bk_post_user_message");
    if (!post || !g_dir) { printf("BAD  the app isn't the right one\nPLAYER_FAIL\n"); fflush(stdout); _exit(1); }
    [NSThread detachNewThreadWithBlock:^{ run(); }];
}
