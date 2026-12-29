// A text area whose text shows as dots (BK_NTF_MULTILINE | BK_NTF_SECURE), for AppKit and UIKit: no system field does this for
// more than one line. The layout manager draws a dot for every character but the one just typed.
#pragma once
#import <CoreText/CoreText.h>

#if TARGET_OS_IPHONE
typedef UIFont BKSecretFont;
#else
typedef NSFont BKSecretFont;
#endif

static const NSTimeInterval BK_SECRET_PEEK_S = 1.0; // how long the typed character shows, as in a password field

static CGGlyph bk_secret_dot(BKSecretFont *font) {
    UniChar dot = 0x2022;
    CGGlyph glyph = 0;
    return CTFontGetGlyphsForCharacters((__bridge CTFontRef)font, &dot, &glyph, 1) ? glyph : 0;
}

/// As long as `text` in UTF-16, so that positions in one are positions in the other. Lines stay lines.
static NSString *bk_secret_dots(NSString *text) {
    NSMutableString *dots = [NSMutableString stringWithCapacity:text.length];
    NSCharacterSet *breaks = NSCharacterSet.newlineCharacterSet;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        [dots appendString:[breaks characterIsMember:c] ? @"\n" : @"•"];
    }
    return dots;
}

/// The range that shows after `typed` went in at `at`: one character that a person sees as one, and nothing for a paste.
static NSRange bk_secret_peek(NSString *typed, NSUInteger at) {
    if (typed.length == 0u || typed.length != [typed rangeOfComposedCharacterSequenceAtIndex:0].length) return NSMakeRange(NSNotFound, 0);
    return NSMakeRange(at, typed.length);
}

/// For layoutManager:shouldGenerateGlyphs:. `peek` shows.
static NSUInteger bk_secret_generate(NSLayoutManager *lm, NSString *text, NSRange peek, const CGGlyph *glyphs, const NSGlyphProperty *props,
                                     const NSUInteger *chars, BKSecretFont *font, NSRange range) {
    if (range.length == 0u) return 0u;
    // A font such as that of emoji has no dot
    BKSecretFont *own = font;
    CGGlyph dot = bk_secret_dot(own);
    if (!dot) { own = [BKSecretFont systemFontOfSize:font.pointSize]; dot = bk_secret_dot(own); }
    CGGlyph *g = malloc(range.length * sizeof(CGGlyph));
    NSGlyphProperty *p = malloc(range.length * sizeof(NSGlyphProperty));
    if (!g || !p) abort(); // it must not show for want of memory
    NSCharacterSet *breaks = NSCharacterSet.newlineCharacterSet;
    for (NSUInteger i = 0; i < range.length;) {
        // As far as one font goes
        NSUInteger from = i;
        BOOL shows = NO;
        for (; i < range.length; i++) {
            BOOL here = NSLocationInRange(chars[i], peek) || (chars[i] < text.length && [breaks characterIsMember:[text characterAtIndex:chars[i]]]);
            if (i == from) shows = here;
            else if (here != shows) break;
            g[i] = here ? glyphs[i] : dot;
            // What takes no glyph, such as the second half of a pair, gets no dot. A space is like any other character
            p[i] = here || (props[i] & NSGlyphPropertyNull) ? props[i] : 0;
        }
        [lm setGlyphs:g + from properties:p + from characterIndexes:chars + from font:shows ? font : own
            forGlyphRange:NSMakeRange(range.location + from, i - from)];
    }
    free(g);
    free(p);
    return range.length;
}

static void bk_secret_redraw(NSLayoutManager *lm) {
    NSRange all = NSMakeRange(0, lm.textStorage.length);
    [lm invalidateGlyphsForCharacterRange:all changeInLength:0 actualCharacterRange:NULL];
    [lm invalidateLayoutForCharacterRange:all actualCharacterRange:NULL];
}
