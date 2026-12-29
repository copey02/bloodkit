// What a list for the word being typed needs of a text area, for AppKit and UIKit: where the caret is, an edit from the app,
// and words in the accent colour. The app counts in bytes of UTF-8, the text views in units of UTF-16.
#pragma once

#if TARGET_OS_IPHONE
typedef UIColor BKMarkColor;
#else
typedef NSColor BKMarkColor;
#endif

/// The bytes of `text` before `at`, plus one, so that zero can mean that nobody knows.
static uint32_t bk_caret_mark(NSString *text, NSUInteger at) {
    if (at > text.length) return 0u;
    return (uint32_t)[[text substringToIndex:at] lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1u;
}

/// The characters of the bytes `from` up to `to`. NO past the end, and in the middle of a character: the text has changed since.
static BOOL bk_typed_range(NSString *text, uint64_t from, uint64_t to, NSRange *out) {
    NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8 || from > to || to > utf8.length) return NO;
    const uint8_t *b = utf8.bytes;
    if ((from < utf8.length && (b[from] & 0xC0u) == 0x80u) || (to < utf8.length && (b[to] & 0xC0u) == 0x80u)) return NO;
    NSString *before = [[NSString alloc] initWithBytes:b length:(NSUInteger)from encoding:NSUTF8StringEncoding];
    NSString *gone = [[NSString alloc] initWithBytes:b + from length:(NSUInteger)(to - from) encoding:NSUTF8StringEncoding];
    if (!before || !gone) return NO;
    *out = NSMakeRange(before.length, gone.length);
    return YES;
}

static BOOL bk_joins_word(NSString *text, NSUInteger at) {
    unichar c = [text characterAtIndex:at];
    return c == '_' || [NSCharacterSet.alphanumericCharacterSet characterIsMember:c];
}

/// Where the words stand by themselves in `text`: "@ann" is not in "@anna" or "mail@ann".
static NSArray<NSValue *> *bk_marked_ranges(NSString *text, NSArray<NSString *> *words) {
    NSMutableArray<NSValue *> *found = [NSMutableArray array];
    for (NSString *word in words) {
        NSRange left = NSMakeRange(0, text.length);
        while (left.length >= word.length) {
            NSRange r = [text rangeOfString:word options:NSLiteralSearch range:left];
            if (r.location == NSNotFound) break;
            NSUInteger end = NSMaxRange(r);
            if ((r.location == 0u || !bk_joins_word(text, r.location - 1u)) && (end == text.length || !bk_joins_word(text, end)))
                [found addObject:[NSValue valueWithBytes:&r objCType:@encode(NSRange)]];
            left = NSMakeRange(end, text.length - end);
        }
    }
    return found;
}

/// The marked words of one text view. Only what is drawn has the colour: the text, Copy and Undo know nothing of it.
@interface BKTextMarks : NSObject
@property (nonatomic, copy) NSArray<NSString *> *words;
@property (nonatomic, strong) BKMarkColor *color;
@end

@implementation BKTextMarks
/// YES if the view has to be drawn again.
- (BOOL)showWords:(NSArray<NSString *> *)words color:(BKMarkColor *)color in:(NSTextLayoutManager *)lm {
    if (!lm || (words.count == 0u && _words.count == 0u)) return NO;
    if ([_words isEqualToArray:words] && [_color isEqual:color]) return NO;
    _words = [words copy];
    _color = color;
    if (!lm.renderingAttributesValidator) {
        __weak BKTextMarks *weakSelf = self;
        // Asked for every paragraph as it is laid out. An attribute set from outside is gone with the next layout.
        lm.renderingAttributesValidator = ^(NSTextLayoutManager *m, NSTextLayoutFragment *part) {
            BKTextMarks *marks = weakSelf;
            NSTextRange *all = part.rangeInElement;
            [m removeRenderingAttribute:NSForegroundColorAttributeName forTextRange:all];
            NSTextElement *element = part.textElement;
            if (!marks.color || ![element isKindOfClass:[NSTextParagraph class]]) return;
            NSString *text = ((NSTextParagraph *)element).attributedString.string;
            for (NSValue *v in bk_marked_ranges(text, marks.words)) {
                NSRange r;
                [v getValue:&r size:sizeof r];
                id<NSTextLocation> from = [m locationFromLocation:element.elementRange.location withOffset:(NSInteger)r.location];
                id<NSTextLocation> to = from ? [m locationFromLocation:from withOffset:(NSInteger)r.length] : nil;
                NSTextRange *at = to ? [[NSTextRange alloc] initWithLocation:from endLocation:to] : nil;
                if (at) [m addRenderingAttribute:NSForegroundColorAttributeName value:marks.color forTextRange:at];
            }
        };
    }
    [lm invalidateRenderingAttributesForTextRange:lm.documentRange];
    [lm.textViewportLayoutController layoutViewport];
    return YES;
}
@end

/// The words of BkNativeTextField.marks_off, one on a line.
static NSArray<NSString *> *bk_mark_words(const uint8_t *strings, size_t len, uint32_t off, uint32_t count) {
    if (!strings || count == 0u || (size_t)off + count > len) return @[];
    NSString *all = [[NSString alloc] initWithBytes:strings + off length:count encoding:NSUTF8StringEncoding];
    return all.length ? [all componentsSeparatedByString:@"\n"] : @[];
}
