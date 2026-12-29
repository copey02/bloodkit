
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

/// Diagnostic seam used by the native regression tests: count distinct valid truncation cache entries.
uint32_t bk_text_truncation_cache_count(void) {
    uint32_t n = 0u;
    for (uint32_t i = 0u; i < 1024u; i++) if (g_truncCache[i].valid) n++;
    return n;
}

/// Clears the truncation cache so tests can count fresh entries deterministically.
void bk_text_truncation_cache_clear(void) {
    memset(g_truncCache, 0, sizeof(g_truncCache));
}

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
    // Encode the full font-style bitmask (proportional/mono/tabular/italic) with the other key inputs.
    uint64_t key = bk_fnv1a64(text, text_len);
    key = (key ^ (uint64_t)qw) * 1099511628211ULL;
    key = (key ^ (uint64_t)qsz) * 1099511628211ULL;
    key = (key ^ (uint64_t)weight) * 1099511628211ULL;
    key = (key ^ (uint64_t)mono) * 1099511628211ULL;
    BkTruncCacheEntry *ce = &g_truncCache[key & 1023u];
    if (ce->valid && ce->key == key && ce->result <= text_len) {
        return ce->result;
    }

    @autoreleasepool {
        CFDictionaryRef attrs = NULL;
        __attribute__((objc_precise_lifetime)) NSDictionary *paragraph;
        CFStringRef cfStr = NULL;
        CTLineRef line = NULL;
        if (ctl) {
            paragraph = bk_paragraph_attrs(eng->atlas.fonts[ctl->font_slot].ct_attrs, mono);
            attrs = (__bridge CFDictionaryRef)paragraph;
            cfStr = (CFStringRef)CFRetain(ctl->cf_str);
            line = (CTLineRef)CFRetain(ctl->line);
        } else {
            // Longer than BK_LINE_MAX_BYTES, so not in the line cache
            BkFontEntry *fe = bk_atlas_get_font(&eng->atlas, font_size_pt, weight, mono & 7u);
            if (!fe || !fe->ct_attrs) return 0;
            paragraph = bk_paragraph_attrs(fe->ct_attrs, mono);
            attrs = (__bridge CFDictionaryRef)paragraph;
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

// A piece of text that stays on one line, with the spaces after it. `x0` and `x1` are where it starts and where its last
// letter ends when the whole text is on one line.
typedef struct { uint32_t start, end; float x0, x1; BOOL word, spaced, hard; } BkWrapPiece;

// What stays the same at every width. The TextKit objects are made only when a width needs them.
@interface BKWrapLayout : NSObject {
@public
    id font;
    NSString *string;
    NSData *offsets;
    NSData *pieces; // nil if only TextKit may break this text
    NSTextStorage *storage;
    BOOL rtl;
    NSLayoutManager *manager;
    NSTextContainer *container;
}
@end
@implementation BKWrapLayout
@end

// Letters, digits and punctuation that CoreText and TextKit break and measure alike. Any other script or symbol, and a tab
// or carriage return, is left to TextKit.
static BOOL bk_wrap_is_plain(unichar c) {
    if (c < 0x80) return c == '\n' || (c >= 0x20 && c < 0x7F && !strchr("$+<=>\\^`|~", c));
    if (c >= 0xC0 && c <= 0x17F) return c != 0xD7 && c != 0xF7;
    if (c >= 0x386 && c <= 0x3CE) return c != 0x387 && c != 0x38B && c != 0x38D && c != 0x3A2; // the last three are unassigned
    if (c >= 0x400 && c <= 0x45F) return YES;
    return c == 0x2013 || c == 0x2014 || c == 0x2018 || c == 0x2019 || c == 0x201C || c == 0x201D || c == 0x2026;
}

static BOOL bk_wrap_is_plain_text(NSString *text) {
    CFIndex len = (CFIndex)text.length;
    CFStringInlineBuffer chars;
    CFStringInitInlineBuffer((__bridge CFStringRef)text, &chars, CFRangeMake(0, len));
    for (CFIndex i = 0; i < len; i++) {
        if (!bk_wrap_is_plain(CFStringGetCharacterFromInlineBuffer(&chars, i))) return NO;
    }
    return YES;
}

/// Where each UTF-16 unit starts on a line that runs from left to right, and where the last one ends. Asking CoreText for one
/// offset at a time takes longer than shaping the line.
static NSData *bk_wrap_offsets(CTLineRef line, NSUInteger len) {
    NSMutableData *offsets = [NSMutableData dataWithLength:(len + 1) * sizeof(float)];
    float *x = offsets.mutableBytes;
    CFArrayRef runs = CTLineGetGlyphRuns(line);
    for (CFIndex i = 0; i < CFArrayGetCount(runs); i++) {
        CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, i);
        if (CTRunGetStatus(run) & kCTRunStatusRightToLeft) return nil;
        CFIndex at[128], glyphs = CTRunGetGlyphCount(run);
        CGSize advances[128];
        for (CFIndex g = 0; g < glyphs; g += 128) {
            CFRange part = CFRangeMake(g, MIN(glyphs - g, 128));
            CTRunGetStringIndices(run, part, at);
            CTRunGetAdvances(run, part, advances);
            for (CFIndex k = 0; k < part.length; k++) {
                if (at[k] < 0 || (NSUInteger)at[k] >= len) return nil;
                x[at[k] + 1] += (float)advances[k].width;
            }
        }
    }
    for (NSUInteger i = 0; i < len; i++) x[i + 1] += x[i];
    return offsets;
}

/// Main thread only. `line` is the whole text on one line.
static NSData *bk_wrap_pieces(NSString *text, CTLineRef line, const uint32_t *u16ToU8) {
    static CFStringTokenizerRef breaks; // making one takes ten times as long as using it
    CFIndex len = (CFIndex)text.length;
    NSData *offsets = bk_wrap_offsets(line, text.length);
    if (!offsets) return nil;
    const float *x = offsets.bytes;
    if (!breaks) breaks = CFStringTokenizerCreate(kCFAllocatorDefault, CFSTR(""), CFRangeMake(0, 0), kCFStringTokenizerUnitLineBreak, NULL);
    if (!breaks) return nil;
    CFStringTokenizerSetString(breaks, (__bridge CFStringRef)text, CFRangeMake(0, len));
    CFStringInlineBuffer chars;
    CFStringInitInlineBuffer((__bridge CFStringRef)text, &chars, CFRangeMake(0, len));
    NSMutableData *pieces = [NSMutableData data];
    CFIndex at = 0;
    while (at < len && CFStringTokenizerAdvanceToNextToken(breaks) != kCFStringTokenizerTokenNone) {
        CFRange r = CFStringTokenizerGetCurrentTokenRange(breaks);
        if (r.location != at || r.length <= 0) break;
        CFIndex end = at + r.length, ink = end;
        BOOL hard = CFStringGetCharacterFromInlineBuffer(&chars, end - 1) == '\n';
        while (ink > at) {
            unichar c = CFStringGetCharacterFromInlineBuffer(&chars, ink - 1);
            if (c != ' ' && c != '\n') break;
            ink--;
        }
        BOOL word = NO;
        for (CFIndex i = at; i < ink && !word; i++) {
            unichar c = CFStringGetCharacterFromInlineBuffer(&chars, i);
            word = c < 0x80 ? isalnum(c) != 0 : c < 0x2000;
        }
        [pieces appendBytes:&(BkWrapPiece){
            .start = u16ToU8[at], .end = u16ToU8[hard ? end - 1 : end], .x0 = x[at], .x1 = x[ink],
            .word = word, .spaced = ink < end, .hard = hard,
        } length:sizeof(BkWrapPiece)];
        at = end;
    }
    CFStringTokenizerSetString(breaks, CFSTR(""), CFRangeMake(0, 0)); // it would keep the text
    return at == len ? pieces : nil;
}

// Breaks the text by adding up widths. Returns nil whenever TextKit could decide otherwise: a line within a hair of the
// width (letters are spaced a little differently at the end of a line), a word wider than the line, or a paragraph whose
// last line is a single word, which TextKit may give company from the line above. The hair is wider where a line starts or
// ends without a space, after a dash for example: the two letters there may have been kerned.
static NSMutableData *bk_wrap_plain_lines(NSData *pieces, float max_w, float font_size) {
    const BkWrapPiece *p = pieces.bytes;
    NSUInteger n = pieces.length / sizeof(BkWrapPiece);
    NSMutableData *lines = [NSMutableData data];
    BOOL first = YES; // of its paragraph
    for (NSUInteger i = 0; i < n;) {
        NSUInteger from = i;
        BOOL hard = NO;
        uint32_t words = 0;
        for (; i < n && !hard; i++) {
            float room = max_w - (p[i].x1 - p[from].x0);
            BOOL spaced = (p[i].spaced || i + 1 == n) && (from == 0 || p[from - 1].spaced);
            if (fabsf(room) < font_size * (spaced ? 0.06f : 0.25f)) return nil;
            if (room < 0.0f) break;
            hard = p[i].hard;
            words += p[i].word && (p[i].spaced || hard || i + 1 == n); // “to—from” counts once
        }
        if (i == from) return nil;
        BOOL last = hard || i == n;
        if (last && !first && words < 2) return nil;
        [lines appendBytes:&(BkWrapLine){ p[from].start, p[i - 1].end } length:sizeof(BkWrapLine)];
        first = last;
    }
    // A text that ends in a line break has an empty last line, as in Apple's labels
    if (n > 0 && p[n - 1].hard) {
        uint32_t end = p[n - 1].end + 1;
        [lines appendBytes:&(BkWrapLine){ end, end } length:sizeof(BkWrapLine)];
    }
    return lines;
}

static BKWrapLayout *bk_wrap_prepare(const uint8_t *text, size_t text_len, id font) {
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

    BKWrapLayout *layout = [BKWrapLayout new];
    layout->font = font;
    layout->string = ns;
    layout->offsets = offsets;
    return layout;
}

static void bk_wrap_textkit(BKWrapLayout *layout, CGSize size) {
    if (layout->manager) {
        layout->container.size = size;
        return;
    }
    // Break lines as Apple's own labels do (no lone last word): NSTextField and UILabel use the standard strategy.
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    ps.baseWritingDirection = layout->rtl ? NSWritingDirectionRightToLeft : NSWritingDirectionNatural;
    ps.lineBreakMode = NSLineBreakByWordWrapping;
    ps.lineBreakStrategy = NSLineBreakStrategyStandard;
    NSDictionary *attrs = @{
        NSFontAttributeName: layout->font,
        NSParagraphStyleAttributeName: ps,
    };
    layout->storage = [[NSTextStorage alloc] initWithString:layout->string attributes:attrs];
    layout->manager = [[NSLayoutManager alloc] init];
    layout->container = [[NSTextContainer alloc] initWithSize:size];
    layout->container.lineFragmentPadding = 0.0;
    [layout->manager addTextContainer:layout->container];
    [layout->storage addLayoutManager:layout->manager];
}

static NSMutableData *bk_wrap_textkit_lines(BKWrapLayout *layout, const uint8_t *text, float max_w) {
    bk_wrap_textkit(layout, CGSizeMake(max_w, CGFLOAT_MAX));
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
            [lines appendBytes:&(BkWrapLine){ u16ToU8[u16Len], u16ToU8[u16Len] } length:sizeof(BkWrapLine)];
        }
    }

    // Fallback to CTTypesetter if TextKit produced 0 lines (e.g. whitespace-only string)
    if (lines.length == 0) {
        NSDictionary *ctAttrs = @{ (__bridge NSString *)kCTFontAttributeName: layout->font };
        NSAttributedString *as = [[NSAttributedString alloc] initWithString:layout->string attributes:ctAttrs];
        CTTypesetterRef ts = CTTypesetterCreateWithAttributedString((__bridge CFAttributedStringRef)as);
        if (ts) {
            CFIndex idx = 0;
            CFIndex total = (CFIndex)u16Len;
            while (idx < total) {
                CFIndex count = CTTypesetterSuggestLineBreak(ts, idx, (double)max_w);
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
    return lines;
}

// Only the main thread shares mutable TextKit objects. Cap both the number of texts and the length of each.
#define BK_WRAP_LAYOUT_CAP 1024
static NSMutableDictionary<NSData *, BKWrapLayout *> *g_wrapLayouts;
static NSData *g_wrapLayoutKeys[BK_WRAP_LAYOUT_CAP]; // oldest first from g_wrapLayoutNext on
static NSUInteger g_wrapLayoutNext;

static void bk_wrap_clear_layouts(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ bk_wrap_clear_layouts(); });
        return;
    }
    @autoreleasepool {
        g_wrapLayouts = nil;
        for (NSUInteger i = 0; i < BK_WRAP_LAYOUT_CAP; i++) g_wrapLayoutKeys[i] = nil;
        g_wrapLayoutNext = 0;
    }
}

static BKWrapLayout *bk_wrap_layout(BkMetalEngine *eng, NSData *key, const uint8_t *text, size_t text_len, id font) {
    BOOL rtl = (((const BkWrapKey *)key.bytes)->mono & BK_TEXT_RTL) != 0;
    if (![NSThread isMainThread] || text_len > BK_LINE_MAX_BYTES) {
        BKWrapLayout *layout = bk_wrap_prepare(text, text_len, font);
        if (layout) layout->rtl = rtl;
        return layout;
    }

    // Omit only the leading width from the result key. Keep the exact font arguments and all the text bytes.
    NSData *identity = [key subdataWithRange:NSMakeRange(sizeof(float), key.length - sizeof(float))];
    BKWrapLayout *layout = g_wrapLayouts[identity];
    // The atlas buckets sizes in quarter points. Check the actual font too in case the bucket was repopulated.
    if (layout && layout->font == font) return layout;

    BKWrapLayout *fresh = bk_wrap_prepare(text, text_len, font);
    if (fresh) fresh->rtl = rtl;
    if (!fresh) return nil;
    if (!fresh->rtl && bk_wrap_is_plain_text(fresh->string)) {
        const BkWrapKey *k = key.bytes;
        const BkCTLineEntry *whole = bk_atlas_get_ctline(&eng->atlas, text, text_len, k->size, k->weight, k->mono, NULL);
        if (whole) fresh->pieces = bk_wrap_pieces(fresh->string, whole->line, fresh->offsets.bytes);
    }
    if (!layout) {
        if (!g_wrapLayouts) g_wrapLayouts = [NSMutableDictionary dictionary];
        NSData *oldest = g_wrapLayoutKeys[g_wrapLayoutNext];
        if (oldest) [g_wrapLayouts removeObjectForKey:oldest];
        g_wrapLayoutKeys[g_wrapLayoutNext] = identity;
        g_wrapLayoutNext = (g_wrapLayoutNext + 1) % BK_WRAP_LAYOUT_CAP;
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

        BkFontEntry *fe = bk_atlas_get_font(&eng->atlas, font_size_pt, weight, mono & 7u);
        BKWrapLayout *layout = bk_wrap_layout(eng, key, text, text_len, (__bridge id)fe->font);
        if (!layout) return 0;
        NSMutableData *lines = layout->pieces ? bk_wrap_plain_lines(layout->pieces, max_w_pt, font_size_pt) : nil;
        if (!lines) lines = bk_wrap_textkit_lines(layout, text, max_w_pt);
        [bk_wrap_cache() setObject:lines forKey:key cost:key.length + lines.length];
        return bk_wrap_copy_lines(lines, out_starts, out_ends, max_lines);
    }
}
