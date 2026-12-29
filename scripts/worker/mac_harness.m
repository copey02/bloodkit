// Loaded into the app of scripts/test-worker.sh on the Mac. Sends the app commands and reads its window's title: every
// message of the worker must arrive once and in order, also under an open menu, while a window is dragged, hidden or
// put away in the Dock, and when only Settings is the key window. At rest nothing may run.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <libproc.h>

static int g_bad = 0;
static void (*post)(uint64_t, uint32_t, uint32_t, const uint8_t *, size_t);

static void check(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    printf("%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(stdout);
}
static void command(const char *c) { post(0, 900u, 0u, (const uint8_t *)c, strlen(c)); }
static NSWindow *mainWindow(void) {
    for (NSWindow *w in NSApp.windows) if ([w.title hasPrefix:@"got="]) return w;
    return nil;
}
static NSString *title(void) { return mainWindow().title ?: @""; }

/// Runs the loop in `mode`, as a menu or a drag does, until the title contains `text`.
static double waitFor(NSString *text, NSRunLoopMode mode, double limit) {
    double t0 = CACurrentMediaTime();
    while (CACurrentMediaTime() - t0 < limit) {
        CFRunLoopRunInMode((__bridge CFStringRef)mode, 0.002, true);
        if ([title() containsString:text]) return CACurrentMediaTime() - t0;
    }
    return -1.0;
}
static uint64_t instructions(void) {
    struct rusage_info_v4 r;
    proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r);
    return r.ri_instructions;
}
static uint64_t wakeups(void) {
    struct rusage_info_v4 r;
    proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r);
    return r.ri_pkg_idle_wkups + r.ri_interrupt_wkups;
}

/// Each step runs in a block on the main queue, so inside the app's own wait.
static void step(double delay, dispatch_block_t b) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ b(); dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}
/// The same from the loop itself, as a click does: a block of the main queue would keep all others waiting.
static void fromLoop(dispatch_block_t b) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{ b(); dispatch_semaphore_signal(done); });
    CFRunLoopWakeUp(CFRunLoopGetMain());
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}
static void arrives(const char *word, const char *when) {
    __block BOOL ok = NO;
    double t0 = CACurrentMediaTime();
    command(word);
    NSString *want = [NSString stringWithFormat:@"said=%s ", word];
    for (int i = 0; i < 400 && !ok; i++) { step(0.005, ^{ ok = [title() containsString:want]; }); }
    check(ok, [NSString stringWithFormat:@"%s: a message there and back in %.0f ms", when, (CACurrentMediaTime() - t0) * 1000.0]);
}

static void run(void) {
    __block NSString *t = @"";
    for (int i = 0; i < 300 && ![t containsString:@"said=flood"]; i++) step(0.05, ^{ t = title(); });
    check([t hasPrefix:@"got=100000 bad=0 "], [@"100,000 messages from the worker and its tasks at launch: " stringByAppendingString:t]);

    __block uint64_t i0 = 0, w0 = 0;
    step(1.5, ^{ i0 = instructions(); w0 = wakeups(); });
    __block uint64_t di = 0, dw = 0;
    step(3.0, ^{ di = instructions() - i0; dw = wakeups() - w0; });
    check(di < 30000000ull && dw < 30ull, [NSString stringWithFormat:@"three seconds at rest: %llu thousand instructions, %llu wakeups", di / 1000ull, dw]);

    arrives("plain", "an idle window");
    fromLoop(^{
        for (NSRunLoopMode mode in @[NSEventTrackingRunLoopMode, NSModalPanelRunLoopMode]) {
            const char *word = [mode isEqual:NSEventTrackingRunLoopMode] ? "menu" : "panel";
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_global_queue(0, 0), ^{ command(word); });
            double took = waitFor([NSString stringWithFormat:@"said=%s ", word], mode, 2.0);
            check(took > 0.0, [NSString stringWithFormat:@"under an open menu or panel (%@): %.0f ms", mode, took * 1000.0]);
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_global_queue(0, 0), ^{ command("flood"); });
        double took = waitFor(@"said=flood", NSEventTrackingRunLoopMode, 30.0);
        check([title() hasPrefix:@"got=100000 bad=0 "], [NSString stringWithFormat:@"100,000 messages while a window is dragged, in %.1f s: %@", took, title()]);
    });
    step(0.0, ^{ [mainWindow() orderOut:nil]; });
    arrives("hidden", "a window that is not on screen");
    step(0.0, ^{ [mainWindow() orderBack:nil]; });
    arrives("back", "the window is back");

    command("settings");
    __block NSString *before = nil;
    step(1.0, ^{ before = title(); });
    arrives("both", "Settings is open too");
    int a = [[before componentsSeparatedByString:@"mine="].lastObject intValue];
    __block int b = 0;
    step(0.0, ^{ b = [[title() componentsSeparatedByString:@"mine="].lastObject intValue]; });
    check(b == a + 1, [NSString stringWithFormat:@"the window with its own state got the message (%d, then %d)", a, b]);

    // A lane that waits for a slow request holds up its own next job and no other lane
    double t0 = CACurrentMediaTime();
    command("hold");
    for (int i = 0; i < 400 && ![t containsString:@"stream=stream_holds"]; i++) step(0.005, ^{ t = title(); });
    command("queue");
    step(0.2, ^{});  // commands of one frame would be taken as one
    arrives("lookup", "another lane while the first holds");
    arrives("default", "the lane without a name while the first holds");
    step(0.0, ^{ t = title(); });
    check([t containsString:@"stream=stream_holds"] && CACurrentMediaTime() - t0 < 3.5, [@"and the first still holds: " stringByAppendingString:t]);
    for (int i = 0; i < 200 && ![t containsString:@"said=queue "]; i++) step(0.05, ^{ t = title(); });
    check([t containsString:@"said=queue "] && [t containsString:@"stream=stream_done"] && CACurrentMediaTime() - t0 > 3.9,
          [@"its next job came after it: " stringByAppendingString:t]);
    printf("%s\n", g_bad == 0 ? "WORKER_PASS" : "WORKER_FAIL");
    fflush(stdout);
    command("quit");
}

__attribute__((constructor)) static void start(void) {
    post = dlsym(RTLD_MAIN_ONLY, "bk_post_user_message");
    if (!post) { printf("BAD  bk_post_user_message is not there\nWORKER_FAIL\n"); fflush(stdout); _exit(1); }
    [NSThread detachNewThreadWithBlock:^{ usleep(500000); run(); }];
}
