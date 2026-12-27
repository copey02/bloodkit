// Pictures of a window of this process, as the window server puts them together from what it was given, which is what it does
// for the screen too: a view that is moved shows in the next picture, a drawable when its turn in the Metal layer's queue
// has come. A process may take them of its own windows without a permission, also of a window that others cover.
#import <Cocoa/Cocoa.h>
#include <dlfcn.h>

typedef CGImageRef (*TakePicture)(CGRect, uint32_t, uint32_t, uint32_t);
static TakePicture g_take;
enum { MAXH = 1200, REACH = 200 };
typedef struct { float drawn[MAXH], hosted[MAXH], edge[MAXH]; int h; } Lines; // how dark each line of a picture is, and its last point

/// The window in points, whatever the display: what is drawn between `from` and `mid`, and AppKit's controls from there on.
static BOOL look(CGWindowID win, int from, int mid, Lines *out) {
    CGImageRef im = g_take(CGRectNull, kCGWindowListOptionIncludingWindow, win, kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution);
    if (!im) return NO;
    int w = (int)CGImageGetWidth(im), h = (int)MIN(CGImageGetHeight(im), (size_t)MAXH);
    static uint8_t *px;
    static size_t room;
    size_t need = (size_t)w * CGImageGetHeight(im) * 4;
    if (need > room) { px = realloc(px, need); room = need; }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef cx = CGBitmapContextCreate(px, (size_t)w, CGImageGetHeight(im), 8, (size_t)w * 4, cs, (uint32_t)kCGImageAlphaPremultipliedLast);
    CGContextSetBlendMode(cx, kCGBlendModeCopy);
    CGContextDrawImage(cx, CGRectMake(0, 0, w, CGImageGetHeight(im)), im);
    CGContextRelease(cx);
    CGColorSpaceRelease(cs);
    CGImageRelease(im);
    out->h = h;
    for (int y = 0; y < h; y++) {
        const uint8_t *r = px + (size_t)y * (size_t)w * 4;
        double d = 0.0, c = 0.0;
        for (int x = from; x < w - from; x++) {
            int dark = 765 - r[x * 4] - r[x * 4 + 1] - r[x * 4 + 2];
            if (dark < 90) continue; // a form's cards and lines are drawn under its controls too
            if (x < mid) d += dark; else c += dark;
        }
        out->drawn[y] = (float)d;
        out->hosted[y] = (float)c;
        out->edge[y] = (float)(765 - r[(w - 1) * 4] - r[(w - 1) * 4 + 1] - r[(w - 1) * 4 + 2]);
    }
    return YES;
}

/// How far the lines have moved up since `rest`, in points.
static int moved(const float *rest, const float *now, int h) {
    int best = 0;
    double least = INFINITY;
    for (int s = -20; s <= REACH; s++) {
        double sum = 0.0;
        for (int y = 80; y < h - REACH - 20; y++) sum += fabs((double)rest[y + s] - (double)now[y]);
        if (sum < least) { least = sum; best = s; }
    }
    return best;
}

static void findCamera(void) {
    g_take = (TakePicture)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage"); // no longer in the headers, and still there
    if (!g_take) { printf("TOGETHER_SKIPPED this macOS has no CGWindowListCreateImage\n"); exit(77); }
}

static NSEvent *wheel(int dy) {
    CGEventRef e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, dy);
    NSEvent *n = [NSEvent eventWithCGEvent:e];
    CFRelease(e);
    return n;
}
