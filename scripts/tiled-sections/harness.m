// Linked into the app of scripts/test-ios-tiled-jumps.sh --sections: the looks and moves of tiled-jumps, on a list with
// many sections. Rows and headers must be in their places, in tiles and for VoiceOver, wherever the list stands and
// whatever happens to a section in the middle, and a tick that needs no new tile must not ask the app for a row.
#define TILE_SECTIONS 1
#include "../tiled-jumps/harness.m"

static int g_counts[100], g_sections = 100;
static double g_scale = 1.0;

/// As UIKit has them: a header, and what is between a card and the next header, without and with a footer.
static const double kHeader = 40.3, kGap = 17.7, kFooterGap = 47.4;
/// Where a section starts, below the first one.
static double sectionTop(int k, double rowH) {
    double y = 0.0;
    for (int i = 0; i < k; i++) if (g_counts[i] > 0) y += kHeader + g_counts[i] * rowH + (i % 10 == 4 ? kFooterGap : kGap);
    return y;
}

/// Counts the rows and headers on screen that are missing, twice there or somewhere else than they should be.
static int wrongRows(UIScrollView *sv) {
    BKIOSCanvasView *canvas = [sv valueForKey:@"bkCanvasView"];
    if ([[canvas valueForKey:@"_tileHitAxStale"] boolValue]) return -1;
    double top = [canvas convertPoint:CGPointZero fromView:sv].y, rowH = 0.0;
    NSMutableDictionary<NSString *, NSNumber *> *at = [NSMutableDictionary dictionary];
    int wrong = 0;
    for (UIAccessibilityElement *el in canvas.accessibilityElements) {
        int k = -1, n = -1, of = -1;
        if (![el isKindOfClass:UIAccessibilityElement.class]) continue;
        CGRect f = el.accessibilityFrameInContainerSpace;
        NSString *name = nil;
        if (sscanf(el.accessibilityLabel.UTF8String ?: "", "Row %d/%d of %d", &k, &n, &of) == 3) {
            name = [NSString stringWithFormat:@"%d/%d", k, n];
            rowH = f.size.height;
            if (k < 0 || k >= g_sections || of != g_counts[k]) wrong++;
        } else if (sscanf(el.accessibilityLabel.UTF8String ?: "", "Section %d", &k) == 1) {
            name = [NSString stringWithFormat:@"%d", k];
        }
        if (!name) continue;
        if (at[name]) wrong++;
        at[name] = @(CGRectGetMinY(f));
    }
    if (rowH < 1.0) return -2;
    double seen0 = sv.contentOffset.y + sv.adjustedContentInset.top;
    double seen1 = sv.contentOffset.y + sv.bounds.size.height - sv.adjustedContentInset.bottom;
    if (g_scale == 1.0) {
        for (int k = 0; k < g_sections; k++) {
            if (g_counts[k] == 0) continue;
            double y = sectionTop(k, rowH);
            if (y > seen1) break;
            for (int n = -1; n < g_counts[k]; n++) { // -1 is the header
                double ry = n < 0 ? y + 10.0 : y + kHeader + n * rowH, h = n < 0 ? 22.0 : rowH; // of a header the words
                if (ry < seen0 || ry + h > seen1) continue;
                NSNumber *has = at[n < 0 ? [NSString stringWithFormat:@"%d", k] : [NSString stringWithFormat:@"%d/%d", k, n]];
                if (!has || fabs(has.doubleValue - (top + ry)) > 1.0) wrong++;
            }
        }
        double end = sectionTop(g_sections, rowH) - kGap;
        if (sv.contentSize.height < end || sv.contentSize.height > end + 40.0 + sv.bounds.size.height) wrong++;
        return wrong;
    }
    // With larger text the headers have a height of their own: what is on screen must follow on from itself.
    NSArray<NSString *> *names = [at keysSortedByValueUsingSelector:@selector(compare:)];
    for (NSUInteger i = 1; i < names.count; i++) {
        int k = 0, n = -1, k0 = 0, n0 = -1;
        sscanf(names[i].UTF8String, "%d/%d", &k, &n);
        sscanf(names[i - 1].UTF8String, "%d/%d", &k0, &n0);
        double gap = at[names[i]].doubleValue - at[names[i - 1]].doubleValue;
        BOOL next = k == k0 ? n == n0 + 1 : (n == -1 && n0 == g_counts[k0] - 1 && k == k0 + 1);
        if (!next || (n0 >= 0 && n > 0 && fabs(gap - rowH) > 1.0) || gap < 20.0 || gap > rowH + 130.0) wrong++;
    }
    if (names.count == 0 || at[names.firstObject].doubleValue > top + seen0 + 90.0 || at[names.lastObject].doubleValue < top + seen1 - 190.0) wrong++;
    return wrong;
}

static double g_rowH;
/// Puts row `n` of section `k` a third down the screen.
static void toRow(int k, int n) {
    jump(0, sectionTop(k, g_rowH) + kHeader + n * g_rowH - 300.0, NO);
    settle();
}

static void changed(NSString *button, int k, int count) { g_counts[k] = count; press(button); }

static int rowsBuilt(void) {
    press(@"Built");
    __block int n = -1;
    onMain(^{
        UINavigationController *nav = controller(UINavigationController.class);
        sscanf((nav.topViewController.navigationItem.title ?: nav.topViewController.title).UTF8String ?: "", "Built %d", &n);
    });
    return n;
}
static void must(BOOL ok, NSString *what) {
    g_checks++;
    if (!ok) g_bad++;
    say([NSString stringWithFormat:@"%@ %@", ok ? @"ok  " : @"BAD ", what]);
}

static UIFont *(*g_preferred)(id, SEL, UIFontTextStyle);
static UIFont *largerFont(id self, SEL cmd, UIFontTextStyle style) {
    UIFont *f = g_preferred(self, cmd, style);
    return [f fontWithSize:f.pointSize * g_scale];
}
static void textSize(double scale) {
    onMain(^{
        if (!g_preferred) {
            Method m = class_getClassMethod(UIFont.class, @selector(preferredFontForTextStyle:));
            g_preferred = (UIFont *(*)(id, SEL, UIFontTextStyle))method_setImplementation(m, (IMP)largerFont);
        }
        g_scale = scale;
        [NSNotificationCenter.defaultCenter postNotificationName:UIContentSizeCategoryDidChangeNotification object:nil];
    });
    settle();
}

/// Nothing asks the app for a row while no new tile comes into sight, and a new tile only for its own rows. Without tiles
/// every step is a new frame, which needs the rows on screen.
static void checkWork(void) {
    toRow(60, 100);
    crawl(0, 1.0, 60); // brings the tiles that a slow move looks ahead for
    crawl(0, -1.0, 60);
    int before = rowsBuilt(), tap = rowsBuilt() - before;
    must(tap > 0 && tap < 120, [NSString stringWithFormat:@"a tap: %d rows built", tap]);
    before = rowsBuilt();
    rest(0.5);
    must(rowsBuilt() - before == tap, @"at rest: no rows built");
    before = rowsBuilt();
    int tiles = atomic_load(&g_drawn);
    crawl(0, 1.0, 40);
    crawl(0, -1.0, 40);
    int built = rowsBuilt() - before - tap;
    tiles = atomic_load(&g_drawn) - tiles;
    // The end of a move puts the places for VoiceOver right, once
    must(!g_tiled || built <= 2 * tap + 40 * tiles, [NSString stringWithFormat:@"80 small steps: %d rows built, %d tiles drawn", built, tiles]);
    before = rowsBuilt();
    tiles = atomic_load(&g_drawn);
    flick(0, 400.0);
    settle();
    built = rowsBuilt() - before - tap;
    tiles = atomic_load(&g_drawn) - tiles;
    must(!g_tiled || (tiles > 10 && built < 40 * tiles), [NSString stringWithFormat:@"a flick: %d rows built, %d tiles drawn", built, tiles]);
}

static int g_refreshes;
static void (*g_refresh)(id, SEL, id);
static void countRefresh(id self, SEL cmd, id link) { g_refreshes++; g_refresh(self, cmd, link); }

/// The readout of the scroll log, for a scroll that UIKit moves itself.
static void checkLog(void) {
    if (!g_tiled) return;
    toRow(20, 10);
    __block double from = 0;
    onMain(^{
        bk_scroll_log_set_enabled(1u);
        g_link.paused = YES; // its looks at the pixels would make frames late
        UIScrollView *sv = list(0);
        from = sv.contentOffset.y;
        [sv.delegate scrollViewWillBeginDragging:sv];
        [sv setContentOffset:CGPointMake(0, from + 5000.0) animated:YES];
    });
    settle();
    rest(0.3);
    onMain(^{
        char buf[512] = {0};
        (void)bk_scroll_log_last_summary((uint8_t *)buf, sizeof buf - 1);
        say([NSString stringWithFormat:@"note: %@", [[NSString stringWithUTF8String:buf] stringByReplacingOccurrencesOfString:@"\n" withString:@" | "]]);
        unsigned nr = 0, shown = 0, due = 0, over = 0, late = 0, rep = 0, drop = 0, miss = 0, tiles = 0;
        double hz = 0, pt = 0, s = 0, med = 0, most = 0, app = 0, tile = 0, rms = 0;
        int got = sscanf(buf, "Scroll #%u · %lfHz · %u/%uf · %lfpt (%lfs)\nwork %lf/%lfms (app %lf tiles %lf) · %u over\nlate %u rep %u drop %u · rms %lf · miss %u/%u",
                         &nr, &hz, &shown, &due, &pt, &s, &med, &most, &app, &tile, &over, &late, &rep, &drop, &rms, &miss, &tiles);
        must(got == 17, [NSString stringWithFormat:@"the scroll log has three lines that say everything (%d of 17 numbers)", got]);
        must(shown > 5 && shown <= due && due == shown + drop && fabs(pt - 5000.0) < 60.0 && s > 0.1 && s < 10.0,
             [NSString stringWithFormat:@"the scroll log follows a tiled list: %u of %u frames, %.0f pt in %.2f s", shown, due, pt, s]);
        must(tiles > 5 && miss == 0 && most > 0 && fabs(app + tile - most) < 0.11 && med <= most && tile > 0,
             [NSString stringWithFormat:@"the scroll log splits the longest tick: %.1f ms = %.1f app + %.1f tiles", most, app, tile]);
        NSMutableArray *huds = [NSMutableArray array];
        collect(mainWindow(), NSClassFromString(@"BKScrollLogHUDView"), huds);
        NSString *full = [huds.firstObject valueForKey:@"fullReport"];
        [full writeToFile:outFile(@"scroll-log.csv") atomically:YES encoding:NSUTF8StringEncoding error:nil];
        savePicture(@"scroll-log");
        NSUInteger table = 0, moves = 0;
        double lastY = 0;
        for (NSString *l in [full componentsSeparatedByString:@"\n"]) {
            NSArray<NSString *> *c = [l componentsSeparatedByString:@","];
            if (c.count != 13 || [l hasPrefix:@"seq"]) continue;
            if (table++ > 0 && fabs(c[4].doubleValue - lastY) > 0.5) moves++;
            lastY = c[4].doubleValue;
        }
        must(table >= shown && moves > 5, [NSString stringWithFormat:@"the table of the scroll log has %lu rows, the list moves in %lu", (unsigned long)table, (unsigned long)moves]);
    });
    // Nothing says when a scroll ends that moves nothing. The log must not go on asking for frames then.
    onMain(^{
        g_refresh = (void (*)(id, SEL, id))rest_replace(NSClassFromString(@"BKScrollLogTicker"), @"onRefresh:", (IMP)countRefresh);
        [list(0).delegate scrollViewWillBeginDragging:list(0)];
    });
    rest(1.8);
    int seen = g_refreshes;
    rest(0.3);
    onMain(^{
        must(seen > 0 && g_refreshes == seen, [NSString stringWithFormat:@"the scroll log lets go of a list that does not move, after %d frames", seen]);
        bk_scroll_log_set_enabled(0u);
        g_link.paused = NO;
    });
    rest(0.1);
}

static void run(void) {
    onMain(^{ rest_start(); });
    for (int k = 0; k < 100; k++) g_counts[k] = 300;
    settle();
#if TARGET_OS_MACCATALYST
    beAnIPhone(NO);
#endif
    onMain(^{
        g_watcher = [TileJumpWatcher new];
        CADisplayLink *l = [CADisplayLink displayLinkWithTarget:g_watcher selector:@selector(frame:)];
        [l addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        g_link = l;
        for (UIAccessibilityElement *el in [(UIView *)[list(0) valueForKey:@"bkCanvasView"] accessibilityElements])
            if ([el.accessibilityLabel hasPrefix:@"Row 0/0 "]) g_rowH = el.accessibilityFrameInContainerSpace.size.height;
    });
    must(g_rowH > 20.0, [NSString stringWithFormat:@"a row is %.0f pt high", g_rowH]);
    check(@"launch");
    toRow(0, 270); check(@"past the 256th row of the first section");
    toRow(1, 0); check(@"the second header");
    toRow(1, 280); check(@"past the 256th row of the second section");
    toRow(77, 256); check(@"past the 256th row far down");
    toRow(5, 0); check(@"below a footer");
    for (int j = 0; j < 4; j++) flick(0, 300.0);
    check(@"after 4 flicks down");
    for (int j = 0; j < 2; j++) flick(0, -300.0);
    check(@"after 2 flicks up");
    jump(0, 1000000.0, YES); settle(); check(@"animated scroll far down");
    jump(0, endOf(0), NO); settle(); check(@"the end");
    statusBarTap(0); check(@"status bar tap");
    toRow(50, 290); changed(@"Insert", 50, 307); check(@"rows inserted on screen");
    toRow(52, 0); changed(@"Insert", 50, 314); check(@"rows inserted above the screen");
    changed(@"Delete", 50, 0); check(@"a section above emptied");
    toRow(51, 0); check(@"the header after the empty section");
    toRow(20, 5); changed(@"Insert", 50, 7); check(@"rows inserted below the screen");
    toRow(50, 3); check(@"the short section");
    toRow(80, 280); g_sections = 1; press(@"One"); check(@"one section left, from far down");
    g_sections = 100; press(@"One"); check(@"all sections back");
    toRow(60, 270); textSize(1.4); check(@"larger text far down");
    jump(0, 900000.0, NO); settle(); check(@"larger text, another place");
    jump(0, 0.0, NO); settle(); check(@"larger text, the top");
    textSize(1.0); check(@"the usual text again");
    toRow(33, 299); check(@"the usual text, further down");
    checkWork();
    check(@"after the counting");
    checkLog();
    watchAndFinish();
}
