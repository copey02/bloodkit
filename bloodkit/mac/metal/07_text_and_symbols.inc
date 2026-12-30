// Bit 3 travels with the style through both platform wrappers. Only the
// paragraph and line caches depend on it. Glyphs and fonts are shared.
enum { BK_TEXT_RTL = 8u };
static NSDictionary *bk_paragraph_attrs(CFDictionaryRef fontAttrs, uint32_t style) {
    CTWritingDirection direction = (style & BK_TEXT_RTL) ? kCTWritingDirectionRightToLeft : kCTWritingDirectionNatural;
    CTParagraphStyleSetting setting = { kCTParagraphStyleSpecifierBaseWritingDirection, sizeof(direction), &direction };
    NSMutableDictionary *attrs = [(__bridge NSDictionary *)fontAttrs mutableCopy];
    attrs[(__bridge NSString *)kCTParagraphStyleAttributeName] = CFBridgingRelease(CTParagraphStyleCreate(&setting, 1));
    return attrs;
}


// ----------------------------------------------------------------------------
// CoreText Typography & SF Symbols Public Entry Points
// ----------------------------------------------------------------------------

void bk_metal_atlas_set_scale(BkMetalEngine *eng, float scale) {
    if (!eng || scale < 0.5f) return;
    if (fabsf(eng->atlas.backing_scale - scale) > 0.01f) {
        eng->atlas.backing_scale = scale;
        bk_atlas_invalidate_lines(&eng->atlas);
    }
    if (scale >= 2.5f && eng->atlas.mono_size < 2048) {
        bk_atlas_grow_mono(eng->device, &eng->atlas, 2048);
    }
}

void bk_metal_atlas_begin_frame(BkMetalEngine *eng) {
    if (!eng) return;
    if (eng->isVolatile) {
        bk_metal_set_volatile(eng, NO);
    }
    // An atlas grows or starts afresh when it is full, also in the middle of a frame. What filled up in the last frame
    // stays for one more: a phone still takes pictures of that frame's rows while it draws the next one.
    BkAtlas *a = &eng->atlas;
    for (int p = 0; p < 2; p++) {
        NSUInteger keep = (NSUInteger)(a->tex_gen[p] - a->frame_gen[p]);
        NSUInteger n = a->fullTex[p].count;
        if (n > keep) [a->fullTex[p] removeObjectsInRange:NSMakeRange(0, n - keep)];
        a->frame_gen[p] = a->tex_gen[p];
    }
}

/// Shared CoreText CTLineRef + CFStringRef cache reused across bk_metal_text_measure,
/// bk_metal_text_truncate_bytes, and bk_metal_text_shape_line so each new scrolled row builds
/// at most ONE CTLine (using pure CoreFoundation & per-font cached CFDictionaryRef attributes)
/// instead of three separate ObjC NSAttributedString + CTLine allocations!
static const BkCTLineEntry *bk_atlas_get_ctline(
    BkAtlas *a,
    const uint8_t *text,
    size_t text_len,
    float font_size_pt,
    uint32_t weight,
    uint32_t mono,
    BkFontEntry **out_fe
) {
    if (!a || !a->ctline_cache || !text || text_len == 0 || text_len > BK_LINE_MAX_BYTES) {
        return NULL;
    }
    uint32_t qsz = (uint32_t)lroundf(font_size_pt * 4.0f);
    uint32_t fkey = (qsz << 13) | ((weight & 0x3FFu) << 3) | (mono & 7u) | ((mono & BK_TEXT_RTL) << 28);
    uint64_t th = bk_fnv1a64(text, text_len);
    uint64_t key = bk_splitmix64(th ^ ((uint64_t)fkey << 20));
    if (key == 0) key = 1;

    uint32_t mask = a->ctline_cap - 1u;
    uint32_t idx = (uint32_t)bk_splitmix64(key) & mask;
    uint32_t fepoch = a->font_epoch;
    BkCTLineEntry *victim = NULL;
    uint64_t oldest = UINT64_MAX;

    for (uint32_t probe = 0; probe < 8; probe++) {
        BkCTLineEntry *e = &a->ctline_cache[(idx + probe) & mask];
        if (e->font_epoch == fepoch && e->key == key &&
            e->font_key == fkey && e->text_len == (uint16_t)text_len &&
            e->line != NULL && memcmp(e->text, text, text_len) == 0) {
            e->last_used = ++a->ctline_use_tick;
            if (out_fe) *out_fe = &a->fonts[e->font_slot];
            return e;
        }
        if (e->font_epoch != fepoch) {
            if (!victim || victim->font_epoch == fepoch) {
                victim = e;
                oldest = 0;
            }
        } else if (e->last_used < oldest) {
            oldest = e->last_used;
            victim = e;
        }
    }

    BkFontEntry *fe = bk_atlas_get_font(a, font_size_pt, weight, mono & 7u);
    if (!fe || !fe->font || !fe->ct_attrs) return NULL;
    if (a->ctline_bytes + text_len > BK_CTLINE_MAX_TOTAL) bk_atlas_clear_ctlines(a);
    // Note: both lines above may have cleared ctline_cache and bumped a->font_epoch
    BOOL needReselect = (a->font_epoch != fepoch);
    fepoch = a->font_epoch;
    if ((needReselect || !victim || victim->font_epoch == fepoch || a->ctline_used * 10u >= a->ctline_cap * 7u) &&
        a->ctline_cap < BK_CTLINE_CACHE_MAX) {
        if (bk_atlas_grow_ctlines(a)) {
            needReselect = YES;
        }
    }
    if (needReselect || !victim) {
        mask = a->ctline_cap - 1u;
        idx = (uint32_t)bk_splitmix64(key) & mask;
        victim = NULL;
        oldest = UINT64_MAX;
        for (uint32_t probe = 0; probe < 8; probe++) {
            BkCTLineEntry *e = &a->ctline_cache[(idx + probe) & mask];
            if (e->font_epoch != fepoch) { victim = e; break; }
            if (e->last_used < oldest) { oldest = e->last_used; victim = e; }
        }
        if (!victim) victim = &a->ctline_cache[idx];
    }

    CFStringRef cfStr = CFStringCreateWithBytes(kCFAllocatorDefault, text, (CFIndex)text_len, kCFStringEncodingUTF8, false);
    if (!cfStr) return NULL;
    CFAttributedStringRef cfAttr = CFAttributedStringCreate(kCFAllocatorDefault, cfStr, (__bridge CFDictionaryRef)bk_paragraph_attrs(fe->ct_attrs, mono));
    if (!cfAttr) {
        CFRelease(cfStr);
        return NULL;
    }
    CTLineRef line = CTLineCreateWithAttributedString(cfAttr);
    CFRelease(cfAttr);
    if (!line) {
        CFRelease(cfStr);
        return NULL;
    }

    // Grow the text before touching the rest of the entry: if there is no memory, `realloc` keeps the old block and the
    // cached line stays whole.
    uint8_t *victimText = (uint8_t *)realloc(victim->text, text_len);
    if (!victimText) {
        CFRelease(line);
        CFRelease(cfStr);
        return NULL;
    }
    memcpy(victimText, text, text_len);
    victim->text = victimText;

    CGFloat asc = 0, desc = 0, lead = 0;
    float width_pt = (float)CTLineGetTypographicBounds(line, &asc, &desc, &lead);

    if (victim->font_epoch != fepoch) a->ctline_used++;
    a->ctline_bytes += text_len - (victim->line ? victim->text_len : 0);
    if (victim->line) CFRelease(victim->line);
    if (victim->cf_str) CFRelease(victim->cf_str);
    victim->key = key;
    victim->font_epoch = fepoch;
    victim->font_key = fkey;
    victim->text_len = (uint16_t)text_len;
    victim->font_slot = (uint16_t)(fe - a->fonts);
    victim->line = line;
    victim->cf_str = cfStr;
    victim->width_pt = width_pt;
    victim->height_pt = bk_font_line_height(fe);
    victim->ascent_pt = fe->ascent;
    victim->last_used = ++a->ctline_use_tick;
    if (out_fe) *out_fe = fe;
    return victim;
}

static const BkShapedLineEntry *bk_atlas_lookup_or_shape_line(
    id<MTLDevice> dev,
    BkAtlas *a,
    const uint8_t *text,
    size_t text_len,
    float font_size_pt,
    uint32_t weight,
    uint32_t mono,
    float scale,
    uint8_t x_phase
) {
    if (!a->line_cache || !a->line_glyph_slab || text_len == 0 || text_len > BK_LINE_MAX_BYTES) {
        return NULL;
    }
    BOOL useSubX = (scale < 1.5f);
    uint8_t effPhase = useSubX ? (x_phase & 3u) : 0u;
    uint32_t qsz = (uint32_t)lroundf(font_size_pt * 4.0f);
    uint32_t fkey = (qsz << 13) | ((weight & 0x3FFu) << 3) | (mono & 7u) | ((mono & BK_TEXT_RTL) << 28);
    uint16_t qsc = (uint16_t)lroundf(scale * 2.0f);
    uint64_t th = bk_fnv1a64(text, text_len);
    uint64_t key = bk_splitmix64(th ^ ((uint64_t)fkey << 20) ^ ((uint64_t)qsc << 4) ^ (uint64_t)effPhase);
    if (key == 0) key = 1;

    uint32_t mask = a->line_cache_cap - 1u;
    uint32_t idx = (uint32_t)bk_splitmix64(key) & mask;
    uint32_t epoch = a->atlas_epoch;
    BkShapedLineEntry *victim = NULL;

    for (uint32_t probe = 0; probe < 16; probe++) {
        BkShapedLineEntry *e = &a->line_cache[(idx + probe) & mask];
        if (e->epoch == epoch && e->key == key &&
            e->font_key == fkey && e->qscale == qsc &&
            e->x_phase == effPhase &&
            e->text_len == (uint16_t)text_len &&
            memcmp(e->text, text, text_len) == 0) {
            return e;
        }
        if (e->epoch != epoch && !victim) {
            victim = e;
        }
    }

    // Cache miss -> reuse cached CTLineRef from measure/truncate (zero redundant CTLine creation!)
    BkFontEntry *fe = NULL;
    const BkCTLineEntry *ctl = bk_atlas_get_ctline(a, text, text_len, font_size_pt, weight, mono, &fe);
    if (!ctl || !ctl->line || !fe) return NULL;

    BkCachedGlyph tmp[BK_LINE_MAX_GLYPHS];
    uint32_t gTotal = 0;
    float width_pt = ctl->width_pt;
    float height_pt = ctl->height_pt;
    float ascent_pt = ctl->ascent_pt;
    uint32_t startEpoch = a->atlas_epoch;
    CTLineRef line = (CTLineRef)CFRetain(ctl->line);
    CTFontRef primaryFont = fe->font;
    uint64_t primaryFontKey = fe->key;
    float originSubX = useSubX ? ((float)effPhase * 0.25f) : 0.0f;

    CFArrayRef runs = CTLineGetGlyphRuns(line);
    CFIndex runCount = CFArrayGetCount(runs);
    for (CFIndex ri = 0; ri < runCount && gTotal < BK_LINE_MAX_GLYPHS; ri++) {
        CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, ri);
        CFIndex gCount = CTRunGetGlyphCount(run);
        if (gCount <= 0) continue;

        CFDictionaryRef runAttrs = CTRunGetAttributes(run);
        CTFontRef runFont = runAttrs ? (CTFontRef)CFDictionaryGetValue(runAttrs, kCTFontAttributeName) : NULL;
        if (!runFont) runFont = primaryFont;
        uint64_t fontId = bk_font_identity_key(runFont, primaryFont, primaryFontKey);

        CGGlyph stackGlyphs[256];
        CGPoint stackPos[256];
        CGGlyph *gArr = (gCount <= 256) ? stackGlyphs : (CGGlyph *)malloc((size_t)gCount * sizeof(CGGlyph));
        CGPoint *pArr = (gCount <= 256) ? stackPos : (CGPoint *)malloc((size_t)gCount * sizeof(CGPoint));
        if (!gArr || !pArr) { // only the heap arrays can be NULL
            free(gArr);
            free(pArr);
            CFRelease(line);
            return NULL;
        }
        CTRunGetGlyphs(run, CFRangeMake(0, gCount), gArr);
        CTRunGetPositions(run, CFRangeMake(0, gCount), pArr);

        for (CFIndex gi = 0; gi < gCount && gTotal < BK_LINE_MAX_GLYPHS; gi++) {
            float penX = originSubX + (float)pArr[gi].x * scale;
            int pxInt = 0;
            uint32_t gPhase = 0;
            if (useSubX) {
                bk_quantize_subpixel_x(penX, &pxInt, &gPhase);
            }
            int prevMono = a->mono_size;
            int prevColor = a->color_size;
            BkGlyphEntry *ge = bk_atlas_rasterize_glyph(dev, a, runFont, fontId, gArr[gi], scale, gPhase);
            if (a->mono_size != prevMono && prevMono > 0) {
                float s = (float)prevMono / (float)a->mono_size;
                for (uint32_t k = 0; k < gTotal; k++) {
                    if (tmp[k].page == 0) { tmp[k].u0 *= s; tmp[k].v0 *= s; tmp[k].u1 *= s; tmp[k].v1 *= s; }
                }
            }
            if (a->color_size != prevColor && prevColor > 0) {
                float s = (float)prevColor / (float)a->color_size;
                for (uint32_t k = 0; k < gTotal; k++) {
                    if (tmp[k].page == 1) { tmp[k].u0 *= s; tmp[k].v0 *= s; tmp[k].u1 *= s; tmp[k].v1 *= s; }
                }
            }
            if (!ge) {
                if (gCount > 256) { free(gArr); free(pArr); }
                CFRelease(line);
                return NULL; // Never cache a line missing a glyph that can be retried.
            }
            if (ge->width_px <= 0.0f || ge->height_px <= 0.0f) continue;
            BkCachedGlyph *cg = &tmp[gTotal++];
            cg->rel_x_px = useSubX ? ((float)pxInt + ge->bearing_x) : ((float)pArr[gi].x * scale + ge->bearing_x);
            // Store Y relative to the line's single rounded baseline (bearing_y is already an exact integer).
            cg->rel_y_px = -roundf((float)pArr[gi].y * scale) - ge->bearing_y;
            cg->w_px = ge->width_px;
            cg->h_px = ge->height_px;
            cg->u0 = ge->u0;
            cg->v0 = ge->v0;
            cg->u1 = ge->u1;
            cg->v1 = ge->v1;
            cg->is_color = ge->is_color ? 1u : 0u;
            cg->page = ge->page;
        }
        if (gCount > 256) { free(gArr); free(pArr); }
    }
    CFRelease(line);

    if (a->atlas_epoch != startEpoch) {
        return NULL; // Atlas reset mid-shape; skip caching this line once
    }
    if (a->line_slab_used + gTotal > a->line_slab_cap) {
        if (a->line_slab_cap < BK_LINE_GLYPH_SLAB_MAX) {
            uint32_t newCap = a->line_slab_cap * 2u;
            while (newCap < a->line_slab_used + gTotal && newCap < BK_LINE_GLYPH_SLAB_MAX) {
                newCap *= 2u;
            }
            if (newCap > BK_LINE_GLYPH_SLAB_MAX) newCap = BK_LINE_GLYPH_SLAB_MAX;
            BkCachedGlyph *ns = (BkCachedGlyph *)realloc(a->line_glyph_slab, (size_t)newCap * sizeof(BkCachedGlyph));
            if (ns) {
                a->line_glyph_slab = ns;
                a->line_slab_cap = newCap;
            }
        }
        if (a->line_slab_used + gTotal > a->line_slab_cap) {
            bk_atlas_invalidate_lines(a);
            victim = NULL;
        }
    }
    if ((!victim || a->line_cache_used * 10u >= a->line_cache_cap * 7u) && a->line_cache_cap < BK_LINE_CACHE_MAX) {
        if (bk_atlas_grow_lines(a)) {
            victim = NULL;
        }
    }
    if (!victim) {
        uint32_t lmask = a->line_cache_cap - 1u;
        uint32_t lidx = (uint32_t)bk_splitmix64(key) & lmask;
        uint32_t curEp = a->atlas_epoch;
        for (uint32_t probe = 0; probe < 16; probe++) {
            BkShapedLineEntry *e = &a->line_cache[(lidx + probe) & lmask];
            if (e->epoch != curEp) { victim = e; break; }
        }
        if (!victim) victim = &a->line_cache[lidx];
    }
    // As in `bk_atlas_get_ctline`: without memory the entry and the glyph slab stay as they were.
    uint8_t *victimText = (uint8_t *)realloc(victim->text, text_len);
    if (!victimText) return NULL;
    memcpy(victimText, text, text_len);
    victim->text = victimText;

    uint32_t slabOff = a->line_slab_used;
    if (gTotal > 0) {
        memcpy(&a->line_glyph_slab[slabOff], tmp, (size_t)gTotal * sizeof(BkCachedGlyph));
        a->line_slab_used += gTotal;
    }

    if (victim->epoch != a->atlas_epoch) a->line_cache_used++;
    victim->key = key;
    victim->epoch = a->atlas_epoch;
    victim->font_key = fkey;
    victim->qscale = qsc;
    victim->x_phase = effPhase;
    victim->text_len = (uint16_t)text_len;
    victim->glyph_count = (uint16_t)gTotal;
    victim->glyph_offset = slabOff;
    victim->width_pt = width_pt;
    victim->height_pt = height_pt;
    victim->ascent_pt = ascent_pt;
    return victim;
}

static BOOL bk_is_ascii_printable_span(const uint8_t *text, size_t len) {
    if (!text || len == 0 || len > BK_LINE_MAX_BYTES) return NO;
    for (size_t i = 0; i < len; i++) {
        uint8_t c = text[i];
        if (c < 0x20u || c > 0x7Eu) return NO;
    }
    return YES;
}

static BOOL bk_font_ensure_ascii(BkFontEntry *fe) {
    if (!fe || !fe->font) return NO;
    if (fe->ascii_ready) return YES;
    UniChar chars[95];
    CGGlyph glyphs[95];
    CGSize advs[95];
    for (int i = 0; i < 95; i++) chars[i] = (UniChar)(0x20 + i);
    if (!CTFontGetGlyphsForCharacters(fe->font, chars, glyphs, 95)) {
        return NO;
    }
    CTFontGetAdvancesForGlyphs(fe->font, kCTFontOrientationHorizontal, glyphs, advs, 95);
    for (int i = 0; i < 95; i++) {
        fe->ascii_glyphs[i] = glyphs[i];
        fe->ascii_adv[i] = (float)advs[i].width;
    }
    fe->ascii_ready = YES;
    return YES;
}

/// What a line of this font takes above and below its baseline, and the space between two lines, in points. Rich text is laid
/// out where no window can be asked, from the numbers in ui_text_layout.blood, whose tests compare them with these.
void bk_text_font_metrics(float size_pt, uint32_t weight, uint32_t style, float *out_ascent, float *out_descent, float *out_leading);
void bk_text_font_metrics(float size_pt, uint32_t weight, uint32_t style, float *out_ascent, float *out_descent, float *out_leading) {
    CTFontRef font = bk_create_system_ctfont(size_pt, weight, style);
    if (out_ascent) *out_ascent = (float)CTFontGetAscent(font);
    if (out_descent) *out_descent = (float)CTFontGetDescent(font);
    if (out_leading) *out_leading = (float)CTFontGetLeading(font);
    CFRelease(font);
}

void bk_metal_text_measure(BkMetalEngine *eng,
                           const uint8_t *text, size_t text_len,
                           float font_size_pt, uint32_t weight, uint32_t mono,
                           float *out_w_pt, float *out_h_pt) {
    if (out_w_pt) *out_w_pt = 0.0f;
    if (out_h_pt) *out_h_pt = font_size_pt * 1.3f;
    if (!eng || !text || text_len == 0) return;

    // Fast path for monospace ASCII, which is not kerned
    if (!(mono & BK_TEXT_RTL) && (mono & BK_FONT_MONO) && bk_is_ascii_printable_span(text, text_len)) {
        BkFontEntry *fe = bk_atlas_get_font(&eng->atlas, font_size_pt, weight, mono & 7u);
        if (fe && bk_font_ensure_ascii(fe)) {
            float w = 0.0f;
            for (size_t i = 0; i < text_len; i++) {
                w += fe->ascii_adv[text[i] - 0x20u];
            }
            if (out_w_pt) *out_w_pt = w;
            if (out_h_pt) *out_h_pt = bk_font_line_height(fe);
            return;
        }
    }

    // Measure via shared CTLineRef cache (zero glyph rasterization; reused directly by truncate & shape!)
    const BkCTLineEntry *ctl = bk_atlas_get_ctline(&eng->atlas, text, text_len, font_size_pt, weight, mono, NULL);
    if (ctl) {
        if (out_w_pt) *out_w_pt = ctl->width_pt;
        if (out_h_pt) *out_h_pt = ctl->height_pt;
        return;
    }

    BkFontEntry *fe = bk_atlas_get_font(&eng->atlas, font_size_pt, weight, mono & 7u);
    if (!fe || !fe->ct_attrs) return;
    CFStringRef cfStr = CFStringCreateWithBytes(kCFAllocatorDefault, text, (CFIndex)text_len, kCFStringEncodingUTF8, false);
    if (!cfStr) return;
    CFAttributedStringRef cfAttr = CFAttributedStringCreate(kCFAllocatorDefault, cfStr, (__bridge CFDictionaryRef)bk_paragraph_attrs(fe->ct_attrs, mono));
    CFRelease(cfStr);
    if (!cfAttr) return;
    CTLineRef line = CTLineCreateWithAttributedString(cfAttr);
    CFRelease(cfAttr);
    if (!line) return;
    CGFloat asc = 0, desc = 0, lead = 0;
    double w = CTLineGetTypographicBounds(line, &asc, &desc, &lead);
    CFRelease(line);
    if (out_w_pt) *out_w_pt = (float)w;
    if (out_h_pt) *out_h_pt = bk_font_line_height(fe);
}

uint32_t bk_metal_text_shape_line(BkMetalEngine *eng,
                                  const uint8_t *text, size_t text_len,
                                  float x_pt, float y_pt,
                                  float font_size_pt, uint32_t weight, uint32_t mono,
                                  float r, float g, float b, float a,
                                  uint32_t vibrancy_mode,
                                  float clip_x, float clip_y, float clip_w, float clip_h,
                                  BkGlyphInstance *out_glyphs, size_t max_glyphs,
                                  float *out_w_pt, float *out_h_pt) {
    if (out_w_pt) *out_w_pt = 0.0f;
    if (out_h_pt) *out_h_pt = font_size_pt * 1.3f;
    if (!eng || !text || text_len == 0 || !out_glyphs || max_glyphs == 0) return 0;

    float scale = fmaxf(1.0f, eng->atlas.backing_scale);
    BOOL useSubX = (scale < 1.5f);
    float ox = x_pt * scale;
    int oxInt = 0;
    uint32_t linePhase = 0;
    if (useSubX) {
        bk_quantize_subpixel_x(ox, &oxInt, &linePhase);
    }

    // Zero-CoreText fast path for monospace ASCII (bit-exact with CoreText, zero CTLine allocs!)
    if (!(mono & BK_TEXT_RTL) && (mono & BK_FONT_MONO) && bk_is_ascii_printable_span(text, text_len)) {
        BkFontEntry *fe = bk_atlas_get_font(&eng->atlas, font_size_pt, weight, mono & 7u);
        if (fe && bk_font_ensure_ascii(fe)) {
            float emitOx = useSubX ? (float)oxInt : ox;
            float baselinePx = roundf((y_pt + fe->ascent) * scale);
            float originSubX = useSubX ? ((float)linePhase * 0.25f) : 0.0f;
            float penPt = 0.0f;
            uint32_t emitted = 0;
            BkVec4 col = { r, g, b, a };
            BkVec4 clip = { clip_x, clip_y, clip_w, clip_h };
            BkVec4 xf = { 0.0f, 0.0f, 0.0f, 1.0f };
            for (size_t i = 0; i < text_len; i++) {
                uint8_t idx = (uint8_t)(text[i] - 0x20u);
                CGGlyph gid = fe->ascii_glyphs[idx];
                float advPt = fe->ascii_adv[idx];
                if (text[i] != ' ' && emitted < (uint32_t)max_glyphs) {
                    float penPx = originSubX + penPt * scale;
                    int pxInt = 0;
                    uint32_t gPhase = 0;
                    if (useSubX) bk_quantize_subpixel_x(penPx, &pxInt, &gPhase);
                    BkGlyphEntry *ge = bk_atlas_rasterize_glyph(eng->device, &eng->atlas, fe->font, fe->key, gid, scale, gPhase);
                    if (ge && ge->width_px > 0.0f && ge->height_px > 0.0f) {
                        BkGlyphInstance *inst = &out_glyphs[emitted++];
                        float rx = useSubX ? ((float)pxInt + ge->bearing_x) : (penPt * scale + ge->bearing_x);
                        inst->rect = (BkVec4){ emitOx + rx, baselinePx - ge->bearing_y, ge->width_px, ge->height_px };
                        inst->uv_rect = (BkVec4){ ge->u0, ge->v0, ge->u1, ge->v1 };
                        inst->color = col;
                        inst->clip_rect = clip;
                        inst->flags = (BkVec4){
                            ge->is_color ? 1.0f : 0.0f,
                            ge->is_color ? 0.0f : 1.0f,
                            ge->is_color ? 0.0f : (float)vibrancy_mode,
                            bk_atlas_tag(&eng->atlas, ge->page),
                        };
                        inst->xform = xf;
                    }
                }
                penPt += advPt;
            }
            if (out_w_pt) *out_w_pt = penPt;
            if (out_h_pt) *out_h_pt = bk_font_line_height(fe);
            return emitted;
        }
    }

    // Fast path: zero-ObjC, zero-CoreText shaped-line cache hit!
    const BkShapedLineEntry *cached = bk_atlas_lookup_or_shape_line(eng->device, &eng->atlas, text, text_len, font_size_pt, weight, mono, scale, (uint8_t)linePhase);
    if (cached) {
        if (out_w_pt) *out_w_pt = cached->width_pt;
        if (out_h_pt) *out_h_pt = cached->height_pt;
        float emitOx = useSubX ? (float)oxInt : ox;
        // Round the baseline ONCE per line; each glyph's bearing_y is an exact integer so no per-glyph Y rounding!
        float baselinePx = roundf((y_pt + cached->ascent_pt) * scale);
        uint32_t n = cached->glyph_count;
        if (n > (uint32_t)max_glyphs) n = (uint32_t)max_glyphs;
        const BkCachedGlyph *src = &eng->atlas.line_glyph_slab[cached->glyph_offset];
        BkVec4 col = { r, g, b, a };
        BkVec4 clip = { clip_x, clip_y, clip_w, clip_h };
        BkVec4 xf = { 0.0f, 0.0f, 0.0f, 1.0f };
        for (uint32_t i = 0; i < n; i++) {
            const BkCachedGlyph *cg = &src[i];
            BkGlyphInstance *inst = &out_glyphs[i];
            inst->rect = (BkVec4){ emitOx + cg->rel_x_px, baselinePx + cg->rel_y_px, cg->w_px, cg->h_px };
            inst->uv_rect = (BkVec4){ cg->u0, cg->v0, cg->u1, cg->v1 };
            inst->color = col;
            inst->clip_rect = clip;
            inst->flags = (BkVec4){
                cg->is_color ? 1.0f : 0.0f,
                cg->is_color ? 0.0f : 1.0f,
                cg->is_color ? 0.0f : (float)vibrancy_mode,
                bk_atlas_tag(&eng->atlas, cg->page),
            };
            inst->xform = xf;
        }
        return n;
    }

    uint32_t emitted = 0;

    @autoreleasepool {
        BkFontEntry *fe = bk_atlas_get_font(&eng->atlas, font_size_pt, weight, mono & 7u);
        NSString *ns = [[NSString alloc] initWithBytes:text length:text_len encoding:NSUTF8StringEncoding];
        if (!ns) return 0;
        NSDictionary *attrs = bk_paragraph_attrs(fe->ct_attrs, mono);
        NSAttributedString *as = [[NSAttributedString alloc] initWithString:ns attributes:attrs];
        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);

        CGFloat asc = 0, desc = 0, lead = 0;
        double lineW = CTLineGetTypographicBounds(line, &asc, &desc, &lead);
        if (out_w_pt) *out_w_pt = (float)lineW;
        if (out_h_pt) *out_h_pt = bk_font_line_height(fe);

        // Round the baseline ONCE per line; glyph bearing_y is an exact integer.
        float baselinePx = roundf((y_pt + fe->ascent) * scale);
        float originX = x_pt * scale;

        CFArrayRef runs = CTLineGetGlyphRuns(line);
        CFIndex runCount = CFArrayGetCount(runs);
        for (CFIndex ri = 0; ri < runCount && emitted < max_glyphs; ri++) {
            CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, ri);
            CFIndex gCount = CTRunGetGlyphCount(run);
            if (gCount <= 0) continue;

            NSDictionary *runAttrs = (__bridge NSDictionary *)CTRunGetAttributes(run);
            CTFontRef runFont = (__bridge CTFontRef)runAttrs[(__bridge NSString *)kCTFontAttributeName];
            if (!runFont) runFont = fe->font;
            uint64_t fontId = bk_font_identity_key(runFont, fe->font, fe->key);

            CGGlyph stackGlyphs[256];
            CGPoint stackPos[256];
            CGGlyph *gArr = (gCount <= 256) ? stackGlyphs : (CGGlyph *)malloc((size_t)gCount * sizeof(CGGlyph));
            CGPoint *pArr = (gCount <= 256) ? stackPos : (CGPoint *)malloc((size_t)gCount * sizeof(CGPoint));
            if (!gArr || !pArr) { // only the heap arrays can be NULL; draw the other runs
                free(gArr);
                free(pArr);
                continue;
            }

            CTRunGetGlyphs(run, CFRangeMake(0, gCount), gArr);
            CTRunGetPositions(run, CFRangeMake(0, gCount), pArr);

            for (CFIndex gi = 0; gi < gCount && emitted < max_glyphs; gi++) {
                float penX = originX + (float)pArr[gi].x * scale;
                int pxInt = 0;
                uint32_t gPhase = 0;
                if (useSubX) {
                    bk_quantize_subpixel_x(penX, &pxInt, &gPhase);
                }
                BkGlyphEntry *ge = bk_atlas_rasterize_glyph(eng->device, &eng->atlas, runFont, fontId, gArr[gi], scale, gPhase);
                if (!ge || ge->width_px <= 0.0f || ge->height_px <= 0.0f) continue;

                float gx = useSubX ? ((float)pxInt + ge->bearing_x) : (penX + ge->bearing_x);
                float gy = baselinePx - roundf((float)pArr[gi].y * scale) - ge->bearing_y;

                BkGlyphInstance *inst = &out_glyphs[emitted++];
                inst->rect = (BkVec4){ gx, gy, ge->width_px, ge->height_px };
                inst->uv_rect = (BkVec4){ ge->u0, ge->v0, ge->u1, ge->v1 };
                inst->color = (BkVec4){ r, g, b, a };
                inst->clip_rect = (BkVec4){ clip_x, clip_y, clip_w, clip_h };
                inst->flags = (BkVec4){
                    ge->is_color ? 1.0f : 0.0f,
                    ge->is_color ? 0.0f : 1.0f,
                    ge->is_color ? 0.0f : (float)vibrancy_mode,
                    bk_atlas_tag(&eng->atlas, ge->page),
                };
                inst->xform = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };
            }

            if (gCount > 256) {
                free(gArr);
                free(pArr);
            }
        }
        CFRelease(line);
    }
    return emitted;
}

uint32_t bk_metal_symbol_emit(BkMetalEngine *eng,
                              const uint8_t *sym_name, size_t sym_len,
                              float x_pt, float y_pt, float size_pt, uint32_t weight,
                              float r, float g, float b, float a,
                              uint32_t vibrancy_mode,
                              float clip_x, float clip_y, float clip_w, float clip_h,
                              BkGlyphInstance *out_glyph) {
    if (!eng || !sym_name || sym_len == 0 || !out_glyph) return 0;
    float scale = fmaxf(1.0f, eng->atlas.backing_scale);

    BOOL flip = (weight & 0x80000000u) != 0;
    weight &= 0x7fffffffu;
    uint64_t nh = bk_fnv1a64(sym_name, sym_len);
    uint32_t qsz = (uint32_t)lroundf(size_pt * 2.0f);
    uint32_t qsc = (uint32_t)lroundf(scale * 2.0f);
    uint64_t key = nh ^ ((uint64_t)qsz << 20) ^ ((uint64_t)weight << 8) ^ (uint64_t)qsc ^ ((uint64_t)flip << 63);

    if (!eng->atlas.symbols || eng->atlas.sym_cap == 0) return 0;
    uint32_t mask = eng->atlas.sym_cap - 1u;
    uint32_t idx = (uint32_t)(key ^ (key >> 33)) & mask;
    uint32_t maxProbe = (eng->atlas.sym_cap < 32u) ? eng->atlas.sym_cap : 32u;
    BkSymbolEntry *slot = NULL;
    for (uint32_t probe = 0; probe < maxProbe; probe++) {
        BkSymbolEntry *e = &eng->atlas.symbols[(idx + probe) & mask];
        if (e->occupied && e->key == key) {
            slot = e;
            break;
        }
        if (!e->occupied && !slot) slot = e;
    }
    if ((!slot || !slot->occupied) &&
        (!slot || eng->atlas.sym_used * 10u >= eng->atlas.sym_cap * 7u) &&
        eng->atlas.sym_cap < BK_SYM_HASH_MAX) {
        if (bk_atlas_grow_symbols(&eng->atlas)) {
            mask = eng->atlas.sym_cap - 1u;
            idx = (uint32_t)(key ^ (key >> 33)) & mask;
            slot = NULL;
            maxProbe = (eng->atlas.sym_cap < 32u) ? eng->atlas.sym_cap : 32u;
            for (uint32_t probe = 0; probe < maxProbe; probe++) {
                BkSymbolEntry *e = &eng->atlas.symbols[(idx + probe) & mask];
                if (!e->occupied) { slot = e; break; }
            }
        }
    }

    if (!slot || !slot->occupied) {
        @autoreleasepool {
            NSString *name = [[NSString alloc] initWithBytes:sym_name length:sym_len encoding:NSUTF8StringEncoding];
            if (!name) return 0;
#if TARGET_OS_IPHONE
            UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:size_pt
                                                                                              weight:bk_ui_symbol_weight(weight)
                                                                                               scale:UIImageSymbolScaleDefault];
            UIImage *img = [UIImage systemImageNamed:name withConfiguration:cfg];
            if (!img) return 0;
            img = [img imageWithTintColor:[UIColor whiteColor] renderingMode:UIImageRenderingModeAlwaysOriginal];
            CGSize ptSz = img.size;
            if (ptSz.width < 1.0 || ptSz.height < 1.0) ptSz = CGSizeMake(size_pt, size_pt);
#else
            NSImage *img = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
            if (!img) return 0;
            NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration configurationWithPointSize:size_pt
                                                                                              weight:bk_ns_weight(weight)];
            NSImage *confImg = [img imageWithSymbolConfiguration:cfg];
            if (confImg) img = confImg;

            NSSize ptSz = img.size;
            if (ptSz.width < 1.0 || ptSz.height < 1.0) ptSz = NSMakeSize(size_pt, size_pt);
#endif
            int pw = (int)ceilf((float)ptSz.width * scale) + 4;
            int ph = (int)ceilf((float)ptSz.height * scale) + 4;
            const int bw = MIN(pw, BK_GLYPH_MAX_PX);
            const int bh = MIN(ph, BK_GLYPH_MAX_PX);

            int ax = 0, ay = 0;
            BOOL packed = bk_pack_alloc(&eng->atlas.monoPack, eng->atlas.mono_size, bw, bh, &ax, &ay);
            while (!packed && eng->atlas.mono_size < BK_MONO_MAX_SIZE) {
                int nextDim = eng->atlas.mono_size * 2;
                if (nextDim > BK_MONO_MAX_SIZE) nextDim = BK_MONO_MAX_SIZE;
                bk_atlas_grow_mono(eng->device, &eng->atlas, nextDim);
                packed = bk_pack_alloc(&eng->atlas.monoPack, eng->atlas.mono_size, bw, bh, &ax, &ay);
            }
            if (!packed) {
                bk_atlas_clear_mono(eng->device, &eng->atlas);
                bk_pack_alloc(&eng->atlas.monoPack, eng->atlas.mono_size, bw, bh, &ax, &ay);
                slot = &eng->atlas.symbols[idx];
            }

            uint8_t *rgba = (uint8_t *)calloc(1, (size_t)bw * (size_t)bh * 4);
            if (!rgba) return 0;
            CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            CGContextRef cg = CGBitmapContextCreate(rgba, (size_t)bw, (size_t)bh, 8, (size_t)bw * 4, cs,
                                                    kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
            CGColorSpaceRelease(cs);
            if (cg) {
                const double mx = 2.0 * bw / pw, my = 2.0 * bh / ph;
                if (flip) { CGContextTranslateCTM(cg, bw, 0); CGContextScaleCTM(cg, -1, 1); }
                CGRect drawR = CGRectMake(mx, my, (double)bw - 2.0 * mx, (double)bh - 2.0 * my);
#if TARGET_OS_IPHONE
                UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
                fmt.scale = 1.0;
                fmt.opaque = NO;
                UIGraphicsImageRenderer *ren = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(bw, bh) format:fmt];
                UIImage *rendered = [ren imageWithActions:^(UIGraphicsImageRendererContext *rctx) {
                    (void)rctx;
                    [[UIColor whiteColor] setFill];
                    [img drawInRect:drawR];
                }];
                if (rendered.CGImage) {
                    CGContextDrawImage(cg, CGRectMake(0.0, 0.0, (CGFloat)bw, (CGFloat)bh), rendered.CGImage);
                }
#else
                NSGraphicsContext *nsCtx = [NSGraphicsContext graphicsContextWithCGContext:cg flipped:NO];
                [NSGraphicsContext saveGraphicsState];
                [NSGraphicsContext setCurrentContext:nsCtx];
                [img drawInRect:drawR fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
                [NSGraphicsContext restoreGraphicsState];
#endif
                CGContextRelease(cg);
            }

            // Pack monochrome SF Symbol alpha directly into monoTex (.r8Unorm, page 0)
            // so SF Symbols batch in the exact same Metal draw call as text!
            uint8_t *r8 = (uint8_t *)malloc((size_t)bw * (size_t)bh);
            if (!r8) { // keep no slot, so the symbol is drawn the next time
                free(rgba);
                return 0;
            }
            for (int i = 0; i < bw * bh; i++) {
                r8[i] = rgba[i * 4 + 3];
            }
            [eng->atlas.monoTex replaceRegion:MTLRegionMake2D((NSUInteger)ax, (NSUInteger)ay, (NSUInteger)bw, (NSUInteger)bh)
                                  mipmapLevel:0
                                    withBytes:r8
                                  bytesPerRow:(NSUInteger)bw];
            free(r8);
            free(rgba);

            if (!slot) slot = &eng->atlas.symbols[idx];
            const float inv = 1.0f / (float)eng->atlas.mono_size;
            if (!slot->occupied) eng->atlas.sym_used++;
            slot->key = key;
            slot->occupied = YES;
            slot->u0 = (float)ax * inv;
            slot->v0 = (float)ay * inv;
            slot->u1 = (float)(ax + bw) * inv;
            slot->v1 = (float)(ay + bh) * inv;
            slot->width_px = (float)pw;
            slot->height_px = (float)ph;
            eng->atlas.cached_count++;
        }
    }

    float cx = roundf(x_pt * scale - slot->width_px * 0.5f);
    float cy = roundf(y_pt * scale - slot->height_px * 0.5f);
    out_glyph->rect = (BkVec4){ cx, cy, slot->width_px, slot->height_px };
    out_glyph->uv_rect = (BkVec4){ slot->u0, slot->v0, slot->u1, slot->v1 };
    out_glyph->color = (BkVec4){ r, g, b, a };
    out_glyph->clip_rect = (BkVec4){ clip_x, clip_y, clip_w, clip_h };
    // Unified in monoTex (page 0, isR8Mono=1) -> shares single Metal draw call with text & GlyphVibrancy!
    out_glyph->flags = (BkVec4){ 0.0f, 1.0f, (float)vibrancy_mode, bk_atlas_tag(&eng->atlas, 0) };
    out_glyph->xform = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };
    return 1;
}
