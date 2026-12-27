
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

@interface BKIOSHostedTextField : UITextField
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
    if (@available(iOS 17.0, *)) {
        [self registerForTraitChanges:@[[UITraitPreferredContentSizeCategory class]]
                           withAction:@selector(bkRebuildClearButtonForTraitChange)];
    }
    return self;
}
// UIKit gives the keyboard back to a page that returns, also to a field that is out of sight there.
- (BOOL)canBecomeFirstResponder { return !_bkOccluded && [super canBecomeFirstResponder]; }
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

@interface BKIOSHostedTextView : UITextView
@property (nonatomic, assign) uint32_t bkFieldId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) CGRect bkVisibleRectInCanvas;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, strong) UILabel *bkPlaceholderLabel;
- (void)bkUpdatePlaceholderVisibility;
- (void)bkUpdateScrollEnabled;
@end

@implementation BKIOSHostedTextView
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
- (void)applyOccluders:(const BkTextOccluder *)occs count:(uint32_t)count origin:(CGPoint)origin scale:(CGFloat)scale;
- (BOOL)pointIsOccludedInWrapper:(CGPoint)pt;
@end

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
    if (!CGRectContainsPoint(self.bounds, point)) return nil;
    if ([self pointIsOccludedInWrapper:point]) return nil;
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
        BkTextOccluder fo = _occs[fadeIdx];
        CGFloat intensity = fmax(0.0, fmin(1.0, -(CGFloat)fo.radius_pt));
        CGFloat topAlpha = 1.0 - intensity;
        CGFloat y0 = (CGFloat)fo.y;
        CGFloat y1 = (CGFloat)fo.y + fmax(1.0, (CGFloat)fo.h);
        CGFloat bhPt = fmax(1.0, b.size.height);
        CGFloat loc0 = fmax(0.0, fmin(1.0, y0 / bhPt));
        CGFloat loc1 = fmax(loc0, fmin(1.0, y1 / bhPt));
        // Compute effective alpha at wrapper top (0.0) and bottom (1.0)
        CGFloat aAt0 = (y0 >= 0.0) ? topAlpha : (y1 <= 0.0 ? 1.0 : topAlpha + (1.0 - topAlpha) * ((0.0 - y0) / (y1 - y0)));
        CGFloat aAt1 = (y1 <= bhPt) ? 1.0 : (y0 >= bhPt ? topAlpha : topAlpha + (1.0 - topAlpha) * ((bhPt - y0) / (y1 - y0)));
        if (!_gradientMaskLayer) {
            _gradientMaskLayer = [CAGradientLayer layer];
            _gradientMaskLayer.startPoint = CGPointMake(0.5, 0.0);
            _gradientMaskLayer.endPoint = CGPointMake(0.5, 1.0);
        }
        _gradientMaskLayer.frame = b;
        _gradientMaskLayer.colors = @[
            (id)[UIColor colorWithWhite:1.0 alpha:aAt0].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:topAlpha].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:1.0].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:aAt1].CGColor,
        ];
        _gradientMaskLayer.locations = @[@(0.0), @(loc0), @(loc1), @(1.0)];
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
        BkTextOccluder fo = _occs[fadeIdx];
        CGFloat intensity = fmax(0.0, fmin(1.0, -(CGFloat)fo.radius_pt));
        CGFloat topAlpha = 1.0 - intensity;
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGFloat comps[8] = { 1, 1, 1, topAlpha, 1, 1, 1, 1.0 };
        CGFloat locs[2] = { 0.0, 1.0 };
        CGGradientRef grad = CGGradientCreateWithColorComponents(cs, comps, locs, 2);
        CGContextDrawLinearGradient(cg, grad, CGPointMake(0, fo.y), CGPointMake(0, fo.y + fo.h),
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
    applyText(newText ?: @"");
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
@property (nonatomic, assign) double liveValue;
@property (nonatomic, assign) double lastAppValue;
@property (nonatomic, assign) uint64_t lastStyleHash;
@property (nonatomic, assign) uint64_t lastItemsHash;
@property (nonatomic, copy) NSArray<NSString *> *menuOptions;
@property (nonatomic, assign) CGFloat menuFontPt;
@end
@implementation BKIOSHostedControlEntry
@end
