
// ----------------------------------------------------------------------------
// CoreText Word-Wrapped Paragraph Line Breaker (UTF-8 Byte Offsets)
// ----------------------------------------------------------------------------

uint32_t bk_metal_text_wrap_lines(BkMetalEngine *eng,
                                  const uint8_t *text, size_t text_len,
                                  float max_w_pt, float font_size_pt, uint32_t weight, uint32_t mono,
                                  uint32_t *out_starts, uint32_t *out_ends, size_t max_lines);

// Single-call CoreText UTF-8 truncation index with 128-slot cache (zero CTLine alloc on warm frames!)
typedef struct {
    uint64_t key;
    uint32_t result;
    BOOL valid;
} BkTruncCacheEntry;

static BkTruncCacheEntry g_truncCache[1024];

/// The width of each UTF-16 unit of the line, by its place in the text, or nil if the whole line runs from left to right.
static NSData *bk_rtl_advances(CTLineRef line, NSUInteger len) {
    CFArrayRef runs = CTLineGetGlyphRuns(line);
    CFIndex count = CFArrayGetCount(runs);
    BOOL rtl = NO;
    for (CFIndex i = 0; i < count && !rtl; i++) {
        rtl = (CTRunGetStatus((CTRunRef)CFArrayGetValueAtIndex(runs, i)) & kCTRunStatusRightToLeft) != 0;
    }
    if (!rtl) return nil;
    NSMutableData *advances = [NSMutableData dataWithLength:len * sizeof(CGFloat)];
    CGFloat *adv = (CGFloat *)advances.mutableBytes;
    for (CFIndex i = 0; i < count; i++) {
        CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, i);
        CFIndex glyphs = CTRunGetGlyphCount(run);
        for (CFIndex g = 0; g < glyphs; g++) {
            CFIndex at = 0;
            CGSize size = CGSizeZero;
            CTRunGetStringIndices(run, CFRangeMake(g, 1), &at);
            CTRunGetAdvances(run, CFRangeMake(g, 1), &size);
            if (at >= 0 && (NSUInteger)at < len) adv[at] += size.width;
        }
    }
    return advances;
}

/// How many UTF-16 units from the start of the text fit in `max_w` points, never part of a character.
/// From left to right, that is where `max_w` falls on the line. With Hebrew or Arabic in it, a place on the line says nothing
/// about how much text comes before it. Then the widths are added up in reading order, and the result is measured by itself,
/// because an Arabic letter changes its form when it becomes the last one.
static NSUInteger bk_truncate_utf16(CTLineRef line, CFStringRef cfStr, CFDictionaryRef attrs, CGFloat max_w) {
    NSString *str = (__bridge NSString *)cfStr;
    NSUInteger end = 0;
    NSData *advances = bk_rtl_advances(line, str.length);
    if (advances) {
        const CGFloat *adv = (const CGFloat *)advances.bytes;
        for (CGFloat w = 0.0; end < str.length && w + adv[end] <= max_w; end++) w += adv[end];
    } else {
        CFIndex idx = CTLineGetStringIndexForPosition(line, CGPointMake(max_w, 0.0));
        end = (NSUInteger)MIN(MAX(idx, (CFIndex)0), (CFIndex)str.length);
        while (end > 0 && CTLineGetOffsetForStringIndex(line, (CFIndex)end, NULL) > max_w + 0.5) end--;
    }
    while (end > 0) {
        NSRange last = [str rangeOfComposedCharacterSequenceAtIndex:end - 1];
        if (NSMaxRange(last) > end) end = last.location;
        if (!advances || end == 0) break;
        CFAttributedStringRef start = CFAttributedStringCreate(kCFAllocatorDefault, (__bridge CFStringRef)[str substringToIndex:end], attrs);
        CTLineRef cut = start ? CTLineCreateWithAttributedString(start) : NULL;
        if (start) CFRelease(start);
        if (!cut) return 0;
        double w = CTLineGetTypographicBounds(cut, NULL, NULL, NULL);
        CFRelease(cut);
        if (w <= max_w + 0.5) break;
        end--;
    }
    return end;
}

uint32_t bk_metal_text_truncate_bytes(BkMetalEngine *eng,
                                      const uint8_t *text, size_t text_len,
                                      float max_w_pt, float font_size_pt, uint32_t weight, uint32_t mono) {
    if (!eng || !text || text_len == 0 || !(max_w_pt > 1.0f)) return 0; // also when max_w_pt is NaN

    // Fast path: reuse shared CTLineRef from measure/shape cache (zero second CTLine allocation!)
    const BkCTLineEntry *ctl = bk_atlas_get_ctline(&eng->atlas, text, text_len, font_size_pt, weight, mono, NULL);
    if (ctl) {
        if (ctl->width_pt <= max_w_pt) return (uint32_t)text_len;
    } else {
        float full_w = 0.0f, full_h = 0.0f;
        bk_metal_text_measure(eng, text, text_len, font_size_pt, weight, mono, &full_w, &full_h);
        if (full_w <= max_w_pt) return (uint32_t)text_len;
    }

    uint32_t qw = (uint32_t)lroundf(max_w_pt * 2.0f);
    uint32_t qsz = (uint32_t)lroundf(font_size_pt * 4.0f);
    uint64_t key = bk_fnv1a64(text, text_len) ^ ((uint64_t)qw << 32) ^ ((uint64_t)qsz << 12) ^ ((uint64_t)weight << 1) ^ (mono ? 1ULL : 0ULL);
    BkTruncCacheEntry *ce = &g_truncCache[key & 1023u];
    if (ce->valid && ce->key == key && ce->result <= text_len) {
        return ce->result;
    }

    @autoreleasepool {
        CFDictionaryRef attrs = NULL;
        CFStringRef cfStr = NULL;
        CTLineRef line = NULL;
        if (ctl) {
            attrs = eng->atlas.fonts[ctl->font_slot].ct_attrs;
            cfStr = (CFStringRef)CFRetain(ctl->cf_str);
            line = (CTLineRef)CFRetain(ctl->line);
        } else {
            // Longer than BK_LINE_MAX_BYTES, so not in the line cache
            BkFontEntry *fe = bk_atlas_get_font(&eng->atlas, font_size_pt, weight, mono);
            if (!fe || !fe->ct_attrs) return 0;
            attrs = fe->ct_attrs;
            cfStr = CFStringCreateWithBytes(kCFAllocatorDefault, text, (CFIndex)text_len, kCFStringEncodingUTF8, false);
            if (!cfStr) return 0;
            CFAttributedStringRef cfAttr = CFAttributedStringCreate(kCFAllocatorDefault, cfStr, attrs);
            if (!cfAttr) { CFRelease(cfStr); return 0; }
            line = CTLineCreateWithAttributedString(cfAttr);
            CFRelease(cfAttr);
            if (!line) { CFRelease(cfStr); return 0; }
        }
        NSUInteger end16 = bk_truncate_utf16(line, cfStr, attrs, (CGFloat)max_w_pt);
        CFIndex usedBytes = 0;
        if (end16 > 0) CFStringGetBytes(cfStr, CFRangeMake(0, (CFIndex)end16), kCFStringEncodingUTF8, 0, false, NULL, 0, &usedBytes);
        CFRelease(line);
        CFRelease(cfStr);
        if (usedBytes < 0) usedBytes = 0;
        if ((size_t)usedBytes > text_len) usedBytes = (CFIndex)text_len;
        ce->key = key;
        ce->result = (uint32_t)usedBytes;
        ce->valid = YES;
        return (uint32_t)usedBytes;
    }
}

typedef struct { float width, size; uint64_t hash; uint32_t weight, mono; } BkWrapKey;
typedef struct { uint32_t start, end; } BkWrapLine;

// The lines of texts already laid out, so a text is laid out once and not on every frame. The key ends with the whole text,
// so two texts with the same hash stay apart. Lines are in points, so the screen's scale does not change them.
static NSCache<NSData *, NSData *> *bk_wrap_cache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 4096;
        cache.totalCostLimit = 8 * 1024 * 1024;
    });
    return cache;
}

static uint32_t bk_wrap_copy_lines(NSData *lines, uint32_t *out_starts, uint32_t *out_ends, size_t max_lines) {
    const BkWrapLine *l = (const BkWrapLine *)lines.bytes;
    uint32_t n = (uint32_t)MIN(lines.length / sizeof(BkWrapLine), max_lines);
    for (uint32_t i = 0; i < n; i++) {
        out_starts[i] = l[i].start;
        out_ends[i] = l[i].end;
    }
    return n;
}

// A width change invalidates the line fragments, but leaves the attributed text, glyphs and byte offsets reusable.
@interface BKWrapLayout : NSObject {
@public
    id font;
    NSTextStorage *storage;
    NSLayoutManager *manager;
    NSTextContainer *container;
    NSData *offsets;
}
@end
@implementation BKWrapLayout
@end

static BKWrapLayout *bk_wrap_prepare(const uint8_t *text, size_t text_len, id font, CGSize size) {
    NSString *ns = [[NSString alloc] initWithBytes:text length:text_len encoding:NSUTF8StringEncoding];
    if (!ns || ns.length == 0) return nil;

    // Build UTF-16 code-unit -> UTF-8 byte offset table for O(1) exact range mapping
    NSUInteger u16Len = ns.length;
    NSMutableData *offsets = [NSMutableData dataWithLength:(u16Len + 1) * sizeof(uint32_t)];
    uint32_t *u16ToU8 = offsets.mutableBytes;
    uint32_t bPos = 0;
    NSUInteger uPos = 0;
    while (bPos < (uint32_t)text_len && uPos < u16Len) {
        u16ToU8[uPos] = bPos;
        uint8_t c = text[bPos];
        uint32_t step = 1;
        NSUInteger uStep = 1;
        if ((c & 0x80u) == 0) {
            step = 1; uStep = 1;
        } else if ((c & 0xE0u) == 0xC0u) {
            step = 2; uStep = 1;
        } else if ((c & 0xF0u) == 0xE0u) {
            step = 3; uStep = 1;
        } else if ((c & 0xF8u) == 0xF0u) {
            step = 4; uStep = 2; // UTF-16 surrogate pair
        }
        if (bPos + step > (uint32_t)text_len) step = (uint32_t)text_len - bPos;
        if (uStep == 2 && uPos + 1 < u16Len) {
            u16ToU8[uPos + 1] = bPos;
        }
        bPos += step;
        uPos += uStep;
    }
    while (uPos <= u16Len) {
        u16ToU8[uPos++] = (uint32_t)text_len;
    }

    // Break lines as Apple's own labels do (no lone last word): NSTextField and UILabel use the standard strategy.
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    ps.lineBreakMode = NSLineBreakByWordWrapping;
    ps.lineBreakStrategy = NSLineBreakStrategyStandard;
    NSDictionary *attrs = @{
        NSFontAttributeName: font,
        NSParagraphStyleAttributeName: ps,
    };
    NSTextStorage *storage = [[NSTextStorage alloc] initWithString:ns attributes:attrs];
    NSLayoutManager *lm = [[NSLayoutManager alloc] init];
    NSTextContainer *tc = [[NSTextContainer alloc] initWithSize:size];
    tc.lineFragmentPadding = 0.0;
    [lm addTextContainer:tc];
    [storage addLayoutManager:lm];

    BKWrapLayout *layout = [BKWrapLayout new];
    layout->font = font;
    layout->storage = storage;
    layout->manager = lm;
    layout->container = tc;
    layout->offsets = offsets;
    return layout;
}

// Only the main thread shares mutable TextKit objects. Cap both the number of graphs and the text in each.
#define BK_WRAP_LAYOUT_CAP 256
static NSMutableDictionary<NSData *, BKWrapLayout *> *g_wrapLayouts;

static BKWrapLayout *bk_wrap_layout(NSData *key, const uint8_t *text, size_t text_len, id font, CGSize size) {
    if (![NSThread isMainThread] || text_len > BK_LINE_MAX_BYTES) return bk_wrap_prepare(text, text_len, font, size);

    // Omit only the leading width from the result key. Keep the exact font arguments and all the text bytes.
    NSData *identity = [key subdataWithRange:NSMakeRange(sizeof(float), key.length - sizeof(float))];
    BKWrapLayout *layout = g_wrapLayouts[identity];
    // The atlas buckets sizes in quarter points. Check the actual font too in case the bucket was repopulated.
    if (layout && layout->font == font) {
        layout->container.size = size;
        return layout;
    }

    BKWrapLayout *fresh = bk_wrap_prepare(text, text_len, font, size);
    if (!fresh) return nil;
    if (!layout) {
        static NSData *keys[BK_WRAP_LAYOUT_CAP];
        static NSUInteger next;
        if (!g_wrapLayouts) g_wrapLayouts = [NSMutableDictionary dictionary];
        if (keys[next]) [g_wrapLayouts removeObjectForKey:keys[next]];
        keys[next] = identity;
        next = (next + 1) % BK_WRAP_LAYOUT_CAP;
    }
    g_wrapLayouts[identity] = fresh;
    return fresh;
}

uint32_t bk_metal_text_wrap_lines(BkMetalEngine *eng,
                                  const uint8_t *text, size_t text_len,
                                  float max_w_pt, float font_size_pt, uint32_t weight, uint32_t mono,
                                  uint32_t *out_starts, uint32_t *out_ends, size_t max_lines) {
    if (!eng || !text || text_len == 0 || !out_starts || !out_ends || max_lines == 0) return 0;
    if (max_w_pt < 8.0f) max_w_pt = 8.0f;

    @autoreleasepool {
        BkWrapKey k = { max_w_pt, font_size_pt, bk_fnv1a64(text, text_len), weight, mono };
        NSMutableData *key = [NSMutableData dataWithCapacity:sizeof(k) + text_len];
        [key appendBytes:&k length:sizeof(k)];
        [key appendBytes:text length:text_len];
        NSData *known = [bk_wrap_cache() objectForKey:key];
        if (known) return bk_wrap_copy_lines(known, out_starts, out_ends, max_lines);

        BkFontEntry *fe = bk_atlas_get_font(&eng->atlas, font_size_pt, weight, mono);
        BKWrapLayout *layout = bk_wrap_layout(key, text, text_len, (__bridge id)fe->font, CGSizeMake(max_w_pt, CGFLOAT_MAX));
        if (!layout) return 0;
        NSLayoutManager *lm = layout->manager;
        NSTextContainer *tc = layout->container;
        NSUInteger u16Len = layout->storage.length;
        const uint32_t *u16ToU8 = layout->offsets.bytes;
        [lm ensureLayoutForTextContainer:tc];

        NSMutableData *lines = [NSMutableData data];
        NSRange glyphRange = [lm glyphRangeForTextContainer:tc];
        if (glyphRange.length > 0) {
            [lm enumerateLineFragmentsForGlyphRange:glyphRange usingBlock:^(CGRect rect, CGRect usedRect, NSTextContainer *container, NSRange gRange, BOOL *stop) {
                (void)rect; (void)usedRect; (void)container; (void)stop;
                NSRange cRange = [lm characterRangeForGlyphRange:gRange actualGlyphRange:NULL];
                NSUInteger cStart = cRange.location;
                NSUInteger cEnd = NSMaxRange(cRange);
                if (cStart > u16Len) cStart = u16Len;
                if (cEnd > u16Len) cEnd = u16Len;
                uint32_t bStart = u16ToU8[cStart];
                uint32_t bEnd = u16ToU8[cEnd];
                while (bEnd > bStart && (text[bEnd - 1] == '\n' || text[bEnd - 1] == '\r')) {
                    bEnd--;
                }
                [lines appendBytes:&(BkWrapLine){ bStart, bEnd } length:sizeof(BkWrapLine)];
            }];
            // A text that ends in a line break has an empty last line, as in Apple's labels
            if (lm.extraLineFragmentTextContainer) {
                [lines appendBytes:&(BkWrapLine){ (uint32_t)text_len, (uint32_t)text_len } length:sizeof(BkWrapLine)];
            }
        }

        // Fallback to CTTypesetter if TextKit produced 0 lines (e.g. whitespace-only string)
        if (lines.length == 0) {
            NSDictionary *ctAttrs = @{ (__bridge NSString *)kCTFontAttributeName: (__bridge id)fe->font };
            NSAttributedString *as = [[NSAttributedString alloc] initWithString:layout->storage.string attributes:ctAttrs];
            CTTypesetterRef ts = CTTypesetterCreateWithAttributedString((__bridge CFAttributedStringRef)as);
            if (ts) {
                CFIndex idx = 0;
                CFIndex total = (CFIndex)u16Len;
                while (idx < total) {
                    CFIndex count = CTTypesetterSuggestLineBreak(ts, idx, (double)max_w_pt);
                    if (count <= 0) count = 1;
                    CFIndex endIdx = idx + count;
                    if (endIdx > total) endIdx = total;
                    uint32_t bStart = u16ToU8[idx];
                    uint32_t bEnd = u16ToU8[endIdx];
                    while (bEnd > bStart && (text[bEnd - 1] == '\n' || text[bEnd - 1] == '\r')) {
                        bEnd--;
                    }
                    [lines appendBytes:&(BkWrapLine){ bStart, bEnd } length:sizeof(BkWrapLine)];
                    idx = endIdx;
                }
                CFRelease(ts);
            }
        }

        [bk_wrap_cache() setObject:lines forKey:key cost:key.length + lines.length];
        return bk_wrap_copy_lines(lines, out_starts, out_ends, max_lines);
    }
}
