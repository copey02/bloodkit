#!/usr/bin/env bash
# The Mac's picture viewer (BKPictureViewer in mac/appkit/system_services.inc), on the host alone, in a light and a dark window.
#   (1) a picture smaller than the window lies in its middle: at first, zoomed, zoomed back, and after the window's size changes
#   (2) a picture larger than the window fits into it, and a zoom keeps what is under the pointer there
#   (3) the Close button: a round disk with a cross that shows, the same in both windows, hit over its whole size, and it closes
#   (4) at rest: 0 wakes, 0 frames and 0 animations
# It never comes to the front.
#   ./scripts/test-mac-picture-viewer.sh [--shots DIR]
set -euo pipefail
. "$(dirname "$0")/lib-test-harness.sh"
SHOTS=""
if [[ "${1:-}" == --shots ]]; then SHOTS="${2:?--shots needs a folder}"; mkdir -p "$SHOTS"; SHOTS="$(cd "$SHOTS" && pwd)"; fi
test_harness_init bk_mac_picture_viewer
export BK_BACKGROUND=1

cat > "$TMP_DIR/host.m" <<'OBJC'
#define BK_HARNESS_FAIL_PREFIX "PICTURE_VIEWER_FAIL"
#include "mac_harness.h"
#include <dlfcn.h>
#include "bloodkit_appkit.m"

#define PASS(fmt, ...) printf("ok  " fmt "\n", ##__VA_ARGS__)

static const char *g_look;
static uint64_t g_win, g_frames;
static NSWindow *g_window;
static BKPictureViewer *g_viewer;

static NSString *picture(NSString *name, NSInteger w, NSInteger h) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4
        hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [[NSColor colorWithSRGBRed:0.9 green:0.3 blue:0.1 alpha:1] setFill];
    NSRectFill(NSMakeRect(0, 0, w, h));
    [NSGraphicsContext restoreGraphicsState];
    NSString *path = [@(getenv("BK_TMP")) stringByAppendingPathComponent:name];
    CHECK([[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES], "no picture at %@", path);
    return path;
}
static void show(NSArray<NSString *> *paths) {
    uint32_t count = (uint32_t)paths.count;
    NSMutableData *buf = [NSMutableData dataWithBytes:&count length:4];
    for (NSString *p in paths) {
        uint32_t n = (uint32_t)strlen(p.UTF8String);
        [buf appendBytes:&n length:4];
        [buf appendBytes:p.UTF8String length:n];
    }
    bk_lightbox_show(g_win, buf.bytes, buf.length, 0u);
    g_viewer = (BKPictureViewer *)bkFindViewNamed(g_window.contentView.superview, @"BKPictureViewer");
    CHECK(g_viewer, "no viewer");
    for (int i = 0; i < 100 && !g_viewer.loaded; i++) pumpRunLoop(0.03);
    CHECK(g_viewer.loaded, "the picture did not load");
    pumpRunLoop(0.05);
}
/// Where the picture is seen, in the viewer from its top left corner.
static NSRect seen(void) {
    NSRect r = [g_viewer convertRect:g_viewer.imageView.bounds fromView:g_viewer.imageView];
    return r;
}
static void inTheMiddle(const char *when, CGFloat w, CGFloat h) {
    NSRect r = seen(), b = g_viewer.bounds;
    CHECK(fabs(r.size.width - w) < 1 && fabs(r.size.height - h) < 1, "%s the picture has %@, not %.0f x %.0f", when, NSStringFromSize(r.size), w, h);
    // 12 pt below the middle, for the counter above it
    CHECK(fabs(NSMidX(r) - NSMidX(b)) < 1 && fabs(NSMidY(r) - NSMidY(b) - 12) < 1.5, "%s the picture is at %@ in %@", when, NSStringFromRect(r), NSStringFromRect(b));
}
static NSPoint inScroll(CGFloat x, CGFloat y) { return [g_viewer.scroll convertPoint:NSMakePoint(x, y) fromView:g_viewer]; }

static NSBitmapImageRep *look(NSString *name) {
    typedef CGImageRef (*TakePicture)(CGRect, uint32_t, uint32_t, uint32_t);
    TakePicture take = (TakePicture)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    pumpRunLoop(0.2);
    CGImageRef img = take ? take(CGRectNull, 1u << 3, (uint32_t)g_window.windowNumber, 1u) : NULL;
    if (!img) return nil;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
    CGImageRelease(img);
    const char *dir = getenv("BK_SHOTS");
    if (dir && *dir) [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[NSString stringWithFormat:@"%s/%@-%s.png", dir, name, g_look] atomically:YES];
    return rep;
}

static CGFloat lum(NSColor *c) {
    c = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    return 0.2126 * bk_pulse_linear_component(c.redComponent) + 0.7152 * bk_pulse_linear_component(c.greenComponent) + 0.0722 * bk_pulse_linear_component(c.blueComponent);
}

static void testSmall(NSString *small) {
    show(@[small]);
    inTheMiddle("at first", 160, 100);
    NSBitmapImageRep *shot = look(@"small");
    if (shot) {
        CGFloat s = (CGFloat)shot.pixelsWide / g_window.frame.size.width;
        NSRect b = g_viewer.bounds;
        NSColor *mid = [[shot colorAtX:(NSInteger)(NSMidX(b) * s) y:(NSInteger)((NSMidY(b) + 12) * s)] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        NSColor *corner = [shot colorAtX:(NSInteger)(40 * s) y:(NSInteger)((NSMaxY(b) - 40) * s)];
        CHECK(mid.redComponent > 0.6 && mid.blueComponent < 0.5, "in the middle of the window is %@", mid);
        CHECK(lum(corner) < 0.03, "in its corner is %@", corner);
    }
    [g_viewer bkToggleZoomAtPoint:inScroll(NSMidX(g_viewer.bounds), NSMidY(g_viewer.bounds))];
    pumpRunLoop(0.1);
    CHECK(g_viewer.scroll.magnification > 2.4, "no zoom");
    inTheMiddle("zoomed", 400, 250);
    look(@"small-zoomed");
    NSRect f = g_window.frame;
    [g_window setFrame:NSInsetRect(f, 80, 60) display:YES];
    pumpRunLoop(0.1);
    inTheMiddle("zoomed in a smaller window", 400, 250);
    [g_viewer bkToggleZoomAtPoint:inScroll(300, 300)];
    pumpRunLoop(0.1);
    inTheMiddle("zoomed back", 160, 100);
    [g_window setFrame:f display:YES];
    pumpRunLoop(0.1);
    inTheMiddle("in a larger window", 160, 100);
    PASS("%s: a picture of 160 x 100 lies in the middle: at first, zoomed, zoomed back and in another window size", g_look);
}

static void testLarge(NSString *large, NSString *small) {
    show(@[large, small]);
    NSRect r = seen(), b = g_viewer.bounds;
    CHECK(r.size.width <= b.size.width - 47 && r.size.height <= b.size.height - 75 && fabs(r.size.width / r.size.height - 1.5) < 0.02, "a large picture has %@ in %@", NSStringFromSize(r.size), NSStringFromSize(b.size));
    inTheMiddle("fitted", r.size.width, r.size.height);
    // The spot under the pointer stays there
    NSPoint at = NSMakePoint(NSMinX(r) + r.size.width * 0.4, NSMinY(r) + r.size.height * 0.45);
    NSPoint was = [g_viewer.imageView convertPoint:at fromView:g_viewer];
    [g_viewer bkToggleZoomAtPoint:inScroll(at.x, at.y)];
    pumpRunLoop(0.1);
    NSPoint now = [g_viewer.imageView convertPoint:at fromView:g_viewer];
    CHECK(hypot(was.x - now.x, was.y - now.y) < 2, "a zoom at %@ goes to %@", NSStringFromPoint(was), NSStringFromPoint(now));
    // The next picture starts without the zoom
    [g_viewer bkStepBy:1];
    for (int i = 0; i < 100 && !g_viewer.loaded; i++) pumpRunLoop(0.03);
    pumpRunLoop(0.05);
    CHECK(fabs(g_viewer.scroll.magnification - 1) < 0.01, "the zoom stays for the next picture");
    inTheMiddle("after a large one", 160, 100);
    PASS("%s: a large picture fits, a zoom keeps the spot under the pointer, and the next one lies in the middle", g_look);
}

static void testClose(NSString *small) {
    show(@[small]);
    NSButton *close = g_viewer.closeButton;
    NSRect r = [g_viewer convertRect:close.bounds fromView:close], b = g_viewer.bounds;
    CHECK(r.size.width == 32 && r.size.height == 32 && close.layer.cornerRadius == 16 && !close.bordered, "the button is %@ with a radius of %.1f", NSStringFromSize(r.size), close.layer.cornerRadius);
    CHECK(NSMaxX(b) - NSMaxX(r) >= 8 && NSMaxX(b) - NSMaxX(r) <= 20 && NSMinY(r) >= 6 && NSMinY(r) <= 20, "the button is at %@ in %@", NSStringFromRect(r), NSStringFromRect(b));
    CHECK(close.image && close.image.template && close.imagePosition == NSImageOnly, "the button has no cross: %@ %@", close.image, close.title);
    NSColor *disk = [NSColor colorWithCGColor:close.layer.backgroundColor];
    CGFloat contrast = bk_pulse_contrast(close.contentTintColor, disk);
    CHECK(disk.alphaComponent == 1 && contrast >= 7 && lum(disk) > 0.03, "the cross on its disk has a contrast of %.1f", contrast);
    CHECK(bk_is_dark(close.effectiveAppearance), "the button follows the window's look");
    // As it is on the screen: light pixels of the cross in the middle, the grey disk around it
    NSBitmapImageRep *shot = look(@"close");
    if (shot) {
        CGFloat s = (CGFloat)shot.pixelsWide / g_window.frame.size.width, light = 0, side = lum([shot colorAtX:(NSInteger)(NSMidX(r) * s) y:(NSInteger)((NSMinY(r) + 5) * s)]);
        for (CGFloat y = NSMidY(r) - 3; y <= NSMidY(r) + 3; y += 0.5)
            for (CGFloat x = NSMidX(r) - 3; x <= NSMidX(r) + 3; x += 0.5) light = fmax(light, lum([shot colorAtX:(NSInteger)(x * s) y:(NSInteger)(y * s)]));
        CHECK(light > 0.6 && side > 0.02 && side < 0.12, "on the screen the cross has a luminance of %.2f, its disk %.3f", light, side);
    }
    NSView *frame = g_window.contentView.superview;
    for (int i = 0; i < 5; i++) {
        CGFloat d = 13, x = i == 1 ? -d : i == 2 ? d : 0, y = i == 3 ? -d : i == 4 ? d : 0;
        NSView *hit = [frame hitTest:[frame.superview ?: frame convertPoint:NSMakePoint(NSMidX(r) + x, NSMidY(r) + y) fromView:g_viewer]];
        CHECK(hit == close, "a click %.0f %.0f from its middle goes to %@", x, y, hit);
    }
    CHECK([close.accessibilityLabel isEqualToString:@"Close"], "VoiceOver reads %@", close.accessibilityLabel);
    [close performClick:nil];
    pumpRunLoop(0.05);
    CHECK(!bkFindViewNamed(frame, @"BKPictureViewer"), "Close leaves the viewer there");
    PASS("%s: Close is a disk of 32 pt with a cross at %.1f:1, hit over its whole size, and it closes", g_look, contrast);
}

static void animations(CALayer *layer, NSMutableArray *out) {
    if (layer.animationKeys.count > 0) [out addObject:[NSString stringWithFormat:@"%@ %@", layer.delegate, [layer.animationKeys componentsJoinedByString:@" "]]];
    for (CALayer *sub in layer.sublayers) animations(sub, out);
}
static void testRest(NSString *small) {
    show(@[small]);
    pumpRunLoop(0.8);
    BkEvent evs[256];
    (void)bk_poll_events(g_win, evs, 256, 0);
    uint64_t frames = g_frames;
    pumpRunLoop(1.5);
    uint32_t wakes = 0, n = bk_poll_events(g_win, evs, 256, 0);
    for (uint32_t i = 0; i < n; i++) if (evs[i].kind == BK_EV_WAKE) wakes++;
    NSMutableArray *moving = [NSMutableArray array];
    animations(g_viewer.layer, moving);
    CHECK(wakes == 0 && g_frames == frames && moving.count == 0, "at rest: %u wakes, %llu frames, animations %@", wakes, g_frames - frames, moving);
    [g_viewer bkClose];
    PASS("%s: at rest 0 wakes and 0 frames in 1.5 s (0 Hz), 0 animations", g_look);
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        Method m = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
        id (*was)(id, SEL) = (id (*)(id, SEL))method_getImplementation(m);
        class_replaceMethod(CAMetalLayer.class, @selector(nextDrawable), imp_implementationWithBlock(^id(id me) { g_frames++; return was(me, @selector(nextDrawable)); }), "@@:");
        NSString *small = picture(@"small.png", 160, 100), *large = picture(@"large.png", 3000, 2000);
        for (int dark = 0; dark < 2; dark++) {
            g_look = dark ? "dark" : "light";
            const char *title = "Pictures";
            g_win = bk_window_create((const uint8_t *)title, strlen(title), 900, 640, 400, 300, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
            CHECK(g_win != 0, "no window");
            g_window = bk_slot_get(g_win)->window;
            g_window.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
            [g_window orderBack:nil];
            pumpRunLoop(0.2);
            testSmall(small);
            testLarge(large, small);
            testClose(small);
            testRest(small);
            bk_window_destroy(g_win);
        }
        CHECK(!NSApp.isActive, "the test came to the front");
        printf("MAC_PICTURE_VIEWER_OK\n");
    }
    return 0;
}
OBJC
xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions -I"$BLOODKIT_DIR/mac" -I"$ROOT/scripts" "$TMP_DIR/host.m" \
    "$BLOODKIT_DIR/mac/bloodkit_metal.m" "$BLOODKIT_DIR/mac/bloodkit_audio.m" "$BLOODKIT_DIR/mac/bloodkit_net.m" \
    -framework Cocoa -framework Metal -framework QuartzCore -framework CoreText -framework CoreGraphics -framework CoreImage \
    -framework CoreVideo -framework IOSurface -framework AVFoundation -framework AudioToolbox -framework UniformTypeIdentifiers \
    -framework UserNotifications -framework ImageIO -framework CoreMedia -framework MediaPlayer -framework Security \
    -framework LocalAuthentication -o "$TMP_DIR/host"
BK_TMP="$TMP_DIR" BK_SHOTS="$SHOTS" "$TMP_DIR/host" > "$TMP_DIR/host.log" 2>&1 & HOST=$!
( sleep 60; kill -9 "$HOST" ) >/dev/null 2>&1 & GUARD=$!
wait "$HOST" || true
{ pkill -P "$GUARD"; kill "$GUARD"; } >/dev/null 2>&1 || true
grep -E '^ok |FAIL' "$TMP_DIR/host.log" || true
grep -q MAC_PICTURE_VIEWER_OK "$TMP_DIR/host.log" || { tail -20 "$TMP_DIR/host.log"; exit 1; }
echo "MAC_PICTURE_VIEWER_PASS"
