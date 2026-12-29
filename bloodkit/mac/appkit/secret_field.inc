// ----------------------------------------------------------------------------
// Text area for a secret (TextAreaOptions.secret): dots, an eye button that shows it, and no way out while it is hidden
// ----------------------------------------------------------------------------

#include <dlfcn.h>

/// Secure input is Carbon's. Looked up on first use: Blood's Git dependency builds disable inline assembly, which is how this
/// file could link Carbon by itself, and Carbon's headers would bring names such as `cancel` with them.
static void bk_secure_input(BOOL on) {
    static OSStatus (*enable)(void), (*disable)(void);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *carbon = dlopen("/System/Library/Frameworks/Carbon.framework/Carbon", RTLD_LAZY);
        if (!carbon) return;
        enable = (OSStatus (*)(void))dlsym(carbon, "EnableSecureEventInput");
        disable = (OSStatus (*)(void))dlsym(carbon, "DisableSecureEventInput");
    });
    if (!enable || !disable) return; // never on without a way to turn it off
    if (on) enable();
    else disable();
}

@interface BKMacSecretTextView : BKMacHostedTextView <NSLayoutManagerDelegate>
@property (nonatomic, assign) BOOL bkRevealed;
@property (nonatomic, copy) void (^bkOnRevealed)(void);
@end

@implementation BKMacSecretTextView {
    NSRange _peek;
    NSUInteger _peekTurn;
    BOOL _secureInput;
}
- (instancetype)initWithFrame:(NSRect)frame textContainer:(NSTextContainer *)container {
    self = [super initWithFrame:frame textContainer:container];
    if (!self) return nil;
    _peek = NSMakeRange(NSNotFound, 0);
    self.usesFontPanel = NO;
    self.usesRuler = NO;
    self.usesFindBar = NO;
    self.grammarCheckingEnabled = NO;
    self.automaticTextCompletionEnabled = NO;
    self.automaticDataDetectionEnabled = NO;
    self.automaticLinkDetectionEnabled = NO;
    self.inlinePredictionType = NSTextInputTraitTypeNo;
    if (@available(macOS 15.0, *)) self.writingToolsBehavior = NSWritingToolsBehaviorNone;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification,
                                      NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification]) {
        [nc addObserver:self selector:@selector(bkSyncSecureInput) name:name object:nil];
    }
    return self;
}
/// The layout manager's delegate needs TextKit 1.
+ (instancetype)bkSecretViewWithFrame:(NSRect)frame {
    BKMacSecretTextView *tv = [[self alloc] initUsingTextLayoutManager:NO];
    tv.frame = frame;
    tv.layoutManager.delegate = tv;
    return tv;
}
- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (_secureInput) bk_secure_input(NO);
}

// --- Dots ---

- (void)bkRedrawText {
    bk_secret_redraw(self.layoutManager);
    self.needsDisplay = YES;
}
- (void)setBkRevealed:(BOOL)on {
    if (_bkRevealed == on) return;
    _bkRevealed = on;
    [self bkRedrawText];
    [self bkSyncSecureInput];
    if (self.bkOnRevealed) self.bkOnRevealed();
    NSAccessibilityPostNotification(self, NSAccessibilityValueChangedNotification);
}
- (NSUInteger)layoutManager:(NSLayoutManager *)lm shouldGenerateGlyphs:(const CGGlyph *)glyphs properties:(const NSGlyphProperty *)props
           characterIndexes:(const NSUInteger *)chars font:(NSFont *)font forGlyphRange:(NSRange)range {
    return _bkRevealed ? 0u : bk_secret_generate(lm, self.string, _peek, glyphs, props, chars, font, range);
}
/// Lines that end after a word would tell where the words are.
- (BOOL)layoutManager:(NSLayoutManager *)lm shouldBreakLineByWordBeforeCharacterAtIndex:(NSUInteger)i {
    (void)lm; (void)i;
    return NO;
}
- (BOOL)shouldChangeTextInRange:(NSRange)range replacementString:(NSString *)text {
    BOOL ok = [super shouldChangeTextInRange:range replacementString:text];
    if (!ok || !text) return ok;
    _peek = bk_secret_peek(text, range.location);
    NSUInteger turn = ++_peekTurn;
    if (_peek.location != NSNotFound) {
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(BK_SECRET_PEEK_S * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf bkEndPeek:turn];
        });
    }
    return ok;
}
- (void)bkEndPeek:(NSUInteger)turn {
    if (turn != _peekTurn || _peek.location == NSNotFound) return;
    _peek = NSMakeRange(NSNotFound, 0);
    [self bkRedrawText];
}
- (void)didChangeText {
    [super didChangeText];
    [self bkRedrawText]; // the character before it hides at once
}
/// New text from the app is not typing.
- (void)setString:(NSString *)string {
    _peek = NSMakeRange(NSNotFound, 0);
    [super setString:string];
}

// --- Other apps don't get the keys, as in a password field ---

- (void)bkSyncSecureInput {
    BOOL want = !_bkRevealed && NSApp.isActive && self.window.isKeyWindow && self.window.firstResponder == self;
    if (want == _secureInput) return;
    _secureInput = want;
    bk_secure_input(want);
}
- (void)bkSyncSecureInputSoon {
    __weak typeof(self) weakSelf = self; // the window changes its first responder after this
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf bkSyncSecureInput]; });
}
- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok) [self bkSyncSecureInputSoon];
    return ok;
}
- (BOOL)resignFirstResponder {
    BOOL ok = [super resignFirstResponder];
    if (ok) {
        [self bkEndPeek:_peekTurn];
        [self bkSyncSecureInputSoon];
    }
    return ok;
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self bkSyncSecureInput];
}

// --- No way out while it is hidden ---

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    if (!_bkRevealed) {
        SEL a = item.action;
        if (a != @selector(paste:) && a != @selector(pasteAsPlainText:) && a != @selector(selectAll:) && a != @selector(delete:) &&
            a != @selector(bkToggleRevealed:) && a != @selector(undo:) && a != @selector(redo:)) return NO;
    }
    if (item.action == @selector(bkToggleRevealed:)) return YES;
    return [super validateUserInterfaceItem:item];
}
#define BK_SECRET_ONLY_REVEALED(NAME) - (void)NAME:(id)sender { if (_bkRevealed) [super NAME:sender]; else NSBeep(); }
BK_SECRET_ONLY_REVEALED(copy)
BK_SECRET_ONLY_REVEALED(cut)
BK_SECRET_ONLY_REVEALED(startSpeaking)
BK_SECRET_ONLY_REVEALED(performFindPanelAction)
BK_SECRET_ONLY_REVEALED(performTextFinderAction)
BK_SECRET_ONLY_REVEALED(checkSpelling)
BK_SECRET_ONLY_REVEALED(showGuessPanel)
#undef BK_SECRET_ONLY_REVEALED
- (NSArray<NSPasteboardType> *)writablePasteboardTypes { return _bkRevealed ? [super writablePasteboardTypes] : @[]; }
- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)pb types:(NSArray<NSPasteboardType> *)types {
    return _bkRevealed && [super writeSelectionToPasteboard:pb types:types];
}
- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)pb type:(NSPasteboardType)type {
    return _bkRevealed && [super writeSelectionToPasteboard:pb type:type];
}
- (id)validRequestorForSendType:(NSPasteboardType)send returnType:(NSPasteboardType)back {
    return send.length > 0u && !_bkRevealed ? nil : [super validRequestorForSendType:send returnType:back];
}
- (BOOL)dragSelectionWithEvent:(NSEvent *)event offset:(NSSize)offset slideBack:(BOOL)slide {
    return _bkRevealed && [super dragSelectionWithEvent:event offset:offset slideBack:slide];
}
- (void)quickLookWithEvent:(NSEvent *)event { if (_bkRevealed) [super quickLookWithEvent:event]; }
- (void)bkToggleRevealed:(id)sender { (void)sender; self.bkRevealed = !self.bkRevealed; }
- (NSMenu *)menuForEvent:(NSEvent *)event {
    if (_bkRevealed) return [super menuForEvent:event];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    menu.allowsContextMenuPlugIns = NO;
    [menu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@""];
    [menu addItemWithTitle:@"Show" action:@selector(bkToggleRevealed:) keyEquivalent:@""];
    return menu;
}
/// A double click and the Option key would tell where the words are.
- (NSRange)selectionRangeForProposedRange:(NSRange)range granularity:(NSSelectionGranularity)by {
    if (!_bkRevealed && by == NSSelectByWord) by = NSSelectByParagraph;
    return [super selectionRangeForProposedRange:range granularity:by];
}
- (void)doCommandBySelector:(SEL)selector {
    if (_bkRevealed) { [super doCommandBySelector:selector]; return; }
    static NSDictionary<NSString *, NSString *> *moves, *deletes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        moves = @{
            @"moveWordLeft:": @"moveToBeginningOfParagraph:", @"moveWordBackward:": @"moveToBeginningOfParagraph:",
            @"moveWordRight:": @"moveToEndOfParagraph:", @"moveWordForward:": @"moveToEndOfParagraph:",
            @"moveWordLeftAndModifySelection:": @"moveToBeginningOfParagraphAndModifySelection:",
            @"moveWordBackwardAndModifySelection:": @"moveToBeginningOfParagraphAndModifySelection:",
            @"moveWordRightAndModifySelection:": @"moveToEndOfParagraphAndModifySelection:",
            @"moveWordForwardAndModifySelection:": @"moveToEndOfParagraphAndModifySelection:",
        };
        // Control-K and the like also keep what they delete, for Control-Y in any other field
        deletes = @{
            @"deleteWordBackward:": @"moveToBeginningOfParagraphAndModifySelection:", @"deleteWordForward:": @"moveToEndOfParagraphAndModifySelection:",
            @"deleteToBeginningOfParagraph:": @"moveToBeginningOfParagraphAndModifySelection:",
            @"deleteToEndOfParagraph:": @"moveToEndOfParagraphAndModifySelection:",
            @"deleteToBeginningOfLine:": @"moveToBeginningOfLineAndModifySelection:", @"deleteToEndOfLine:": @"moveToEndOfLineAndModifySelection:",
        };
    });
    NSString *name = NSStringFromSelector(selector), *move = moves[name], *select = deletes[name];
    if (select) {
        if (self.selectedRange.length == 0u) [super doCommandBySelector:NSSelectorFromString(select)];
        [super doCommandBySelector:@selector(deleteBackward:)];
        return;
    }
    [super doCommandBySelector:move ? NSSelectorFromString(move) : selector];
}

// --- Accessibility says dots too ---

- (NSAccessibilitySubrole)accessibilitySubrole { return NSAccessibilitySecureTextFieldSubrole; }
- (NSString *)bkSaid { return _bkRevealed ? self.string : bk_secret_dots(self.string); }
- (NSString *)bkSaidIn:(NSRange)range {
    NSString *said = [self bkSaid];
    return range.location != NSNotFound && NSMaxRange(range) <= said.length ? [said substringWithRange:range] : nil;
}
- (id)accessibilityValue { return [self bkSaid]; }
- (NSString *)accessibilitySelectedText { return [self bkSaidIn:self.selectedRange]; }
- (NSString *)accessibilityStringForRange:(NSRange)range { return [self bkSaidIn:range]; }
- (NSAttributedString *)accessibilityAttributedStringForRange:(NSRange)range {
    NSString *said = [self bkSaidIn:range];
    return said ? [[NSAttributedString alloc] initWithString:said] : nil;
}
- (NSData *)accessibilityRTFForRange:(NSRange)range { return _bkRevealed ? [super accessibilityRTFForRange:range] : nil; }
@end

/// The area with its eye button at the top, on the side where lines end.
@interface BKMacSecretScrollView : BKMacTextAreaScrollView
@property (nonatomic, readonly) NSButton *bkEye;
@end

static const CGFloat BK_SECRET_EYE_W = 28.0;

@implementation BKMacSecretScrollView
- (instancetype)initWithFrame:(NSRect)frame textView:(BKMacSecretTextView *)tv {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _bkEye = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"eye" accessibilityDescription:nil] target:tv action:@selector(bkToggleRevealed:)];
    _bkEye.bordered = NO;
    _bkEye.refusesFirstResponder = YES; // the keyboard stays in the text
    _bkEye.contentTintColor = NSColor.secondaryLabelColor;
    self.documentView = tv;
    [self addSubview:_bkEye];
    __weak typeof(self) weakSelf = self;
    tv.bkOnRevealed = ^{ [weakSelf bkSyncEye]; };
    [self bkSyncEye];
    return self;
}
- (BKMacSecretTextView *)bkText { return (BKMacSecretTextView *)self.documentView; }
- (void)bkSyncEye {
    BOOL on = self.bkText.bkRevealed;
    NSString *what = on ? @"Hide" : @"Show";
    _bkEye.image = [NSImage imageWithSystemSymbolName:on ? @"eye.slash" : @"eye" accessibilityDescription:what];
    _bkEye.accessibilityLabel = what;
    _bkEye.toolTip = what;
}
- (void)tile {
    [super tile];
    BOOL rtl = self.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft;
    NSRect text = self.contentView.frame, eye = text;
    if (NSWidth(text) < BK_SECRET_EYE_W * 2.0) { _bkEye.hidden = YES; return; }
    _bkEye.hidden = NO;
    text.size.width -= BK_SECRET_EYE_W;
    if (rtl) text.origin.x += BK_SECRET_EYE_W;
    self.contentView.frame = text;
    eye.origin.x = rtl ? NSMinX(eye) : NSMaxX(text);
    eye.size = NSMakeSize(BK_SECRET_EYE_W, 24.0);
    _bkEye.frame = eye;
}
- (NSArray *)accessibilityChildren {
    NSArray *children = [super accessibilityChildren] ?: @[];
    id eye = NSAccessibilityUnignoredDescendant(_bkEye);
    return !eye || _bkEye.hidden || [children containsObject:eye] ? children : [children arrayByAddingObject:eye];
}
@end
