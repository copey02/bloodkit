// Run with scripts/test-text-wrapping.sh.
#import "../mac/bloodkit_metal.m"
#include <assert.h>
#include <stdatomic.h>

// The headless engine never wakes a window or draws scroll tiles.
void bk_app_wake_window(uint64_t handle) { (void)handle; abort(); }
void bk_scroll_log_record_tile_draw(double ms) { (void)ms; abort(); }
void bk_scroll_log_record_tile_miss(uint32_t missing) { (void)missing; abort(); }

static long g_checks; // paragraphs compared with TextKit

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
    g_checks++;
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
    g_checks += plain;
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

// Widths around each place where a line can just hold or just lose a piece, both as measured on the whole line and as
// measured alone. The two differ where the letters at the break were kerned or joined.
static void check_close_widths(BkMetalEngine *eng) {
    const struct { float size; uint32_t weight; } fonts[] = {{13, 400}, {17.25, 700}, {34, 400}};
    NSArray *texts = @[
        @"AV To AVATAR Wa. To", @"office fi ffi affluent fjord", @"a well-known AV-To fact",
        @"state-of-the-art counter-revolutionary-anti-establishment ideas", @"from AV—To V–A office—fire on",
        @"T—A Y-T V—A P-T L—Y T-V r—T A—V",
    ];
    for (NSString *text in texts) {
        for (size_t f = 0; f < sizeof(fonts) / sizeof(fonts[0]); f++) {
            @autoreleasepool {
                float size = fonts[f].size;
                BKWrapLayout *layout = check(eng, text, 2000, size, fonts[f].weight, 0);
                assert(layout->pieces);
                const float near = size * 0.06f, wide = size * 0.25f; // how close the plain breaker leaves to TextKit
                const float gaps[] = {0, 0.001f, 0.02f, near - 0.01f, near + 0.01f, wide - 0.01f, wide + 0.01f};
                const BkWrapPiece *p = layout->pieces.bytes;
                NSUInteger n = layout->pieces.length / sizeof(BkWrapPiece);
                NSMutableSet<NSNumber *> *widths = [NSMutableSet set];
                NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
                for (NSUInteger from = 0; from < n; from++) {
                    for (NSUInteger to = from; to < n; to++) {
                        NSData *part = [utf8 subdataWithRange:NSMakeRange(p[from].start, p[to].end - p[from].start)];
                        NSString *line = [[[NSString alloc] initWithData:part encoding:NSUTF8StringEncoding]
                            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                        float alone = (float)[line sizeWithAttributes:@{NSFontAttributeName: layout->font}].width;
                        for (size_t g = 0; g < sizeof(gaps) / sizeof(gaps[0]); g++) {
                            for (int sign = -1; sign <= 1; sign += 2) {
                                [widths addObject:@(p[to].x1 - p[from].x0 + (float)sign * gaps[g])];
                                [widths addObject:@(alone + (float)sign * gaps[g])];
                            }
                        }
                    }
                }
                NSUInteger plain = 0;
                for (NSNumber *w in widths) {
                    @autoreleasepool {
                        assert(check(eng, text, w.floatValue, size, fonts[f].weight, 0) == layout);
                        plain += bk_wrap_plain_lines(layout->pieces, MAX(w.floatValue, 8), size) != nil;
                    }
                }
                assert(plain && plain < widths.count); // The widths reach both sides of the limit.
            }
        }
    }
}

// A soft hyphen allows a break that the plain breaker doesn't know, so TextKit must break the whole text.
static void check_soft_hyphens(BkMetalEngine *eng) {
    for (NSString *text in @[@"An extra\u00ADordi\u00ADnary well-known of\u00ADfice", @"incom\u00ADpre\u00ADhen\u00ADsi\u00ADbil\u00ADi\u00ADties",
                             @"\u00ADA\u00ADV To\u00AD \u00AD"]) {
        @autoreleasepool {
            NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
            BKWrapLayout *layout = check(eng, text, 400, 17, 400, 0);
            assert(!layout->pieces);
            BOOL broke = NO; // after a soft hyphen inside of the text
            for (float w = 8; w < 300; w += 0.75f) {
                @autoreleasepool {
                    assert(check(eng, text, w, 17, 400, 0) == layout);
                    uint32_t starts[64], ends[64];
                    uint32_t n = bk_metal_text_wrap_lines(eng, utf8.bytes, utf8.length, w, 17, 400, 0, starts, ends, 64);
                    for (uint32_t i = 0; i + 1 < n; i++)
                        broke |= ends[i] >= 2 && !memcmp((const char *)utf8.bytes + ends[i] - 2, "\u00AD", 2);
                }
            }
            assert(broke);
        }
    }
}

// Glyph positions are read 128 at a time, and a text of more than BK_LINE_MAX_BYTES isn't kept.
static void check_long_lines(BkMetalEngine *eng) {
    const NSUInteger lengths[] = {127, 128, 129, 255, 256, 257, BK_LINE_MAX_BYTES - 1, BK_LINE_MAX_BYTES, BK_LINE_MAX_BYTES + 1};
    for (size_t i = 0; i < sizeof(lengths) / sizeof(lengths[0]); i++) {
        for (uint32_t mono = 0; mono <= 1; mono++) {
            @autoreleasepool {
                // Without ligatures, so each letter is a glyph.
                NSString *text = [@"" stringByPaddingToLength:lengths[i] withString:@"AV To Wa. harbor lanterns " startingAtIndex:0];
                BKWrapLayout *layout = check(eng, text, 200, 13, 400, mono);
                for (float w = 201; w < 420; w += 13.5f) check(eng, text, w, 13, 400, mono);
                if (lengths[i] > BK_LINE_MAX_BYTES) continue; // check() saw that it isn't kept
                assert(layout->pieces);
                NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
                CTLineRef line = bk_atlas_get_ctline(&eng->atlas, utf8.bytes, utf8.length, 13, 400, mono, NULL)->line;
                CFArrayRef runs = CTLineGetGlyphRuns(line);
                assert(CFArrayGetCount(runs) == 1);
                CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, 0);
                assert(CTRunGetGlyphCount(run) == (CFIndex)lengths[i]);
                NSData *offsets = bk_wrap_offsets(line, text.length);
                assert(offsets);
                const float *x = offsets.bytes;
                double end = 0;
                for (NSUInteger at = 0; at < text.length; at++) {
                    CGSize advance;
                    CTRunGetAdvances(run, CFRangeMake((CFIndex)at, 1), &advance);
                    end += advance.width;
                    assert(fabs(x[at + 1] - end) < 0.05);
                }
            }
        }
    }
}

static NSString *row_text(int i) { return [NSString stringWithFormat:@"Kept row %d, well-known", i]; }

static BKWrapLayout *kept_row(int i) {
    NSString *row = row_text(i);
    for (BKWrapLayout *entry in g_wrapLayouts.objectEnumerator)
        if ([entry->string isEqualToString:row]) return entry;
    return nil;
}

// A full cache drops the oldest text and nothing else, also after it has gone around.
static void check_eviction(BkMetalEngine *eng) {
    bk_wrap_clear_layouts();
    for (int i = 0; i < BK_WRAP_LAYOUT_CAP; i++) {
        @autoreleasepool { check(eng, row_text(i), 90, 13, 400, 0); }
        assert(g_wrapLayouts.count == (NSUInteger)i + 1);
    }
    @autoreleasepool {
        BKWrapLayout *first = kept_row(0);
        assert(first && check(eng, row_text(0), 70, 13, 400, 0) == first); // A new width takes no new place.
        assert(g_wrapLayouts.count == BK_WRAP_LAYOUT_CAP && kept_row(1));
        check(eng, row_text(BK_WRAP_LAYOUT_CAP), 90, 13, 400, 0);
        assert(!kept_row(0) && kept_row(1) && kept_row(BK_WRAP_LAYOUT_CAP));
        assert(check(eng, row_text(0), 80, 13, 400, 0) != first); // Back again, in the place of the next oldest.
        assert(kept_row(0) && !kept_row(1) && kept_row(2));
    }
    assert(g_wrapLayouts.count == BK_WRAP_LAYOUT_CAP);
    for (int i = 0; i < BK_WRAP_LAYOUT_CAP; i++) assert(g_wrapLayouts[g_wrapLayoutKeys[i]]);
}

static void drain_main_queue(void) {
    __block BOOL drained = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ drained = YES; });
    CFAbsoluteTime limit = CFAbsoluteTimeGetCurrent() + 10;
    while (!drained) {
        assert(CFAbsoluteTimeGetCurrent() < limit);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    }
}

static _Atomic(BOOL) g_stopClearing;

// Off the main thread, dropping the layouts waits for the main queue, so it can't pull one away during a wrap.
static void check_reclaim_off_main(BkMetalEngine *eng) {
    __weak BKWrapLayout *old;
    @autoreleasepool {
        BKWrapLayout *layout = check(eng, @"Reclaimed elsewhere שלום text", 88, 13, 400, 0);
        old = layout;
        // Only one thread uses the engine at a time, so wait for this one.
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [NSThread detachNewThreadWithBlock:^{
            @autoreleasepool { bk_metal_reclaim_memory(eng); }
            dispatch_semaphore_signal(done);
        }];
        assert(!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)));
        assert(check(eng, @"Reclaimed elsewhere שלום text", 89, 13, 400, 0) == layout); // still queued
    }
    @autoreleasepool { drain_main_queue(); }
    assert(!old && g_wrapLayouts.count == 0);

    // Clearing takes no engine, so it may come from several threads while the main thread wraps.
    dispatch_group_t clearing = dispatch_group_create();
    for (int t = 0; t < 4; t++) {
        dispatch_group_enter(clearing);
        [NSThread detachNewThreadWithBlock:^{
            while (!g_stopClearing) {
                @autoreleasepool { bk_wrap_clear_layouts(); }
                usleep(100);
            }
            dispatch_group_leave(clearing);
        }];
    }
    for (int i = 0; i < 300; i++) {
        @autoreleasepool {
            // New widths, so that no line comes from the result cache.
            float width = 60 + (float)i * 0.5f;
            BKWrapLayout *plain = check(eng, @"A well-known office, cleared while AV To wraps", width, 13, 400, 0);
            BKWrapLayout *mixed = check(eng, @"Cleared שלום while 👩🏽‍💻 wraps", width, 13, 400, 0);
            assert(plain->pieces && !mixed->pieces);
            if (i % 3 == 0) drain_main_queue();
        }
    }
    // A queue sentinel can run before any helper gets CPU time. Keep the helpers alive
    // until a clear has actually removed the layouts from the last wrap.
    CFAbsoluteTime limit = CFAbsoluteTimeGetCurrent() + 10;
    while (g_wrapLayouts.count) {
        assert(CFAbsoluteTimeGetCurrent() < limit);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    }
    g_stopClearing = YES;
    assert(!dispatch_group_wait(clearing, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)));
    @autoreleasepool { drain_main_queue(); }
    assert(g_wrapLayouts.count == 0);
    @autoreleasepool { check(eng, @"Reclaimed elsewhere שלום text", 90, 13, 400, 0); }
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
        check_close_widths(eng);
        check_soft_hyphens(eng);
        check_long_lines(eng);
        check_eviction(eng);
        check_reclaim_off_main(eng);
        bk_metal_destroy(eng);
        printf("TextKit wrap parity passed (%ld paragraphs compared)\n", g_checks);
    }
}
