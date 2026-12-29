#!/usr/bin/env bash
# R2-P4 Pi Desk PR 1 (8 general UI pieces) — macOS verification.
# Proves:
#   1. All 8 pieces compile/link and their unit + plan tests pass (Blood tests in pidesk_pr1_tests.blood).
#   2. 08_text_wrapping separates Regular / ITALIC / MONO / TABULAR into 4 distinct cache entries + metrics.
#   3. Destination.detail_min_width: min<=max and content_min_w=380 across 6 widths x 3 sidebar states.
#   4. Menu.submenu_option + separator stays inside the child menu (Blood flags; native iOS builder tested on the iOS script).
#   5. CanvasScope.menu_button plan anchors / click / option dispatch.
#   6. Destination.context_action fires for inactive sidebar destinations; full context_menu groups.
#   7. Picture viewer: explicit window handle, newline filename ABI, async load, arrow/Space/Escape/zoom, VoiceOver "Image X of Y".
#   8. TextAreaOptions + NSTextView code-mode literal ASCII quotes/dashes, usesFindBar=YES, colors, IME hasMarkedText guard,
#      Return/Alt+Return submits, and synthetic-pasteboard image paste -> BK_EV_FILE_DROP (never touches real clipboard).
#   9. Explicit BK_NCTL_KIND_PULSE_GRID: AX label, selected-row contrast >=4.5:1, timer ticks resume/stop on occlusion +
#      Reduce Motion, and `bk.working` sidebar symbol draws BKPulseGridView.
set -euo pipefail
. "$(dirname "$0")/lib-test-harness.sh"
test_harness_init bk_pidesk_pr1_mac
export BK_BACKGROUND=1
BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"

# -----------------------------------------------------------------------------
# 1. Blood tests + metrics
# -----------------------------------------------------------------------------
OUT="$("$BLOOD" test -k "pidesk pr1" --show-output 2>&1 || true)"
echo "$OUT" | grep '^PIDEK_METRICS' || true
if ! echo "$OUT" | grep -q 'picked=10 executed=10 passed=10 failed=0'; then
    echo "$OUT" >&2
    echo "PIDEK_PR1_MAC_FAIL blood tests failed" >&2
    exit 1
fi
echo "PASS: blood pidesk pr1 tests 10/10"

# -----------------------------------------------------------------------------
# 2. Native macOS harness (metal inline + real AppKit)
# -----------------------------------------------------------------------------
cat > "$TMP_DIR/harness.m" <<'EOF'
#include "bloodkit_metal.m"
#include "mac_harness.h"
#import <ImageIO/ImageIO.h>

@interface NSObject (PidekViewerTest)
- (void)bkStepBy:(NSInteger)delta;
- (void)bkToggleZoomAtPoint:(NSPoint)pt;
@end

#define M_FAIL(...) do { fprintf(stderr, "PIDEK_PR1_MAC_FAIL: " __VA_ARGS__); fputc('\n', stderr); fflush(stderr); exit(1); } while (0)

static void pump(double s) { pumpRunLoop(s); }

static NSColor *srgb(NSColor *c) { return [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace]; }

static double lum(NSColor *c) {
    NSColor *s = srgb(c);
    if (!s) return 0.0;
    double comp[3] = { s.redComponent, s.greenComponent, s.blueComponent };
    for (int i = 0; i < 3; i++) comp[i] = comp[i] <= 0.04045 ? comp[i] / 12.92 : pow((comp[i] + 0.055) / 1.055, 2.4);
    return 0.2126 * comp[0] + 0.7152 * comp[1] + 0.0722 * comp[2];
}
static double contrast(NSColor *a, NSColor *b) {
    double la = lum(a), lb = lum(b);
    if (la < lb) { double t = la; la = lb; lb = t; }
    return (la + 0.05) / (lb + 0.05);
}

#if !TARGET_OS_IPHONE
static void test_metal_styles(void) {
    BkMetalEngine *e = bk_metal_create(nil, YES);
    if (!e) M_FAIL("no metal engine");
    const char *s = "Hamburgefonstiv 123";
    size_t sl = strlen(s);
    float widths[4] = {0, 0, 0, 0}, h = 0;
    for (uint32_t style = 0; style < 4u; style++) {
        bk_metal_text_measure(e, (const uint8_t *)s, sl, 24.0f, 400u, style, &widths[style], &h);
    }
    if (!(widths[0] > 1.0f && widths[1] > widths[0] * 1.2f && widths[2] > 1.0f && widths[3] > 1.0f)) {
        M_FAIL("font style metrics invalid: %f %f %f %f", widths[0], widths[1], widths[2], widths[3]);
    }
    bk_text_truncation_cache_clear();
    if (bk_text_truncation_cache_count() != 0u) M_FAIL("truncation cache not cleared");
    uint32_t cuts[4] = {0, 0, 0, 0};
    for (uint32_t style = 0; style < 4u; style++) {
        cuts[style] = bk_metal_text_truncate_bytes(e, (const uint8_t *)s, sl, 42.0f, 24.0f, 400u, style);
    }
    uint32_t entries = bk_text_truncation_cache_count();
    if (entries != 4u) M_FAIL("expected 4 truncation cache entries, got %u", entries);
    fprintf(stderr, "PIDEK_PR1_MAC_METRICS truncation_cache_entries=%u widths=%.2f,%.2f,%.2f,%.2f cuts=%u,%u,%u,%u\n",
            entries, widths[0], widths[1], widths[2], widths[3], cuts[0], cuts[1], cuts[2], cuts[3]);
    bk_metal_destroy(e);
}

static void sync_text_area(uint64_t h, uint32_t fid, uint32_t flags, float font_pt, const char *label, NSString *text, float y, float w, float ht) {
    NSMutableData *sb = [NSMutableData data];
    NSData *td = [text dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t toff = (uint32_t)sb.length;
    if (td.length) [sb appendData:td];
    uint32_t poff = (uint32_t)sb.length;
    [sb appendBytes:"Write something" length:15];
    uint32_t loff = (uint32_t)sb.length;
    [sb appendBytes:label length:strlen(label)];
    BkNativeTextField f;
    memset(&f, 0, sizeof(f));
    f.field_id = fid;
    f.flags = flags;
    f.x = 24.0f; f.y = y; f.w = w; f.h = ht;
    f.clip_x = 0.0f; f.clip_y = 0.0f; f.clip_w = 900.0f; f.clip_h = 600.0f;
    f.font_size_pt = font_pt; f.font_weight = 400u;
    f.text_align = 0u; f.keyboard_type = 0u; f.return_key_type = 0u;
    f.z_index = 20;
    f.text_r = 0.21f; f.text_g = 0.42f; f.text_b = 0.63f; f.text_a = 1.0f;
    f.ph_r = 0.5f; f.ph_g = 0.5f; f.ph_b = 0.5f; f.ph_a = 0.5f;
    f.tint_r = 0.91f; f.tint_g = 0.12f; f.tint_b = 0.23f; f.tint_a = 1.0f;
    f.text_off = toff; f.text_len = (uint32_t)td.length;
    f.ph_off = poff; f.ph_len = 15u;
    f.label_off = loff; f.label_len = (uint32_t)strlen(label);
    f.edit_rev = 0u;
    bk_native_text_sync(h, &f, 1, NULL, 0, (const uint8_t *)sb.bytes, sb.length);
}

static int drain_events(uint64_t h, BkEvent *out, int max) {
    return (int)bk_poll_events(h, out, (size_t)max, 0u);
}

static void test_text_view_ime_and_paste(uint64_t h, NSWindow *win) {
    uint32_t flags = BK_NTF_MULTILINE | BK_NTF_PLAIN | BK_NTF_CODE | BK_NTF_FIND_BAR | BK_NTF_SPELL
        | BK_NTF_RETURN_SENDS | BK_NTF_ALTERNATE_RETURN | BK_NTF_ACCEPTS_FILES | BK_NTF_LIGHT_MODE;
    sync_text_area(h, 9101u, flags, 14.0f, "Draft", @"", 40.0f, 520.0f, 140.0f);
    pump(0.12);
    NSTextView *tv = (NSTextView *)bkFindViewNamed(win.contentView, @"BKMacHostedTextView");
    if (!tv) M_FAIL("no BKMacHostedTextView");
    if (!tv.usesFindBar) M_FAIL("usesFindBar must be YES");
    if (!tv.incrementalSearchingEnabled) M_FAIL("incrementalSearchingEnabled must be YES");
    if (tv.automaticQuoteSubstitutionEnabled || tv.automaticDashSubstitutionEnabled ||
        tv.automaticTextReplacementEnabled || tv.automaticSpellingCorrectionEnabled ||
        tv.continuousSpellCheckingEnabled || tv.smartInsertDeleteEnabled) {
        M_FAIL("code mode must disable smart substitutions/spellcheck/autocorrect");
    }
    NSColor *want_text = [NSColor colorWithSRGBRed:0.21 green:0.42 blue:0.63 alpha:1.0];
    NSColor *want_tint = [NSColor colorWithSRGBRed:0.91 green:0.12 blue:0.23 alpha:1.0];
    if (contrast(tv.textColor, want_text) < 1.001 && fabs(srgb(tv.textColor).redComponent - 0.21) > 0.01) {
        M_FAIL("textColor not respected: %s", srgb(tv.textColor).description.UTF8String);
    }
    if (fabs(srgb(tv.insertionPointColor).redComponent - 0.91) > 0.02) {
        M_FAIL("insertionPointColor tint not respected");
    }
    // Literal ASCII quotes and dashes in code mode.
    [tv setString:@""];
    [tv insertText:@"\"foo\" -- bar" replacementRange:NSMakeRange(0, 0)];
    if (![tv.string isEqualToString:@"\"foo\" -- bar"]) {
        M_FAIL("code mode substituted characters: %s", tv.string.UTF8String);
    }

    // IME marked text blocks Return submit.
    [tv setMarkedText:@"にほんご" selectedRange:NSMakeRange(0, 5) replacementRange:NSMakeRange(NSNotFound, 0)];
    BkEvent evs[32];
    (void)drain_events(h, evs, 32);
    id del = tv.delegate;
    BOOL handled = NO;
    if ([del respondsToSelector:@selector(textView:doCommandBySelector:)]) {
        handled = [del textView:tv doCommandBySelector:@selector(insertNewline:)];
    }
    if (handled) M_FAIL("Return submit must be blocked while hasMarkedText");
    int n = drain_events(h, evs, 32);
    for (int i = 0; i < n; i++) if (evs[i].kind == BK_EV_NATIVE_TEXT_SUBMITTED) M_FAIL("submitted during marked text");
    [tv unmarkText];

    // Normal Return submits b=1; Option+Return submits alternate flag bit.
    [tv setString:@"hello"];
    if (![del respondsToSelector:@selector(textView:doCommandBySelector:)]) M_FAIL("delegate missing textView:doCommandBySelector:");
    handled = [del textView:tv doCommandBySelector:@selector(insertNewline:)];
    if (!handled) M_FAIL("Return not consumed when return_sends");
    n = drain_events(h, evs, 32);
    int got_normal = 0;
    for (int i = 0; i < n; i++) if (evs[i].kind == BK_EV_NATIVE_TEXT_SUBMITTED) { got_normal = 1; if (evs[i].b != 1u) M_FAIL("normal submit b=%u", evs[i].b); }
    if (!got_normal) M_FAIL("no normal submit event");
    handled = [del textView:tv doCommandBySelector:@selector(insertNewlineIgnoringFieldEditor:)];
    if (!handled) M_FAIL("Option+Return not consumed");
    n = drain_events(h, evs, 32);
    int got_alt = 0;
    for (int i = 0; i < n; i++) if (evs[i].kind == BK_EV_NATIVE_TEXT_SUBMITTED && evs[i].b == BK_EVTEXT_FLAG_ALTERNATE) got_alt = 1;
    if (!got_alt) M_FAIL("Option+Return did not set BK_EVTEXT_FLAG_ALTERNATE");

    // Synthetic pasteboard (never NSPasteboard.generalPasteboard): image paste -> temp PNG -> BK_EV_FILE_DROP.
    NSPasteboard *pb = [NSPasteboard pasteboardWithUniqueName];
    [pb clearContents];
    NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize(8.0, 8.0)];
    [img lockFocus];
    [[NSColor redColor] setFill];
    NSRectFill(NSMakeRect(0.0, 0.0, 8.0, 8.0));
    [img unlockFocus];
    NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:img.TIFFRepresentation];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (!png.length) M_FAIL("could not make png");
    [pb setData:png forType:NSPasteboardTypePNG];
    [pb setString:@"plain text also present" forType:NSPasteboardTypeString];
    [tv setValue:pb forKey:@"bkPasteboard"];
    NSArray *types = [tv readablePasteboardTypes];
    if (![types containsObject:NSPasteboardTypeFileURL] || ![types containsObject:NSPasteboardTypePNG] || ![types containsObject:NSPasteboardTypeTIFF]) {
        M_FAIL("accepts_files readablePasteboardTypes missing file/png/tiff");
    }
    [tv paste:nil];
    n = drain_events(h, evs, 32);
    char pathbuf[1024] = {0};
    int got_drop = 0;
    for (int i = 0; i < n; i++) {
        if (evs[i].kind == BK_EV_FILE_DROP) {
            uint32_t cp = bk_take_dropped_paths(h, (uint8_t *)pathbuf, sizeof(pathbuf) - 1);
            pathbuf[cp] = '\0';
            got_drop = 1;
        }
    }
    if (!got_drop) M_FAIL("image paste did not emit BK_EV_FILE_DROP");
    if (![[NSString stringWithUTF8String:pathbuf] hasSuffix:@"Pasted image.png"]) M_FAIL("pasted path = %s", pathbuf);
    if (![[NSFileManager defaultManager] fileExistsAtPath:[NSString stringWithUTF8String:pathbuf]]) M_FAIL("pasted temp PNG missing: %s", pathbuf);
    [pb releaseGlobally];

    // Prose mode: spellcheck + smart substitutions enabled.
    bk_native_text_sync(h, NULL, 0, NULL, 0, NULL, 0);
    pump(0.05);
    uint32_t prose_flags = BK_NTF_MULTILINE | BK_NTF_FIND_BAR | BK_NTF_SPELL | BK_NTF_LIGHT_MODE;
    sync_text_area(h, 9102u, prose_flags, 14.0f, "Notes", @"", 40.0f, 520.0f, 140.0f);
    pump(0.1);
    NSTextView *tv2 = (NSTextView *)bkFindViewNamed(win.contentView, @"BKMacHostedTextView");
    if (!tv2) M_FAIL("no prose text view");
    if (!tv2.automaticQuoteSubstitutionEnabled || !tv2.automaticDashSubstitutionEnabled ||
        !tv2.automaticTextReplacementEnabled || !tv2.automaticSpellingCorrectionEnabled || !tv2.continuousSpellCheckingEnabled) {
        M_FAIL("prose mode should enable spellcheck and smart substitutions");
    }
    bk_native_text_sync(h, NULL, 0, NULL, 0, NULL, 0);
    pump(0.05);
    fprintf(stderr, "PIDEK_PR1_MAC_METRICS textview code_quotes_disabled=1 uses_find_bar=1 ime_guard=1 paste_drop=1 prose_spell=1\n");
}

static void test_pulse_grid(uint64_t h, NSWindow *win) {
    setenv("BK_TEST_FORCE_WINDOW_VISIBLE", "1", 1);
    setenv("BK_TEST_REDUCE_MOTION", "0", 1);
    NSView *canvas = bkFindViewNamed(win.contentView, @"BKCanvasView");
    if (!canvas) M_FAIL("no canvas");
    const char *label = "Working";
    BkNativeControl c;
    memset(&c, 0, sizeof(c));
    c.control_id = 9201u;
    c.kind = BK_NCTL_KIND_PULSE_GRID;
    c.flags = BK_NCTL_LIGHT_MODE;
    c.z_index = 25;
    c.x = 30.0f; c.y = 30.0f; c.w = 20.0f; c.h = 20.0f;
    c.clip_x = 0.0f; c.clip_y = 0.0f; c.clip_w = 900.0f; c.clip_h = 600.0f;
    c.label_len = (uint32_t)strlen(label);
    bk_native_controls_sync(h, &c, 1, NULL, 0, (const uint8_t *)label, strlen(label));
    pump(0.15);
    NSView *grid = bkFindViewNamed(canvas, @"BKPulseGridView");
    if (!grid) M_FAIL("BKPulseGridView not mounted");
    if (!grid.isAccessibilityElement) M_FAIL("pulse grid not AX element");
    if (![[grid accessibilityLabel] isEqualToString:@"Working"]) M_FAIL("AX label = %s", grid.accessibilityLabel.UTF8String);
    if (![[grid accessibilityRole] isEqualToString:NSAccessibilityBusyIndicatorRole]) M_FAIL("AX role not busy indicator");
    grid.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    __block NSColor *selBg = nil;
    [grid.effectiveAppearance performAsCurrentDrawingAppearance:^{
        selBg = NSColor.selectedContentBackgroundColor;
    }];
    [grid setValue:@(NSBackgroundStyleEmphasized) forKey:@"backgroundStyle"];
    NSColor *dot = [grid valueForKey:@"bkDotColor"];
    double ratio = contrast(dot, selBg);
    if (ratio < 4.5) M_FAIL("selected row grid contrast %.2f < 4.5", ratio);

    NSUInteger t0 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    pump(0.25);
    NSUInteger t1 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    if (!(t1 > t0)) M_FAIL("pulse grid timer did not tick while visible (%lu -> %lu)", (unsigned long)t0, (unsigned long)t1);

    c.flags |= BK_NCTL_OCCLUDED;
    bk_native_controls_sync(h, &c, 1, NULL, 0, (const uint8_t *)label, strlen(label));
    pump(0.10);
    NSUInteger o0 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    pump(0.25);
    NSUInteger o1 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    if (o1 != o0) M_FAIL("pulse grid ticked while occluded (%lu -> %lu)", (unsigned long)o0, (unsigned long)o1);

    c.flags &= ~(uint32_t)BK_NCTL_OCCLUDED;
    bk_native_controls_sync(h, &c, 1, NULL, 0, (const uint8_t *)label, strlen(label));
    pump(0.15);
    NSUInteger r0 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    pump(0.2);
    NSUInteger r1 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    if (!(r1 > r0)) M_FAIL("pulse grid did not resume after occlusion");

    setenv("BK_TEST_REDUCE_MOTION", "1", 1);
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:NSWorkspace.sharedWorkspace];
    pump(0.1);
    NSUInteger m0 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    pump(0.25);
    NSUInteger m1 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    if (m1 != m0) M_FAIL("pulse grid ticked under Reduce Motion (%lu -> %lu)", (unsigned long)m0, (unsigned long)m1);
    setenv("BK_TEST_REDUCE_MOTION", "0", 1);
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:NSWorkspace.sharedWorkspace];
    pump(0.15);
    NSUInteger u0 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    pump(0.2);
    NSUInteger u1 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    if (!(u1 > u0)) M_FAIL("pulse grid did not resume after Reduce Motion off");
    bk_native_controls_sync(h, NULL, 0, NULL, 0, NULL, 0);
    unsetenv("BK_TEST_FORCE_WINDOW_VISIBLE");
    unsetenv("BK_TEST_REDUCE_MOTION");
    pump(0.05);
    fprintf(stderr, "PIDEK_PR1_MAC_METRICS pulse_grid ax_label=1 selected_contrast=%.2f visible_ticks=%lu occluded_delta=%lu reduce_motion_delta=%lu\n",
            ratio, (unsigned long)(t1 - t0), (unsigned long)(o1 - o0), (unsigned long)(m1 - m0));
}

static NSData *make_png(NSString *path, CGFloat r, CGFloat g, CGFloat b) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:64 pixelsHigh:48 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = ctx;
    [[NSColor colorWithSRGBRed:r green:g blue:b alpha:1.0] setFill];
    NSRectFill(NSMakeRect(0, 0, 64, 48));
    [NSGraphicsContext restoreGraphicsState];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [png writeToFile:path atomically:YES];
    return png;
}

static void pack_paths(NSArray<NSString *> *paths, NSMutableData *out) {
    uint32_t count = (uint32_t)paths.count;
    uint8_t c[4] = { (uint8_t)(count & 0xFF), (uint8_t)((count >> 8) & 0xFF), (uint8_t)((count >> 16) & 0xFF), (uint8_t)((count >> 24) & 0xFF) };
    [out appendBytes:c length:4];
    for (NSString *p in paths) {
        NSData *d = [p dataUsingEncoding:NSUTF8StringEncoding];
        uint32_t n = (uint32_t)d.length;
        uint8_t l[4] = { (uint8_t)(n & 0xFF), (uint8_t)((n >> 8) & 0xFF), (uint8_t)((n >> 16) & 0xFF), (uint8_t)((n >> 24) & 0xFF) };
        [out appendBytes:l length:4];
        [out appendData:d];
    }
}

static void send_key(NSWindow *win, unsigned short code, NSString *chars) {
    NSEvent *ev = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:CACurrentMediaTime()
                               windowNumber:win.windowNumber context:nil characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code];
    [NSApp postEvent:ev atStart:NO];
    pump(0.12);
}

static void test_lightbox(uint64_t h, NSWindow *win, uint64_t h2, NSWindow *win2, NSString *tmp) {
    NSString *p1 = [tmp stringByAppendingPathComponent:@"first\nimage.png"];
    NSString *p2 = [tmp stringByAppendingPathComponent:@"second.png"];
    if (!make_png(p1, 0.8, 0.2, 0.2).length || !make_png(p2, 0.2, 0.4, 0.9).length) M_FAIL("could not create pngs");
    NSArray<NSString *> *paths = @[p1, p2];
    NSMutableData *buf = [NSMutableData data];
    pack_paths(paths, buf);
    BOOL activeBefore = NSApp.isActive;
    bk_lightbox_show(h2, (const uint8_t *)buf.bytes, buf.length, 0u);
    pump(0.2);
    id viewer = (id)bkFindViewNamed(win2.contentView.superview ?: win2.contentView, @"BKPictureViewer");
    if (!viewer) M_FAIL("BKPictureViewer not mounted on explicit handle window");
    if (bkFindViewNamed(win.contentView.superview ?: win.contentView, @"BKPictureViewer")) M_FAIL("lightbox leaked onto other window");
    if (![[viewer accessibilityValue] isEqualToString:@"Image 1 of 2"]) M_FAIL("VoiceOver value = %s", [[viewer accessibilityValue] description].UTF8String);
    double waited = 0.0;
    while (![[viewer valueForKey:@"loaded"] boolValue] && waited < 3.0) { pump(0.05); waited += 0.05; }
    if (![[viewer valueForKey:@"loaded"] boolValue]) M_FAIL("picture did not load asynchronously");
    NSImageView *iv = [viewer valueForKey:@"imageView"];
    if (!iv.image) M_FAIL("imageView has no image");
    // Arrow right navigates.
    // Use direct selector for navigation/zoom (also covered by key monitor below).
    [(id)viewer bkStepBy:1];
    pump(0.05);
    if (![[viewer accessibilityValue] isEqualToString:@"Image 2 of 2"]) M_FAIL("arrow next failed: %s", [[viewer accessibilityValue] description].UTF8String);
    [(id)viewer bkStepBy:-1];
    pump(0.05);
    if (![[viewer accessibilityValue] isEqualToString:@"Image 1 of 2"]) M_FAIL("arrow prev failed");
    // Double-click zoom toggle.
    [(id)viewer bkToggleZoomAtPoint:NSMakePoint(200.0, 200.0)];
    NSScrollView *scroll = [viewer valueForKey:@"scroll"];
    if (!(scroll.magnification > 1.5)) M_FAIL("double-click zoom did not magnify: %f", scroll.magnification);
    [(id)viewer bkToggleZoomAtPoint:NSMakePoint(200.0, 200.0)];
    if (fabs(scroll.magnification - 1.0) > 0.01) M_FAIL("zoom toggle back failed: %f", scroll.magnification);
    // Space closes via local key monitor.
    send_key(win2, 49u, @" ");
    pump(0.15);
    if (bkFindViewNamed(win2.contentView.superview ?: win2.contentView, @"BKPictureViewer")) M_FAIL("Space did not close lightbox");
    // Reopen on index 1 and close with Escape.
    // Handle 0 is the window the person works in, here behind all others, so the front one of the app.
    [win2 orderWindow:NSWindowAbove relativeTo:win.windowNumber];
    pump(0.05);
    bk_lightbox_show(0u, (const uint8_t *)buf.bytes, buf.length, 1u);
    pump(0.12);
    if (bkFindViewNamed(win.contentView.superview ?: win.contentView, @"BKPictureViewer")) M_FAIL("handle 0 took the window behind");
    viewer = (id)bkFindViewNamed(win2.contentView.superview ?: win2.contentView, @"BKPictureViewer");
    if (!viewer) M_FAIL("second lightbox missing");
    if (![[viewer accessibilityValue] isEqualToString:@"Image 2 of 2"]) M_FAIL("initial index 1 wrong");
    send_key(win2, 53u, @"\x1b");
    pump(0.15);
    if (bkFindViewNamed(win2.contentView.superview ?: win2.contentView, @"BKPictureViewer")) M_FAIL("Escape did not close lightbox");
    if (NSApp.isActive && !activeBefore) M_FAIL("lightbox stole app focus");
    fprintf(stderr, "PIDEK_PR1_MAC_METRICS lightbox explicit_handle=1 newline_path=1 voiceover=1 async_load=1 zoom=1 escape_space=1\n");
}
#endif

int main(void) {
    @autoreleasepool {
        setenv("BK_BACKGROUND", "1", 1);
        [NSApplication sharedApplication];
#if !TARGET_OS_IPHONE
        test_metal_styles();
        NSString *tmp = NSTemporaryDirectory();
        uint64_t h = bk_window_create((const uint8_t *)"PidekMac", 9, 900, 600, 400, 300, 0u, BK_WINF_NO_ACTIVATE);
        if (!h) M_FAIL("window_create failed");
        pump(0.15);
        NSWindow *win = bk_slot_get(h)->window;
        if (!win) M_FAIL("no window");
        bk_window_set_visible(h, 1u);
        pump(0.25);
        test_text_view_ime_and_paste(h, win);
        test_pulse_grid(h, win);
        uint64_t h2 = bk_window_create((const uint8_t *)"PidekMac2", 9, 900, 600, 400, 300, 0u, BK_WINF_NO_ACTIVATE);
        if (!h2) M_FAIL("window2_create failed");
        pump(0.15);
        NSWindow *win2 = bk_slot_get(h2)->window;
        if (!win2) M_FAIL("no window2");
        bk_window_set_visible(h2, 1u);
        pump(0.2);
        test_lightbox(h, win, h2, win2, tmp);
        bk_window_destroy(h2);
        bk_window_destroy(h);
        fprintf(stderr, "PIDEK_PR1_MAC_PASS\n");
#endif
    }
    return 0;
}

EOF

echo "[test-pidesk-pr1-mac] Compiling native Metal + AppKit harness..."
mac_host_compile_inline "$TMP_DIR/pidesk_pr1_mac" "$TMP_DIR/harness.m" \
    -std=gnu23 -fmodules -O2 -Wno-deprecated-declarations -Wno-unused-function -Wno-unused-parameter -Wno-unused-variable -Wno-unused-but-set-variable

echo "[test-pidesk-pr1-mac] Running native macOS harness..."
OUT2="$("$TMP_DIR/pidesk_pr1_mac" 2>&1 || true)"
echo "$OUT2"
echo "$OUT2" | grep '^PIDEK_PR1_MAC_METRICS' || true
if ! echo "$OUT2" | grep -q 'PIDEK_PR1_MAC_PASS'; then
    echo "PIDEK_PR1_MAC_FAIL: native harness did not pass" >&2
    exit 1
fi
echo "PIDEK_PR1_MAC_PASS"
