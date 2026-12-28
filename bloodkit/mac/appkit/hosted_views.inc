// ----------------------------------------------------------------------------
// Hosted Native macOS 27 AppKit Controls (NSSwitch, NSSlider, NSSegmentedControl,
// NSStepper, NSPopUpButton, NSButton Glass/Push, NSGlassEffectContainerView),
// NSSearchField / NSTextField, and Native NSPopover Sub-Surfaces
// ----------------------------------------------------------------------------

@interface BKMacHostedClipContainer : NSView {
    CAShapeLayer *_bkMask;
    CGPathRef _bkMaskPath;
    CAGradientLayer *_bkFade;
    CGRect _bkFadeAt;  // where the fade is and, as its width, how strong; empty for none
}
@property (nonatomic, assign) int32_t bkZIndex;
@property (nonatomic, copy) NSArray<NSValue *> *bkOccluders;
/// Cuts away what lies under something drawn later, and fades what lies under a fade (`radius_pt` < 0). Rects are in the host's points, `origin` is this view's.
- (void)bkCutOut:(const BkTextOccluder *)occs count:(uint32_t)count origin:(CGPoint)origin;
@end

// A spinner takes no clicks: they belong to the page below it.
@interface BKMacHostedSpinner : NSProgressIndicator
@property (nonatomic, assign) BOOL bkSpins;
@end
@implementation BKMacHostedSpinner
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
@end

@implementation BKMacHostedClipContainer
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) self.accessibilityElement = NO;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isAccessibilityElement { return NO; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSView *)hitTest:(NSPoint)point {
    if (self.hidden || self.alphaValue < 0.01) return nil;
    if (self.bkOccluders.count > 0) {
        for (NSValue *v in self.bkOccluders) {
            if (NSPointInRect(point, v.rectValue)) return nil;
        }
    }
    return [super hitTest:point];
}
- (void)dealloc { if (_bkMaskPath) CGPathRelease(_bkMaskPath); }
- (void)bkCutOut:(const BkTextOccluder *)occs count:(uint32_t)count origin:(CGPoint)origin {
    CGPathRef left = NULL;
    CGRect all = self.bounds;
    CGRect fade = CGRectZero;
    for (uint32_t i = 0; i < count; i++) {
        CGRect r = CGRectMake(occs[i].x - origin.x, occs[i].y - origin.y, occs[i].w, occs[i].h);
        if (!CGRectIntersectsRect(all, r)) continue;
        if (occs[i].radius_pt < 0.0f) {
            fade = CGRectMake(0.0, r.origin.y, fmin(1.0, -(CGFloat)occs[i].radius_pt), r.size.height);
            continue;
        }
        if (!left) left = CGPathCreateWithRect(all, NULL);
        CGFloat rad = fmax(0.0, fmin((CGFloat)occs[i].radius_pt, fmin(r.size.width, r.size.height) * 0.5));
        CGPathRef hole = CGPathCreateWithRoundedRect(r, rad, rad, NULL);
        CGPathRef rest = CGPathCreateCopyBySubtractingPath(left, hole, false);
        CGPathRelease(hole);
        CGPathRelease(left);
        left = rest;
    }
    BOOL same = left ? (_bkMaskPath && CGPathEqualToPath(left, _bkMaskPath)) : !_bkMaskPath;
    if (same && CGRectEqualToRect(fade, _bkFadeAt) && (fade.size.width <= 0.0 || CGRectEqualToRect(_bkFade.frame, all))) {
        if (left) CGPathRelease(left);
        return;
    }
    if (_bkMaskPath) CGPathRelease(_bkMaskPath);
    _bkMaskPath = left;
    _bkFadeAt = fade;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.mask = nil;
    _bkFade.mask = nil;
    if (left) {
        if (!_bkMask) _bkMask = [CAShapeLayer layer];
        _bkMask.path = left;
    }
    if (fade.size.width > 0.0) {
        if (!_bkFade) _bkFade = [CAGradientLayer layer];
        CGFloat h = fmax(1.0, all.size.height);
        _bkFade.frame = all;
        // Points outside the layer are fine: the stops beyond them hold.
        _bkFade.startPoint = CGPointMake(0.5, fade.origin.y / h);
        _bkFade.endPoint = CGPointMake(0.5, CGRectGetMaxY(fade) / h);
        _bkFade.colors = @[ (id)[NSColor colorWithWhite:0.0 alpha:1.0 - fade.size.width].CGColor, (id)NSColor.blackColor.CGColor ];
        if (left) _bkFade.mask = _bkMask;
        self.layer.mask = _bkFade;
    } else if (left) {
        self.layer.mask = _bkMask;
    }
    [CATransaction commit];
}
@end

@implementation BKMacControlHostView
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) self.accessibilityElement = NO;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isAccessibilityElement { return NO; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSView *)hitTest:(NSPoint)point {
    NSPoint local = [self convertPoint:point fromView:self.superview];
    NSArray<NSView *> *subs = self.subviews;
    for (NSInteger i = (NSInteger)subs.count - 1; i >= 0; i--) {
        NSView *hit = [subs[(NSUInteger)i] hitTest:local];
        if (hit) return hit;
    }
    return nil;
}
@end

@implementation BKMacTextHostView
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) self.accessibilityElement = NO;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isAccessibilityElement { return NO; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSView *)hitTest:(NSPoint)point {
    NSPoint local = [self convertPoint:point fromView:self.superview];
    NSArray<NSView *> *subs = self.subviews;
    for (NSInteger i = (NSInteger)subs.count - 1; i >= 0; i--) {
        NSView *hit = [subs[(NSUInteger)i] hitTest:local];
        if (hit) return hit;
    }
    return nil;
}
@end

@interface BKMacHostedSearchField : NSSearchField
@property (nonatomic, copy) void (^bkOnFocus)(void);
@end

@implementation BKMacHostedSearchField
- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok && self.bkOnFocus) self.bkOnFocus();
    return ok;
}
@end

@interface BKMacHostedTextField : NSTextField
@property (nonatomic, copy) void (^bkOnFocus)(void);
@end

@implementation BKMacHostedTextField
- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok && self.bkOnFocus) self.bkOnFocus();
    return ok;
}
@end

@interface BKMacHostedSecureField : NSSecureTextField
@property (nonatomic, copy) void (^bkOnFocus)(void);
@end

@implementation BKMacHostedSecureField
- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok && self.bkOnFocus) self.bkOnFocus();
    return ok;
}
@end

@interface BKMacHostedTextView : NSTextView
@property (nonatomic, copy) void (^bkOnFocus)(void);
@end

@implementation BKMacHostedTextView
- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok && self.bkOnFocus) self.bkOnFocus();
    return ok;
}
// A field's editor keeps what an input method was still composing when the focus goes. So does a text area.
- (BOOL)resignFirstResponder {
    if (self.hasMarkedText) {
        [self.inputContext discardMarkedText];
        [self unmarkText];
    }
    return [super resignFirstResponder];
}
@end

/// Holds a text area. A plain NSScrollView keeps the wheel for itself also when its text fits, and the page would be stuck.
@interface BKMacTextAreaScrollView : NSScrollView
@end

@implementation BKMacTextAreaScrollView
- (void)scrollWheel:(NSEvent *)event {
    if (NSHeight(self.documentView.frame) <= NSHeight(self.contentView.frame)) [self.nextResponder scrollWheel:event];
    else [super scrollWheel:event];
}
@end

@interface BKMacHostedPopUpButton : NSPopUpButton
@property (nonatomic, assign) BOOL bkHasBuiltInMenu;
@property (nonatomic, assign) BOOL bkFormStyle;
@property (nonatomic, assign) BOOL bkIsLight;
@property (nonatomic, strong) NSColor *bkTint;
@property (nonatomic, copy) void (^bkSynthClickHandler)(void);
@end

@implementation BKMacHostedPopUpButton
- (void)drawRect:(NSRect)dirtyRect {
    if (self.bkFormStyle) {
        // Exact SwiftUI macOS 27 grouped-form pop-up geometry:
        // 20pt circular grey pill centered 13pt from right edge, title ending 12pt before the circle.
        NSRect b = self.bounds;
        CGFloat d = 20.0;
        CGFloat cx = b.size.width - 13.0;
        NSRect pill = NSMakeRect(round(cx - d * 0.5), round((b.size.height - d) * 0.5), d, d);
        BOOL pressed = self.isHighlighted;
        NSColor *fill = self.bkIsLight
            ? [NSColor colorWithWhite:0.0 alpha:(pressed ? 0.14 : 0.075)]
            : [NSColor colorWithWhite:1.0 alpha:(pressed ? 0.18 : 0.09)];
        // SwiftUI's .tint colours the title and the circle too, while the window is active
        NSColor *tint = (self.enabled && self.window.isKeyWindow) ? self.bkTint : nil;
        if (tint) fill = [[tint blendedColorWithFraction:0.12 ofColor:[NSColor whiteColor]] colorWithAlphaComponent:(pressed ? 0.34 : 0.23)];
        NSColor *ink = tint ?: (self.enabled ? [NSColor labelColor] : [NSColor disabledControlTextColor]);
        [fill setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:d * 0.5 yRadius:d * 0.5] fill];

        NSImage *chev = [NSImage imageWithSystemSymbolName:@"chevron.up.chevron.down" accessibilityDescription:nil];
        if (chev) {
            if (@available(macOS 12.0, *)) {
                NSImageSymbolConfiguration *sc = [NSImageSymbolConfiguration configurationWithPointSize:10.5 weight:NSFontWeightSemibold];
                NSImage *c2 = [chev imageWithSymbolConfiguration:sc];
                if (c2) chev = c2;
            }
            NSSize isz = chev.size;
            NSRect ir = NSMakeRect(round(NSMidX(pill) - isz.width * 0.5),
                                   floor(NSMidY(pill) - isz.height * 0.5),
                                   isz.width, isz.height);
            NSImage *tinted = [chev copy];
            [tinted lockFocus];
            [ink set];
            NSRectFillUsingOperation(NSMakeRect(0, 0, isz.width, isz.height), NSCompositingOperationSourceIn);
            [tinted unlockFocus];
            [tinted drawInRect:ir fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0 respectFlipped:YES hints:nil];
        }

        NSString *title = self.titleOfSelectedItem ?: @"";
        if (title.length > 0) {
            NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
            ps.alignment = NSTextAlignmentRight;
            ps.lineBreakMode = NSLineBreakByTruncatingTail;
            NSDictionary *attrs = @{
                NSFontAttributeName: [NSFont systemFontOfSize:13.0 weight:NSFontWeightRegular],
                NSForegroundColorAttributeName: ink,
                NSParagraphStyleAttributeName: ps,
            };
            CGFloat textRight = pill.origin.x - 12.0;
            if (textRight > 4.0) {
                NSSize tsz = [title sizeWithAttributes:attrs];
                NSRect tr = NSMakeRect(2.0, round((b.size.height - tsz.height) * 0.5), textRight - 2.0, ceil(tsz.height));
                [title drawInRect:tr withAttributes:attrs];
            }
        }
        return;
    }
    [super drawRect:dirtyRect];
}
- (void)mouseDown:(NSEvent *)event {
    if (!self.bkHasBuiltInMenu && self.bkSynthClickHandler) {
        if (!self.enabled) return;
        self.bkSynthClickHandler();
        return;
    }
    [super mouseDown:event];
}
@end

/// The symbol of a button in a form's row of buttons. In front of a title it stands where SwiftUI's `Label` puts it: in a
/// column of its own, 25 pt wide with the space after it.
static void bk_set_row_button_image(NSButton *btn, NSString *sym, BOOL beforeTitle) {
    NSImage *img = sym.length > 0 ? [NSImage imageWithSystemSymbolName:sym accessibilityDescription:nil] : nil;
    btn.image = nil;
    btn.imagePosition = !img ? NSNoImage : beforeTitle ? NSImageLeading : NSImageOnly;
    if (img && beforeTitle) {
        NSSize sz = img.size;
        NSImage *wide = [NSImage imageWithSize:NSMakeSize(24.0, sz.height) flipped:NO drawingHandler:^BOOL(NSRect r) {
            [img drawInRect:NSMakeRect(NSMinX(r) + round((15.0 - sz.width) * 0.5), NSMinY(r), sz.width, sz.height)];
            return YES;
        }];
        wide.template = YES;
        img = wide;
        btn.imageHugsTitle = YES;
    }
    btn.image = img;
}

void bk_row_button_size(const uint8_t *label, size_t label_len, const uint8_t *symbol, size_t symbol_len, uint32_t prominent,
                        float *out_w, float *out_h) {
    (void)prominent;
    static NSButton *btn = nil;
    static NSMutableDictionary<NSString *, NSValue *> *known = nil;
    @autoreleasepool {
        NSString *title = [[NSString alloc] initWithBytes:label length:label_len encoding:NSUTF8StringEncoding] ?: @"";
        NSString *sym = [[NSString alloc] initWithBytes:symbol length:symbol_len encoding:NSUTF8StringEncoding] ?: @"";
        NSString *key = [NSString stringWithFormat:@"%@\t%@", title, sym];
        NSValue *v = known[key];
        if (!v) {
            if (!btn) {
                btn = [NSButton buttonWithTitle:@"" target:nil action:NULL];
                known = [NSMutableDictionary dictionary];
            }
            btn.title = title;
            bk_set_row_button_image(btn, sym, title.length > 0);
            v = [NSValue valueWithSize:btn.intrinsicContentSize];
            if (known.count > 500) [known removeAllObjects];
            known[key] = v;
        }
        *out_w = (float)ceil(v.sizeValue.width);
        *out_h = (float)v.sizeValue.height;
    }
}

/// An AppKit view placed over the page: a control or a text field.
@interface BKMacHostedEntry : NSObject
@property (nonatomic, strong) BKMacHostedClipContainer *clipView;
@property (nonatomic, assign) CGRect lastRect;
- (uint32_t)hostedId;
- (NSView *)view;    // what VoiceOver sees, nil for a plain glass group
- (NSView *)keyView; // what gets the focus
@end

@implementation BKMacHostedEntry
- (uint32_t)hostedId { return 0u; }
- (NSView *)view { return nil; }
- (NSView *)keyView { return self.view; }
@end

// Continuous NSSlider actions need not include a final mouse-up action.
@interface BKMacFormSlider : NSSlider
@property (nonatomic) BOOL trackingMouse;
@end

@implementation BKMacFormSlider
- (void)mouseDown:(NSEvent *)event {
    self.trackingMouse = YES;
    [super mouseDown:event];
    self.trackingMouse = NO;
    [self sendAction:self.action to:self.target];
}
@end

@interface BKMacHostedControlEntry : BKMacHostedEntry
@property (nonatomic, assign) uint32_t controlId;
@property (nonatomic, assign) uint32_t kind;
@property (nonatomic, assign) uint32_t flags;
@property (nonatomic, strong) NSView *containerView; // control itself, or NSGlassEffectView wrapping it
@property (nonatomic, strong) NSControl *control;    // nil for GLASS_GROUP and SPINNER
@property (nonatomic, assign) CGRect lastClip;
@property (nonatomic, assign) double liveValue;
@property (nonatomic, assign) double minVal;
@property (nonatomic, assign) double maxVal;
@property (nonatomic, assign) double prevStepperVal;
@property (nonatomic, copy) NSString *lastItems;
@property (nonatomic, assign) CGFloat buttonSymbolSize;
@property (nonatomic, copy) NSString *lastLabel;
@property (nonatomic, copy) NSArray *switchTint; // what the switch's filter was made for
@property (nonatomic, assign) BOOL dirtyChanged;
@property (nonatomic, assign) BOOL queuedChange;
@property (nonatomic, assign) BOOL isTracking;
@property (nonatomic, assign) double suppressSyncUntil;
@property (nonatomic, assign) BOOL usedThisFrame;
@end

@implementation BKMacHostedControlEntry
- (uint32_t)hostedId { return self.controlId; }
- (NSView *)view { return (_kind == BK_NCTL_KIND_SPINNER) ? _containerView : _control; }
@end

static CGFloat bk_srgb_to_linear(CGFloat v) {
    return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4);
}

/// Colours a switch with the app's tint. NSSwitch is the one control without a colour property: it always draws the accent
/// colour, so a filter turns that colour into the tint and leaves the other colours (knob, off state, inactive window) alone.
static void bk_tint_switch(BKMacHostedControlEntry *entry, NSColor *tint) {
    NSView *box = entry.clipView;
    if (!tint) {
        if (entry.switchTint) box.contentFilters = @[];
        entry.switchTint = nil;
        return;
    }
    __block NSColor *accent = nil;
    NSAppearance *look = entry.control.effectiveAppearance;
    [look performAsCurrentDrawingAppearance:^{
        accent = [[NSColor controlAccentColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    }];
    tint = [tint colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    // The filter gets the accent as the window's display can show it, not as it was asked for
    accent = [[accent colorUsingColorSpace:box.window.colorSpace ?: NSColorSpace.sRGBColorSpace] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (!accent || !tint) return;
    CGFloat a[3] = { accent.redComponent, accent.greenComponent, accent.blueComponent };
    BOOL grey = MAX(MAX(a[0], a[1]), a[2]) - MIN(MIN(a[0], a[1]), a[2]) < 0.05;  // Graphite
    BOOL coloured = !grey || (((NSSwitch *)entry.control).state == NSControlStateValueOn && box.window.isKeyWindow);
    NSArray *key = @[accent, tint, look.name, @(coloured)];
    if ([entry.switchTint isEqualToArray:key]) return;
    entry.switchTint = key;
    if (!coloured) { box.contentFilters = @[]; return; }  // the switch draws only greys now, and a grey accent's filter would tint them

    CGFloat t[3] = { tint.redComponent, tint.greenComponent, tint.blueComponent };
    // A pale tint would hide the white knob: Apple's switch takes it no lighter than 0.7 (HSL), in the same hue
    CGFloat light = (MAX(MAX(t[0], t[1]), t[2]) + MIN(MIN(t[0], t[1]), t[2])) * 0.5;
    for (int i = 0; i < 3 && light > 0.7; i++) t[i] = 0.7 + (light < 0.999 ? (t[i] - light) * 0.3 / (1.0 - light) : 0.0);
    // On a dark page the switch lays a little white over its track
    BOOL dark = [[look bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
    for (int i = 0; i < 3 && dark; i++) { a[i] = a[i] * 0.98 + 0.02; t[i] = t[i] * 0.98 + 0.02; }

    CIFilter *f = nil;
    if (grey) {
        // Each channel runs black - tint - white where the grey ran black - accent - white
        float curve[256][3];
        for (int n = 0; n < 256; n++) for (int i = 0; i < 3; i++) {
            CGFloat v = n / 255.0;
            curve[n][i] = (float)(v < a[i] ? t[i] * v / a[i] : 1.0 - (1.0 - t[i]) * (1.0 - v) / MAX(1.0 - a[i], 0.001));
        }
        f = [CIFilter filterWithName:@"CIColorCurves"];
        [f setValue:[NSData dataWithBytes:curve length:sizeof(curve)] forKey:@"inputCurvesData"];
        [f setValue:[CIVector vectorWithX:0.0 Y:1.0] forKey:@"inputCurvesDomain"];
        [f setValue:(__bridge id)NSColorSpace.sRGBColorSpace.CGColorSpace forKey:@"inputColorSpace"];
    } else {
        // In linear light, as Core Image works: out = in + (tint - accent) * k, where k is 0 for a grey and 1 for the accent
        CGFloat mean = 0.0, sum = 0.0, k[3];
        for (int i = 0; i < 3; i++) { a[i] = bk_srgb_to_linear(a[i]); t[i] = bk_srgb_to_linear(t[i]); mean += a[i] / 3.0; }
        for (int i = 0; i < 3; i++) { k[i] = a[i] - mean; sum += k[i] * k[i]; }
        f = [CIFilter filterWithName:@"CIColorMatrix"];
        NSString *rows[3] = { @"inputRVector", @"inputGVector", @"inputBVector" };
        for (int i = 0; i < 3; i++) {
            CGFloat d = (t[i] - a[i]) / sum;
            [f setValue:[CIVector vectorWithX:d * k[0] + (i == 0) Y:d * k[1] + (i == 1) Z:d * k[2] + (i == 2) W:0.0] forKey:rows[i]];
        }
    }
    box.layerUsesCoreImageFilters = YES;
    box.contentFilters = @[f];
}

static uint32_t g_bkMacTextEditRev = 1u;
static uint32_t bk_next_text_rev(void) {
    uint32_t r = (++g_bkMacTextEditRev) & BK_NTF_POLL_REV_MASK;
    if (r == 0u) r = (++g_bkMacTextEditRev) & BK_NTF_POLL_REV_MASK;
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

static void bk_set_mac_field_preserving_caret(NSTextField *field, NSText *editor, NSString *newText) {
    NSString *oldStr = (editor && editor.string) ? editor.string : (field.stringValue ?: @"");
    NSString *dst = newText ?: @"";
    NSInteger oldLen = (NSInteger)oldStr.length;
    NSInteger newLen = (NSInteger)dst.length;
    NSRange oldSel = editor ? editor.selectedRange : NSMakeRange(NSNotFound, 0);
    if (![field.stringValue isEqualToString:dst]) {
        field.stringValue = dst;
    }
    if (editor && ![editor.string isEqualToString:dst]) {
        editor.string = dst;
    }
    if (editor && oldSel.location != NSNotFound) {
        NSInteger endOff = (NSInteger)(oldSel.location + oldSel.length) + (newLen - oldLen);
        if (endOff < 0) endOff = 0;
        if (endOff > newLen) endOff = newLen;
        editor.selectedRange = NSMakeRange((NSUInteger)endOff, 0);
    }
}

/// What the text of a view is typed into. All fields of a window share one editor, which a field has only while it is edited.
static NSText *bk_editor_of(NSView *v) {
    if ([v isKindOfClass:[NSTextView class]]) return (NSTextView *)v;
    return [v isKindOfClass:[NSTextField class]] ? ((NSTextField *)v).currentEditor : nil;
}

@interface BKMacHostedTextEntry : BKMacHostedEntry
@property (nonatomic, assign) uint32_t fieldId;
@property (nonatomic, assign) BOOL isSearch;
@property (nonatomic, assign) uint32_t kind; // the BK_NTF_ flags that ask for another AppKit class
@property (nonatomic, strong) NSTextField *field;   // nil for a multi-line entry
@property (nonatomic, strong) NSTextView *textView; // nil for a single-line entry
@property (nonatomic, strong) NSUndoManager *typing; // undo steps of the text view; a field has its own
@property (nonatomic, strong) NSView *view;         // what is placed: the field, or the scroll view around the text view
@property (nonatomic, assign) CGRect lastClip;
@property (nonatomic, copy) NSString *liveText;
@property (nonatomic, copy) NSString *lastEmittedText;
@property (nonatomic, copy) NSString *lastNativeText;
@property (nonatomic, copy) NSString *lastPlaceholder;
@property (nonatomic, assign) uint32_t nativeRev;
@property (nonatomic, assign) BOOL dirtyChanged;
@property (nonatomic, assign) BOOL dirtySubmitted;
@property (nonatomic, assign) BOOL isFocused;
@property (nonatomic, assign) BOOL suppressing;
@property (nonatomic, assign) BOOL usedThisFrame;
- (NSString *)currentText;
@end

@implementation BKMacHostedTextEntry
@synthesize view = _view;
- (uint32_t)hostedId { return self.fieldId; }
- (NSString *)currentText { return (self.textView ? self.textView.string : self.field.stringValue) ?: @""; }
- (NSView *)keyView { return self.textView ?: self.field; }
@end

@interface BKMacPopoverEntry : NSObject
@property (nonatomic, assign) uint32_t popoverId;
@property (nonatomic, strong) NSPopover *popover;
@property (nonatomic, strong) NSViewController *vc;
@property (nonatomic, strong) BKCanvasView *subCanvas;
@property (nonatomic, assign) BOOL dismissed;
@property (nonatomic, assign) CGSize lastSize;
@end

@implementation BKMacPopoverEntry
@end

/// Escape and Cmd+. come here. They are easy to hit by mistake, so unlike Cancel they only ask to leave.
@interface BKMacSheetWindow : NSWindow
@property (nonatomic, copy) void (^bkOnEscape)(void);
@property (nonatomic, weak) BKCanvasView *bkCanvas;
@end

@implementation BKMacSheetWindow
- (void)sendEvent:(NSEvent *)event {
    if (bk_is_tab(event)) [self.bkCanvas linkKeyViews];
    [super sendEvent:event];
    if (bk_is_tab(event)) [self.bkCanvas revealControlWithKeys];
}
- (void)selectKeyViewPrecedingView:(NSView *)view {
    NSView *before = [self.bkCanvas keyViewBefore:view];
    if (before) [self makeFirstResponder:before];
    else [super selectKeyViewPrecedingView:view];
}
- (void)cancelOperation:(id)sender { (void)sender; if (self.bkOnEscape) self.bkOnEscape(); }
@end

@interface BKSheetShadowView : NSView
@end

@implementation BKSheetShadowView
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    static const CGFloat alphas[] = {0.012, 0.04, 0.086};
    for (int i = 0; i < 3; i++) {
        [[NSColor colorWithWhite:0.0 alpha:alphas[i]] setFill];
        NSRectFillUsingOperation(NSMakeRect(0, i, self.bounds.size.width, 1.0), NSCompositingOperationSourceOver);
    }
}
@end

/// A real AppKit sheet: title, a Metal sub-surface for the form, and Cancel and confirm in the bottom right corner.
@interface BKMacHostedSheet : NSObject
@property (nonatomic, assign) uint32_t sheetId;
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) BKCanvasView *subCanvas;
@property (nonatomic, strong) NSTextField *title;
@property (nonatomic, strong) NSButton *cancel;
@property (nonatomic, strong) NSButton *confirm;
@property (nonatomic, assign) CGFloat buttonLayoutWidth;
@property (nonatomic, assign) BOOL drawn;
@property (nonatomic, assign) BOOL begun;
@property (nonatomic, assign) BOOL queueActions;
@property (nonatomic, assign) uint32_t pressed; // BK_SURFACE_CONFIRMED, _CANCELLED or _DISMISS_ATTEMPT until the app asks
@end

@implementation BKMacHostedSheet
- (void)onConfirm:(id)sender { (void)sender; [self press:BK_SURFACE_CONFIRMED]; }
- (void)onCancel:(id)sender { (void)sender; [self press:BK_SURFACE_CANCELLED]; }
- (void)press:(uint32_t)flag {
    if (self.queueActions) {
        // Stay in order with the field submission or control edit before
        // this action, even when the app leaves the sheet open.
        BkWindowSlot *slot = bk_slot_get(self.subCanvas.bkHandle);
        if (!slot) return;
        BkEvent event = {.kind = BK_EV_SHEET_ACTION, .a = self.sheetId, .b = flag,
                         .d = self.subCanvas.bkSurfaceId, .timestamp_s = CACurrentMediaTime()};
        bk_slot_push_event(slot, event);
    } else {
        self.pressed |= flag;
    }
    [self.subCanvas requestDisplayLinkWake:YES];
}
@end

@interface BKMacHostedToolbarManager : NSObject <NSToolbarDelegate, NSSearchFieldDelegate, NSToolbarItemValidation>
- (instancetype)initWithHandle:(uint64_t)handle canvas:(BKCanvasView *)canvas;
- (void)syncToolbar:(const BkMacToolbarConfig *)cfg
              items:(const BkMacToolbarItem *)items itemCount:(size_t)itemCount
          menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
            strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
- (void)getLayout:(BkMacToolbarLayout *)outLayout;
- (uint32_t)pollItem:(uint32_t)itemId outValue:(double *)outValue;
- (uint32_t)pollSearch:(uint32_t)itemId outFlags:(uint32_t *)outFlags outBuf:(uint8_t *)outBuf cap:(size_t)cap;
- (void)setSearchFocus:(uint32_t)itemId focused:(BOOL)focused;
- (NSSearchField *)searchField;
- (void)refreshTrackingSeparators;
- (void)refreshInspectorTrackingSeparator;
- (void)shutdown;
@end

@interface BKMacHostedSplitManager : NSObject
@property (nonatomic, readonly) BOOL active;
@property (nonatomic, readonly) NSSplitView *splitView;
@property (nonatomic, readonly) BOOL hasSidebar;
@property (nonatomic, readonly) BOOL hasInspector;
@property (nonatomic, readonly) NSInteger sidebarDividerIndex;
@property (nonatomic, readonly) NSInteger inspectorDividerIndex;
@property (nonatomic, readonly) NSView *sidebarContainerView;
@property (nonatomic, readonly) BOOL sidebarCollapsed;
- (instancetype)initWithHandle:(uint64_t)handle canvas:(BKCanvasView *)canvas;
- (void)syncSplit:(const BkMacSplitConfig *)cfg strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
- (void)readLayout:(BkMacSplitLayout *)outLayout;
- (void)toggleSidebar;
- (void)toggleInspector;
- (void)setOpenSidebar:(int32_t)sidebarOpen inspector:(int32_t)inspectorOpen animated:(BOOL)animated;
- (BOOL)isPointOnDivider:(NSPoint)localPt;
- (BOOL)covered;
- (BOOL)isAnimating;
- (BOOL)movedLately;
- (BOOL)panesMovedSinceRead;
- (void)paneDidLayout;
- (void)slide:(void (^)(void))start;
- (void)shutdown;
@end

@interface BKMacHostedSidebarManager : NSObject <NSOutlineViewDataSource, NSOutlineViewDelegate>
@property (nonatomic, readonly) BOOL active;
@property (nonatomic, readonly) NSOutlineView *outlineView;
- (instancetype)initWithHandle:(uint64_t)handle canvas:(BKCanvasView *)canvas;
- (void)syncSidebar:(const BkMacSidebarConfig *)cfg
              items:(const BkMacSidebarItem *)items itemCount:(size_t)itemCount
          menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
            strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
- (void)poll:(BkMacSidebarPoll *)outPoll;
- (BOOL)isPointInSidebarOutline:(NSPoint)localPt;
- (void)reattachToSplitManager;
- (void)takeKeys;
- (void)shutdown;
@end

static NSComparisonResult bk_compare_mac_clip_views(__kindof NSView *a, __kindof NSView *b, void *ctx) {
    (void)ctx;
    int32_t za = [a isKindOfClass:[BKMacHostedClipContainer class]] ? ((BKMacHostedClipContainer *)a).bkZIndex : 0;
    int32_t zb = [b isKindOfClass:[BKMacHostedClipContainer class]] ? ((BKMacHostedClipContainer *)b).bkZIndex : 0;
    if (za < zb) return NSOrderedAscending;
    if (za > zb) return NSOrderedDescending;
    return NSOrderedSame;
}

/// Lies over the page and keeps its clicks. A view that ignores a click hands it to the canvas, which would press what is
/// behind. Scrolling still goes on to the page.
@interface BKMacOverPageView : NSView
@end

@implementation BKMacOverPageView
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)mouseDragged:(NSEvent *)event { (void)event; }
- (void)mouseUp:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)rightMouseDragged:(NSEvent *)event { (void)event; }
- (void)rightMouseUp:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDragged:(NSEvent *)event { (void)event; }
- (void)otherMouseUp:(NSEvent *)event { (void)event; }
@end

@interface BKMacAccessoryBarView : BKMacOverPageView
@property (nonatomic, assign) uint64_t bkHandle;
- (instancetype)initWithHandle:(uint64_t)handle;
- (void)syncConfig:(const BkMacAccessoryConfig *)cfg
           strings:(const uint8_t *)strings
        stringsLen:(size_t)stringsLen
      canvasBounds:(NSRect)canvasBounds;
- (void)repositionInCanvasBounds:(NSRect)canvasBounds;
@end

@interface BKMacCoverHeaderView : BKMacOverPageView
@property (nonatomic, assign) uint64_t bkHandle;
- (instancetype)initWithHandle:(uint64_t)handle;
- (void)syncTitle:(NSString *)title lightMode:(BOOL)lightMode canvasBounds:(NSRect)canvasBounds;
- (void)repositionInCanvasBounds:(NSRect)canvasBounds;
@end
