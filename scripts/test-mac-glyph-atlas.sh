#!/usr/bin/env bash
# The glyph atlas, drawn offscreen by the real Metal host:
#   (1) letters and symbols too large for the first texture, or for any picture we keep, are whole and as large as Apple's
#   (2) a page draws every line, and a row picture of the page before stays right, while the atlas grows, fills up and
#       starts afresh in the middle of a frame, and after macOS took its memory back; the same for a tile of the page
#   (3) a page with eleven text styles at 2x needs no more than 1024 x 1024
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MAC="$ROOT/bloodkit/mac"
TMP_DIR="$(mktemp -d /tmp/bk_atlas_mac.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/harness.m" <<'EOF'
#include "bloodkit_metal.m"

#define CHECK(cond, ...) do { if (!(cond)) { fprintf(stderr, "ATLAS_MAC_FAIL: " __VA_ARGS__); fputc('\n', stderr); exit(1); } } while (0)

enum { W = 1100, H = 700, MAX_GLYPHS = 20000 };
static float g_scale;

typedef struct { char text[512]; float x, y, size; BOOL symbol; } Item;

static uint32_t emit(BkMetalEngine *e, const Item *it, BkGlyphInstance *out) {
    const uint8_t *t = (const uint8_t *)it->text;
    float w, h;
    if (it->symbol) return bk_metal_symbol_emit(e, t, strlen(it->text), it->x, it->y, it->size, 400, 0, 0, 0, 1, 0, 0, 0, 0, 0, out);
    return bk_metal_text_shape_line(e, t, strlen(it->text), it->x, it->y, it->size, 500, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, out, 512, &w, &h);
}

static BkFrameHeader header(uint32_t glyphs) {
    BkFrameHeader h = { .width_pt = W, .height_pt = H, .backing_scale = g_scale, .is_light_mode = 1 };
    h.glyph_layer_count[0] = glyphs;
    for (int i = 1; i < BK_LAYER_COUNT; i++) h.glyph_layer_offset[i] = glyphs;
    return h;
}

static uint32_t lay_out(BkMetalEngine *e, const Item *items, int n, BkGlyphInstance *out) {
    bk_metal_atlas_set_scale(e, g_scale);
    bk_metal_atlas_begin_frame(e);
    uint32_t count = 0;
    for (int i = 0; i < n; i++) count += emit(e, &items[i], out + count);
    return count;
}

/// The pixels of a frame, or of its rows only, as a phone takes them for a swipe.
static NSData *picture(BkMetalEngine *e, const BkGlyphInstance *glyphs, uint32_t n, BOOL rows) {
    BkFrameHeader h = header(n);
    CGImageRef img = rows ? bk_metal_snapshot_row_cgimage(e, &h, NULL, 0, NULL, 0, glyphs, n, CGRectMake(0, 0, W, 200), NO)
                          : bk_metal_snapshot_rect_cgimage(e, &h, NULL, 0, NULL, 0, glyphs, n, NULL, 0, CGRectMake(0, 0, W, H));
    NSData *d = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(img)));
    CGImageRelease(img);
    return d;
}

/// The pixels of a frame drawn as a tile of a scrolling page.
static NSData *tile(BkMetalEngine *e, const BkGlyphInstance *glyphs, uint32_t n) {
    BkFrameHeader h = header(n);
    NSUInteger w = (NSUInteger)(W * g_scale), rows = (NSUInteger)(H * g_scale);
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:rows mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget;
    td.storageMode = MTLStorageModeShared;
    id<MTLTexture> tex = [e->device newTextureWithDescriptor:td];
    id<MTLBuffer> stage = [e->device newBufferWithLength:n * sizeof(BkGlyphInstance) + 4096 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> cmd = [e->queue commandBuffer];
    size_t off = 0;
    bk_encode_tile_to_texture(e, cmd, tex, stage, &off, &h, NULL, 0, NULL, 0, glyphs, n);
    [cmd commit];
    [cmd waitUntilCompleted];
    NSMutableData *d = [NSMutableData dataWithLength:w * rows * 4];
    [tex getBytes:d.mutableBytes bytesPerRow:w * 4 fromRegion:MTLRegionMake2D(0, 0, w, rows) mipmapLevel:0];
    return d;
}

/// Every line drawn alone by a new engine: what the page should look like, whatever its own atlas went through.
static NSData *alone(const Item *items, int n) {
    static BkGlyphInstance g[MAX_GLYPHS];
    NSMutableData *sum = nil;
    for (int i = 0; i < n; i++) @autoreleasepool {
        BkMetalEngine *e = bk_metal_create(nil, YES);
        NSData *d = picture(e, g, lay_out(e, &items[i], 1, g), NO);
        bk_metal_destroy(e);
        if (!sum) { sum = [d mutableCopy]; continue; }
        const uint32_t *from = d.bytes;
        uint32_t *to = sum.mutableBytes;
        for (NSUInteger k = 0; k < d.length / 4; k++) if (from[k]) to[k] = from[k];
    }
    return sum;
}

/// The largest step between two pictures. Two places in an atlas may round one or two steps apart.
static int distance(NSData *a, NSData *b) {
    CHECK(a.length == b.length, "pictures of different sizes");
    const uint8_t *p = a.bytes, *q = b.bytes;
    int most = 0;
    for (NSUInteger i = 0; i < a.length; i++) most = MAX(most, abs(p[i] - q[i]));
    return most;
}

static NSString *ideographs(int from, int n) {
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < n; i++) [s appendFormat:@"%C", (unichar)(0x4e00 + (from + i) % 20900)];
    return s;
}

static void large_letters_and_symbols(void) {
    static BkGlyphInstance g[MAX_GLYPHS];
    const char *letters[] = { "W", "Q", "M" };
    const float sizes[] = { 140, 275, 400, 700 }; // 700 pt at 2x is wider than the pictures we keep
    for (int l = 0; l < 3; l++) for (int s = 0; s < 4; s++) @autoreleasepool {
        BkMetalEngine *e = bk_metal_create(nil, YES);
        Item it = { .x = 20, .y = -0.2f * sizes[s], .size = sizes[s] };
        strlcpy(it.text, letters[l], sizeof(it.text));
        uint32_t n = lay_out(e, &it, 1, g);
        CHECK(n == 1, "%s at %g pt draws no letter", letters[l], sizes[s]);
        NSData *got = picture(e, g, n, NO);

        size_t w = (size_t)(W * g_scale), h = (size_t)(H * g_scale);
        NSMutableData *want = [NSMutableData dataWithLength:w * h * 4];
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef cg = CGBitmapContextCreate(want.mutableBytes, w, h, 8, w * 4, cs, kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
        CGColorSpaceRelease(cs);
        CGContextScaleCTM(cg, g_scale, g_scale);
        NSFont *font = [NSFont systemFontOfSize:sizes[s] weight:NSFontWeightMedium];
        NSAttributedString *text = [[NSAttributedString alloc] initWithString:@(letters[l]) attributes:@{ NSFontAttributeName: font }];
        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)text);
        CGContextSetTextPosition(cg, it.x, H - roundf((it.y + (float)font.ascender) * g_scale) / g_scale);
        CTLineDraw(line, cg);
        CFRelease(line);
        CGContextRelease(cg);
        const uint8_t *a = got.bytes, *b = want.bytes;
        size_t ink = 0, off = 0;
        for (size_t i = 3; i < got.length; i += 4) {
            if (b[i] > 128) ink++;
            if (abs(a[i] - b[i]) > 200) off++; // inside against outside: the edges alone never differ this much
        }
        CHECK(off * 1000 < ink, "%s at %g pt: %zu of %zu pixels differ from Core Text", letters[l], sizes[s], off, ink);
        bk_metal_destroy(e);
    }
    for (float size = 30; size < 700; size *= 1.7f) @autoreleasepool {
        BkMetalEngine *e = bk_metal_create(nil, YES);
        Item it = { .text = "cloud.sun.rain", .x = 500, .y = 350, .size = size, .symbol = YES };
        CHECK(lay_out(e, &it, 1, g) == 1, "no symbol at %g pt", size);
        NSImage *img = [NSImage imageWithSystemSymbolName:@"cloud.sun.rain" accessibilityDescription:nil];
        NSSize want = [img imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:size weight:NSFontWeightRegular]].size;
        float w = (g[0].rect.z - 4) / g_scale, h = (g[0].rect.w - 4) / g_scale; // two empty pixels on every side
        CHECK(fabs(w - want.width) < 1 && fabs(h - want.height) < 1, "symbol at %g pt is %g x %g, Apple's %g x %g", size, w, h, want.width, want.height);
        bk_metal_destroy(e);
    }
}

static void pages_that_fill_the_atlas(void) {
    static BkGlyphInstance g[2][MAX_GLYPHS];
    BkMetalEngine *e = bk_metal_create(nil, YES);
    uint32_t before = 0;
    int sizes_seen = 0, last_size = 0;
    for (int page = 0; page < 14; page++) @autoreleasepool {
        Item items[16] = { 0 };
        int n = 0;
        for (float y = 5; y < H - 60 && n < 16; n++) {
            Item *it = &items[n];
            it->x = 12;
            it->y = y;
            it->size = 24 + n % 4;
            NSString *s = ideographs(page * 640 + n * 40, 36);
            if (n % 8 == 3) s = [NSString stringWithFormat:@"Page %d 😀🚀🌈 Привет", page];
            strlcpy(it->text, s.UTF8String, sizeof(it->text));
            y += 44;
        }
        // Every third page starts with an atlas so full that it cannot hold the page.
        uint32_t resets = e->atlas.reset_count;
        if (page % 3 == 2) {
            while (e->atlas.mono_size < BK_MONO_MAX_SIZE) bk_atlas_grow_mono(e->device, &e->atlas, e->atlas.mono_size * 2);
            int x, y;
            for (int room = 0; bk_pack_alloc(&e->atlas.monoPack, e->atlas.mono_size, 60, 60, &x, &y);) (void)room;
        }
        NSData *rows = before ? picture(e, g[(page + 1) % 2], before, YES) : nil;
        uint32_t count = lay_out(e, items, n, g[page % 2]);
        if (page % 3 == 2) CHECK(e->atlas.reset_count > resets, "page %d did not fill the atlas", page);
        if (rows) CHECK([rows isEqual:picture(e, g[(page + 1) % 2], before, YES)], "page %d changed the picture of the rows before it", page);
        NSData *want = alone(items, n);
        int d = distance(picture(e, g[page % 2], count, NO), want);
        CHECK(d <= 3, "page %d at %gx differs from its lines drawn alone by %d", page, g_scale, d);
        d = distance(tile(e, g[page % 2], count), want);
        CHECK(d <= 3, "page %d at %gx as a tile differs from its lines drawn alone by %d", page, g_scale, d);
        if (e->atlas.mono_size != last_size) sizes_seen++;
        last_size = e->atlas.mono_size;
        before = count;
        if (page % 5 == 4) { // idle, and macOS takes the memory back
            bk_metal_set_volatile(e, YES);
            [e->atlas.monoTex setPurgeableState:MTLPurgeableStateEmpty];
            before = 0;
        }
    }
    CHECK(sizes_seen > 1, "the atlas never grew");
    bk_metal_destroy(e);
}

static void eleven_styles_stay_small(void) {
    static BkGlyphInstance g[MAX_GLYPHS];
    const float sizes[] = { 10, 11, 12, 13, 15, 16, 17, 20, 22, 28, 34 };
    BkMetalEngine *e = bk_metal_create(nil, YES);
    Item items[11] = { 0 };
    for (int i = 0; i < 11; i++) {
        items[i] = (Item){ .x = 10, .y = 10 + i * 45, .size = sizes[i] };
        strlcpy(items[i].text, "Settings: Vexed Python Judge Zack (4,567.89) WHIRL", sizeof(items[i].text));
    }
    for (int frame = 0; frame < 3; frame++) lay_out(e, items, 11, g);
    CHECK(e->atlas.mono_size <= 1024, "eleven text styles take a %d px atlas", e->atlas.mono_size);
    bk_metal_destroy(e);
}

int main(void) {
    @autoreleasepool {
        for (g_scale = 1; g_scale <= 3; g_scale++) {
            if (g_scale == 2) {
                large_letters_and_symbols();
                eleven_styles_stay_small();
            }
            pages_that_fill_the_atlas();
        }
        puts("ATLAS_MAC_PASS");
    }
    return 0;
}
EOF

echo "[test-mac-glyph-atlas] Compiling the macOS host and its harness..."
clang -x objective-c -std=gnu23 -fobjc-arc -fmodules -O2 -Wall -Wextra -Werror -I "$MAC" \
    "$MAC/bloodkit_appkit.m" "$MAC/bloodkit_net.m" "$MAC/bloodkit_audio.m" "$TMP_DIR/harness.m" \
    -framework Cocoa -framework Metal -framework QuartzCore \
    -framework CoreGraphics -framework CoreText -framework ImageIO \
    -framework AVFoundation -framework CoreMedia -framework CoreVideo \
    -framework AudioToolbox -framework UserNotifications -framework LocalAuthentication \
    -framework UniformTypeIdentifiers -framework Security \
    -o "$TMP_DIR/atlas_test"

echo "[test-mac-glyph-atlas] Running..."
OUT="$("$TMP_DIR/atlas_test" 2>&1 || true)"
echo "$OUT"
if ! echo "$OUT" | grep -q "ATLAS_MAC_PASS"; then
    echo "error: the glyph atlas test failed" >&2
    exit 1
fi
