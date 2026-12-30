
// ----------------------------------------------------------------------------
// Hosted Native iOS Text Input Views (UITextField / UITextView + Clipping/Occlusion)
// ----------------------------------------------------------------------------

static UIFontWeight bk_uifont_weight(uint32_t w) {
    if (w <= 150) return UIFontWeightUltraLight;
    if (w <= 250) return UIFontWeightThin;
    if (w <= 350) return UIFontWeightLight;
    if (w <= 450) return UIFontWeightRegular;
    if (w <= 550) return UIFontWeightMedium;
    if (w <= 650) return UIFontWeightSemibold;
    if (w <= 750) return UIFontWeightBold;
    if (w <= 850) return UIFontWeightHeavy;
    return UIFontWeightBlack;
}

static UIKeyboardType bk_keyboard_type(uint32_t k) {
    switch (k) {
        case 1: return UIKeyboardTypeASCIICapable;
        case 2: return UIKeyboardTypeNumbersAndPunctuation;
        case 3: return UIKeyboardTypeURL;
        case 4: return UIKeyboardTypeNumberPad;
        case 5: return UIKeyboardTypePhonePad;
        case 6: return UIKeyboardTypeNamePhonePad;
        case 7: return UIKeyboardTypeEmailAddress;
        case 8: return UIKeyboardTypeDecimalPad;
        case 9: return UIKeyboardTypeWebSearch;
        default: return UIKeyboardTypeDefault;
    }
}

static UIReturnKeyType bk_return_key_type(uint32_t r) {
    switch (r) {
        case 1: return UIReturnKeyGo;
        case 2: return UIReturnKeyGoogle;
        case 3: return UIReturnKeyJoin;
        case 4: return UIReturnKeyNext;
        case 5: return UIReturnKeyRoute;
        case 6: return UIReturnKeySearch;
        case 7: return UIReturnKeySend;
        case 8: return UIReturnKeyYahoo;
        case 9: return UIReturnKeyDone;
        case 10: return UIReturnKeyContinue;
        default: return UIReturnKeyDefault;
    }
}

static UITextContentType bk_content_type(uint32_t c) {
    switch (c) {
        case 1: return UITextContentTypeName;
        case 2: return UITextContentTypeGivenName;
        case 3: return UITextContentTypeFamilyName;
        case 4: return UITextContentTypeEmailAddress;
        case 5: return UITextContentTypePassword;
        case 6: return UITextContentTypeNewPassword;
        case 7: return UITextContentTypeOneTimeCode;
        case 8: return UITextContentTypeUsername;
        case 9: return UITextContentTypeURL;
        case 10: return UITextContentTypeTelephoneNumber;
        case 11: return UITextContentTypeFullStreetAddress;
        case 12: return UITextContentTypeAddressCity;
        case 13: return UITextContentTypePostalCode;
        case 14: return UITextContentTypeCountryName;
        case 15: return UITextContentTypeCreditCardNumber;
        case 16: return UITextContentTypeOrganizationName;
        default: return nil;
    }
}

static UITextAutocorrectionType bk_autocorrect_type(uint32_t a) {
    if (a == 1) return UITextAutocorrectionTypeNo;
    if (a == 2) return UITextAutocorrectionTypeYes;
    return UITextAutocorrectionTypeDefault;
}

static UITextAutocapitalizationType bk_autocap_type(uint32_t a) {
    if (a == 1) return UITextAutocapitalizationTypeWords;
    if (a == 2) return UITextAutocapitalizationTypeSentences;
    if (a == 3) return UITextAutocapitalizationTypeAllCharacters;
    return UITextAutocapitalizationTypeNone;
}

static UITextFieldViewMode bk_clear_mode(uint32_t m) {
    if (m == 1) return UITextFieldViewModeWhileEditing;
    if (m == 2) return UITextFieldViewModeUnlessEditing;
    if (m == 3) return UITextFieldViewModeAlways;
    return UITextFieldViewModeNever;
}

static NSTextAlignment bk_text_align(uint32_t a) {
    if (a == 1) return NSTextAlignmentCenter;
    if (a == 2) return NSTextAlignmentRight;
    return NSTextAlignmentNatural;
}

@interface BKIOSPassThroughView : UIView
@end

@implementation BKIOSPassThroughView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    return (v == self) ? nil : v;
}
@end

@protocol BKIOSHostedEscapeDelegate <NSObject>
/// Escape on a hardware keyboard, in a field with BK_NTF_ESCAPES.
- (void)bkHostedFieldEscaped;
/// A key for the list over a text area with BK_NTF_LISTS: one of BK_IME_CMD_.
- (void)bkListKey:(uint32_t)key field:(uint32_t)fieldId;
@end
static BOOL bk_presses_escape(NSSet<UIPress *> *presses) {
    for (UIPress *press in presses) if (press.key.keyCode == UIKeyboardHIDUsageKeyboardEscape) return YES;
    return NO;
}

@interface BKIOSHostedTextField : UITextField
@property (nonatomic, assign) BOOL bkEscapes;
@property (nonatomic, assign) uint32_t bkFieldId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) CGRect bkVisibleRectInCanvas;
@property (nonatomic, assign) BOOL bkOccluded;
- (void)bkRebuildClearButtonForTraitChange;
@end

@implementation BKIOSHostedTextField
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    [self registerForTraitChanges:@[[UITraitPreferredContentSizeCategory class]]
                       withAction:@selector(bkRebuildClearButtonForTraitChange)];
    return self;
}
// UIKit gives the keyboard back to a page that returns, also to a field that is out of sight there.
- (BOOL)canBecomeFirstResponder { return !_bkOccluded && [super canBecomeFirstResponder]; }
- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    id<UITextFieldDelegate> d = self.delegate;
    if (_bkEscapes && !self.markedTextRange && bk_presses_escape(presses) && [d respondsToSelector:@selector(bkHostedFieldEscaped)]) {
        [(id<BKIOSHostedEscapeDelegate>)d bkHostedFieldEscaped];
        return;
    }
    [super pressesBegan:presses withEvent:event];
}
- (void)bkRebuildClearButtonForTraitChange {
    UITextFieldViewMode cm = self.clearButtonMode;
    if (cm == UITextFieldViewModeNever) return;
    // Now that self.traitCollection holds the new PreferredContentSizeCategory,
    // cycling clearButtonMode rebuilds UIKit's clear button at the exact current size (both up and down).
    self.clearButtonMode = UITextFieldViewModeNever;
    [self layoutIfNeeded];
    self.clearButtonMode = cm;
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}
@end

/// What stands in the keyboard's place while the app's page or canvas is the first responder, as undo by shaking needs.
/// Without it, UIKit brings up the keyboard with every menu, for any first responder that takes no text (iOS 27).
static UIView *bk_no_keyboard(void) {
    static UIView *none;
    if (!none) none = [[UIView alloc] initWithFrame:CGRectZero];
    return none;
}

/// The key that a list over the text area takes instead, or 0. With Shift or Option Return stays with the text.
static uint32_t bk_list_key(UIKey *key) {
    if (!key || (key.modifierFlags & (UIKeyModifierShift | UIKeyModifierAlternate | UIKeyModifierCommand | UIKeyModifierControl)) != 0) return 0u;
    switch (key.keyCode) {
        case UIKeyboardHIDUsageKeyboardUpArrow: return BK_IME_CMD_UP;
        case UIKeyboardHIDUsageKeyboardDownArrow: return BK_IME_CMD_DOWN;
        case UIKeyboardHIDUsageKeyboardTab: return BK_IME_CMD_TAB;
        case UIKeyboardHIDUsageKeyboardEscape: return BK_IME_CMD_ESCAPE;
        case UIKeyboardHIDUsageKeyboardReturnOrEnter: return BK_IME_CMD_NEWLINE;
        default: return 0u;
    }
}

@class BKIOSHostedTextView;
@protocol BKIOSHostedTextSubmitDelegate <NSObject>
- (void)bkSubmitHostedTextView:(BKIOSHostedTextView *)tv alternate:(BOOL)alternate;
@end
@protocol BKIOSHostedPasteHandler <NSObject>
- (BOOL)bkAcceptsFilesForField:(uint32_t)fieldId;
- (void)bkHandlePastedPaths:(NSArray<NSString *> *)paths field:(uint32_t)fieldId;
- (void)bkHandlePastedImageData:(NSData *)data suggestedName:(NSString *)name field:(uint32_t)fieldId;
@end

extern void bk_ios_queue_dropped_paths(uint64_t handle, NSArray<NSString *> *paths);
extern void bk_ios_track_paste_temp_dir(NSString *dir);

@interface BKIOSHostedTextView : UITextView
@property (nonatomic, assign) uint32_t bkFieldId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) CGRect bkVisibleRectInCanvas;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, strong) UILabel *bkPlaceholderLabel;
@property (nonatomic, assign) BOOL bkEscapes;
@property (nonatomic, assign) BOOL bkLists;
@property (nonatomic, assign) BOOL bkTypesReturn; // the Return on its way is meant for the text
@property (nonatomic, assign) BOOL bkReturnSends;
@property (nonatomic, assign) BOOL bkAlternateReturn;
@property (nonatomic, assign) BOOL bkAcceptsFiles;
@property (nonatomic, weak) id<BKIOSHostedTextSubmitDelegate> bkSubmitDelegate;
- (void)bkHandleReturnKeyWithShift:(BOOL)shift;
- (void)bkUpdatePlaceholderVisibility;
- (void)bkUpdateScrollEnabled;
@end

@implementation BKIOSHostedTextView {
    uint32_t _bkListKeyTaken; // the last list key sent, when, and whether a key command brought it
    CFTimeInterval _bkListKeyAt;
    BOOL _bkListKeyCommanded;
}
- (instancetype)initWithFrame:(CGRect)frame textContainer:(NSTextContainer *)textContainer {
    self = [super initWithFrame:frame textContainer:textContainer];
    if (!self) return nil;
    self.backgroundColor = [UIColor clearColor];
    self.textContainer.lineFragmentPadding = 0.0;
    self.textContainerInset = UIEdgeInsetsMake(6.0, 0.0, 6.0, 0.0);
    self.scrollEnabled = NO;
    self.bounces = NO;
    _bkPlaceholderLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _bkPlaceholderLabel.numberOfLines = 0;
    _bkPlaceholderLabel.userInteractionEnabled = NO;
    _bkPlaceholderLabel.isAccessibilityElement = NO;
    _bkPlaceholderLabel.backgroundColor = [UIColor clearColor];
    [self addSubview:_bkPlaceholderLabel];
    return self;
}
- (BOOL)canBecomeFirstResponder { return !_bkOccluded && [super canBecomeFirstResponder]; }
- (void)bkUpdatePlaceholderVisibility {
    BOOL hasContent = (self.text.length > 0) || (self.markedTextRange != nil);
    _bkPlaceholderLabel.hidden = hasContent;
}
- (void)bkUpdateScrollEnabled {
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    if (w < 1.0 || h < 1.0) return;
    CGSize fit = [self sizeThatFits:CGSizeMake(w, CGFLOAT_MAX)];
    BOOL overflows = (fit.height > h + 2.0);
    if (self.scrollEnabled != overflows) {
        self.scrollEnabled = overflows;
        self.bounces = overflows;
    }
}
- (void)setText:(NSString *)text {
    [super setText:text];
    [self bkUpdatePlaceholderVisibility];
    [self bkUpdateScrollEnabled];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    UIEdgeInsets ins = self.textContainerInset;
    CGFloat w = fmax(0.0, self.bounds.size.width - ins.left - ins.right);
    CGFloat h = fmax(0.0, self.bounds.size.height - ins.top - ins.bottom);
    CGSize fit = [_bkPlaceholderLabel sizeThatFits:CGSizeMake(w, h)];
    _bkPlaceholderLabel.frame = CGRectMake(ins.left, ins.top, w, fmin(h, fit.height));
    [self bkUpdateScrollEnabled];
}
- (void)bkHandleReturnKeyWithShift:(BOOL)shift {
    if (self.markedTextRange != nil) return;
    id<BKIOSHostedTextSubmitDelegate> d = self.bkSubmitDelegate;
    if (d && [d respondsToSelector:@selector(bkSubmitHostedTextView:alternate:)]) {
        [d bkSubmitHostedTextView:self alternate:(shift && self.bkAlternateReturn)];
    }
}
/// UIKit may report one key both as a press and as a key command. Only the first counts, while a held key, which repeats
/// as a command, counts each time.
- (void)bkTakeListKey:(uint32_t)key commanded:(BOOL)commanded {
    id<UITextViewDelegate> d = self.delegate;
    if (![d respondsToSelector:@selector(bkListKey:field:)]) return;
    CFTimeInterval now = CACurrentMediaTime();
    BOOL again = key == _bkListKeyTaken && commanded != _bkListKeyCommanded && now - _bkListKeyAt < 0.05;
    if (again) { _bkListKeyTaken = 0u; return; }
    _bkListKeyTaken = key;
    _bkListKeyAt = now;
    _bkListKeyCommanded = commanded;
    [(id<BKIOSHostedEscapeDelegate>)d bkListKey:key field:_bkFieldId];
}
- (void)bkListKeyCommand:(UIKeyCommand *)command {
    NSString *input = command.input;
    uint32_t key = [input isEqualToString:UIKeyInputUpArrow] ? BK_IME_CMD_UP
        : [input isEqualToString:UIKeyInputDownArrow]        ? BK_IME_CMD_DOWN
        : [input isEqualToString:UIKeyInputEscape]           ? BK_IME_CMD_ESCAPE
        : [input isEqualToString:@"\t"]                      ? BK_IME_CMD_TAB
                                                             : BK_IME_CMD_NEWLINE;
    if (_bkLists) [self bkTakeListKey:key commanded:YES];
}
/// Text views keep the arrows, Tab and Return to themselves unless a key command asks to come first.
- (NSArray<UIKeyCommand *> *)keyCommands {
    NSArray<UIKeyCommand *> *own = [super keyCommands];
    if (!_bkLists || self.markedTextRange) return own;
    NSMutableArray<UIKeyCommand *> *all = [NSMutableArray array];
    for (NSString *input in @[UIKeyInputUpArrow, UIKeyInputDownArrow, UIKeyInputEscape, @"\t", @"\r"]) {
        UIKeyCommand *c = [UIKeyCommand keyCommandWithInput:input modifierFlags:0 action:@selector(bkListKeyCommand:)];
        c.wantsPriorityOverSystemBehavior = YES;
        [all addObject:c];
    }
    if (own) [all addObjectsFromArray:own];
    return all;
}
- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    id<UITextViewDelegate> d = self.delegate;
    if (_bkLists && !self.markedTextRange) {
        for (UIPress *press in presses) {
            uint32_t key = bk_list_key(press.key);
            if (key) { [self bkTakeListKey:key commanded:NO]; return; }
        }
    }
    if (_bkEscapes && !self.markedTextRange && bk_presses_escape(presses) && [d respondsToSelector:@selector(bkHostedFieldEscaped)]) {
        [(id<BKIOSHostedEscapeDelegate>)d bkHostedFieldEscaped];
        return;
    }
    if (self.bkReturnSends || _bkLists) {
        for (UIPress *press in presses) {
            UIKey *key = press.key;
            if (!key || key.keyCode != UIKeyboardHIDUsageKeyboardReturnOrEnter) continue;
            if (self.markedTextRange != nil) { [super pressesBegan:presses withEvent:event]; return; }
            BOOL shift = (key.modifierFlags & UIKeyModifierShift) != 0;
            BOOL typed = self.bkReturnSends ? shift && !self.bkAlternateReturn : (key.modifierFlags & (UIKeyModifierShift | UIKeyModifierAlternate)) != 0;
            if (typed) {
                // UIKit asks about this line break as about any other: see `shouldChangeTextInRange`
                _bkTypesReturn = YES;
                [self insertText:@"\n"];
                _bkTypesReturn = NO;
                return;
            }
            if (!self.bkReturnSends) break;
            [self bkHandleReturnKeyWithShift:shift];
            return;
        }
    }
    [super pressesBegan:presses withEvent:event];
}
@end

@interface BKIOSHostedTextPasteDelegate : NSObject <UITextPasteDelegate>
@property (nonatomic, weak) id<BKIOSHostedPasteHandler> handler;
@property (nonatomic, assign) uint32_t fieldId;
@end
@implementation BKIOSHostedTextPasteDelegate
- (void)textPasteConfigurationSupporting:(id<UITextPasteConfigurationSupporting>)textPasteConfigurationSupporting
                    transformPasteItem:(id<UITextPasteItem>)item {
    (void)textPasteConfigurationSupporting;
    id<BKIOSHostedPasteHandler> h = self.handler;
    uint32_t fid = self.fieldId;
    if (!h || ![h bkAcceptsFilesForField:fid]) { [item setDefaultResult]; return; }
    NSItemProvider *provider = item.itemProvider;
    NSString *fileType = UTTypeFileURL.identifier;
    if ([provider hasItemConformingToTypeIdentifier:fileType]) {
        [provider loadInPlaceFileRepresentationForTypeIdentifier:fileType completionHandler:^(NSURL *url, BOOL isInPlace, NSError *error) {
            (void)isInPlace; (void)error;
            NSString *path = url.path;
            if (path.length > 0u) {
                // Copy out to a stable temp location owned by this paste.
                NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"bk-ios-paste-%@", NSUUID.UUID.UUIDString]];
                NSFileManager *fm = [NSFileManager defaultManager];
                if ([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]) {
                    NSString *name = path.lastPathComponent.length > 0u ? path.lastPathComponent : @"Pasted file";
                    NSString *dst = [dir stringByAppendingPathComponent:name];
                    if ([fm copyItemAtPath:path toPath:dst error:nil]) {
                        bk_ios_track_paste_temp_dir(dir);
                        path = dst;
                    }
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (path.length > 0u) [h bkHandlePastedPaths:@[path] field:fid];
                [item setNoResult];
            });
        }];
        return;
    }
    NSString *imgType = nil;
    for (NSString *t in provider.registeredTypeIdentifiers) {
        UTType *ut = [UTType typeWithIdentifier:t];
        if (ut && [ut conformsToType:UTTypeImage]) { imgType = t; break; }
    }
    if (!imgType && [provider hasItemConformingToTypeIdentifier:UTTypeImage.identifier]) imgType = UTTypeImage.identifier;
    if (imgType.length > 0u) {
        [provider loadDataRepresentationForTypeIdentifier:imgType completionHandler:^(NSData *data, NSError *error) {
            (void)error;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (data.length > 0u) [h bkHandlePastedImageData:data suggestedName:nil field:fid];
                [item setNoResult];
            });
        }];
        return;
    }
    [item setDefaultResult];
}
@end

@interface BKIOSHostedTextWrapper : UIView {
    BkTextOccluder _occs[BK_MAX_TEXT_OCCLUDERS];
    uint32_t _occCount;
    uint64_t _lastMaskHash;
    CALayer *_bitmapMaskLayer;
    CAShapeLayer *_shapeMaskLayer;
    CAGradientLayer *_gradientMaskLayer;
}
@property (nonatomic, assign) BOOL bkPassThroughEmpty;
/// Points above it that are for its field too: a form row has the field's name there.
@property (nonatomic, assign) CGFloat bkTouchAbove;
- (void)applyOccluders:(const BkTextOccluder *)occs count:(uint32_t)count origin:(CGPoint)origin scale:(CGFloat)scale;
- (BOOL)pointIsOccludedInWrapper:(CGPoint)pt;
@end

// How UIKit's text fades below a bar: along the curve of the blur in the page behind it (`scrollEdgePocketFragment`), an erfc
// with a sigma of 20 points around an edge 14 points below the top of the fade. It is gone at the top, where it is cut off.
#define BK_FADE_STOPS 17
static void bk_pocket_fade(const BkTextOccluder *fade, CGFloat height, CGFloat *ys, CGFloat *alphas) {
    const CGFloat sigma = 20.0, edge = 14.0, reach = edge + 2.3 * sigma;
    CGFloat intensity = fmax(0.0, fmin(1.0, -(CGFloat)fade->radius_pt));
    CGFloat top = fmin(fmax(0.0, (CGFloat)fade->y), height), end = fmin(fmax(top, (CGFloat)fade->y + reach), height);
    CGFloat most = erfc(-edge / (M_SQRT2 * sigma));
    for (int i = 0; i < BK_FADE_STOPS; i++) {
        ys[i] = top + (end - top) * i / (BK_FADE_STOPS - 1);
        CGFloat covered = erfc((ys[i] - (CGFloat)fade->y - edge) / (M_SQRT2 * sigma)) / most;
        alphas[i] = 1.0 - intensity * fmin(1.0, covered);
    }
}

@implementation BKIOSHostedTextWrapper
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.clipsToBounds = YES;
    self.backgroundColor = [UIColor clearColor];
    self.isAccessibilityElement = NO;
    return self;
}

- (BOOL)pointIsOccludedInWrapper:(CGPoint)pt {
    for (uint32_t i = 0; i < _occCount; i++) {
        if (_occs[i].radius_pt < 0.0f) {
            // Soft scroll-pocket fade band: block touches in the upper opaque half (y < mid)
            CGFloat midY = (CGFloat)_occs[i].y + (CGFloat)_occs[i].h * 0.5;
            if (pt.x >= _occs[i].x && pt.x <= _occs[i].x + _occs[i].w && pt.y < midY) {
                return YES;
            }
            continue;
        }
        CGRect r = CGRectMake(_occs[i].x, _occs[i].y, _occs[i].w, _occs[i].h);
        if (CGRectContainsPoint(r, pt)) return YES;
    }
    return NO;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (!self.userInteractionEnabled || self.hidden || self.alpha < 0.01) return nil;
    CGRect reach = self.bounds;
    reach.origin.y -= _bkTouchAbove;
    reach.size.height += _bkTouchAbove;
    if (!CGRectContainsPoint(reach, point)) return nil;
    if ([self pointIsOccludedInWrapper:point]) return nil;
    point.y = fmax(point.y, CGRectGetMinY(self.bounds));
    UIView *hit = [super hitTest:point withEvent:event];
    if (_bkPassThroughEmpty && hit == self) return nil;
    return hit;
}

- (void)applyOccluders:(const BkTextOccluder *)occs count:(uint32_t)count origin:(CGPoint)origin scale:(CGFloat)scale {
    uint32_t n = (count > BK_MAX_TEXT_OCCLUDERS) ? BK_MAX_TEXT_OCCLUDERS : count;
    _occCount = 0;
    CGRect b = self.bounds;
    if (n == 0 || b.size.width <= 0.5 || b.size.height <= 0.5) {
        if (self.layer.mask != nil) {
            self.layer.mask = nil;
        }
        _lastMaskHash = 0;
        return;
    }
    uint64_t h = 14695981039346656037ULL;
    uint32_t bw = (uint32_t)llround(b.size.width * 4.0);
    uint32_t bh = (uint32_t)llround(b.size.height * 4.0);
    h = (h ^ bw) * 1099511628211ULL;
    h = (h ^ bh) * 1099511628211ULL;
    int fadeIdx = -1;
    uint32_t shapeCount = 0;
    for (uint32_t i = 0; i < n; i++) {
        BkTextOccluder loc;
        loc.x = occs[i].x - (float)origin.x;
        loc.y = occs[i].y - (float)origin.y;
        loc.w = occs[i].w;
        loc.h = occs[i].h;
        loc.radius_pt = occs[i].radius_pt;
        CGRect rr = CGRectMake(loc.x, loc.y, loc.w, loc.h);
        if (!CGRectIntersectsRect(b, rr)) continue;
        if (loc.radius_pt < 0.0f) {
            fadeIdx = (int)_occCount;
        } else {
            shapeCount++;
        }
        _occs[_occCount++] = loc;
        int32_t q[5] = {
            (int32_t)llround(loc.x * 4.0), (int32_t)llround(loc.y * 4.0),
            (int32_t)llround(loc.w * 4.0), (int32_t)llround(loc.h * 4.0),
            (int32_t)llround(loc.radius_pt * 100.0)
        };
        for (int k = 0; k < 5; k++) { h = (h ^ (uint32_t)q[k]) * 1099511628211ULL; }
    }
    if (_occCount == 0) {
        if (self.layer.mask != nil) self.layer.mask = nil;
        _lastMaskHash = 0;
        return;
    }
    if (h == _lastMaskHash && self.layer.mask != nil) {
        return;
    }
    _lastMaskHash = h;

    // Fast GPU path: single soft top scroll-edge gradient mask (matches ScrollEdgePocket blur feathering!)
    if (fadeIdx >= 0 && shapeCount == 0) {
        CGFloat ys[BK_FADE_STOPS], alphas[BK_FADE_STOPS];
        bk_pocket_fade(&_occs[fadeIdx], b.size.height, ys, alphas);
        if (!_gradientMaskLayer) {
            _gradientMaskLayer = [CAGradientLayer layer];
            _gradientMaskLayer.startPoint = CGPointMake(0.5, 0.0);
            _gradientMaskLayer.endPoint = CGPointMake(0.5, 1.0);
        }
        _gradientMaskLayer.frame = b;
        NSMutableArray *colors = [NSMutableArray arrayWithCapacity:BK_FADE_STOPS], *locations = [NSMutableArray arrayWithCapacity:BK_FADE_STOPS];
        for (int i = 0; i < BK_FADE_STOPS; i++) {
            [colors addObject:(id)[UIColor colorWithWhite:1.0 alpha:alphas[i]].CGColor];
            [locations addObject:@(ys[i] / fmax(1.0, b.size.height))];
        }
        _gradientMaskLayer.colors = colors;
        _gradientMaskLayer.locations = locations;
        self.layer.mask = _gradientMaskLayer;
        return;
    }

    if (fadeIdx < 0 && shapeCount == 1) {
        if (!_shapeMaskLayer) {
            _shapeMaskLayer = [CAShapeLayer layer];
            _shapeMaskLayer.fillRule = kCAFillRuleEvenOdd;
            _shapeMaskLayer.fillColor = [UIColor blackColor].CGColor;
        }
        _shapeMaskLayer.frame = b;
        UIBezierPath *p = [UIBezierPath bezierPathWithRect:b];
        CGRect hr = CGRectMake(_occs[0].x, _occs[0].y, _occs[0].w, _occs[0].h);
        CGFloat rad = fmax(0.0, fmin((CGFloat)_occs[0].radius_pt, fmin(hr.size.width, hr.size.height) * 0.5));
        [p appendPath:[UIBezierPath bezierPathWithRoundedRect:hr cornerRadius:rad]];
        _shapeMaskLayer.path = p.CGPath;
        self.layer.mask = _shapeMaskLayer;
        return;
    }

    // Combined soft gradient + >= 1 rounded occluders (or >= 2 rounded occluders): exact union 8-bit alpha mask!
    CGFloat sc = (scale >= 1.0 && scale <= 3.0) ? scale : 2.0;
    size_t pw = (size_t)ceil(b.size.width * sc);
    size_t ph = (size_t)ceil(b.size.height * sc);
    if (pw < 1) pw = 1;
    if (ph < 1) ph = 1;
    if (pw > 2048) pw = 2048;
    if (ph > 2048) ph = 2048;
    CGContextRef cg = CGBitmapContextCreate(NULL, pw, ph, 8, pw, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
    if (!cg) return;
    // UIKit top-left coordinates -> flip Y
    CGContextTranslateCTM(cg, 0.0, (CGFloat)ph);
    CGContextScaleCTM(cg, (CGFloat)pw / b.size.width, -(CGFloat)ph / b.size.height);
    if (fadeIdx >= 0) {
        CGFloat ys[BK_FADE_STOPS], alphas[BK_FADE_STOPS], comps[BK_FADE_STOPS * 4], locs[BK_FADE_STOPS];
        bk_pocket_fade(&_occs[fadeIdx], b.size.height, ys, alphas);
        CGFloat first = ys[0], span = fmax(0.001, ys[BK_FADE_STOPS - 1] - first);
        for (int i = 0; i < BK_FADE_STOPS; i++) {
            comps[i * 4] = comps[i * 4 + 1] = comps[i * 4 + 2] = 1.0;
            comps[i * 4 + 3] = alphas[i];
            locs[i] = (ys[i] - first) / span;
        }
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGGradientRef grad = CGGradientCreateWithColorComponents(cs, comps, locs, BK_FADE_STOPS);
        CGContextDrawLinearGradient(cg, grad, CGPointMake(0, first), CGPointMake(0, first + span),
                                    kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(grad);
        CGColorSpaceRelease(cs);
    } else {
        CGContextSetAlpha(cg, 1.0);
        CGContextFillRect(cg, b);
    }
    CGContextSetBlendMode(cg, kCGBlendModeClear);
    for (uint32_t i = 0; i < _occCount; i++) {
        if (_occs[i].radius_pt < 0.0f) continue;
        CGRect hr = CGRectMake(_occs[i].x, _occs[i].y, _occs[i].w, _occs[i].h);
        CGFloat rad = fmax(0.0, fmin((CGFloat)_occs[i].radius_pt, fmin(hr.size.width, hr.size.height) * 0.5));
        CGPathRef cp = CGPathCreateWithRoundedRect(hr, rad, rad, NULL);
        if (cp) {
            CGContextAddPath(cg, cp);
            CGContextFillPath(cg);
            CGPathRelease(cp);
        }
    }
    CGImageRef maskImg = CGBitmapContextCreateImage(cg);
    CGContextRelease(cg);
    if (maskImg) {
        if (!_bitmapMaskLayer) _bitmapMaskLayer = [CALayer layer];
        _bitmapMaskLayer.frame = b;
        _bitmapMaskLayer.contentsScale = sc;
        _bitmapMaskLayer.contents = (__bridge id)maskImg;
        self.layer.mask = _bitmapMaskLayer;
        CGImageRelease(maskImg);
    }
}
@end

static uint32_t g_bkIOSTextEditRev = 1u;
static uint32_t bk_next_text_rev(void) {
    uint32_t r = (++g_bkIOSTextEditRev) & BK_NTF_POLL_REV_MASK;
    if (r == 0u) r = (++g_bkIOSTextEditRev) & BK_NTF_POLL_REV_MASK;
    return r;
}

static BOOL bk_should_apply_app_text(BOOL isNew, BOOL forceText, BOOL hasMarked, BOOL isFocused,
                                     uint32_t appRev, uint32_t nativeRev,
                                     NSString *appText, NSString *curNative) {
    if (isNew) return YES;
    NSString *a = appText ?: @"";
    NSString *n = curNative ?: @"";
    if (hasMarked) {
        return (forceText && !isFocused && ![a isEqualToString:n]);
    }
    if ([a isEqualToString:n]) return NO;
    if (forceText) {
        return (appRev == 0u || nativeRev == 0u || appRev == nativeRev);
    }
    if (nativeRev == 0u) return YES;
    return (appRev == nativeRev);
}

static void bk_set_uitextinput_preserving_caret(id<UITextInput> input, NSString *oldText, NSString *newText, void (^applyText)(NSString *t)) {
    NSInteger oldLen = (NSInteger)(oldText ? oldText.length : 0);
    NSInteger newLen = (NSInteger)(newText ? newText.length : 0);
    UITextRange *sel = input ? input.selectedTextRange : nil;
    NSInteger curOff = -1;
    if (input && sel) {
        curOff = [input offsetFromPosition:input.beginningOfDocument toPosition:sel.end];
    }
    NSUndoManager *undo = [(UIResponder *)input undoManager];
    BOOL enabled = undo.isUndoRegistrationEnabled;
    if (enabled) [undo disableUndoRegistration];
    @try {
        applyText(newText ?: @"");
    } @finally {
        // UITextField can reset its own undo manager during setText:.
        if (enabled && !undo.isUndoRegistrationEnabled) [undo enableUndoRegistration];
    }
    if (input && curOff >= 0) {
        NSInteger target = curOff + (newLen - oldLen);
        if (target < 0) target = 0;
        if (target > newLen) target = newLen;
        UITextPosition *pos = [input positionFromPosition:input.beginningOfDocument offset:target];
        if (pos) {
            input.selectedTextRange = [input textRangeFromPosition:pos toPosition:pos];
        }
    }
}

@interface BKIOSHostedTextEntry : NSObject
@property (nonatomic, assign) uint32_t fieldId;
@property (nonatomic, assign) BOOL isMultiline;
@property (nonatomic, assign) BOOL isSecret;    // its text view is a BKIOSSecretTextView
@property (nonatomic, assign) BOOL appReveals;  // the app's last word on BK_NTF_REVEALED
@property (nonatomic, strong) BKIOSHostedTextWrapper *wrapper;
@property (nonatomic, strong) BKIOSHostedTextField *textField;
@property (nonatomic, strong) BKIOSHostedTextView *textView;
@property (nonatomic, copy) NSString *lastEmittedText;
@property (nonatomic, copy) NSString *lastNativeText;
@property (nonatomic, assign) uint32_t nativeRev;
@property (nonatomic, assign) BOOL dirtyChanged;
@property (nonatomic, assign) BOOL dirtySubmitted;
@property (nonatomic, assign) BOOL isFocused;
@property (nonatomic, assign) BOOL suppressingEvents;
@property (nonatomic, assign) BOOL occluded;
@property (nonatomic, assign) CGRect visibleRectInCanvas;
@property (nonatomic, assign) int32_t zIndex;
@property (nonatomic, assign) uint32_t lastReturnKeyType;
@property (nonatomic, assign) float lastFontSizePt;
@property (nonatomic, assign) uint64_t lastStyleHash;
@property (nonatomic, assign) BOOL returnSends;
@property (nonatomic, assign) BOOL alternateReturn;
@property (nonatomic, assign) BOOL acceptsFiles;
@property (nonatomic, assign) BOOL codeMode;
@property (nonatomic, strong) BKTextMarks *marks;
@property (nonatomic, strong) BKIOSHostedTextPasteDelegate *pasteDelegate;
- (uint32_t)caretMark;
- (UIView *)controlView;
- (BOOL)controlIsFirstResponder;
- (NSString *)currentText;
@end

@implementation BKIOSHostedTextEntry
- (UIView *)controlView {
    return _isMultiline ? (UIView *)_textView : (UIView *)_textField;
}
- (BOOL)controlIsFirstResponder {
    return _isMultiline ? _textView.isFirstResponder : _textField.isFirstResponder;
}
/// See bk_native_text_caret.
- (uint32_t)caretMark {
    if (_isMultiline) return bk_caret_mark(self.currentText, _textView.selectedRange.location);
    UITextRange *sel = _textField.selectedTextRange;
    if (!sel) return 0u;
    return bk_caret_mark(self.currentText, (NSUInteger)[_textField offsetFromPosition:_textField.beginningOfDocument toPosition:sel.start]);
}
- (NSString *)currentText {
    if (_isMultiline) return _textView.text ?: @"";
    return _textField.text ?: @"";
}
@end

// ----------------------------------------------------------------------------
// Hosted Native iOS Controls (UISwitch, UISlider, UISegmentedControl, UIStepper)
// ----------------------------------------------------------------------------

@protocol BKIOSHostedControlProtocol <NSObject>
@property (nonatomic, assign) uint32_t bkControlId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, assign) CGRect bkVisibleRectInCanvas;
@end

/// A control that VoiceOver finds at the whole row it is in, as in SwiftUI's Form. Double-tapping still presses the control.
@protocol BKIOSRowControl <NSObject>
@property (nonatomic, assign) CGRect bkAxRow; // in the control's own points, empty without a row
@end
#define BK_FOUND_AT_ITS_ROW(PRESSED) \
    @synthesize bkAxRow = _bkAxRow; \
    - (CGRect)accessibilityFrame { return CGRectIsEmpty(_bkAxRow) ? [super accessibilityFrame] : UIAccessibilityConvertFrameToScreenCoordinates(_bkAxRow, self); } \
    - (CGPoint)accessibilityActivationPoint { \
        if (CGRectIsEmpty(_bkAxRow)) return [super accessibilityActivationPoint]; \
        CGRect p = UIAccessibilityConvertFrameToScreenCoordinates((PRESSED), self); \
        return CGPointMake(CGRectGetMidX(p), CGRectGetMidY(p)); \
    }

@interface BKIOSHostedSwitch : UISwitch <BKIOSHostedControlProtocol, BKIOSRowControl>
@property (nonatomic, assign) uint32_t bkControlId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, assign) CGRect bkVisibleRectInCanvas;
@end
@implementation BKIOSHostedSwitch
BK_FOUND_AT_ITS_ROW(self.bounds)
@end

@interface BKIOSHostedSlider : UISlider <BKIOSHostedControlProtocol, BKIOSRowControl>
@property (nonatomic, assign) uint32_t bkControlId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, assign) CGRect bkVisibleRectInCanvas;
@end
@implementation BKIOSHostedSlider
BK_FOUND_AT_ITS_ROW([self thumbRectForBounds:self.bounds trackRect:[self trackRectForBounds:self.bounds] value:self.value])
@end

@interface BKIOSHostedSegmentedControl : UISegmentedControl <BKIOSHostedControlProtocol>
@property (nonatomic, assign) uint32_t bkControlId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, assign) CGRect bkVisibleRectInCanvas;
@end
@implementation BKIOSHostedSegmentedControl
@end

@interface BKIOSHostedStepper : UIStepper <BKIOSHostedControlProtocol>
@property (nonatomic, assign) uint32_t bkControlId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, assign) CGRect bkVisibleRectInCanvas;
@end
@implementation BKIOSHostedStepper
@end

@interface BKIOSHostedMenuButton : UIButton <BKIOSHostedControlProtocol, BKIOSRowControl>
@property (nonatomic, assign) uint32_t bkControlId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, assign) CGRect bkVisibleRectInCanvas;
@end
@implementation BKIOSHostedMenuButton
BK_FOUND_AT_ITS_ROW(self.bounds)
@end

@interface BKIOSHostedButton : UIButton <BKIOSHostedControlProtocol>
@property (nonatomic, assign) uint32_t bkControlId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, assign) CGRect bkVisibleRectInCanvas;
@end
@implementation BKIOSHostedButton
@end

@interface BKIOSHostedDatePicker : UIDatePicker <BKIOSHostedControlProtocol>
@property (nonatomic, assign) uint32_t bkControlId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, assign) CGRect bkVisibleRectInCanvas;
@end
@implementation BKIOSHostedDatePicker
@end

@interface BKIOSHostedColorWell : UIColorWell <BKIOSHostedControlProtocol, BKIOSRowControl>
@property (nonatomic, assign) uint32_t bkControlId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, assign) CGRect bkVisibleRectInCanvas;
@end
@implementation BKIOSHostedColorWell
BK_FOUND_AT_ITS_ROW(self.bounds)
@end

// The system's own spinner. A UIControl only so that it can be kept beside the others: it takes no touches.
@interface BKIOSHostedSpinner : UIControl <BKIOSHostedControlProtocol, BKIOSRowControl>
@property (nonatomic, assign) uint32_t bkControlId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, assign) CGRect bkVisibleRectInCanvas;
@property (nonatomic, readonly) UIActivityIndicatorView *indicator;
@end
@implementation BKIOSHostedSpinner
BK_FOUND_AT_ITS_ROW(self.bounds)
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitUpdatesFrequently;
        _indicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        _indicator.hidesWhenStopped = NO;
        [self addSubview:_indicator];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    _indicator.center = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
}
- (void)setBkOccluded:(BOOL)occluded {
    _bkOccluded = occluded;
    if (occluded && _indicator.isAnimating) [_indicator stopAnimating];
    else if (!occluded && !_indicator.isAnimating) [_indicator startAnimating];
}
@end

static BOOL bk_ios_pulse_reduce_motion(void) {
    const char *env = getenv("BK_TEST_REDUCE_MOTION");
    if (env) return env[0] != '\0' && env[0] != '0';
    return UIAccessibilityIsReduceMotionEnabled() ? YES : NO;
}

static CGFloat bk_pulse_screen_scale(UIView *view) {
    if (view.window && view.window.screen.scale >= 1.0) return view.window.screen.scale;
    CGFloat scale = view.traitCollection.displayScale;
    return scale >= 1.0 ? scale : 2.0;
}

@interface BKIOSPulseGridView : UIView
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, assign) NSUInteger bkTickCount;
@property (nonatomic, readonly) BOOL bkRunning;
@property (nonatomic, strong) UIColor *bkColor;
- (void)bkRefreshAnimationState;
@end

@implementation BKIOSPulseGridView {
    NSArray<CALayer *> *_dots;
    NSTimer *_timer;
    double _phase;
    BOOL _running;
    BOOL _inBackground;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor clearColor];
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitUpdatesFrequently;
    self.accessibilityLabel = @"Working";
    self.layer.contentsScale = bk_pulse_screen_scale(self);
    NSMutableArray<CALayer *> *dots = [NSMutableArray arrayWithCapacity:12];
    for (int i = 0; i < 12; i++) {
        CALayer *d = [CALayer layer];
        d.cornerRadius = 1.25;
        d.opacity = 0.35f;
        [self.layer addSublayer:d];
        [dots addObject:d];
    }
    _dots = [dots copy];
    _bkColor = [UIColor systemBlueColor];
    _bkTickCount = 0u;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(bkEnvChanged:) name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(bkEnvChanged:) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [nc addObserver:self selector:@selector(bkEnvChanged:) name:UIApplicationWillEnterForegroundNotification object:nil];
    [nc addObserver:self selector:@selector(bkEnvChanged:) name:UIWindowDidBecomeHiddenNotification object:nil];
    [nc addObserver:self selector:@selector(bkEnvChanged:) name:UIWindowDidBecomeVisibleNotification object:nil];
    [self bkApplyStatic];
    [self bkUpdateDotColor];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_timer invalidate];
    _timer = nil;
}
- (void)setBkOccluded:(BOOL)occluded {
    if (_bkOccluded == occluded) return;
    _bkOccluded = occluded;
    [self bkRefreshAnimationState];
}
- (void)setBkColor:(UIColor *)color {
    _bkColor = color ?: [UIColor systemBlueColor];
    [self bkUpdateDotColor];
}
- (void)setHidden:(BOOL)hidden {
    [super setHidden:hidden];
    [self bkRefreshAnimationState];
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    self.layer.contentsScale = bk_pulse_screen_scale(self);
    [self bkRefreshAnimationState];
}
- (void)willMoveToSuperview:(UIView *)newSuperview {
    [super willMoveToSuperview:newSuperview];
    if (!newSuperview) {
        [_timer invalidate];
        _timer = nil;
        _running = NO;
    }
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat side = fmin(w, h);
    if (side < 6.0) side = 6.0;
    CGFloat pad = side * 0.14;
    CGFloat step = (side - pad * 2.0) / 3.0;
    CGFloat d = fmax(2.0, side * 0.18);
    int idx = 0;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            if ((r == 0 || r == 3) && (c == 0 || c == 3)) continue;
            CALayer *dot = _dots[(NSUInteger)idx++];
            CGFloat cx = (w - side) * 0.5 + pad + c * step;
            CGFloat cy = (h - side) * 0.5 + pad + r * step;
            dot.bounds = CGRectMake(0, 0, d, d);
            dot.cornerRadius = d * 0.5;
            dot.position = CGPointMake(cx, cy);
        }
    }
    [CATransaction commit];
    [self bkUpdateDotColor];
}
- (void)bkUpdateDotColor {
    CGColorRef col = self.bkColor.CGColor;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *d in _dots) d.backgroundColor = col;
    [CATransaction commit];
}
- (void)bkApplyStatic {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger i = 0; i < _dots.count; i++) {
        _dots[i].opacity = (i % 3u == 0u) ? 0.35f : ((i % 3u == 1u) ? 0.55f : 0.75f);
    }
    [CATransaction commit];
}
- (void)bkApplyAnimated {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger i = 0; i < _dots.count; i++) {
        double wave = 0.5 + 0.5 * sin(_phase + (double)i * 0.72);
        _dots[i].opacity = (float)(0.25 + 0.75 * wave);
    }
    [CATransaction commit];
}
- (BOOL)bkRunning { return _running && _timer != nil && _timer.isValid; }
- (BOOL)bkShouldRun {
    if (self.hidden || self.bkOccluded || self.alpha < 0.01 || _inBackground || bk_ios_pulse_reduce_motion()) return NO;
    UIWindow *w = self.window;
    if (!w || w.hidden) return NO;
    return YES;
}
- (void)bkRefreshAnimationState {
    BOOL want = [self bkShouldRun];
    if (want) {
        _running = YES;
        if (!_timer) {
            __weak typeof(self) weakSelf = self;
            _timer = [NSTimer timerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer) {
                (void)timer;
                BKIOSPulseGridView *s = weakSelf;
                if (s) [s bkTimerFired];
            }];
            [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
        }
        [self bkUpdateDotColor];
    } else {
        _running = NO;
        if (_timer) { [_timer invalidate]; _timer = nil; }
        [self bkApplyStatic];
    }
}
- (void)bkTimerFired {
    if (![self bkShouldRun]) { [self bkRefreshAnimationState]; return; }
    self.bkTickCount = self.bkTickCount + 1u;
    _phase += 0.16;
    [self bkApplyAnimated];
}
- (void)bkEnvChanged:(NSNotification *)note {
    if ([note.name isEqualToString:UIApplicationDidEnterBackgroundNotification]) _inBackground = YES;
    else if ([note.name isEqualToString:UIApplicationWillEnterForegroundNotification]) _inBackground = NO;
    [self bkRefreshAnimationState];
}
@end

@interface BKIOSHostedControlEntry : NSObject
@property (nonatomic, assign) uint32_t controlId;
@property (nonatomic, assign) uint32_t kind;
@property (nonatomic, strong) BKIOSHostedTextWrapper *wrapper;
@property (nonatomic, strong) UIControl<BKIOSHostedControlProtocol> *controlView;
@property (nonatomic, assign) int32_t zIndex;
@property (nonatomic, assign) BOOL occluded;
@property (nonatomic, assign) CGRect visibleRectInCanvas;
@property (nonatomic, assign) CGRect rawRect;
@property (nonatomic, assign) BOOL synthClick;
@property (nonatomic, assign) BOOL eventDriven;
@property (nonatomic, assign) BOOL queuedChange;
@property (nonatomic, assign) BOOL dirtyChanged;
@property (nonatomic, assign) BOOL isTracking;
@property (nonatomic) BOOL pendingSliderRepeat;
@property (nonatomic, assign) double liveValue;
@property (nonatomic, assign) double lastAppValue;
@property (nonatomic, assign) uint64_t lastStyleHash;
@property (nonatomic, assign) uint64_t lastItemsHash;
@property (nonatomic, copy) NSArray<NSString *> *menuOptions;
@property (nonatomic, assign) CGFloat menuFontPt;
@end
@implementation BKIOSHostedControlEntry
@end
