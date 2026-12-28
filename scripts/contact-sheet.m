// Puts screenshots in one labeled PNG, for look-ios.sh. Uses only what comes with macOS.
//
//   contact-sheet OUT.png TITLE COLUMNS LABEL SHOT.png [LABEL SHOT.png ...]
//   contact-sheet --blank SHOT.png     exit 0 if nothing is drawn inside the app area, 1 if something is
//   contact-sheet --unlit SHOT.png     exit 0 if the whole picture has one color, as a display that is off
//   contact-sheet --same A.png B.png   exit 0 if they look the same, apart from a clock or a caret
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

        CGImageRef sheet = need(CGBitmapContextCreateImage(ctx), @"the finished picture");
        NSURL *out = [NSURL fileURLWithPath:utf8(argv[1])];
        CGImageDestinationRef file = CGImageDestinationCreateWithURL((__bridge CFURLRef)out, CFSTR("public.png"), 1, NULL);
        if (file) CGImageDestinationAddImage(file, sheet, NULL);
        if (!file || !CGImageDestinationFinalize(file)) fail([NSString stringWithFormat:@"cannot write %s", argv[1]]);
    }
    return 0;
}
