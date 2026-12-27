// Identical in-process scenario driver linked into BOTH the BloodKit app and
// the UIKit app for scripts/bench-ios-scenarios.sh.
// Communicates over two Unix FIFOs (--bench-in / --bench-out) so it consumes
// zero instructions while waiting between measurements.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static NSString *benchArg(NSString *flag) {
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [args indexOfObject:flag];
    return (i != NSNotFound && i + 1 < args.count) ? args[i + 1] : nil;
}

static void onMainSync(dispatch_block_t b) {
    if (NSThread.isMainThread) { b(); return; }
    dispatch_sync(dispatch_get_main_queue(), b);
}

static UIWindow *benchWindow(void) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) {
            if (w.rootViewController && !w.hidden) return w;
        }
    }
    return nil;
}

static void findVCs(UIViewController *vc, Class cls, NSMutableArray *out) {
    if (!vc) return;
    if ([vc isKindOfClass:cls]) [out addObject:vc];
    for (UIViewController *c in vc.childViewControllers) findVCs(c, cls, out);
}

static UINavigationController *benchNav(void) {
    NSMutableArray *a = [NSMutableArray array];
    findVCs(benchWindow().rootViewController, UINavigationController.class, a);
    for (UINavigationController *n in a) if (n.viewIfLoaded.window) return n;
    return a.firstObject;
}

static void findViews(UIView *v, Class cls, NSMutableArray *out) {
    if (!v || v.hidden) return;
    if ([v isKindOfClass:cls]) [out addObject:v];
    for (UIView *s in v.subviews) findViews(s, cls, out);
}

// Wait N CADisplayLink ticks on the main thread (zero busy-wait polling).
@interface BenchFrameWaiter : NSObject
@property (nonatomic, assign) int remaining;
@property (nonatomic, strong) dispatch_semaphore_t sem;
@property (nonatomic, strong) CADisplayLink *link;
@end

@implementation BenchFrameWaiter
- (void)tick:(CADisplayLink *)link {
    self.remaining -= 1;
    if (self.remaining <= 0) {
        [link invalidate];
        self.link = nil;
        dispatch_semaphore_signal(self.sem);
    }
}
@end

static BOOL waitFramesUntil(int count, dispatch_time_t deadline) {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    BenchFrameWaiter *w = [BenchFrameWaiter new];
    w.remaining = count;
    w.sem = sem;
    dispatch_async(dispatch_get_main_queue(), ^{
        CADisplayLink *dl = [CADisplayLink displayLinkWithTarget:w selector:@selector(tick:)];
        w.link = dl;
        [dl addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    });
    return dispatch_semaphore_wait(sem, deadline) == 0;
}

static BOOL listReady(BOOL tiled) {
    __block BOOL ready = NO;
    onMainSync(^{
        UIWindow *win = benchWindow();
        if (!win || !win.rootViewController.viewIfLoaded.window) return;
        Class bkScrollCls = NSClassFromString(@"BKIOSHostedScrollView");
        if (!bkScrollCls) {
            NSMutableArray *tvs = [NSMutableArray array];
            findViews(win, UITableView.class, tvs);
            for (UITableView *tv in tvs) {
                if (tv.visibleCells.count > 0) { ready = YES; return; }
            }
        } else {
            NSMutableArray *svs = [NSMutableArray array];
            findViews(win, bkScrollCls, svs);
            for (UIScrollView *sv in svs) {
                UIView *canvas = [sv valueForKey:@"bkCanvasView"];
                if (!sv.window || sv.contentSize.height <= 0 ||
                    ![[canvas valueForKey:@"bkHasPresentedFrame"] boolValue]) continue;
                if (!tiled) {
                    if (![[canvas valueForKey:@"bkTiledBgOnly"] boolValue] &&
                        ![[canvas valueForKey:@"bkNeedsDraw"] boolValue] &&
                        ![[canvas valueForKey:@"failedPresents"] intValue]) {
                        ready = YES;
                        return;
                    }
                    continue;
                }
                uint32_t sid = [[sv valueForKey:@"bkScrollId"] unsignedIntValue];
                id entry = ((NSDictionary *)[canvas valueForKey:@"_hostedScrolls"])[@(sid)];
                UIView *tc = [entry valueForKey:@"tileContainer"];
                for (CALayer *tile in tc.layer.sublayers) {
                    if (tile.contents && !tile.hidden && CGRectIntersectsRect(tile.frame, sv.bounds)) {
                        ready = YES;
                        return;
                    }
                }
            }
        }
    });
    return ready;
}

static void writeLine(int fd, NSString *line) {
    NSString *s = [line stringByAppendingString:@"\n"];
    const char *p = s.UTF8String;
    size_t len = strlen(p);
    while (len > 0) {
        ssize_t n = write(fd, p, len);
        if (n <= 0) break;
        p += n;
        len -= (size_t)n;
    }
}

static BOOL waitForTwoFrames(int outFd) {
    if (waitFramesUntil(2, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) return YES;
    writeLine(outFd, @"FAIL display_tick_timeout");
    return NO;
}

static BOOL readLine(int fd, char *buf, size_t cap) {
    size_t pos = 0;
    while (pos + 1 < cap) {
        char c = 0;
        ssize_t n = read(fd, &c, 1);
        if (n <= 0) return NO;
        if (c == '\n') { buf[pos] = 0; return YES; }
        if (c != '\r') buf[pos++] = c;
    }
    buf[pos] = 0;
    return YES;
}

static BOOL waitTransitionSettled(double settleSec) {
    // Wait until any UINavigationController / modal transition coordinator finishes
    for (int i = 0; i < 60; i++) {
        __block BOOL busy = NO;
        onMainSync(^{
            UINavigationController *nav = benchNav();
            if (nav.transitionCoordinator != nil) busy = YES;
            if (nav.presentedViewController.transitionCoordinator != nil) busy = YES;
        });
        if (!busy) {
            usleep((useconds_t)(settleSec * 1e6));
            return YES;
        }
        usleep(25000);
    }
    return NO;
}

// Pre-resolved targets so lookup overhead never enters the measured window.
static __strong id g_prepRowTarget = nil; // BKIOSA11yElement (BloodKit) or UITableView (UIKit)
static __strong UIBarButtonItem *g_prepNewButton = nil;
static __strong UISearchController *g_prepSearchController = nil;

static NSString *const kQuery = @"deliciosa - bed 11 #";
static NSString *const kFirst = @"Monstera Deliciosa - Bed 11 #11";

// BloodKit virtualizes its accessibility rows. Walk overlapping screens after
// sampling, joining each to the previous last title so a gap fails the run.
// Titles are unique in this fixture. Content height only tells us when to stop.
static NSArray<NSString *> *bloodKitSearchRows(UIScrollView *sv) {
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    __block BOOL end = NO;
    __block BOOL gap = NO;
    dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC);
    while (!end && !gap && titles.count <= 200) {
        onMainSync(^{
            UIView *canvas = [sv valueForKey:@"bkCanvasView"];
            NSString *anchor = titles.lastObject;
            for (UIAccessibilityElement *el in canvas.accessibilityElements) {
                if (![el.accessibilityValue hasPrefix:@"#"]) continue;
                // The row's label joins the title and subtitle with ", ".
                NSString *title = [el.accessibilityLabel componentsSeparatedByString:@", "].firstObject;
                if (anchor) {
                    if ([title isEqualToString:anchor]) anchor = nil;
                } else {
                    [titles addObject:title ?: @""];
                }
            }
            gap = anchor != nil || !titles.count;
            CGFloat bottom = sv.contentSize.height + sv.adjustedContentInset.bottom - sv.bounds.size.height;
            end = sv.contentOffset.y >= bottom - 0.5;
            if (!end && !gap) {
                CGFloat step = (sv.bounds.size.height - sv.adjustedContentInset.top - sv.adjustedContentInset.bottom) / 2;
                sv.contentOffset = CGPointMake(0, MIN(bottom, sv.contentOffset.y + step));
            }
        });
        if (!end && !gap && !waitFramesUntil(2, deadline)) return nil;
    }
    onMainSync(^{ sv.contentOffset = CGPointMake(0, -sv.adjustedContentInset.top); });
    return gap ? nil : titles;
}

static void verifySearch(int outFd) {
    __block NSString *query = nil;
    __block NSString *first = nil;
    __block NSInteger count = -1;
    __block UIScrollView *list = nil;
    onMainSync(^{
        query = g_prepSearchController.searchBar.searchTextField.text;
        Class bkScroll = NSClassFromString(@"BKIOSHostedScrollView");
        NSMutableArray *views = [NSMutableArray array];
        findViews(benchWindow(), bkScroll ?: UITableView.class, views);
        if (bkScroll) {
            list = views.firstObject;
        } else {
            UITableView *table = views.firstObject;
            if (table.numberOfSections != 1) return;
            count = [table numberOfRowsInSection:0];
            NSIndexPath *path = [NSIndexPath indexPathForRow:0 inSection:0];
            if (count) first = [table cellForRowAtIndexPath:path].accessibilityLabel;
        }
    });
    if (list) {
        NSArray<NSString *> *titles = bloodKitSearchRows(list);
        if (titles) count = (NSInteger)titles.count;
        first = titles.firstObject;
    }
    BOOL ok = [query isEqualToString:kQuery] && count == 200 && [first isEqualToString:kFirst];
    writeLine(outFd, [NSString stringWithFormat:@"%@ SEARCH_20 query=\"%@\" count=%ld first=\"%@\"",
        ok ? @"DONE" : @"FAIL", query, (long)count, first]);
}

static void confirmPortrait(int outFd, NSString *command) {
    __block CGSize size = CGSizeZero;
    onMainSync(^{ size = benchWindow().bounds.size; });
    writeLine(outFd, size.width > 0 && size.height > size.width
        ? [NSString stringWithFormat:@"OK %@", command]
        : [NSString stringWithFormat:@"FAIL %@ %.0fx%.0f", command, size.width, size.height]);
}

static void handleCommand(const char *cmd, int outFd) {
    if (strcmp(cmd, "PREP_PAGE") == 0) {
        __block BOOL ok = NO;
        onMainSync(^{
            g_prepRowTarget = nil;
            UIWindow *win = benchWindow();
            NSMutableArray *tvs = [NSMutableArray array];
            findViews(win, UITableView.class, tvs);
            if (tvs.count > 0) {
                g_prepRowTarget = tvs.firstObject;
                ok = YES;
                return;
            }
            Class bkCanvasCls = NSClassFromString(@"BKIOSCanvasView");
            if (bkCanvasCls) {
                NSMutableArray *cvs = [NSMutableArray array];
                findViews(win, bkCanvasCls, cvs);
                for (UIView *cv in cvs) {
                    NSArray *els = [cv accessibilityElements];
                    for (id el in els) {
                        NSString *lbl = [el accessibilityLabel];
                        if ([lbl containsString:@"Monstera Deliciosa - Bed 1 #1"]) {
                            g_prepRowTarget = el;
                            ok = YES;
                            return;
                        }
                    }
                }
            }
        });
        writeLine(outFd, ok ? @"OK PREP_PAGE" : @"FAIL PREP_PAGE no_row_target");
        return;
    }

    if (strcmp(cmd, "OPEN_PAGE") == 0) {
        onMainSync(^{
            if ([g_prepRowTarget isKindOfClass:UITableView.class]) {
                UITableView *tv = (UITableView *)g_prepRowTarget;
                NSIndexPath *ip = [NSIndexPath indexPathForRow:0 inSection:0];
                [tv selectRowAtIndexPath:ip animated:NO scrollPosition:UITableViewScrollPositionNone];
                [tv.delegate tableView:tv didSelectRowAtIndexPath:ip];
            } else if (g_prepRowTarget) {
                [g_prepRowTarget accessibilityActivate];
            }
        });
        // Wait for push to begin and finish
        for (int i = 0; i < 40; i++) {
            __block NSUInteger cnt = 0;
            onMainSync(^{ cnt = benchNav().viewControllers.count; });
            if (cnt >= 2) break;
            usleep(20000);
        }
        if (!waitTransitionSettled(0.45)) {
            writeLine(outFd, @"FAIL OPEN_PAGE transition_timeout");
            return;
        }
        __block NSUInteger depth = 0;
        onMainSync(^{ depth = benchNav().viewControllers.count; });
        writeLine(outFd, depth >= 2
            ? [NSString stringWithFormat:@"DONE OPEN_PAGE depth=%lu", (unsigned long)depth]
            : [NSString stringWithFormat:@"FAIL OPEN_PAGE depth=%lu", (unsigned long)depth]);
        return;
    }

    if (strcmp(cmd, "RESET_PAGE") == 0) {
        onMainSync(^{
            g_prepRowTarget = nil;
            [benchNav() popToRootViewControllerAnimated:NO];
        });
        if (!waitForTwoFrames(outFd)) return;
        usleep(350000);
        writeLine(outFd, @"OK RESET_PAGE");
        return;
    }

    if (strcmp(cmd, "PREP_SHEET") == 0) {
        __block BOOL ok = NO;
        onMainSync(^{
            g_prepNewButton = nil;
            UINavigationController *nav = benchNav();
            for (UIBarButtonItem *b in nav.topViewController.navigationItem.rightBarButtonItems) {
                NSString *t = b.accessibilityLabel ?: b.title ?: b.primaryAction.title;
                if ([t isEqualToString:@"New"]) {
                    g_prepNewButton = b;
                    ok = YES;
                    break;
                }
            }
        });
        writeLine(outFd, ok ? @"OK PREP_SHEET" : @"FAIL PREP_SHEET no_new_btn");
        return;
    }

    if (strcmp(cmd, "OPEN_SHEET") == 0) {
        onMainSync(^{
            UIBarButtonItem *b = g_prepNewButton;
            if (b.primaryAction) {
                [b.primaryAction performWithSender:b target:nil];
            }
        });
        for (int i = 0; i < 40; i++) {
            __block BOOL shown = NO;
            onMainSync(^{
                UIViewController *r = benchWindow().rootViewController;
                shown = (r.presentedViewController != nil) || (benchNav().presentedViewController != nil);
            });
            if (shown) break;
            usleep(20000);
        }
        if (!waitTransitionSettled(0.45)) {
            writeLine(outFd, @"FAIL OPEN_SHEET transition_timeout");
            return;
        }
        __block BOOL shown = NO;
        onMainSync(^{
            UIViewController *r = benchWindow().rootViewController;
            shown = (r.presentedViewController != nil) || (benchNav().presentedViewController != nil);
        });
        writeLine(outFd, shown ? @"DONE OPEN_SHEET" : @"FAIL OPEN_SHEET not_presented");
        return;
    }

    if (strcmp(cmd, "RESET_SHEET") == 0) {
        onMainSync(^{
            g_prepNewButton = nil;
            UIViewController *r = benchWindow().rootViewController;
            UIViewController *p = r.presentedViewController ?: benchNav().presentedViewController;
            if (p) {
                [p dismissViewControllerAnimated:NO completion:nil];
            }
        });
        if (!waitForTwoFrames(outFd)) return;
        usleep(350000);
        writeLine(outFd, @"OK RESET_SHEET");
        return;
    }

    if (strcmp(cmd, "PREP_SEARCH") == 0) {
        __block BOOL ok = NO;
        onMainSync(^{
            UINavigationController *nav = benchNav();
            UISearchController *sc = nav.topViewController.navigationItem.searchController;
            if (sc) {
                g_prepSearchController = sc;
                sc.active = YES;
                [sc.searchBar.searchTextField becomeFirstResponder];
                ok = YES;
            }
        });
        if (!waitForTwoFrames(outFd)) return;
        usleep(500000);
        writeLine(outFd, ok ? @"OK PREP_SEARCH" : @"FAIL PREP_SEARCH no_search");
        return;
    }

    if (strcmp(cmd, "SEARCH_20") == 0) {
        for (NSUInteger i = 0; i < kQuery.length; i++) {
            NSString *ch = [kQuery substringWithRange:NSMakeRange(i, 1)];
            onMainSync(^{
                UISearchController *sc = g_prepSearchController;
                [sc.searchBar.searchTextField insertText:ch];
            });
            // Realistic rapid typing cadence (~50 ms / char = 20 chars/sec)
            usleep(50000);
        }
        if (!waitForTwoFrames(outFd)) return;
        usleep(400000);
        writeLine(outFd, @"TYPED SEARCH_20");
        return;
    }

    if (strcmp(cmd, "VERIFY_SEARCH") == 0) {
        verifySearch(outFd);
        return;
    }

    if (strcmp(cmd, "RESET_SEARCH") == 0) {
        onMainSync(^{
            UISearchController *sc = g_prepSearchController;
            if (sc) {
                sc.searchBar.text = @"";
                [sc.searchResultsUpdater updateSearchResultsForSearchController:sc];
                [sc.searchBar.searchTextField resignFirstResponder];
                sc.active = NO;
            }
            g_prepSearchController = nil;
        });
        if (!waitForTwoFrames(outFd)) return;
        usleep(450000);
        confirmPortrait(outFd, @"RESET_SEARCH");
        return;
    }

    if (strcmp(cmd, "ROTATE") == 0) {
        __block CGSize beforeSz = CGSizeZero;
        onMainSync(^{
            UIWindow *win = benchWindow();
            beforeSz = win.bounds.size;
            UIWindowSceneGeometryPreferencesIOS *p = [[UIWindowSceneGeometryPreferencesIOS alloc]
                initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscapeRight];
            [win.windowScene requestGeometryUpdateWithPreferences:p errorHandler:^(NSError *e) {
                (void)e;
            }];
        });
        for (int i = 0; i < 60; i++) {
            __block BOOL turned = NO;
            onMainSync(^{
                CGSize sz = benchWindow().bounds.size;
                turned = (sz.width > sz.height);
            });
            if (turned) break;
            usleep(25000);
        }
        if (!waitTransitionSettled(0.50)) {
            writeLine(outFd, @"FAIL ROTATE transition_timeout");
            return;
        }
        __block CGSize afterSz = CGSizeZero;
        onMainSync(^{ afterSz = benchWindow().bounds.size; });
        writeLine(outFd, (beforeSz.height > beforeSz.width && afterSz.width > afterSz.height)
            ? [NSString stringWithFormat:@"DONE ROTATE %.0fx%.0f->%.0fx%.0f", beforeSz.width, beforeSz.height, afterSz.width, afterSz.height]
            : [NSString stringWithFormat:@"FAIL ROTATE %.0fx%.0f->%.0fx%.0f", beforeSz.width, beforeSz.height, afterSz.width, afterSz.height]);
        return;
    }

    if (strcmp(cmd, "RESET_ROTATE") == 0) {
        onMainSync(^{
            UIWindow *win = benchWindow();
            UIWindowSceneGeometryPreferencesIOS *p = [[UIWindowSceneGeometryPreferencesIOS alloc]
                initWithInterfaceOrientations:UIInterfaceOrientationMaskPortrait];
            [win.windowScene requestGeometryUpdateWithPreferences:p errorHandler:^(NSError *e) {
                (void)e;
            }];
        });
        __block BOOL back = NO;
        for (int i = 0; i < 60; i++) {
            onMainSync(^{
                CGSize sz = benchWindow().bounds.size;
                back = (sz.height > sz.width);
            });
            if (back) break;
            usleep(25000);
        }
        if (!back) {
            writeLine(outFd, @"FAIL RESET_ROTATE portrait_timeout");
            return;
        }
        if (!waitTransitionSettled(0.45)) {
            writeLine(outFd, @"FAIL RESET_ROTATE transition_timeout");
            return;
        }
        confirmPortrait(outFd, @"RESET_ROTATE");
        return;
    }

    if (strcmp(cmd, "QUIT") == 0) {
        writeLine(outFd, @"BYE");
        usleep(50000);
        _exit(0);
    }

    writeLine(outFd, [NSString stringWithFormat:@"FAIL UNKNOWN %s", cmd]);
}

static void benchLoop(void) {
    NSString *inPath = benchArg(@"--bench-in");
    NSString *outPath = benchArg(@"--bench-out");
    if (!inPath || !outPath) return;

    int outFd = open(outPath.UTF8String, O_WRONLY);
    int inFd = open(inPath.UTF8String, O_RDONLY);
    if (outFd < 0 || inFd < 0) return;

    // Both apps signal on the next display tick after the list is ready.
    // The host timestamps and samples counters immediately on FIFO receipt.
    NSString *mode = NSProcessInfo.processInfo.environment[@"BK_TILED_SCROLL"];
    BOOL tiled = mode.boolValue;
    dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC);
    BOOL ready = NO;
    while (waitFramesUntil(1, deadline)) {
        if (listReady(tiled)) {
            ready = waitFramesUntil(1, deadline);
            break;
        }
    }
    if (!ready) {
        writeLine(outFd, @"FAIL LAUNCH list_frame_timeout");
        close(inFd);
        close(outFd);
        return;
    }
    writeLine(outFd, [NSString stringWithFormat:@"FIRST_FRAME %d", getpid()]);

    // 2. Block on command FIFO (0 instructions while idle!)
    char line[256];
    while (readLine(inFd, line, sizeof(line))) {
        if (line[0] == 0) continue;
        __block BOOL active = NO;
        onMainSync(^{
            active = benchWindow().windowScene.activationState == UISceneActivationStateForegroundActive;
        });
        if (!active) {
            writeLine(outFd, @"FAIL app_left_foreground");
            break;
        }
        handleCommand(line, outFd);
    }
    close(inFd);
    close(outFd);
}

__attribute__((constructor)) static void benchStart(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool { benchLoop(); }
    });
}
