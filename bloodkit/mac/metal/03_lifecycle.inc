
// ----------------------------------------------------------------------------
// Lifecycle
// ----------------------------------------------------------------------------

void bk_metal_prepare(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{ (void)bk_shared_device(); });
}

BkMetalEngine *bk_metal_create(CAMetalLayer *layer, BOOL headless) {
    BkMetalEngine *eng = (BkMetalEngine *)calloc(1, sizeof(BkMetalEngine));
    if (!eng) return NULL;
    eng->device = bk_shared_device();
    if (!eng->device) {
        free(eng);
        return NULL;
    }
    eng->queue = bk_shared_queue(eng->device);
    eng->metalLayer = layer;
    eng->headless = headless;
    eng->ringEvent = [eng->device newSharedEvent];
    eng->nextFenceVal = 0;
    eng->lastFrameTime = CACurrentMediaTime();

    if (layer) {
        layer.device = eng->device;
        layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (srgb) {
            layer.colorspace = srgb;
            CGColorSpaceRelease(srgb);
        }
        layer.framebufferOnly = YES;
        layer.allowsNextDrawableTimeout = YES;
#if !TARGET_OS_IPHONE
        layer.maximumDrawableCount = 3;
#else
        layer.maximumDrawableCount = 2;
#endif
    }

    MTLTextureDescriptor *dumDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                       width:1
                                                                                      height:1
                                                                                   mipmapped:NO];
    dumDesc.storageMode = MTLStorageModeShared;
    dumDesc.usage = MTLTextureUsageShaderRead;
    eng->dummyTex1x1 = [eng->device newTextureWithDescriptor:dumDesc];
    uint32_t zeroPx = 0;
    [eng->dummyTex1x1 replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&zeroPx bytesPerRow:4];

    for (uint32_t i = 0; i < BK_RING_SLOTS; i++) {
        eng->retiredTextures[i] = [NSMutableArray array];
    }

    bk_atlas_init(eng);
    return eng;
}

#if !TARGET_OS_IPHONE
/// The step surfaces of `layer` while they are on screen in its place.
static BKStepSurface *bk_active_step(BkMetalEngine *eng, CAMetalLayer *layer) {
    BKStepSurface *s = [eng->stepSurfaces objectForKey:layer];
    return s && s->active ? s : nil;
}
#endif

static void bk_release_slot_retired_cv(BkMetalEngine *eng, uint32_t slot) {
    uint32_t cnt = eng->retiredCVCount[slot];
    for (uint32_t i = 0; i < cnt; i++) {
        if (eng->retiredCV[slot][i]) {
            CFRelease(eng->retiredCV[slot][i]);
            eng->retiredCV[slot][i] = NULL;
        }
    }
    eng->retiredCVCount[slot] = 0;
}

static void bk_defer_release_cv(BkMetalEngine *eng, uint32_t slot, CFTypeRef ref) {
    if (!ref) return;
    if (eng->retiredCVCount[slot] < BK_MAX_VIDEOS * 3) {
        eng->retiredCV[slot][eng->retiredCVCount[slot]++] = ref;
    } else {
        CFRelease(ref);
    }
}

static void bk_retire_ring_slot(BkMetalEngine *eng, uint32_t slot) {
    uint64_t waitVal = eng->slotFenceVal[slot];
    if (waitVal > 0 && eng->ringEvent && eng->ringEvent.signaledValue < waitVal) {
        if (eng->slotCmdBuf[slot]) {
            [eng->slotCmdBuf[slot] waitUntilCompleted];
        }
    }
    if (eng->slotCmdBuf[slot]) {
        id<MTLCommandBuffer> prev = eng->slotCmdBuf[slot];
        if (prev.status == MTLCommandBufferStatusError) {
            eng->sceneCacheValid = NO;
        }
        if (prev.GPUEndTime > prev.GPUStartTime) {
            eng->lastGpuMs = (prev.GPUEndTime - prev.GPUStartTime) * 1000.0;
            eng->lastGpuValid = YES;
        }
        eng->slotCmdBuf[slot] = nil;
    }
    eng->slotFenceVal[slot] = 0;
    bk_release_slot_retired_cv(eng, slot);
    if (eng->retiredTextures[slot]) {
        [eng->retiredTextures[slot] removeAllObjects];
    }
}

void bk_metal_destroy(BkMetalEngine *eng) {
    if (!eng) return;
    for (uint32_t i = 0; i < BK_RING_SLOTS; i++) {
        if (eng->slotCmdBuf[i]) {
            [eng->slotCmdBuf[i] waitUntilCompleted];
            eng->slotCmdBuf[i] = nil;
        }
        bk_release_slot_retired_cv(eng, i);
        eng->retiredTextures[i] = nil;
        eng->uiRing[i] = nil;
        eng->cardRing[i] = nil;
        eng->glyphRing[i] = nil;
    }
    bk_atlas_destroy(&eng->atlas);
    eng->sceneTex = nil;
    eng->glassMipTex = nil;
    for (int i = 0; i < 6; i++) eng->glassMipViews[i] = nil;
    eng->ringEvent = nil;
    for (int i = 0; i < BK_MAX_TEXTURES; i++) {
        eng->textures[i] = nil;
        eng->textureBytes[i] = 0;
    }
    eng->textureCount = 0;
    eng->textureBytesTotal = 0;
    for (int i = 0; i < BK_MAX_VIDEOS; i++) {
        if (eng->videos[i].in_use) {
            bk_metal_video_close(eng, (uint32_t)(i + 1));
        }
    }
    for (uint32_t i = 0; i < BK_RING_SLOTS; i++) {
        bk_release_slot_retired_cv(eng, i);
    }
    if (eng->videoTexCache) {
        CFRelease(eng->videoTexCache);
        eng->videoTexCache = NULL;
    }
    eng->dummyTex1x1 = nil;
    eng->benchDstTex = nil;
    eng->queue = nil;
    eng->device = nil;
    eng->metalLayer = nil;
#if !TARGET_OS_IPHONE
    for (BKStepSurface *s in eng->stepSurfaces.objectEnumerator) [s invalidate];
    eng->stepSurfaces = nil;
    eng->layerBuffers = nil;
#endif
    free(eng);
}

void bk_metal_set_volatile(BkMetalEngine *eng, BOOL make_volatile) {
    if (!eng || eng->isVolatile == make_volatile) return;
    if (make_volatile) {
        // Ensure GPU is done sampling textures before marking them volatile, and let go of the frames that hold them
        for (uint32_t i = 0; i < BK_RING_SLOTS; i++) {
            bk_retire_ring_slot(eng, (eng->ringIdx + i) % BK_RING_SLOTS);
        }
    }
    eng->isVolatile = make_volatile;
    if (make_volatile) eng->sceneCacheValid = NO;
#if !TARGET_OS_IPHONE
    for (CAMetalLayer *layer in eng->layerBuffers) {
        BKLayerBuffers *b = [eng->layerBuffers objectForKey:layer];
        BKStepSurface *step = make_volatile ? bk_active_step(eng, layer) : nil;
        if (step) [step cover:layer]; // no corner of what the system may take
        if (make_volatile) (void)[b restCovered:step != nil];
        else [b wake];
    }
#endif
    MTLPurgeableState st = make_volatile ? MTLPurgeableStateVolatile : MTLPurgeableStateNonVolatile;
    if (eng->sceneTex) {
        if ([eng->sceneTex setPurgeableState:st] == MTLPurgeableStateEmpty && !make_volatile) {
            eng->sceneTex = nil;
            eng->glassMipTex = nil;
        }
    }
    if (eng->glassMipTex) {
        if ([eng->glassMipTex setPurgeableState:st] == MTLPurgeableStateEmpty && !make_volatile) {
            eng->sceneTex = nil;
            eng->glassMipTex = nil;
        }
    }
    for (int p = 0; p < 2; p++) {
#if TARGET_OS_IPHONE
        // The next swipe may still take a picture of a row of the last frame.
        for (id<MTLTexture> tex in eng->atlas.fullTex[p]) [tex setPurgeableState:st];
#else
        [eng->atlas.fullTex[p] removeAllObjects];
#endif
    }
    if (eng->atlas.monoTex) {
        if ([eng->atlas.monoTex setPurgeableState:st] == MTLPurgeableStateEmpty && !make_volatile) {
            bk_atlas_clear_mono(eng->device, &eng->atlas);
        }
    }
    if (eng->atlas.colorTex) {
        if ([eng->atlas.colorTex setPurgeableState:st] == MTLPurgeableStateEmpty && !make_volatile) {
            bk_atlas_clear_color(eng->device, &eng->atlas);
        }
    }
}

/// Offers macOS the buffers of a window at rest once more. NO when it still uses one that is not on the screen.
BOOL bk_metal_rest_buffers(BkMetalEngine *eng) {
    BOOL all = YES;
#if !TARGET_OS_IPHONE
    if (!eng || !eng->isVolatile) return YES;
    for (CAMetalLayer *layer in eng->layerBuffers) {
        BKLayerBuffers *b = [eng->layerBuffers objectForKey:layer];
        if (![b restCovered:bk_active_step(eng, layer) != nil]) all = NO;
    }
#else
    (void)eng;
#endif
    return all;
}

static void bk_wrap_clear_layouts(void);

void bk_metal_reclaim_memory(BkMetalEngine *eng) {
    if (!eng) return;
    bk_wrap_clear_layouts();
    // Wait for any in-flight command buffers before dropping scratch render targets
    for (int i = 0; i < BK_RING_SLOTS; i++) {
        id<MTLCommandBuffer> cb = eng->slotCmdBuf[i];
        if (cb && cb.status < MTLCommandBufferStatusCompleted) {
            [cb waitUntilCompleted];
        }
        eng->slotCmdBuf[i] = nil;
    }
    eng->sceneTex = nil;
    eng->glassMipTex = nil;
    for (int i = 0; i < 6; i++) eng->glassMipViews[i] = nil;
    eng->benchDstTex = nil;
    eng->bucketW = 0;
    eng->bucketH = 0;
    eng->benchDstW = 0;
    eng->benchDstH = 0;
    eng->sceneCacheValid = NO;
    bk_metal_set_volatile(eng, YES);
}

void bk_metal_configure_layer(BkMetalEngine *eng, CAMetalLayer *layer) {
    if (!eng || !layer) return;
    layer.device = eng->device;
    layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (srgb) {
        layer.colorspace = srgb;
        CGColorSpaceRelease(srgb);
    }
    layer.framebufferOnly = YES;
    layer.allowsNextDrawableTimeout = YES;
#if TARGET_OS_IPHONE
    // Never stretch/squash a previous-orientation Metal drawable across bounds animation during iPhone rotation!
    layer.contentsGravity = kCAGravityTopLeft;
    layer.masksToBounds = YES;
#endif
    // Three, on phones too. With two, a scrolling page waits a refresh for a free
    // buffer in every frame, and a 120 Hz iPhone scrolls at 60.
    layer.maximumDrawableCount = 3;
}

static uint32_t bk_tiled_scroll_wanted(void);
void bk_metal_update_layer_size(BkMetalEngine *eng, CAMetalLayer *layer, float w_pt, float h_pt, float scale, BOOL live_resize) {
    if (!eng) return;
    if (scale > 0.5f) eng->atlas.backing_scale = scale;
    if (!layer) return;
    CGSize sz = CGSizeMake(fmaxf(1.0f, roundf(w_pt * scale)), fmaxf(1.0f, roundf(h_pt * scale)));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.contentsScale = scale;
    layer.drawableSize = sz;
#if !TARGET_OS_IPHONE
    (void)live_resize;
    NSUInteger wantDrawables = bk_tiled_scroll_wanted() ? 2 : 3;
    if (layer.maximumDrawableCount != wantDrawables) {
        layer.maximumDrawableCount = wantDrawables;
    }
#else
    (void)live_resize;
#endif
    [CATransaction commit];
}

void bk_metal_update_drawable_size(BkMetalEngine *eng, float w_pt, float h_pt, float scale, BOOL live_resize) {
    if (!eng) return;
    bk_metal_update_layer_size(eng, eng->metalLayer, w_pt, h_pt, scale, live_resize);
}
