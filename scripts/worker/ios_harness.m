// Linked into the app of scripts/test-worker.sh --ios. The iPhone half of mac_harness.m: every message of the worker must
// arrive once and in order, also while the app is in the background, where it takes them without drawing.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <libproc.h>
#import <objc/runtime.h>
#include "bloodkit_abi.h"

static int g_bad = 0;
static FILE *g_out;

static void check(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    fprintf(g_out, "%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(g_out);
}
static void command(const char *c) { bk_post_user_message(0, 900u, 0u, (const uint8_t *)c, strlen(c)); }
static void onMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }

static NSString *findTitle(UIViewController *vc) {
    if ([vc.navigationItem.title hasPrefix:@"got="]) return vc.navigationItem.title;
    for (UIViewController *c in vc.childViewControllers) {
        NSString *t = findTitle(c);
        if (t) return t;
    }
    return nil;
}
static NSString *title(void) {
    __block NSString *t = nil;
    onMain(^{
        for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
            if (![sc isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *w in ((UIWindowScene *)sc).windows) if (!t && w.rootViewController) t = findTitle(w.rootViewController);
        }
    });
    return t ?: @"";
}
static double waitFor(NSString *text, double limit) {
    double t0 = CACurrentMediaTime();
    while (CACurrentMediaTime() - t0 < limit) {
        if ([title() containsString:text]) return CACurrentMediaTime() - t0;
        usleep(4000);
    }
    return -1.0;
}
static uint64_t instructions(void) {
    struct rusage_info_v4 r = {0};
    if (proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r) != 0) check(NO, @"could not read instruction count");
    return r.ri_instructions;
}
// AppKit can take a window restoration snapshot a few seconds after launch. Count Blood ticks from the original
// idle boundary, including while the window settles, then measure the whole process for three seconds.
static unsigned ticks;
static void (*originalTick)(id, SEL, double);
static void countTick(id canvas, SEL cmd, double now) {
    ticks++;
    originalTick(canvas, cmd, now);
}
static void checkIdle(void) {
    Method tick = class_getInstanceMethod(NSClassFromString(@"BKIOSCanvasView"), NSSelectorFromString(@"runBloodTick:"));
    if (!tick) { check(NO, @"could not count Blood ticks"); return; }
    usleep(1500000);
    onMain(^{ originalTick = (void (*)(id, SEL, double))method_setImplementation(tick, (IMP)countTick); });
    usleep(3000000);
    uint64_t before = instructions();
    usleep(3000000);
    uint64_t di = instructions() - before;
    onMain(^{ method_setImplementation(tick, (IMP)originalTick); });
    check(ticks == 0, [NSString stringWithFormat:@"six seconds at rest: %u Blood ticks", ticks]);
    check(di < 40000000ull, [NSString stringWithFormat:@"three seconds at rest: %llu thousand instructions", di / 1000ull]);
}
static void lifecycle(NSNotificationName n) {
    onMain(^{ [NSNotificationCenter.defaultCenter postNotificationName:n object:UIApplication.sharedApplication]; });
}
static void arrives(const char *word, const char *when) {
    command(word);
    double took = waitFor([NSString stringWithFormat:@"said=%s ", word], 3.0);
    check(took >= 0.0, [NSString stringWithFormat:@"%s: a message there and back in %.0f ms", when, took * 1000.0]);
}

static void run(void) {
    waitFor(@"said=flood", 30.0);
    NSString *t = title();
    check([t hasPrefix:@"got=100000 bad=0 "], [@"100,000 messages from the worker and its tasks at launch: " stringByAppendingString:t]);
    arrives("plain", "an app in front");
    checkIdle();

    lifecycle(UIApplicationWillResignActiveNotification);
    lifecycle(UIApplicationDidEnterBackgroundNotification);
    usleep(300000);
    NSString *away = title();
    int mine = [[away componentsSeparatedByString:@"mine="].lastObject intValue];
    command("one"); // the app reads only the last command of a frame
    usleep(100000);
    command("two");
    usleep(100000);
    command("flood");
    usleep(4000000);
    check([title() isEqualToString:away], @"nothing is drawn in the background");
    uint64_t i0 = instructions();
    usleep(1000000);
    uint64_t di = instructions() - i0;
    check(di < 20000000ull, [NSString stringWithFormat:@"a second at rest in the background: %llu thousand instructions", di / 1000ull]);
    double t0 = CACurrentMediaTime();
    lifecycle(UIApplicationWillEnterForegroundNotification);
    NSString *first = title();
    double took = CACurrentMediaTime() - t0;
    lifecycle(UIApplicationDidBecomeActiveNotification);
    check([first hasPrefix:[NSString stringWithFormat:@"got=100000 bad=0 said=flood mine=%d", mine + 3]],
          [NSString stringWithFormat:@"all of it was handled in the background, and the first frame back shows it after %.0f ms: %@", took * 1000.0, first]);
    arrives("front", "the app is back");
    fprintf(g_out, "%s\n", g_bad == 0 ? "WORKER_PASS" : "WORKER_FAIL");
    fclose(g_out);
}

__attribute__((constructor)) static void start(void) {
    NSArray<NSString *> *a = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [a indexOfObject:@"--test-out"];
    if (i == NSNotFound || i + 1 >= a.count) return;
    g_out = fopen(a[i + 1].UTF8String, "w");
    if (g_out) [NSThread detachNewThreadWithBlock:^{ usleep(1500000); run(); }];
}
