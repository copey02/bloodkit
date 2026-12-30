
// ----------------------------------------------------------------------------
// Core 8-Pass Frame Graph Encoder (Shared by Live Present & Offscreen PNG)
// ----------------------------------------------------------------------------

/// Pictures and benchmark frames, drawn into a texture that never reaches the screen.
static const uint64_t BK_OFFSCREEN_SURFACE = 0ULL;
static const uint64_t BK_SNAPSHOT_SURFACE = 0x55A9507ULL;

static BOOL bk_surface_is_offscreen(uint64_t surfaceKey) {
    return surfaceKey == BK_OFFSCREEN_SURFACE || surfaceKey == BK_SNAPSHOT_SURFACE;
}

/// What the window's next frame builds on, put aside while a picture is drawn with the same encoder.
typedef struct {
    id<MTLTexture> sceneTex;
    id<MTLTexture> glassMipTex;
    id<MTLTexture> glassMipViews[6];
    uint32_t bucketW, bucketH;
    uint32_t targetAllocCount;
    BOOL sceneCacheValid;
    uint64_t cachedSceneHash;
    uint32_t cachedSceneW, cachedSceneH, cachedBlurMips;
    double lastGpuMs;
    BOOL lastGpuValid;
    BOOL wasVolatile;
} BkLiveScene;

/// The picture gets targets of its own, and only if it has glass. The window's scene, blur and GPU time stay as they are.
static void bk_offscreen_begin(BkMetalEngine *eng, BkLiveScene *live) {
    live->lastGpuMs = eng->lastGpuMs;
    live->lastGpuValid = eng->lastGpuValid;
    // The picture takes this place in the ring. A frame that failed in it still costs the window its scene.
    bk_retire_ring_slot(eng, eng->ringIdx % BK_RING_SLOTS);
    // A picture of a window that nobody sees needs its glyphs too
    live->wasVolatile = eng->isVolatile;
    bk_apply_volatile(eng, NO);
    live->sceneTex = eng->sceneTex;
    live->glassMipTex = eng->glassMipTex;
    for (int i = 0; i < 6; i++) live->glassMipViews[i] = eng->glassMipViews[i];
    live->bucketW = eng->bucketW;
    live->bucketH = eng->bucketH;
    live->targetAllocCount = eng->targetAllocCount;
    live->sceneCacheValid = eng->sceneCacheValid;
    live->cachedSceneHash = eng->cachedSceneHash;
    live->cachedSceneW = eng->cachedSceneW;
    live->cachedSceneH = eng->cachedSceneH;
    live->cachedBlurMips = eng->cachedBlurMips;
    bk_drop_offscreen_targets(eng);
    eng->bucketW = 0;
    eng->bucketH = 0;
    eng->sceneCacheValid = NO;
}

static void bk_offscreen_end(BkMetalEngine *eng, BkLiveScene *live) {
    eng->sceneTex = live->sceneTex;
    eng->glassMipTex = live->glassMipTex;
    for (int i = 0; i < 6; i++) eng->glassMipViews[i] = live->glassMipViews[i];
    eng->bucketW = live->bucketW;
    eng->bucketH = live->bucketH;
    eng->targetAllocCount = live->targetAllocCount;
    eng->sceneCacheValid = live->sceneCacheValid;
    eng->cachedSceneHash = live->cachedSceneHash;
    eng->cachedSceneW = live->cachedSceneW;
    eng->cachedSceneH = live->cachedSceneH;
    eng->cachedBlurMips = live->cachedBlurMips;
    if (live->wasVolatile) bk_apply_volatile(eng, YES);
    eng->lastGpuMs = live->lastGpuMs;
    eng->lastGpuValid = live->lastGpuValid;
}

// The pixels a pocket can touch: past its step edge the mask is gone after three and a half sigmas.
static MTLScissorRect bk_pocket_reach(const BkScrollEdgePocketUniforms *pu, uint32_t w, uint32_t h) {
    float scale = fmaxf(pu->backing_scale, 1.0f);
    float feather = 3.5f * fmaxf(pu->mask_sigma_pt, 10.0f);
    float x0 = pu->area.x, y0 = pu->area.y, x1 = x0 + pu->area.z, y1 = y0 + pu->area.w;
    switch ((uint32_t)pu->edge) {
        case BK_POCKET_EDGE_TOP:    x0 = 0.0f; x1 = (float)w / scale; y0 = 0.0f; y1 = pu->cutoff_pt + feather; break;
        case BK_POCKET_EDGE_BOTTOM: y0 = pu->cutoff_pt - feather; break;
        case BK_POCKET_EDGE_LEFT:   x1 = pu->cutoff_pt + feather; break;
        case BK_POCKET_EDGE_RIGHT:  x0 = pu->cutoff_pt - feather; break;
        default:                    x0 -= feather; y0 -= feather; x1 += feather; y1 += feather; break;
    }
    float left = fminf(fmaxf(floorf(x0 * scale), 0.0f), (float)w), right = fminf(fmaxf(ceilf(x1 * scale), 0.0f), (float)w);
    float top = fminf(fmaxf(floorf(y0 * scale), 0.0f), (float)h), bottom = fminf(fmaxf(ceilf(y1 * scale), 0.0f), (float)h);
    if (!(right > left) || !(bottom > top)) return (MTLScissorRect){ 0, 0, 0, 0 };
    return (MTLScissorRect){ (NSUInteger)left, (NSUInteger)top, (NSUInteger)(right - left), (NSUInteger)(bottom - top) };
}

static uint32_t bk_encode_frame_to_texture(
    BkMetalEngine *eng,
    id<MTLCommandBuffer> cmdBuf,
    id<MTLTexture> dstTex,
    uint64_t surfaceKey,
    const BkFrameHeader *hdr,
    const BkUIInstance *ui, size_t ui_count,
    const BkCardInstance *cards, size_t card_count,
    const BkGlyphInstance *glyphs, size_t glyph_count,
    const BkCutoutUniforms *cutouts, size_t cutout_count
) {
    uint32_t pxW = (uint32_t)dstTex.width;
    uint32_t pxH = (uint32_t)dstTex.height;
    uint32_t slot = eng->ringIdx % BK_RING_SLOTS;
    bk_retire_ring_slot(eng, slot);
    eng->ringIdx++;

    id<MTLBuffer> uiBuf = nil;
    if (ui_count > 0 && ui) {
        size_t nb = ui_count * sizeof(BkUIInstance);
        uiBuf = bk_ensure_ring_buf(eng->device, &eng->uiRing[slot], &eng->uiRingCap[slot], nb);
        memcpy(uiBuf.contents, ui, nb);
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
        bk_pack_glyphs(&eng->atlas, hdr, BK_LAYER_COUNT, glyphs, dstG);
        glyphsPacked = dstG;
    }

    BOOL needsBlur = (hdr->flags & BK_FRAME_NEEDS_BLUR) != 0;
    BOOL drawBackdrop = (hdr->flags & BK_FRAME_DRAW_BACKDROP) != 0;
    BOOL hasPocket = (hdr->flags & BK_FRAME_SCROLL_POCKET) != 0;
    BOOL opaqueBackdrop = drawBackdrop && bk_pso(BK_PSO_BACKDROP) && (hdr->backdrop.base_color.w >= 0.999f);
    uint32_t blurMips = (hdr->flags & BK_FRAME_BLUR_MIPS_MASK) >> BK_FRAME_BLUR_MIPS_SHIFT;
    if (blurMips == 0 || blurMips > 6) blurMips = 6;

    uint32_t drawCalls = 0;
    BOOL offscreen = bk_surface_is_offscreen(surfaceKey);
    BkEngineProbe *probe = offscreen ? NULL : bk_probe(eng);

    if (!needsBlur) {
        if (probe) {
            probe->path = BK_PROBE_SINGLE_PASS;
            probe->causes = BK_SCENE_REUSED;
        }
        // Fast single-pass path (zero offscreen targets allocated)
        BkUIFrameUniforms frameU;
        memset(&frameU, 0, sizeof(frameU));
        frameU.resolution = (BkVec2){ (float)pxW, (float)pxH };
        frameU.uvScale = (BkVec2){ 1.0f, 1.0f };
        frameU.aux = (BkVec4){ 5.0f - hdr->era_progress, hdr->is_light_mode, hdr->backing_scale, hdr->era_timeline };
        frameU.stage3D0 = hdr->stage_3d[0];
        frameU.stage3D1 = hdr->stage_3d[1];
        frameU.stage3D2 = hdr->stage_3d[2];

        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = dstTex;
        rp.colorAttachments[0].loadAction = opaqueBackdrop ? MTLLoadActionDontCare : MTLLoadActionClear;
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        rp.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 0.0);

        id<MTLRenderCommandEncoder> enc = [cmdBuf renderCommandEncoderWithDescriptor:rp];
        [enc setViewport:(MTLViewport){ 0, 0, (double)pxW, (double)pxH, 0.0, 1.0 }];

        if (drawBackdrop && bk_pso(BK_PSO_BACKDROP)) {
            BkBackdropUniforms bu = hdr->backdrop;
            bu.resolution = (BkVec2){ (float)pxW, (float)pxH };
            [enc setRenderPipelineState:bk_pso(BK_PSO_BACKDROP)];
            [enc setFragmentBytes:&bu length:sizeof(bu) atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            drawCalls++;
        }

        for (int l = 0; l <= 2; l++) {
            bk_encode_layer(eng, enc, l, hdr, &frameU, uiBuf, cardBuf, cards, glyphBuf, glyphsPacked, nil, nil, &drawCalls);
        }

        if (cutout_count > 0 && cutouts && bk_pso(BK_PSO_CUTOUT)) {
            [enc setRenderPipelineState:bk_pso(BK_PSO_CUTOUT)];
            for (size_t c = 0; c < cutout_count; c++) {
                BkCutoutUniforms cu = cutouts[c];
                cu.resolution = (BkVec2){ (float)pxW, (float)pxH };
                [enc setFragmentBytes:&cu length:sizeof(cu) atIndex:0];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                drawCalls++;
            }
        }

        for (int l = 3; l < BK_LAYER_COUNT; l++) {
            bk_encode_layer(eng, enc, l, hdr, &frameU, uiBuf, cardBuf, cards, glyphBuf, glyphsPacked, nil, nil, &drawCalls);
        }

        [enc endEncoding];
        return drawCalls;
    }

    // Multi-pass O(1) Optical Liquid Glass pipeline (with Pass 0+1 static-scene caching & 1-encoder Compute Blur!)
    uint32_t targetsBefore = eng->targetAllocCount;
    bk_ensure_offscreen_targets(eng, pxW, pxH);
    if (probe && eng->targetAllocCount != targetsBefore) bk_probe_scene_lost(eng, BK_SCENE_TARGETS);
    BkVec2 uvScale = (BkVec2){ (float)pxW / (float)eng->bucketW, (float)pxH / (float)eng->bucketH };

    BkUIFrameUniforms frameU;
    memset(&frameU, 0, sizeof(frameU));
    frameU.resolution = (BkVec2){ (float)pxW, (float)pxH };
    frameU.uvScale = uvScale;
    frameU.aux = (BkVec4){ 5.0f - hdr->era_progress, hdr->is_light_mode, hdr->backing_scale, hdr->era_timeline };
    frameU.stage3D0 = hdr->stage_3d[0];
    frameU.stage3D1 = hdr->stage_3d[1];
    frameU.stage3D2 = hdr->stage_3d[2];

    // Hash background scene (backdrop sans unused time + layers 0..2 + textureVersion + uniforms).
    // Bypass cache whenever layers 0..2 include a live hardware video card (mediaMode == 2).
    BOOL hasBgVideo = NO;
    BkSceneKey key = {.surface = surfaceKey, .texture_version = eng->textureVersion, .px_w = pxW, .px_h = pxH,
                      .atlas_resets = eng->atlas.reset_count, .blur_mips = blurMips};
    uint64_t sceneHash = 14695981039346656037ULL ^ surfaceKey;
    sceneHash *= 1099511628211ULL;
    {
        uint32_t meta[8] = {
            pxW, pxH,
            (uint32_t)(drawBackdrop ? 1u : 0u),
            (uint32_t)(opaqueBackdrop ? 1u : 0u),
            eng->atlas.reset_count,
            (uint32_t)lroundf(hdr->era_progress * 100.0f) ^ ((uint32_t)(hdr->is_light_mode > 0.5f) << 16),
            (uint32_t)lroundf(hdr->backing_scale * 100.0f),
            (uint32_t)lroundf(hdr->era_timeline * 100.0f)
        };
        key.appearance = (uint32_t)bk_fnv1a64(meta + 5, 3 * sizeof(meta[0]));
        sceneHash ^= bk_fnv1a64(meta, sizeof(meta));
        sceneHash *= 1099511628211ULL;
        sceneHash ^= bk_fnv1a64(&eng->textureVersion, sizeof(eng->textureVersion));
        sceneHash *= 1099511628211ULL;
        key.stage_3d = bk_fnv1a64(&hdr->stage_3d, sizeof(hdr->stage_3d));
        sceneHash ^= key.stage_3d;
        sceneHash *= 1099511628211ULL;
        key.liquid_field = bk_fnv1a64(&hdr->liquid_field, sizeof(hdr->liquid_field));
        sceneHash ^= key.liquid_field;
        sceneHash *= 1099511628211ULL;
        if (drawBackdrop) {
            BkBackdropUniforms buHash = hdr->backdrop;
            buHash.time = 0.0f; // Backdrop shader does not depend on time
            key.backdrop = bk_fnv1a64(&buHash, sizeof(buHash));
            sceneHash ^= key.backdrop;
            sceneHash *= 1099511628211ULL;
        }
        const BkUIInstance *uiPtr = uiBuf ? (const BkUIInstance *)uiBuf.contents : NULL;
        const BkCardInstance *cardPtr = cardBuf ? (const BkCardInstance *)cardBuf.contents : NULL;
        const BkGlyphInstance *glPtr = glyphBuf ? (const BkGlyphInstance *)glyphBuf.contents : NULL;
        for (int l = 0; l <= 2; l++) {
            uint64_t before = sceneHash;
            sceneHash = 14695981039346656037ULL;
            uint32_t uc = hdr->ui_layer_count[l];
            uint32_t cc = hdr->card_layer_count[l];
            uint32_t gc = hdr->glyph_layer_count[l];
            uint32_t lc[3] = { uc, cc, gc };
            sceneHash ^= bk_fnv1a64(lc, sizeof(lc));
            sceneHash *= 1099511628211ULL;
            if (uc > 0 && uiPtr) {
                sceneHash ^= bk_fnv1a64(uiPtr + hdr->ui_layer_offset[l], (size_t)uc * sizeof(BkUIInstance));
                sceneHash *= 1099511628211ULL;
            }
            if (cc > 0 && cardPtr) {
                const BkCardInstance *layerCards = cardPtr + hdr->card_layer_offset[l];
                for (uint32_t ci = 0; ci < cc; ci++) {
                    if (layerCards[ci].params2.x > 1.5f && layerCards[ci].params2.x < 2.5f) {
                        hasBgVideo = YES;
                        break;
                    }
                }
                sceneHash ^= bk_fnv1a64(layerCards, (size_t)cc * sizeof(BkCardInstance));
                sceneHash *= 1099511628211ULL;
            }
            if (gc > 0 && glPtr) {
                sceneHash ^= bk_fnv1a64(glPtr + hdr->glyph_layer_offset[l], (size_t)gc * sizeof(BkGlyphInstance));
                sceneHash *= 1099511628211ULL;
            }
            key.layer[l] = sceneHash;
            sceneHash = (before ^ key.layer[l]) * 1099511628211ULL;
        }
    }

    BOOL canReuseScene = (!hasBgVideo &&
                          eng->sceneCacheValid &&
                          eng->cachedSceneHash == sceneHash &&
                          eng->cachedSceneW == pxW &&
                          eng->cachedSceneH == pxH &&
                          blurMips <= eng->cachedBlurMips &&
                          eng->sceneTex != nil &&
                          eng->glassMipTex != nil);
    key.has_background_video = hasBgVideo;
    if (probe) bk_probe_note_scene(eng, &key, canReuseScene);

    if (!canReuseScene) {
        // Pass 0: Scene Capture (Backdrop + Layers 0..2 -> sceneTex)
        {
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = eng->sceneTex;
            rp.colorAttachments[0].loadAction = opaqueBackdrop ? MTLLoadActionDontCare : MTLLoadActionClear;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            rp.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 0.0);

            id<MTLRenderCommandEncoder> enc = [cmdBuf renderCommandEncoderWithDescriptor:rp];
            [enc setViewport:(MTLViewport){ 0, 0, (double)pxW, (double)pxH, 0.0, 1.0 }];

            if (drawBackdrop && bk_pso(BK_PSO_BACKDROP)) {
                BkBackdropUniforms bu = hdr->backdrop;
                bu.resolution = (BkVec2){ (float)pxW, (float)pxH };
                [enc setRenderPipelineState:bk_pso(BK_PSO_BACKDROP)];
                [enc setFragmentBytes:&bu length:sizeof(bu) atIndex:0];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                drawCalls++;
            }

            for (int l = 0; l <= 2; l++) {
                bk_encode_layer(eng, enc, l, hdr, &frameU, uiBuf, cardBuf, cards, glyphBuf, glyphsPacked, nil, nil, &drawCalls);
            }
            [enc endEncoding];
        }

        // Pass 1: Single-Encoder Compute Blur Pyramid (guarded by Apple4 non-uniform threadgroup support)
        if (bk_pso(BK_PSO_BLUR_COPY) && bk_pso(BK_PSO_BLUR_DOWN)) {
            id<MTLComputeCommandEncoder> cenc = [cmdBuf computeCommandEncoder];
            MTLSize tg = MTLSizeMake(8, 8, 1);

            // Mip 0: 4-tap bilinear box downsample from sceneTex -> glassMipViews[0]
            {
                id<MTLTexture> dstMip = eng->glassMipViews[0];
                BkBlurUniforms blu = {
                    .texelSize = { 1.0f / (float)eng->bucketW, 1.0f / (float)eng->bucketH },
                    .maxUV = uvScale,
                    .offset = 1.0f,
                };
                [cenc setComputePipelineState:bk_pso(BK_PSO_BLUR_COPY)];
                [cenc setBytes:&blu length:sizeof(blu) atIndex:0];
                [cenc setTexture:eng->sceneTex atIndex:0];
                [cenc setTexture:dstMip atIndex:1];
                [cenc dispatchThreads:MTLSizeMake(dstMip.width, dstMip.height, 1) threadsPerThreadgroup:tg];
                drawCalls++;
            }

            // Mips 1..(blurMips-1): 13-tap calibrated Apple Gaussian downsample
            [cenc setComputePipelineState:bk_pso(BK_PSO_BLUR_DOWN)];
            for (int m = 1; m < (int)blurMips; m++) {
                [cenc memoryBarrierWithScope:MTLBarrierScopeTextures];
                id<MTLTexture> srcMip = eng->glassMipViews[m - 1];
                id<MTLTexture> dstMip = eng->glassMipViews[m];
                BkBlurUniforms blu = {
                    .texelSize = { 1.0f / (float)srcMip.width, 1.0f / (float)srcMip.height },
                    .maxUV = uvScale,
                    .offset = 1.0f,
                };
                [cenc setBytes:&blu length:sizeof(blu) atIndex:0];
                [cenc setTexture:srcMip atIndex:0];
                [cenc setTexture:dstMip atIndex:1];
                [cenc dispatchThreads:MTLSizeMake(dstMip.width, dstMip.height, 1) threadsPerThreadgroup:tg];
                drawCalls++;
            }
            [cenc endEncoding];
        } else if (bk_pso(BK_PSO_BLUR_COPY_RENDER) && bk_pso(BK_PSO_BLUR_DOWN_RENDER)) {
            // Fallback render-pass blur pyramid
            id<MTLTexture> dstMip0 = eng->glassMipViews[0];
            MTLRenderPassDescriptor *rp0 = [MTLRenderPassDescriptor renderPassDescriptor];
            rp0.colorAttachments[0].texture = dstMip0;
            rp0.colorAttachments[0].loadAction = MTLLoadActionDontCare;
            rp0.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> enc0 = [cmdBuf renderCommandEncoderWithDescriptor:rp0];
            [enc0 setViewport:(MTLViewport){ 0, 0, (double)dstMip0.width, (double)dstMip0.height, 0.0, 1.0 }];
            [enc0 setRenderPipelineState:bk_pso(BK_PSO_BLUR_COPY_RENDER)];
            BkBlurUniforms blu0 = { .texelSize = { 1.0f / (float)eng->bucketW, 1.0f / (float)eng->bucketH }, .maxUV = uvScale, .offset = 1.0f };
            [enc0 setFragmentBytes:&blu0 length:sizeof(blu0) atIndex:0];
            [enc0 setFragmentTexture:eng->sceneTex atIndex:0];
            [enc0 drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            drawCalls++;
            [enc0 endEncoding];
            for (int m = 1; m < (int)blurMips; m++) {
                id<MTLTexture> srcMip = eng->glassMipViews[m - 1];
                id<MTLTexture> dstMip = eng->glassMipViews[m];
                MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
                rp.colorAttachments[0].texture = dstMip;
                rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
                rp.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLRenderCommandEncoder> enc = [cmdBuf renderCommandEncoderWithDescriptor:rp];
                [enc setViewport:(MTLViewport){ 0, 0, (double)dstMip.width, (double)dstMip.height, 0.0, 1.0 }];
                [enc setRenderPipelineState:bk_pso(BK_PSO_BLUR_DOWN_RENDER)];
                BkBlurUniforms blu = { .texelSize = { 1.0f / (float)srcMip.width, 1.0f / (float)srcMip.height }, .maxUV = uvScale, .offset = 1.0f };
                [enc setFragmentBytes:&blu length:sizeof(blu) atIndex:0];
                [enc setFragmentTexture:srcMip atIndex:0];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                drawCalls++;
                [enc endEncoding];
            }
        }

        eng->sceneCacheValid = YES;
        eng->cachedSceneHash = sceneHash;
        eng->cachedSceneW = pxW;
        eng->cachedSceneH = pxH;
        eng->cachedBlurMips = blurMips;
    }

    // Pass 2: Composite into dstTex (Blit sceneTex -> ScrollEdgePockets -> Cutouts -> Layers 3..5)
    {
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = dstTex;
        rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;

        id<MTLRenderCommandEncoder> enc = [cmdBuf renderCommandEncoderWithDescriptor:rp];
        [enc setViewport:(MTLViewport){ 0, 0, (double)pxW, (double)pxH, 0.0, 1.0 }];

        // 2a. Crisp blit of sceneTex
        [enc setRenderPipelineState:bk_pso(BK_PSO_BLIT)];
        BkBlitUniforms bl = { .uvScale = uvScale, .pad = { 0.0f, 0.0f } };
        [enc setFragmentBytes:&bl length:sizeof(bl) atIndex:0];
        [enc setFragmentTexture:eng->sceneTex atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        drawCalls++;

        // 2b. Scroll-edge pockets: soft blur veils at the edges and around floating glass, each scissored to what it reaches.
        // Every draw takes all of them and writes the finished pixel, so the order says nothing where two overlap.
        // They come before the cutouts, so their tint never fills a window that was cut into the page.
        uint32_t pocketCount = hasPocket && bk_pso(BK_PSO_SCROLL_POCKET) ? MIN(hdr->pocket_count, (uint32_t)BK_POCKET_MAX) : 0u;
        if (pocketCount > 0) {
            BkScrollEdgePocketUniforms pockets[BK_POCKET_MAX];
            for (uint32_t p = 0; p < pocketCount; p++) {
                pockets[p] = hdr->pockets[p];
                pockets[p].resolution = (BkVec2){ (float)pxW, (float)pxH };
                pockets[p].uv_scale = uvScale;
            }
            [enc setRenderPipelineState:bk_pso(BK_PSO_SCROLL_POCKET)];
            [enc setFragmentBytes:pockets length:sizeof(pockets[0]) * pocketCount atIndex:0];
            [enc setFragmentBytes:&pocketCount length:sizeof(pocketCount) atIndex:1];
            [enc setFragmentTexture:eng->glassMipTex atIndex:0];
            [enc setFragmentTexture:eng->sceneTex atIndex:1];
            for (uint32_t p = 0; p < pocketCount; p++) {
                MTLScissorRect reach = bk_pocket_reach(&pockets[p], pxW, pxH);
                if (!reach.width || !reach.height) continue;
                [enc setScissorRect:reach];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                drawCalls++;
            }
            [enc setScissorRect:(MTLScissorRect){ 0, 0, pxW, pxH }];
        }

        // 2c. Behind-window SDF erase cutouts
        if (cutout_count > 0 && cutouts && bk_pso(BK_PSO_CUTOUT)) {
            [enc setRenderPipelineState:bk_pso(BK_PSO_CUTOUT)];
            for (size_t c = 0; c < cutout_count; c++) {
                BkCutoutUniforms cu = cutouts[c];
                cu.resolution = (BkVec2){ (float)pxW, (float)pxH };
                [enc setFragmentBytes:&cu length:sizeof(cu) atIndex:0];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                drawCalls++;
            }
        }

        // 2d. Layers 3..5 (glassChrome, promotedCard, overlay) with full Liquid Glass & GlyphVibrancy
        for (int l = 3; l < BK_LAYER_COUNT; l++) {
            bk_encode_layer(eng, enc, l, hdr, &frameU, uiBuf, cardBuf, cards, glyphBuf, glyphsPacked, eng->glassMipTex, eng->sceneTex, &drawCalls);
        }

        [enc endEncoding];
    }

    return drawCalls;
}

static NSString *const kBKLayerResting = @"bkResting";
static NSString *const kBKLayerHasPresented = @"bkHasPresented";

static id<CAMetalDrawable> bk_next_drawable(BkMetalEngine *eng, CAMetalLayer *layer) {
    id<CAMetalDrawable> drawable = [layer nextDrawable];
#if !TARGET_OS_IPHONE
    IOSurfaceRef surface = drawable.texture.iosurface;
    if (surface) {
        if (!eng->layerBuffers) eng->layerBuffers = [NSMapTable weakToStrongObjectsMapTable];
        BKLayerBuffers *b = [eng->layerBuffers objectForKey:layer];
        if (!b) {
            b = [BKLayerBuffers new];
            [eng->layerBuffers setObject:b forKey:layer];
        }
        [b handedOut:(__bridge IOSurface *)surface];
    }
#else
    (void)eng;
#endif
    return drawable;
}

/// Gives back the memory of a Metal layer that has nothing to show but `color`.
///
/// `contents` of a CAMetalLayer is the queue its drawables arrive in. Clearing it frees the memory too, but
/// no later frame ever shows: the page stays blank for good. One tiny frame pushes the big one out instead.
void bk_metal_rest_layer(BkMetalEngine *eng, CAMetalLayer *layer, CGColorRef color) {
    if (!layer) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
#if TARGET_OS_IPHONE
    // On iOS, BKIOSCanvasView hosts `layer` as a child CAMetalLayer sublayer of a plain CALayer.
    // Hiding the resting Metal layer removes its CAImageQueue from backboardd's compositor while
    // keeping `contents` intact so the next real frame always appears cleanly. Paint any resting
    // solid colour onto the backing CALayer (`layer.superlayer`) instead.
    if (layer.superlayer) {
        if (!CGColorEqualToColor(layer.superlayer.backgroundColor, color)) {
            layer.superlayer.backgroundColor = color;
        }
    }
    if (layer.backgroundColor != NULL) layer.backgroundColor = NULL;
#else
    if (!CGColorEqualToColor(layer.backgroundColor, color)) layer.backgroundColor = color;
    // In place of the Metal layer, which would show its last frame from before that for a moment.
    BKStepSurface *step = bk_active_step(eng, layer);
    if (step) {
        [[eng->layerBuffers objectForKey:layer] wake];
        [step show:nil color:color over:layer];
        [step cover:layer];
        [step trim];
    }
#endif
    if (layer.drawableSize.width > 1.5 || layer.drawableSize.height > 1.5) {
        layer.drawableSize = CGSizeMake(1.0, 1.0);
    }
    BOOL needsEvict = (eng != NULL && ![layer valueForKey:kBKLayerResting]);
#if TARGET_OS_IPHONE
    // A brand-new CAMetalLayer that has never presented holds no drawables; skip the 1x1 clear
    // pass so cold launches and occluded root canvases never allocate a CAImageQueue.
    if (needsEvict && ![layer valueForKey:kBKLayerHasPresented]) {
        needsEvict = NO;
        [layer setValue:@YES forKey:kBKLayerResting];
    }
#endif
    if (needsEvict) {
        [layer setValue:@YES forKey:kBKLayerResting];
        @autoreleasepool {
            id<CAMetalDrawable> drawable = bk_next_drawable(eng, layer);
            id<MTLCommandBuffer> cmd = drawable ? [eng->queue commandBuffer] : nil;
            if (cmd) {
                double c[4] = { 0.0, 0.0, 0.0, 0.0 };
                if (color && CGColorGetNumberOfComponents(color) == 4) {
                    const CGFloat *f = CGColorGetComponents(color);
                    for (int i = 0; i < 4; i++) c[i] = (double)f[i];
                }
                MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
                rp.colorAttachments[0].texture = drawable.texture;
                rp.colorAttachments[0].loadAction = MTLLoadActionClear;
                rp.colorAttachments[0].storeAction = MTLStoreActionStore;
                rp.colorAttachments[0].clearColor = MTLClearColorMake(c[0] * c[3], c[1] * c[3], c[2] * c[3], c[3]);
                [[cmd renderCommandEncoderWithDescriptor:rp] endEncoding];
                layer.presentsWithTransaction = YES;
                g_probeTotals.gpu_submissions++;
                [cmd commit];
                [cmd waitUntilScheduled];
                [drawable present];
            }
        }
    }
#if TARGET_OS_IPHONE
    if (!layer.hidden) layer.hidden = YES;
#endif
    [CATransaction commit];
}

uint32_t bk_metal_present_layer(BkMetalEngine *eng,
                                CAMetalLayer *layer,
                                BOOL sync_tx,
                                const BkFrameHeader *hdr,
                                const BkUIInstance *ui, size_t ui_count,
                                const BkCardInstance *cards, size_t card_count,
                                const BkGlyphInstance *glyphs, size_t glyph_count,
                                const BkCutoutUniforms *cutouts, size_t cutout_count) {
    if (!eng || !hdr || !layer) return 0;
    if (bk_engine_is_hidden(eng)) {
        g_probeTotals.presents_refused++;
        return 0; // the host asks for a frame when the window shows again
    }

    if (eng->isVolatile) {
        bk_metal_set_volatile(eng, NO);
    }

    double t0 = CACurrentMediaTime();
    uint32_t slot = eng->ringIdx % BK_RING_SLOTS;

    // Zero-drawable fast path for tiled-scroll pages whose main canvas is empty or a single
    // full-viewport flat solid background rect: use CALayer.backgroundColor instead of allocating
    // 2 full-window CAMetalLayer IOSurface drawables (saves 6-25 MB of physical footprint!).
    float effScale = fmaxf(1.0f, hdr->backing_scale);
    float wantPxW = fmaxf(1.0f, roundf(hdr->width_pt * effScale));
    float wantPxH = fmaxf(1.0f, roundf(hdr->height_pt * effScale));
    if (bk_tiled_scroll_wanted() &&
        (hdr->flags & (BK_FRAME_NEEDS_BLUR | BK_FRAME_DRAW_BACKDROP | BK_FRAME_SCROLL_POCKET)) == 0u &&
        card_count == 0 && glyph_count == 0 && cutout_count == 0) {
        BOOL canSkipDrawable = NO;
        BOOL hasSolidBg = NO;
        CGFloat bgComps[4] = { 0.0, 0.0, 0.0, 0.0 };
        if (ui_count == 0) {
            canSkipDrawable = YES;
        } else if (ui_count == 1 && ui) {
            const BkUIInstance *u0 = &ui[0];
            if (fabsf(u0->params0.z) < 0.5f &&
                u0->params0.x <= 0.5f &&
                u0->params0.y <= 0.5f &&
                u0->rect.x <= 1.0f && u0->rect.y <= 1.0f &&
                u0->rect.z >= wantPxW - 1.5f && u0->rect.w >= wantPxH - 1.5f) {
                canSkipDrawable = YES;
                hasSolidBg = YES;
                bgComps[0] = (CGFloat)u0->fill_color.x;
                bgComps[1] = (CGFloat)u0->fill_color.y;
                bgComps[2] = (CGFloat)u0->fill_color.z;
                bgComps[3] = (CGFloat)(u0->fill_color.w * u0->params0.w);
            }
        }
        if (canSkipDrawable) {
            CGColorSpaceRef cs = hasSolidBg ? CGColorSpaceCreateWithName(kCGColorSpaceSRGB) : NULL;
            CGColorRef cg = cs ? CGColorCreate(cs, bgComps) : NULL;
            bk_metal_rest_layer(eng, layer, cg);
#if !TARGET_OS_IPHONE
            eng->presentPath = BK_PRESENT_FLAT;
#endif
            if (cg) CGColorRelease(cg);
            if (cs) CGColorSpaceRelease(cs);
            eng->lastCpuMs = (CACurrentMediaTime() - t0) * 1000.0;
            eng->lastDrawCalls = 0u;
            bk_probe_note_frame(eng, -1, 0u, eng->lastCpuMs);
            return 1;
        }
    }
#if TARGET_OS_IPHONE
    BOOL wasHidden = layer.hidden;
    if (wasHidden) sync_tx = YES;
    // Wrap unhiding + drawableSize + synchronous present in one disabled-actions transaction
    // so CoreAnimation reveals the layer atomically with its brand-new frame (never a 1x1 flash).
    if (wasHidden) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        layer.hidden = NO;
    }
#endif
    if (layer.backgroundColor != NULL ||
        fabs(layer.drawableSize.width - (double)wantPxW) > 1.5 ||
        fabs(layer.drawableSize.height - (double)wantPxH) > 1.5) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        layer.backgroundColor = NULL;
        layer.drawableSize = CGSizeMake((CGFloat)wantPxW, (CGFloat)wantPxH);
        [CATransaction commit];
    }

    @autoreleasepool {
        id<CAMetalDrawable> drawable = nil;
        id<MTLTexture> target = nil;
#if !TARGET_OS_IPHONE
        IOSurface *surface = nil;
        BKStepSurface *step = nil;
        BKStepSurface *leaving = sync_tx ? nil : bk_active_step(eng, layer);
        if (leaving && !leaving->takes) sync_tx = YES; // this frame still goes the way of the last one
        if (sync_tx) {
            step = [eng->stepSurfaces objectForKey:layer];
            if (!step) {
                step = [BKStepSurface new];
                if (!eng->stepSurfaces) eng->stepSurfaces = [NSMapTable weakToStrongObjectsMapTable];
                [eng->stepSurfaces setObject:step forKey:layer];
            }
            target = [step textureOn:eng->device size:layer.drawableSize surface:&surface];
            // A fallback drawable would be invisible behind the previous step. Keep that frame and ask for a retry.
            if (!target && step && step->active) return 0;
        }
        if (!target) {
            surface = nil;
            double tw0 = CACurrentMediaTime();
            drawable = bk_next_drawable(eng, layer);
            eng->lastWaitMs += (CACurrentMediaTime() - tw0) * 1000.0;
            target = drawable.texture;
        }
#else
        double tw0 = CACurrentMediaTime();
        drawable = bk_next_drawable(eng, layer);
        eng->lastWaitMs += (CACurrentMediaTime() - tw0) * 1000.0;
        target = drawable.texture;
#endif
        if (!target) {
#if TARGET_OS_IPHONE
            if (wasHidden) {
                layer.hidden = YES;
                [CATransaction commit];
            }
#endif
            return 0;
        }
        id<MTLCommandBuffer> cmdBuf = [eng->queue commandBuffer];
        if (!cmdBuf) {
#if TARGET_OS_IPHONE
            if (wasHidden) {
                layer.hidden = YES;
                [CATransaction commit];
            }
#endif
            return 0;
        }

        uint32_t draws = bk_encode_frame_to_texture(
            eng, cmdBuf, target, (uint64_t)(uintptr_t)layer, hdr,
            ui, ui_count, cards, card_count, glyphs, glyph_count, cutouts, cutout_count
        );

        // Zero-allocation MTLSharedEvent ring retirement (no per-frame ObjC completion block!)
        if (eng->ringEvent) {
            uint64_t fenceVal = ++eng->nextFenceVal;
            [cmdBuf encodeSignalEvent:eng->ringEvent value:fenceVal];
            eng->slotFenceVal[slot] = fenceVal;
        }
        eng->slotCmdBuf[slot] = cmdBuf;
        g_probeTotals.gpu_submissions++;

#if !TARGET_OS_IPHONE
        eng->presentPath = surface ? BK_PRESENT_STEP : BK_PRESENT_DRAWABLE;
        if (surface) {
            [cmdBuf commit];
            // Done, not only scheduled: the window server would wait for the rest, and with it every window on screen.
            [cmdBuf waitUntilCompleted];
            [step show:surface color:NULL over:layer];
            BKLayerBuffers *under = [eng->layerBuffers objectForKey:layer];
            if (leaving) {
                [under wake];
                if (leaving->peeksSince == 0.0) {
                    [leaving letPeek:layer];
                } else if (CACurrentMediaTime() - leaving->triedAt > 0.25) {
                    layer.presentsWithTransaction = NO;
                    [leaving try:bk_next_drawable(eng, layer) on:eng->queue];
                }
            } else {
                [step cover:layer];
                // Its last drawables are off the screen by now. Two ways of showing must not cost the memory of both.
                if (step->covering > 4 && under && !under->covered) (void)[under restCovered:YES];
            }
        } else if (sync_tx) {
            layer.presentsWithTransaction = YES;
            [cmdBuf commit];
            [cmdBuf waitUntilScheduled];
            [drawable present];
        } else {
            if (layer.presentsWithTransaction) {
                layer.presentsWithTransaction = NO;
            }
            [leaving handBackTo:layer after:drawable];
            [cmdBuf presentDrawable:drawable];
            [cmdBuf commit];
        }
#else
        if (eng->presentHook && eng->presentHookToken != 0u &&
            (!eng->presentHookLayer || eng->presentHookLayer == layer)) {
            BkMetalPresentHookFn hook = eng->presentHook;
            uint64_t tok = eng->presentHookToken;
            eng->presentHookToken = 0u;
#if !TARGET_OS_SIMULATOR
            [drawable addPresentedHandler:^(id<MTLDrawable> d) {
                // presentedTime == 0.0 means the frame was never presented on screen;
                // pass -2.0 sentinel so BKScrollLog counts it as a dropped frame (never fabricate a timestamp!).
                double pt = (d.presentedTime > 0.0) ? d.presentedTime : -2.0;
                hook(tok, pt, -1.0);
            }];
            [cmdBuf addCompletedHandler:^(id<MTLCommandBuffer> cb) {
                double gms = (cb.GPUEndTime > cb.GPUStartTime && cb.GPUStartTime > 0.0)
                    ? (cb.GPUEndTime - cb.GPUStartTime) * 1000.0
                    : 0.0;
                hook(tok, -1.0, gms);
            }];
#else
            [cmdBuf addCompletedHandler:^(id<MTLCommandBuffer> cb) {
                double pt = (cb.GPUEndTime > 0.0) ? cb.GPUEndTime : CACurrentMediaTime();
                double gms = (cb.GPUEndTime > cb.GPUStartTime && cb.GPUStartTime > 0.0)
                    ? (cb.GPUEndTime - cb.GPUStartTime) * 1000.0
                    : 0.0;
                hook(tok, pt, gms);
            }];
#endif
        }
        if (sync_tx) {
            layer.presentsWithTransaction = YES;
            [cmdBuf commit];
            [cmdBuf waitUntilScheduled];
            [drawable present];
        } else {
            if (layer.presentsWithTransaction) {
                layer.presentsWithTransaction = NO;
            }
            [cmdBuf presentDrawable:drawable];
            [cmdBuf commit];
        }
        if (wasHidden) {
            [CATransaction commit];
        }
#endif
        if ([layer valueForKey:kBKLayerResting]) [layer setValue:nil forKey:kBKLayerResting];
        if (![layer valueForKey:kBKLayerHasPresented]) [layer setValue:@YES forKey:kBKLayerHasPresented];

        double t1 = CACurrentMediaTime();
        eng->lastCpuMs = (t1 - t0) * 1000.0;
        eng->lastDrawCalls = draws;
        bk_probe_note_frame(eng, (int)slot, draws, eng->lastCpuMs);
        double dt = t1 - eng->lastFrameTime;
        eng->lastFrameTime = t1;
        if (dt > 0.0005 && dt < 0.5) {
            double instFps = 1.0 / dt;
            eng->smoothedFps = (eng->smoothedFps < 1.0) ? instFps : (eng->smoothedFps * 0.85 + instFps * 0.15);
        }
    }
    return 1;
}

void bk_metal_trim_step(BkMetalEngine *eng) {
#if !TARGET_OS_IPHONE
    if (!eng) return;
    for (BKStepSurface *s in eng->stepSurfaces.objectEnumerator) [s trim];
#else
    (void)eng;
#endif
}

#if !TARGET_OS_IPHONE
BkPresentPath bk_metal_present_path(BkMetalEngine *eng) { return eng->presentPath; }

void bk_metal_fit_layer(BkMetalEngine *eng, CAMetalLayer *layer, CGRect bounds) {
    BKStepSurface *step = eng ? bk_active_step(eng, layer) : nil;
    if (step) [step fit:layer to:bounds];
    else layer.frame = bounds;
}

void bk_metal_forget_layer(BkMetalEngine *eng, CAMetalLayer *layer) {
    if (!eng || !layer) return;
    [eng->stepSurfaces removeObjectForKey:layer];
    [eng->layerBuffers removeObjectForKey:layer];
}
#endif

void bk_metal_set_present_hook(BkMetalEngine *eng, BkMetalPresentHookFn fn, uint64_t frame_token, CAMetalLayer *target_layer) {
    if (!eng) return;
    eng->presentHook = fn;
    eng->presentHookToken = frame_token;
    eng->presentHookLayer = target_layer;
}

double bk_metal_take_last_wait_ms(BkMetalEngine *eng) {
    if (!eng) return 0.0;
    double w = eng->lastWaitMs;
    eng->lastWaitMs = 0.0;
    return w;
}

static int bk_cmp_double_asc(const void *a, const void *b) {
    double da = *(const double *)a;
    double db = *(const double *)b;
    return (da < db) ? -1 : ((da > db) ? 1 : 0);
}

static int bk_cmp_i32_asc(const void *a, const void *b) {
    int32_t ia = *(const int32_t *)a;
    int32_t ib = *(const int32_t *)b;
    return (ia < ib) ? -1 : ((ia > ib) ? 1 : 0);
}

static double bk_median_doubles(double *vals, uint32_t n) {
    if (n == 0u) return 0.0;
    qsort(vals, n, sizeof(double), bk_cmp_double_asc);
    if ((n & 1u) != 0u) return vals[n / 2u];
    return 0.5 * (vals[n / 2u - 1u] + vals[n / 2u]);
}

/// Solves unweighted 3x3 normal equations for quadratic y(t) = c0 + c1*t + c2*t^2 centered at t0,
/// returning c0 (smooth curve value at t0). Falls back to linear fit if matrix is near-singular.
static double bk_local_quadratic_eval0(const double *ts, const double *ys, uint32_t lo, uint32_t hi, double t0) {
    double s0 = 0.0, s1 = 0.0, s2 = 0.0, s3 = 0.0, s4 = 0.0;
    double b0 = 0.0, b1 = 0.0, b2 = 0.0;
    for (uint32_t j = lo; j <= hi; j++) {
        double dt = ts[j] - t0;
        double dt2 = dt * dt;
        double y = ys[j];
        s0 += 1.0;
        s1 += dt;
        s2 += dt2;
        s3 += dt2 * dt;
        s4 += dt2 * dt2;
        b0 += y;
        b1 += dt * y;
        b2 += dt2 * y;
    }
    if (s0 < 3.0) return (s0 > 0.0) ? (b0 / s0) : 0.0;
    // 3x3 determinant of symmetric Hankel matrix [[s0, s1, s2], [s1, s2, s3], [s2, s3, s4]]
    double det = s0 * (s2 * s4 - s3 * s3)
               - s1 * (s1 * s4 - s2 * s3)
               + s2 * (s1 * s3 - s2 * s2);
    if (fabs(det) > 1e-18) {
        double num0 = b0 * (s2 * s4 - s3 * s3)
                    - s1 * (b1 * s4 - b2 * s3)
                    + s2 * (b1 * s3 - b2 * s2);
        return num0 / det;
    }
    // Linear fallback: [[s0, s1], [s1, s2]]
    double det2 = s0 * s2 - s1 * s1;
    if (fabs(det2) > 1e-18) {
        return (b0 * s2 - s1 * b1) / det2;
    }
    return b0 / s0;
}

void bk_scroll_log_mark_shown(BkScrollFrameSample *samples, uint32_t count, double fallback_refresh_s) {
    for (uint32_t i = count; i-- > 0u;) {
        BkScrollFrameSample *s = &samples[i];
        double ref = s->link_target_timestamp - s->link_timestamp;
        if (!(ref > 0.002 && ref < 0.05)) ref = fallback_refresh_s;
        double t = s->link_target_timestamp;
        if (s->sample_time > t && ref > 0.0) t += ceil((s->sample_time - t) / ref) * ref;
        s->has_presented = 1u;
        s->presented_time = t;
        for (uint32_t j = i + 1u; j < count; j++) {
            if (samples[j].presented_time <= 0.0) continue;
            if (samples[j].presented_time < t + 0.5 * ref) s->presented_time = 0.0;
            break;
        }
    }
}

void bk_scroll_log_compute_stats(const BkScrollFrameSample *samples,
                                 uint32_t count,
                                 double fallback_refresh_s,
                                 const BkScrollTileStats *tiles,
                                 BkScrollLogSummary *out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (tiles) {
        out->tile_mode = tiles->tile_mode;
        out->tiles_drawn = tiles->tiles_drawn;
        out->worst_tile_draw_ms = tiles->worst_tile_draw_ms;
        out->tile_missing_frames = tiles->tile_missing_frames;
    }
    double defRef = (fallback_refresh_s > 0.002 && fallback_refresh_s < 0.05) ? fallback_refresh_s : (1.0 / 60.0);
    out->refresh_s = defRef;
    out->refresh_hz = 1.0 / defRef;
    if (!samples || count == 0u) return;

    enum { BK_SL_MAX = 1024 };
    uint32_t n = (count > BK_SL_MAX) ? BK_SL_MAX : count;
    out->total_frames = n;

    double refDurs[BK_SL_MAX];
    uint32_t refDurCount = 0u;
    double cpus[BK_SL_MAX];
    uint32_t cpuCount = 0u;
    double works[BK_SL_MAX];
    uint32_t workCount = 0u;
    double waits[BK_SL_MAX];
    uint32_t waitCount = 0u;
    double gpus[BK_SL_MAX];
    uint32_t gpuCount = 0u;

    uint32_t presIdx[BK_SL_MAX];
    uint32_t presCount = 0u;

    double minOff = 0.0, maxOff = 0.0;
    BOOL haveOff = NO;
    double firstT = 0.0, lastT = 0.0;
    BOOL haveT = NO;

    for (uint32_t i = 0u; i < n; i++) {
        const BkScrollFrameSample *s = &samples[i];
        double rd = s->link_target_timestamp - s->link_timestamp;
        if (rd > 0.002 && rd < 0.05) {
            refDurs[refDurCount++] = rd;
        }
        if (s->cpu_ms > 0.0) {
            cpus[cpuCount++] = s->cpu_ms;
            if (s->cpu_ms > out->cpu_max_ms) out->cpu_max_ms = s->cpu_ms;
            double wt = (s->wait_ms > 0.0) ? fmin(s->wait_ms, s->cpu_ms) : 0.0;
            double wk = fmax(0.0, s->cpu_ms - wt);
            waits[waitCount++] = wt;
            works[workCount++] = wk;
            if (wt > out->wait_max_ms) out->wait_max_ms = wt;
            if (wk > out->work_max_ms) {
                out->work_max_ms = wk;
                out->longest_tile_ms = fmin(fmax(0.0, s->tile_ms), wk);
                out->longest_app_ms = wk - out->longest_tile_ms;
            }
        }
        if (s->has_gpu && s->gpu_ms >= 0.0) {
            gpus[gpuCount++] = s->gpu_ms;
            if (s->gpu_ms > out->gpu_max_ms) out->gpu_max_ms = s->gpu_ms;
        }
        if (s->has_sample) {
            if (!haveOff) {
                minOff = maxOff = s->content_offset_y;
                haveOff = YES;
            } else {
                if (s->content_offset_y < minOff) minOff = s->content_offset_y;
                if (s->content_offset_y > maxOff) maxOff = s->content_offset_y;
            }
            if (!haveT) {
                firstT = lastT = s->sample_time;
                haveT = YES;
            } else {
                if (s->sample_time < firstT) firstT = s->sample_time;
                if (s->sample_time > lastT) lastT = s->sample_time;
            }
            if (s->has_presented) {
                if (s->presented_time > 0.0) {
                    presIdx[presCount++] = i;
                } else {
                    // presentedTime == 0.0 from addPresentedHandler means this drawable was never shown on screen
                    out->dropped_frames++;
                }
            }
        }
    }

    if (refDurCount > 0u) {
        out->refresh_s = bk_median_doubles(refDurs, refDurCount);
        if (out->refresh_s > 0.002) out->refresh_hz = 1.0 / out->refresh_s;
    }
    if (cpuCount > 0u) out->cpu_med_ms = bk_median_doubles(cpus, cpuCount);
    if (workCount > 0u) out->work_med_ms = bk_median_doubles(works, workCount);
    for (uint32_t i = 0u; i < workCount; i++) if (works[i] > out->refresh_s * 1000.0) out->over_frames++;
    if (waitCount > 0u) out->wait_med_ms = bk_median_doubles(waits, waitCount);
    if (gpuCount > 0u) out->gpu_med_ms = bk_median_doubles(gpus, gpuCount);
    out->distance_pt = haveOff ? (maxOff - minOff) : 0.0;
    out->duration_s = (haveT && lastT > firstT) ? (lastT - firstT) : 0.0;
    out->presented_frames = presCount;
    if (presCount == 0u) return;

    double refS = out->refresh_s;
    int32_t latRefs[BK_SL_MAX];
    double pTimes[BK_SL_MAX];
    double pOffs[BK_SL_MAX];
    int32_t prevLat = 0;
    BOOL havePrevLat = NO;

    for (uint32_t k = 0u; k < presCount; k++) {
        const BkScrollFrameSample *s = &samples[presIdx[k]];
        pTimes[k] = s->presented_time;
        pOffs[k] = s->content_offset_y;

        double latS = s->presented_time - s->sample_time;
        int32_t lr = (int32_t)llround(latS / refS);
        latRefs[k] = lr;
        if (!havePrevLat) {
            out->ref_min = out->ref_max = lr;
            havePrevLat = YES;
        } else {
            if (lr < out->ref_min) out->ref_min = lr;
            if (lr > out->ref_max) out->ref_max = lr;
            if (lr != prevLat) out->ref_changes++;
        }
        prevLat = lr;

        if (s->link_target_timestamp > 0.0 && s->presented_time > s->link_target_timestamp + 0.5 * refS) {
            out->late_frames++;
        }
        if (k > 0u) {
            double dt = pTimes[k] - pTimes[k - 1u];
            if (dt > 1.5 * refS) {
                int64_t miss = llround(dt / refS) - 1;
                int64_t unshownBetween = 0;
                for (uint32_t m = presIdx[k - 1u] + 1u; m < presIdx[k]; m++) {
                    if (samples[m].has_sample && samples[m].has_presented && samples[m].presented_time <= 0.0) {
                        unshownBetween++;
                    }
                }
                if (miss > unshownBetween) out->dropped_frames += (uint32_t)(miss - unshownBetween);
            }
        }
    }

    // Frames that show the list where the one before did, although it moves on the same way before and after. A finger that
    // rests or turns round is none of that, and neither is the end of a flick: below one pixel a frame some must look alike.
    for (uint32_t k = 2u; k < presCount; k++) {
        if (fabs(pOffs[k] - pOffs[k - 1u]) >= 0.01) continue;
        uint32_t end = k;
        while (end < presCount && fabs(pOffs[end] - pOffs[k - 1u]) < 0.01) end++;
        if (end == presCount) break;
        double before = pOffs[k - 1u] - pOffs[k - 2u], after = pOffs[end] - pOffs[end - 1u];
        if (before * after > 0.0 && fmin(fabs(before), fabs(after)) > 0.6 && pTimes[end - 1u] - pTimes[k - 1u] < 0.1) {
            out->repeated_frames += end - k;
        }
        k = end;
    }

    qsort(latRefs, presCount, sizeof(int32_t), bk_cmp_i32_asc);
    out->ref_med = latRefs[presCount / 2u];

    // Smooth-curve RMS error in points: local quadratic fit to (presentedTime, offset)
    if (presCount >= 5u) {
        double sumSq = 0.0;
        uint32_t rmsN = 0u;
        for (uint32_t k = 2u; k + 2u < presCount; k++) {
            // Skip stationary ends (e.g. settled at rest)
            if (fabs(pOffs[k + 1u] - pOffs[k - 1u]) < 0.5) continue;
            uint32_t halfW = (presCount >= 7u && k >= 3u && k + 3u < presCount) ? 3u : 2u;
            double smoothY = bk_local_quadratic_eval0(pTimes, pOffs, k - halfW, k + halfW, pTimes[k]);
            double err = fabs(pOffs[k] - smoothY);
            sumSq += err * err;
            if (err > out->max_err_pt) out->max_err_pt = err;
            rmsN++;
        }
        if (rmsN > 0u) {
            out->rms_pt = sqrt(sumSq / (double)rmsN);
        }
    }
}
