// ----------------------------------------------------------------------------
// Real AppKit Hosted Liquid Glass Player Bar (#7, #8) & Modal Cover Header (Blocker 3, #12)
// ----------------------------------------------------------------------------

#include "../bloodkit_ui_tokens.h"

static BOOL bk_is_dark(NSAppearance *a);

/// How far the bar's song has played: a line. With `onSeek` it can be dragged like a slider, and has a knob while the pointer
/// is on it. What the app says is not shown while somebody drags.
@interface BKMacBarProgressView : NSView
@property (nonatomic, assign) CGFloat fraction;
@property (nonatomic, strong) NSColor *tint;
@property (nonatomic, readonly) BOOL dragging;
@property (nonatomic, copy) void (^onSeek)(CGFloat fraction, BOOL done);
/// Pairs from 0 to 1: a stretch that is skipped, drawn thin, or a gap where both are the same.
@property (nonatomic, copy) NSArray<NSNumber *> *marks;
/// The times, for VoiceOver.
@property (nonatomic, copy) NSString *said;
@end

@implementation BKMacBarProgressView {
    CALayer *_track;
    CALayer *_fill;
    CAShapeLayer *_cut;
    CAShapeLayer *_skips;
    CALayer *_knob;
    NSTrackingArea *_hover;
    BOOL _under;
    BOOL _told;    // the app has heard of this drag
    CGFloat _grab; // from the pointer to the middle of the knob it took hold of
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.wantsLayer = YES;
        _track = [CALayer layer];
        _track.masksToBounds = YES;
        _fill = [CALayer layer];
        [_track addSublayer:_fill];
        [self.layer addSublayer:_track];
        _skips = [CAShapeLayer layer];
        [self.layer addSublayer:_skips];
        _knob = [CALayer layer];
        _knob.hidden = YES;
        [self.layer addSublayer:_knob];
        self.accessibilityElement = YES;
        self.accessibilityRole = NSAccessibilityProgressIndicatorRole;
        self.accessibilityLabel = @"Progress";
        self.accessibilityMinValue = @0;
        self.accessibilityMaxValue = @1;
    }
    return self;
}

- (BOOL)wantsUpdateLayer { return YES; }

// Runs with the view's own appearance, so the colours follow light and dark.
- (void)updateLayer {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _track.backgroundColor = [NSColor.labelColor colorWithAlphaComponent:0.14].CGColor;
    _fill.backgroundColor = (_tint ?: [NSColor.labelColor colorWithAlphaComponent:0.78]).CGColor;
    _skips.fillColor = [NSColor.systemOrangeColor colorWithAlphaComponent:0.9].CGColor;
    _knob.backgroundColor = NSColor.labelColor.CGColor;
    [CATransaction commit];
}

/// The line stands in the middle of the view, which is taller, so that it is easy to hit.
- (void)placeLine:(BOOL)animated {
    CGFloat w = self.bounds.size.width, h = _dragging ? 5.0 : 4.0;
    [CATransaction begin];
    if (animated && !bk_reduce_motion_enabled()) [CATransaction setAnimationDuration:0.15];
    else [CATransaction setDisableActions:YES];
    _track.frame = CGRectMake(0.0, (self.bounds.size.height - h) * 0.5, w, h);
    _track.cornerRadius = h * 0.5;
    _fill.cornerRadius = h * 0.5;
    _fill.frame = CGRectMake(0.0, 0.0, w * _fraction, h);
    CGFloat knob = h * 2.0 + 1.0;
    _knob.hidden = !_onSeek || !(_under || _dragging);
    _knob.frame = CGRectMake(w * _fraction - knob * 0.5, (self.bounds.size.height - knob) * 0.5, knob, knob);
    _knob.cornerRadius = knob * 0.5;
    [self cutLine:w height:h];
    [CATransaction commit];
}

/// Leaves the skipped stretches and the gaps out of the line, and draws the skipped ones thin. A gap too close to another is
/// left out, so that a book with a hundred chapters is still a line.
- (void)cutLine:(CGFloat)w height:(CGFloat)h {
    if (_marks.count < 2 || w < 20.0) {
        _track.mask = nil;
        _skips.path = nil;
        return;
    }
    if (!_cut) _cut = [CAShapeLayer layer];
    CGMutablePathRef line = CGPathCreateMutable(), thin = CGPathCreateMutable();
    CGFloat y = _track.frame.origin.y, from = 0.0;
    void (^part)(CGMutablePathRef, CGFloat, CGFloat, CGFloat, CGFloat) = ^(CGMutablePathRef path, CGFloat a, CGFloat b, CGFloat at, CGFloat thick) {
        CGFloat r = fmin(thick, b - a) * 0.5;
        if (r > 0.0) CGPathAddRoundedRect(path, NULL, CGRectMake(a, at, b - a, thick), r, fmin(r, thick * 0.5));
    };
    for (NSUInteger i = 0; i + 1 < _marks.count; i += 2) {
        CGFloat a = _marks[i].doubleValue * w, b = _marks[i + 1].doubleValue * w;
        BOOL gap = b <= a;
        if (gap ? (a - from < 8.0 || w - a < 8.0) : b <= from) continue;
        if (!gap) { a = fmax(fmin(a, w - 5.0), from); b = fmin(fmax(b, a + 5.0), w); }
        if (a - from >= 2.0) part(line, from, a - 1.0, 0.0, h);
        if (!gap) part(thin, a, b - 1.0, y + (h - 2.0) * 0.5, 2.0);
        from = gap ? a + 1.0 : b + 1.0;
    }
    if (w - from >= 2.0) part(line, from, w, 0.0, h);
    _cut.path = line;
    _skips.path = thin;
    _track.mask = _cut;
    CGPathRelease(line);
    CGPathRelease(thin);
}

- (void)setMarks:(NSArray<NSNumber *> *)marks {
    if (_marks == marks || [_marks isEqualToArray:marks]) return;
    _marks = [marks copy];
    [self placeLine:NO];
}

- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    [self placeLine:NO];
}

- (void)setFraction:(CGFloat)fraction {
    if (fraction == _fraction) return;
    _fraction = fraction;
    [self placeLine:NO]; // moves with every tick of a clock, so no more than a layer
}

- (void)setTint:(NSColor *)tint {
    _tint = tint;
    self.needsDisplay = YES;
}

- (void)setOnSeek:(void (^)(CGFloat, BOOL))onSeek {
    BOOL had = _onSeek != nil;
    if (!onSeek) [self letGo];
    _onSeek = [onSeek copy];
    if (had == (onSeek != nil)) return;
    self.accessibilityRole = onSeek ? NSAccessibilitySliderRole : NSAccessibilityProgressIndicatorRole;
    [self updateTrackingAreas];
    [self placeLine:NO];
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_hover) [self removeTrackingArea:_hover];
    _hover = _onSeek ? [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil] : nil;
    if (_hover) [self addTrackingArea:_hover];
    else _under = NO;
}

- (void)mouseEntered:(NSEvent *)event { (void)event; _under = YES; [self placeLine:YES]; }
- (void)mouseExited:(NSEvent *)event { (void)event; _under = NO; [self placeLine:YES]; }

- (void)seekTo:(CGFloat)fraction done:(BOOL)done {
    fraction = fmin(fmax(fraction, 0.0), 1.0);
    if (!done && fraction == _fraction) return;
    self.fraction = fraction;
    _told = !done;
    if (_onSeek) _onSeek(fraction, done);
}
- (CGFloat)fractionOfEvent:(NSEvent *)event {
    return ([self convertPoint:event.locationInWindow fromView:nil].x + _grab) / fmax(self.bounds.size.width, 1.0);
}
/// The drag ends without a mouse-up, as its line goes away. An app that heard of it hears of its end too.
- (void)letGo {
    if (!_dragging) return;
    _dragging = NO;
    if (_told) [self seekTo:_fraction done:YES];
}

- (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)mouseDown:(NSEvent *)event {
    if (!_onSeek) return;
    // On the knob the pointer takes hold of it where it is. Anywhere else the knob comes to the pointer.
    CGFloat off = self.bounds.size.width * _fraction - [self convertPoint:event.locationInWindow fromView:nil].x;
    _grab = fabs(off) <= 6.0 ? off : 0.0;
    _told = NO;
    _dragging = YES;
    [self placeLine:YES];
    if (_grab == 0.0) [self seekTo:[self fractionOfEvent:event] done:NO];
}
- (void)mouseDragged:(NSEvent *)event {
    if (_dragging) [self seekTo:[self fractionOfEvent:event] done:NO];
}
- (void)mouseUp:(NSEvent *)event {
    if (!_dragging) return;
    CGFloat at = [self fractionOfEvent:event];
    BOOL moved = _told || _grab == 0.0 || fabs(at - _fraction) * self.bounds.size.width > 0.5;
    _dragging = NO;
    if (moved) [self seekTo:at done:YES]; // a click on the knob alone asks for nothing
    [self placeLine:YES];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.window) return;
    [self letGo];
    _under = NO;
}

- (id)accessibilityValue { return @(_fraction); }
- (NSString *)accessibilityValueDescription {
    if (_said) return _said;
    return [NSNumberFormatter localizedStringFromNumber:@(_fraction) numberStyle:NSNumberFormatterPercentStyle];
}
- (void)setAccessibilityValue:(id)value {
    if (_onSeek && [value respondsToSelector:@selector(doubleValue)]) [self seekTo:[value doubleValue] done:YES];
}
- (BOOL)accessibilityPerformIncrement { if (!_onSeek) return NO; [self seekTo:_fraction + 0.05 done:YES]; return YES; }
- (BOOL)accessibilityPerformDecrement { if (!_onSeek) return NO; [self seekTo:_fraction - 0.05 done:YES]; return YES; }
- (BOOL)isAccessibilitySelectorAllowed:(SEL)selector {
    if (selector == @selector(setAccessibilityValue:) || selector == @selector(accessibilityPerformIncrement) || selector == @selector(accessibilityPerformDecrement)) return _onSeek != nil;
    return [super isAccessibilitySelectorAllowed:selector];
}
/// The line can be hit from further off than its view: down to the bar's rim, and up to where the title's letters begin.
- (NSView *)hitTest:(NSPoint)point {
    if (!_onSeek || self.hidden) return nil;
    NSRect r = NSInsetRect(self.frame, -4.0, 0.0);
    CGFloat over = 4.0, under = 11.0;
    if (!self.superview.flipped) r.origin.y -= under;
    else r.origin.y -= over;
    r.size.height += over + under;
    return NSPointInRect(point, r) ? self : nil;
}

@end

/// Puts a triangle that points to the right a little to the right of the middle, where it looks centred.
@interface BKMacBarButtonCell : NSButtonCell
@end

/// A button of the bar: a symbol, a few letters, or both, with a round of grey under the pointer that is darker, and a little
/// smaller, while it is pressed. It can have a menu.
@interface BKMacBarButton : NSButton
@property (nonatomic, assign) uint32_t press;
@property (nonatomic, copy) NSString *symbolName;
@property (nonatomic, copy) NSString *caption;
@property (nonatomic, assign) CGFloat symbolSize;
@property (nonatomic, assign) BOOL on;
@property (nonatomic, assign) BOOL quiet;
/// The menu's lines, each with its symbol, its name and the flags of BkNowPlayingOption.
@property (nonatomic, copy) NSArray<NSArray *> *lines;
- (void)redress;
@end

@implementation BKMacBarButtonCell
- (NSRect)imageRectForBounds:(NSRect)rect {
    NSRect r = [super imageRectForBounds:rect];
    BKMacBarButton *b = (BKMacBarButton *)self.controlView;
    if (![b isKindOfClass:BKMacBarButton.class] || b.caption.length) return r;
    BOOL points = [b.symbolName isEqualToString:@"play.fill"] || [b.symbolName isEqualToString:@"play"];
    return points ? NSOffsetRect(r, b.symbolSize / 11.0, 0.0) : r; // 2 pt for the bar's large one
}
@end

@implementation BKMacBarButton {
    NSTrackingArea *_hover;
    BOOL _under;
    BOOL _down;
}

+ (Class)cellClass { return BKMacBarButtonCell.class; }

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.wantsLayer = YES;
        self.bordered = NO;
        self.title = @"";
        self.buttonType = NSButtonTypeMomentaryPushIn;
        self.refusesFirstResponder = YES;
        self.imageHugsTitle = YES;
        self.layer.cornerRadius = BK_RADIUS_CTRL;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _symbolSize = 14.0;
    }
    return self;
}

- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    BOOL down = self.highlighted; // the button's own tracking takes it back while the pointer is off it
    self.layer.backgroundColor = down || _under ? [NSColor.labelColor colorWithAlphaComponent:down ? 0.16 : 0.08].CGColor : nil;
    if (down == _down) return;
    _down = down;
    [self sink:down];
}

/// Only what is shown: AppKit keeps a view's own transform, and sets it back with every new frame.
- (void)sink:(BOOL)down {
    CATransform3D is = self.layer.presentationLayer ? self.layer.presentationLayer.transform : CATransform3DIdentity;
    [self.layer removeAnimationForKey:@"bk.press"];
    if (bk_reduce_motion_enabled() || !self.window) return;
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height, k = 0.97;
    CATransform3D small = CATransform3DScale(CATransform3DMakeTranslation(w * (1.0 - k) * 0.5, h * (1.0 - k) * 0.5, 0.0), k, k, 1.0);
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"transform"];
    a.fromValue = [NSValue valueWithCATransform3D:is];
    a.toValue = [NSValue valueWithCATransform3D:down ? small : CATransform3DIdentity];
    a.duration = down ? 0.10 : 0.16;
    a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    a.fillMode = kCAFillModeForwards;
    a.removedOnCompletion = !down; // stays small for as long as it is held
    [self.layer addAnimation:a forKey:@"bk.press"];
}

- (void)redress {
    NSColor *ink = !_quiet ? NSColor.labelColor : _on ? NSColor.controlAccentColor : NSColor.secondaryLabelColor;
    NSImage *img = _symbolName.length ? [NSImage imageWithSystemSymbolName:_symbolName accessibilityDescription:nil] : nil;
    self.image = [img imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:_symbolSize weight:NSFontWeightRegular]];
    self.contentTintColor = ink;
    self.attributedTitle = [[NSAttributedString alloc] initWithString:_caption ?: @"" attributes:@{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:13.0 weight:NSFontWeightRegular], NSForegroundColorAttributeName: ink}];
    self.imagePosition = !_caption.length ? NSImageOnly : img ? NSImageLeading : NSNoImage;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_hover) [self removeTrackingArea:_hover];
    _hover = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_hover];
}
- (void)mouseEntered:(NSEvent *)event { [super mouseEntered:event]; _under = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { [super mouseExited:event]; _under = NO; self.needsDisplay = YES; }
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.window) return;
    _under = _down = NO;
    [self.layer removeAnimationForKey:@"bk.press"];
}

/// As wide as what it says. A number that ticks doesn't move the others: only its count of digits does.
- (CGFloat)room {
    if (!_caption.length) return 40.0;
    NSString *widest = [_caption stringByReplacingOccurrencesOfString:@"[0-9]" withString:@"0" options:NSRegularExpressionSearch range:NSMakeRange(0, _caption.length)];
    CGFloat w = [widest sizeWithAttributes:@{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:13.0 weight:NSFontWeightRegular]}].width;
    return fmax(40.0, ceil(w) + (_symbolName.length ? 38.0 : 24.0));
}

@end

@implementation BKMacAccessoryBarView {
    BKMacBarButton *_back;
    BKMacBarButton *_forward;
    NSMutableArray<BKMacBarButton *> *_items;
    NSTextField *_goneField;
    NSTextField *_leftField;
    NSView *_bgView;
    BKFlippedView *_innerView;
    NSButton *_openBtn;
    NSImageView *_artView;
    NSTextField *_titleField;
    NSTextField *_subtitleField;
    BKMacBarButton *_btn1;
    BKMacBarButton *_btn2;
    BKMacBarProgressView *_progress;

    float _lastContentX;
    float _lastContentW;
    float _bottomInset; // the page's status bar, which it stands above
    float _lastProgress;
    uint32_t _lastFlags;
    uint32_t _lastTintArgb;
    NSString *_lastTitle;
    NSString *_lastSubtitle;
    NSString *_lastArtwork;
    NSString *_lastPlaceholder;
    NSString *_lastBtn1Sym;
    NSString *_lastBtn1Lbl;
    NSString *_lastBtn2Sym;
    NSString *_lastBtn2Lbl;
    uint32_t _lastArtworkTex;
}

- (instancetype)initWithHandle:(uint64_t)handle {
    self = [super initWithFrame:NSMakeRect(0, 0, 320, 66)];
    if (self) {
        _bkHandle = handle;
        self.wantsLayer = YES;
        _lastProgress = -1.0f;

        // Real macOS 26 Liquid Glass / macOS 15 HUD within-window glass (zero opaque tint box! #8)
        Class glassCls = NSClassFromString(@"NSGlassEffectView");
        if (glassCls) {
            _bgView = [[glassCls alloc] initWithFrame:self.bounds];
            _bgView.wantsLayer = YES;
            @try {
                [_bgView setValue:@(0) forKey:@"style"];
                [_bgView setValue:@(33.0) forKey:@"cornerRadius"];
            } @catch (NSException *ex) { (void)ex; }
        } else {
            NSVisualEffectView *ve = [[NSVisualEffectView alloc] initWithFrame:self.bounds];
            ve.wantsLayer = YES;
            ve.blendingMode = NSVisualEffectBlendingModeWithinWindow;
            ve.material = NSVisualEffectMaterialHUDWindow;
            ve.state = NSVisualEffectStateFollowsWindowActiveState;
            ve.layer.cornerRadius = 33.0;
            ve.layer.cornerCurve = kCACornerCurveContinuous;
            ve.layer.masksToBounds = YES;
            _bgView = ve;
        }
        _bgView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [self addSubview:_bgView];

        _innerView = [[BKFlippedView alloc] initWithFrame:self.bounds];
        _innerView.wantsLayer = YES;
        _innerView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        if ([_bgView respondsToSelector:@selector(setContentView:)]) {
            [_bgView setValue:_innerView forKey:@"contentView"];
        } else {
            [_bgView addSubview:_innerView];
        }

        _openBtn = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 200, 54)];
        _openBtn.bordered = NO;
        _openBtn.title = @"";
        _openBtn.buttonType = NSButtonTypeMomentaryChange;
        _openBtn.target = self;
        _openBtn.action = @selector(onOpenTap:);
        _openBtn.refusesFirstResponder = YES;
        [_innerView addSubview:_openBtn];

        _artView = [[NSImageView alloc] initWithFrame:NSMakeRect(8, 8, 38, 38)];
        _artView.wantsLayer = YES;
        _artView.imageScaling = NSImageScaleProportionallyUpOrDown;
        _artView.layer.cornerRadius = BK_RADIUS_CTRL;
        _artView.layer.cornerCurve = kCACornerCurveContinuous;
        _artView.layer.masksToBounds = YES;
        _artView.layer.borderWidth = BK_ARTWORK_RIM_W;
        _artView.cell.accessibilityElement = NO;
        [_innerView addSubview:_artView];

        _titleField = [NSTextField labelWithString:@""];
        _titleField.font = [NSFont systemFontOfSize:13.0 weight:NSFontWeightSemibold];
        _titleField.textColor = [NSColor labelColor];
        _titleField.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleField.usesSingleLineMode = YES;
        _titleField.cell.accessibilityElement = NO; // the button around it says both lines
        [_innerView addSubview:_titleField];

        _subtitleField = [NSTextField labelWithString:@""];
        _subtitleField.font = [NSFont monospacedDigitSystemFontOfSize:13.0 weight:NSFontWeightRegular];
        _subtitleField.textColor = [NSColor secondaryLabelColor];
        _subtitleField.lineBreakMode = NSLineBreakByTruncatingTail;
        _subtitleField.usesSingleLineMode = YES;
        _subtitleField.cell.accessibilityElement = NO;
        [_innerView addSubview:_subtitleField];

        _btn1 = [[BKMacBarButton alloc] initWithFrame:NSMakeRect(0, 13, 40, 40)];
        _btn1.symbolSize = 22.0;
        _btn1.imagePosition = NSImageOnly;
        _btn1.contentTintColor = [NSColor labelColor];
        _btn1.target = self;
        _btn1.action = @selector(onPrimaryTap:);
        [_innerView addSubview:_btn1];

        _btn2 = [[BKMacBarButton alloc] initWithFrame:NSMakeRect(0, 13, 40, 40)];
        _btn2.symbolSize = 17.0;
        _btn2.imagePosition = NSImageOnly;
        _btn2.contentTintColor = [NSColor labelColor];
        _btn2.target = self;
        _btn2.action = @selector(onSecondaryTap:);
        [_innerView addSubview:_btn2];

        _items = [NSMutableArray new];
        _back = [self addBarButton:17.0];
        _back.press = 4u;
        _forward = [self addBarButton:17.0];
        _forward.press = 5u;
        _goneField = [self addTime];
        _leftField = [self addTime];
        _leftField.alignment = NSTextAlignmentRight;

        _progress = [[BKMacBarProgressView alloc] initWithFrame:NSMakeRect(14.0, 33.0, 292.0, 18.0)];
        _progress.hidden = YES;
        [_innerView addSubview:_progress];
    }
    return self;
}

- (BOOL)wantsUpdateLayer { return YES; }

- (void)updateLayer {
    _artView.layer.backgroundColor = NSColor.quaternaryLabelColor.CGColor;
    BOOL dark = bk_is_dark(self.effectiveAppearance);
    _artView.layer.borderColor = [NSColor colorWithWhite:dark ? 1.0 : 0.0 alpha:dark ? BK_ARTWORK_RIM_ALPHA_DARK : BK_ARTWORK_RIM_ALPHA_LIGHT].CGColor;
}

- (void)emitAccessoryTap:(uint32_t)which { [self emitAccessory:which at:0.0 done:NO]; }

- (void)emitAccessory:(uint32_t)which at:(CGFloat)fraction done:(BOOL)done {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_HOSTED_ACCESSORY_TAP;
    ev.a = which;
    ev.b = done ? 1u : 0u;
    ev.x = (float)fraction;
    ev.d = (uint32_t)slot->handle;
    ev.timestamp_s = CACurrentMediaTime();
    bk_slot_push_event(slot, ev);
    if (which != 3u) [slot->canvas requestDisplayLinkWake:YES];
    else bk_wake_main_loop(); // like a timer's tick: most drags change nothing but the bar, which needs no frame
}

- (BKMacBarButton *)addBarButton:(CGFloat)size {
    BKMacBarButton *b = [[BKMacBarButton alloc] initWithFrame:NSMakeRect(0, 0, 40, 40)];
    b.symbolSize = size;
    b.target = self;
    b.action = @selector(onBarButton:);
    [_innerView addSubview:b];
    return b;
}

- (NSTextField *)addTime {
    NSTextField *f = [NSTextField labelWithString:@""];
    f.font = [NSFont monospacedDigitSystemFontOfSize:11.0 weight:NSFontWeightRegular];
    f.textColor = NSColor.secondaryLabelColor;
    f.cell.accessibilityElement = NO; // the slider says it
    [_innerView addSubview:f];
    return f;
}

- (void)onBarButton:(BKMacBarButton *)b {
    if (!b.lines) { [self emitAccessoryTap:b.press]; return; }
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    for (NSUInteger i = 0; i < b.lines.count; i++) {
        uint32_t flags = [b.lines[i][2] unsignedIntValue];
        if (flags & 4u) [menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *it = [menu addItemWithTitle:b.lines[i][1] action:@selector(onBarLine:) keyEquivalent:@""];
        it.target = self;
        it.tag = (NSInteger)i;
        it.representedObject = b;
        it.state = flags & 1u ? NSControlStateValueOn : NSControlStateValueOff;
        if ([b.lines[i][0] length]) it.image = [NSImage imageWithSystemSymbolName:b.lines[i][0] accessibilityDescription:nil];
    }
    // The bar is at the foot of the window, so the menu stands on the button.
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX(b.frame), NSMinY(b.frame) - menu.size.height - 6.0) inView:_innerView];
}
/// The app goes on drawing while the menu is open, so the line can have another place by now, or be gone.
- (void)onBarLine:(NSMenuItem *)it {
    BKMacBarButton *b = it.representedObject;
    if (![_items containsObject:b]) return;
    BOOL (^same)(NSArray *) = ^BOOL(NSArray *line) { return [line[1] isEqualToString:it.title]; };
    NSUInteger at = (NSUInteger)it.tag;
    if (at >= b.lines.count || !same(b.lines[at])) {
        at = [b.lines indexOfObjectPassingTest:^BOOL(NSArray *line, NSUInteger i, BOOL *stop) { (void)i; (void)stop; return same(line); }];
    }
    if (at != NSNotFound && b.lines) [self emitAccessoryTap:b.press + (uint32_t)at];
}

- (void)dress:(BKMacBarButton *)b symbol:(NSString *)symbol caption:(NSString *)caption label:(NSString *)label on:(BOOL)on {
    if (![b.symbolName isEqualToString:symbol] || ![(b.caption ?: @"") isEqualToString:caption] || b.on != on) {
        b.symbolName = symbol;
        b.caption = caption;
        b.on = on;
        b.accessibilitySelected = on;
        b.cell.accessibilitySelected = on;
        [b redress];
    }
    if (![b.toolTip isEqualToString:label]) b.toolTip = label;
    NSString *said = caption.length ? [NSString stringWithFormat:@"%@, %@", label, caption] : label;
    if (![b.accessibilityLabel isEqualToString:said]) b.accessibilityLabel = said;
}

- (void)syncPlayer:(const BkMacAccessoryPlayer *)p
             items:(const BkNowPlayingItem *)items itemCount:(size_t)itemCount
           options:(const BkNowPlayingOption *)options optionCount:(size_t)optionCount
             marks:(const float *)marks markCount:(size_t)markCount
           strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    if (!p) return;
    NSString *(^text)(uint32_t, uint32_t) = ^(uint32_t off, uint32_t len) { return bk_utf8_slice(strings, stringsLen, off, len) ?: @""; };
    NSString *back = text(p->back_sym_off, p->back_sym_len), *forward = text(p->forward_sym_off, p->forward_sym_len);
    [self dress:_back symbol:back caption:@"" label:text(p->back_label_off, p->back_label_len) on:NO];
    [self dress:_forward symbol:forward caption:@"" label:text(p->forward_label_off, p->forward_label_len) on:NO];
    while (_items.count > itemCount) { [_items.lastObject removeFromSuperview]; [_items removeLastObject]; }
    while (_items.count < itemCount) {
        BKMacBarButton *b = [self addBarButton:14.0];
        b.quiet = YES;
        b.press = 256u * (uint32_t)(_items.count + 1u);
        [_items addObject:b];
    }
    for (size_t i = 0; i < itemCount; i++) {
        const BkNowPlayingItem *it = &items[i];
        NSMutableArray *lines = it->kind == BK_NOW_KIND_MENU ? [NSMutableArray new] : nil;
        for (uint32_t k = 0; lines && k < it->option_count && it->first_option + k < optionCount; k++) {
            const BkNowPlayingOption *o = &options[it->first_option + k];
            [lines addObject:@[text(o->symbol_off, o->symbol_len), text(o->text_off, o->text_len), @(o->flags)]];
        }
        _items[i].lines = lines;
        NSAccessibilityRole role = lines ? NSAccessibilityMenuButtonRole : NSAccessibilityButtonRole;
        if (![_items[i].accessibilityRole isEqualToString:role]) _items[i].accessibilityRole = _items[i].cell.accessibilityRole = role;
        [self dress:_items[i] symbol:text(it->symbol_off, it->symbol_len) caption:text(it->text_off, it->text_len)
              label:text(it->label_off, it->label_len) on:(it->flags & 1u) != 0u];
    }
    NSString *gone = text(p->gone_off, p->gone_len), *left = text(p->left_off, p->left_len);
    if (![_goneField.stringValue isEqualToString:gone]) _goneField.stringValue = gone;
    if (![_leftField.stringValue isEqualToString:left]) _leftField.stringValue = left;
    _progress.said = gone.length && left.length ? [NSString stringWithFormat:@"%@, %@", gone, left] : nil;
    NSMutableArray *cuts = [NSMutableArray new];
    for (size_t i = 0; i < markCount; i++) [cuts addObject:@(marks[i])];
    _progress.marks = cuts;
    [self layoutInternal];
}

- (void)onOpenTap:(id)sender { (void)sender; [self emitAccessoryTap:0u]; }
- (void)onPrimaryTap:(id)sender { (void)sender; [self emitAccessoryTap:1u]; }
- (void)onSecondaryTap:(id)sender { (void)sender; [self emitAccessoryTap:2u]; }

- (void)applyPlaceholderSymbol:(NSString *)sym {
    NSString *s = (sym && sym.length > 0) ? sym : @"music.note";
    NSImage *img = [NSImage imageWithSystemSymbolName:s accessibilityDescription:nil];
    if (img) {
        NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration configurationWithPointSize:17.0 weight:NSFontWeightMedium];
        img = [img imageWithSymbolConfiguration:cfg];
    }
    _artView.image = img;
    _artView.contentTintColor = [NSColor secondaryLabelColor];
    _artView.imageScaling = NSImageScaleNone;
}

/// Shows a texture as the artwork, its middle filling the square, or the symbol while there is none.
- (void)showArtworkTexture:(uint32_t)tex placeholder:(NSString *)ph {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    CGImageRef cg = (slot && slot->metal && tex != 0u) ? bk_metal_texture_copy_cgimage(slot->metal, tex, 512u) : NULL;
    if (!cg) {
        [self applyPlaceholderSymbol:ph];
        return;
    }
    size_t w = CGImageGetWidth(cg), h = CGImageGetHeight(cg), side = w < h ? w : h;
    CGImageRef square = CGImageCreateWithImageInRect(cg, CGRectMake((w - side) / 2u, (h - side) / 2u, side, side));
    _artView.contentTintColor = nil;
    _artView.imageScaling = NSImageScaleProportionallyUpOrDown;
    _artView.image = [[NSImage alloc] initWithCGImage:square ?: cg size:_artView.bounds.size];
    CGImageRelease(square);
    CGImageRelease(cg);
}

/// As wide as `text`, with room for the hour that another place in the same episode can have.
- (CGFloat)roomForTime:(NSTextField *)f {
    NSString *zeros = [f.stringValue stringByReplacingOccurrencesOfString:@"[0-9]" withString:@"0" options:NSRegularExpressionSearch range:NSMakeRange(0, f.stringValue.length)];
    return ceil([zeros sizeWithAttributes:@{NSFontAttributeName: f.font}].width) + 5.0;
}

/// Buttons, artwork, two lines and more buttons, in a capsule. What doesn't fit at its end is left out, the first ones first.
- (void)layoutInternal {
    _bgView.frame = _innerView.frame = self.bounds;
    CGFloat w = self.bounds.size.width, mid = self.bounds.size.height * 0.5, x = 14.0;
    BOOL has1 = (_lastFlags & 2u) != 0u;
    BOOL has2 = (_lastFlags & 4u) != 0u;
    _back.hidden = !_back.symbolName.length;
    _forward.hidden = !_forward.symbolName.length;
    _btn1.hidden = !has1;
    _btn2.hidden = !has2;
    for (BKMacBarButton *b in @[_back, _btn1, _forward, _btn2]) {
        if (b.hidden) continue;
        b.frame = NSMakeRect(x, mid - 20.0, 40.0, 40.0);
        x += 40.0;
    }
    x += x > 14.0 ? 10.0 : 4.0;
    CGFloat right = w - 14.0, need = 0.0;
    for (BKMacBarButton *b in _items) need += [b room];
    for (BKMacBarButton *b in _items) {
        b.hidden = right - need - (x + 57.0) < 170.0;
        if (b.hidden) need -= [b room];
    }
    for (BKMacBarButton *b in _items.reverseObjectEnumerator) {
        if (b.hidden) continue;
        CGFloat bw = [b room];
        right -= bw;
        b.frame = NSMakeRect(right, mid - 20.0, bw, 40.0);
    }
    _artView.frame = NSMakeRect(x, mid - 23.0, 46.0, 46.0);
    CGFloat textX = x + 57.0, room = fmax(40.0, right - 10.0 - textX);
    _openBtn.frame = NSMakeRect(x, 0.0, 57.0 + room, self.bounds.size.height);
    CGFloat titleW = ceil(_titleField.cell.cellSize.width) + 2.0, subW = ceil(_subtitleField.cell.cellSize.width) + 2.0;
    BOOL hasSub = _lastSubtitle.length > 0;
    BOOL two = _lastProgress >= 0.0f;
    // A long title leaves enough of the subtitle to read.
    if (hasSub && titleW + 4.0 + subW > room) titleW = fmin(titleW, room - 4.0 - fmin(subW, room * 0.3));
    titleW = fmin(titleW, room);
    CGFloat lineY = two ? mid - 20.0 : mid - 8.5;
    _titleField.frame = NSMakeRect(textX, lineY, titleW, 17.0);
    _subtitleField.hidden = !hasSub;
    _subtitleField.frame = NSMakeRect(textX + titleW + 4.0, lineY, fmax(0.0, room - titleW - 4.0), 17.0);
    CGFloat goneW = _goneField.stringValue.length ? [self roomForTime:_goneField] : 0.0;
    CGFloat leftW = _leftField.stringValue.length ? [self roomForTime:_leftField] : 0.0;
    _goneField.hidden = !two || goneW == 0.0;
    _leftField.hidden = !two || leftW == 0.0;
    _goneField.frame = NSMakeRect(textX, mid + 2.5, goneW, 14.0);
    _leftField.frame = NSMakeRect(textX + room - leftW, mid + 2.5, leftW, 14.0);
    CGFloat lineX = textX + (goneW > 0.0 ? goneW + 4.0 : 2.0);
    _progress.frame = NSMakeRect(lineX, mid + 0.5, fmax(0.0, textX + room - leftW - 6.0 - lineX), 18.0);
    [self updateProgress];
}

- (void)updateProgress {
    BOOL showProg = (_lastProgress >= 0.0f && _lastProgress <= 1.0f);
    _progress.hidden = !showProg;
    if (!showProg) return;
    if (!_progress.dragging) _progress.fraction = _lastProgress;
}

- (void)repositionInCanvasBounds:(NSRect)canvasBounds {
    CGFloat cx = (_lastContentW > 1.0f) ? (CGFloat)_lastContentX : 0.0;
    // It stands over the page and the inspector both: beside an open one the page alone is too narrow for it.
    CGFloat cw = canvasBounds.size.width - cx;
    CGFloat barW = fmin(820.0, fmax(fmin(320.0, cw), cw - 48.0));
    CGFloat barH = 66.0;
    CGFloat barX = round(cx + (cw - barW) * 0.5);
    CGFloat barY = round(canvasBounds.size.height - barH - 18.0 - _bottomInset);
    NSRect desired = NSMakeRect(barX, barY, barW, barH);
    if (!NSEqualRects(self.frame, desired)) {
        self.frame = desired;
        [self layoutInternal];
    }
}

- (void)syncConfig:(const BkMacAccessoryConfig *)cfg
           strings:(const uint8_t *)strings
        stringsLen:(size_t)stringsLen
      canvasBounds:(NSRect)canvasBounds {
    if (!cfg) return;
    BOOL needsLayout = NO;
    if (fabsf(cfg->content_x - _lastContentX) > 0.5f || fabsf(cfg->content_w - _lastContentW) > 0.5f) {
        _lastContentX = cfg->content_x;
        _lastContentW = cfg->content_w;
        needsLayout = YES;
    }
    _bottomInset = cfg->bottom_inset > 0.0f ? cfg->bottom_inset : 0.0f;
    if (cfg->flags != _lastFlags) {
        _lastFlags = cfg->flags;
        needsLayout = YES;
    }
    if (((cfg->flags & 16u) != 0u) != (_progress.onSeek != nil)) {
        __weak BKMacAccessoryBarView *weak = self;
        _progress.onSeek = (cfg->flags & 16u) == 0u ? nil : ^(CGFloat fraction, BOOL done) {
            BKMacAccessoryBarView *me = weak;
            if (!me) return;
            if (done) me->_lastProgress = (float)fraction; // from here on what the app says counts again
            [me emitAccessory:3u at:fraction done:done];
        };
    }
    if (cfg->tint_argb != _lastTintArgb) {
        _lastTintArgb = cfg->tint_argb;
        if ((cfg->flags & 8u) != 0u && cfg->tint_argb != 0u) {
            CGFloat r = (CGFloat)((cfg->tint_argb >> 16) & 0xFFu) / 255.0;
            CGFloat g = (CGFloat)((cfg->tint_argb >> 8) & 0xFFu) / 255.0;
            CGFloat b = (CGFloat)(cfg->tint_argb & 0xFFu) / 255.0;
            _progress.tint = [NSColor colorWithSRGBRed:r green:g blue:b alpha:1.0];
        } else {
            _progress.tint = nil;
        }
    }

    NSString *title = bk_utf8_slice(strings, stringsLen, cfg->title_off, cfg->title_len);
    NSString *sub = bk_utf8_slice(strings, stringsLen, cfg->subtitle_off, cfg->subtitle_len);
    BOOL titleChanged = (!_lastTitle || ![_lastTitle isEqualToString:title]);
    BOOL subChanged = (!_lastSubtitle || ![_lastSubtitle isEqualToString:sub]);
    if (titleChanged) {
        _lastTitle = title;
        _titleField.stringValue = title;
    }
    if (subChanged) {
        BOOL hadSub = (_lastSubtitle && _lastSubtitle.length > 0);
        BOOL hasSub = (sub.length > 0);
        _lastSubtitle = sub;
        _subtitleField.stringValue = sub;
        if (hadSub != hasSub) needsLayout = YES;
    }
    if (titleChanged || subChanged) needsLayout = YES; // one line for both, each as wide as it is
    if (titleChanged || subChanged) {
        NSString *ax = (sub.length > 0) ? [NSString stringWithFormat:@"%@, %@", title, sub] : title;
        _openBtn.accessibilityTitle = ax;
    }

    NSString *art = bk_utf8_slice(strings, stringsLen, cfg->artwork_off, cfg->artwork_len);
    NSString *ph = bk_utf8_slice(strings, stringsLen, cfg->placeholder_off, cfg->placeholder_len);
    // The path too: a texture's number is used again for another picture.
    if (cfg->artwork_tex != _lastArtworkTex || !_lastArtwork || ![_lastArtwork isEqualToString:art]
        || !_lastPlaceholder || ![_lastPlaceholder isEqualToString:ph]) {
        _lastArtworkTex = cfg->artwork_tex;
        _lastArtwork = art;
        _lastPlaceholder = ph;
        [self showArtworkTexture:cfg->artwork_tex placeholder:ph];
    }

    NSString *b1Sym = bk_utf8_slice(strings, stringsLen, cfg->btn1_sym_off, cfg->btn1_sym_len);
    NSString *b1Lbl = bk_utf8_slice(strings, stringsLen, cfg->btn1_lbl_off, cfg->btn1_lbl_len);
    if (!_lastBtn1Sym || ![_lastBtn1Sym isEqualToString:b1Sym]) {
        _lastBtn1Sym = _btn1.symbolName = b1Sym;
        NSImage *img = (b1Sym.length > 0) ? [NSImage imageWithSystemSymbolName:b1Sym accessibilityDescription:b1Lbl] : nil;
        if (img) {
            img = [img imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:22.0 weight:NSFontWeightMedium]];
        }
        _btn1.image = img;
    }
    if (!_lastBtn1Lbl || ![_lastBtn1Lbl isEqualToString:b1Lbl]) {
        _lastBtn1Lbl = b1Lbl;
        _btn1.accessibilityLabel = b1Lbl;
        _btn1.toolTip = b1Lbl;
    }

    NSString *b2Sym = bk_utf8_slice(strings, stringsLen, cfg->btn2_sym_off, cfg->btn2_sym_len);
    NSString *b2Lbl = bk_utf8_slice(strings, stringsLen, cfg->btn2_lbl_off, cfg->btn2_lbl_len);
    if (!_lastBtn2Sym || ![_lastBtn2Sym isEqualToString:b2Sym]) {
        _lastBtn2Sym = _btn2.symbolName = b2Sym;
        NSImage *img = (b2Sym.length > 0) ? [NSImage imageWithSystemSymbolName:b2Sym accessibilityDescription:b2Lbl] : nil;
        if (img) {
            img = [img imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:17.0 weight:NSFontWeightMedium]];
        }
        _btn2.image = img;
    }
    if (!_lastBtn2Lbl || ![_lastBtn2Lbl isEqualToString:b2Lbl]) {
        _lastBtn2Lbl = b2Lbl;
        _btn2.accessibilityLabel = b2Lbl;
        _btn2.toolTip = b2Lbl;
    }

    BOOL progChanged = (fabsf(cfg->progress_01 - _lastProgress) > 0.0005f);
    if (progChanged && (cfg->progress_01 < 0.0f) != (_lastProgress < 0.0f)) needsLayout = YES; // one line or two
    if (progChanged) _lastProgress = cfg->progress_01;

    [self repositionInCanvasBounds:canvasBounds];
    if (needsLayout) {
        [self layoutInternal];
    } else if (progChanged) {
        [self updateProgress];
    }
}

@end

@implementation BKMacCoverHeaderView {
    NSTextField *_titleField;
    NSButton *_closeBtn;
    CALayer *_sepLayer;
    NSString *_lastTitle;
}

- (instancetype)initWithHandle:(uint64_t)handle {
    self = [super initWithFrame:NSMakeRect(0, 0, 800, 56)];
    if (self) {
        _bkHandle = handle;
        self.wantsLayer = YES;

        _titleField = [NSTextField labelWithString:@""];
        _titleField.font = [NSFont systemFontOfSize:15.0 weight:NSFontWeightSemibold];
        _titleField.textColor = [NSColor labelColor];
        _titleField.alignment = NSTextAlignmentCenter;
        _titleField.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleField.usesSingleLineMode = YES;
        [self addSubview:_titleField];

        _closeBtn = [[NSButton alloc] initWithFrame:NSMakeRect(756, 12, 32, 32)];
        _closeBtn.bordered = NO;
        _closeBtn.title = @"";
        _closeBtn.imagePosition = NSImageOnly;
        NSImage *xImg = [NSImage imageWithSystemSymbolName:@"xmark.circle.fill" accessibilityDescription:@"Close"];
        if (xImg) {
            xImg = [xImg imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:20.0 weight:NSFontWeightMedium]];
        }
        _closeBtn.image = xImg;
        _closeBtn.contentTintColor = [NSColor secondaryLabelColor];
        _closeBtn.accessibilityLabel = @"Close";
        _closeBtn.accessibilityTitle = @"Close";
        _closeBtn.toolTip = @"Close";
        _closeBtn.keyEquivalent = @"\x1b";
        _closeBtn.target = self;
        _closeBtn.action = @selector(onCloseTap:);
        [self addSubview:_closeBtn];

        _sepLayer = [CALayer layer];
        [self.layer addSublayer:_sepLayer];
    }
    return self;
}

- (BOOL)wantsUpdateLayer { return YES; }

- (void)updateLayer {
    _sepLayer.backgroundColor = NSColor.separatorColor.CGColor;
}

- (void)onCloseTap:(id)sender {
    (void)sender;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_COVER_DISMISSED;
    ev.d = (uint32_t)slot->handle;
    ev.timestamp_s = CACurrentMediaTime();
    bk_slot_push_event(slot, ev);
    if (slot->canvas) [slot->canvas requestDisplayLinkWake:YES];
}

- (void)repositionInCanvasBounds:(NSRect)canvasBounds {
    CGFloat w = fmax(200.0, canvasBounds.size.width);
    NSRect desired = NSMakeRect(0, 0, w, 56.0);
    if (!NSEqualRects(self.frame, desired)) {
        self.frame = desired;
    }
    _titleField.frame = NSMakeRect(84.0, 18.0, fmax(60.0, w - 168.0), 20.0);
    _closeBtn.frame = NSMakeRect(w - 44.0, 12.0, 32.0, 32.0);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _sepLayer.frame = CGRectMake(0.0, 55.0, w, 1.0);
    [CATransaction commit];
}

- (void)syncTitle:(NSString *)title lightMode:(BOOL)lightMode canvasBounds:(NSRect)canvasBounds {
    (void)lightMode;
    if (!_lastTitle || ![_lastTitle isEqualToString:title]) {
        _lastTitle = [title copy];
        _titleField.stringValue = title ?: @"";
    }
    [self repositionInCanvasBounds:canvasBounds];
}

@end

void bk_mac_accessory_sync(uint64_t handle, const BkMacAccessoryConfig *cfg, const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    if (!slot->is_headless) {
        if (!slot->canvas) return;
        [slot->canvas syncMacAccessory:cfg strings:strings stringsLen:strings_len];
        if (slot->canvas.noticeView) bk_notice_layout(slot->canvas);
    }
    bk_ring_bar_synced(slot);
}

void bk_mac_accessory_player(uint64_t handle, const BkMacAccessoryPlayer *player, const BkNowPlayingItem *items, size_t item_count,
                             const BkNowPlayingOption *options, size_t option_count, const float *marks, size_t mark_count,
                             const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || slot->is_headless || !slot->canvas) return;
    [[slot->canvas macAccessoryBar] syncPlayer:player items:items itemCount:item_count options:options optionCount:option_count
                                         marks:marks markCount:mark_count strings:strings stringsLen:strings_len];
}

/// The Mac has no such view: there `c.now_playing` becomes a form.
void bk_now_playing_sync(uint64_t handle, uint32_t surface_id, const BkNowPlayingConfig *cfg,
                         const BkNowPlayingItem *items, size_t item_count, const BkNowPlayingOption *options, size_t option_count,
                         const float *marks, size_t mark_count, const uint8_t *strings, size_t strings_len) {
    (void)handle; (void)surface_id; (void)cfg; (void)items; (void)item_count; (void)options; (void)option_count;
    (void)marks; (void)mark_count; (void)strings; (void)strings_len;
}

void bk_mac_cover_sync(uint64_t handle, const BkMacCoverConfig *cfg, const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    [slot->canvas syncMacCover:cfg strings:strings stringsLen:strings_len];
    if (slot->canvas.noticeView) bk_notice_layout(slot->canvas);
}

uint32_t bk_texture_load_rgba(uint64_t handle, const uint8_t *rgba, size_t rgba_len, uint32_t w, uint32_t h) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) return 0;
    return bk_metal_texture_load_rgba(slot->metal, rgba, rgba_len, w, h);
}

void bk_texture_release(uint64_t handle, uint32_t tex_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->metal) bk_metal_texture_release(slot->metal, tex_id);
}

void bk_texture_pool_stats(uint64_t handle, uint32_t *out_count, uint32_t *out_capacity, uint64_t *out_bytes) {
    BkWindowSlot *slot = bk_slot_get(handle);
    bk_metal_texture_pool_stats(slot ? slot->metal : NULL, out_count, out_capacity, out_bytes);
}

uint32_t bk_video_open(uint64_t handle, const uint8_t *path_or_url, size_t len, uint32_t loop, uint32_t muted) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->metal) return 0;
    return bk_metal_video_open(slot->metal, path_or_url, len, loop, muted);
}

void bk_video_set_playing(uint64_t handle, uint32_t video_id, uint32_t playing) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->metal) bk_metal_video_set_playing(slot->metal, video_id, playing);
}

void bk_video_close(uint64_t handle, uint32_t video_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->metal) bk_metal_video_close(slot->metal, video_id);
}
