#!/usr/bin/env bash
# Tests the Mac sheet (bk_mac_sheet_sync) live against AppKit, with typed keys and no BloodKit drawing:
#   --buttons-only runs just the button layout checks, without presenting the sheet.
#   (1) it is an AppKit sheet on its window: size, titles, places of the buttons, first field, Tab order, focus, VoiceOver
#   (2) Return confirms only when confirm is enabled, Escape asks to leave, a click on Cancel cancels
#   (3) typed text is kept: bursts, slow frames, an app that changes the text, more than an event can carry
#   (4) it is as high as its form up to the window's height, follows a resize, and scrolls to the field with the focus
#   (5) an alert goes on the sheet, two windows each have a sheet, and closing a window closes its sheet
#   (6) an alert or a save panel asked for by the message that closes the sheet is shown, and one on the sheet leaves with it;
#       Escape answers an alert with its second button
#   (7) Cmd+Z undoes typing and not the app's steps, "Show password" keeps text and focus, no frames while out of sight
#   (8) the same fields in a page: Tab, Undo in a field and of the app's steps, and VoiceOver reads fields, controls and labels in page order
# It draws like an app does: only when the state changes or bk_poll_events has an event.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOODKIT_DIR="$ROOT/bloodkit"
TMP_DIR="$(mktemp -d /tmp/bk_sheet_mac.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#include "bloodkit_abi.h"

#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "SHEET_MAC_FAIL line %d: %s\n", __LINE__, [NSString stringWithFormat:@fmt, ##__VA_ARGS__].UTF8String); \
        exit(1); \
    } \
} while (0)
#define PASS(msg) fprintf(stderr, "PASS: %s\n", msg)

enum { FIELDS = 3, SCROLL_ID = 77 }; // a text field, a password and a text area
static const float kRow = 37.0f, kAreaH = 110.0f;

// What an app keeps for a window with a sheet, and one frame of it, the way ui_runtime_mac_render.blood does it.
typedef struct {
    uint64_t win;
    BOOL open, enabled, upper, noCancel, showPassword, queueActions;
    BOOL page; // the form is in the window itself, not in a sheet
    float topGap, formH; // where the first field is, and the form's height
    NSString *__strong text[FIELDS];
    uint32_t rev[FIELDS];
    uint32_t pressed, surface;
} App;

static App makeApp(uint64_t win) {
    App a = { .win = win, .open = YES, .enabled = YES, .formH = 260.0f };
    for (int i = 0; i < FIELDS; i++) a.text[i] = @"";
    return a;
}

static NSWindow *windowOf(NSString *title) {
    for (NSWindow *w in NSApp.windows) if ([w.title isEqualToString:title] && !w.isSheet) return w;
    return nil;
}

static void spin(double s) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }

static void presentEmpty(uint64_t h, float w, float ht) {
    BkFrameHeader hdr;
    memset(&hdr, 0, sizeof(hdr));
    hdr.width_pt = w; hdr.height_pt = ht; hdr.backing_scale = 2.0f;
    bk_present_frame(h, &hdr, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

static uint32_t g_answers; // of alerts and panels
static uint32_t g_answer;

static uint32_t readEvents(App *a) {
    BkEvent evs[256];
    uint32_t n = bk_poll_events(a->win, evs, 256, 0);
    for (uint32_t i = 0; i < n; i++) {
        if (evs[i].kind == BK_EV_ALERT_RESULT || evs[i].kind == BK_EV_PANEL_RESULT) { g_answers++; g_answer = evs[i].a; }
        CHECK(evs[i].kind != BK_EV_RESIZE || evs[i].x != 470.0f, "the sheet's size was sent as the window's");
        if (evs[i].kind != BK_EV_NATIVE_TEXT_CHANGED || evs[i].a >= FIELDS + 1u || evs[i].a == 0u) continue;
        CHECK(evs[i].d == (a->page ? (uint32_t)a->win : a->surface), "text event from surface %u, not %u", evs[i].d, a->surface);
        char buf[8192];
        uint32_t len = bk_event_text_copy(a->win, evs[i].text_off, evs[i].text_len, (uint8_t *)buf, sizeof(buf) - 1);
        buf[len] = 0;
        a->text[evs[i].a - 1] = [NSString stringWithUTF8String:buf] ?: @"";
        a->rev[evs[i].a - 1] = evs[i].c & BK_NTF_POLL_REV_MASK;
    }
    return n;
}

static void drawForm(App *a, float w, float h);
static uint32_t g_frames;

static void draw(App *a) {
    g_frames++;
    if (a->upper) for (int i = 0; i < FIELDS; i++) a->text[i] = a->text[i].uppercaseString;
    BkSurfaceInfo info;
    const char *title = "New Item", *confirm = "Add";
    uint32_t up = bk_mac_sheet_sync(a->win, 5u, a->open, a->formH, (const uint8_t *)title, strlen(title),
                                    (const uint8_t *)confirm, strlen(confirm),
                                    (a->enabled ? BK_SHEET_CONFIRM_ENABLED : 0u) | (a->noCancel ? 0u : BK_SHEET_HAS_CANCEL) |
                                    (a->queueActions ? BK_SHEET_QUEUE_ACTIONS : 0u), &info);
    a->pressed |= info.flags & (BK_SURFACE_CONFIRMED | BK_SURFACE_CANCELLED | BK_SURFACE_DISMISS_ATTEMPT);
    a->surface = up ? info.surface_id : 0u;
    if (up) {
        bk_surface_bind(a->win, info.surface_id);
        drawForm(a, info.width_pt, info.height_pt);
        presentEmpty(a->win, info.width_pt, info.height_pt);
        bk_surface_bind(a->win, 0u);
    }
    if (a->page) drawForm(a, 700, 700);
    presentEmpty(a->win, 700, 700);
}

static void frame(App *a) { readEvents(a); draw(a); }

static void drawForm(App *a, float width, float height) {
    BkNativeScrollRegion r;
    memset(&r, 0, sizeof(r));
    r.scroll_id = SCROLL_ID;
    r.flags = BK_NSV_BOUNCE_Y | BK_NSV_SHOW_IND_Y;
    r.w = r.clip_w = width; r.h = r.clip_h = height;
    r.content_w = width; r.content_h = a->formH;
    bk_native_scroll_sync(a->win, &r, 1, NULL, 0);
    double y = 0.0;
    bk_native_scroll_poll(a->win, SCROLL_ID, NULL, &y, NULL, NULL);

    BkNativeTextField f[FIELDS];
    memset(f, 0, sizeof(f));
    NSMutableData *sb = [NSMutableData dataWithBytes:"Name" length:4];
    for (int i = 0; i < FIELDS; i++) {
        uint32_t flags = 0u;
        uint32_t len = bk_native_text_poll(a->win, i + 1u, &flags, NULL, 0);
        uint32_t rev = (flags >> BK_NTF_POLL_REV_SHIFT) & BK_NTF_POLL_REV_MASK;
        if ((flags & 1u) && (rev != a->rev[i] || len >= 4000u)) {
            NSMutableData *all = [NSMutableData dataWithLength:len];
            bk_native_text_poll(a->win, i + 1u, &flags, all.mutableBytes, len);
            a->text[i] = [[NSString alloc] initWithData:all encoding:NSUTF8StringEncoding];
            a->rev[i] = rev;
        }
        f[i].field_id = i + 1u;
        f[i].flags = i == 2 ? BK_NTF_MULTILINE : (i == 1 && !a->showPassword ? BK_NTF_PLAIN | BK_NTF_SECURE : BK_NTF_PLAIN);
        f[i].x = 200.0f; f[i].y = a->topGap + 20.0f + i * kRow - (float)y; f[i].w = 250.0f; f[i].h = i == 2 ? kAreaH : 20.0f;
        // Out of sight: what the scene sends for a region its clip hides
        if (f[i].y + f[i].h <= 0.0f || f[i].y >= height) f[i].flags |= BK_NTF_OCCLUDED;
        else { f[i].clip_x = f[i].x; f[i].clip_y = f[i].y; f[i].clip_w = f[i].w; f[i].clip_h = f[i].h; }
        f[i].font_size_pt = 13.0f; f[i].text_align = i == 2 ? 0u : 2u;
        NSData *t = [a->text[i] dataUsingEncoding:NSUTF8StringEncoding];
        f[i].label_off = f[i].ph_off = 0u; f[i].label_len = f[i].ph_len = 4u;
        f[i].text_off = (uint32_t)sb.length; f[i].text_len = (uint32_t)t.length;
        [sb appendData:t];
        f[i].edit_rev = a->rev[i];
    }
    bk_native_text_sync(a->win, f, FIELDS, NULL, 0, sb.bytes, sb.length);
}

// Draws once for what the test just changed, then only when there are events.
static void frames(App *a, int n) {
    frame(a);
    for (int i = 0; i < n; i++) { spin(0.02); if (readEvents(a)) draw(a); }
}
static void waitFor(App *a, BOOL (^ok)(void)) { for (int i = 0; i < 100 && !ok(); i++) { spin(0.02); if (readEvents(a)) draw(a); } }

// Keys go through the queue, because AppKit looks at NSApp.currentEvent for Return and Escape.
static void key(NSWindow *w, NSString *chars, unsigned short code, NSEventModifierFlags mods) {
    [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:mods
                                     timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                    characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code] atStart:NO];
    NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskKeyDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1.0]
                                       inMode:NSDefaultRunLoopMode dequeue:YES];
    CHECK(e, "the key did not come out of the queue");
    [NSApp sendEvent:e];
}
static void type(NSWindow *w, NSString *s) {
    for (NSUInteger i = 0; i < s.length; i++) key(w, [s substringWithRange:NSMakeRange(i, 1)], 0, 0);
}
static void tab(NSWindow *w) { key(w, @"\t", 48, 0); }
static void ret(NSWindow *w) { key(w, @"\r", 36, 0); }
static void escape(NSWindow *w) { key(w, @"\e", 53, 0); }

static __kindof NSView *find(NSView *v, Class c, int skip) {
    __block int left = skip;
    __block NSView *hit = nil;
    __block __weak void (^weakWalk)(NSView *);
    void (^walk)(NSView *) = ^(NSView *x) {
        if (hit) return;
        if ([x isKindOfClass:c] && left-- == 0) { hit = x; return; }
        for (NSView *s in x.subviews) weakWalk(s);
    };
    weakWalk = walk;
    walk(v);
    return hit;
}
static NSButton *button(NSWindow *sheet, NSString *title) {
    for (int i = 0;; i++) {
        NSButton *b = find(sheet.contentView, NSButton.class, i);
        if (!b || [b.title isEqualToString:title]) return b;
    }
}

// Sync without presenting so these checks need neither keyboard focus nor a sheet animation.
static void buttonWidths(uint64_t win) {
    BkSurfaceInfo info;
    NSString *longTitle = [@"Confirm " stringByPaddingToLength:92 withString:@"another item " startingAtIndex:0];
    NSWindow *sheet = nil;
    NSButton *cancel = nil, *confirm = nil;
    for (NSArray *test in @[
        @[@470, @"Cancel", @"Save"], @[@470, @"Cancel", @"Delete"], @[@470, @"Cancel", @"Create Account"],
        @[@470, @"Cancel", longTitle], @[@470, @"", longTitle], @[@470, longTitle, longTitle],
        @[@200, longTitle, longTitle], @[@200, @"Cancel", @"Save"], @[@200, @"Cancel", longTitle],
        @[@150, longTitle, @"Save"], @[@150, longTitle, @""], @[@470, longTitle, @"Save"]
    ]) {
        CGFloat width = [test[0] doubleValue];
        NSString *left = test[1], *right = test[2];
        if (sheet) {
            [sheet setContentSize:NSMakeSize(width, NSHeight(sheet.contentView.bounds))];
            cancel.title = left; // simulate a localized Cancel
        }
        uint32_t flags = BK_SHEET_CONFIRM_ENABLED | (left.length ? BK_SHEET_HAS_CANCEL : 0);
        bk_mac_sheet_sync(win, 6, 1, 260, (const uint8_t *)"Widths", 6,
                          (const uint8_t *)right.UTF8String, strlen(right.UTF8String), flags, &info);
        if (!sheet) {
            sheet = windowOf(@"Widths");
            cancel = button(sheet, left);
            confirm = button(sheet, right);
        }
        NSView *root = sheet.contentView;
        CHECK(cancel && confirm && NSWidth(root.bounds) == width, "missing buttons or wrong sheet width %.1f", NSWidth(root.bounds));
        CHECK(cancel.hidden == !left.length && confirm.hidden == !right.length, "wrong button visibility");
        NSRect screen = [sheet convertRectToScreen:[root convertRect:root.bounds toView:nil]];
        CGFloat edge = width - 20;
        for (NSButton *b in @[confirm, cancel]) {
            if (b.hidden) continue;
            NSRect r = b.frame, ax = b.accessibilityFrame;
            CHECK(NSMinX(r) >= 20 && NSMaxX(r) == edge && NSWidth(r) > 0, "button %@ outside %.0f pt sheet", NSStringFromRect(r), width);
            CGFloat natural = fmax(66, b.intrinsicContentSize.width);
            if (natural <= (width - 48) / 2) {
                CHECK(NSEqualRects(r, NSMakeRect(edge - natural, 20, natural, 24)), "fitting button moved: %@", NSStringFromRect(r));
            }
            NSString *title = b == cancel ? left : right;
            CHECK(b.lineBreakMode == NSLineBreakByTruncatingTail && [b.title isEqualToString:title],
                  "expected tail truncation with the full title");
            CHECK([root hitTest:NSMakePoint(NSMinX(r) + 3, NSMidY(r))] == b &&
                  [root hitTest:NSMakePoint(NSMaxX(r) - 3, NSMidY(r))] == b, "button misses its edges");
            // AppKit can include a point of bezel outside the view in the accessibility frame.
            NSRect drawn = [sheet convertRectToScreen:[b convertRect:b.bounds toView:nil]];
            CHECK(NSContainsRect(screen, ax) && NSContainsRect(NSInsetRect(drawn, -2, -2), ax) && NSContainsRect(ax, NSInsetRect(drawn, 2, 2)),
                  "accessibility frame %@ does not follow %@", NSStringFromRect(ax), NSStringFromRect(drawn));
            edge = NSMinX(r) - (b == confirm && left.length ? 8 : 0);
        }
        if ([left isEqualToString:longTitle] || [right isEqualToString:longTitle]) {
            CHECK(edge == 20, "overflowing titles should use all available space");
        }
        if (left.length && right.length) {
            CHECK(!NSIntersectsRect(cancel.accessibilityFrame, confirm.accessibilityFrame), "accessibility frames overlap");
        }
    }
    bk_mac_sheet_sync(win, 6, 0, 0, NULL, 0, NULL, 0, 0, &info);
    PASS("sheet button bounds, truncation, hit testing and VoiceOver");
}

/// A page can keep the same id and label as its action changes. A sheet has a separate control cache.
static void buttonStyles(App *a, NSWindow *sheet) {
    if (@available(macOS 26.0, *)) {
        BkNativeControl c = { .control_id = 88, .kind = BK_NCTL_KIND_BUTTON, .x = 16, .y = 90, .w = 100, .h = 32,
                              .clip_w = 470, .clip_h = 260, .items_len = 11 };
        const uint8_t *label = (const uint8_t *)"Action\tplus";
        bk_surface_bind(a->win, a->surface);
        bk_window_set_tint_color(a->win, 0.75f, 0.25f, 0.5f, 1);
        c.flags = BK_NCTL_STYLE_GLASS | BK_NCTL_STYLE_PROMINENT | BK_NCTL_STYLE_CIRCLE;
        bk_native_controls_sync(a->win, &c, 1, NULL, 0, label, 11);
        NSButton *b = button(sheet, @"Action");
        CHECK(b && b.bezelStyle == NSBezelStyleGlass && b.tintProminence == NSTintProminencePrimary &&
              b.borderShape == NSControlBorderShapeCircle && fabs(b.bezelColor.redComponent - 0.75) < 0.01,
              "prominent glass missed the window tint or prominence: %@", b.bezelColor);
        NSImage *large = b.image;
        bk_window_set_tint_color(a->win, 0.25f, 0.5f, 0.75f, 1);
        bk_native_controls_sync(a->win, &c, 1, NULL, 0, label, 11);
        CHECK(fabs(b.bezelColor.redComponent - 0.25) < 0.01, "sheet cached the old window tint");
        c.flags = BK_NCTL_STYLE_SUBTLE;
        c.h = 24;
        bk_native_controls_sync(a->win, &c, 1, NULL, 0, label, 11);
        CHECK(!b.bordered && b.borderShape == NSControlBorderShapeAutomatic && b.controlSize == NSControlSizeRegular &&
              b.tintProminence == NSTintProminenceAutomatic && !b.bezelColor && b.image != large,
              "subtle kept the glass shape, prominence, tint or image");
        c.flags = 0;
        bk_native_controls_sync(a->win, &c, 1, NULL, 0, label, 11);
        CHECK(b.bordered && b.bezelStyle == NSBezelStylePush && b.tintProminence == NSTintProminenceSecondary,
              "a tinted push button should be secondary");
        c.flags = BK_NCTL_STYLE_GLASS;
        bk_native_controls_sync(a->win, &c, 1, NULL, 0, label, 11);
        CHECK(button(sheet, @"Action") == b && b.bezelStyle == NSBezelStyleGlass &&
              b.tintProminence == NSTintProminenceAutomatic && !b.bezelColor,
              "plain glass kept the push button's prominence or filled with the app tint");
        c.flags = BK_NCTL_STYLE_SUBTLE;
        bk_native_controls_sync(a->win, &c, 1, NULL, 0, label, 11);
        CHECK(!b.bordered && !b.bezelColor && b.tintProminence == NSTintProminenceAutomatic,
              "a reused borderless button kept the glass bezel or tint");
        c.flags = BK_NCTL_STYLE_GLASS | BK_NCTL_HAS_TINT;
        c.tint_g = c.tint_a = 1;
        bk_native_controls_sync(a->win, &c, 1, NULL, 0, label, 11);
        CHECK(b.tintProminence == NSTintProminenceAutomatic && b.bezelColor.greenComponent > 0.99,
              "glass lost the explicit tint or kept secondary prominence");
        bk_window_set_tint_color(a->win, 0, 0, 0, 0);
        c.flags = 0;
        bk_native_controls_sync(a->win, &c, 1, NULL, 0, label, 11);
        CHECK(button(sheet, @"Action") == b && !b.bezelColor && b.tintProminence == NSTintProminenceAutomatic,
              "same id replaced the button or left it tinted");
        c.kind = BK_NCTL_KIND_SPINNER;
        c.control_id = 89;
        c.items_len = 0;
        bk_native_controls_sync(a->win, &c, 1, NULL, 0, NULL, 0);
        CHECK(bk_native_control_poll(a->win, 89, NULL), "no spinner on the sheet");
        bk_window_set_tint_color(a->win, 0.75f, 0.25f, 0.5f, 1);
        bk_native_controls_sync(a->win, NULL, 0, NULL, 0, NULL, 0);
        CHECK(!bk_native_control_poll(a->win, 89, NULL), "a tint change kept the last control on the sheet");
        bk_window_set_tint_color(a->win, 0, 0, 0, 0);
        bk_surface_bind(a->win, 0);
        PASS("a reused sheet button follows style, symbol size and app tint");
    }
}

static uint32_t take(App *a) { frames(a, 2); uint32_t p = a->pressed; a->pressed = 0u; return p; }

// Inspect an entire burst before drawing the next frame. The original
// low-level path above still returns pressed flags when the option is off.
static void expectActions(App *a, NSString *want) {
    BkEvent events[256];
    uint32_t count = bk_poll_events(a->win, events, 256, 0);
    NSMutableString *got = [NSMutableString string];
    for (uint32_t i = 0; i < count; ++i) {
        BkEvent e = events[i];
        if (e.kind == BK_EV_NATIVE_TEXT_SUBMITTED) [got appendString:@"R"];
        else if (e.kind == BK_EV_NATIVE_TEXT_CHANGED) [got appendString:@"T"];
        else if (e.kind == BK_EV_SHEET_ACTION) {
            CHECK(e.a == 5 && e.d == a->surface, "wrong sheet %u or surface %u", e.a, e.d);
            [got appendString:e.b == BK_SURFACE_CONFIRMED ? @"Y" : e.b == BK_SURFACE_CANCELLED ? @"N" :
                              e.b == BK_SURFACE_DISMISS_ATTEMPT ? @"E" : @"?"];
        }
    }
    CHECK([got isEqualToString:want], "queued actions %@, want %@", got, want);
    CHECK(take(a) == 0, "queued action was delivered again through sync");
}

static uint64_t openWindow(const char *title, float w, float h) {
    uint64_t win = bk_window_create((const uint8_t *)title, strlen(title), w, h, 300, 300, 0u, BK_WINF_NO_ACTIVATE);
    CHECK(win != 0, "bk_window_create failed");
    presentEmpty(win, w, h);
    spin(0.1);
    return win;
}

static NSWindow *openSheet(App *a, NSWindow *win) {
    a->open = YES;
    frame(a);
    waitFor(a, ^BOOL { return win.attachedSheet && [win.attachedSheet.title isEqualToString:@"New Item"]; });
    CHECK([win.attachedSheet.title isEqualToString:@"New Item"], "the sheet did not open");
    spin(0.4);
    return win.attachedSheet;
}
static void ask(uint64_t win, BOOL panel) {
    if (panel) CHECK(bk_save_panel_async(win, 9u, (const uint8_t *)"Save", 4, (const uint8_t *)"note.txt", 8) == 1u, "no panel");
    else CHECK(bk_alert_show_id(win, 9u, (const uint8_t *)"Sure?", 5, NULL, 0, (const uint8_t *)"Yes", 3, (const uint8_t *)"No", 2, 0u) == 2u, "no alert");
}
static void menuUndo(NSWindow *w) { CHECK([w.firstResponder tryToPerform:@selector(undo:) with:nil], "nobody takes Undo"); }

static void moreTests(void) {
    uint64_t h = openWindow("Three", 900, 700);
    NSWindow *win = windowOf(@"Three");
    App a = makeApp(h);

    // (6) Asked for in the turn that closes the sheet, before the frame without it
    for (NSNumber *panel in @[@NO, @YES]) {
        NSWindow *sheet = openSheet(&a, win);
        ask(h, panel.boolValue);
        a.open = NO;
        frame(&a);
        waitFor(&a, ^BOOL { return win.attachedSheet && win.attachedSheet != sheet; });
        spin(0.6);
        NSWindow *asked = win.attachedSheet;
        CHECK(asked && asked != sheet && asked.visible, "panel %@ is not shown after the sheet: %@", panel, asked);
        CHECK(!sheet.visible, "the sheet is still there under panel %@", panel);
        g_answers = 0;
        if (panel.boolValue) [(NSSavePanel *)asked cancel:nil];
        else [button(asked, @"Yes") performClick:nil];
        waitFor(&a, ^BOOL { return g_answers > 0; });
        CHECK(g_answers == 1 && g_answer == (panel.boolValue ? 0u : 1u), "panel %@ gave %u answers, the last %u", panel, g_answers, g_answer);
        spin(0.6);
        CHECK(!win.attachedSheet, "something is still on the window: %@", win.attachedSheet);
    }
    for (NSNumber *panel in @[@NO, @YES]) { // already on the sheet when the app takes the sheet away
        NSWindow *sheet = openSheet(&a, win);
        ask(h, panel.boolValue);
        waitFor(&a, ^BOOL { return sheet.attachedSheet.visible; });
        spin(0.4);
        NSWindow *asked = sheet.attachedSheet;
        CHECK(asked.visible, "panel %@ is not on the sheet", panel);
        if (!panel.boolValue) { // Escape is No, and the sheet stays
            g_answers = 0; g_answer = 7u;
            escape(asked);
            waitFor(&a, ^BOOL { return g_answers > 0 && !sheet.attachedSheet; });
            CHECK(g_answers == 1 && g_answer == 0u && sheet.visible, "Escape in an alert gave %u answers, the last %u", g_answers, g_answer);
            spin(0.4);
            ask(h, NO);
            waitFor(&a, ^BOOL { return sheet.attachedSheet.visible; });
            spin(0.4);
            asked = sheet.attachedSheet;
            CHECK(asked.visible, "the alert did not come again");
        }
        g_answers = 0; g_answer = 7u;
        a.open = NO;
        frame(&a);
        waitFor(&a, ^BOOL { return g_answers > 0 && !win.attachedSheet; });
        spin(0.6);
        CHECK(g_answers == 1 && g_answer == 0u, "panel %@ gave %u answers, the last %u", panel, g_answers, g_answer);
        CHECK(!win.attachedSheet && !sheet.visible && !asked.visible, "panel %@ left something: %@", panel, win.attachedSheet);
    }
    PASS("an alert or a save panel when the sheet closes");

    // (7) Undo, with an app that has steps of its own
    bk_undo_register(h, 1u, (const uint8_t *)"Add", 3);
    NSWindow *sheet = openSheet(&a, win);
    NSTextField *f0 = find(sheet.contentView, NSClassFromString(@"BKMacHostedTextField"), 0);
    NSTextView *area = find(sheet.contentView, NSClassFromString(@"BKMacHostedTextView"), 0);
    for (NSView *v in @[f0, area]) {
        int i = v == f0 ? 0 : 2;
        [sheet makeFirstResponder:v];
        type(sheet, @"hello");
        frames(&a, 3);
        CHECK([a.text[i] isEqualToString:@"hello"], "typed hello into %@, got %@", v.className, a.text[i]);
        spin(0.05);
        menuUndo(sheet);
        frames(&a, 3);
        CHECK(a.text[i].length == 0, "Undo left %@ in %@", a.text[i], v.className);
        type(sheet, @"first");
        frames(&a, 3);
        a.text[i] = @"another record"; // the app shows other text in the same field
        frames(&a, 3);
        menuUndo(sheet);
        frames(&a, 3);
        CHECK([a.text[i] isEqualToString:@"another record"], "Undo changed the text of another record to %@ in %@", a.text[i], v.className);
    }
    CHECK(bk_undo_can_undo(h), "Undo in a sheet took the app's step");

    NSTextField *secret = find(sheet.contentView, NSSecureTextField.class, 0);
    [sheet makeFirstResponder:secret];
    type(sheet, @"secret");
    secret.currentEditor.selectedRange = NSMakeRange(3, 0);
    for (NSNumber *show in @[@YES, @NO]) {
        a.showPassword = show.boolValue;
        frames(&a, 3);
        NSTextField *now = find(sheet.contentView, NSSecureTextField.class, 0);
        CHECK((now == nil) == show.boolValue, "show password %@ but the secure field is %@", show, now);
        if (!now) now = find(sheet.contentView, NSClassFromString(@"BKMacHostedTextField"), 1);
        CHECK([now.stringValue isEqualToString:@"secret"] && [a.text[1] isEqualToString:@"secret"], "kept %@ / %@", now.stringValue, a.text[1]);
        CHECK(now.currentEditor && now.currentEditor.selectedRange.location == 3, "show password %@ lost the focus or the caret", show);
    }
    type(sheet, @"X");
    frames(&a, 3);
    CHECK([a.text[1] isEqualToString:@"secXret"], "typed into the new field, got %@", a.text[1]);

    a.noCancel = YES;
    frames(&a, 1);
    CHECK(button(sheet, @"Cancel").hidden && NSMinX(button(sheet, @"Add").frame) == 384, "a sheet without cancel shows Cancel");
    a.noCancel = NO;
    a.open = NO;
    frame(&a);
    spin(0.6);

    [win orderOut:nil];
    frames(&a, 10);
    a.open = YES;
    frames(&a, 10);
    uint32_t before = g_frames;
    for (int i = 0; i < 50; i++) { spin(0.01); if (readEvents(&a)) draw(&a); }
    CHECK(!win.attachedSheet && g_frames - before <= 2u, "a sheet in a window out of sight drew %u frames", g_frames - before);
    [win orderFront:nil];
    waitFor(&a, ^BOOL { return win.attachedSheet.visible; });
    CHECK(win.attachedSheet.visible, "the sheet did not come with its window");
    a.open = NO;
    frame(&a);
    spin(0.6);
    PASS("undo, show password, no cancel, window out of sight");

    // (8) In the window itself, one without steps of its own
    bk_window_destroy(h);
    h = openWindow("Four", 900, 700);
    win = windowOf(@"Four");
    App p = makeApp(h);
    p.open = NO; p.page = YES;
    frames(&p, 3);
    f0 = find(win.contentView, NSClassFromString(@"BKMacHostedTextField"), 0);
    CHECK(f0, "no field in the page");
    [win makeKeyWindow];
    [win makeFirstResponder:f0];
    type(win, @"a"); tab(win); type(win, @"b"); tab(win); type(win, @"c");
    frames(&p, 3);
    CHECK([p.text[0] isEqualToString:@"a"] && [p.text[1] isEqualToString:@"b"] && [p.text[2] isEqualToString:@"c"],
          "Tab in a page: %@ | %@ | %@", p.text[0], p.text[1], p.text[2]);
    NSView *canvas = f0;
    while (![canvas isKindOfClass:NSClassFromString(@"BKCanvasView")]) canvas = canvas.superview;
    NSMenuItem *undo = [[NSMenuItem alloc] initWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@""];
    [win makeFirstResponder:f0];
    type(win, @"x");
    CHECK([(id<NSUserInterfaceValidations>)canvas validateUserInterfaceItem:undo], "Undo is off after typing in a page");
    for (int i = 0; i < 2; i++) { // with and without something left to undo
        menuUndo(win);
        frames(&p, 3);
        CHECK(![(id<NSUserInterfaceValidations>)canvas validateUserInterfaceItem:undo] && [undo.title isEqualToString:@"Undo"],
              "nothing left to undo, but the menu says %@", undo.title);
    }
    // The app's own steps, unless a text field the app draws itself has the focus
    bk_undo_register(h, 7u, (const uint8_t *)"Add", 3);
    [win makeFirstResponder:canvas];
    CHECK([(id<NSUserInterfaceValidations>)canvas validateUserInterfaceItem:undo] && [undo.title isEqualToString:@"Undo Add"],
          "the app has a step to undo, but the menu says %@", undo.title);
    bk_set_ime_rect(h, 40.0f, 80.0f, 2.0f, 20.0f);
    readEvents(&p);
    menuUndo(win);
    CHECK(bk_undo_can_undo(h), "Undo in a drawn text field took the app's step");
    bk_set_ime_rect(h, 0.0f, 0.0f, 0.0f, 0.0f);
    menuUndo(win);
    CHECK(!bk_undo_can_undo(h) && bk_undo_can_redo(h), "Undo did not take the app's step");

    BkNativeControl c;
    memset(&c, 0, sizeof(c));
    c.control_id = 40u; c.kind = BK_NCTL_KIND_SWITCH; c.value = 1.0;
    c.x = c.clip_x = 400.0f; c.y = c.clip_y = 58.0f; c.w = c.clip_w = 38.0f; c.h = c.clip_h = 22.0f; // in the password's row
    c.label_len = 6u;
    bk_native_controls_sync(h, &c, 1, NULL, 0, (const uint8_t *)"Switch", 6);
    BkAxNode n[7];
    memset(n, 0, sizeof(n));
    const uint32_t ids[7] = {101, 1, 102, 2, 40, 103, 3};
    for (int i = 0; i < 7; i++) {
        BOOL drawn = ids[i] > 100u;
        n[i].id = ids[i]; n[i].flags = drawn ? 0u : BK_AX_FLAG_NATIVE_HOSTED;
        n[i].x = drawn ? 20.0f : 200.0f; n[i].y = 20.0f + (float)(ids[i] > 100u ? ids[i] - 101u : 0u) * kRow; n[i].w = 90.0f; n[i].h = 16.0f;
        n[i].label_off = (uint32_t)i; n[i].label_len = 1u;
    }
    bk_set_a11y_nodes(h, n, 7, (const uint8_t *)"N P  A ", 7);
    NSMutableArray *got = [NSMutableArray array];
    for (id e in canvas.accessibilityChildren) {
        id view = [e isKindOfClass:NSCell.class] ? [e controlView] : e;
        [got addObject:[view isKindOfClass:NSTextField.class] ? @"field" : [view isKindOfClass:NSScrollView.class] ? @"area" :
                       [view isKindOfClass:NSSwitch.class] ? @"switch" : @"label"];
    }
    NSString *order = [got componentsJoinedByString:@" "];
    CHECK([order isEqualToString:@"label field label field switch label area"], "VoiceOver reads %@", order);
    PASS("in a page: Tab, Undo and the order for VoiceOver");
    bk_window_destroy(h);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        setenv("BK_BACKGROUND", "1", 1);
        uint64_t h = openWindow("One", 900, 700);
        NSWindow *win = windowOf(@"One");
        CHECK(win.visible, "the window is not visible");

        buttonWidths(h);
        if (argc == 2 && !strcmp(argv[1], "--buttons-only")) {
            bk_window_destroy(h);
            fprintf(stderr, "SHEET_MAC_PASS\n");
            return 0;
        }

        // (1) An AppKit sheet with its parts in place
        App a = makeApp(h);
        a.enabled = NO;
        frames(&a, 30);
        NSWindow *sheet = win.attachedSheet;
        CHECK(sheet && sheet.sheetParent == win && sheet.isSheet, "no sheet attached to the window");
        NSSize size = sheet.contentView.frame.size;
        CHECK(size.width == 470 && size.height == 48 + 260 + 65, "sheet is %@", NSStringFromSize(size));
        CHECK(fabs(NSMidX(sheet.frame) - NSMidX(win.frame)) < 1.0, "sheet is not centered");
        CHECK([sheet.title isEqualToString:@"New Item"], "title is %@", sheet.title);
        NSButton *cancel = button(sheet, @"Cancel"), *add = button(sheet, @"Add");
        CHECK(cancel && add, "no Cancel or no Add button");
        CHECK(NSEqualRects(add.frame, NSMakeRect(384, 20, 66, 24)) && NSEqualRects(cancel.frame, NSMakeRect(310, 20, 66, 24)),
              "buttons at %@ and %@", NSStringFromRect(cancel.frame), NSStringFromRect(add.frame));
        CHECK(!add.enabled && cancel.enabled, "Add must be off and Cancel on");
        CHECK(sheet.defaultButtonCell == add.cell, "Add is not the default button");
        NSTextField *f0 = find(sheet.contentView, NSClassFromString(@"BKMacHostedTextField"), 0);
        NSTextView *area = find(sheet.contentView, NSClassFromString(@"BKMacHostedTextView"), 0);
        CHECK(f0 && area && !f0.bezeled && f0.alignment == NSTextAlignmentRight, "the fields are not AppKit's");
        CHECK(f0.currentEditor && sheet.firstResponder == f0.currentEditor, "the first field has no focus: %@", sheet.firstResponder);
        CHECK([win.accessibilityChildren containsObject:sheet] || [sheet.accessibilityRole isEqualToString:NSAccessibilitySheetRole],
              "VoiceOver does not know it is a sheet");
        CHECK([f0.accessibilityLabel isEqualToString:@"Name"], "field label is %@", f0.accessibilityLabel);
        PASS("AppKit sheet: size, titles, button places, first field, VoiceOver");
        buttonStyles(&a, sheet);

        type(sheet, @"one"); tab(sheet); type(sheet, @"two"); tab(sheet); type(sheet, @"three");
        frames(&a, 3);
        CHECK([a.text[0] isEqualToString:@"one"] && [a.text[1] isEqualToString:@"two"] && [a.text[2] isEqualToString:@"three"],
              "Tab order: %@ | %@ | %@", a.text[0], a.text[1], a.text[2]);
        PASS("Tab goes through the fields to the text area");

        [sheet makeFirstResponder:f0]; tab(sheet); key(sheet, @"\x19", 48, NSEventModifierFlagShift);
        CHECK(f0.currentEditor && sheet.firstResponder == f0.currentEditor, "Shift+Tab went to %@", sheet.firstResponder);
        bk_native_text_set_focus(h, 3u, 1u);
        CHECK(sheet.firstResponder == area, "the text area did not get the focus, but %@", sheet.firstResponder);
        bk_native_text_set_focus(h, 99u, 1u);
        CHECK(sheet.firstResponder == area, "an id that is not in the sheet moved the focus to %@", sheet.firstResponder);
        bk_native_text_set_focus(h, 0u, 0u);
        CHECK(sheet.firstResponder == sheet, "unfocus left the keyboard with %@", sheet.firstResponder);
        PASS("Shift+Tab, focus and unfocus in the sheet");

        // (2) Keys and buttons
        [sheet makeFirstResponder:f0];
        ret(sheet);
        CHECK(take(&a) == 0u, "Return confirmed while confirm is off");
        a.enabled = YES;
        frames(&a, 1);
        ret(sheet);
        CHECK(take(&a) == BK_SURFACE_CONFIRMED, "Return did not confirm");
        escape(sheet);
        CHECK(take(&a) == BK_SURFACE_DISMISS_ATTEMPT, "Escape in a field did not ask to leave");
        [sheet makeFirstResponder:area];
        escape(sheet);
        CHECK(take(&a) == BK_SURFACE_DISMISS_ATTEMPT, "Escape in the text area did not ask to leave");
        ret(sheet);
        CHECK(take(&a) == 0u && [a.text[2] isEqualToString:@"three\n"], "Return in the text area is a new line, got %@", a.text[2]);
        [cancel accessibilityPerformPress];
        CHECK(take(&a) == BK_SURFACE_CANCELLED, "a press of Cancel did not cancel");
        CHECK(win.attachedSheet == sheet, "the sheet left before the app took it away");
        a.queueActions = YES;
        a.enabled = NO;
        frames(&a, 2);
        [sheet makeFirstResponder:f0];
        ret(sheet);
        expectActions(&a, @"R");
        a.enabled = YES;
        frames(&a, 2);
        type(sheet, @"x");
        ret(sheet);
        type(sheet, @"y");
        [add performClick:nil];
        [add performClick:nil];
        escape(sheet);
        [cancel performClick:nil];
        expectActions(&a, @"TRYTYYEN");
        [sheet makeFirstResponder:area];
        ret(sheet);
        expectActions(&a, @"T");
        a.queueActions = NO;
        frames(&a, 2);
        PASS("queued edits, field Return, repeated Confirm, Escape and Cancel in order, text area stays multiline");
        bk_menu_bar_begin();
        uint32_t menu = bk_menu_bar_add_menu((const uint8_t *)"File", 4);
        bk_menu_bar_add_item(menu, 1u, (const uint8_t *)"Close Window", 12, (const uint8_t *)"w", 1, BK_MOD_CMD);
        bk_menu_bar_add_item_ex(menu, 2u, (const uint8_t *)"Off", 3, NULL, 0, 0u, NULL, 0, 1u);
        bk_menu_bar_add_item_ex(menu, 3u, (const uint8_t *)"On", 2, NULL, 0, 0u, NULL, 0, 0u);
        bk_menu_bar_finish(h);
        NSMenu *file = NSApp.mainMenu.itemArray.lastObject.submenu;
        [file update];
        CHECK(!file.itemArray[0].enabled && !file.itemArray[1].enabled && file.itemArray[2].enabled,
              "items behind a sheet: %d %d %d, want 0 0 1", file.itemArray[0].enabled, file.itemArray[1].enabled, file.itemArray[2].enabled);
        PASS("Return, Escape and Cancel, no Close Window");

        // (3) Text
        NSString *burst = @"The quick brown fox jumps";
        for (NSNumber *upper in @[@NO, @YES]) {
            a.upper = upper.boolValue;
            a.text[0] = a.text[2] = @"";
            frames(&a, 2);
            CHECK(f0.stringValue.length == 0 && area.string.length == 0, "the app could not clear the fields");
            for (NSView *v in @[f0, area]) {
                [sheet makeFirstResponder:v];
                type(sheet, burst);
                frame(&a);
                for (NSUInteger i = 0; i < burst.length; i++) { // slow frames: two keys and an old echo each
                    type(sheet, [burst substringWithRange:NSMakeRange(i, 1)]);
                    if (i % 2) { frame(&a); usleep(20000); }
                }
                frames(&a, 3);
            }
            NSString *want = [burst stringByAppendingString:burst];
            if (a.upper) want = want.uppercaseString;
            CHECK([a.text[0] isEqualToString:want] && [f0.stringValue isEqualToString:want], "field kept %@ / %@", a.text[0], f0.stringValue);
            CHECK([a.text[2] isEqualToString:want] && [area.string isEqualToString:want], "area kept %@ / %@", a.text[2], area.string);
        }
        a.upper = NO;
        NSString *lots = [@"" stringByPaddingToLength:9000 withString:@"many words " startingAtIndex:0];
        area.string = @"";
        [area insertText:lots replacementRange:NSMakeRange(0, 0)];
        frames(&a, 4);
        CHECK([a.text[2] isEqualToString:lots] && [area.string isEqualToString:lots], "kept %lu and %lu of 9000 characters",
              (unsigned long)a.text[2].length, (unsigned long)area.string.length);
        PASS("typed text is kept, up to 9000 characters");

        // (4) Height
        a.formH = 2000.0f;
        a.topGap = 1700.0f;
        frames(&a, 5);
        CHECK(sheet.contentView.frame.size.height == win.contentLayoutRect.size.height - 40, "a long form makes the sheet %g high in a window of %g",
              sheet.contentView.frame.size.height, win.frame.size.height);
        [win setContentSize:NSMakeSize(800, 500)];
        frames(&a, 10);
        CHECK(win.attachedSheet == sheet && sheet.contentView.frame.size.height == win.contentLayoutRect.size.height - 40, "the sheet did not follow: %@ in %@",
              NSStringFromRect(sheet.frame), NSStringFromRect(win.frame));
        CHECK(fabs(NSMidX(sheet.frame) - NSMidX(win.frame)) < 1.0, "sheet is not centered after the resize");
        bk_surface_bind(h, a.surface);
        bk_native_scroll_set_offset(h, SCROLL_ID, 0.0, 0.0, 0u);
        bk_surface_bind(h, 0u);
        [sheet makeFirstResponder:nil];
        frames(&a, 3);
        CHECK(NSIsEmptyRect(f0.visibleRect), "the first field should be out of sight");
        [sheet makeFirstResponder:f0];
        frames(&a, 3);
        CHECK(NSHeight(f0.visibleRect) >= 16.0, "the form did not scroll to the field with the focus");
        a.text[2] = @"short";
        frames(&a, 3);
        for (NSView *v in @[f0, area]) {
            CGFloat before = NSMinY([f0 convertRect:f0.bounds toView:nil]);
            CGEventRef wheel = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, -40);
            [v scrollWheel:[NSEvent eventWithCGEvent:wheel]];
            CFRelease(wheel);
            waitFor(&a, ^BOOL { return NSMinY([f0 convertRect:f0.bounds toView:nil]) > before; });
            CHECK(NSMinY([f0 convertRect:f0.bounds toView:nil]) > before, "the wheel over %@ did not scroll the form", v.className);
        }
        PASS("height, resize, scroll to the field with the focus, wheel over a field");

        // (5) Alert, two windows, close
        const char *q = "Discard?";
        CHECK(bk_alert_show_id(h, 9u, (const uint8_t *)q, strlen(q), NULL, 0, (const uint8_t *)"Yes", 3, (const uint8_t *)"No", 2, 0u) == 2u, "no alert");
        frames(&a, 25);
        CHECK(sheet.attachedSheet, "the alert is not on the sheet");
        escape(sheet.attachedSheet);
        spin(0.4);
        CHECK(!sheet.attachedSheet, "Escape did not press the alert's cancel button");
        CHECK(f0.currentEditor && sheet.firstResponder == f0.currentEditor, "the field lost the focus to the alert: %@", sheet.firstResponder);

        App b = makeApp(openWindow("Two", 700, 600));
        frames(&b, 30);
        NSWindow *win2 = windowOf(@"Two"), *sheet2 = win2.attachedSheet;
        CHECK(sheet2 && sheet2 != sheet && win.attachedSheet == sheet, "each window must have its own sheet");
        CHECK(a.surface != b.surface, "two sheets share a surface");
        type(sheet2, @"second");
        frames(&a, 2); frames(&b, 2);
        CHECK([b.text[0] isEqualToString:@"second"] && ![a.text[0] containsString:@"second"], "text went to the wrong window: %@ / %@", a.text[0], b.text[0]);
        a.queueActions = b.queueActions = YES;
        frames(&a, 1); frames(&b, 1);
        [button(sheet2, @"Add") performClick:nil];
        [button(sheet, @"Cancel") performClick:nil];
        expectActions(&a, @"N");
        expectActions(&b, @"Y");
        b.queueActions = NO;
        frames(&b, 1);

        a.open = NO;
        frames(&a, 1);
        waitFor(&a, ^BOOL { return !win.attachedSheet; });
        CHECK(!win.attachedSheet && !sheet.visible && sheet2.visible, "the sheet did not leave");
        __weak NSWindow *gone = nil;
        @autoreleasepool {
            a.open = YES;
            frames(&a, 30);
            gone = win.attachedSheet;
            CHECK(gone, "the sheet did not come back");
            a.open = NO;
            frames(&a, 1);
            spin(0.6);
        }
        spin(0.2);
        CHECK(!gone, "a sheet that left is still in memory");
        bk_window_destroy(b.win);
        spin(0.6);
        CHECK(!sheet2.visible, "a closed window left its sheet");
        // Only now: the menu acts on the key window, and that can be Two when the app is active, whose sheet keeps Close off
        waitFor(&a, ^BOOL { [file update]; return file.itemArray[0].enabled; });
        CHECK(file.itemArray[0].enabled && !file.itemArray[1].enabled, "Close Window is still off");
        bk_window_destroy(h);
        spin(0.2);
        PASS("alert on the sheet, two windows, close");
        moreTests();
        fprintf(stderr, "SHEET_MAC_PASS\n");
    }
    return 0;
}
EOF

echo "[test-mac-sheet] Compiling native macOS host + test harness (-Werror)..."
clang -x objective-c -fobjc-arc -fmodules -O2 -Wall -Wextra -Werror \
    -Wno-deprecated-declarations -Wno-c23-extensions \
    -I "$BLOODKIT_DIR/mac" \
    "$BLOODKIT_DIR/mac/bloodkit_appkit.m" \
    "$BLOODKIT_DIR/mac/bloodkit_metal.m" \
    "$BLOODKIT_DIR/mac/bloodkit_net.m" \
    "$BLOODKIT_DIR/mac/bloodkit_audio.m" \
    "$TMP_DIR/harness.m" \
    -framework Cocoa -framework Metal -framework IOSurface -framework QuartzCore \
    -framework CoreGraphics -framework CoreText -framework ImageIO \
    -framework AVFoundation -framework CoreMedia -framework CoreVideo \
    -framework AudioToolbox -framework UserNotifications -framework LocalAuthentication \
    -framework UniformTypeIdentifiers -framework Security \
    -o "$TMP_DIR/mac_sheet_test"

echo "[test-mac-sheet] Running live macOS test..."
OUT="$("$TMP_DIR/mac_sheet_test" "$@" 2>&1 || true)"
echo "$OUT"
if ! echo "$OUT" | grep -q "SHEET_MAC_PASS"; then
    echo "error: macOS sheet test failed" >&2
    exit 1
fi
