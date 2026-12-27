
// ----------------------------------------------------------------------------
// Per-Layer Encoder Helper
// ----------------------------------------------------------------------------

static void bk_encode_layer(
    BkMetalEngine *eng,
    id<MTLRenderCommandEncoder> enc,
    int layerIdx,
    const BkFrameHeader *hdr,
    const BkUIFrameUniforms *frameU,
    id<MTLBuffer> uiBuf,
    id<MTLBuffer> cardBuf,
    const BkCardInstance *cardsCpu,
    id<MTLBuffer> glyphBuf,
    const BkGlyphInstance *glyphsCpu,
    id<MTLTexture> glassMip,
    id<MTLTexture> sceneTex,
    uint32_t *drawCalls
) {
    // 1. UI Surfaces (Modes 0..10)
    uint32_t uiOff = hdr->ui_layer_offset[layerIdx];
    uint32_t uiCnt = hdr->ui_layer_count[layerIdx];
    if (uiCnt > 0 && uiBuf && bk_pso(BK_PSO_UI)) {
        [enc setRenderPipelineState:bk_pso(BK_PSO_UI)];
        [enc setVertexBuffer:uiBuf offset:(NSUInteger)uiOff * sizeof(BkUIInstance) atIndex:0];
        [enc setVertexBytes:frameU length:sizeof(*frameU) atIndex:1];
        [enc setFragmentBytes:&hdr->liquid_field length:sizeof(BkLiquidFieldUniforms) atIndex:0];
        [enc setFragmentTexture:(glassMip ? glassMip : eng->dummyTex1x1) atIndex:0];
        [enc setFragmentTexture:(sceneTex ? sceneTex : eng->dummyTex1x1) atIndex:1];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:uiCnt];
        (*drawCalls)++;
    }

    // 2. 3D Hover / Procedural Art / RGBA Image / Zero-Copy YCbCr Video Cards
    uint32_t cardOff = hdr->card_layer_offset[layerIdx];
    uint32_t cardCnt = hdr->card_layer_count[layerIdx];
    if (cardCnt > 0 && cardBuf && bk_pso(BK_PSO_CARD)) {
        [enc setRenderPipelineState:bk_pso(BK_PSO_CARD)];
        [enc setVertexBytes:frameU length:sizeof(*frameU) atIndex:1];
        if (!cardsCpu) {
            [enc setVertexBuffer:cardBuf offset:(NSUInteger)cardOff * sizeof(BkCardInstance) atIndex:0];
            [enc setFragmentTexture:eng->dummyTex1x1 atIndex:0];
            [enc setFragmentTexture:eng->dummyTex1x1 atIndex:1];
            [enc setFragmentTexture:eng->dummyTex1x1 atIndex:2];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:cardCnt];
            (*drawCalls)++;
        } else {
            uint32_t cursor = 0;
            while (cursor < cardCnt) {
                const BkCardInstance *first = &cardsCpu[cardOff + cursor];
                uint32_t mode = (first->params2.x > 1.5f && first->params2.x < 2.5f) ? 2u :
                                (first->params2.x > 0.5f && first->params2.x < 1.5f) ? 1u : 0u;
                uint32_t bindId = (mode > 0u) ? (uint32_t)lroundf(first->params2.z) : 0u;
                uint32_t run = 1;
                while (cursor + run < cardCnt) {
                    const BkCardInstance *next = &cardsCpu[cardOff + cursor + run];
                    uint32_t nMode = (next->params2.x > 1.5f && next->params2.x < 2.5f) ? 2u :
                                     (next->params2.x > 0.5f && next->params2.x < 1.5f) ? 1u : 0u;
                    uint32_t nId = (nMode > 0u) ? (uint32_t)lroundf(next->params2.z) : 0u;
                    if (nMode != mode || nId != bindId) break;
                    run++;
                }
                id<MTLTexture> tex0 = eng->dummyTex1x1;
                id<MTLTexture> texY = eng->dummyTex1x1;
                id<MTLTexture> texCbCr = eng->dummyTex1x1;
                BOOL skipDraw = NO;
                if (mode == 1u && bindId >= 1u && bindId <= BK_MAX_TEXTURES && eng->textures[bindId - 1u]) {
                    tex0 = eng->textures[bindId - 1u];
                } else if (mode == 2u && bindId >= 1u && bindId <= BK_MAX_VIDEOS && eng->videos[bindId - 1u].in_use) {
                    BkVideoSlot *vs = &eng->videos[bindId - 1u];
                    uint32_t curSlot = (eng->ringIdx > 0 ? eng->ringIdx - 1u : 0u) % BK_RING_SLOTS;
                    if (vs->output && eng->videoTexCache) {
                        CMTime itemTime = [vs->output itemTimeForHostTime:CACurrentMediaTime()];
                        if ([vs->output hasNewPixelBufferForItemTime:itemTime]) {
                            CVPixelBufferRef pb = [vs->output copyPixelBufferForItemTime:itemTime itemTimeForDisplay:NULL];
                            if (pb) {
                                size_t yW = CVPixelBufferGetWidthOfPlane(pb, 0);
                                size_t yH = CVPixelBufferGetHeightOfPlane(pb, 0);
                                size_t cW = CVPixelBufferGetWidthOfPlane(pb, 1);
                                size_t cH = CVPixelBufferGetHeightOfPlane(pb, 1);
                                CVMetalTextureRef mtY = NULL, mtC = NULL;
                                BOOL gotY = (yW > 0 && yH > 0 &&
                                    CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, eng->videoTexCache, pb, NULL, MTLPixelFormatR8Unorm, yW, yH, 0, &mtY) == kCVReturnSuccess && mtY);
                                BOOL gotC = (cW > 0 && cH > 0 &&
                                    CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, eng->videoTexCache, pb, NULL, MTLPixelFormatRG8Unorm, cW, cH, 1, &mtC) == kCVReturnSuccess && mtC);
                                if (gotY && gotC) {
                                    // Defer releasing prior CVMetalTextureRef & CVPixelBufferRef until GPU fence retires!
                                    bk_defer_release_cv(eng, curSlot, vs->cvTexY);
                                    bk_defer_release_cv(eng, curSlot, vs->cvTexCbCr);
                                    bk_defer_release_cv(eng, curSlot, vs->pixelBuf);
                                    vs->cvTexY = mtY;
                                    vs->cvTexCbCr = mtC;
                                    vs->pixelBuf = pb;
                                    vs->texY = CVMetalTextureGetTexture(mtY);
                                    vs->texCbCr = CVMetalTextureGetTexture(mtC);
                                    CVMetalTextureCacheFlush(eng->videoTexCache, 0);
                                } else {
                                    if (mtY) CFRelease(mtY);
                                    if (mtC) CFRelease(mtC);
                                    CVPixelBufferRelease(pb);
                                }
                            }
                        }
                    }
                    if (vs->texY && vs->texCbCr) {
                        texY = vs->texY;
                        texCbCr = vs->texCbCr;
                    } else {
                        skipDraw = YES; // Avoid dark-green YCbCr(0,0) flash before first decoded frame
                    }
                } else if (mode == 2u) {
                    skipDraw = YES; // Invalid or closed video ID -> avoid green YCbCr(0,0) draw
                }
                if (!skipDraw) {
                    [enc setVertexBuffer:cardBuf offset:(NSUInteger)(cardOff + cursor) * sizeof(BkCardInstance) atIndex:0];
                    [enc setFragmentTexture:tex0 atIndex:0];
                    [enc setFragmentTexture:texY atIndex:1];
                    [enc setFragmentTexture:texCbCr atIndex:2];
                    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:run];
                    (*drawCalls)++;
                }
                cursor += run;
            }
        }
    }

    // 3. Glyphs & SF Symbols (batched by (vibrancyMode, atlasPage))
    uint32_t gOff = hdr->glyph_layer_offset[layerIdx];
    uint32_t gCnt = hdr->glyph_layer_count[layerIdx];
    if (gCnt > 0 && glyphBuf && glyphsCpu) {
        uint32_t cursor = 0;
        while (cursor < gCnt) {
            const BkGlyphInstance *first = &glyphsCpu[gOff + cursor];
            int vib = (int)lroundf(first->flags.z);
            int page = (int)lroundf(first->flags.w);
            uint32_t run = 1;
            while (cursor + run < gCnt) {
                const BkGlyphInstance *next = &glyphsCpu[gOff + cursor + run];
                if ((int)lroundf(next->flags.z) != vib || (int)lroundf(next->flags.w) != page ||
                    next->flags.x != first->flags.x || next->flags.y != first->flags.y) break;
                run++;
            }
            BkPso pso = (vib == 1) ? BK_PSO_GLYPH_LIGHTER : (vib == 2) ? BK_PSO_GLYPH_DARKER : BK_PSO_GLYPH;

            int age = (int)lroundf(page == 1 ? first->flags.x : first->flags.y) - 1; // see bk_pack_glyphs
            id<MTLTexture> tex = bk_atlas_tex(&eng->atlas, page, age);
            if (!tex) tex = eng->dummyTex1x1;
            [enc setRenderPipelineState:bk_pso(pso)];
            [enc setVertexBuffer:glyphBuf offset:(NSUInteger)(gOff + cursor) * sizeof(BkGlyphInstance) atIndex:0];
            [enc setVertexBytes:frameU length:sizeof(*frameU) atIndex:1];
            [enc setFragmentTexture:tex atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:run];
            (*drawCalls)++;
            cursor += run;
        }
    }
}

// Stable bucket sort within each layer by (vibrancy, page, texture), so each needs one draw. The shader takes any
// flags.x of 1 or more as a colour glyph and any flags.y of 1 or more as a mono one, so they also say which texture.
static void bk_pack_glyphs(const BkAtlas *a, const BkFrameHeader *hdr, int layers, const BkGlyphInstance *glyphs, BkGlyphInstance *dst) {
    size_t texs = 1u + MAX(a->fullTex[0].count, a->fullTex[1].count);
    uint32_t offs[6u * texs];
    for (int l = 0; l < layers; l++) {
        uint32_t gOff = hdr->glyph_layer_offset[l];
        uint32_t gCnt = hdr->glyph_layer_count[l];
        if (gCnt == 0) continue;
        memset(offs, 0, sizeof(offs));
        for (int pass = 0; pass < 2; pass++) {
            for (uint32_t i = 0; i < gCnt; i++) {
                const BkGlyphInstance *g = &glyphs[gOff + i];
                int v = (int)lroundf(g->flags.z);
                int tag = (int)lroundf(g->flags.w);
                int p = tag & 1;
                int age = bk_atlas_tag_age(a, tag);
                if (v < 0 || v > 2) v = 0;
                uint32_t *off = &offs[(size_t)(v * 2 + p) * texs + (size_t)MAX(age, 0)];
                if (pass == 0) {
                    (*off)++;
                    continue;
                }
                BkGlyphInstance out = *g;
                out.flags.w = (float)p;
                int emittedDim = (tag >> 1) & 8191;
                int curDim = p ? a->color_size : a->mono_size;
                if (age > 0) {
                    curDim = (int)bk_atlas_tex(a, p, age).width;
                    if (p) out.flags.x += (float)age; else out.flags.y += (float)age;
                }
                float s = (age < 0) ? 0.0f : 1.0f; // the corner of an atlas is empty
                if (age >= 0 && emittedDim > 0 && curDim > 0) s = (float)emittedDim / (float)curDim;
                if (s != 1.0f) {
                    out.uv_rect.x *= s;
                    out.uv_rect.y *= s;
                    out.uv_rect.z *= s;
                    out.uv_rect.w *= s;
                }
                dst[(*off)++] = out;
            }
            if (pass == 0) {
                uint32_t acc = gOff;
                for (size_t b = 0; b < 6u * texs; b++) {
                    uint32_t n = offs[b];
                    offs[b] = acc;
                    acc += n;
                }
            }
        }
    }
}
