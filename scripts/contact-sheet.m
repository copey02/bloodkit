// Puts screenshots in one labeled PNG, for look-ios.sh and look-mac.sh. Uses only what comes with macOS.
//
//   contact-sheet OUT.png TITLE COLUMNS LABEL SHOT.png [LABEL SHOT.png ...]
//   contact-sheet --blank SHOT.png     exit 0 if nothing is drawn inside the app area, 1 if something is
//   contact-sheet --unlit SHOT.png     exit 0 if the whole picture has one color, as a display that is off
//   contact-sheet --same A.png B.png   exit 0 if they look the same, apart from a clock or a caret
//   contact-sheet --diff BEFORE.png AFTER.png OUT.png [--tolerance N] [--ignore-rect X,Y,W,H ...]
//       Counts every pixel that changed by more than N of 255 (0 without it), and prints how many, the box around them and
//       the largest change. OUT.png is BEFORE.png, faded, with those pixels in magenta. Exit 0 if none changed, 1 if any did.
//       Finds the small faults that --same leaves out on purpose. What lies in an --ignore-rect, in pixels from the top left
//       corner, isn't compared: a clock in a status bar. OUT.png has it in plain blue. There can be 16 of them.
// Exit code 2 is for a mistake or a picture that can't be read.
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>

static void fail(NSString *text) {
    fprintf(stderr, "contact-sheet: %s\n", text.UTF8String);
    exit(2);
}

// 400 MB of memory. Two iPhones and an open Duo take about 15 million pixels.
static const size_t max_pixels = 100000000;

static void check_size(size_t w, size_t h) {
    if (!w || !h || w > max_pixels / h) fail([NSString stringWithFormat:@"a picture of %zu x %zu is empty or too large", w, h]);
}

static void *need(const void *made, NSString *what) {
    if (!made) fail([@"cannot make " stringByAppendingString:what]);
    return (void *)made;
}

static NSString *utf8(const char *text) {
    NSString *string = [NSString stringWithUTF8String:text];
    if (!string) fail(@"an argument is not UTF-8");
    return string;
}

static CGImageRef load(const char *path) {
    // ImageIO also takes a PNG that was cut off, and leaves the rest empty. So look for the chunk that ends every PNG.
    static const uint8_t end[12] = {0, 0, 0, 0, 'I', 'E', 'N', 'D', 0xae, 0x42, 0x60, 0x82};
    NSData *data = [NSData dataWithContentsOfFile:utf8(path)];
    BOOL whole = data.length > sizeof end && !memcmp((const uint8_t *)data.bytes + data.length - sizeof end, end, sizeof end);
    CGImageSourceRef source = whole ? CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL) : NULL;
    CGImageRef image = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
    if (source) CFRelease(source);
    if (!image) fail([NSString stringWithFormat:@"cannot read the picture %s", path]);
    check_size(CGImageGetWidth(image), CGImageGetHeight(image));
    return image;
}

static CGContextRef canvas(size_t w, size_t h) {
    check_size(w, h);
    CGColorSpaceRef space = need(CGColorSpaceCreateWithName(kCGColorSpaceSRGB), @"a color space");
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!ctx) fail([NSString stringWithFormat:@"cannot make a picture of %zu x %zu", w, h]);
    return ctx;
}

static CGContextRef pixels(CGImageRef image) {
    size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    CGContextRef ctx = canvas(w, h);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image);
    return ctx;
}

static BOOL differs(const uint8_t *a, const uint8_t *b) {
    return abs(a[0] - b[0]) > 8 || abs(a[1] - b[1]) > 8 || abs(a[2] - b[2]) > 8;
}

// For blank launches, ignore the status bar, home indicator and the Duo clock on the right.
static BOOL flat(CGImageRef image, double from, double to, double right) {
    CGContextRef ctx = pixels(image);
    size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    const uint8_t *px = CGBitmapContextGetData(ctx);
    size_t top = (size_t)(h * from), bottom = MAX(top + 1, (size_t)(h * to));
    size_t columns = MAX((size_t)1, (size_t)(w * right));
    const uint8_t *first = px + top * w * 4;
    for (size_t y = top; y < bottom; y++) {
        const uint8_t *row = px + y * w * 4;
        for (size_t x = 0; x < columns; x++) if (differs(row + x * 4, first)) return NO;
    }
    return YES;
}

static BOOL same(CGImageRef a, CGImageRef b) {
    size_t w = CGImageGetWidth(a), h = CGImageGetHeight(a), changed = 0;
    if (w != CGImageGetWidth(b) || h != CGImageGetHeight(b)) return NO;
    const uint8_t *pa = CGBitmapContextGetData(pixels(a)), *pb = CGBitmapContextGetData(pixels(b));
    for (size_t i = 0; i < w * h * 4; i += 4) changed += differs(pa + i, pb + i);
    return changed <= w * h / 1000;
}

static void save(CGContextRef ctx, const char *path) {
    CGImageRef image = need(CGBitmapContextCreateImage(ctx), @"the finished picture");
    NSURL *out = [NSURL fileURLWithPath:utf8(path)];
    CGImageDestinationRef file = CGImageDestinationCreateWithURL((__bridge CFURLRef)out, CFSTR("public.png"), 1, NULL);
    if (file) CGImageDestinationAddImage(file, image, NULL);
    if (!file || !CGImageDestinationFinalize(file)) fail([NSString stringWithFormat:@"cannot write %s", path]);
}

typedef struct {
    size_t changed, x0, y0, x1, y1;  // x1 and y1 are the last column and row
    int most;
} Diff;

typedef struct { size_t x, y, w, h; } Box;
static Box ignored[16];
static int ignored_count = 0;

static void ignore(const char *text) {
    size_t n[4];
    const char *at = text;
    for (int i = 0; i < 4; i++) {
        char *end;
        errno = 0;
        unsigned long v = strtoul(at, &end, 10);
        // strtoul also takes a sign and spaces
        if (errno || *at < '0' || *at > '9' || v > max_pixels || *end != (i < 3 ? ',' : 0)) fail(@"--ignore-rect takes X,Y,W,H in pixels");
        n[i] = v;
        at = end + 1;
    }
    if (!n[2] || !n[3]) fail(@"--ignore-rect takes a width and a height above 0");
    if (ignored_count == 16) fail(@"there can be 16 of --ignore-rect");
    ignored[ignored_count++] = (Box){n[0], n[1], n[2], n[3]};
}

static BOOL is_ignored(size_t x, size_t y) {
    for (int i = 0; i < ignored_count; i++) {
        Box r = ignored[i];
        if (x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h) return YES;
    }
    return NO;
}

// Only reads. Most rows of two screenshots are the same, and memcmp passes over those.
static Diff compare(const uint8_t *a, const uint8_t *b, size_t w, size_t h, int tolerance) {
    Diff d = {0, w, h, 0, 0, 0};
    for (size_t y = 0; y < h; y++) {
        const uint8_t *ra = a + y * w * 4, *rb = b + y * w * 4;
        if (!memcmp(ra, rb, w * 4)) continue;
        for (size_t x = 0; x < w; x++) {
            uint32_t pa, pb;
            memcpy(&pa, ra + x * 4, 4);
            memcpy(&pb, rb + x * 4, 4);
            if (pa == pb || is_ignored(x, y)) continue;
            int most = 0;
            for (int c = 0; c < 4; c++) most = MAX(most, abs(ra[x * 4 + c] - rb[x * 4 + c]));
            d.most = MAX(d.most, most);
            if (most <= tolerance) continue;
            d.changed++;
            d.x0 = MIN(d.x0, x); d.x1 = MAX(d.x1, x);
            d.y0 = MIN(d.y0, y); d.y1 = y;
        }
    }
    return d;
}

static int diff(const char *before, const char *after, const char *out, int tolerance) {
    CGImageRef a = load(before), b = load(after);
    size_t w = CGImageGetWidth(a), h = CGImageGetHeight(a);
    if (w != CGImageGetWidth(b) || h != CGImageGetHeight(b)) {
        printf("size changed from %zux%zu to %zux%zu\n", w, h, CGImageGetWidth(b), CGImageGetHeight(b));
        return 1;
    }
    for (int i = 0; i < ignored_count; i++) if (ignored[i].x >= w || ignored[i].y >= h) fail(@"an --ignore-rect lies outside of the picture");
    CGContextRef ca = pixels(a), cb = pixels(b);
    uint8_t *pa = CGBitmapContextGetData(ca);
    const uint8_t *pb = CGBitmapContextGetData(cb);
    uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    Diff d = compare(pa, pb, w, h, tolerance);
    double ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6;
    if (d.changed) {
        printf("changed=%zu of %zu (%.4f%%) box=%zux%zu at %zu,%zu", d.changed, w * h, 100.0 * (double)d.changed / (double)(w * h),
               d.x1 - d.x0 + 1, d.y1 - d.y0 + 1, d.x0, d.y0);
    } else printf("changed=0 of %zu", w * h);
    printf(" max-delta=%d compared-in=%.2fms\n", d.most, ms);
    for (size_t i = 0; i < w * h * 4; i += 4) {
        if (ignored_count && is_ignored(i / 4 % w, i / 4 / w)) {
            pa[i] = 190; pa[i + 1] = 210; pa[i + 2] = 245; pa[i + 3] = 255;
            continue;
        }
        BOOL hit = NO;
        for (size_t c = 0; c < 4; c++) if (abs(pa[i + c] - pb[i + c]) > tolerance) hit = YES;
        for (size_t c = 0; c < 3; c++) pa[i + c] = hit ? (c == 1 ? 0 : 255) : (uint8_t)(170 + pa[i + c] / 3);
        pa[i + 3] = 255;
    }
    save(ca, out);
    return d.changed ? 1 : 0;
}

static void text(CGContextRef ctx, NSString *string, CGFloat size, BOOL bold, CGFloat x, CGFloat baseline, CGFloat width) {
    CTFontRef font = need(CTFontCreateUIFontForLanguage(bold ? kCTFontUIFontEmphasizedSystem : kCTFontUIFontSystem, size, NULL), @"a font");
    CGColorRef color = need(CGColorCreateSRGB(0.1, 0.1, 0.12, 1), @"a color");
    NSDictionary *look = @{(id)kCTFontAttributeName: (__bridge id)font, (id)kCTForegroundColorAttributeName: (__bridge id)color};
    CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef)[[NSAttributedString alloc] initWithString:string attributes:look]);
    CTLineRef dots = CTLineCreateWithAttributedString((CFAttributedStringRef)[[NSAttributedString alloc] initWithString:@"…" attributes:look]);
    CTLineRef fits = CTLineCreateTruncatedLine(line, width, kCTLineTruncationEnd, dots);
    CGContextSetTextPosition(ctx, x, baseline);
    if (fits) CTLineDraw(fits, ctx);
}

// The whole text must be a number from 1 to 100, else 0
static int column_count(const char *text) {
    char *end;
    errno = 0;
    long n = strtol(text, &end, 10);
    return errno || end == text || *end || n < 1 || n > 100 ? 0 : (int)n;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 3 && !strcmp(argv[1], "--blank")) return flat(load(argv[2]), 0.12, 0.95, 0.83) ? 0 : 1;
        if (argc == 3 && !strcmp(argv[1], "--unlit")) return flat(load(argv[2]), 0.0, 1.0, 1.0) ? 0 : 1;
        if (argc == 4 && !strcmp(argv[1], "--same")) return same(load(argv[2]), load(argv[3])) ? 0 : 1;
        if (argc > 1 && !strcmp(argv[1], "--diff")) {
            int tolerance = 0, i = 5;
            for (; i + 1 < argc; i += 2) {
                if (!strcmp(argv[i], "--ignore-rect")) ignore(argv[i + 1]);
                else if (!strcmp(argv[i], "--tolerance")) {
                    char *end;
                    long n = strtol(argv[i + 1], &end, 10);
                    if (end == argv[i + 1] || *end || n < 0 || n > 254) fail(@"--tolerance takes a number from 0 to 254");
                    tolerance = (int)n;
                } else break;
            }
            if (argc < 5 || i != argc) fail(@"usage: contact-sheet --diff BEFORE.png AFTER.png OUT.png [--tolerance N] [--ignore-rect X,Y,W,H ...]");
            return diff(argv[2], argv[3], argv[4], tolerance);
        }
        int columns = argc > 3 ? column_count(argv[3]) : 0, count = (argc - 4) / 2;
        if (argc < 6 || argc % 2 || columns < 1) fail(@"usage: contact-sheet OUT.png TITLE COLUMNS LABEL SHOT.png [LABEL SHOT.png ...]");

        // Half of an iPhone's pixels, so small text stays readable. Never enlarged.
        const CGFloat maxW = 1000, maxH = 1320, gap = 40, titleH = 64, labelH = 48;
        int rows = (count - 1) / columns + 1;
        NSMutableArray *shots = [NSMutableArray array];
        CGSize *sizes = calloc((size_t)count, sizeof *sizes);
        CGFloat *colW = calloc((size_t)columns, sizeof *colW), *rowH = calloc((size_t)rows, sizeof *rowH);
        if (!sizes || !colW || !rowH) fail(@"out of memory");
        for (int i = 0; i < count; i++) {
            CGImageRef shot = load(argv[5 + i * 2]);
            [shots addObject:CFBridgingRelease(shot)];
            CGFloat w = CGImageGetWidth(shot), h = CGImageGetHeight(shot), scale = MIN(1, MIN(maxW / w, maxH / h));
            sizes[i] = CGSizeMake(MAX(1, round(w * scale)), MAX(1, round(h * scale)));
            colW[i % columns] = MAX(colW[i % columns], MAX(sizes[i].width, 240));
            rowH[i / columns] = MAX(rowH[i / columns], sizes[i].height);
        }
        CGFloat width = gap, height = gap + titleH;
        for (int c = 0; c < columns; c++) if (colW[c] > 0) width += colW[c] + gap;
        for (int r = 0; r < rows; r++) height += labelH + rowH[r] + gap;

        CGContextRef ctx = canvas((size_t)width, (size_t)height);
        CGContextSetRGBFillColor(ctx, 0.86, 0.87, 0.89, 1);
        CGContextFillRect(ctx, CGRectMake(0, 0, width, height));
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        CGFloat top = height - gap;
        text(ctx, utf8(argv[2]), 38, YES, gap, top - 38, width - gap * 2);
        top -= titleH;
        for (int r = 0; r < rows; r++) {
            CGFloat x = gap;
            for (int c = 0; c < columns && r * columns + c < count; c++) {
                int i = r * columns + c;
                text(ctx, utf8(argv[4 + i * 2]), 26, NO, x, top - 30, colW[c]);
                CGRect at = CGRectMake(x, top - labelH - sizes[i].height, sizes[i].width, sizes[i].height);
                CGContextDrawImage(ctx, at, (__bridge CGImageRef)shots[(NSUInteger)i]);
                CGContextSetRGBStrokeColor(ctx, 0.5, 0.5, 0.54, 1);
                CGContextStrokeRect(ctx, CGRectInset(at, -0.5, -0.5));
                x += colW[c] + gap;
            }
            top -= labelH + rowH[r] + gap;
        }

        save(ctx, argv[1]);
    }
    return 0;
}
