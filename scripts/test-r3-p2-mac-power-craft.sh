#!/usr/bin/env bash
# R3-P2: a Mac app at rest uses no power, and behaves like a Mac app where that is easy to get wrong.
#   the host alone
#     memory  a covered window under memory pressure: nothing takes its GPU memory back, and it submits nothing
#     (a) the app overwrites a text field while someone types in it, then Undo: no NSRangeException
#     (b) the first key in a new window: no NSInternalInconsistencyException, and the window has its undo manager at once
#     (c) the color panel says nothing to the target it had before
#     (d) NSWindowRestoration is there, and quitting keeps the name a window's frame is saved under
#     (e) bk_window_focus with BK_BACKGROUND=1 leaves the focus where it is
#     (f) an accent color picked in System Settings wins over the app's tint
#     (g) a JPEG of 12 megapixels at 256 px is never decoded whole
#     (h) a picture of a window leaves its GPU time and cached scene alone, and the ring knows why a scene was drawn anew
#         and Services, popovers, tracking areas, parked glass, the frame rate and the sidebar
#   rows100k, a real app
#     idle    no frames, no GPU work, at most 1 wakeup and 1 ms of CPU a second, in a window that shows and in a covered one
#     resume  Quit with two windows, and both are back at the next launch
#   ./scripts/test-r3-p2-mac-power-craft.sh [host|app]
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
. "$(dirname "$0")/lib-test-harness.sh"
PART="${1:-all}"
case "$PART" in all|host|app) ;; *) echo "unknown part: $PART" >&2; exit 2 ;; esac
test_harness_init bk_r3p2_mac
BUNDLE="" # of the app that this test builds: what macOS keeps for it goes too
trap '[[ -z "$BUNDLE" ]] || { defaults delete "$BUNDLE" >/dev/null 2>&1 || true; rm -rf "$HOME/Library/Saved Application State/$BUNDLE.savedState" "$HOME/Library/Preferences/$BUNDLE.plist"; }; rm -rf "$TMP_DIR"' EXIT
export BK_BACKGROUND=1

host_test() {
cat > "$TMP_DIR/metal.m" <<'OBJC'
// The Metal side, with a count of what ImageIO is asked for and a look into the engine.
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
int g_wholeDecodes = 0;
size_t g_largestThumb = 0;
CGImageRef countedImage(CGImageSourceRef s, size_t i, CFDictionaryRef o) { g_wholeDecodes++; return CGImageSourceCreateImageAtIndex(s, i, o); }
CGImageRef countedThumb(CGImageSourceRef s, size_t i, CFDictionaryRef o) {
    CGImageRef img = CGImageSourceCreateThumbnailAtIndex(s, i, o);
    if (img) g_largestThumb = MAX(g_largestThumb, MAX(CGImageGetWidth(img), CGImageGetHeight(img)));
    return img;
}
#define CGImageSourceCreateImageAtIndex countedImage
#define CGImageSourceCreateThumbnailAtIndex countedThumb
#include "bloodkit_metal.m"

typedef struct { BOOL valid, isVolatile; double gpuMs; uint64_t hash; void *scene; uint32_t w, h; } EngineLook;
EngineLook engineLook(BkMetalEngine *e) {
    return (EngineLook){e->sceneCacheValid, e->isVolatile, e->lastGpuMs, e->cachedSceneHash, (__bridge void *)e->sceneTex, e->cachedSceneW, e->cachedSceneH};
}
/// How much of the engine's memory macOS may not take: its targets, its glyphs and the buffers of its layers.
int enginePermanent(BkMetalEngine *e, int *all) {
    int n = 0;
    *all = 0;
    id<MTLTexture> made[4] = {e->sceneTex, e->glassMipTex, e->atlas.monoTex, e->atlas.colorTex};
    for (int i = 0; i < 4; i++) {
        if (!made[i]) continue;
        (*all)++;
        if ([made[i] setPurgeableState:MTLPurgeableStateKeepCurrent] == MTLPurgeableStateNonVolatile) n++;
    }
    return n;
}
void engineSetGpuMs(BkMetalEngine *e, double ms) { e->lastGpuMs = ms; }
void engineSettle(BkMetalEngine *e) {
    for (uint32_t i = 0; i < BK_RING_SLOTS; i++) [e->slotCmdBuf[i] waitUntilCompleted];
}
id<MTLTexture> engineTexture(BkMetalEngine *e, uint32_t tex) { return tex ? e->textures[tex - 1] : nil; }
OBJC

cat > "$TMP_DIR/harness.m" <<'OBJC'
#define BK_HARNESS_FAIL_PREFIX "R3P2_MAC_FAIL"
#include "mac_harness.h"
static int g_wakeCalls = 0; // of AppKit's side of the host
static void countedVolatile(BkMetalEngine *e, BOOL v) { if (!v) g_wakeCalls++; bk_metal_set_volatile(e, v); }
#define bk_metal_set_volatile countedVolatile
#include "bloodkit_appkit.m"
#include <ImageIO/ImageIO.h>

typedef struct { BOOL valid, isVolatile; double gpuMs; uint64_t hash; void *scene; uint32_t w, h; } EngineLook;
extern EngineLook engineLook(BkMetalEngine *e);
extern int enginePermanent(BkMetalEngine *e, int *all);
extern void engineSetGpuMs(BkMetalEngine *e, double ms);
extern void engineSettle(BkMetalEngine *e);
extern id<MTLTexture> engineTexture(BkMetalEngine *e, uint32_t tex);
extern int g_wholeDecodes;
extern size_t g_largestThumb;

#define PASS(fmt, ...) printf("ok  " fmt "\n", ##__VA_ARGS__)

/// The test's windows may lie under others, so it says itself what shows.
static NSWindowOcclusionState g_shows = NSWindowOcclusionStateVisible;
static NSWindowOcclusionState shows(id self, SEL cmd) { (void)self; (void)cmd; return g_shows; }
static void setShows(uint64_t h, BOOL visible) {
    g_shows = visible ? NSWindowOcclusionStateVisible : 0;
    [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidChangeOcclusionStateNotification object:bk_slot_get(h)->window];
}

static uint32_t present(uint64_t h, float shade, BOOL glass) {
    BkFrameHeader hdr;
    memset(&hdr, 0, sizeof(hdr));
    hdr.width_pt = 500; hdr.height_pt = 400; hdr.backing_scale = 2.0f;
    hdr.is_light_mode = 1.0f; hdr.era_progress = 5.0f; hdr.era_timeline = 1.0f;
    hdr.flags = glass ? BK_FRAME_NEEDS_BLUR : 0u;
    BkUIInstance u;
    memset(&u, 0, sizeof(u));
    u.rect = (BkVec4){0, 0, 600, 500}; // not the whole window: that would be a plain color without a drawable
    u.clip_rect = (BkVec4){0, 0, 1000, 800};
    u.fill_color = u.fill_color_bottom = (BkVec4){shade, 0.5f, 0.25f, 1};
    u.params0 = (BkVec4){0, 0, 0, 1}; u.params1 = (BkVec4){1, 0, 0, 2}; u.xform = (BkVec4){0, 0, 0, 1};
    hdr.ui_layer_count[0] = 1;
    return bk_present_frame(h, &hdr, &u, 1, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

static uint64_t openWindow(const char *title) {
    uint64_t h = bk_window_create((const uint8_t *)title, strlen(title), 500, 400, 200, 150, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
    CHECK(h != 0, "no window");
    return h;
}

static uint32_t countEvents(uint64_t h, uint32_t kind) {
    BkEvent evs[256];
    uint32_t n = bk_poll_events(h, evs, 256, 0), hits = 0;
    for (uint32_t i = 0; i < n; i++) if (evs[i].kind == kind) hits++;
    return hits;
}

/// As an app does: it reads what was typed, and then shows a text of its own.
static uint32_t g_rev = 0;
static void syncField(uint64_t h, NSString *text, uint32_t flags) {
    BkEvent evs[256];
    uint32_t n = bk_poll_events(h, evs, 256, 0);
    for (uint32_t i = 0; i < n; i++) if (evs[i].kind == BK_EV_NATIVE_TEXT_CHANGED) g_rev = evs[i].c & BK_NTF_POLL_REV_MASK;
    BkNativeTextField f;
    memset(&f, 0, sizeof(f));
    f.field_id = 1; f.flags = flags; f.x = f.clip_x = 20; f.y = f.clip_y = 60; f.w = f.clip_w = 200; f.h = f.clip_h = 28;
    f.font_size_pt = 13; f.text_a = 1; f.edit_rev = g_rev;
    NSData *d = [text dataUsingEncoding:NSUTF8StringEncoding];
    f.text_len = (uint32_t)d.length;
    bk_native_text_sync(h, &f, 1, NULL, 0, d.bytes, d.length);
}

static void testMemory(void) {
    uint64_t h = openWindow("Memory");
    BkWindowSlot *slot = bk_slot_get(h);
    CHECK(present(h, 0.5f, YES), "no first frame");
    pumpRunLoop(0.1);
    CHECK(present(h, 0.6f, YES), "no second frame");
    int all = 0;
    CHECK(enginePermanent(slot->metal, &all) > 0, "a window that shows has none of its memory");
    setShows(h, NO);
    pumpRunLoop(0.05);
    (void)countEvents(h, 0);
    CHECK(engineLook(slot->metal).isVolatile && enginePermanent(slot->metal, &all) == 0 && all > 0, "a covered window keeps its memory");
    BkProbeTotals before, after;
    bk_gpu_probe_totals(&before);
    g_wakeCalls = 0;
    uint32_t told = 0;
    for (int i = 0; i < 20; i++) {
        bk_memory_pressure();
        pumpRunLoop(0.02);
        told += countEvents(h, BK_EV_MEMORY_WARNING);
    }
    int permanent = enginePermanent(slot->metal, &all);
    CHECK(g_wakeCalls == 0, "memory pressure woke a covered window %d times", g_wakeCalls);
    // An app that draws all the same, as for a timer
    uint32_t shown = 0;
    for (int i = 0; i < 20; i++) { bk_request_frame(h, 1); shown += present(h, 0.01f * (float)i, YES); pumpRunLoop(0.005); }
    bk_gpu_probe_totals(&after);
    CHECK(after.wakes == before.wakes && permanent == 0 && enginePermanent(slot->metal, &all) == 0, "a covered window took %llu times its memory back",
          after.wakes - before.wakes);
    CHECK(shown == 0 && after.frames == before.frames && after.gpu_submissions == before.gpu_submissions, "a covered window drew");
    CHECK(slot->canvas.isDisplayLinkPaused && told == 0, "a covered window heard of it %u times", told);
    int covered = g_wakeCalls;
    setShows(h, YES);
    CHECK(countEvents(h, BK_EV_MEMORY_WARNING) == 1u, "the app didn't hear of it when the window came back");
    CHECK(present(h, 0.7f, YES) && !engineLook(slot->metal).isVolatile, "the window came back without a frame");
    PASS("memory: 20 warnings, 20 frames asked for: %d calls to bk_metal_set_volatile(NO), %llu wakes, %llu GPU submissions, 0 of %d textures permanent",
         covered, after.wakes - before.wakes, after.gpu_submissions - before.gpu_submissions, all);
    setenv("BK_LOOK_FORCE_DRAW", "1", 1);
    setShows(h, NO);
    CHECK(![slot->canvas nobodySees] && !slot->canvas->_hiddenWindow && present(h, 0.8f, YES),
          "bk look lost its frame under another window");
    unsetenv("BK_LOOK_FORCE_DRAW");
    setShows(h, NO);
    CHECK([slot->canvas nobodySees] && !present(h, 0.9f, YES), "occlusion suppression did not return");
    setShows(h, YES);
    PASS("only bk look draws a covered window");
    bk_window_destroy(h);
}

static void testUndo(void) {
    g_rev = 0;
    uint64_t h = openWindow("Undo");
    NSWindow *win = bk_slot_get(h)->window;
    NSUndoManager *eager = bk_slot_get(h)->undo_mgr;
    CHECK(eager && [win.delegate windowWillReturnUndoManager:win] == eager && win.undoManager == eager, "(b) the window has another undo manager");
    CHECK(present(h, 0.5f, NO), "no frame");
    int thrown[2] = {0, 0};
    for (int area = 0; area < 2; area++) {
        uint32_t flags = area ? BK_NTF_MULTILINE : 0u;
        for (int round = 0; round < 5; round++) {
            syncField(h, @"", flags | BK_NTF_FORCE_TEXT);
            bk_native_text_set_focus(h, 1, 1);
            NSTextView *editor = (NSTextView *)win.firstResponder;
            CHECK([editor isKindOfClass:[NSTextView class]], "no field has the focus, but %@", editor);
            @try {
                [editor insertText:@"a long line of typed text" replacementRange:editor.selectedRange];
            } @catch (NSException *e) { thrown[1]++; printf("BAD first key: %s\n", e.description.UTF8String); }
            CHECK(editor.undoManager != eager && editor.undoManager.canUndo && editor.undoManager.groupsByEvent, "(b) typing went to %@", editor.undoManager);
            if (round % 2) pumpRunLoop(0.02);
            syncField(h, @"new", flags | BK_NTF_FORCE_TEXT); // the app shows another record
            CHECK([editor.string isEqualToString:@"new"], "the app's text did not come, but '%@'", editor.string);
            @try {
                [win.firstResponder tryToPerform:@selector(undo:) with:nil];
                if (editor.undoManager.canUndo) [editor.undoManager undo];
            } @catch (NSException *e) { thrown[0]++; printf("BAD Undo: %s\n", e.description.UTF8String); }
            CHECK([editor.string isEqualToString:@"new"], "(a) Undo put '%@' into another record", editor.string);
        }
        bk_native_text_set_focus(h, 0, 0);
        bk_native_text_sync(h, NULL, 0, NULL, 0, NULL, 0);
        pumpRunLoop(0.05);
    }
    CHECK(thrown[0] == 0 && thrown[1] == 0, "(a) %d and (b) %d exceptions", thrown[0], thrown[1]);
    PASS("(a) Undo after the app overwrote the text: 0 NSRangeException in 10 rounds, single line and area");
    PASS("(b) first key in a new window: 0 NSInternalInconsistencyException, undo manager at once and the same as the window's");

    // The app's steps have a target each, and clearing takes typing along
    bk_undo_register(h, 1, (const uint8_t *)"One", 3);
    bk_undo_register(h, 2, (const uint8_t *)"Two", 3);
    bk_undo_perform(h);
    CHECK(bk_undo_can_undo(h) && bk_undo_can_redo(h), "Undo took more than one step");
    syncField(h, @"", BK_NTF_FORCE_TEXT);
    bk_native_text_set_focus(h, 1, 1);
    NSTextView *editor = (NSTextView *)win.firstResponder;
    [editor insertText:@"typed" replacementRange:editor.selectedRange];
    bk_undo_clear(h);
    CHECK(!bk_undo_can_undo(h) && !bk_undo_can_redo(h) && !editor.undoManager.canUndo, "clearing left something to undo");
    BKCanvasView *canvas = bk_slot_get(h)->canvas;
    NSMenuItem *cut = [[NSMenuItem alloc] initWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@""];
    NSMenuItem *none = [[NSMenuItem alloc] initWithTitle:@"Bold" action:@selector(underline:) keyEquivalent:@""];
    CHECK(![canvas validateUserInterfaceItem:cut] && ![canvas validateUserInterfaceItem:none], "Cut is on with nothing to cut");
    bk_set_ime_rect(h, 10, 10, 2, 20);
    CHECK([canvas validateUserInterfaceItem:cut], "Cut is off in a drawn field");
    bk_set_ime_rect(h, 0, 0, 0, 0);
    PASS("undo steps of their own, clearing takes typing along, and Edit items are off where they do nothing");
    bk_window_destroy(h);
}

@interface Spy : NSObject
@property int heard;
- (void)colorChanged:(id)sender;
@end
@implementation Spy
- (void)colorChanged:(id)sender { (void)sender; self.heard++; }
@end

static void testColorPanel(void) {
    uint64_t a = openWindow("A"), b = openWindow("B");
    present(a, 0.5f, NO); present(b, 0.5f, NO);
    NSColorPanel *panel = NSColorPanel.sharedColorPanel;
    Spy *spy = [Spy new];
    [panel setTarget:spy];
    [panel setAction:@selector(colorChanged:)];
    panel.color = [NSColor colorWithSRGBRed:0.1 green:0.2 blue:0.3 alpha:1];
    CHECK(spy.heard == 1, "the panel told its target %d times, so this test shows nothing", spy.heard);
    spy.heard = 0;
    (void)countEvents(a, 0); (void)countEvents(b, 0);
    bk_color_panel_show(a, 0.9f, 0.1f, 0.1f, 1.0f);
    uint32_t atA = countEvents(a, BK_EV_COLOR_CHANGED);
    bk_color_panel_show(b, 0.1f, 0.9f, 0.1f, 1.0f);
    uint32_t atA2 = countEvents(a, BK_EV_COLOR_CHANGED), atB = countEvents(b, BK_EV_COLOR_CHANGED);
    CHECK(spy.heard == 0 && atA == 0 && atA2 == 0 && atB == 0, "(c) %d to the old target, %u, %u and %u to windows", spy.heard, atA, atA2, atB);
    panel.color = [NSColor colorWithSRGBRed:0.5 green:0.5 blue:0.9 alpha:1];
    CHECK(countEvents(b, BK_EV_COLOR_CHANGED) == 1 && countEvents(a, BK_EV_COLOR_CHANGED) == 0, "(c) a picked color didn't come to its window");
    [panel orderOut:nil];

    BkNativeControl c;
    memset(&c, 0, sizeof(c));
    c.control_id = 9; c.kind = BK_NCTL_KIND_COLOR_WELL; c.x = c.clip_x = 20; c.y = c.clip_y = 60; c.w = c.clip_w = 44; c.h = c.clip_h = 24;
    bk_native_controls_sync(b, &c, 1, NULL, 0, NULL, 0);
    NSColorWell *well = (NSColorWell *)bkFindView(bk_slot_get(b)->window.contentView, [NSColorWell class]);
    CHECK(well, "no color well");
    [well activate:YES];
    [panel orderOut:nil];
    CHECK(well.isActive, "the color well did not become active");
    bk_native_controls_sync(b, NULL, 0, NULL, 0, NULL, 0);
    CHECK(!well.isActive, "a color well that is gone still listens to the panel");
    PASS("(c) opening the color panel: 0 calls to the target before, 0 events to either window, and a color well that goes lets go of it");
    bk_window_destroy(a);
    bk_window_destroy(b);
}

static void testAccent(void) {
    uint64_t h = openWindow("Accent");
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    NSDictionary *args = [ud volatileDomainForName:NSArgumentDomain];
    void (^pick)(NSNumber *) = ^(NSNumber *n) {
        NSMutableDictionary *d = [args mutableCopy] ?: [NSMutableDictionary dictionary];
        d[@"AppleAccentColor"] = n;
        [ud removeVolatileDomainForName:NSArgumentDomain];
        [ud setVolatileDomain:d forName:NSArgumentDomain];
    };
    bk_window_set_tint_color(h, 1.0f, 0.0f, 0.5f, 1.0f);
    int kept = 0;
    for (NSNumber *n in @[@-1, @0, @1, @2, @3, @4, @5, @6]) {
        pick(n);
        NSColor *want = [NSColor.controlAccentColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        BkSystemPrefs p;
        bk_get_system_prefs(h, &p);
        CHECK(fabs(p.accent_r - want.redComponent) < 0.002 && fabs(p.accent_g - want.greenComponent) < 0.002 && fabs(p.accent_b - want.blueComponent) < 0.002,
              "(f) accent %@ gave %.2f %.2f %.2f", n, p.accent_r, p.accent_g, p.accent_b);
        CHECK(!bk_effective_tint(bk_slot_get(h)), "(f) accent %@ leaves the tint on", n);
        kept++;
    }
    pick(nil);
    if (![ud objectForKey:@"AppleAccentColor"]) { // Multicolor on this Mac
        BkSystemPrefs p;
        bk_get_system_prefs(h, &p);
        CHECK(p.accent_r > 0.99f && p.accent_g < 0.01f && fabsf(p.accent_b - 0.5f) < 0.01f, "(f) Multicolor lost the app's tint");
    }
    PASS("(f) %d picked accent colors win over the app's tint, and Multicolor leaves it", kept);
    bk_window_destroy(h);
}

static void testPictures(void) {
    enum { W = 4000, H = 3000 };
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, W, H, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    for (int i = 0; i < 40; i++) {
        CGContextSetRGBFillColor(ctx, i / 40.0, 0.3, 1.0 - i / 40.0, 1);
        CGContextFillRect(ctx, CGRectMake(i * 100, 0, 100, H));
    }
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    NSMutableData *jpeg = [NSMutableData data];
    CGImageDestinationRef dst = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)jpeg, CFSTR("public.jpeg"), 1, NULL);
    CGImageDestinationAddImage(dst, img, NULL);
    CHECK(CGImageDestinationFinalize(dst), "no JPEG");
    CFRelease(dst); CGImageRelease(img); CGContextRelease(ctx); CGColorSpaceRelease(cs);
    NSString *path = [@(getenv("P2_TMP")) stringByAppendingPathComponent:@"large.jpg"], *cut = [@(getenv("P2_TMP")) stringByAppendingPathComponent:@"cut.jpg"];
    [jpeg writeToFile:path atomically:YES];
    [[jpeg subdataWithRange:NSMakeRange(0, jpeg.length / 2)] writeToFile:cut atomically:YES];

    uint64_t h = openWindow("Pictures");
    BkMetalEngine *eng = bk_slot_get(h)->metal;
    uint32_t w = 0, ht = 0;
    double t0 = CACurrentMediaTime();
    uint32_t tex = bk_metal_texture_load_file_sized(eng, (const uint8_t *)path.UTF8String, strlen(path.UTF8String), 256, &w, &ht);
    double ms = (CACurrentMediaTime() - t0) * 1000.0;
    CHECK(tex, "(g) the picture did not load");
    id<MTLTexture> t = engineTexture(eng, tex);
    CHECK(MAX(t.width, t.height) <= 256 && t.width > 0, "(g) the texture is %lu x %lu", (unsigned long)t.width, (unsigned long)t.height);
    CHECK(g_wholeDecodes == 0 && g_largestThumb <= 512, "(g) %d whole decodes, the largest picture made was %zu px", g_wholeDecodes, g_largestThumb);
    uint32_t bad = bk_metal_texture_load_file_sized(eng, (const uint8_t *)cut.UTF8String, strlen(cut.UTF8String), 256, &w, &ht);
    CHECK(!bad && g_wholeDecodes == 0, "(g) half a JPEG: texture %u, %d whole decodes", bad, g_wholeDecodes);
    PASS("(g) a JPEG of 4000 x 3000 at 256 px: texture %lu x %lu in %.1f ms, 0 whole decodes, largest thumbnail %zu px; half a file is refused",
         (unsigned long)t.width, (unsigned long)t.height, ms, g_largestThumb);
    bk_window_destroy(h);
}

static BkProbeFrame lastFrame(uint64_t h) {
    BkProbeFrame f[BK_PROBE_FRAMES];
    uint32_t n = bk_gpu_probe_copy_frames(bk_slot_get(h)->metal, f, BK_PROBE_FRAMES);
    CHECK(n > 0, "(h) the ring is empty");
    return f[n - 1];
}

static void testProbe(void) {
    uint64_t h = openWindow("Probe");
    BkMetalEngine *eng = bk_slot_get(h)->metal;
    CHECK(present(h, 0.5f, YES), "no frame");
    BkProbeFrame f = lastFrame(h);
    CHECK(f.path == BK_PROBE_SCENE_MISS && (f.causes & BK_SCENE_FIRST) && (f.causes & BK_SCENE_TARGETS), "(h) first frame: path %u, causes %x", f.path, f.causes);
    CHECK(present(h, 0.5f, YES), "no frame");
    f = lastFrame(h);
    CHECK(f.path == BK_PROBE_SCENE_HIT && f.causes == 0, "(h) the same frame: path %u, causes %x", f.path, f.causes);
    CHECK(present(h, 0.6f, YES), "no frame");
    f = lastFrame(h);
    CHECK(f.path == BK_PROBE_SCENE_MISS && f.causes == BK_SCENE_LAYER_0, "(h) another color: path %u, causes %x", f.path, f.causes);
    uint8_t px[16];
    memset(px, 200, sizeof(px));
    uint32_t tex = bk_metal_texture_load_rgba(eng, px, sizeof(px), 2, 2);
    CHECK(tex && present(h, 0.6f, YES), "no texture");
    f = lastFrame(h);
    CHECK(f.causes == BK_SCENE_TEXTURE_ADDED, "(h) a new texture: causes %x", f.causes);

    engineSettle(eng);
    engineSetGpuMs(eng, 1.2345);
    EngineLook before = engineLook(eng);
    CHECK(before.valid && before.scene, "(h) no cached scene");
    NSString *png = [@(getenv("P2_TMP")) stringByAppendingPathComponent:@"window.png"];
    BkFrameHeader hdr;
    memset(&hdr, 0, sizeof(hdr));
    hdr.width_pt = 640; hdr.height_pt = 480; hdr.backing_scale = 1.0f; hdr.era_progress = 5; hdr.era_timeline = 1;
    BkUIInstance u;
    memset(&u, 0, sizeof(u));
    u.rect = u.clip_rect = (BkVec4){0, 0, 640, 480};
    u.fill_color = u.fill_color_bottom = (BkVec4){0, 1, 0, 1};
    u.params0 = (BkVec4){0, 0, 0, 1}; u.params1 = (BkVec4){1, 0, 0, 1}; u.xform = (BkVec4){0, 0, 0, 1};
    hdr.ui_layer_count[0] = 1;
    uint64_t seq = lastFrame(h).seq;
    EngineLook after = before;
    for (int glassy = 1; glassy >= 0; glassy--) { // one without glass has no scene of its own
        hdr.flags = glassy ? BK_FRAME_NEEDS_BLUR : 0u;
        CHECK(bk_metal_render_png(eng, &hdr, &u, 1, NULL, 0, NULL, 0, NULL, 0, png.UTF8String), "(h) no picture");
        after = engineLook(eng);
        CHECK(after.gpuMs == 1.2345 && after.valid && after.scene == before.scene && after.hash == before.hash && after.w == before.w && after.h == before.h,
              "(h) a picture changed the window: GPU %.4f ms, scene valid %d, the same %d", after.gpuMs, after.valid, after.scene == before.scene);
        CHECK(lastFrame(h).seq == seq, "(h) a picture is in the window's ring");
    }
    CHECK(present(h, 0.6f, YES), "no frame");
    f = lastFrame(h);
    CHECK(f.path == BK_PROBE_SCENE_HIT && f.causes == 0, "(h) after a picture: path %u, causes %x", f.path, f.causes);
    for (int i = 0; i < 150; i++) present(h, 0.6f, YES);
    BkProbeFrame ring[BK_PROBE_FRAMES];
    CHECK(bk_gpu_probe_copy_frames(eng, ring, BK_PROBE_FRAMES) == 120, "(h) the ring doesn't hold 120 frames");
    for (int i = 1; i < 120; i++) CHECK(ring[i].seq == ring[i - 1].seq + 1, "(h) the ring has a hole");
    PASS("(h) two pictures of the window, with glass and without: lastGpuMs 1.2345 stays, sceneCacheValid %d stays, the next frame reuses the scene; ring of 120, causes FIRST|TARGETS, LAYER_0, TEXTURE_ADDED",
         after.valid);
    bk_window_destroy(h);
}

static void testChrome(void) {
    uint64_t h = openWindow("Chrome");
    BKCanvasView *canvas = bk_slot_get(h)->canvas;
    present(h, 0.5f, NO);
    [canvas updateTrackingAreas];
    CHECK(canvas.trackingAreas.count > 0, "no tracking area");
    for (NSTrackingArea *t in canvas.trackingAreas) {
        CHECK((t.options & NSTrackingActiveAlways) == 0 && (t.options & NSTrackingActiveInKeyWindow), "the mouse wakes a window behind others");
    }
    BkGlassRegion glass = {.x = 10, .y = 10, .w = 100, .h = 50, .radius_pt = 10, .alpha = 1, .style = 0, .id = 1};
    [canvas syncGlassRegions:&glass count:1];
    NSArray<BKGlassPoolEntry *> *pool = [canvas valueForKey:@"_glassPool"];
    int visible = 0, parked = 0;
    for (BKGlassPoolEntry *e in pool) if (!e.view.hidden) visible++;
    [canvas syncGlassRegions:NULL count:0];
    for (BKGlassPoolEntry *e in pool) if (e.view.hidden) parked++;
    CHECK(visible == 1 && parked == (int)pool.count, "%d glass views show, %d of %lu parked", visible, parked, (unsigned long)pool.count);
    CHECK(bk_link_max_fps(120, NO, NSProcessInfoThermalStateNominal) == 120 && bk_link_max_fps(75, NO, NSProcessInfoThermalStateFair) == 75 &&
          bk_link_max_fps(120, YES, NSProcessInfoThermalStateNominal) == 60 && bk_link_max_fps(120, NO, NSProcessInfoThermalStateSerious) == 30 &&
          bk_link_max_fps(120, YES, NSProcessInfoThermalStateCritical) <= 15, "the frame rate");

    // Services: selected rows go out, nothing comes back where nobody types
    const char *names = "First rowSecond rowOther";
    BkAxNode n[3];
    memset(n, 0, sizeof(n));
    for (int i = 0; i < 3; i++) { n[i].id = (uint32_t)i + 1; n[i].role = 15; }
    n[0].label_len = 9; n[1].label_off = 9; n[1].label_len = 10; n[2].label_off = 19; n[2].label_len = 5;
    bk_set_a11y_nodes(h, n, 3, (const uint8_t *)names, 24);
    CHECK([canvas validRequestorForSendType:NSPasteboardTypeString returnType:nil] != canvas, "a service without a selection");
    n[0].flags = n[1].flags = BK_AX_FLAG_SELECTED;
    bk_set_a11y_nodes(h, n, 3, (const uint8_t *)names, 24);
    CHECK([canvas validRequestorForSendType:NSPasteboardTypeString returnType:nil] == canvas, "no service for selected rows");
    CHECK([canvas validRequestorForSendType:NSPasteboardTypeString returnType:NSPasteboardTypeString] != canvas, "a service could write into rows");
    NSPasteboard *own = [NSPasteboard pasteboardWithUniqueName];
    CHECK([canvas writeSelectionToPasteboard:own types:@[NSPasteboardTypeString]] &&
          [[own stringForType:NSPasteboardTypeString] isEqualToString:@"First row\nSecond row"], "a service got '%@'", [own stringForType:NSPasteboardTypeString]);
    CHECK(![canvas readSelectionFromPasteboard:own], "rows took text");
    bk_set_ime_rect(h, 10, 10, 2, 20);
    CHECK([canvas validRequestorForSendType:nil returnType:NSPasteboardTypeString] == canvas && [canvas readSelectionFromPasteboard:own], "a drawn field took no text");
    CHECK(countEvents(h, BK_EV_IME_INSERT) == 1, "the text didn't reach the app");
    [own releaseGlobally];
    bk_set_ime_rect(h, 0, 0, 0, 0);

    // A popover keeps its place when it grows, and one that is torn off isn't closed
    BkSurfaceInfo info;
    [canvas syncPopover:50 open:YES anchorRect:CGRectMake(100, 100, 40, 20) contentSize:CGSizeMake(200, 100) preferredEdge:3 flags:1 outInfo:&info];
    pumpRunLoop(0.3);
    BKMacPopoverEntry *pop = ((NSDictionary *)[canvas valueForKey:@"_popovers"])[@50];
    CHECK(pop.popover.isShown, "no popover");
    NSPoint at = pop.subCanvas.frame.origin;
    [canvas syncPopover:50 open:YES anchorRect:CGRectMake(100, 100, 40, 20) contentSize:CGSizeMake(240, 140) preferredEdge:3 flags:1 outInfo:&info];
    CHECK(NSEqualPoints(pop.subCanvas.frame.origin, at) && info.width_pt == 240 && info.backing_scale == (float)pop.subCanvas.window.backingScaleFactor, "the popover moved");
    [canvas popoverDidClose:[NSNotification notificationWithName:NSPopoverDidCloseNotification object:pop.popover
                                                        userInfo:@{NSPopoverCloseReasonKey: NSPopoverCloseReasonDetachToWindow}]];
    CHECK(!pop.dismissed, "a popover that was torn off counts as closed");
    [canvas syncPopover:50 open:NO anchorRect:CGRectZero contentSize:CGSizeZero preferredEdge:3 flags:1 outInfo:&info];

    // Panes: no visual effect view under the page, which starts and ends where the panes do
    BkMacToolbarLayout tb;
    bk_mac_toolbar_layout(h, &tb);
    CHECK(tb.active == 0 && tb.content_top_y == 0, "a toolbar that is off takes %.0f points", tb.content_top_y);
    bkSyncStandardSplit(h, BK_MSPLIT_ENABLED | BK_MSPLIT_HAS_SIDEBAR | BK_MSPLIT_SIDEBAR_OPEN, 200.0f);
    pumpRunLoop(0.3);
    BkMacSplitLayout l;
    bk_mac_split_layout(h, &l);
    NSSplitViewController *split = (NSSplitViewController *)bk_slot_get(h)->window.contentViewController.childViewControllers.firstObject;
    NSSplitViewItem *content = split.splitViewItems.lastObject;
    CHECK(!bkFindView(content.viewController.view, [NSVisualEffectView class]), "a visual effect view lies under the page");
    if (@available(macOS 26.0, *)) CHECK(content.automaticallyAdjustsSafeAreaInsets, "the page's color ends at the sidebar");
    CHECK(l.sidebar_w >= 180 && l.content_x >= l.sidebar_x + l.sidebar_w && l.content_x <= l.sidebar_x + l.sidebar_w + 12 &&
          fabsf(l.content_x + l.content_w - 500.0f) < 1.0f, "sidebar %.1f + %.1f, page %.1f + %.1f", l.sidebar_x, l.sidebar_w, l.content_x, l.content_w);
    PASS("tracking areas, parked glass, frame rates, Services, popover, page beside a sidebar of %.0f points", l.sidebar_w);
    bk_window_destroy(h);
}

static void testFocusAndQuit(void) {
    pid_t front = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    uint64_t h = openWindow("Focus");
    present(h, 0.5f, NO);
    NSWindow *win = bk_slot_get(h)->window;
    int stolen = 0;
    for (int i = 0; i < 10; i++) {
        bk_window_focus(h);
        pumpRunLoop(0.03);
        if (NSApp.isActive || win.isKeyWindow || NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == getpid()) stolen++;
    }
    CHECK(stolen == 0 && win.visible, "(e) bk_window_focus took the focus %d times", stolen);
    PASS("(e) 10 calls to bk_window_focus with BK_BACKGROUND=1: 0 took the focus (the front app was %d, now %d)", front,
         NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier);

    // (d) What AppKit saves, and what comes back
    id<NSApplicationDelegate> app = NSApp.delegate;
    CHECK([app applicationSupportsSecureRestorableState:NSApp], "(d) no secure restorable state");
    CHECK(!win.restorable, "(d) a window without a name is restorable");
    NSString *name = [NSString stringWithFormat:@"dev.bloodkit.test.r3p2.%d_Win_1", getpid()];
    __block NSWindow *back = nil;
    __block int answers = 0;
    [BKWindowRestorer restoreWindowWithIdentifier:name state:[[NSKeyedArchiver alloc] initRequiringSecureCoding:YES]
                                completionHandler:^(NSWindow *w, NSError *e) { (void)e; back = w; answers++; }];
    CHECK(answers == 0, "(d) AppKit got an answer before the app had a window");
    uint64_t r = openWindow("Restored");
    bk_window_set_autosave_name(r, (const uint8_t *)name.UTF8String, strlen(name.UTF8String));
    NSWindow *rw = bk_slot_get(r)->window;
    CHECK([rw.restorationClass conformsToProtocol:@protocol(NSWindowRestoration)] && rw.restorable && [rw.identifier isEqualToString:name], "(d) the window can't be restored");
    present(r, 0.5f, NO);
    setShows(r, YES);
    CHECK(answers == 1 && back == rw, "(d) %d answers, the window is %@", answers, back);

    CHECK(![win.delegate windowShouldClose:win], "a click on the close button closes the window without the app");
    bk_window_destroy(UINT64_MAX); // the app's loop is over
    bk_window_destroy(h);
    bk_window_destroy(r);
    CHECK(rw.visible && [rw.frameAutosaveName isEqualToString:name], "(d) quitting took the window or its name: '%@'", rw.frameAutosaveName);
    CHECK([rw.delegate windowShouldClose:rw], "(d) the app holds up its own end");
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        (void)note;
        BOOL kept = g_terminating && [rw.frameAutosaveName isEqualToString:name];
        if (kept) PASS("(d) NSWindowRestoration, secure state YES, and `terminate:` finds the window with its name");
        else printf("BAD (d) at the end: terminating %d, name '%s'\n", g_terminating, rw.frameAutosaveName.UTF8String);
        [NSUserDefaults.standardUserDefaults removeObjectForKey:[@"NSWindow Frame " stringByAppendingString:name]];
        if (kept) puts("R3P2_HOST_PASS");
        fflush(stdout);
    }];
}

int main(void) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        setenv("BK_DEV_WARN", "0", 1);
        class_addMethod([BKWindow class], @selector(occlusionState), (IMP)shows, "Q@:");
        testMemory();
        testUndo();
        testColorPanel();
        testAccent();
        testPictures();
        testProbe();
        testChrome();
        testFocusAndQuit();
    }
    return 0; // and AppKit's `terminate:` comes from exit
}
OBJC
    xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions -I"$BLOODKIT_DIR/mac" -I"$ROOT/scripts" \
        "$TMP_DIR/harness.m" "$TMP_DIR/metal.m" "$BLOODKIT_DIR/mac/bloodkit_audio.m" "$BLOODKIT_DIR/mac/bloodkit_net.m" \
        -framework Cocoa -framework Carbon -framework Metal -framework QuartzCore -framework CoreText -framework CoreGraphics -framework CoreImage \
        -framework CoreVideo -framework IOSurface -framework AVFoundation -framework AudioToolbox -framework UniformTypeIdentifiers \
        -framework UserNotifications -framework ImageIO -framework CoreMedia -framework MediaPlayer -framework Security \
        -framework LocalAuthentication -o "$TMP_DIR/host"
    P2_TMP="$TMP_DIR" "$TMP_DIR/host" | tee "$TMP_DIR/host.log"
    grep -q '^R3P2_HOST_PASS$' "$TMP_DIR/host.log" || { echo "R3P2_MAC_FAIL: the host tests did not reach their end" >&2; return 1; }
}

app_test() {
cat > "$TMP_DIR/shared.h" <<'OBJC'
#include <stdatomic.h>
#include <stdint.h>
enum { DO_COVER = 1, DO_SHOW, DO_NEW_WINDOW, DO_MOVE, DO_LIST, DO_QUIT };
typedef struct { _Atomic uint64_t drawables, commits; _Atomic uint32_t ready, order; char list[4096]; } Shared;
OBJC
# In the app: it counts, and does what it is told by a signal. It has no timer, so it wakes nobody.
cat > "$TMP_DIR/driver.m" <<'OBJC'
#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <fcntl.h>
#include <sys/mman.h>
#include "shared.h"
static Shared *S;
static BOOL covered;
static NSWindowOcclusionState shows(id self, SEL cmd) { (void)self; (void)cmd; return covered ? 0 : NSWindowOcclusionStateVisible; }
static void count(Class c, SEL sel, _Atomic uint64_t *n) {
    Method m = class_getInstanceMethod(c, sel);
    IMP was = method_getImplementation(m);
    if (method_getTypeEncoding(m)[0] == 'v') {
        void (*quiet)(id, SEL) = (void (*)(id, SEL))was;
        class_replaceMethod(c, sel, imp_implementationWithBlock(^(id me) { atomic_fetch_add(n, 1); quiet(me, sel); }), "v@:");
    } else {
        id (*gives)(id, SEL) = (id (*)(id, SEL))was;
        class_replaceMethod(c, sel, imp_implementationWithBlock(^id(id me) { atomic_fetch_add(n, 1); return gives(me, sel); }), "@@:");
    }
}
static NSArray<NSWindow *> *pages(void) {
    NSMutableArray *a = [NSMutableArray array];
    for (NSWindow *w in NSApp.windows) if (w.visible && [NSStringFromClass(w.class) isEqualToString:@"BKWindow"]) [a addObject:w];
    [a sortUsingComparator:^NSComparisonResult(NSWindow *x, NSWindow *y) { return [x.frameAutosaveName compare:y.frameAutosaveName]; }];
    return a;
}
static BOOL press(NSMenu *menu, NSString *title) {
    for (NSMenuItem *i in menu.itemArray) {
        if (i.submenu ? press(i.submenu, title) : [i.title hasPrefix:title] && [NSApp sendAction:i.action to:i.target from:i]) return YES;
    }
    return NO;
}
static void obey(void) {
    uint32_t order = atomic_load(&S->order);
    BOOL done = YES;
    if (order == DO_COVER || order == DO_SHOW) {
        covered = order == DO_COVER;
        for (NSWindow *w in pages()) [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidChangeOcclusionStateNotification object:w];
    } else if (order == DO_NEW_WINDOW) done = press(NSApp.mainMenu, @"New Window");
    else if (order == DO_QUIT) done = press(NSApp.mainMenu, @"Quit ");
    else if (order == DO_MOVE) {
        int k = 0;
        for (NSWindow *w in pages()) { [w setFrame:NSMakeRect(140 + 60 * k, 180 + 40 * k, 700 + 40 * k, 500 + 30 * k) display:YES]; k++; }
    } else if (order == DO_LIST) {
        NSMutableString *l = [NSMutableString string];
        for (NSWindow *w in pages()) [l appendFormat:@"%@ %@\n", w.frameAutosaveName, NSStringFromRect(w.frame)];
        strlcpy(S->list, l.UTF8String, sizeof(S->list));
    }
    if (!done) strlcpy(S->list, "no such menu item\n", sizeof(S->list));
    atomic_store(&S->order, 0);
}
__attribute__((constructor)) static void start(void) {
    unsetenv("DYLD_INSERT_LIBRARIES");
    int fd = open(getenv("P2_SHARED"), O_RDWR);
    S = mmap(NULL, sizeof(Shared), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (fd < 0 || S == MAP_FAILED) abort();
    class_replaceMethod(NSWindow.class, @selector(occlusionState), (IMP)shows, "Q@:");
    count(CAMetalLayer.class, @selector(nextDrawable), &S->drawables);
    @autoreleasepool { count([[[MTLCreateSystemDefaultDevice() newCommandQueue] commandBuffer] class], @selector(commit), &S->commits); }
    signal(SIGUSR1, SIG_IGN);
    static dispatch_source_t s;
    s = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGUSR1, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(s, ^{ obey(); });
    dispatch_resume(s);
    atomic_store(&S->ready, 1);
}
OBJC
# Beside the app: what macOS says that it used.
cat > "$TMP_DIR/sampler.m" <<'OBJC'
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <spawn.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include "shared.h"
extern char **environ;
static Shared *S;
static pid_t app;
static BOOL bad;
static void judge(BOOL ok, NSString *what) { printf("%s %s\n", ok ? "ok " : "BAD", what.UTF8String); if (!ok) bad = YES; }
static void launch(char **argv) {
    memset((void *)S, 0, sizeof(*S));
    setenv("DYLD_INSERT_LIBRARIES", getenv("P2_DRIVER"), 1);
    int e = posix_spawn(&app, argv[0], NULL, NULL, argv, environ);
    unsetenv("DYLD_INSERT_LIBRARIES");
    if (e) { printf("BAD the app does not start: %s\n", strerror(e)); exit(1); }
}
static void lost(const char *what) { printf("BAD %s\n", what); kill(app, SIGKILL); exit(1); }
/// Until the app has drawn and then nothing for a second and a half.
static void settle(void) {
    uint64_t was = 0;
    int still = 0;
    for (int i = 0; i < 300 && still < 15; i++) {
        usleep(100000);
        if (waitpid(app, NULL, WNOHANG) == app) { printf("BAD the app went away\n"); exit(1); }
        uint64_t now = atomic_load(&S->commits);
        still = (now == was && now > 0) ? still + 1 : 0;
        was = now;
    }
    if (still < 15) lost("the app never comes to rest");
}
static void tell(uint32_t order) {
    atomic_store(&S->order, order);
    kill(app, SIGUSR1);
    for (int i = 0; i < 300 && atomic_load(&S->order); i++) usleep(10000);
    if (atomic_load(&S->order)) lost("the app does not answer");
}
static NSString *list(void) { tell(DO_LIST); return @(S->list); }
typedef struct { double wakes, idleWakes, cpuMs, drawables, commits; } Use;
static Use look(void) {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    struct rusage_info_v4 r;
    if (proc_pid_rusage(app, RUSAGE_INFO_V4, (rusage_info_t *)&r)) lost("no rusage");
    return (Use){(double)r.ri_interrupt_wkups, (double)r.ri_pkg_idle_wkups, (double)(r.ri_user_time + r.ri_system_time) * tb.numer / tb.denom / 1e6,
                 (double)atomic_load(&S->drawables), (double)atomic_load(&S->commits)};
}
/// Three times three seconds. Each of them has to be without a frame, and the middle one counts for wakeups and CPU: under load
/// macOS itself wakes an app now and then.
static void idle(const char *name) {
    double wakes[3], cpu[3], drawables = 0, commits = 0;
    NSMutableString *all = [NSMutableString string];
    for (int i = 0; i < 3; i++) {
        double t0 = (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
        Use a = look();
        usleep(3000000);
        Use b = look();
        double s = (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9 - t0;
        wakes[i] = (b.wakes - a.wakes) / s; cpu[i] = (b.cpuMs - a.cpuMs) / s;
        drawables += b.drawables - a.drawables; commits += b.commits - a.commits;
        [all appendFormat:@"%s%.2f/s %.3f ms/s", i ? ", " : "", wakes[i], cpu[i]];
    }
    double w = MAX(MIN(wakes[0], wakes[1]), MIN(MAX(wakes[0], wakes[1]), wakes[2]));
    double c = MAX(MIN(cpu[0], cpu[1]), MIN(MAX(cpu[0], cpu[1]), cpu[2]));
    judge(drawables == 0 && commits == 0 && w <= 1.0 && c <= 1.0,
          [NSString stringWithFormat:@"%s: %.0f frames, %.0f GPU submissions, %.2f wakeups/s, %.3f ms/s CPU (3 x 3 s: %@)", name, drawables, commits, w, c, all]);
}
int main(int argc, char **argv) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        BOOL resume = !strcmp(argv[1], "resume");
        (void)argc;
        int fd = open(getenv("P2_SHARED"), O_RDWR | O_CREAT, 0600);
        ftruncate(fd, sizeof(Shared));
        S = mmap(NULL, sizeof(Shared), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        launch(argv + 2);
        settle();
        if (!resume) {
            usleep(3000000); // what AppKit still does after a launch, in an empty Cocoa app too
            idle("at rest, the window shows");
            tell(DO_COVER);
            usleep(1500000);
            idle("at rest, the window is covered");
            uint64_t before = atomic_load(&S->commits);
            tell(DO_SHOW);
            usleep(1000000);
            judge(atomic_load(&S->commits) > before, @"the window draws once it shows again");
            kill(app, SIGTERM);
            waitpid(app, NULL, 0);
            return bad;
        }
        tell(DO_NEW_WINDOW);
        settle();
        tell(DO_MOVE);
        settle();
        NSString *before = list();
        NSUInteger open = [before componentsSeparatedByString:@"\n"].count - 1;
        judge(open == 2, [NSString stringWithFormat:@"%lu windows before Quit", (unsigned long)open]);
        tell(DO_QUIT);
        int status = 0, gone = 0;
        for (int i = 0; i < 500 && !(gone = waitpid(app, &status, WNOHANG)); i++) usleep(10000);
        if (!gone) lost("Quit does not end the app");
        judge(WIFEXITED(status) && WEXITSTATUS(status) == 0, @"Quit ends the app without a fault");
        launch(argv + 2);
        settle();
        usleep(1500000);
        NSString *after = list();
        judge([after isEqualToString:before], [NSString stringWithFormat:@"after the next launch, name and frame:\n%@%@", after,
                                               [after isEqualToString:before] ? @"    as they were" : [@"    but before Quit:\n" stringByAppendingString:before]]);
        kill(app, SIGKILL);
        waitpid(app, NULL, 0);
        return bad;
    }
}
OBJC
    local ws="$TMP_DIR/ws" id="dev.bloodkit.test.r3p2x$$" bad=0
    BUNDLE="$id"
    mkdir -p "$ws"
    cp -R "$ROOT/examples/rows100k" "$ws/rows100k"
    workspace_init "$ws" "" rows100k
    (cd "$ws" && ./scripts/build-mac.sh --app rows100k --name "Rows$$" --bundle-id "$id" --out-dir "$ws/out" > "$TMP_DIR/build.log" 2>&1) \
        || { cat "$TMP_DIR/build.log"; return 1; }
    mac_driver_compile "$TMP_DIR/driver.m" "$TMP_DIR/driver.dylib" -I"$TMP_DIR" -framework Metal -framework QuartzCore
    xcrun --sdk macosx clang -fobjc-arc -O2 -Wall -Wextra -Werror -I"$TMP_DIR" "$TMP_DIR/sampler.m" -framework Foundation -o "$TMP_DIR/sampler"
    export P2_SHARED="$TMP_DIR/shared" P2_DRIVER="$TMP_DIR/driver.dylib"
    local bin="$ws/out/Rows$$.app/Contents/MacOS/Rows$$"
    echo "rows100k"
    "$TMP_DIR/sampler" idle "$bin" --bk-background -NSQuitAlwaysKeepsWindows NO || bad=1
    "$TMP_DIR/sampler" resume "$bin" --bk-background -NSQuitAlwaysKeepsWindows YES || bad=1
    return $bad
}

[[ "$PART" == app ]] || host_test
[[ "$PART" == host ]] || app_test
echo "R3P2_ALL_PASS ($PART)"
