
// ----------------------------------------------------------------------------
// Shared IOSurface Metal Strip-Tile Scroll Pool (macOS AppKit & iOS UIKit)
// ----------------------------------------------------------------------------

static int g_tiled_scroll_enabled = -1;

static uint32_t bk_tiled_scroll_wanted(void) {
    if (g_tiled_scroll_enabled >= 0) return (uint32_t)g_tiled_scroll_enabled;
    int on = 0;
    const char *env = getenv("BK_TILED_SCROLL");
    if (env && env[0] != '\0' && env[0] != '0') on = 1;
    if (!on) {
        @autoreleasepool {
            id plistVal = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"BKTiledScroll"];
            if ([plistVal respondsToSelector:@selector(boolValue)] && [plistVal boolValue]) on = 1;
            if (!on) {
                for (NSString *arg in [[NSProcessInfo processInfo] arguments]) {
                    if ([arg isEqualToString:@"--bk-tiled-scroll"]) { on = 1; break; }
                }
            }
        }
    }
    g_tiled_scroll_enabled = on;
    return (uint32_t)on;
}

static BOOL g_tiled_scroll_asked;
/// For the layer that draws lists in tiles. An app without it never asks.
uint32_t bk_tiled_scroll_is_enabled(void) {
    g_tiled_scroll_asked = YES;
    return bk_tiled_scroll_wanted();
}
BOOL bk_tiled_scroll_is_ignored(void) { return bk_tiled_scroll_wanted() && !g_tiled_scroll_asked; }

void bk_tiled_scroll_set_enabled(uint32_t enabled) {
    g_tiled_scroll_enabled = (enabled != 0u) ? 1 : 0;
}

static inline uint64_t bk_tile_key(int32_t tx, int32_t ty) {
    return (((uint64_t)(uint32_t)tx) << 32) | (uint64_t)(uint32_t)ty;
}

@interface BKTileSurfacePair : NSObject
@property (nonatomic, assign) IOSurfaceRef surface;
@property (nonatomic, strong) id<MTLTexture> texture;
@property (nonatomic, assign) uint32_t widthPx;
@property (nonatomic, assign) uint32_t heightPx;
@property (nonatomic, assign) uint64_t bytes;
@end

@implementation BKTileSurfacePair
- (void)dealloc {
    _texture = nil;
    if (_surface) {
        CFRelease(_surface);
        _surface = NULL;
    }
}
@end

@interface BKTileSlotEntry : NSObject
@property (nonatomic, assign) int32_t tx;
@property (nonatomic, assign) int32_t ty;
@property (nonatomic, assign) uint64_t contentGen;
@property (nonatomic, assign) BOOL dirty;
@property (nonatomic, assign) BOOL committed;
@property (nonatomic, assign) BOOL inFlight;
@property (nonatomic, strong) id<MTLCommandBuffer> inFlightCmdBuf;
@property (nonatomic, strong) BKTileSurfacePair *backing;
@property (nonatomic, strong) CALayer *layer;
@property (nonatomic, assign) uint64_t lastTouchedSeq;
@end

@implementation BKTileSlotEntry
@end

static NSDictionary<NSString *, id<CAAction>> *bk_tile_no_actions(void) {
    static NSDictionary<NSString *, id<CAAction>> *dict = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNull *n = [NSNull null];
        dict = @{
            @"contents": n, @"bounds": n, @"position": n, @"frame": n,
            @"hidden": n, @"opacity": n, @"zPosition": n, @"contentsScale": n,
            @"sublayers": n, @"onOrderIn": n, @"onOrderOut": n,
        };
    });
    return dict;
}

static BKTileSurfacePair *bk_create_tile_surface(id<MTLDevice> device, uint32_t wPx, uint32_t hPx) {
    if (!device || wPx == 0u || hPx == 0u) return nil;
    size_t bpr = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, (size_t)wPx * 4u);
    if (bpr == 0u) bpr = ((size_t)wPx * 4u + 63u) & ~((size_t)63u);
    NSDictionary *props = @{
        (__bridge NSString *)kIOSurfaceWidth: @(wPx),
        (__bridge NSString *)kIOSurfaceHeight: @(hPx),
        (__bridge NSString *)kIOSurfaceBytesPerElement: @4,
        (__bridge NSString *)kIOSurfaceBytesPerRow: @(bpr),
        (__bridge NSString *)kIOSurfacePixelFormat: @((uint32_t)kCVPixelFormatType_32BGRA),
    };
    IOSurfaceRef surf = IOSurfaceCreate((__bridge CFDictionaryRef)props);
    if (!surf) return nil;
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CFTypeRef plist = srgb ? CGColorSpaceCopyPropertyList(srgb) : NULL;
    if (plist) {
        IOSurfaceSetValue(surf, kIOSurfaceColorSpace, plist);
        CFRelease(plist);
    }
    if (srgb) CGColorSpaceRelease(srgb);

    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:wPx
                                                                                 height:hPx
                                                                              mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> tex = [device newTextureWithDescriptor:td iosurface:surf plane:0];
    if (!tex) {
        CFRelease(surf);
        return nil;
    }
    BKTileSurfacePair *pair = [[BKTileSurfacePair alloc] init];
    pair.surface = surf;
    pair.texture = tex;
    pair.widthPx = wPx;
    pair.heightPx = hPx;
    pair.bytes = (uint64_t)bpr * (uint64_t)hPx;
    return pair;
}

static uint32_t bk_encode_tile_to_texture(
    BkMetalEngine *eng,
    id<MTLCommandBuffer> cmdBuf,
    id<MTLTexture> dstTex,
    id<MTLBuffer> stageBuf,
    size_t *stageOff,
    const BkFrameHeader *hdr,
    const BkUIInstance *ui, size_t ui_count,
    const BkCardInstance *cards, size_t card_count,
    const BkGlyphInstance *glyphs, size_t glyph_count
) {
    uint32_t pxW = (uint32_t)dstTex.width;
    uint32_t pxH = (uint32_t)dstTex.height;
    uint8_t *basePtr = (uint8_t *)stageBuf.contents;

    size_t uiBase = (*stageOff + 255u) & ~(size_t)255u;
    size_t uiBytes = ui_count * sizeof(BkUIInstance);
    if (ui_count > 0 && ui) {
        memcpy(basePtr + uiBase, ui, uiBytes);
    }
    size_t cardBase = (uiBase + uiBytes + 255u) & ~(size_t)255u;
    size_t cardBytes = card_count * sizeof(BkCardInstance);
    if (card_count > 0 && cards) {
        memcpy(basePtr + cardBase, cards, cardBytes);
    }
    size_t glyphBase = (cardBase + cardBytes + 255u) & ~(size_t)255u;
    size_t glyphBytes = glyph_count * sizeof(BkGlyphInstance);
    BkGlyphInstance *dstG = NULL;
    if (glyph_count > 0 && glyphs) {
        dstG = (BkGlyphInstance *)(basePtr + glyphBase);
        bk_pack_glyphs(&eng->atlas, hdr, BK_LAYER_COUNT, glyphs, dstG);
    }
    *stageOff = (glyphBase + glyphBytes + 255u) & ~(size_t)255u;

    BkUIFrameUniforms frameU;
    memset(&frameU, 0, sizeof(frameU));
    frameU.resolution = (BkVec2){ (float)pxW, (float)pxH };
    frameU.uvScale = (BkVec2){ 1.0f, 1.0f };
    frameU.aux = (BkVec4){ 5.0f - hdr->era_progress, hdr->is_light_mode, hdr->backing_scale, hdr->era_timeline };

    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = dstTex;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    BOOL opaqueClear = ((hdr->flags & BK_FRAME_DRAW_BACKDROP) != 0u) && (hdr->backdrop.base_color.w >= 0.999f);
    rp.colorAttachments[0].clearColor = opaqueClear
        ? MTLClearColorMake((double)hdr->backdrop.base_color.x,
                            (double)hdr->backdrop.base_color.y,
                            (double)hdr->backdrop.base_color.z,
                            1.0)
        : MTLClearColorMake(0.0, 0.0, 0.0, 0.0);

    id<MTLRenderCommandEncoder> enc = [cmdBuf renderCommandEncoderWithDescriptor:rp];
    [enc setViewport:(MTLViewport){ 0, 0, (double)pxW, (double)pxH, 0.0, 1.0 }];

    uint32_t drawCalls = 0u;
    for (int l = 0; l < BK_LAYER_COUNT; l++) {
        uint32_t uiOff = hdr->ui_layer_offset[l];
        uint32_t uiCnt = hdr->ui_layer_count[l];
        if (uiCnt > 0 && ui_count > 0 && bk_pso(BK_PSO_UI)) {
            [enc setRenderPipelineState:bk_pso(BK_PSO_UI)];
            [enc setVertexBuffer:stageBuf offset:uiBase + (NSUInteger)uiOff * sizeof(BkUIInstance) atIndex:0];
            [enc setVertexBytes:&frameU length:sizeof(frameU) atIndex:1];
            [enc setFragmentBytes:&hdr->liquid_field length:sizeof(BkLiquidFieldUniforms) atIndex:0];
            [enc setFragmentTexture:eng->dummyTex1x1 atIndex:0];
            [enc setFragmentTexture:eng->dummyTex1x1 atIndex:1];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:uiCnt];
            drawCalls++;
        }
        uint32_t cardOff = hdr->card_layer_offset[l];
        uint32_t cardCnt = hdr->card_layer_count[l];
        if (cardCnt > 0 && card_count > 0 && cards && bk_pso(BK_PSO_CARD)) {
            [enc setRenderPipelineState:bk_pso(BK_PSO_CARD)];
            [enc setVertexBytes:&frameU length:sizeof(frameU) atIndex:1];
            uint32_t cursor = 0;
            while (cursor < cardCnt) {
                const BkCardInstance *first = &cards[cardOff + cursor];
                uint32_t mode = (first->params2.x > 1.5f && first->params2.x < 2.5f) ? 2u :
                                (first->params2.x > 0.5f && first->params2.x < 1.5f) ? 1u : 0u;
                uint32_t bindId = (mode > 0u) ? (uint32_t)lroundf(first->params2.z) : 0u;
                uint32_t run = 1;
                while (cursor + run < cardCnt) {
                    const BkCardInstance *next = &cards[cardOff + cursor + run];
                    uint32_t nMode = (next->params2.x > 1.5f && next->params2.x < 2.5f) ? 2u :
                                     (next->params2.x > 0.5f && next->params2.x < 1.5f) ? 1u : 0u;
                    uint32_t nId = (nMode > 0u) ? (uint32_t)lroundf(next->params2.z) : 0u;
                    if (nMode != mode || nId != bindId) break;
                    run++;
                }
                id<MTLTexture> t0 = eng->dummyTex1x1;
                if (mode == 1u && bindId > 0u && bindId <= BK_MAX_TEXTURES && eng->textures[bindId - 1u]) {
                    t0 = eng->textures[bindId - 1u];
                }
                [enc setVertexBuffer:stageBuf offset:cardBase + (NSUInteger)(cardOff + cursor) * sizeof(BkCardInstance) atIndex:0];
                [enc setFragmentTexture:t0 atIndex:0];
                [enc setFragmentTexture:eng->dummyTex1x1 atIndex:1];
                [enc setFragmentTexture:eng->dummyTex1x1 atIndex:2];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:run];
                drawCalls++;
                cursor += run;
            }
        }
        uint32_t gOff = hdr->glyph_layer_offset[l];
        uint32_t gCnt = hdr->glyph_layer_count[l];
        if (gCnt > 0 && dstG) {
            uint32_t cursor = 0;
            while (cursor < gCnt) {
                const BkGlyphInstance *first = &dstG[gOff + cursor];
                int vib = (int)lroundf(first->flags.z);
                int page = (int)lroundf(first->flags.w);
                uint32_t run = 1;
                while (cursor + run < gCnt) {
                    const BkGlyphInstance *next = &dstG[gOff + cursor + run];
                    if ((int)lroundf(next->flags.z) != vib || (int)lroundf(next->flags.w) != page ||
                        next->flags.x != first->flags.x || next->flags.y != first->flags.y) break;
                    run++;
                }
                BkPso pso = (vib == 1) ? BK_PSO_GLYPH_LIGHTER : (vib == 2) ? BK_PSO_GLYPH_DARKER : BK_PSO_GLYPH;
                int age = (int)lroundf(page == 1 ? first->flags.x : first->flags.y) - 1; // see bk_pack_glyphs
                id<MTLTexture> tex = bk_atlas_tex(&eng->atlas, page, age);
                if (!tex) tex = eng->dummyTex1x1;
                [enc setRenderPipelineState:bk_pso(pso)];
                [enc setVertexBuffer:stageBuf offset:glyphBase + (NSUInteger)(gOff + cursor) * sizeof(BkGlyphInstance) atIndex:0];
                [enc setVertexBytes:&frameU length:sizeof(frameU) atIndex:1];
                [enc setFragmentTexture:tex atIndex:0];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:run];
                drawCalls++;
                cursor += run;
            }
        }
    }
    [enc endEncoding];
    return drawCalls;
}

@implementation BKTiledScrollPool {
    __weak CALayer *_containerLayer;
    NSMutableDictionary<NSNumber *, BKTileSlotEntry *> *_active;
    NSMutableArray<BKTileSurfacePair *> *_freePool;
    NSMutableArray<id<MTLBuffer>> *_stagePool;
    id<MTLBuffer> _batchStageBuf;
    size_t _batchStageOff;
    uint64_t _lastContentGen;
    uint64_t _passSeq;
    CGFloat _scale;
    uint32_t _tileWPx;
    uint32_t _tileHPx;
    float _tileWPt;
    float _tileHPt;
    int32_t _visTx0, _visTx1, _visTy0, _visTy1;
    int32_t _keepTx0, _keepTx1, _keepTy0, _keepTy1;
    int32_t _lookaheadX, _lookaheadY;
    BOOL _hasPassBounds;
    uint32_t _lastFlags;
    id<MTLCommandBuffer> _batchCmdBuf;
    double _batchStartTime;
    uint32_t _batchTileCount;
    BOOL _batchHasVisible;
    uint64_t _poolGen;
    NSMutableArray<BKTileSlotEntry *> *_batchPendingEntries;
    NSMutableArray<BKTileSurfacePair *> *_batchPendingBackings;
    NSMutableArray<BKTileSurfacePair *> *_batchOldBackings;
}

- (instancetype)initWithContainerLayer:(CALayer *)containerLayer {
    self = [super init];
    if (!self) return nil;
    _containerLayer = containerLayer;
    _active = [NSMutableDictionary dictionaryWithCapacity:16];
    _freePool = [NSMutableArray arrayWithCapacity:4];
    _stagePool = [NSMutableArray arrayWithCapacity:3];
    _batchPendingEntries = [NSMutableArray arrayWithCapacity:8];
    _batchPendingBackings = [NSMutableArray arrayWithCapacity:8];
    _batchOldBackings = [NSMutableArray arrayWithCapacity:8];
    _scale = 2.0;
    _tileHPt = 128.0f;
    return self;
}

- (void)setContainerLayer:(CALayer *)containerLayer {
    if (_containerLayer == containerLayer) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (BKTileSlotEntry *e in _active.allValues) {
        if (e.layer) {
            [e.layer removeFromSuperlayer];
            if (containerLayer && e.committed && e.backing) {
                [containerLayer addSublayer:e.layer];
            }
        }
    }
    [CATransaction commit];
    _containerLayer = containerLayer;
}

- (uint64_t)lastContentGen { return _lastContentGen; }
- (float)tileWidthPt { return _tileWPt; }
- (float)tileHeightPt { return _tileHPt; }
- (uint32_t)activeTileCount { return (uint32_t)_active.count; }

- (uint64_t)surfaceBytesTotal {
    uint64_t total = 0u;
    for (BKTileSlotEntry *e in _active.allValues) {
        if (e.backing) total += e.backing.bytes;
    }
    for (BKTileSurfacePair *p in _freePool) {
        total += p.bytes;
    }
    return total;
}

- (void)computeBoundsForVisibleRect:(CGRect)visRect
                        contentSize:(CGSize)contentSize
                               velX:(float)velX
                               velY:(float)velY
                            outVis0:(int32_t *)outVisX0 outVis1:(int32_t *)outVisX1
                           outVisY0:(int32_t *)outVisY0 outVisY1:(int32_t *)outVisY1
                           outNeed0:(int32_t *)outNeedX0 outNeed1:(int32_t *)outNeedX1
                          outNeedY0:(int32_t *)outNeedY0 outNeedY1:(int32_t *)outNeedY1
                          outKeepX0:(int32_t *)outKeepX0 outKeepX1:(int32_t *)outKeepX1
                          outKeepY0:(int32_t *)outKeepY0 outKeepY1:(int32_t *)outKeepY1 {
    double tw = (_tileWPt > 1.0f) ? (double)_tileWPt : fmax(1.0, (double)visRect.size.width);
    double th = (_tileHPt > 1.0f) ? (double)_tileHPt : 256.0;
    double cw = fmax(tw, fmax((double)contentSize.width, (double)visRect.size.width));
    double ch = fmax(th, fmax((double)contentSize.height, (double)visRect.size.height));
    int32_t maxTx = (int32_t)floor(fmax(0.0, cw - 0.01) / tw);
    int32_t maxTy = (int32_t)floor(fmax(0.0, ch - 0.01) / th);

    double vx0 = fmax(0.0, (double)CGRectGetMinX(visRect));
    double vx1 = fmax(vx0 + 1.0, (double)CGRectGetMaxX(visRect));
    double vy0 = fmax(0.0, (double)CGRectGetMinY(visRect));
    double vy1 = fmax(vy0 + 1.0, (double)CGRectGetMaxY(visRect));

    int32_t vtx0 = (int32_t)floor(vx0 / tw);
    int32_t vtx1 = (int32_t)floor(fmax(0.0, vx1 - 0.01) / tw);
    int32_t vty0 = (int32_t)floor(vy0 / th);
    int32_t vty1 = (int32_t)floor(fmax(0.0, vy1 - 0.01) / th);
    if (vtx0 < 0) vtx0 = 0;
    if (vtx1 > maxTx) vtx1 = maxTx;
    if (vtx1 < vtx0) vtx1 = vtx0;
    if (vty0 < 0) vty0 = 0;
    if (vty1 > maxTy) vty1 = maxTy;
    if (vty1 < vty0) vty1 = vty0;

    // Directional-only velocity-proportional lookahead with hysteresis so velocity jitter around
    // thresholds never repeatedly evicts & redraws lookahead tiles (enter ±1 at ±80 pt/s, exit to 0
    // at ±15 pt/s; enter ±2 at ±3000 pt/s, downgrade to ±1 at ±1800 pt/s).
    if (velY >= 3000.0f) {
        _lookaheadY = 2;
    } else if (velY <= -3000.0f) {
        _lookaheadY = -2;
    } else if (_lookaheadY >= 2) {
        if (velY < 1800.0f) _lookaheadY = (velY >= 15.0f) ? 1 : ((velY <= -80.0f) ? -1 : 0);
    } else if (_lookaheadY <= -2) {
        if (velY > -1800.0f) _lookaheadY = (velY <= -15.0f) ? -1 : ((velY >= 80.0f) ? 1 : 0);
    } else if (_lookaheadY == 1) {
        if (velY <= -80.0f) _lookaheadY = -1;
        else if (velY < 15.0f) _lookaheadY = 0;
    } else if (_lookaheadY == -1) {
        if (velY >= 80.0f) _lookaheadY = 1;
        else if (velY > -15.0f) _lookaheadY = 0;
    } else {
        if (velY >= 80.0f) _lookaheadY = 1;
        else if (velY <= -80.0f) _lookaheadY = -1;
    }

    if (velX >= 80.0f) _lookaheadX = 1;
    else if (velX <= -80.0f) _lookaheadX = -1;
    else if (_lookaheadX == 1 && velX < 15.0f) _lookaheadX = 0;
    else if (_lookaheadX == -1 && velX > -15.0f) _lookaheadX = 0;

    int32_t extraDown = (_lookaheadY > 0) ? _lookaheadY : 0;
    int32_t extraUp   = (_lookaheadY < 0) ? -_lookaheadY : 0;
    int32_t extraR    = (_lookaheadX > 0) ? _lookaheadX : 0;
    int32_t extraL    = (_lookaheadX < 0) ? -_lookaheadX : 0;

    int32_t ntx0 = vtx0 - (maxTx > 0 ? extraL : 0);
    int32_t ntx1 = vtx1 + (maxTx > 0 ? extraR : 0);
    int32_t nty0 = vty0 - extraUp;
    int32_t nty1 = vty1 + extraDown;
    if (ntx0 < 0) ntx0 = 0;
    if (ntx1 > maxTx) ntx1 = maxTx;
    if (nty0 < 0) nty0 = 0;
    if (nty1 > maxTy) nty1 = maxTy;

    // Separate keep band from need band by 1 tile during active scroll so velocity fluctuations
    // never evict & redraw already-filled adjacent tiles; trimIdleForVisibleRect trims back to
    // exact visible tiles as soon as scrolling settles.
    int32_t ktx0 = (maxTx > 0 && ntx0 > 0) ? (ntx0 - 1) : ntx0;
    int32_t ktx1 = (maxTx > 0 && ntx1 < maxTx) ? (ntx1 + 1) : ntx1;
    int32_t kty0 = (nty0 > 0) ? (nty0 - 1) : nty0;
    int32_t kty1 = (nty1 < maxTy) ? (nty1 + 1) : nty1;

    *outVisX0 = vtx0; *outVisX1 = vtx1; *outVisY0 = vty0; *outVisY1 = vty1;
    *outNeedX0 = ntx0; *outNeedX1 = ntx1; *outNeedY0 = nty0; *outNeedY1 = nty1;
    *outKeepX0 = ktx0; *outKeepX1 = ktx1; *outKeepY0 = kty0; *outKeepY1 = kty1;
}

- (uint32_t)checkNeedsFillForVisibleRect:(CGRect)visRect
                             contentSize:(CGSize)contentSize
                                   scale:(CGFloat)scale
                                    velX:(float)velX
                                    velY:(float)velY
                              outDirtyY0:(float *)outDirtyY0
                              outDirtyY1:(float *)outDirtyY1 {
    if (outDirtyY0) *outDirtyY0 = 0.0f;
    if (outDirtyY1) *outDirtyY1 = 0.0f;
    if (_tileWPt < 1.0f || _tileHPt < 1.0f || fabs(scale - _scale) > 0.01) return 3u;
    int32_t vtx0, vtx1, vty0, vty1, ntx0, ntx1, nty0, nty1, ktx0, ktx1, kty0, kty1;
    [self computeBoundsForVisibleRect:visRect contentSize:contentSize velX:velX velY:velY
                              outVis0:&vtx0 outVis1:&vtx1 outVisY0:&vty0 outVisY1:&vty1
                             outNeed0:&ntx0 outNeed1:&ntx1 outNeedY0:&nty0 outNeedY1:&nty1
                            outKeepX0:&ktx0 outKeepX1:&ktx1 outKeepY0:&kty0 outKeepY1:&kty1];
    uint32_t result = 0u;
    int32_t minDirtyTy = INT32_MAX;
    int32_t maxDirtyTy = INT32_MIN;
    int32_t minVisTy = INT32_MAX;
    int32_t maxVisTy = INT32_MIN;
    for (int32_t ty = nty0; ty <= nty1; ty++) {
        for (int32_t tx = ntx0; tx <= ntx1; tx++) {
            BKTileSlotEntry *e = _active[@(bk_tile_key(tx, ty))];
            BOOL isVis = (tx >= vtx0 && tx <= vtx1 && ty >= vty0 && ty <= vty1);
            if (e && e.inFlight && !e.dirty && e.contentGen == _lastContentGen) {
                if (isVis) {
                    // An async prefetch tile just became visible before its GPU callback ran:
                    // wait on its in-flight command buffer right now so it mounts synchronously with 0 blank frames!
                    if (e.inFlightCmdBuf) {
                        [e.inFlightCmdBuf waitUntilCompleted];
                        e.inFlightCmdBuf = nil;
                    }
                    e.inFlight = NO;
                    e.committed = YES;
                    if (e.layer && e.backing) {
                        [CATransaction begin];
                        [CATransaction setDisableActions:YES];
                        e.layer.contentsScale = _scale;
                        e.layer.frame = CGRectMake((double)e.tx * (double)_tileWPt,
                                                   (double)e.ty * (double)_tileHPt,
                                                   (double)_tileWPt,
                                                   (double)_tileHPt);
                        e.layer.contents = (__bridge id)e.backing.surface;
                        e.layer.hidden = NO;
                        if (e.layer.superlayer != _containerLayer) [_containerLayer addSublayer:e.layer];
                        [CATransaction commit];
                    }
                }
                continue;
            }
            if (!e || e.dirty || !e.committed || e.contentGen != _lastContentGen) {
                result |= 1u;
                if (ty < minDirtyTy) minDirtyTy = ty;
                if (ty > maxDirtyTy) maxDirtyTy = ty;
                if (isVis) {
                    result |= 2u;
                    if (ty < minVisTy) minVisTy = ty;
                    if (ty > maxVisTy) maxVisTy = ty;
                }
            }
        }
    }
    if (_spreadsPrefetch && result != 0u) {
        // Ask for the rows of those tiles only that beginPass will ask for
        if ((result & 2u) != 0u) {
            minDirtyTy = minVisTy;
            maxDirtyTy = maxVisTy;
        } else if (minDirtyTy > vty1) {
            maxDirtyTy = minDirtyTy;
        } else if (maxDirtyTy < vty0) {
            minDirtyTy = maxDirtyTy;
        }
    }
    if (result != 0u && minDirtyTy <= maxDirtyTy) {
        if (outDirtyY0) *outDirtyY0 = (float)((double)minDirtyTy * (double)_tileHPt);
        if (outDirtyY1) *outDirtyY1 = (float)((double)(maxDirtyTy + 1) * (double)_tileHPt);
    }
    return result;
}

- (void)releaseBacking:(BKTileSurfacePair *)pair {
    if (!pair) return;
    if (pair.widthPx == _tileWPx && pair.heightPx == _tileHPx && _freePool.count < 2) {
        if (pair.surface && !IOSurfaceIsInUse(pair.surface)) {
            (void)IOSurfaceSetPurgeable(pair.surface, kIOSurfacePurgeableVolatile, NULL);
        }
        [_freePool addObject:pair];
    }
    // Otherwise ARC releases pair & CFRelease(surface) immediately (no stale-size leak!).
}

- (void)pruneOutsideKeepBand {
    if (!_hasPassBounds || _active.count == 0) return;
    NSMutableArray<NSNumber *> *evict = nil;
    for (NSNumber *k in _active) {
        BKTileSlotEntry *e = _active[k];
        if (e.inFlight) continue;
        if (e.tx < _keepTx0 || e.tx > _keepTx1 || e.ty < _keepTy0 || e.ty > _keepTy1) {
            if (!evict) evict = [NSMutableArray array];
            [evict addObject:k];
        }
    }
    if (evict.count > 0) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        for (NSNumber *k in evict) {
            BKTileSlotEntry *e = _active[k];
            if (e.layer) {
                e.layer.contents = nil;
                [e.layer removeFromSuperlayer];
            }
            if (e.backing) [self releaseBacking:e.backing];
            [_active removeObjectForKey:k];
        }
        [CATransaction commit];
    }
}

- (BKTileSurfacePair *)acquireFreeSurfaceOnDevice:(id<MTLDevice>)device {
    for (NSUInteger i = 0; i < _freePool.count; ) {
        BKTileSurfacePair *p = _freePool[i];
        if (p.widthPx != _tileWPx || p.heightPx != _tileHPx || !p.surface) {
            [_freePool removeObjectAtIndex:i];
            continue;
        }
        if (!IOSurfaceIsInUse(p.surface)) {
            [_freePool removeObjectAtIndex:i];
            uint32_t oldState = 0u;
            kern_return_t kr = IOSurfaceSetPurgeable(p.surface, kIOSurfacePurgeableNonVolatile, &oldState);
            if (kr == KERN_SUCCESS && oldState != kIOSurfacePurgeableEmpty) {
                return p;
            }
            // Surface was purged by OS under memory pressure -> fall through to allocate fresh
            continue;
        }
        i++;
    }
    return bk_create_tile_surface(device, _tileWPx, _tileHPx);
}

- (uint32_t)beginPassForVisibleRect:(CGRect)visRect
                        contentSize:(CGSize)contentSize
                              scale:(CGFloat)scale
                               velX:(float)velX
                               velY:(float)velY
                         contentGen:(uint64_t)contentGen
                           tileWPt:(float)tileWPt
                           tileHPt:(float)tileHPt
                             flags:(uint32_t)flags
                           outReqs:(BkScrollTileRequest *)outReqs
                           maxReqs:(uint32_t)maxReqs {
    CGFloat effScale = (scale >= 1.0) ? scale : 2.0;
    float reqW = (tileWPt >= 16.0f) ? tileWPt : fmaxf(16.0f, (float)visRect.size.width);
    float reqH = (tileHPt >= 32.0f) ? tileHPt : 256.0f;
    uint32_t newWPx = (uint32_t)fmax(1.0, llround((double)reqW * effScale));
    uint32_t newHPx = (uint32_t)fmax(1.0, llround((double)reqH * effScale));
    float exactWPt = (float)((double)newWPx / effScale);
    float exactHPt = (float)((double)newHPx / effScale);

    BOOL geomChanged = (newWPx != _tileWPx || newHPx != _tileHPx || fabs(effScale - _scale) > 0.01);
    BOOL genChanged  = (contentGen != _lastContentGen) || (flags != _lastFlags);

    if (geomChanged) {
        [self clearAll];
        _scale = effScale;
        _tileWPx = newWPx;
        _tileHPx = newHPx;
        _tileWPt = exactWPt;
        _tileHPt = exactHPt;
    } else if (genChanged) {
        for (BKTileSlotEntry *e in _active.allValues) {
            e.dirty = YES;
        }
    }
    _lastContentGen = contentGen;
    _lastFlags = flags;
    _passSeq++;

    int32_t vtx0, vtx1, vty0, vty1, ntx0, ntx1, nty0, nty1, ktx0, ktx1, kty0, kty1;
    [self computeBoundsForVisibleRect:visRect contentSize:contentSize velX:velX velY:velY
                              outVis0:&vtx0 outVis1:&vtx1 outVisY0:&vty0 outVisY1:&vty1
                             outNeed0:&ntx0 outNeed1:&ntx1 outNeedY0:&nty0 outNeedY1:&nty1
                            outKeepX0:&ktx0 outKeepX1:&ktx1 outKeepY0:&kty0 outKeepY1:&kty1];
    _visTx0 = vtx0; _visTx1 = vtx1; _visTy0 = vty0; _visTy1 = vty1;
    _keepTx0 = ktx0; _keepTx1 = ktx1; _keepTy0 = kty0; _keepTy1 = kty1;
    _hasPassBounds = YES;
    _batchHasVisible = NO;

    // Prune off-band tiles FIRST so their IOSurfaces return to _freePool BEFORE commitTileWithEngine runs!
    // Result: 100% IOSurface recycling during scroll (0 IOSurfaceCreate / 0 newTextureWithDescriptor traps!).
    [self pruneOutsideKeepBand];

    if (!outReqs || maxReqs == 0u) return 0u;
    uint32_t written = 0u;

    // Pass 1: ALL missing/dirty VISIBLE tiles first (so neighboring tiles update atomically in 1 frame!)
    for (int32_t ty = vty0; ty <= vty1 && written < maxReqs; ty++) {
        for (int32_t tx = vtx0; tx <= vtx1 && written < maxReqs; tx++) {
            BKTileSlotEntry *e = _active[@(bk_tile_key(tx, ty))];
            if (!e || e.dirty || (!e.committed && !e.inFlight) || e.contentGen != contentGen) {
                BkScrollTileRequest *r = &outReqs[written++];
                r->tile_x = tx;
                r->tile_y = ty;
                r->origin_x_pt = (float)((double)tx * (double)_tileWPt);
                r->origin_y_pt = (float)((double)ty * (double)_tileHPt);
                r->width_pt = _tileWPt;
                r->height_pt = _tileHPt;
                r->flags = BK_TILE_REQ_VISIBLE;
                r->pad = 0u;
                _batchHasVisible = YES;
            } else {
                e.lastTouchedSeq = _passSeq;
            }
        }
    }

    // Pass 2: Missing/dirty PREFETCH tiles, the nearest first
    uint32_t visibleWritten = written;
    if (_spreadsPrefetch && visibleWritten > 0u) return written;
    BOOL upwards = nty0 < vty0;
    for (int32_t k = 0; k <= nty1 - nty0 && written < maxReqs; k++) {
        if (_spreadsPrefetch && written > 0u) break;
        int32_t ty = upwards ? nty1 - k : nty0 + k;
        for (int32_t tx = ntx0; tx <= ntx1 && written < maxReqs; tx++) {
            if (tx >= vtx0 && tx <= vtx1 && ty >= vty0 && ty <= vty1) continue;
            BKTileSlotEntry *e = _active[@(bk_tile_key(tx, ty))];
            if (!e || e.dirty || (!e.committed && !e.inFlight) || e.contentGen != contentGen) {
                BkScrollTileRequest *r = &outReqs[written++];
                r->tile_x = tx;
                r->tile_y = ty;
                r->origin_x_pt = (float)((double)tx * (double)_tileWPt);
                r->origin_y_pt = (float)((double)ty * (double)_tileHPt);
                r->width_pt = _tileWPt;
                r->height_pt = _tileHPt;
                r->flags = BK_TILE_REQ_PREFETCH;
                r->pad = 0u;
            } else {
                e.lastTouchedSeq = _passSeq;
            }
        }
    }
    return written;
}

- (uint32_t)commitTileWithEngine:(BkMetalEngine *)eng
                           tileX:(int32_t)tileX
                           tileY:(int32_t)tileY
                      contentGen:(uint64_t)contentGen
                          header:(const BkFrameHeader *)hdr
                              ui:(const BkUIInstance *)ui uiCount:(size_t)uiCount
                           cards:(const BkCardInstance *)cards cardCount:(size_t)cardCount
                          glyphs:(const BkGlyphInstance *)glyphs glyphCount:(size_t)glyphCount
                         cutouts:(const BkCutoutUniforms *)cutouts cutoutCount:(size_t)cutoutCount {
    if (!eng || !hdr || !_containerLayer || _tileWPx == 0u || _tileHPx == 0u) return 0u;
    if (bk_engine_is_hidden(eng)) return 0u; // asked for again when the window shows
    if (eng->isVolatile) bk_metal_set_volatile(eng, NO);

    @autoreleasepool {
        BKTileSurfacePair *dst = [self acquireFreeSurfaceOnDevice:eng->device];
        if (!dst || !dst.texture) return 0u;

        size_t needBytes = uiCount * sizeof(BkUIInstance)
                         + cardCount * sizeof(BkCardInstance)
                         + glyphCount * sizeof(BkGlyphInstance)
                         + 1024u;
        if (_batchStageBuf && (_batchStageOff + needBytes > _batchStageBuf.length)) {
            [self flushBatch];
        }

        BOOL tileIsVisible = (_hasPassBounds && tileX >= _visTx0 && tileX <= _visTx1 &&
                              tileY >= _visTy0 && tileY <= _visTy1);
        if (tileIsVisible) {
            _batchHasVisible = YES;
        }

        // Batch all tiles in this pass into ONE single MTLCommandBuffer + ONE dedicated staging buffer!
        if (!_batchCmdBuf) {
            _batchCmdBuf = [eng->queue commandBuffer];
            _batchStartTime = CACurrentMediaTime();
            _batchTileCount = 0u;
            if (!_batchCmdBuf) {
                [self releaseBacking:dst];
                return 0u;
            }
        }
        if (!_batchStageBuf) {
            size_t wantBytes = needBytes > 262144u ? ((needBytes + 65535u) & ~(size_t)65535u) : 262144u;
            for (NSUInteger i = 0; i < _stagePool.count; i++) {
                id<MTLBuffer> b = _stagePool[i];
                if (b.length >= wantBytes) {
                    _batchStageBuf = b;
                    [_stagePool removeObjectAtIndex:i];
                    break;
                }
            }
            if (!_batchStageBuf) {
                _batchStageBuf = [eng->device newBufferWithLength:wantBytes options:MTLResourceStorageModeShared];
            }
            _batchStageOff = 0u;
            if (!_batchStageBuf) {
                [self releaseBacking:dst];
                return 0u;
            }
        }

        BkFrameHeader tileHdr = *hdr;
        tileHdr.width_pt = _tileWPt;
        tileHdr.height_pt = _tileHPt;
        tileHdr.backing_scale = (float)_scale;
        (void)cutouts;
        (void)cutoutCount;

        (void)bk_encode_tile_to_texture(
            eng, _batchCmdBuf, dst.texture, _batchStageBuf, &_batchStageOff, &tileHdr,
            ui, uiCount, cards, cardCount, glyphs, glyphCount
        );
        _batchTileCount++;

        NSNumber *key = @(bk_tile_key(tileX, tileY));
        BKTileSlotEntry *entry = _active[key];
        BKTileSurfacePair *oldBacking = nil;
        if (!entry) {
            entry = [[BKTileSlotEntry alloc] init];
            entry.tx = tileX;
            entry.ty = tileY;
            CALayer *layer = [CALayer layer];
            layer.contentsGravity = kCAGravityTopLeft;
            layer.magnificationFilter = kCAFilterNearest;
            layer.minificationFilter = kCAFilterNearest;
            layer.actions = bk_tile_no_actions();
            layer.opaque = ((_lastFlags & BK_TILE_BEGIN_OPAQUE_BG) != 0u);
            entry.layer = layer;
            _active[key] = entry;
        } else {
            oldBacking = entry.backing;
            if (entry.layer) {
                entry.layer.opaque = ((_lastFlags & BK_TILE_BEGIN_OPAQUE_BG) != 0u);
            }
        }

        entry.backing = dst;
        entry.contentGen = contentGen;
        entry.dirty = NO;
        entry.committed = _batchHasVisible;
        entry.inFlight = !_batchHasVisible;
        entry.inFlightCmdBuf = _batchHasVisible ? nil : _batchCmdBuf;
        entry.lastTouchedSeq = _passSeq;

        [_batchPendingEntries addObject:entry];
        [_batchPendingBackings addObject:dst];
        if (oldBacking && oldBacking != dst) {
            [_batchOldBackings addObject:oldBacking];
        }
    }
    return 1u;
}

- (void)flushBatch {
    if (!_batchCmdBuf) return;
    id<MTLCommandBuffer> cb = _batchCmdBuf;
    id<MTLBuffer> stageBuf = _batchStageBuf;
    _batchCmdBuf = nil;
    _batchStageBuf = nil;
    _batchStageOff = 0u;
    double t0 = _batchStartTime;
    uint32_t nTiles = _batchTileCount;
    BOOL needSyncWait = _batchHasVisible;
    _batchTileCount = 0u;
    _batchHasVisible = NO;

    NSArray<BKTileSlotEntry *> *entries = [_batchPendingEntries copy];
    NSArray<BKTileSurfacePair *> *backings = [_batchPendingBackings copy];
    NSArray<BKTileSurfacePair *> *oldBackings = [_batchOldBackings copy];
    [_batchPendingEntries removeAllObjects];
    [_batchPendingBackings removeAllObjects];
    [_batchOldBackings removeAllObjects];

    uint64_t expectedPoolGen = _poolGen;
    CGFloat capScale = _scale;
    float capW = _tileWPt;
    float capH = _tileHPt;

    void (^applyLayers)(double) = ^(double doneMs) {
        double perTileMs = (nTiles > 0u) ? (doneMs / (double)nTiles) : doneMs;
        for (uint32_t i = 0u; i < nTiles; i++) {
            bk_scroll_log_record_tile_draw(perTileMs);
        }
        if (stageBuf && self->_stagePool.count < 3 && stageBuf.length <= 524288u) {
            [self->_stagePool addObject:stageBuf];
        }
        if (self->_poolGen != expectedPoolGen) return;
        if (entries.count > 0) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            NSUInteger cnt = entries.count;
            for (NSUInteger i = 0; i < cnt; i++) {
                BKTileSlotEntry *entry = entries[i];
                BKTileSurfacePair *dst = backings[i];
                entry.inFlight = NO;
                entry.inFlightCmdBuf = nil;
                NSNumber *k = @(bk_tile_key(entry.tx, entry.ty));
                BOOL stillActive = (self->_active[k] == entry);
                BOOL inKeep = (!self->_hasPassBounds) ||
                              (entry.tx >= self->_keepTx0 && entry.tx <= self->_keepTx1 &&
                               entry.ty >= self->_keepTy0 && entry.ty <= self->_keepTy1);
                if (!stillActive || !inKeep || entry.backing != dst) {
                    if (stillActive && !inKeep) {
                        if (entry.layer) {
                            entry.layer.contents = nil;
                            [entry.layer removeFromSuperlayer];
                        }
                        if (entry.backing == dst) {
                            entry.backing = nil;
                            [self releaseBacking:dst];
                        }
                        [self->_active removeObjectForKey:k];
                    } else if (!stillActive && entry.backing == dst) {
                        entry.backing = nil;
                        [self releaseBacking:dst];
                    }
                    continue;
                }
                entry.committed = YES;
                CGRect f = CGRectMake((double)entry.tx * (double)capW,
                                      (double)entry.ty * (double)capH,
                                      (double)capW,
                                      (double)capH);
                entry.layer.contentsScale = capScale;
                entry.layer.frame = f;
                entry.layer.contents = (__bridge id)dst.surface;
                entry.layer.hidden = NO;
                if (entry.layer.superlayer != self->_containerLayer) {
                    [self->_containerLayer addSublayer:entry.layer];
                }
            }
            [CATransaction commit];
        }
        for (BKTileSurfacePair *oldB in oldBackings) {
            [self releaseBacking:oldB];
        }
    };

    if (needSyncWait) {
        // Visible tile(s) needed right now (launch, resize, state change, instant jump):
        // wait synchronously so GPU finishes before CA commits -> guaranteed 0 blank strips!
        g_probeTotals.gpu_submissions++;
        [cb commit];
        [cb waitUntilCompleted];
        applyLayers((CACurrentMediaTime() - t0) * 1000.0);
    } else {
        // Prefetch-only tile(s) off-screen: ZERO CPU wait! GPU completes asynchronously and
        // mounts layer.contents strictly AFTER GPU completion (0 torn tiles, 0 CPU stall!).
        __weak typeof(self) weakSelf = self;
        [cb addCompletedHandler:^(id<MTLCommandBuffer> completedCb) {
            double doneMs = (completedCb.GPUEndTime > completedCb.GPUStartTime && completedCb.GPUStartTime > 0.0)
                ? (completedCb.GPUEndTime - completedCb.GPUStartTime) * 1000.0
                : ((CACurrentMediaTime() - t0) * 1000.0);
            dispatch_async(dispatch_get_main_queue(), ^{
                BKTiledScrollPool *strong = weakSelf;
                if (!strong || strong->_poolGen != expectedPoolGen) return;
                applyLayers(doneMs);
            });
        }];
        g_probeTotals.gpu_submissions++;
        [cb commit];
    }
}

- (void)invalidateRangeY0:(float)y0 y1:(float)y1 {
    if (_tileHPt < 1.0f || _active.count == 0) return;
    double lo = (double)fminf(y0, y1);
    double hi = (double)fmaxf(y0, y1);
    int32_t ty0 = (int32_t)floor(fmax(0.0, lo) / (double)_tileHPt);
    int32_t ty1 = (int32_t)floor(fmax(0.0, hi - 0.01) / (double)_tileHPt);
    for (BKTileSlotEntry *e in _active.allValues) {
        if (e.ty >= ty0 && e.ty <= ty1) {
            e.dirty = YES;
        }
    }
}

- (void)invalidateAll {
    for (BKTileSlotEntry *e in _active.allValues) {
        e.dirty = YES;
    }
}

- (void)endPass {
    [self flushBatch];
    if (!_hasPassBounds) return;
    uint32_t missingVisible = 0u;
    for (int32_t ty = _visTy0; ty <= _visTy1; ty++) {
        for (int32_t tx = _visTx0; tx <= _visTx1; tx++) {
            BKTileSlotEntry *e = _active[@(bk_tile_key(tx, ty))];
            if (!e || e.dirty || !e.committed || e.contentGen != _lastContentGen) {
                missingVisible++;
            }
        }
    }
    bk_scroll_log_record_tile_miss(missingVisible);
    [self pruneOutsideKeepBand];
    // Mark idle pooled surfaces purgeable-volatile both immediately and after CA commits this transaction
    // so surfaces released by Core Animation 1 frame later drop to 0 bytes in phys_footprint!
    for (BKTileSurfacePair *p in _freePool) {
        if (p.surface && !IOSurfaceIsInUse(p.surface)) {
            (void)IOSurfaceSetPurgeable(p.surface, kIOSurfacePurgeableVolatile, NULL);
        }
    }
    if (_freePool.count > 0) {
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            BKTiledScrollPool *strong = weakSelf;
            if (!strong) return;
            for (BKTileSurfacePair *p in strong->_freePool) {
                if (p.surface && !IOSurfaceIsInUse(p.surface)) {
                    (void)IOSurfaceSetPurgeable(p.surface, kIOSurfacePurgeableVolatile, NULL);
                }
            }
        });
    }
}

- (void)trimIdleForVisibleRect:(CGRect)visRect contentSize:(CGSize)contentSize {
    // Release excess free surfaces & strictly off-screen lookahead tiles when at rest so idle
    // memory stays minimal. Always recompute visible tile bounds from the live offset/contentSize
    // so decelerating onto an already-prefetched tile (with no new beginPass) NEVER evicts a visible tile!
    [_freePool removeAllObjects];
    [_stagePool removeAllObjects];
    _lookaheadX = 0;
    _lookaheadY = 0;
    if (_tileWPt < 1.0f || _tileHPt < 1.0f) return;
    int32_t vtx0, vtx1, vty0, vty1, ntx0, ntx1, nty0, nty1, ktx0, ktx1, kty0, kty1;
    [self computeBoundsForVisibleRect:visRect contentSize:contentSize velX:0.0f velY:0.0f
                              outVis0:&vtx0 outVis1:&vtx1 outVisY0:&vty0 outVisY1:&vty1
                             outNeed0:&ntx0 outNeed1:&ntx1 outNeedY0:&nty0 outNeedY1:&nty1
                            outKeepX0:&ktx0 outKeepX1:&ktx1 outKeepY0:&kty0 outKeepY1:&kty1];
    _visTx0 = vtx0; _visTx1 = vtx1; _visTy0 = vty0; _visTy1 = vty1;
    _keepTx0 = vtx0; _keepTx1 = vtx1; _keepTy0 = vty0; _keepTy1 = vty1;
    _hasPassBounds = YES;
    NSMutableArray<NSNumber *> *evict = nil;
    for (NSNumber *k in _active) {
        BKTileSlotEntry *e = _active[k];
        if (e.inFlight) continue;
        if (e.tx < vtx0 || e.tx > vtx1 || e.ty < vty0 || e.ty > vty1) {
            if (!evict) evict = [NSMutableArray array];
            [evict addObject:k];
        }
    }
    if (evict.count > 0) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        for (NSNumber *k in evict) {
            BKTileSlotEntry *e = _active[k];
            if (e.layer) {
                e.layer.contents = nil;
                [e.layer removeFromSuperlayer];
            }
            [_active removeObjectForKey:k];
        }
        [CATransaction commit];
    }
}

- (void)clearAll {
    _poolGen++;
    _lookaheadX = 0;
    _lookaheadY = 0;
    _hasPassBounds = NO;
    _batchCmdBuf = nil;
    _batchStageBuf = nil;
    _batchStageOff = 0u;
    _batchTileCount = 0u;
    _batchHasVisible = NO;
    [_batchPendingEntries removeAllObjects];
    [_batchPendingBackings removeAllObjects];
    [_batchOldBackings removeAllObjects];
    if (_active.count > 0) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        for (BKTileSlotEntry *e in _active.allValues) {
            if (e.layer) {
                e.layer.contents = nil;
                [e.layer removeFromSuperlayer];
            }
        }
        [CATransaction commit];
        [_active removeAllObjects];
    }
    [_freePool removeAllObjects];
    [_stagePool removeAllObjects];
    _hasPassBounds = NO;
}

- (CGImageRef)copySnapshotCGImageForContentRect:(CGRect)contentRectPt clearBottomPx:(uint32_t)clearBottomPx {
    if (_tileWPt < 1.0f || _tileHPt < 1.0f || _active.count == 0) return NULL;
    if (contentRectPt.size.width < 1.0 || contentRectPt.size.height < 1.0) return NULL;
    double sc = (_scale >= 1.0) ? (double)_scale : 2.0;
    int32_t dstW = (int32_t)llround((double)contentRectPt.size.width * sc);
    int32_t dstH = (int32_t)llround((double)contentRectPt.size.height * sc);
    if (dstW <= 0 || dstH <= 0 || dstW > 8192 || dstH > 4096) return NULL;

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!cs) return NULL;
    size_t dstBpr = (size_t)dstW * 4u;
    uint8_t *dstPixels = (uint8_t *)calloc((size_t)dstH, dstBpr);
    if (!dstPixels) {
        CGColorSpaceRelease(cs);
        return NULL;
    }

    int32_t dstX0 = (int32_t)llround((double)contentRectPt.origin.x * sc);
    int32_t dstY0 = (int32_t)llround((double)contentRectPt.origin.y * sc);
    int32_t tx0 = (int32_t)floor(fmax(0.0, (double)contentRectPt.origin.x) / (double)_tileWPt);
    int32_t tx1 = (int32_t)floor(fmax(0.0, (double)CGRectGetMaxX(contentRectPt) - 0.01) / (double)_tileWPt);
    int32_t ty0 = (int32_t)floor(fmax(0.0, (double)contentRectPt.origin.y) / (double)_tileHPt);
    int32_t ty1 = (int32_t)floor(fmax(0.0, (double)CGRectGetMaxY(contentRectPt) - 0.01) / (double)_tileHPt);

    BOOL copiedAny = NO;
    for (int32_t ty = ty0; ty <= ty1; ty++) {
        for (int32_t tx = tx0; tx <= tx1; tx++) {
            BKTileSlotEntry *e = _active[@(bk_tile_key(tx, ty))];
            if (!e || !e.backing || !e.backing.surface) continue;
            if (e.inFlight && e.inFlightCmdBuf) {
                [e.inFlightCmdBuf waitUntilCompleted];
                e.inFlightCmdBuf = nil;
                e.inFlight = NO;
                e.committed = YES;
            }
            IOSurfaceRef surf = e.backing.surface;
            if (IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL) != KERN_SUCCESS) continue;
            const uint8_t *srcBase = (const uint8_t *)IOSurfaceGetBaseAddress(surf);
            size_t srcBpr = IOSurfaceGetBytesPerRow(surf);
            int32_t srcW = (int32_t)IOSurfaceGetWidth(surf);
            int32_t srcH = (int32_t)IOSurfaceGetHeight(surf);
            int32_t tilePxX0 = tx * (int32_t)_tileWPx;
            int32_t tilePxY0 = ty * (int32_t)_tileHPx;

            int32_t ovX0 = (dstX0 > tilePxX0) ? dstX0 : tilePxX0;
            int32_t ovY0 = (dstY0 > tilePxY0) ? dstY0 : tilePxY0;
            int32_t ovX1 = ((dstX0 + dstW) < (tilePxX0 + srcW)) ? (dstX0 + dstW) : (tilePxX0 + srcW);
            int32_t ovY1 = ((dstY0 + dstH) < (tilePxY0 + srcH)) ? (dstY0 + dstH) : (tilePxY0 + srcH);

            if (srcBase && ovX1 > ovX0 && ovY1 > ovY0) {
                size_t copyBytes = (size_t)(ovX1 - ovX0) * 4u;
                for (int32_t py = ovY0; py < ovY1; py++) {
                    const uint8_t *sRow = srcBase + (size_t)(py - tilePxY0) * srcBpr + (size_t)(ovX0 - tilePxX0) * 4u;
                    uint8_t *dRow = dstPixels + (size_t)(py - dstY0) * dstBpr + (size_t)(ovX0 - dstX0) * 4u;
                    memcpy(dRow, sRow, copyBytes);
                }
                copiedAny = YES;
            }
            IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
        }
    }

    if (!copiedAny) {
        free(dstPixels);
        CGColorSpaceRelease(cs);
        return NULL;
    }

    if (clearBottomPx > 0u && (int32_t)clearBottomPx < dstH) {
        // Replicate the row right above the separator over the bottom separator pixels (clean swipe card edge!)
        int32_t srcLine = dstH - (int32_t)clearBottomPx - 1;
        if (srcLine >= 0) {
            const uint8_t *cleanRow = dstPixels + (size_t)srcLine * dstBpr;
            for (int32_t py = dstH - (int32_t)clearBottomPx; py < dstH; py++) {
                memcpy(dstPixels + (size_t)py * dstBpr, cleanRow, dstBpr);
            }
        }
    }

    CGContextRef ctx = CGBitmapContextCreate(
        dstPixels, (size_t)dstW, (size_t)dstH, 8, dstBpr, cs,
        kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst
    );
    CGColorSpaceRelease(cs);
    CGImageRef img = ctx ? CGBitmapContextCreateImage(ctx) : NULL;
    if (ctx) CGContextRelease(ctx);
    free(dstPixels);
    return img;
}

- (void)dealloc {
    [self clearAll];
}

@end

uint32_t bk_metal_present(BkMetalEngine *eng,
                          BOOL sync_tx,
                          const BkFrameHeader *hdr,
                          const BkUIInstance *ui, size_t ui_count,
                          const BkCardInstance *cards, size_t card_count,
                          const BkGlyphInstance *glyphs, size_t glyph_count,
                          const BkCutoutUniforms *cutouts, size_t cutout_count) {
    if (!eng) return 0;
    return bk_metal_present_layer(eng, eng->metalLayer, sync_tx, hdr,
                                  ui, ui_count, cards, card_count, glyphs, glyph_count, cutouts, cutout_count);
}

/// Only a headless engine reports what an offscreen frame took. On a window the numbers are those of its last real frame.
static void bk_note_headless_frame(BkMetalEngine *eng, id<MTLCommandBuffer> cmdBuf, uint32_t draws, double cpu_ms) {
    if (eng->metalLayer) return;
    eng->lastCpuMs = cpu_ms;
    eng->lastDrawCalls = draws;
    if (cmdBuf.GPUEndTime > cmdBuf.GPUStartTime) {
        eng->lastGpuMs = (cmdBuf.GPUEndTime - cmdBuf.GPUStartTime) * 1000.0;
        eng->lastGpuValid = YES;
    }
}

uint32_t bk_metal_render_png(BkMetalEngine *eng,
                             const BkFrameHeader *hdr,
                             const BkUIInstance *ui, size_t ui_count,
                             const BkCardInstance *cards, size_t card_count,
                             const BkGlyphInstance *glyphs, size_t glyph_count,
                             const BkCutoutUniforms *cutouts, size_t cutout_count,
                             const char *png_path) {
    if (!eng || !hdr || !png_path) return 0;
    float prevScale = eng->atlas.backing_scale;
    float scale = fmaxf(1.0f, hdr->backing_scale);
    eng->atlas.backing_scale = scale;
    uint32_t pxW = (uint32_t)fmaxf(1.0f, roundf(hdr->width_pt * scale));
    uint32_t pxH = (uint32_t)fmaxf(1.0f, roundf(hdr->height_pt * scale));

    @autoreleasepool {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                      width:pxW
                                                                                     height:pxH
                                                                                  mipmapped:NO];
        td.storageMode = MTLStorageModeShared;
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> offTex = [eng->device newTextureWithDescriptor:td];
        if (!offTex) {
            eng->atlas.backing_scale = prevScale;
            return 0;
        }

        BkLiveScene live;
        bk_offscreen_begin(eng, &live);
        double t0 = CACurrentMediaTime();
        id<MTLCommandBuffer> cmdBuf = [eng->queue commandBuffer];
        uint32_t draws = bk_encode_frame_to_texture(
            eng, cmdBuf, offTex, BK_OFFSCREEN_SURFACE, hdr,
            ui, ui_count, cards, card_count, glyphs, glyph_count, cutouts, cutout_count
        );
        g_probeTotals.gpu_submissions++;
        [cmdBuf commit];
        [cmdBuf waitUntilCompleted];
        bk_offscreen_end(eng, &live);
        if (cmdBuf.status == MTLCommandBufferStatusError) {
            // The GPU may have taken the window's targets with it
            eng->sceneCacheValid = NO;
            bk_probe_scene_lost(eng, BK_SCENE_PNG_ERROR);
        }
        eng->atlas.backing_scale = prevScale;
        bk_note_headless_frame(eng, cmdBuf, draws, (CACurrentMediaTime() - t0) * 1000.0);

        size_t bpr = (size_t)pxW * 4;
        uint8_t *pixels = (uint8_t *)malloc(bpr * (size_t)pxH);
        if (!pixels) return 0;
        [offTex getBytes:pixels bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, pxW, pxH) mipmapLevel:0];

        // Straight alpha -> premultiplied BGRA for CGImage PNG export (sRGB matching CAMetalLayer.colorspace)
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGDataProviderRef prov = CGDataProviderCreateWithData(NULL, pixels, bpr * (size_t)pxH, NULL);
        CGImageRef img = CGImageCreate(
            pxW, pxH, 8, 32, bpr, cs,
            kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst,
            prov, NULL, false, kCGRenderingIntentDefault
        );

        BOOL ok = NO;
        if (img) {
            NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:png_path]];
            CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url,
                                                                         (__bridge CFStringRef)UTTypePNG.identifier,
                                                                         1, NULL);
            if (dest) {
                CGImageDestinationAddImage(dest, img, NULL);
                ok = CGImageDestinationFinalize(dest);
                CFRelease(dest);
            }
            CGImageRelease(img);
        }
        CGDataProviderRelease(prov);
        CGColorSpaceRelease(cs);
        free(pixels);
        return ok ? 1 : 0;
    }
}

static void bk_release_malloc_pixels(void *info, const void *data, size_t size) {
    (void)info; (void)size;
    free((void *)data);
}

static BkVec4 bk_shift_snapshot_clip(BkVec4 cr, float ox, float oy, float cw, float ch, float origPxH) {
    if (cr.z <= 0.0f || cr.w <= 0.0f) return cr;
    float nx = cr.x - ox;
    float ny = cr.y - oy;
    float nw = cr.z;
    float nh = cr.w;
    // If this clip rect was a full-row/viewport vertical clip touching the screen top or bottom edge,
    // expand its vertical range so a lifted row extending past the viewport edge renders 100% unclipped!
    if (cr.x <= ox + 4.0f && cr.x + cr.z >= ox + cw - 4.0f) {
        if (cr.y <= 2.0f && oy < 0.0f) {
            nh += ny;
            ny = 0.0f;
        }
        if (cr.y + cr.w >= origPxH - 2.0f && oy + ch > origPxH) {
            nh = fmaxf(nh, ch - ny);
        }
    }
    return (BkVec4){ nx, ny, nw, nh };
}

CGImageRef bk_metal_snapshot_rect_cgimage(BkMetalEngine *eng,
                                          const BkFrameHeader *hdr,
                                          const BkUIInstance *ui, size_t ui_count,
                                          const BkCardInstance *cards, size_t card_count,
                                          const BkGlyphInstance *glyphs, size_t glyph_count,
                                          const BkCutoutUniforms *cutouts, size_t cutout_count,
                                          CGRect crop_rect_pt) {
    if (!eng || !hdr || crop_rect_pt.size.width < 1.0 || crop_rect_pt.size.height < 1.0) return NULL;
    float prevScale = eng->atlas.backing_scale;
    float scale = fmaxf(1.0f, hdr->backing_scale);
    eng->atlas.backing_scale = scale;
    float origPxH = fmaxf(1.0f, roundf(hdr->height_pt * scale));

    // Render directly into a crop-sized offscreen texture (never clamping to screen bounds!) so
    // rows partially off the top/bottom of a short landscape screen lift completely unclipped & 1:1.
    float ox = floorf((float)(crop_rect_pt.origin.x * scale));
    float oy = floorf((float)(crop_rect_pt.origin.y * scale));
    uint32_t cw = (uint32_t)fmaxf(1.0f, roundf((float)(crop_rect_pt.size.width * scale)));
    uint32_t ch = (uint32_t)fmaxf(1.0f, roundf((float)(crop_rect_pt.size.height * scale)));
    if (cw > 8192u) cw = 8192u;
    if (ch > 8192u) ch = 8192u;

    BkFrameHeader snapHdr = *hdr;
    snapHdr.width_pt = (float)cw / scale;
    snapHdr.height_pt = (float)ch / scale;
    memset(snapHdr.pockets, 0, sizeof(snapHdr.pockets));
    snapHdr.pocket_count = 0;

    BkUIInstance *shUI = (ui_count > 0 && ui) ? (BkUIInstance *)malloc(ui_count * sizeof(BkUIInstance)) : NULL;
    if (shUI) {
        for (size_t i = 0; i < ui_count; i++) {
            BkUIInstance u = ui[i];
            u.rect.x -= ox;
            u.rect.y -= oy;
            u.clip_rect = bk_shift_snapshot_clip(u.clip_rect, ox, oy, (float)cw, (float)ch, origPxH);
            if (u.xform.z != 0.0f || u.xform.w != 0.0f) {
                u.xform.x -= ox;
                u.xform.y -= oy;
            }
            shUI[i] = u;
        }
    }
    BkCardInstance *shCards = (card_count > 0 && cards) ? (BkCardInstance *)malloc(card_count * sizeof(BkCardInstance)) : NULL;
    if (shCards) {
        for (size_t i = 0; i < card_count; i++) {
            BkCardInstance c = cards[i];
            c.rect.x -= ox;
            c.rect.y -= oy;
            c.clip_rect = bk_shift_snapshot_clip(c.clip_rect, ox, oy, (float)cw, (float)ch, origPxH);
            if (c.xform.z != 0.0f || c.xform.w != 0.0f) {
                c.xform.x -= ox;
                c.xform.y -= oy;
            }
            shCards[i] = c;
        }
    }
    BkGlyphInstance *shGlyphs = (glyph_count > 0 && glyphs) ? (BkGlyphInstance *)malloc(glyph_count * sizeof(BkGlyphInstance)) : NULL;
    if (shGlyphs) {
        for (size_t i = 0; i < glyph_count; i++) {
            BkGlyphInstance g = glyphs[i];
            g.rect.x -= ox;
            g.rect.y -= oy;
            g.clip_rect = bk_shift_snapshot_clip(g.clip_rect, ox, oy, (float)cw, (float)ch, origPxH);
            if (g.xform.z != 0.0f || g.xform.w != 0.0f) {
                g.xform.x -= ox;
                g.xform.y -= oy;
            }
            shGlyphs[i] = g;
        }
    }
    BkCutoutUniforms *shCut = (cutout_count > 0 && cutouts) ? (BkCutoutUniforms *)malloc(cutout_count * sizeof(BkCutoutUniforms)) : NULL;
    if (shCut) {
        for (size_t i = 0; i < cutout_count; i++) {
            BkCutoutUniforms k = cutouts[i];
            k.rect.x -= ox;
            k.rect.y -= oy;
            k.resolution.x = (float)cw;
            k.resolution.y = (float)ch;
            shCut[i] = k;
        }
    }

    @autoreleasepool {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                      width:cw
                                                                                     height:ch
                                                                                  mipmapped:NO];
        td.storageMode = MTLStorageModeShared;
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> offTex = [eng->device newTextureWithDescriptor:td];
        if (!offTex) {
            free(shUI); free(shCards); free(shGlyphs); free(shCut);
            eng->atlas.backing_scale = prevScale;
            return NULL;
        }

        BkLiveScene live;
        bk_offscreen_begin(eng, &live);
        id<MTLCommandBuffer> cmdBuf = [eng->queue commandBuffer];
        (void)bk_encode_frame_to_texture(
            eng, cmdBuf, offTex, BK_SNAPSHOT_SURFACE, &snapHdr,
            shUI, shUI ? ui_count : 0,
            shCards, shCards ? card_count : 0,
            shGlyphs, shGlyphs ? glyph_count : 0,
            shCut, shCut ? cutout_count : 0
        );
        g_probeTotals.gpu_submissions++;
        [cmdBuf commit];
        [cmdBuf waitUntilCompleted];
        bk_offscreen_end(eng, &live);
        free(shUI); free(shCards); free(shGlyphs); free(shCut);
        eng->atlas.backing_scale = prevScale;

        size_t bpr = (size_t)cw * 4;
        uint8_t *pixels = (uint8_t *)malloc(bpr * (size_t)ch);
        if (!pixels) return NULL;
        [offTex getBytes:pixels bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, cw, ch) mipmapLevel:0];

        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGDataProviderRef prov = CGDataProviderCreateWithData(NULL, pixels, bpr * (size_t)ch, bk_release_malloc_pixels);
        CGImageRef img = CGImageCreate(
            cw, ch, 8, 32, bpr, cs,
            kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst,
            prov, NULL, false, kCGRenderingIntentDefault
        );
        CGDataProviderRelease(prov);
        CGColorSpaceRelease(cs);
        return img;
    }
}

CGImageRef bk_metal_snapshot_row_cgimage(BkMetalEngine *eng,
                                         const BkFrameHeader *hdr,
                                         const BkUIInstance *ui, size_t ui_count,
                                         const BkCardInstance *cards, size_t card_count,
                                         const BkGlyphInstance *glyphs, size_t glyph_count,
                                         CGRect crop_rect_pt,
                                         BOOL keep_bottom_separator) {
    if (!eng || !hdr || crop_rect_pt.size.width < 1.0 || crop_rect_pt.size.height < 1.0) return NULL;
    float prevScale = eng->atlas.backing_scale;
    float scale = fmaxf(1.0f, hdr->backing_scale);
    eng->atlas.backing_scale = scale;
    uint32_t pxW = (uint32_t)fmaxf(1.0f, roundf(hdr->width_pt * scale));
    uint32_t pxH = (uint32_t)fmaxf(1.0f, roundf(hdr->height_pt * scale));

    int64_t rx0 = (int64_t)llround(crop_rect_pt.origin.x * scale);
    int64_t ry0 = (int64_t)llround(crop_rect_pt.origin.y * scale);
    int64_t cwI = (int64_t)llround(crop_rect_pt.size.width * scale);
    int64_t chI = (int64_t)llround(crop_rect_pt.size.height * scale);
    if (rx0 < 0) { cwI += rx0; rx0 = 0; }
    if (ry0 < 0) { chI += ry0; ry0 = 0; }
    if (rx0 + cwI > (int64_t)pxW) cwI = (int64_t)pxW - rx0;
    if (ry0 + chI > (int64_t)pxH) chI = (int64_t)pxH - ry0;
    if (cwI <= 0 || chI <= 0) {
        eng->atlas.backing_scale = prevScale;
        return NULL;
    }
    uint32_t cw = (uint32_t)cwI;
    uint32_t ch = (uint32_t)chI;

    // Filter layers 0..2 BkUIInstances: strip full-row/card/page backings and thin edge separators
    // so the transparent foreground snapshot sits cleanly over UIKit's animated listCell() background.
    BkFrameHeader rowHdr = *hdr;
    BkUIInstance *filteredUI = NULL;
    size_t filteredCount = 0;
    if (ui_count > 0 && ui) {
        filteredUI = (BkUIInstance *)malloc(ui_count * sizeof(BkUIInstance));
        if (filteredUI) {
            float fx0 = (float)rx0;
            float fy0 = (float)ry0;
            float fx1 = (float)(rx0 + cwI);
            float fy1 = (float)(ry0 + chI);
            for (int l = 0; l <= 2; l++) {
                uint32_t uOff = hdr->ui_layer_offset[l];
                uint32_t uCnt = hdr->ui_layer_count[l];
                rowHdr.ui_layer_offset[l] = (uint32_t)filteredCount;
                for (uint32_t i = 0; i < uCnt; i++) {
                    if ((size_t)uOff + i >= ui_count) break;
                    const BkUIInstance *u = &ui[uOff + i];
                    float ux0 = u->rect.x;
                    float uy0 = u->rect.y;
                    float uw = u->rect.z;
                    float uh = u->rect.w;
                    float ux1 = ux0 + uw;
                    float uy1 = uy0 + uh;
                    // Skip non-intersecting UI instances
                    if (ux1 <= fx0 || ux0 >= fx1 || uy1 <= fy0 || uy0 >= fy1) continue;
                    // Skip card/row/page background fills covering the row
                    BOOL coversRow = (ux0 <= fx0 + 2.5f * scale) &&
                                     (uy0 <= fy0 + 2.5f * scale) &&
                                     (ux1 >= fx1 - 2.5f * scale) &&
                                     (uy1 >= fy1 - 2.5f * scale);
                    if (coversRow) continue;
                    // Skip thin horizontal separator hairlines along the top edge (and bottom edge unless keep_bottom_separator)
                    BOOL atTopEdge = (uy0 <= fy0 + 3.0f * scale);
                    BOOL atBotEdge = (uy1 >= fy1 - 3.0f * scale);
                    BOOL isEdgeSep = (uh <= 2.2f * scale) &&
                                     (uw >= (float)cw * 0.35f) &&
                                     (atTopEdge || (!keep_bottom_separator && atBotEdge));
                    if (isEdgeSep) continue;
                    filteredUI[filteredCount++] = *u;
                }
                rowHdr.ui_layer_count[l] = (uint32_t)filteredCount - rowHdr.ui_layer_offset[l];
            }
        }
    }

    @autoreleasepool {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                      width:pxW
                                                                                     height:pxH
                                                                                  mipmapped:NO];
        td.storageMode = MTLStorageModeShared;
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> offTex = [eng->device newTextureWithDescriptor:td];
        if (!offTex) {
            free(filteredUI);
            eng->atlas.backing_scale = prevScale;
            return NULL;
        }

        BkLiveScene live;
        bk_offscreen_begin(eng, &live);
        uint32_t slot = eng->ringIdx % BK_RING_SLOTS;
        eng->ringIdx++;

        id<MTLBuffer> uiBuf = nil;
        if (filteredCount > 0 && filteredUI) {
            size_t nb = filteredCount * sizeof(BkUIInstance);
            uiBuf = bk_ensure_ring_buf(eng->device, &eng->uiRing[slot], &eng->uiRingCap[slot], nb);
            memcpy(uiBuf.contents, filteredUI, nb);
        }
        id<MTLBuffer> cardBuf = nil;
        if (card_count > 0 && cards) {
            size_t nb = card_count * sizeof(BkCardInstance);
            cardBuf = bk_ensure_ring_buf(eng->device, &eng->cardRing[slot], &eng->cardRingCap[slot], nb);
            memcpy(cardBuf.contents, cards, nb);
        }
        id<MTLBuffer> glyphBuf = nil;
        const BkGlyphInstance *glyphsPacked = glyphs;
        if (glyph_count > 0 && glyphs) {
            size_t nb = glyph_count * sizeof(BkGlyphInstance);
            glyphBuf = bk_ensure_ring_buf(eng->device, &eng->glyphRing[slot], &eng->glyphRingCap[slot], nb);
            BkGlyphInstance *dstG = (BkGlyphInstance *)glyphBuf.contents;
            bk_pack_glyphs(&eng->atlas, &rowHdr, 3, glyphs, dstG);
            glyphsPacked = dstG;
        }

        BkUIFrameUniforms frameU;
        memset(&frameU, 0, sizeof(frameU));
        frameU.resolution = (BkVec2){ (float)pxW, (float)pxH };
        frameU.uvScale = (BkVec2){ 1.0f, 1.0f };
        frameU.aux = (BkVec4){ 5.0f - rowHdr.era_progress, rowHdr.is_light_mode, rowHdr.backing_scale, rowHdr.era_timeline };
        frameU.stage3D0 = rowHdr.stage_3d[0];
        frameU.stage3D1 = rowHdr.stage_3d[1];
        frameU.stage3D2 = rowHdr.stage_3d[2];

        id<MTLCommandBuffer> cmdBuf = [eng->queue commandBuffer];
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = offTex;
        rp.colorAttachments[0].loadAction = MTLLoadActionClear;
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        rp.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 0.0);

        id<MTLRenderCommandEncoder> enc = [cmdBuf renderCommandEncoderWithDescriptor:rp];
        [enc setViewport:(MTLViewport){ 0, 0, (double)pxW, (double)pxH, 0.0, 1.0 }];
        [enc setScissorRect:(MTLScissorRect){ (NSUInteger)rx0, (NSUInteger)ry0, cw, ch }];
        uint32_t drawCalls = 0;
        for (int l = 0; l <= 2; l++) {
            bk_encode_layer(eng, enc, l, &rowHdr, &frameU, uiBuf, cardBuf, cards, glyphBuf, glyphsPacked, nil, nil, &drawCalls);
        }
        [enc endEncoding];

        g_probeTotals.gpu_submissions++;
        [cmdBuf commit];
        [cmdBuf waitUntilCompleted]; // so the ring needn't know this one, nor take its time for that of a frame
        bk_offscreen_end(eng, &live);
        eng->atlas.backing_scale = prevScale;
        free(filteredUI);

        size_t bpr = (size_t)cw * 4;
        uint8_t *pixels = (uint8_t *)malloc(bpr * (size_t)ch);
        if (!pixels) return NULL;
        [offTex getBytes:pixels bytesPerRow:bpr fromRegion:MTLRegionMake2D((NSUInteger)rx0, (NSUInteger)ry0, cw, ch) mipmapLevel:0];

        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGDataProviderRef prov = CGDataProviderCreateWithData(NULL, pixels, bpr * (size_t)ch, bk_release_malloc_pixels);
        CGImageRef img = CGImageCreate(
            cw, ch, 8, 32, bpr, cs,
            kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst,
            prov, NULL, false, kCGRenderingIntentDefault
        );
        CGDataProviderRelease(prov);
        CGColorSpaceRelease(cs);
        return img;
    }
}

uint32_t bk_metal_render_bench(BkMetalEngine *eng,
                               const BkFrameHeader *hdr,
                               const BkUIInstance *ui, size_t ui_count,
                               const BkCardInstance *cards, size_t card_count,
                               const BkGlyphInstance *glyphs, size_t glyph_count,
                               const BkCutoutUniforms *cutouts, size_t cutout_count) {
    if (!eng || !hdr) return 0;
    float prevScale = eng->atlas.backing_scale;
    float scale = fmaxf(1.0f, hdr->backing_scale);
    eng->atlas.backing_scale = scale;
    uint32_t pxW = (uint32_t)fmaxf(1.0f, roundf(hdr->width_pt * scale));
    uint32_t pxH = (uint32_t)fmaxf(1.0f, roundf(hdr->height_pt * scale));

    @autoreleasepool {
        if (!eng->benchDstTex || eng->benchDstW != pxW || eng->benchDstH != pxH) {
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                          width:pxW
                                                                                         height:pxH
                                                                                      mipmapped:NO];
            td.storageMode = MTLStorageModePrivate;
            td.usage = MTLTextureUsageRenderTarget;
            eng->benchDstTex = [eng->device newTextureWithDescriptor:td];
            eng->benchDstW = pxW;
            eng->benchDstH = pxH;
        }
        if (!eng->benchDstTex) {
            eng->atlas.backing_scale = prevScale;
            return 0;
        }

        // A headless engine draws nothing else: its benchmark measures the scene cache too, and reads the times below.
        BOOL onWindow = eng->metalLayer != nil;
        BkLiveScene live;
        if (onWindow) bk_offscreen_begin(eng, &live);
        double t0 = CACurrentMediaTime();
        id<MTLCommandBuffer> cmdBuf = [eng->queue commandBuffer];
        uint32_t draws = bk_encode_frame_to_texture(
            eng, cmdBuf, eng->benchDstTex, BK_OFFSCREEN_SURFACE, hdr,
            ui, ui_count, cards, card_count, glyphs, glyph_count, cutouts, cutout_count
        );
        g_probeTotals.gpu_submissions++;
        [cmdBuf commit];
        double tSubmit = CACurrentMediaTime();
        [cmdBuf waitUntilCompleted];
        if (onWindow) bk_offscreen_end(eng, &live);
        if (cmdBuf.status == MTLCommandBufferStatusError) {
            eng->sceneCacheValid = NO;
            bk_probe_scene_lost(eng, BK_SCENE_BENCH_ERROR);
        }
        eng->atlas.backing_scale = prevScale;
        bk_note_headless_frame(eng, cmdBuf, draws, (tSubmit - t0) * 1000.0);
        return 1;
    }
}

// ----------------------------------------------------------------------------
// Telemetry & Device Info
// ----------------------------------------------------------------------------

void bk_metal_get_metrics(BkMetalEngine *eng, uint32_t idle_paused, uint32_t ax_builds, BkFrameMetrics *out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (!eng) return;

    out->cpu_encode_ms = eng->lastCpuMs;
    out->gpu_exec_ms = eng->lastGpuMs;
    out->fps = eng->smoothedFps;
    out->draw_calls = eng->lastDrawCalls;
    out->cached_glyphs = eng->atlas.cached_count;
    out->target_allocs = eng->targetAllocCount;
    out->idle_suspended = idle_paused;
    out->gpu_timing_valid = eng->lastGpuValid ? 1u : 0u;
    out->ax_build_count = ax_builds;

    mach_task_basic_info_data_t basicInfo;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&basicInfo, &count) == KERN_SUCCESS) {
        out->rss_mb = (double)basicInfo.resident_size / (1024.0 * 1024.0);
    }
    task_vm_info_data_t vmInfo;
    mach_msg_type_number_t vmCount = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vmInfo, &vmCount) == KERN_SUCCESS) {
        out->footprint_mb = (double)vmInfo.phys_footprint / (1024.0 * 1024.0);
    }
}

uint32_t bk_metal_device_name(BkMetalEngine *eng, uint8_t *out_buf, size_t cap) {
    if (!eng || !eng->device || !out_buf || cap == 0) return 0;
    const char *s = eng->device.name.UTF8String;
    if (!s) return 0;
    size_t len = strlen(s);
    if (len > cap) len = cap;
    memcpy(out_buf, s, len);
    return (uint32_t)len;
}
