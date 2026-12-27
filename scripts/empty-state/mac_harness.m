// Loaded into the app of scripts/test-mac-empty-state.sh. Resizes its windows, scrolls, and looks at what is really there:
// the ink of the section headers in the tiles, AppKit's own buttons, and what VoiceOver is given to read.
// BK_EMPTY_SHOTS=DIR keeps a picture of the window at each stage.
#import <Cocoa/Cocoa.h>
#import <IOSurface/IOSurfaceRef.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>

static int g_bad;
static BOOL g_tiled;
static NSWindow *g_win;

@interface NSView (BKCanvasView)
- (BOOL)isDisplayLinkPaused;
@end

static void on(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }
static void rest(double s) { usleep((useconds_t)(s * 1e6)); }
static void check(BOOL ok, NSString *what) {
    if (!ok) g_bad++;
    printf("%s %s\n", ok ? "ok  " : "BAD ", what.UTF8String);
    fflush(stdout);
}

static void collect(NSView *v, Class cls, NSMutableArray *out) {
    if (v.hidden) return;
    if ([v isKindOfClass:cls]) [out addObject:v];
    for (NSView *s in v.subviews) collect(s, cls, out);
}
static NSArray *all(NSWindow *w, NSString *cls) {
    NSMutableArray *out = [NSMutableArray array];
    collect(w.contentView.superview, NSClassFromString(cls), out);
    return out;
}
static NSView *canvas(NSWindow *w) { return all(w, @"BKCanvasView").firstObject; }
/// The page's own scroll view, not the sidebar's.
static NSScrollView *page(void) {
    for (NSScrollView *s in all(g_win, @"NSScrollView")) if (![s.documentView isKindOfClass:NSTableView.class] && s.documentView.frame.size.height > 300.0 && s.frame.size.width > 200.0) return s;
    return nil;
}
static NSRect inWindow(NSView *v) { return [v convertRect:v.bounds toView:nil]; }

static void shot(NSWindow *w, NSString *name) {
    const char *dir = getenv("BK_EMPTY_SHOTS");
    CGImageRef (*picture)(CGRect, uint32_t, uint32_t, uint32_t) = (CGImageRef (*)(CGRect, uint32_t, uint32_t, uint32_t))dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    if (!dir || !picture) return;
    on(^{
        CGImageRef img = picture(CGRectNull, 1u << 3, (uint32_t)w.windowNumber, 1u); // this window alone, without its shadow
        if (!img) return;
        NSString *path = [NSString stringWithFormat:@"%s/%s-%@.png", dir, g_tiled ? "tiles" : "plain", name];
        [[[[NSBitmapImageRep alloc] initWithCGImage:img] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
        CGImageRelease(img);
    });
}

/// The frames in the window of everything VoiceOver finds with this role whose label starts so.
static NSArray<NSValue *> *spoken(NSWindow *w, NSAccessibilityRole role, NSString *start) {
    NSMutableArray *out = [NSMutableArray array];
    for (id<NSAccessibility> e in canvas(w).accessibilityChildren) {
        if (![e.accessibilityRole isEqual:role] || ![e.accessibilityLabel hasPrefix:start]) continue;
        [out addObject:[NSValue valueWithRect:[w convertRectFromScreen:e.accessibilityFrame]]];
    }
    return out;
}

static void resize(NSWindow *w, double width, double height) {
    on(^{ NSRect f = w.frame; f.size = NSMakeSize(width, height); [w setFrame:f display:YES]; });
    rest(0.25);
}
static void destination(NSInteger row) {
    on(^{
        NSOutlineView *o = all(g_win, @"NSOutlineView").firstObject;
        NSInteger first = [o parentForItem:[o itemAtRow:0]] || ![o isExpandable:[o itemAtRow:0]] ? 0 : 1; // under a heading
        [o selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)(first + row)] byExtendingSelection:NO];
    });
    rest(0.4);
}
static void scrollFor(double y, double seconds) {
    on(^{
        NSScrollView *s = page();
        double max = s.documentView.frame.size.height - s.contentView.bounds.size.height;
        [s.contentView scrollToPoint:NSMakePoint(0.0, fmin(y, max))];
        [s reflectScrolledClipView:s.contentView];
    });
    rest(seconds);
}
static void scrollTo(double y) { scrollFor(y, 0.25); }

/// The empty state of one place in the window: each text is read once and whole, and AppKit's button is below them, in the
/// middle, and 20 pt from the sides of its pane.
static void look(NSWindow *w, NSString *place, NSString *when) {
    on(^{
        NSString *t = [place stringByAppendingString:@": nothing"], *s = [place stringByAppendingString:@": Shared"];
        NSArray<NSValue *> *title = spoken(w, NSAccessibilityStaticTextRole, t), *sub = spoken(w, NSAccessibilityStaticTextRole, s), *any = spoken(w, NSAccessibilityStaticTextRole, [place stringByAppendingString:@":"]);
        NSButton *btn = nil;
        for (NSButton *b in all(w, @"NSButton")) if ([b.title hasPrefix:[place stringByAppendingString:@": Share"]] || [b.accessibilityLabel hasPrefix:[place stringByAppendingString:@": Share"]]) btn = b;
        if (title.count != 1 || sub.count != 1 || any.count != 2 || !btn) {
            check(NO, [NSString stringWithFormat:@"%@ %@: %lu titles, %lu subtitles, %lu texts, %@", place, when, title.count, sub.count, any.count, btn ? @"a button" : @"no button"]);
            return;
        }
        NSRect a = title[0].rectValue, b = sub[0].rectValue, c = inWindow(btn);
        // The texts' width is their pane's without the margins
        double left = NSMinX(a), right = NSMaxX(a), mid = (left + right) / 2.0;
        BOOL below = NSMinY(a) >= NSMaxY(b) && NSMinY(b) >= NSMaxY(c) + 4.0;
        BOOL inside = NSMinX(c) >= left - 0.5 && NSMaxX(c) <= right + 0.5 && fabs(NSMidX(c) - mid) < 1.0 && left >= 20.0 && right <= w.contentView.frame.size.width - 20.0 + 0.5;
        check(below && inside, [NSString stringWithFormat:@"%@ %@: title %.0f high, subtitle %.0f high, button %.0f pt below, %.0f of %.0f pt wide", place, when, a.size.height, b.size.height, NSMinY(b) - NSMaxY(c), c.size.width, right - left]);
    });
}

/// How far right the ink of a line at `y` in the list goes, by the pixels of its tiles, or -1 without a tile.
static double inkEnd(NSScrollView *sv, double y0, double y1) {
    double scale = sv.window.backingScaleFactor, end = -1.0;
    for (CALayer *t in sv.documentView.layer.sublayers) {
        if (t.hidden || !t.contents || CFGetTypeID((__bridge CFTypeRef)t.contents) != IOSurfaceGetTypeID() || CGRectGetMaxY(t.frame) <= y0 || t.frame.origin.y >= y1) continue;
        IOSurfaceRef surf = (__bridge IOSurfaceRef)t.contents;
        IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL);
        const uint8_t *base = IOSurfaceGetBaseAddress(surf);
        size_t stride = IOSurfaceGetBytesPerRow(surf);
        int w = (int)IOSurfaceGetWidth(surf), h = (int)IOSurfaceGetHeight(surf);
        if (end < 0.0) end = 0.0;
        for (int y = MAX(0, (int)((y0 - t.frame.origin.y) * scale)); y < h && y < (int)((y1 - t.frame.origin.y) * scale); y++) {
            const uint8_t *p = base + (size_t)y * stride;
            for (int x = w - 1; x > (int)(end * scale); x--) if (abs(p[x * 4 + 1] - p[5]) + abs(p[x * 4 + 3] - p[7]) > 40) { end = (x + 1) / scale; break; }
        }
        IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
    }
    return end;
}

/// All headers on screen, each 26 pt above the five rows of its section, which are 52 pt high.
static void headers(NSString *when) {
    on(^{
        NSScrollView *sv = page();
        double w = sv.documentView.frame.size.width, section = 26.0 + 5.0 * 52.0;
        double top = sv.contentView.bounds.origin.y, h = sv.contentView.bounds.size.height, ends[2] = {-1.0, -1.0};
        int shown = 0, heard = 0;
        // As SwiftUI's: the text is the label, there is no value, and nothing to press
        BOOL plain = YES;
        for (id<NSAccessibility> e in canvas(g_win).accessibilityChildren) {
            if ([e.accessibilityRole isEqual:@"AXHeading"] && (e.accessibilityLabel.length == 0 || e.accessibilityValue || [e isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)])) plain = NO;
        }
        NSRect vis = inWindow(sv.contentView);
        for (int i = 0; i < 400; i++) {
            double y = 8.0 + i * section;
            if (y < top + 60.0 || y + 26.0 > top + h) continue;
            if (g_tiled) ends[i % 2] = inkEnd(sv, y + 3.0, y + 22.0);
            // VoiceOver has every header once, whole and at its place. Without tiles it is as wide as it is drawn
            int found = 0;
            for (NSValue *v in spoken(g_win, @"AXHeading", i % 2 ? @"Kitchen\nWindow" : @"Shared with")) {
                if (fabs(NSMaxY(vis) - (y - top) - 4.0 - NSMaxY(v.rectValue)) >= 2.0) continue;
                found++;
                if (!g_tiled) ends[i % 2] = NSMaxX(v.rectValue) - NSMinX(vis);
            }
            shown++;
            if (found == 1) heard++;
        }
        // "Kitchen...", not "KitchenWindow"
        BOOL ok = plain && shown > 0 && heard == shown && ends[0] > w - 100.0 && ends[0] <= w - 17.5 && ends[1] > 60.0 && ends[1] < 82.0;
        check(ok, [NSString stringWithFormat:@"headers %@: in %.0f pt the long one ends at %.1f, the one with a line break at %.1f, VoiceOver finds %d of %d headings%@", when, w, ends[0], ends[1], heard, shown, plain ? @"" : @", one with a value or a press"]);
    });
}

/// What is wrong with the order in which VoiceOver reads the list, or nil: each header on screen once, right before the
/// first row of its section, and none left over from where the list was before.
static NSString *readingFault(void) {
    NSScrollView *sv = page();
    double top = sv.contentView.bounds.origin.y, h = sv.contentView.bounds.size.height;
    int least = 0, most = 0, texts = 0, rows = 0, header = -1, last = -1; // the header just read, and the last row
    for (int i = 0; i < 400; i++) {
        double y = 8.0 + i * (26.0 + 5.0 * 52.0) + 4.0, seen = fmin(y + 15.0, top + h) - fmax(y, top);
        if (seen > 0.0) most++;
        if (seen > 2.0) least++;
    }
    for (id<NSAccessibility> e in canvas(g_win).accessibilityChildren) {
        NSString *label = e.accessibilityLabel;
        if ([e.accessibilityRole isEqual:@"AXHeading"] != ([label isEqual:@"Kitchen\nWindow"] || [label hasPrefix:@"Shared with"])) return [NSString stringWithFormat:@"%@ is %@", label, e.accessibilityRole];
        int odd = [label isEqual:@"Kitchen\nWindow"] ? 1 : [label hasPrefix:@"Shared with"] ? 0 : -1;
        if (odd >= 0) {
            texts++;
            if (header >= 0) return @"two headers in a row";
            if (last >= 0 && (last % 5 != 4 || (last / 5 + 1) % 2 != odd)) return [NSString stringWithFormat:@"a wrong header after Row %d", last];
            header = odd;
        } else if ([label hasPrefix:@"Row "]) {
            int row = [label substringFromIndex:4].intValue;
            rows++;
            if (last >= 0 && row != last + 1) return [NSString stringWithFormat:@"Row %d after Row %d", row, last];
            if (header >= 0 && (row % 5 != 0 || row / 5 % 2 != header)) return [NSString stringWithFormat:@"a wrong header before Row %d", row];
            if (header < 0 && last >= 0 && row % 5 == 0) return [NSString stringWithFormat:@"no header before Row %d", row];
            last = row;
            header = -1;
        }
    }
    if (rows == 0 || texts < least || texts > most) return [NSString stringWithFormat:@"%d headers and %d rows, where %d to %d headers are on screen", texts, rows, least, most];
    return nil;
}

/// All the way through the 400 sections and back up in uneven steps.
static void readingOrder(void) {
    resize(g_win, 760.0, 700.0);
    int places = 0, bad = 0;
    for (int i = 0; i < 60; i++) {
        double y = i < 40 ? i * 2931.0 : (60 - i) * 5417.0;
        scrollFor(y, 0.05);
        __block NSString *fault;
        on(^{ fault = readingFault(); });
        places++;
        if (fault && bad++ < 5) printf("     scrolled %.0f: %s\n", y, fault.UTF8String);
    }
    check(bad == 0, [NSString stringWithFormat:@"VoiceOver reads every header once and before its rows in %d of %d places", places - bad, places]);
}

/// A long list below an empty state: its rows fill the page wherever it is scrolled to, and then the app rests.
static void lists(void) {
    destination(3);
    for (NSNumber *w in @[@620, @1000]) for (NSNumber *y in @[@0, @600, @30000]) {
        resize(g_win, w.doubleValue, 520.0);
        scrollTo(y.doubleValue);
        if (y.doubleValue == 0.0) look(g_win, @"List", [NSString stringWithFormat:@"in %@", w]);
        __block double top = 1e9, end = -1e9, h = 0.0;
        on(^{
            NSRect vis = inWindow(page().contentView);
            h = vis.size.height;
            for (id<NSAccessibility> e in canvas(g_win).accessibilityChildren) {
                if (![e.accessibilityLabel hasPrefix:@"Row "]) continue;
                NSRect r = [g_win convertRectFromScreen:e.accessibilityFrame];
                top = fmin(top, NSMaxY(vis) - NSMaxY(r));
                end = fmax(end, NSMaxY(vis) - NSMinY(r));
            }
        });
        rest(0.5);
        __block BOOL still;
        on(^{ still = [canvas(g_win) isDisplayLinkPaused]; });
        BOOL ok = still && (y.doubleValue == 0.0 || (top < 60.0 && end > h - 60.0));
        check(ok, [NSString stringWithFormat:@"List in %@, scrolled %.0f: rows from %.0f to %.0f of %.0f, %@", w, y.doubleValue, top, end, h, still ? @"at rest" : @"still drawing"]);
        shot(g_win, [NSString stringWithFormat:@"list-%@-%.0f", w, y.doubleValue]);
    }
}

/// The titles of a form's sections are headings, as SwiftUI's: the text is the label, there is no value, and nothing to
/// press. Its rows and footers are texts.
static void formHeadings(NSWindow *w, NSString *place) {
    __block NSString *fault = nil;
    on(^{
        NSCountedSet *roles = [NSCountedSet set];
        for (id<NSAccessibility> e in canvas(w).accessibilityChildren) {
            NSString *l = e.accessibilityLabel;
            BOOL title = [l hasPrefix:[place stringByAppendingString:@" title"]], heading = [e.accessibilityRole isEqual:@"AXHeading"];
            if (![l hasPrefix:[place stringByAppendingString:@" "]]) { if (heading && ![l containsString:@" title"]) fault = [NSString stringWithFormat:@"%@ is a heading", l]; continue; }
            if (heading != title || (!title && ![e.accessibilityRole isEqual:NSAccessibilityStaticTextRole])) fault = [NSString stringWithFormat:@"%@ is %@", l, e.accessibilityRole];
            if (title && (e.accessibilityValue || NSIsEmptyRect(e.accessibilityFrame) || [e isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)])) fault = [l stringByAppendingString:@" has a value or a press, or no place"];
            [roles addObject:title ? @"title" : @"text"];
        }
        if (!fault && ([roles countForObject:@"title"] != 2 || [roles countForObject:@"text"] != 3)) fault = [NSString stringWithFormat:@"%lu titles and %lu texts", [roles countForObject:@"title"], [roles countForObject:@"text"]];
    });
    check(!fault, [NSString stringWithFormat:@"%@: VoiceOver has the titles of a form as headings, and only those%@", place, fault ? [@": " stringByAppendingString:fault] : @""]);
}

/// The page with its inspector, a pushed page, a sheet and a cover. Each has a button that leads to the next.
static void forms(void) {
    destination(4);
    resize(g_win, 1000.0, 640.0);
    formHeadings(g_win, @"Inspector"); // beside the page
    for (NSString *place in @[@"Page", @"Pushed", @"Sheet", @"Cover"]) {
        __block NSWindow *w = nil;
        on(^{ w = g_win.attachedSheet ?: g_win; });
        formHeadings(w, place);
        shot(w, [@"form-" stringByAppendingString:place]);
        on(^{ for (NSButton *b in all(w, @"NSButton")) if ([b.title isEqual:[place stringByAppendingString:@": Next"]]) { [b performClick:nil]; return; } check(NO, [place stringByAppendingString:@" has no button"]); });
        rest(1.0);
    }
}

static void end(void) {
    printf(g_bad ? "EMPTY_STATE_FAIL\n" : "EMPTY_STATE_PASS\n");
    fflush(stdout);
    _exit(g_bad ? 1 : 0);
}

static void run(void) {
    g_tiled = atoi(getenv("BK_TILED_SCROLL") ?: "0") != 0;
    rest(2.0);
    on(^{ g_win = NSApp.windows.firstObject; });
    for (NSNumber *w in @[@760, @1000]) {
        resize(g_win, w.doubleValue, 700.0);
        for (NSNumber *y in @[@0, @150, @400, @50100, @50250, @1e9]) {
            scrollTo(y.doubleValue);
            headers([NSString stringWithFormat:@"%@ wide, scrolled %.0f", w, y.doubleValue]);
            shot(g_win, [NSString stringWithFormat:@"headers-%@-%.0f", w, y.doubleValue]);
        }
    }
    readingOrder();
    lists();
    forms();
    if (!g_tiled) end(); // tiles make no difference to the rest

    destination(1);
    // As narrow as the user can drag the inspector
    on(^{ for (NSSplitView *v in all(g_win, @"NSSplitView")) if (v.arrangedSubviews.count == 3) [v setPosition:v.frame.size.width - 240.0 ofDividerAtIndex:1]; });
    for (NSNumber *w in @[@1000, @860, @1300, @780]) for (NSNumber *h in @[@640, @420]) {
        resize(g_win, w.doubleValue, h.doubleValue);
        NSString *when = [NSString stringWithFormat:@"in %@ x %@", w, h];
        look(g_win, @"Page", when);
        look(g_win, @"Inspector", when);
        shot(g_win, [NSString stringWithFormat:@"empty-%@-%@", w, h]);
    }

    destination(2);
    for (NSNumber *w in @[@620, @1000]) {
        resize(g_win, w.doubleValue, 520.0);
        scrollTo(0.0);
        look(g_win, @"Between", [NSString stringWithFormat:@"in %@", w]);
        shot(g_win, [NSString stringWithFormat:@"between-%@-top", w]);
        scrollTo(1e9);
        on(^{
            NSScrollView *sv = page();
            NSRect vis = inWindow(sv.contentView);
            double room = -1.0;
            for (NSButton *b in all(g_win, @"NSButton")) if ([b.title isEqual:@"Below 11"] || [b.accessibilityLabel isEqual:@"Below 11"]) room = NSMinY(inWindow(b)) - NSMinY(vis);
            check(room > 0.0 && room < 60.0, [NSString stringWithFormat:@"Between in %@: at the end the last button is %.0f pt above the bottom", w, room]);
        });
        shot(g_win, [NSString stringWithFormat:@"between-%@-end", w]);
    }

    on(^{
        for (NSMenuItem *m in NSApp.mainMenu.itemArray) for (NSMenuItem *i in m.submenu.itemArray) if ([i.title hasPrefix:@"Settings"] && !i.hasSubmenu) { [m.submenu performActionForItemAtIndex:[m.submenu indexOfItem:i]]; return; }
    });
    rest(1.0);
    __block NSWindow *settings = nil;
    on(^{ for (NSWindow *w in NSApp.windows) if (w != g_win && w.visible && canvas(w)) settings = w; });
    check(settings != nil, @"Settings opens");
    if (settings) for (NSNumber *w in @[@420, @240, @200, @600]) {
        resize(settings, w.doubleValue, 420.0);
        look(settings, @"Settings", [NSString stringWithFormat:@"%@ wide", w]);
        shot(settings, [NSString stringWithFormat:@"settings-%@", w]);
    }

    // The button that is there is the one that works
    destination(1);
    __block NSString *before, *after;
    on(^{
        before = g_win.subtitle;
        for (NSButton *b in all(g_win, @"NSButton")) if ([b.title hasPrefix:@"Inspector: Share"] || [b.accessibilityLabel hasPrefix:@"Inspector: Share"]) { [b performClick:nil]; break; }
    });
    rest(0.6);
    on(^{ after = g_win.subtitle; });
    check(![before isEqual:after] && [after isEqual:@"Shared 1"], [NSString stringWithFormat:@"a click on the inspector's button: \"%@\", then \"%@\"", before, after]);
    if (settings) { resize(settings, 420.0, 420.0); formHeadings(settings, @"Settings"); }
    end();
}

__attribute__((constructor)) static void start(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ run(); });
}
