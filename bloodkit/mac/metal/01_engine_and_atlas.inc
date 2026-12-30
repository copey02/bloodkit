// Matches shaders/liquid_glass.metal exactly (16-byte aligned)
typedef struct {
    BkVec2 texelSize;
    BkVec2 maxUV;
    float offset;
    float pad0;
    float pad1;
    float pad2;
} BkBlurUniforms;
_Static_assert(sizeof(BkBlurUniforms) == 32, "BkBlurUniforms must be 32 bytes");

typedef struct {
    BkVec2 uvScale;
    BkVec2 pad;
} BkBlitUniforms;
_Static_assert(sizeof(BkBlitUniforms) == 16, "BkBlitUniforms must be 16 bytes");

typedef struct {
    BkVec2 resolution;
    BkVec2 uvScale;
    BkVec4 aux;
    BkVec4 stage3D0;
    BkVec4 stage3D1;
    BkVec4 stage3D2;
} BkUIFrameUniforms;
_Static_assert(sizeof(BkUIFrameUniforms) == 80, "BkUIFrameUniforms must be 80 bytes");

// ----------------------------------------------------------------------------
// CoreText + SF Symbols Shared Atlas (MTLStorageModeShared -> zero blit encoder)
// ----------------------------------------------------------------------------

#define BK_MONO_INIT_SIZE       512
#define BK_MONO_MAX_SIZE        4096
#define BK_COLOR_INIT_SIZE      512
#define BK_COLOR_MAX_SIZE       4096
#define BK_GLYPH_MAX_PX         1020 // a larger letter or symbol is drawn from a picture of this size, stretched
#define BK_GLYPH_HASH_INIT      512
#define BK_GLYPH_HASH_MAX       8192
#define BK_SYM_HASH_INIT        64
#define BK_SYM_HASH_MAX         1024
#define BK_FONT_CACHE_CAP       64
#define BK_LINE_CACHE_INIT      128
#define BK_LINE_CACHE_MAX       1024
#define BK_CTLINE_CACHE_INIT    64
#define BK_CTLINE_CACHE_MAX     1024 // a form measures each of its texts in every frame
#define BK_LINE_MAX_GLYPHS      512   // as many as ctx.glyph_scratch holds
#define BK_LINE_MAX_BYTES       (4 * BK_LINE_MAX_GLYPHS) // a longer line is shaped again on every frame
#define BK_CTLINE_MAX_TOTAL     (128 * 1024) // bytes of text; a Hindi CTLine takes about 90 times its text
#define BK_LINE_GLYPH_SLAB_INIT 2048
#define BK_LINE_GLYPH_SLAB_MAX  32768 // a page of text that fills a 2560x1440 window has about 30,000
#define BK_MAX_TEXTURES         4096
#define BK_MAX_VIDEOS           16

// ----------------------------------------------------------------------------
// Frames that must land together with AppKit's own views
// ----------------------------------------------------------------------------

#if !TARGET_OS_IPHONE
static NSWindow *bk_layer_window(CALayer *layer) {
    for (; layer; layer = layer.superlayer) {
        if ([(id)layer.delegate isKindOfClass:NSView.class]) return ((NSView *)layer.delegate).window;
    }
    return nil;
}

/// The displays that said when a drawable was on screen. A virtual one, as remote desktop apps make, never does.
static NSMutableSet<NSNumber *> *g_bk_displays_with_times;
static NSNumber *bk_window_display(NSWindow *window) {
    return window.screen.deviceDescription[@"NSScreenNumber"] ?: @0;
}

/// Shows our frame as plain layer contents while AppKit moves views next to it (a sidebar sliding, a window being resized).
/// A drawable goes through CAMetalLayer's own queue, even with presentsWithTransaction, and can reach the screen a refresh
/// or two after the views that moved in the same transaction. Layer contents are part of that transaction.
@interface BKStepSurface : NSObject {
    @public
    CALayer *layer;
    NSMutableArray<IOSurface *> *surfaces;
    NSMutableArray<id<MTLTexture>> *textures;
    CGSize size;
    uint32_t next;
    uint64_t frame;
    BOOL active;
    uint32_t covering; // frames since the Metal layer went under
    double peeksSince; // when `letPeek:` put the Metal layer's corner on screen, or 0
    double triedAt; // when the peeking Metal layer was last given an empty drawable, or 0
    BOOL takes; // that one was seen, so the layer takes drawables again
    uint32_t untimed; // empty drawables in a row without a time, in a visible window on a display that never gave one
}
@end

@implementation BKStepSurface

- (id<MTLTexture>)textureOn:(id<MTLDevice>)device size:(CGSize)px surface:(IOSurface **)outSurface {
    NSUInteger w = (NSUInteger)px.width, h = (NSUInteger)px.height;
    if (w == 0 || h == 0) return nil;
    if (!surfaces || !CGSizeEqualToSize(px, size)) {
        surfaces = [NSMutableArray array];
        textures = [NSMutableArray array];
        size = px;
        next = 0;
    }
    // Never the one on screen: drawing into it would show this frame before the transaction does.
    NSUInteger at = NSNotFound;
    for (NSUInteger i = 0; i < surfaces.count && at == NSNotFound; i++) {
        NSUInteger k = (next + i) % surfaces.count;
        if (!surfaces[k].inUse && surfaces[k] != layer.contents) at = k;
    }
    if (at == NSNotFound && surfaces.count >= 5) {
        at = next % surfaces.count;
        if (surfaces[at] == layer.contents && surfaces.count > 1) {
            at = (at + 1) % surfaces.count;
        }
    }
    if (at == NSNotFound) {
        IOSurface *s = [[IOSurface alloc] initWithProperties:@{
            IOSurfacePropertyKeyWidth: @(w), IOSurfacePropertyKeyHeight: @(h), IOSurfacePropertyKeyBytesPerElement: @4,
            IOSurfacePropertyKeyBytesPerRow: @(IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, w * 4)),
            IOSurfacePropertyKeyPixelFormat: @((uint32_t)kCVPixelFormatType_32BGRA)
        }];
        if (!s) return nil;
        CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CFTypeRef plist = srgb ? CGColorSpaceCopyPropertyList(srgb) : NULL;
        if (plist) {
            IOSurfaceSetValue((__bridge IOSurfaceRef)s, kIOSurfaceColorSpace, plist);
            CFRelease(plist);
        }
        if (srgb) CGColorSpaceRelease(srgb);
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> t = [device newTextureWithDescriptor:td iosurface:(__bridge IOSurfaceRef)s plane:0];
        if (!t) return nil;
        [surfaces addObject:s];
        [textures addObject:t];
        at = surfaces.count - 1;
    }
    next = (uint32_t)((at + 1) % surfaces.count);
    *outSurface = surfaces[at];
    return textures[at];
}

/// Drops the surfaces that aren't on screen. The layer keeps the one it shows.
- (void)trim {
    surfaces = nil;
    textures = nil;
}

/// Detaches the step layer and cancels any pending hand-back (called on window teardown).
- (void)invalidate {
    active = NO;
    frame++;
    if (layer) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        layer.hidden = YES;
        layer.contents = nil;
        [layer removeFromSuperlayer];
        [CATransaction commit];
        layer = nil;
    }
    [self trim];
}

/// Puts the frame on screen with the current transaction, in place of the Metal layer. Without a frame it is `color`.
- (void)show:(IOSurface *)surface color:(CGColorRef)color over:(CAMetalLayer *)metal {
    if (!metal || !metal.superlayer) return;
    if (!layer) {
        layer = [CALayer layer];
        layer.contentsGravity = kCAGravityTopLeft;
        NSNull *none = [NSNull null];
        layer.actions = @{ @"contents": none, @"bounds": none, @"position": none, @"hidden": none, @"zPosition": none, @"opaque": none, @"contentsScale": none, @"backgroundColor": none, @"onOrderIn": none, @"onOrderOut": none };
    }
    if (layer.superlayer != metal.superlayer) [metal.superlayer insertSublayer:layer above:metal];
    layer.frame = metal.superlayer.bounds;
    layer.zPosition = metal.zPosition;
    layer.contentsScale = metal.contentsScale;
    layer.opaque = metal.opaque;
    layer.contents = surface;
    if (!CGColorEqualToColor(layer.backgroundColor, color)) layer.backgroundColor = color;
    layer.hidden = NO;
    active = YES;
    frame++;
}

/// The only place that moves the Metal layer: whoever fits it to its view must not uncover its old frame.
- (void)fit:(CAMetalLayer *)metal to:(CGRect)all {
    if (peeksSince > 0.0) all = CGRectOffset(all, all.size.width - 1.0, all.size.height - 1.0);
    if (!CGRectEqualToRect(metal.frame, all)) metal.frame = all;
}

/// Hides the Metal layer under the frame.
- (void)cover:(CAMetalLayer *)metal {
    // Resting the buffers can cover the same frame again while a hand-back is pending.
    // Neither its drawable callback nor its timeout may uncover those buffers.
    frame++;
    covering = metal.hidden ? covering + 1 : 0;
    metal.hidden = YES;
    peeksSince = 0.0;
    takes = NO;
    untimed = 0;
    [self fit:metal to:metal.superlayer.bounds];
}

/// Before the way back. A hidden Metal layer drops its drawables, says that they were presented, and shows its last frame
/// from before when it is uncovered. So it comes on screen first with one point, in the last corner of the window.
- (void)letPeek:(CAMetalLayer *)metal {
    peeksSince = CACurrentMediaTime();
    triedAt = 0.0;
    takes = NO;
    untimed = 0;
    [self fit:metal to:metal.superlayer.bounds];
    metal.hidden = NO;
}

/// Gives the peeking Metal layer an empty drawable. When the transaction of `letPeek:` reaches the screen nobody says, but a
/// drawable that was dropped has no time at which it was seen. Until one has, the frames go on in the transactions.
/// On a virtual display none ever has. There the layer takes over after BK_UNTIMED_TRIES of them, three quarters of a second.
#define BK_UNTIMED_TRIES 3u
- (void)try:(id<CAMetalDrawable>)drawable on:(id<MTLCommandQueue>)queue {
    id<MTLCommandBuffer> cmd = drawable ? [queue commandBuffer] : nil;
    if (!cmd) return;
    triedAt = CACurrentMediaTime();
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = drawable.texture;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0); // it would be black
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    [[cmd renderCommandEncoderWithDescriptor:rp] endEncoding];
    double peek = peeksSince, probe = triedAt;
    __weak BKStepSurface *weakSelf = self;
    __weak CAMetalLayer *weakMetal = drawable.layer;
    [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
        BOOL seen = shown.presentedTime > 0.0;
        dispatch_async(dispatch_get_main_queue(), ^{
            BKStepSurface *s = weakSelf;
            if (!s || s->peeksSince != peek || s->triedAt != probe) return;
            // On an occluded or locked display every drawable can be dropped. Keep the retry interval
            // even when the callback arrives immediately, and keep showing the step surface.
            NSWindow *window = bk_layer_window(weakMetal);
            NSNumber *display = bk_window_display(window);
            if (seen) {
                if (!g_bk_displays_with_times) g_bk_displays_with_times = [NSMutableSet set];
                [g_bk_displays_with_times addObject:display];
            }
            BOOL mayLackTimes = !seen && (window.occlusionState & NSWindowOcclusionStateVisible) &&
                ![g_bk_displays_with_times containsObject:display];
            s->untimed = mayLackTimes ? s->untimed + 1 : 0;
            s->takes = seen || s->untimed >= BK_UNTIMED_TRIES;
        });
    }];
    [cmd presentDrawable:drawable];
    [cmd commit];
}

/// Shows the Metal layer again and lets go of the step surfaces.
- (void)stopOver:(CAMetalLayer *)metal {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    peeksSince = 0.0;
    untimed = 0;
    metal.hidden = NO;
    if (metal.superlayer) [self fit:metal to:metal.superlayer.bounds];
    layer.hidden = YES;
    layer.contents = nil;
    [CATransaction commit];
    active = NO;
    frame++;
    [self trim];
}

/// Back to the Metal layer, once the frame it was just given is really in it.
- (void)handBackTo:(CAMetalLayer *)metal after:(id<CAMetalDrawable>)drawable {
    uint64_t was = frame;
    BOOL noTimes = untimed >= BK_UNTIMED_TRIES;
    __weak CAMetalLayer *weakMetal = metal;
    __block BOOL dropped = NO;
    // Holds self: a popover that closes now still fades out with its last frame.
    void (^finish)(void) = ^{
        if (dropped || !self->active || self->frame != was) return;
        [self stopOver:weakMetal];
    };
    [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
        BOOL seen = noTimes || shown.presentedTime > 0.0;
        dispatch_async(dispatch_get_main_queue(), ^{
            dropped = !seen; // then the Metal layer has nothing to show, and the frame above it stays until the next one
            finish();
        });
    }];
    // Safety net if the window is minimized/occluded/switched off-Space and addPresentedHandler is dropped.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)), dispatch_get_main_queue(), finish);
}

@end

// ----------------------------------------------------------------------------
// The buffers a Metal layer keeps while nothing moves
// ----------------------------------------------------------------------------

/// A CAMetalLayer holds on to every drawable it ever handed out: three buffers as large as the window, of which a window
/// at rest shows one. This knows them, so that macOS may take the memory of the others until the next frame.
@interface BKLayerBuffers : NSObject {
    @public
    __weak IOSurface *surfaces[3];
    __weak IOSurface *shown;
    BOOL covered; // given away under step surfaces
}
@end

@implementation BKLayerBuffers

- (void)handedOut:(IOSurface *)surface {
    shown = surface;
    int empty = -1;
    for (int i = 0; i < 3; i++) {
        IOSurface *s = surfaces[i];
        if (s == surface) return;
        if (!s && empty < 0) empty = i;
    }
    if (empty >= 0) surfaces[empty] = surface;
}

/// `now` when the step surfaces are on screen in place of the layer.
/// NO when macOS still used one of them. That one stays until the next try.
- (BOOL)restCovered:(BOOL)now {
    BOOL all = YES;
    for (int i = 0; i < 3; i++) {
        IOSurface *s = surfaces[i];
        if (!s || (!now && s == shown)) continue;
        if (s.inUse || [s setPurgeable:kIOSurfacePurgeableVolatile oldState:NULL] != KERN_SUCCESS) all = NO;
    }
    // A drawable still on screen needs another try on the next frame of the scroll.
    covered = now && all;
    return all;
}

/// Before the layer hands out the next one. It may have lost its pixels, but every frame draws all of them.
- (void)wake {
    covered = NO;
    for (int i = 0; i < 3; i++) [surfaces[i] setPurgeable:kIOSurfacePurgeableNonVolatile oldState:NULL];
}

@end
#endif

typedef struct {
    BOOL in_use;
    AVPlayer *player;
    AVPlayerItemVideoOutput *output;
    id<NSObject> loopObserver;
    CVPixelBufferRef pixelBuf;
    CVMetalTextureRef cvTexY;
    CVMetalTextureRef cvTexCbCr;
    id<MTLTexture> texY;
    id<MTLTexture> texCbCr;
} BkVideoSlot;

typedef struct {
    float rel_x_px;
    float rel_y_px;
    float w_px;
    float h_px;
    float u0, v0, u1, v1;
    uint8_t is_color;
    uint8_t page;
} BkCachedGlyph;

typedef struct {
    uint64_t key;
    uint32_t epoch;
    uint32_t font_key;
    uint16_t text_len;
    uint16_t glyph_count;
    uint32_t glyph_offset;
    uint16_t qscale;
    uint8_t  x_phase;
    uint8_t  _pad;
    float width_pt;
    float height_pt;
    float ascent_pt;
    uint8_t *text; // text_len bytes, its own
} BkShapedLineEntry;

typedef struct {
    uint64_t key;
    BOOL occupied;
    BOOL is_color;
    uint8_t page; // 0 = mono R8, 1 = color RGBA8
    float u0, v0, u1, v1;
    float bearing_x;
    float bearing_y;
    float width_px;
    float height_px;
} BkGlyphEntry;

typedef struct {
    uint64_t key;
    BOOL occupied;
    float u0, v0, u1, v1;
    float width_px;
    float height_px;
} BkSymbolEntry;

typedef struct {
    uint64_t key;
    BOOL occupied;
    CTFontRef font;
    CFDictionaryRef ct_attrs;
    uint64_t last_used;
    float ascent;
    float descent;
    float leading;
    BOOL ascii_ready;
    CGGlyph ascii_glyphs[96];
    float ascii_adv[96];
} BkFontEntry;

typedef struct {
    uint64_t key;
    uint32_t font_epoch;
    uint32_t font_key;
    uint16_t text_len;
    uint16_t font_slot;
    CTLineRef line;
    CFStringRef cf_str;
    float width_pt;
    float height_pt;
    float ascent_pt;
    uint64_t last_used;
    uint8_t *text; // text_len bytes, its own
} BkCTLineEntry;

// How far down each two-pixel column of an atlas texture is taken. A larger texture only adds free columns and rows.
#define BK_PACK_STEP 2
typedef struct {
    uint16_t top[BK_MONO_MAX_SIZE / BK_PACK_STEP];
} BkPacker;

typedef struct {
    id<MTLTexture> monoTex;  // 512->4096 R8Unorm Shared (text + monochrome SF Symbols)
    id<MTLTexture> colorTex; // Lazy 512->4096 RGBA8Unorm Shared (allocated only on first Color Emoji!)
    // Textures that filled up while this frame or the one before it was being drawn, oldest first, by page.
    // The lines already laid out from them still need them.
    NSMutableArray<id<MTLTexture>> *fullTex[2];
    int mono_size;
    int color_size;
    BkPacker monoPack;
    BkPacker colorPack;
    uint32_t tex_gen[2];   // goes up by one each time a page's texture fills up
    uint32_t frame_gen[2]; // tex_gen when the current frame began
    BkGlyphEntry *glyphs;
    uint32_t glyph_cap;
    uint32_t glyph_used;
    BkSymbolEntry *symbols;
    uint32_t sym_cap;
    uint32_t sym_used;
    BkFontEntry fonts[BK_FONT_CACHE_CAP];
    BkShapedLineEntry *line_cache;
    uint32_t line_cache_cap;
    uint32_t line_cache_used;
    BkCachedGlyph *line_glyph_slab;
    uint32_t line_slab_cap;
    uint32_t line_slab_used;
    BkCTLineEntry *ctline_cache;
    uint32_t ctline_cap;
    uint32_t ctline_used;
    size_t ctline_bytes;
    uint32_t atlas_epoch;
    uint32_t font_epoch;
    uint32_t cached_count;
    uint32_t reset_count;
    uint64_t font_use_tick;
    uint64_t ctline_use_tick;
    float backing_scale;
} BkAtlas;

struct BkMetalEngine {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    __weak CAMetalLayer *metalLayer;
#if !TARGET_OS_IPHONE
    NSMapTable<CAMetalLayer *, BKStepSurface *> *stepSurfaces; // the window's layer, and that of a sheet or popover
    NSMapTable<CAMetalLayer *, BKLayerBuffers *> *layerBuffers; // the window's own layer and those of its sheets and pages
    BkPresentPath presentPath;
#endif
    BOOL headless;

    // 256px-bucketed offscreen Liquid Glass targets + Pass 0/1 static-scene cache
    uint32_t bucketW;
    uint32_t bucketH;
    id<MTLTexture> sceneTex;      // BGRA8Unorm Private
    id<MTLTexture> glassMipTex;   // RGBA16Float Private, 6 mips @ 0.25x
    id<MTLTexture> glassMipViews[6];
    BOOL sceneCacheValid;
    uint64_t cachedSceneHash;
    uint32_t cachedSceneW;
    uint32_t cachedSceneH;
    uint32_t cachedBlurMips;
    id<MTLTexture> dummyTex1x1;   // 1x1 BGRA8Unorm Shared fallback
    id<MTLTexture> benchDstTex;   // Reusable offscreen target for --benchmark (no PNG overhead)
    uint32_t benchDstW;
    uint32_t benchDstH;
    uint32_t targetAllocCount;

    // Triple-buffered growing shared instance rings with zero-block MTLSharedEvent retirement
    id<MTLSharedEvent> ringEvent;
    uint64_t nextFenceVal;
    uint64_t slotFenceVal[BK_RING_SLOTS];
    id<MTLCommandBuffer> slotCmdBuf[BK_RING_SLOTS];
    uint32_t ringIdx;
    id<MTLBuffer> uiRing[BK_RING_SLOTS];
    size_t uiRingCap[BK_RING_SLOTS];
    id<MTLBuffer> cardRing[BK_RING_SLOTS];
    size_t cardRingCap[BK_RING_SLOTS];
    id<MTLBuffer> glyphRing[BK_RING_SLOTS];
    size_t glyphRingCap[BK_RING_SLOTS];
    CFTypeRef retiredCV[BK_RING_SLOTS][BK_MAX_VIDEOS * 3];
    uint32_t retiredCVCount[BK_RING_SLOTS];
    NSMutableArray<id<MTLTexture>> *retiredTextures[BK_RING_SLOTS];

    // Shared CoreText + SF Symbols Atlas
    BkAtlas atlas;

    // Managed Image Texture Pool (1-based IDs: 1..BK_MAX_TEXTURES)
    id<MTLTexture> textures[BK_MAX_TEXTURES];
    uint64_t textureBytes[BK_MAX_TEXTURES];
    uint32_t textureAllocCursor;
    uint32_t textureCount;
    uint64_t textureBytesTotal;
    uint64_t textureVersion;

    // Zero-Copy Hardware Video Pool (AVPlayer + CVMetalTextureCache, 1-based IDs: 1..BK_MAX_VIDEOS)
    CVMetalTextureCacheRef videoTexCache;
    BkVideoSlot videos[BK_MAX_VIDEOS];

    // Telemetry
    double lastCpuMs;
    double lastWaitMs;
    double lastGpuMs;
    BOOL lastGpuValid;
    uint32_t lastDrawCalls;
    double lastFrameTime;
    double smoothedFps;
    BOOL isVolatile;
    BkMetalPresentHookFn presentHook;
    uint64_t presentHookToken;
    __weak CAMetalLayer *presentHookLayer;
};

static uint64_t bk_fnv1a64(const void *data, size_t len) {
    const uint8_t *p = (const uint8_t *)data;
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint64_t)p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static uint32_t bk_bucket_dim(uint32_t px) {
    if (px < 256) return 256;
    return ((px + 255u) / 256u) * 256u;
}

#if TARGET_OS_IPHONE
static UIFontWeight bk_ui_weight(uint32_t w) {
    if (w <= 150) return UIFontWeightUltraLight;
    if (w <= 250) return UIFontWeightThin;
    if (w <= 350) return UIFontWeightLight;
    if (w <= 450) return UIFontWeightRegular;
    if (w <= 550) return UIFontWeightMedium;
    if (w <= 650) return UIFontWeightSemibold;
    if (w <= 750) return UIFontWeightBold;
    if (w <= 850) return UIFontWeightHeavy;
    return UIFontWeightBlack;
}

static UIImageSymbolWeight bk_ui_symbol_weight(uint32_t w) {
    if (w <= 150) return UIImageSymbolWeightUltraLight;
    if (w <= 250) return UIImageSymbolWeightThin;
    if (w <= 350) return UIImageSymbolWeightLight;
    if (w <= 450) return UIImageSymbolWeightRegular;
    if (w <= 550) return UIImageSymbolWeightMedium;
    if (w <= 650) return UIImageSymbolWeightSemibold;
    if (w <= 750) return UIImageSymbolWeightBold;
    if (w <= 850) return UIImageSymbolWeightHeavy;
    return UIImageSymbolWeightBlack;
}
#else
static NSFontWeight bk_ns_weight(uint32_t w) {
    if (w <= 150) return NSFontWeightUltraLight;
    if (w <= 250) return NSFontWeightThin;
    if (w <= 350) return NSFontWeightLight;
    if (w <= 450) return NSFontWeightRegular;
    if (w <= 550) return NSFontWeightMedium;
    if (w <= 650) return NSFontWeightSemibold;
    if (w <= 750) return NSFontWeightBold;
    if (w <= 850) return NSFontWeightHeavy;
    return NSFontWeightBlack;
}
#endif

static void bk_atlas_invalidate_lines(BkAtlas *atlas);

// The bits of a text style that choose its font: FONT_MONO, FONT_TABULAR and FONT_ITALIC in scene.blood. BK_TEXT_RTL is the
// paragraph's. They go together in any way.
enum { BK_FONT_MONO = 1u, BK_FONT_TABULAR = 2u, BK_FONT_ITALIC = 4u };

/// The bits that make a difference. SF Mono's digits are all as wide as each other already, so tabular ones are the same font.
static uint32_t bk_font_style(uint32_t style) {
    style &= BK_FONT_MONO | BK_FONT_TABULAR | BK_FONT_ITALIC;
    return (style & BK_FONT_MONO) ? style & ~(uint32_t)BK_FONT_TABULAR : style;
}

static CTFontRef bk_create_system_ctfont(float size_pt, uint32_t weight, uint32_t style) {
    style = bk_font_style(style);
#if TARGET_OS_IPHONE
    UIFontWeight w = bk_ui_weight(weight);
    UIFont *base = (style & BK_FONT_MONO) ? [UIFont monospacedSystemFontOfSize:size_pt weight:w] : [UIFont systemFontOfSize:size_pt weight:w];
#else
    NSFontWeight w = bk_ns_weight(weight);
    NSFont *base = (style & BK_FONT_MONO) ? [NSFont monospacedSystemFontOfSize:size_pt weight:w] : [NSFont systemFontOfSize:size_pt weight:w];
#endif
    CTFontRef font = (CTFontRef)CFBridgingRetain(base);
    if (style & BK_FONT_ITALIC) {
        // A descriptor with the italic trait would turn SF Mono Medium into Regular. This keeps the weight.
        CTFontRef slanted = CTFontCreateCopyWithSymbolicTraits(font, size_pt, NULL, kCTFontItalicTrait, kCTFontItalicTrait);
        if (slanted) { CFRelease(font); font = slanted; }
    }
    if (style & BK_FONT_TABULAR) {
        // The digits of the same font, so that its letters, weight and slant stay as they are
        NSDictionary *digits = @{ (__bridge id)kCTFontFeatureSettingsAttribute: @[ @{
            (__bridge id)kCTFontFeatureTypeIdentifierKey: @(kNumberSpacingType),
            (__bridge id)kCTFontFeatureSelectorIdentifierKey: @(kMonospacedNumbersSelector),
        } ] };
        CTFontDescriptorRef desc = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)digits);
        CTFontRef even = CTFontCreateCopyWithAttributes(font, size_pt, NULL, desc);
        CFRelease(desc);
        if (even) { CFRelease(font); font = even; }
    }
    return font;
}

static void bk_atlas_clear_ctlines(BkAtlas *atlas) {
    if (atlas->ctline_cache) {
        for (uint32_t i = 0; i < atlas->ctline_cap; i++) {
            if (atlas->ctline_cache[i].line) {
                CFRelease(atlas->ctline_cache[i].line);
                atlas->ctline_cache[i].line = NULL;
            }
            if (atlas->ctline_cache[i].cf_str) {
                CFRelease(atlas->ctline_cache[i].cf_str);
                atlas->ctline_cache[i].cf_str = NULL;
            }
            atlas->ctline_cache[i].font_epoch = 0;
        }
    }
    atlas->ctline_used = 0;
    atlas->ctline_bytes = 0;
    atlas->font_epoch++;
    if (atlas->font_epoch == 0) atlas->font_epoch = 1;
}

static BkFontEntry *bk_atlas_get_font(BkAtlas *atlas, float size_pt, uint32_t weight, uint32_t mono) {
    uint32_t qsz = (uint32_t)lroundf(size_pt * 4.0f);
    uint64_t key = ((uint64_t)qsz << 16) | ((uint64_t)(weight & 0x3FF) << 4) | (uint64_t)bk_font_style(mono);
    int freeIdx = -1;
    int lruIdx = 0;
    uint64_t lruTick = UINT64_MAX;
    for (uint32_t i = 0; i < BK_FONT_CACHE_CAP; i++) {
        BkFontEntry *e = &atlas->fonts[i];
        if (e->occupied) {
            if (e->key == key) {
                e->last_used = ++atlas->font_use_tick;
                return e;
            }
            if (e->last_used < lruTick) {
                lruTick = e->last_used;
                lruIdx = (int)i;
            }
        } else if (freeIdx < 0) {
            freeIdx = (int)i;
        }
    }
    int dstIdx = (freeIdx >= 0) ? freeIdx : lruIdx;
    BkFontEntry *e = &atlas->fonts[dstIdx];
    if (e->occupied) {
        // Evicting a font invalidates cached CTLineRefs that reference it
        bk_atlas_clear_ctlines(atlas);
        if (e->ct_attrs) {
            CFRelease(e->ct_attrs);
            e->ct_attrs = NULL;
        }
        if (e->font) {
            CFRelease(e->font);
            e->font = NULL;
        }
        // Shaped lines store UV rects (not CTFontRef pointers), and glyph keys use stable font identity
        // rather than CTFontRef addresses, so evicting a font does not invalidate existing lines or glyphs.
    }
    CTFontRef ct = bk_create_system_ctfont(size_pt, weight, mono);
    // No kCTKernAttributeName: CoreText already sets San Francisco with Apple's tracking for its size, as AppKit and UIKit do
    const void *attrKeys[1] = { kCTFontAttributeName };
    const void *attrVals[1] = { ct };
    e->ct_attrs = CFDictionaryCreate(kCFAllocatorDefault, attrKeys, attrVals, 1,
                                     &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    e->key = key;
    e->occupied = YES;
    e->font = ct;
    e->ascii_ready = NO;
    e->last_used = ++atlas->font_use_tick;
    e->ascent = (float)CTFontGetAscent(ct);
    e->descent = (float)CTFontGetDescent(ct);
    e->leading = (float)CTFontGetLeading(ct);
    return e;
}

/// How high a line of the font is, as CoreText and TextKit have it.
static float bk_font_line_height(const BkFontEntry *fe) { return fe->ascent + fe->descent + fe->leading; }

static void bk_atlas_invalidate_lines(BkAtlas *atlas) {
    atlas->atlas_epoch++;
    if (atlas->atlas_epoch == 0) atlas->atlas_epoch = 1;
    atlas->line_slab_used = 0;
    atlas->line_cache_used = 0;
}

static void bk_atlas_alloc_mono_tex(id<MTLDevice> dev, BkAtlas *a, int dim) {
    MTLTextureDescriptor *monoDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                                                                        width:(NSUInteger)dim
                                                                                       height:(NSUInteger)dim
                                                                                    mipmapped:NO];
    monoDesc.storageMode = MTLStorageModeShared;
    monoDesc.usage = MTLTextureUsageShaderRead;
    a->monoTex = [dev newTextureWithDescriptor:monoDesc];
    a->monoTex.label = @"BloodKit.MonoGlyphAtlas";
    a->mono_size = dim;
}

static void bk_atlas_ensure_color_tex(id<MTLDevice> dev, BkAtlas *a, int dim) {
    if (a->colorTex && a->color_size >= dim) return;
    MTLTextureDescriptor *colorDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                         width:(NSUInteger)dim
                                                                                        height:(NSUInteger)dim
                                                                                     mipmapped:NO];
    colorDesc.storageMode = MTLStorageModeShared;
    colorDesc.usage = MTLTextureUsageShaderRead;
    a->colorTex = [dev newTextureWithDescriptor:colorDesc];
    a->colorTex.label = @"BloodKit.ColorGlyphAtlas";
    a->color_size = dim;
}

static void bk_atlas_rescale_uvs(BkAtlas *a, uint8_t page, float scale_uv) {
    if (a->glyphs) {
        for (uint32_t i = 0; i < a->glyph_cap; i++) {
            if (a->glyphs[i].occupied && a->glyphs[i].page == page) {
                a->glyphs[i].u0 *= scale_uv;
                a->glyphs[i].v0 *= scale_uv;
                a->glyphs[i].u1 *= scale_uv;
                a->glyphs[i].v1 *= scale_uv;
            }
        }
    }
    if (page == 0 && a->symbols) {
        for (uint32_t i = 0; i < a->sym_cap; i++) {
            if (a->symbols[i].occupied) {
                a->symbols[i].u0 *= scale_uv;
                a->symbols[i].v0 *= scale_uv;
                a->symbols[i].u1 *= scale_uv;
                a->symbols[i].v1 *= scale_uv;
            }
        }
    }
    if (a->line_glyph_slab) {
        for (uint32_t i = 0; i < a->line_slab_used; i++) {
            if (a->line_glyph_slab[i].page == page) {
                a->line_glyph_slab[i].u0 *= scale_uv;
                a->line_glyph_slab[i].v0 *= scale_uv;
                a->line_glyph_slab[i].u1 *= scale_uv;
                a->line_glyph_slab[i].v1 *= scale_uv;
            }
        }
    }
}

// In strips, so that growing does not need the whole texture once more in memory.
static void bk_atlas_copy(id<MTLTexture> from, id<MTLTexture> to, int dim, int bytesPerPixel) {
    const int rows = 64;
    NSUInteger bpr = (NSUInteger)(dim * bytesPerPixel);
    uint8_t *tmp = (uint8_t *)malloc(bpr * (NSUInteger)rows);
    if (!tmp) return;
    for (int y = 0; y < dim; y += rows) {
        MTLRegion reg = MTLRegionMake2D(0, (NSUInteger)y, (NSUInteger)dim, (NSUInteger)rows);
        [from getBytes:tmp bytesPerRow:bpr fromRegion:reg mipmapLevel:0];
        [to replaceRegion:reg mipmapLevel:0 withBytes:tmp bytesPerRow:bpr];
    }
    free(tmp);
}

static void bk_atlas_grow_mono(id<MTLDevice> dev, BkAtlas *a, int newDim) {
    int oldDim = a->mono_size;
    id<MTLTexture> oldTex = a->monoTex;
    if (newDim <= oldDim) return;
    bk_atlas_alloc_mono_tex(dev, a, newDim);
    if (oldTex && oldDim > 0 && a->monoTex) {
        bk_atlas_copy(oldTex, a->monoTex, oldDim, 1);
        bk_atlas_rescale_uvs(a, 0, (float)oldDim / (float)newDim);
    }
}

static void bk_atlas_grow_color(id<MTLDevice> dev, BkAtlas *a, int newDim) {
    int oldDim = a->color_size;
    id<MTLTexture> oldTex = a->colorTex;
    if (newDim <= oldDim) return;
    bk_atlas_ensure_color_tex(dev, a, newDim);
    if (oldTex && oldDim > 0 && a->colorTex) {
        bk_atlas_copy(oldTex, a->colorTex, oldDim, 4);
        bk_atlas_rescale_uvs(a, 1, (float)oldDim / (float)newDim);
    }
}

// Puts a texture aside for the lines that were laid out from it before a clear.
static void bk_atlas_keep_full(BkAtlas *atlas, int page, id<MTLTexture> tex) {
    if (!tex) return;
    if (!atlas->fullTex[page]) atlas->fullTex[page] = [NSMutableArray array];
    [atlas->fullTex[page] addObject:tex];
    atlas->tex_gen[page]++;
}

// What a glyph's flags.w holds until the frame is encoded: page, size of the texture, and which texture it was.
// 23 bits, so a float holds it exactly.
static float bk_atlas_tag(const BkAtlas *a, uint8_t page) {
    int dim = page ? a->color_size : a->mono_size;
    return (float)((int)page + 2 * dim + (int)((a->tex_gen[page] & 511u) << 14));
}

// 0 for the texture in use, 1 for the one that filled up last, and so on; -1 when that texture is gone.
static int bk_atlas_tag_age(const BkAtlas *a, int tag) {
    if (tag < 2) return 0;
    uint32_t age = (a->tex_gen[tag & 1] - (uint32_t)(tag >> 14)) & 511u;
    return (age == 0u || age <= a->fullTex[tag & 1].count) ? (int)age : -1;
}

static id<MTLTexture> bk_atlas_tex(const BkAtlas *a, int page, int age) {
    if (age > 0) return a->fullTex[page][a->fullTex[page].count - (NSUInteger)age];
    return page ? a->colorTex : a->monoTex;
}

static void bk_atlas_clear_mono(id<MTLDevice> dev, BkAtlas *atlas) {
    if (dev && atlas->mono_size > 0) {
        // Allocate a fresh texture so any in-flight GPU command buffer keeps sampling its old glyphs safely.
        bk_atlas_keep_full(atlas, 0, atlas->monoTex);
        bk_atlas_alloc_mono_tex(dev, atlas, atlas->mono_size);
    }
    memset(&atlas->monoPack, 0, sizeof(atlas->monoPack));
    if (atlas->glyphs) {
        for (uint32_t i = 0; i < atlas->glyph_cap; i++) {
            if (atlas->glyphs[i].occupied && atlas->glyphs[i].page == 0) {
                atlas->glyphs[i].occupied = NO;
                if (atlas->glyph_used > 0) atlas->glyph_used--;
                if (atlas->cached_count > 0) atlas->cached_count--;
            }
        }
    }
    if (atlas->symbols && atlas->sym_cap > 0) {
        memset(atlas->symbols, 0, (size_t)atlas->sym_cap * sizeof(BkSymbolEntry));
        atlas->sym_used = 0;
    }
    bk_atlas_invalidate_lines(atlas);
    atlas->reset_count++;
}

static void bk_atlas_clear_color(id<MTLDevice> dev, BkAtlas *atlas) {
    if (dev && atlas->color_size > 0) {
        int dim = atlas->color_size;
        bk_atlas_keep_full(atlas, 1, atlas->colorTex);
        atlas->colorTex = nil;
        atlas->color_size = 0;
        bk_atlas_ensure_color_tex(dev, atlas, dim);
    }
    memset(&atlas->colorPack, 0, sizeof(atlas->colorPack));
    if (atlas->glyphs) {
        for (uint32_t i = 0; i < atlas->glyph_cap; i++) {
            if (atlas->glyphs[i].occupied && atlas->glyphs[i].page == 1) {
                atlas->glyphs[i].occupied = NO;
                if (atlas->glyph_used > 0) atlas->glyph_used--;
                if (atlas->cached_count > 0) atlas->cached_count--;
            }
        }
    }
    bk_atlas_invalidate_lines(atlas);
    atlas->reset_count++;
}

// Takes the highest free place that holds w x h, or returns NO and takes nothing.
static BOOL bk_pack_alloc(BkPacker *p, int atlas_dim, int w, int h, int *out_x, int *out_y) {
    const int pad = 2;
    int need = (w + pad + BK_PACK_STEP - 1) / BK_PACK_STEP;
    int cols = (atlas_dim - pad) / BK_PACK_STEP;
    int at = -1;
    int best = atlas_dim - h - 2 * pad + 1;
    for (int i = 0; i + need <= cols && best > 0;) {
        int top = 0;
        int j = i + need - 1;
        while (j >= i && p->top[j] < best) {
            if (p->top[j] > top) top = p->top[j];
            j--;
        }
        if (j >= i) {
            i = j + 1; // column j is no better than what we have
            continue;
        }
        at = i;
        best = top;
        i++;
    }
    if (at < 0) return NO;
    *out_x = pad + at * BK_PACK_STEP;
    *out_y = pad + best;
    for (int j = at; j < at + need; j++) p->top[j] = (uint16_t)(best + h + pad);
    return YES;
}

static void bk_atlas_init(BkMetalEngine *eng) {
    BkAtlas *a = &eng->atlas;
    a->monoTex = nil;
    a->colorTex = nil;
    memset(&a->mono_size, 0, sizeof(BkAtlas) - offsetof(BkAtlas, mono_size));
    a->glyph_cap = BK_GLYPH_HASH_INIT;
    a->glyphs = (BkGlyphEntry *)calloc(a->glyph_cap, sizeof(BkGlyphEntry));
    a->sym_cap = BK_SYM_HASH_INIT;
    a->symbols = (BkSymbolEntry *)calloc(a->sym_cap, sizeof(BkSymbolEntry));
    a->line_cache_cap = BK_LINE_CACHE_INIT;
    a->line_cache = (BkShapedLineEntry *)calloc(a->line_cache_cap, sizeof(BkShapedLineEntry));
    a->line_slab_cap = BK_LINE_GLYPH_SLAB_INIT;
    a->line_glyph_slab = (BkCachedGlyph *)calloc(a->line_slab_cap, sizeof(BkCachedGlyph));
    a->ctline_cap = BK_CTLINE_CACHE_INIT;
    a->ctline_cache = (BkCTLineEntry *)calloc(a->ctline_cap, sizeof(BkCTLineEntry));
    a->atlas_epoch = 1;
    a->font_epoch = 1;
    a->backing_scale = 2.0f;

    // Start monoTex at 512x512 (256 KB, grows dynamically to 4096x4096) and defer colorTex until first Color Emoji!
    bk_atlas_alloc_mono_tex(eng->device, a, BK_MONO_INIT_SIZE);
}

static void bk_atlas_destroy(BkAtlas *a) {
    bk_atlas_clear_ctlines(a);
    for (uint32_t i = 0; a->ctline_cache && i < a->ctline_cap; i++) free(a->ctline_cache[i].text);
    for (uint32_t i = 0; a->line_cache && i < a->line_cache_cap; i++) free(a->line_cache[i].text);
    free(a->ctline_cache);
    a->ctline_cache = NULL;
    for (uint32_t i = 0; i < BK_FONT_CACHE_CAP; i++) {
        if (a->fonts[i].occupied) {
            if (a->fonts[i].ct_attrs) {
                CFRelease(a->fonts[i].ct_attrs);
                a->fonts[i].ct_attrs = NULL;
            }
            if (a->fonts[i].font) {
                CFRelease(a->fonts[i].font);
                a->fonts[i].font = NULL;
            }
        }
    }
    free(a->glyphs);
    a->glyphs = NULL;
    free(a->symbols);
    a->symbols = NULL;
    free(a->line_cache);
    a->line_cache = NULL;
    free(a->line_glyph_slab);
    a->line_glyph_slab = NULL;
    a->monoTex = nil;
    a->colorTex = nil;
    a->fullTex[0] = nil;
    a->fullTex[1] = nil;
}

static uint64_t bk_splitmix64(uint64_t x) {
    x += 0x9E3779B97F4A7C15ULL;
    x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ULL;
    x = (x ^ (x >> 27)) * 0x94D049BB133111EBULL;
    return x ^ (x >> 31);
}

static BOOL bk_atlas_grow_glyphs(BkAtlas *a) {
    if (!a || a->glyph_cap >= BK_GLYPH_HASH_MAX) return NO;
    uint32_t newCap = a->glyph_cap * 2u;
    if (newCap > BK_GLYPH_HASH_MAX) newCap = BK_GLYPH_HASH_MAX;
    BkGlyphEntry *nt = (BkGlyphEntry *)calloc(newCap, sizeof(BkGlyphEntry));
    if (!nt) return NO;
    uint32_t mask = newCap - 1u;
    for (uint32_t i = 0; i < a->glyph_cap; i++) {
        if (!a->glyphs[i].occupied) continue;
        uint32_t idx = (uint32_t)bk_splitmix64(a->glyphs[i].key) & mask;
        for (uint32_t p = 0; p < newCap; p++) {
            BkGlyphEntry *dst = &nt[(idx + p) & mask];
            if (!dst->occupied) { *dst = a->glyphs[i]; break; }
        }
    }
    free(a->glyphs);
    a->glyphs = nt;
    a->glyph_cap = newCap;
    return YES;
}

static BOOL bk_atlas_grow_symbols(BkAtlas *a) {
    if (!a || a->sym_cap >= BK_SYM_HASH_MAX) return NO;
    uint32_t newCap = a->sym_cap * 2u;
    if (newCap > BK_SYM_HASH_MAX) newCap = BK_SYM_HASH_MAX;
    BkSymbolEntry *nt = (BkSymbolEntry *)calloc(newCap, sizeof(BkSymbolEntry));
    if (!nt) return NO;
    uint32_t mask = newCap - 1u;
    for (uint32_t i = 0; i < a->sym_cap; i++) {
        if (!a->symbols[i].occupied) continue;
        uint64_t key = a->symbols[i].key;
        uint32_t idx = (uint32_t)(key ^ (key >> 33)) & mask;
        for (uint32_t p = 0; p < newCap; p++) {
            BkSymbolEntry *dst = &nt[(idx + p) & mask];
            if (!dst->occupied) { *dst = a->symbols[i]; break; }
        }
    }
    free(a->symbols);
    a->symbols = nt;
    a->sym_cap = newCap;
    return YES;
}

static BOOL bk_atlas_grow_ctlines(BkAtlas *a) {
    if (!a || a->ctline_cap >= BK_CTLINE_CACHE_MAX) return NO;
    uint32_t newCap = a->ctline_cap * 2u;
    if (newCap > BK_CTLINE_CACHE_MAX) newCap = BK_CTLINE_CACHE_MAX;
    BkCTLineEntry *nt = (BkCTLineEntry *)calloc(newCap, sizeof(BkCTLineEntry));
    if (!nt) return NO;
    uint32_t mask = newCap - 1u;
    uint32_t fepoch = a->font_epoch;
    uint32_t moved = 0;
    for (uint32_t i = 0; i < a->ctline_cap; i++) {
        BkCTLineEntry *src = &a->ctline_cache[i];
        if (src->font_epoch == fepoch && src->line != NULL) {
            uint32_t idx = (uint32_t)bk_splitmix64(src->key) & mask;
            BOOL placed = NO;
            for (uint32_t p = 0; p < newCap; p++) {
                BkCTLineEntry *dst = &nt[(idx + p) & mask];
                if (dst->font_epoch != fepoch) {
                    *dst = *src;
                    moved++;
                    placed = YES;
                    break;
                }
            }
            if (!placed) {
                a->ctline_bytes -= src->text_len;
                CFRelease(src->line);
                if (src->cf_str) CFRelease(src->cf_str);
                free(src->text);
            }
        } else {
            if (src->line) CFRelease(src->line);
            if (src->cf_str) CFRelease(src->cf_str);
            free(src->text);
        }
    }
    free(a->ctline_cache);
    a->ctline_cache = nt;
    a->ctline_cap = newCap;
    a->ctline_used = moved;
    return YES;
}

static BOOL bk_atlas_grow_lines(BkAtlas *a) {
    if (!a || a->line_cache_cap >= BK_LINE_CACHE_MAX) return NO;
    uint32_t newCap = a->line_cache_cap * 2u;
    if (newCap > BK_LINE_CACHE_MAX) newCap = BK_LINE_CACHE_MAX;
    BkShapedLineEntry *nt = (BkShapedLineEntry *)calloc(newCap, sizeof(BkShapedLineEntry));
    if (!nt) return NO;
    uint32_t mask = newCap - 1u;
    uint32_t epoch = a->atlas_epoch;
    uint32_t moved = 0;
    for (uint32_t i = 0; i < a->line_cache_cap; i++) {
        BkShapedLineEntry *src = &a->line_cache[i];
        if (src->epoch != epoch) { free(src->text); continue; }
        uint32_t idx = (uint32_t)bk_splitmix64(src->key) & mask;
        for (uint32_t p = 0; p < newCap; p++) {
            BkShapedLineEntry *dst = &nt[(idx + p) & mask];
            if (dst->epoch != epoch) {
                *dst = *src;
                moved++;
                break;
            }
        }
    }
    free(a->line_cache);
    a->line_cache = nt;
    a->line_cache_cap = newCap;
    a->line_cache_used = moved;
    return YES;
}

static uint64_t bk_font_identity_key(CTFontRef runFont, CTFontRef primaryFont, uint64_t primaryKey) {
    if (runFont == primaryFont) {
        return primaryKey;
    }
    CFStringRef psName = CTFontCopyPostScriptName(runFont);
    uint64_t nameHash = 14695981039346656037ULL;
    if (psName) {
        char stackBuf[128];
        const char *cstr = CFStringGetCStringPtr(psName, kCFStringEncodingUTF8);
        if (cstr) {
            nameHash = bk_fnv1a64(cstr, strlen(cstr));
        } else if (CFStringGetCString(psName, stackBuf, sizeof(stackBuf), kCFStringEncodingUTF8)) {
            nameHash = bk_fnv1a64(stackBuf, strlen(stackBuf));
        }
        CFRelease(psName);
    }
    uint32_t qsz = (uint32_t)lroundf((float)CTFontGetSize(runFont) * 16.0f);
    uint32_t traits = (uint32_t)CTFontGetSymbolicTraits(runFont);
    uint64_t h = bk_splitmix64(nameHash ^ ((uint64_t)qsz << 32) ^ (uint64_t)traits);
    return 0x8000000000000000ULL | (h & 0x7FFFFFFFFFFFFFFFULL);
}

static inline void bk_quantize_subpixel_x(float penX, int *outIntPx, uint32_t *outPhase) {
    int qx = (int)floorf(penX * 4.0f + 0.5f);
    int pxInt = (qx >= 0) ? (qx >> 2) : -(((-qx) + 3) >> 2);
    *outIntPx = pxInt;
    *outPhase = (uint32_t)(qx - pxInt * 4);
}

static BkGlyphEntry *bk_atlas_rasterize_glyph(id<MTLDevice> dev, BkAtlas *a, CTFontRef runFont, uint64_t fontIdentity, CGGlyph glyph, float scale, uint32_t subpixel_phase) {
    CTFontSymbolicTraits traits = CTFontGetSymbolicTraits(runFont);
    BOOL isColor = (traits & kCTFontTraitColorGlyphs) != 0;

    // 4-phase horizontal subpixel rasterization (0, 1/4, 1/2, 3/4 px) at 1x so glyphs draw at
    // whole-pixel X coordinates without bilinear stem softening, matching CoreText's sharpness
    // while keeping 2x/3x atlas footprint and rendering unchanged.
    uint32_t effPhase = (isColor || scale >= 1.5f) ? 0u : (subpixel_phase & 3u);
    float subX = (float)effPhase * 0.25f;

    uint32_t qscale = (uint32_t)lroundf(scale * 2.0f);
    uint64_t raw = bk_splitmix64(fontIdentity)
                 ^ bk_splitmix64(((uint64_t)glyph << 16)
                               ^ ((uint64_t)qscale << 4)
                               ^ ((uint64_t)effPhase << 1)
                               ^ (isColor ? 1ULL : 0ULL));
    uint64_t key = (raw == 0) ? 1ULL : raw;

    if (!a->glyphs || a->glyph_cap == 0) return NULL;
    uint32_t mask = a->glyph_cap - 1u;
    uint32_t idx = (uint32_t)bk_splitmix64(key) & mask;
    uint32_t maxProbe = (a->glyph_cap < 128u) ? a->glyph_cap : 128u;
    BkGlyphEntry *freeSlot = NULL;
    for (uint32_t probe = 0; probe < maxProbe; probe++) {
        BkGlyphEntry *e = &a->glyphs[(idx + probe) & mask];
        if (e->occupied && e->key == key) return e;
        if (!e->occupied && !freeSlot) freeSlot = e;
    }
    if ((!freeSlot || a->glyph_used * 10u >= a->glyph_cap * 7u) && a->glyph_cap < BK_GLYPH_HASH_MAX) {
        if (bk_atlas_grow_glyphs(a)) {
            mask = a->glyph_cap - 1u;
            idx = (uint32_t)bk_splitmix64(key) & mask;
            freeSlot = NULL;
            maxProbe = (a->glyph_cap < 128u) ? a->glyph_cap : 128u;
            for (uint32_t probe = 0; probe < maxProbe; probe++) {
                BkGlyphEntry *e = &a->glyphs[(idx + probe) & mask];
                if (!e->occupied) { freeSlot = e; break; }
            }
        }
    }
    if (!freeSlot) {
        if (isColor) bk_atlas_clear_color(dev, a); else bk_atlas_clear_mono(dev, a);
        freeSlot = &a->glyphs[idx];
    }

    CGRect bbox = CTFontGetBoundingRectsForGlyphs(runFont, kCTFontOrientationDefault, &glyph, NULL, 1);
    if (bbox.size.width <= 0.01 || bbox.size.height <= 0.01) {
        if (!freeSlot->occupied) a->glyph_used++;
        freeSlot->key = key;
        freeSlot->occupied = YES;
        freeSlot->is_color = isColor;
        freeSlot->page = isColor ? 1 : 0;
        freeSlot->width_px = 0.0f;
        freeSlot->height_px = 0.0f;
        freeSlot->u0 = freeSlot->v0 = freeSlot->u1 = freeSlot->v1 = 0.0f;
        a->cached_count++;
        return freeSlot;
    }

    // Snap the glyph bounding box OUTWARD to integer device pixels so both bearing_x and bearing_y
    // are exact integers and the baseline sits on an exact integer pixel row inside the bitmap
    // (top_to_baseline == gh - (-bottomPx) == topPx). Every glyph on a line then shares one
    // rounded baseline without per-glyph Y rounding drift.
    const int pad = 2;
    int leftPx   = (int)floorf((float)bbox.origin.x * scale + subX) - pad;
    int rightPx  = (int)ceilf((float)(bbox.origin.x + bbox.size.width) * scale + subX) + pad;
    int bottomPx = (int)floorf((float)bbox.origin.y * scale) - pad;
    int topPx    = (int)ceilf((float)(bbox.origin.y + bbox.size.height) * scale) + pad;
    int gw = rightPx - leftPx;
    int gh = topPx - bottomPx;
    if (gw < 1) gw = 1;
    if (gh < 1) gh = 1;
    const int bw = MIN(gw, BK_GLYPH_MAX_PX);
    const int bh = MIN(gh, BK_GLYPH_MAX_PX);

    size_t rgbaBytes = (size_t)bw * (size_t)bh * 4;
    uint8_t *rgba = (uint8_t *)calloc(1, rgbaBytes);
    if (!rgba) return NULL;

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGBitmapInfo bi = isColor
        ? (kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast)
        : (kCGBitmapByteOrder32Big | kCGImageAlphaNoneSkipLast);
    CGContextRef cg = CGBitmapContextCreate(rgba, (size_t)bw, (size_t)bh, 8, (size_t)bw * 4, cs, bi);
    CGColorSpaceRelease(cs);

    if (!cg) {
        free(rgba);
        return NULL;
    }
    if (!isColor) {
        // ZeroKit invariant: black-on-opaque-white RGB with CoreGraphics font smoothing
        // then invert Rec.709 luminance to R8 for native macOS stem weight!
        CGContextSetRGBFillColor(cg, 1.0, 1.0, 1.0, 1.0);
        CGContextFillRect(cg, CGRectMake(0, 0, bw, bh));
        CGContextSetAllowsAntialiasing(cg, true);
        CGContextSetShouldAntialias(cg, true);
        CGContextSetAllowsFontSmoothing(cg, true);
        CGContextSetShouldSmoothFonts(cg, true);
        CGContextSetAllowsFontSubpixelPositioning(cg, true);
        CGContextSetShouldSubpixelPositionFonts(cg, true);
        CGContextSetAllowsFontSubpixelQuantization(cg, false);
        CGContextSetShouldSubpixelQuantizeFonts(cg, false);
        CGContextSetRGBFillColor(cg, 0.0, 0.0, 0.0, 1.0);
    } else {
        CGContextSetAllowsAntialiasing(cg, true);
        CGContextSetShouldAntialias(cg, true);
    }

    CGContextScaleCTM(cg, (double)scale * bw / gw, (double)scale * bh / gh);
    CGPoint drawPt = CGPointMake(((double)subX - (double)leftPx) / (double)scale,
                                 -(double)bottomPx / (double)scale);
    CTFontDrawGlyphs(runFont, &glyph, &drawPt, 1, cg);
    CGContextRelease(cg);

    uint8_t *r8 = isColor ? NULL : (uint8_t *)malloc((size_t)bw * (size_t)bh);
    if (!isColor && !r8) {
        free(rgba);
        return NULL;
    }

    // Reserve atlas space only after all raster buffers are available.
    int ax = 0, ay = 0;
    if (isColor) {
        bk_atlas_ensure_color_tex(dev, a, BK_COLOR_INIT_SIZE);
        BOOL packed = bk_pack_alloc(&a->colorPack, a->color_size, bw, bh, &ax, &ay);
        while (!packed && a->color_size < BK_COLOR_MAX_SIZE) {
            int nextDim = a->color_size * 2;
            if (nextDim > BK_COLOR_MAX_SIZE) nextDim = BK_COLOR_MAX_SIZE;
            bk_atlas_grow_color(dev, a, nextDim);
            packed = bk_pack_alloc(&a->colorPack, a->color_size, bw, bh, &ax, &ay);
        }
        if (!packed) {
            bk_atlas_clear_color(dev, a);
            freeSlot = &a->glyphs[idx];
            bk_pack_alloc(&a->colorPack, a->color_size, bw, bh, &ax, &ay);
        }
    } else {
        BOOL packed = bk_pack_alloc(&a->monoPack, a->mono_size, bw, bh, &ax, &ay);
        while (!packed && a->mono_size < BK_MONO_MAX_SIZE) {
            int nextDim = a->mono_size * 2;
            if (nextDim > BK_MONO_MAX_SIZE) nextDim = BK_MONO_MAX_SIZE;
            bk_atlas_grow_mono(dev, a, nextDim);
            packed = bk_pack_alloc(&a->monoPack, a->mono_size, bw, bh, &ax, &ay);
        }
        if (!packed) {
            bk_atlas_clear_mono(dev, a);
            freeSlot = &a->glyphs[idx];
            bk_pack_alloc(&a->monoPack, a->mono_size, bw, bh, &ax, &ay);
        }
    }

    MTLRegion reg = MTLRegionMake2D((NSUInteger)ax, (NSUInteger)ay, (NSUInteger)bw, (NSUInteger)bh);
    if (isColor) {
        [a->colorTex replaceRegion:reg mipmapLevel:0 withBytes:rgba bytesPerRow:(NSUInteger)bw * 4];
    } else {
        for (int i = 0; i < bw * bh; i++) {
            float r = (float)rgba[i * 4 + 0];
            float g = (float)rgba[i * 4 + 1];
            float b = (float)rgba[i * 4 + 2];
            float lum = 0.2126f * r + 0.7152f * g + 0.0722f * b;
            float alpha = 255.0f - lum;
            if (alpha < 0.0f) alpha = 0.0f;
            if (alpha > 255.0f) alpha = 255.0f;
            r8[i] = (uint8_t)(alpha + 0.5f);
        }
        [a->monoTex replaceRegion:reg mipmapLevel:0 withBytes:r8 bytesPerRow:(NSUInteger)bw];
        free(r8);
    }
    free(rgba);

    const float inv = 1.0f / (float)(isColor ? a->color_size : a->mono_size);
    if (!freeSlot->occupied) a->glyph_used++;
    freeSlot->key = key;
    freeSlot->occupied = YES;
    freeSlot->is_color = isColor;
    freeSlot->page = isColor ? 1 : 0;
    freeSlot->u0 = (float)ax * inv;
    freeSlot->v0 = (float)ay * inv;
    freeSlot->u1 = (float)(ax + bw) * inv;
    freeSlot->v1 = (float)(ay + bh) * inv;
    freeSlot->bearing_x = (float)leftPx;
    freeSlot->bearing_y = (float)topPx;
    freeSlot->width_px = (float)gw;
    freeSlot->height_px = (float)gh;
    a->cached_count++;
    return freeSlot;
}
