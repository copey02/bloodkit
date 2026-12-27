// Run with scripts/test-text-wrapping.sh.
#import "../mac/bloodkit_metal.m"
#include <assert.h>

// The headless engine never wakes a window or draws scroll tiles.
void bk_app_wake_window(uint64_t handle) { (void)handle; abort(); }
void bk_scroll_log_record_tile_draw(double ms) { (void)ms; abort(); }
void bk_scroll_log_record_tile_miss(uint32_t missing) { (void)missing; abort(); }

// Get the reference byte ranges from NSString, independently of the renderer's offset table.
static BKWrapLayout *check(BkMetalEngine *eng, NSString *string, float width, float size, uint32_t weight, uint32_t mono) {
    NSData *utf8 = [string dataUsingEncoding:NSUTF8StringEncoding];
    const uint8_t *text = utf8.bytes;
    size_t len = utf8.length;
    uint32_t starts[512], ends[512], first, last;
    // Start with a clamped request. The result cache must still have the entire paragraph.
    assert(bk_metal_text_wrap_lines(eng, text, len, width, size, weight, mono, &first, &last, 1) == 1);
    uint32_t count = bk_metal_text_wrap_lines(eng, text, len, width, size, weight, mono, starts, ends, 512);
    assert(count && count < 512 && starts[0] == first && ends[0] == last);

    id font = (__bridge id)bk_atlas_get_font(&eng->atlas, size, weight, mono)->font;
    CGSize bounds = CGSizeMake(MAX(width, 8), CGFLOAT_MAX);
    BKWrapLayout *cold = bk_wrap_prepare(text, len, font);
    bk_wrap_textkit(cold, bounds);
    NSLayoutManager *lm = cold->manager;
    [lm ensureLayoutForTextContainer:cold->container];
    BKWrapLayout *warm = nil;
    BOOL shared = NO; // TextKit laid out the cached text at this width.
    for (BKWrapLayout *entry in g_wrapLayouts.objectEnumerator) {
        if (entry->font == font && [entry->string isEqualToString:string]) {
            warm = entry;
            break;
        }
    }
    if (len <= BK_LINE_MAX_BYTES) {
        assert(warm);
        shared = warm->manager && CGSizeEqualToSize(warm->container.size, bounds);
        assert(shared || warm->pieces); // Only plain text may skip TextKit.
        if (shared) assert(CGRectEqualToRect([lm usedRectForTextContainer:cold->container],
                                             [warm->manager usedRectForTextContainer:warm->container]));
    } else {
        assert(!warm);
    }

    uint32_t n = 0;
    NSRange range = [lm glyphRangeForTextContainer:cold->container];
    for (NSUInteger i = range.location; i < NSMaxRange(range); n++) {
        NSRange glyphs;
        CGRect used = [lm lineFragmentUsedRectForGlyphAtIndex:i effectiveRange:&glyphs];
        if (shared) {
            NSRange actual;
            CGRect rect = [warm->manager lineFragmentUsedRectForGlyphAtIndex:i effectiveRange:&actual];
            assert(NSEqualRanges(actual, glyphs) && CGRectEqualToRect(rect, used));
        }
        NSRange chars = [lm characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
        while (chars.length) {
            unichar c = [string characterAtIndex:NSMaxRange(chars) - 1];
            if (c != '\r' && c != '\n') break;
            chars.length--;
        }
        NSUInteger start = [[string substringToIndex:chars.location] lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        NSData *line = [[string substringWithRange:chars] dataUsingEncoding:NSUTF8StringEncoding];
        assert(n < count && starts[n] == start && ends[n] == start + line.length);
        assert(!line.length || !memcmp(text + starts[n], line.bytes, line.length));
        i = NSMaxRange(glyphs);
    }
    if (lm.extraLineFragmentTextContainer) {
        assert(n < count && starts[n] == len && ends[n] == len);
        n++;
    }
    assert(count == n);
    return warm;
}

static void sweep(BkMetalEngine *eng, NSString *text, float size, uint32_t weight, uint32_t mono) {
    BKWrapLayout *original = check(eng, text, 800, size, weight, mono);
    for (float w = 780; w >= 180; w -= 20) {
        @autoreleasepool {
            assert(check(eng, text, w, size, weight, mono) == original);
        }
    }
    for (NSNumber *w in @[@72.25, @18, @4, @72.5, @390, @799.75])
        assert(check(eng, text, w.floatValue, size, weight, mono) == original);
}

static void check_isolation(BkMetalEngine *eng) {
    NSString *text = @"A paragraph for two threads שלום";
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    BKWrapLayout *layout = check(eng, text, 100, 13, 400, 0);
    assert(check(eng, text, 200, 13, 400, 0) == layout);
    uint32_t starts[32], ends[32];
    assert(bk_metal_text_wrap_lines(eng, bytes.bytes, bytes.length, 100, 13, 400, 0, starts, ends, 32));
    assert(layout->container.size.width == 200); // Repeated width skipped reflow.

    // Only one thread uses the engine at a time. A new width off main must leave the shared layout alone.
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [NSThread detachNewThreadWithBlock:^{
        @autoreleasepool {
            uint32_t a[32], b[32];
            assert(!NSThread.isMainThread);
            assert(bk_metal_text_wrap_lines(eng, bytes.bytes, bytes.length, 150, 13, 400, 0, a, b, 32));
        }
        dispatch_semaphore_signal(done);
    }];
    assert(!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)));
    assert(layout->container.size.width == 200 && g_wrapLayouts.count == 1);
}

// Random text at random widths. Whenever the plain breaker answers, it must give TextKit's lines.
static void check_plain(BkMetalEngine *eng) {
    srand48(20);
    NSArray *words = [@"harbor a quiet morning between the lanterns and every southbound ferry left on time AV To Wa. fi office, (hello) "
        "well-known 3.14 it’s “quoted” — en–dash … e.g. I x 1 2 3 incomprehensibilities 12:30 A.M. résumé ! ?! ‘b’ and/or Привет мир "
        "Ελληνικά user@example.com #tag 50% a&b [y] snake_case https://example.com/a?b -- T. P," componentsSeparatedByString:@" "];
    NSString *letters = @"abcdefgh ijklmno pqrstuvw xyz ABCTVWY 0123456789 .,'\"()-:;!?/@#%&*[]{}_ éßŁžΩЖяё–—‘’“”… ";
    const float sizes[] = {11, 13, 15.25, 17, 22, 34};
    long asked = 0, plain = 0;
    for (int t = 0; t < 1200; t++) {
        @autoreleasepool {
            NSMutableString *string = [NSMutableString string];
            int n = 1 + (int)(drand48() * (t % 3 ? 45 : 160));
            for (int i = 0; i < n; i++) {
                double r = drand48();
                if (t % 3 == 0) {
                    [string appendFormat:@"%C", [letters characterAtIndex:(NSUInteger)(drand48() * (double)letters.length)]];
                } else {
                    [string appendString:words[(NSUInteger)(drand48() * (double)words.count)]];
                    [string appendString:r < 0.03 ? @"\n" : r < 0.06 ? @"  " : r < 0.09 ? @"" : @" "];
                }
            }
            NSData *utf8 = [string dataUsingEncoding:NSUTF8StringEncoding];
            float size = sizes[t % 6];
            uint32_t weight = t % 4 ? 400 : 600, mono = t % 19 ? 0 : 1;
            id font = (__bridge id)bk_atlas_get_font(&eng->atlas, size, weight, mono)->font;
            BKWrapLayout *layout = bk_wrap_prepare(utf8.bytes, utf8.length, font);
            const BkCTLineEntry *whole = bk_atlas_get_ctline(&eng->atlas, utf8.bytes, utf8.length, size, weight, mono, NULL);
            assert(bk_wrap_is_plain_text(string) && whole);
            layout->pieces = bk_wrap_pieces(string, whole->line, layout->offsets.bytes);
            assert(layout->pieces);
            for (int i = 0; i < 30; i++) {
                float width = size * (3 + (float)drand48() * 55);
                if (i % 2) width = floorf(width);
                NSData *lines = bk_wrap_plain_lines(layout->pieces, width, size);
                asked++;
                if (!lines) continue;
                plain++;
                assert([lines isEqualToData:bk_wrap_textkit_lines(layout, utf8.bytes, width)]);
            }
        }
    }
    assert(plain > asked / 2); // Else the breaker is no longer worth having.
}

static void check_reclaim(BkMetalEngine *eng) {
    __weak BKWrapLayout *layout;
    __weak NSLayoutManager *manager;
    __weak NSTextStorage *storage;
    @autoreleasepool {
        BKWrapLayout *cached = check(eng, @"Reclaimed שלום text", 88, 13, 400, 0);
        layout = cached;
        manager = cached->manager;
        storage = cached->storage;
        assert(layout && manager && storage);
    }
    bk_metal_reclaim_memory(eng);
    assert(!layout && !manager && !storage && g_wrapLayouts.count == 0);
    for (int i = 0; i < 3; i++) {
        @autoreleasepool { check(eng, @"Reclaimed שלום text", 90 + (float)i, 13, 400, 0); }
    }
    assert(g_wrapLayouts.count == 1);
}

int main(void) {
    @autoreleasepool {
        BkMetalEngine *eng = bk_metal_create(nil, YES);
        assert(eng);
        NSArray *texts = @[
            @"A single paragraph with a long final word, numbers 0123456789 and punctuation. Repeat until the last word wraps.",
            @"مرحبا بالعالم، هذه جملة باللغة العربية مع الأرقام ١٢٣ والنص المختلط",
            @"שָׁלוֹם עֲלֵיכֶם חֲבֵרִים שלום עולם, זה טקסט ארוך מאוד",
            @"Version 12 (ملف جديد) — שלום 42 family 👨‍👩‍👧‍👦 and 👩🏽‍💻",
            @"café cafe\u0301 🇯🇵 日本語のとても長い題名です 中文 한국어\n",
            @"\nFirst\rsecond\r\n\r\nlast\r\n", @"one\rtwo\r", @"\n", @" \t  ",
        ];
        __weak BKWrapLayout *old;
        @autoreleasepool {
            check_isolation(eng);
            old = g_wrapLayouts.allValues.firstObject;
        }
        for (NSString *string in texts) {
            for (uint32_t mono = 0; mono <= 2; mono++) {
                for (uint32_t weight = 400; weight <= 700; weight += 300) {
                    @autoreleasepool {
                        sweep(eng, string, 13, weight, mono);
                        sweep(eng, string, 17.25, weight, mono);
                    }
                }
            }
        }
        assert(g_wrapLayouts.count == 1 + texts.count * 12);
        for (int i = 0; i <= BK_WRAP_LAYOUT_CAP; i++) {
            @autoreleasepool {
                NSString *row = [NSString stringWithFormat:@"Another row %d: שלום and 👩🏽‍💻", i];
                check(eng, row, 88, 13, 400, 0);
                assert(g_wrapLayouts.count <= BK_WRAP_LAYOUT_CAP);
            }
        }
        assert(!old && g_wrapLayouts.count == BK_WRAP_LAYOUT_CAP);
        check(eng, texts.firstObject, 193, 13, 400, 0);
        check(eng, [@"abcdef " stringByPaddingToLength:BK_LINE_MAX_BYTES + 1 withString:@"xyz " startingAtIndex:0],
              300, 13, 400, 0);
        check_reclaim(eng);
        check_plain(eng);
        bk_metal_destroy(eng);
        puts("TextKit wrap parity passed");
    }
}
