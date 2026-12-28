
// ----------------------------------------------------------------------------
// Pipelines
// ----------------------------------------------------------------------------
// Every window draws with the same ones. They are compiled at launch, off the main thread and side by side, which counts
// when Metal's own cache does not have them yet. A frame waits only for those it draws with.

typedef enum { // in the order they are asked for: what a first frame draws with goes first
    BK_PSO_BACKDROP, BK_PSO_UI, BK_PSO_GLYPH, BK_PSO_CARD, BK_PSO_BLIT, BK_PSO_BLUR_COPY, BK_PSO_BLUR_DOWN,
    BK_PSO_SCROLL_POCKET, BK_PSO_CUTOUT, BK_PSO_GLYPH_LIGHTER, BK_PSO_GLYPH_DARKER,
    BK_PSO_BLUR_COPY_RENDER, BK_PSO_BLUR_DOWN_RENDER, // instead of the two above, where the GPU cannot do those
#if TARGET_OS_IPHONE
    BK_PSO_NOW_PLAYING,
#endif
    BK_PSO_COUNT
} BkPso;

typedef struct {
    NSString *label;
    NSString *vertex; // nil: a compute pipeline
    NSString *fragment;
    MTLPixelFormat format;
    int blend; // 0=none, 1=alpha, 2=erase, 3=vibrantLighter, 4=vibrantDarker
} BkPsoSpec;

static const BkPsoSpec kBkPsoSpecs[BK_PSO_COUNT] = {
    [BK_PSO_BACKDROP]      = { @"BK.Backdrop",     @"fullscreenVertex",  @"livingBackdropFragment",     MTLPixelFormatBGRA8Unorm, 0 },
    [BK_PSO_UI]            = { @"BK.UI",           @"uiSurfaceVertex",   @"uiSurfaceFragment",          MTLPixelFormatBGRA8Unorm, 1 },
    [BK_PSO_GLYPH]         = { @"BK.Glyph",        @"glyphQuadVertex",   @"glyphQuadFragment",          MTLPixelFormatBGRA8Unorm, 1 },
    [BK_PSO_CARD]          = { @"BK.Card",         @"cardSurfaceVertex", @"cardSurfaceFragment",        MTLPixelFormatBGRA8Unorm, 1 },
    [BK_PSO_BLIT]          = { @"BK.Blit",         @"fullscreenVertex",  @"blitFragment",               MTLPixelFormatBGRA8Unorm, 0 },
    [BK_PSO_BLUR_COPY]     = { @"BK.BlurCopy",     nil,                  @"appleBlurCopyCompute",       MTLPixelFormatInvalid,    0 },
    [BK_PSO_BLUR_DOWN]     = { @"BK.BlurDown",     nil,                  @"appleBlurDownsampleCompute", MTLPixelFormatInvalid,    0 },
    [BK_PSO_SCROLL_POCKET] = { @"BK.ScrollPocket", @"fullscreenVertex",  @"scrollEdgePocketFragment",   MTLPixelFormatBGRA8Unorm, 1 },
    [BK_PSO_CUTOUT]        = { @"BK.Cutout",       @"fullscreenVertex",  @"liveCutoutFragment",         MTLPixelFormatBGRA8Unorm, 2 },
    [BK_PSO_GLYPH_LIGHTER] = { @"BK.GlyphLighter", @"glyphQuadVertex",   @"glyphQuadFragment",          MTLPixelFormatBGRA8Unorm, 3 },
    [BK_PSO_GLYPH_DARKER]  = { @"BK.GlyphDarker",  @"glyphQuadVertex",   @"glyphQuadFragment",          MTLPixelFormatBGRA8Unorm, 4 },
    [BK_PSO_BLUR_COPY_RENDER] = { @"BK.BlurCopy", @"fullscreenVertex", @"appleBlurCopyFragment",        MTLPixelFormatRGBA16Float, 0 },
    [BK_PSO_BLUR_DOWN_RENDER] = { @"BK.BlurDown", @"fullscreenVertex", @"appleBlurDownsampleFragment", MTLPixelFormatRGBA16Float, 0 },
#if TARGET_OS_IPHONE
    [BK_PSO_NOW_PLAYING]   = { @"BK.NowPlaying",   @"fullscreenVertex",  @"nowPlayingFragment",         MTLPixelFormatBGRA8Unorm, 0 },
#endif
};

static id g_bk_pso[BK_PSO_COUNT];
static dispatch_group_t g_bk_pso_done[BK_PSO_COUNT];

static id bk_pso(BkPso which) {
    dispatch_group_wait(g_bk_pso_done[which], DISPATCH_TIME_FOREVER);
    return g_bk_pso[which];
}

static id bk_make_pso(id<MTLLibrary> library, const BkPsoSpec *spec) {
    NSError *err = nil;
    id<MTLFunction> vs = spec->vertex ? [library newFunctionWithName:spec->vertex] : nil;
    id<MTLFunction> fs = [library newFunctionWithName:spec->fragment];
    if ((spec->vertex && !vs) || !fs) {
        NSLog(@"[BloodKit] Missing shader function %@ / %@", spec->vertex, spec->fragment);
        return nil;
    }
    if (!spec->vertex) {
        id<MTLComputePipelineState> pso = [library.device newComputePipelineStateWithFunction:fs error:&err];
        if (!pso) NSLog(@"[BloodKit] PSO %@ failed: %@", spec->label, err);
        return pso;
    }
    MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
    desc.label = spec->label;
    desc.vertexFunction = vs;
    desc.fragmentFunction = fs;
    MTLRenderPipelineColorAttachmentDescriptor *att = desc.colorAttachments[0];
    att.pixelFormat = spec->format;

    if (spec->blend == 1) {
        att.blendingEnabled = YES;
        att.rgbBlendOperation = MTLBlendOperationAdd;
        att.alphaBlendOperation = MTLBlendOperationAdd;
        att.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        att.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        att.sourceAlphaBlendFactor = MTLBlendFactorOne;
        att.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    } else if (spec->blend == 2) {
        // Erase blend for behind-window cutouts
        att.blendingEnabled = YES;
        att.rgbBlendOperation = MTLBlendOperationAdd;
        att.alphaBlendOperation = MTLBlendOperationAdd;
        att.sourceRGBBlendFactor = MTLBlendFactorZero;
        att.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        att.sourceAlphaBlendFactor = MTLBlendFactorZero;
        att.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    } else if (spec->blend == 3) {
        // Dark Aqua GlyphVibrancy (.plusLighter)
        att.blendingEnabled = YES;
        att.rgbBlendOperation = MTLBlendOperationAdd;
        att.alphaBlendOperation = MTLBlendOperationAdd;
        att.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        att.destinationRGBBlendFactor = MTLBlendFactorOne;
        att.sourceAlphaBlendFactor = MTLBlendFactorZero;
        att.destinationAlphaBlendFactor = MTLBlendFactorOne;
    } else if (spec->blend == 4) {
        // Light Aqua GlyphVibrancy (.plusDarker)
        att.blendingEnabled = YES;
        att.rgbBlendOperation = MTLBlendOperationReverseSubtract;
        att.alphaBlendOperation = MTLBlendOperationAdd;
        att.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        att.destinationRGBBlendFactor = MTLBlendFactorOne;
        att.sourceAlphaBlendFactor = MTLBlendFactorZero;
        att.destinationAlphaBlendFactor = MTLBlendFactorOne;
    }

    id<MTLRenderPipelineState> pso = [library.device newRenderPipelineStateWithDescriptor:desc error:&err];
    if (!pso) {
        NSLog(@"[BloodKit] PSO %@ failed: %@", spec->label, err);
    }
    return pso;
}

// The one device all windows share. The first call starts the pipelines.
static id<MTLDevice> bk_shared_device(void) {
    static id<MTLDevice> device;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) return;
        dispatch_data_t libData = dispatch_data_create(kBkShadersMetallib, sizeof(kBkShadersMetallib), nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        NSError *err = nil;
        id<MTLLibrary> library = [dev newLibraryWithData:libData error:&err];
        if (!library) {
            NSLog(@"[BloodKit] Failed to load embedded metallib: %@", err);
            return;
        }
        BOOL compute = [dev supportsFamily:MTLGPUFamilyApple4]; // the blur needs threadgroups of uneven size
        for (int i = 0; i < BK_PSO_COUNT; i++) {
            g_bk_pso_done[i] = dispatch_group_create();
            if (i == (compute ? BK_PSO_BLUR_COPY_RENDER : BK_PSO_BLUR_COPY) ||
                i == (compute ? BK_PSO_BLUR_DOWN_RENDER : BK_PSO_BLUR_DOWN)) continue;
            dispatch_group_async(g_bk_pso_done[i], dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
                @autoreleasepool { g_bk_pso[i] = bk_make_pso(library, &kBkPsoSpecs[i]); }
            });
        }
        device = dev;
    });
    return device;
}

/// One for all windows: Metal keeps about 4 MB of working memory for each queue that draws, for as long as it lives.
static id<MTLCommandQueue> bk_shared_queue(id<MTLDevice> device) {
    static id<MTLCommandQueue> queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = [device newCommandQueue]; });
    return queue;
}

#if TARGET_OS_IPHONE
id<MTLRenderPipelineState> bk_metal_now_playing_pipeline(id<MTLCommandQueue> *queue) {
    id<MTLDevice> device = bk_shared_device();
    if (!device) return nil;
    *queue = bk_shared_queue(device);
    return bk_pso(BK_PSO_NOW_PLAYING);
}
#endif

static void bk_ensure_offscreen_targets(BkMetalEngine *eng, uint32_t pxW, uint32_t pxH) {
    uint32_t bW = bk_bucket_dim(pxW);
    uint32_t bH = bk_bucket_dim(pxH);
    BOOL needAlloc = (!eng->sceneTex || !eng->glassMipTex);
    if (!needAlloc) {
        if (bW > eng->bucketW || bH > eng->bucketH) {
            needAlloc = YES;
        } else if (eng->bucketW > bW + 512 || eng->bucketH > bH + 512) {
            needAlloc = YES;
        }
    }
    if (!needAlloc) return;

    eng->bucketW = bW;
    eng->bucketH = bH;
    eng->sceneCacheValid = NO;
    eng->targetAllocCount++;

    MTLTextureDescriptor *scDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                      width:bW
                                                                                     height:bH
                                                                                  mipmapped:NO];
    scDesc.storageMode = MTLStorageModePrivate;
    scDesc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    eng->sceneTex = [eng->device newTextureWithDescriptor:scDesc];
    eng->sceneTex.label = @"BloodKit.SceneTex";

    uint32_t mW = bW / 4;
    uint32_t mH = bH / 4;
    if (mW < 64) mW = 64;
    if (mH < 64) mH = 64;

    MTLTextureDescriptor *mipDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                       width:mW
                                                                                      height:mH
                                                                                   mipmapped:YES];
    mipDesc.mipmapLevelCount = 6;
    mipDesc.storageMode = MTLStorageModePrivate;
    mipDesc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    eng->glassMipTex = [eng->device newTextureWithDescriptor:mipDesc];
    eng->glassMipTex.label = @"BloodKit.GlassMipPyramid";

    for (NSUInteger m = 0; m < 6; m++) {
        eng->glassMipViews[m] = [eng->glassMipTex newTextureViewWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                    textureType:MTLTextureType2D
                                                                         levels:NSMakeRange(m, 1)
                                                                         slices:NSMakeRange(0, 1)];
    }
}

static id<MTLBuffer> bk_ensure_ring_buf(
    id<MTLDevice> device,
    id<MTLBuffer> __strong *slotBuf,
    size_t *slotCap,
    size_t bytesNeeded
) {
    if (bytesNeeded == 0) return *slotBuf;
    if (*slotBuf && *slotCap >= bytesNeeded) return *slotBuf;
    size_t cap = 4096;
    while (cap < bytesNeeded) cap *= 2;
    *slotBuf = [device newBufferWithLength:cap options:MTLResourceStorageModeShared];
    *slotCap = cap;
    return *slotBuf;
}
