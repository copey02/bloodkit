// ----------------------------------------------------------------------------
// Text area for a secret (TextAreaOptions.secret): dots, an eye button that shows it, and no copying while it is hidden
// ----------------------------------------------------------------------------

static const CGFloat BK_SECRET_EYE = 44.0;

@interface BKIOSSecretTextView : BKIOSHostedTextView <NSLayoutManagerDelegate>
@property (nonatomic, assign) BOOL bkRevealed;
@property (nonatomic, readonly) UIButton *bkEye;
+ (instancetype)bkSecretView;
@end

@implementation BKIOSSecretTextView {
    NSTextStorage *_storage; // nothing else keeps it
    NSRange _peek;
    NSUInteger _peekTurn;
}
/// The layout manager's delegate needs TextKit 1.
+ (instancetype)bkSecretView {
    NSTextStorage *storage = [[NSTextStorage alloc] init];
    NSLayoutManager *lm = [[NSLayoutManager alloc] init];
    NSTextContainer *box = [[NSTextContainer alloc] initWithSize:CGSizeMake(0.0, CGFLOAT_MAX)];
    box.widthTracksTextView = YES;
    [lm addTextContainer:box];
    [storage addLayoutManager:lm];
    BKIOSSecretTextView *tv = [[self alloc] initWithFrame:CGRectZero textContainer:box];
    tv->_storage = storage;
    lm.delegate = tv;
    return tv;
}
- (instancetype)initWithFrame:(CGRect)frame textContainer:(NSTextContainer *)container {
    self = [super initWithFrame:frame textContainer:container];
    if (!self) return nil;
    _peek = NSMakeRange(NSNotFound, 0);
    self.secureTextEntry = YES;
    self.dataDetectorTypes = UIDataDetectorTypeNone;
    self.inlinePredictionType = UITextInlinePredictionTypeNo;
    if (@available(iOS 18.0, *)) self.writingToolsBehavior = UIWritingToolsBehaviorNone;
    _bkEye = [UIButton buttonWithType:UIButtonTypeSystem];
    _bkEye.tintColor = UIColor.secondaryLabelColor;
    [_bkEye addTarget:self action:@selector(bkToggleRevealed) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_bkEye];
    [self bkSyncRevealed];
    return self;
}

// --- Dots ---

- (void)bkSyncRevealed {
    [_bkEye setImage:[UIImage systemImageNamed:_bkRevealed ? @"eye.slash" : @"eye"] forState:UIControlStateNormal];
    _bkEye.accessibilityLabel = _bkRevealed ? @"Hide" : @"Show";
    self.textDragInteraction.enabled = _bkRevealed;
}
- (void)setBkRevealed:(BOOL)on {
    if (_bkRevealed == on) return;
    _bkRevealed = on;
    self.secureTextEntry = !on;
    [self bkSyncRevealed];
    [self bkRedrawText];
    if (self.isFirstResponder) [self reloadInputViews];
}
- (void)bkToggleRevealed {
    self.bkRevealed = !_bkRevealed;
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, _bkEye);
}
- (void)bkRedrawText {
    bk_secret_redraw(self.layoutManager);
    [self setNeedsDisplay];
}
- (NSUInteger)layoutManager:(NSLayoutManager *)lm shouldGenerateGlyphs:(const CGGlyph *)glyphs properties:(const NSGlyphProperty *)props
           characterIndexes:(const NSUInteger *)chars font:(UIFont *)font forGlyphRange:(NSRange)range {
    return _bkRevealed ? 0u : bk_secret_generate(lm, lm.textStorage.string, _peek, glyphs, props, chars, font, range);
}
/// Lines that end after a word would tell where the words are.
- (BOOL)layoutManager:(NSLayoutManager *)lm shouldBreakLineByWordBeforeCharacterAtIndex:(NSUInteger)i {
    (void)lm; (void)i;
    return NO;
}
- (void)bkEndPeek {
    _peekTurn++;
    if (_peek.location == NSNotFound) return;
    _peek = NSMakeRange(NSNotFound, 0);
    [self bkRedrawText];
}
- (void)insertText:(NSString *)text {
    [self bkEndPeek];
    _peek = bk_secret_peek(text, self.selectedRange.location);
    [super insertText:text];
    if (_peek.location == NSNotFound) return;
    NSUInteger turn = _peekTurn;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(BK_SECRET_PEEK_S * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BKIOSSecretTextView *tv = weakSelf;
        if (tv && tv->_peekTurn == turn) [tv bkEndPeek];
    });
}
- (void)deleteBackward { [self bkEndPeek]; [super deleteBackward]; }
- (void)replaceRange:(UITextRange *)range withText:(NSString *)text { [self bkEndPeek]; [super replaceRange:range withText:text]; }
- (void)setText:(NSString *)text { [self bkEndPeek]; [super setText:text]; }
- (BOOL)resignFirstResponder {
    BOOL ok = [super resignFirstResponder];
    if (ok) [self bkEndPeek];
    return ok;
}

// --- The eye stays at the top, on the side where lines end, while the text scrolls ---

- (void)layoutSubviews {
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    UIEdgeInsets text = UIEdgeInsetsMake(6.0, rtl ? BK_SECRET_EYE : 0.0, 6.0, rtl ? 0.0 : BK_SECRET_EYE);
    if (!UIEdgeInsetsEqualToEdgeInsets(self.textContainerInset, text)) self.textContainerInset = text;
    [super layoutSubviews];
    CGRect b = self.bounds;
    _bkEye.frame = CGRectMake(rtl ? CGRectGetMinX(b) : CGRectGetMaxX(b) - BK_SECRET_EYE, CGRectGetMinY(b), BK_SECRET_EYE, BK_SECRET_EYE);
    [self bringSubviewToFront:_bkEye];
}

// --- No way out while it is hidden ---

- (BOOL)canPerformAction:(SEL)action withSender:(id)sender {
    if (!_bkRevealed && action != @selector(paste:) && action != @selector(pasteAndMatchStyle:) &&
        action != @selector(selectAll:) && action != @selector(delete:)) return NO;
    return [super canPerformAction:action withSender:sender];
}
- (void)copy:(id)sender { if (_bkRevealed) [super copy:sender]; }
- (void)cut:(id)sender { if (_bkRevealed) [super cut:sender]; }
- (NSString *)accessibilityValue { return _bkRevealed ? self.text : bk_secret_dots(self.text); }
- (NSAttributedString *)accessibilityAttributedValue { return [[NSAttributedString alloc] initWithString:self.accessibilityValue ?: @""]; }
@end
