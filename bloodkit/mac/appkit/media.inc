// ----------------------------------------------------------------------------
// Real AppKit Hosted Liquid Glass Player Bar (#7, #8) & Modal Cover Header (Blocker 3, #12)
// ----------------------------------------------------------------------------

@interface BKFlippedView : NSView
@end
@implementation BKFlippedView
- (BOOL)isFlipped { return YES; }
@end

static NSString *bk_slice_utf8(const uint8_t *buf, size_t len, uint32_t off, uint32_t slen) {
    if (!buf || slen == 0 || (size_t)off + (size_t)slen > len) return @"";
    NSString *s = [[NSString alloc] initWithBytes:buf + off length:slen encoding:NSUTF8StringEncoding];
    return s ?: @"";
}

/// How far the bar's song has played: a thin line. With `onSeek` it can be dragged like a slider, and grows while the
/// pointer is on it. What the app says is not shown while somebody drags.
@interface BKMacBarProgressView : NSView
@property (nonatomic, assign) CGFloat fraction;
@property (nonatomic, strong) NSColor *tint;
@property (nonatomic, readonly) BOOL dragging;
@property (nonatomic, copy) void (^onSeek)(CGFloat fraction, BOOL done);
@end

@implementation BKMacBarProgressView {
    CALayer *_track;
    CALayer *_fill;
    NSTrackingArea *_hover;
    BOOL _under;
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
    _track.backgroundColor = [NSColor.tertiaryLabelColor colorWithAlphaComponent:0.25].CGColor;
    _fill.backgroundColor = (_tint ?: NSColor.controlAccentColor).CGColor;
    [CATransaction commit];
}

/// The line stands on the lower edge of the view, which is taller, so that it is easy to hit.
- (void)placeLine:(BOOL)animated {
    CGFloat w = self.bounds.size.width, h = _onSeek && (_under || _dragging) ? 5.0 : 2.5;
    [CATransaction begin];
    if (animated && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) [CATransaction setAnimationDuration:0.15];
    else [CATransaction setDisableActions:YES];
    _track.frame = CGRectMake(0.0, 1.0, w, h);
    _track.cornerRadius = h * 0.5;
    _fill.cornerRadius = h * 0.5;
    _fill.frame = CGRectMake(0.0, 0.0, w * _fraction, h);
    [CATransaction commit];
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
    if (_onSeek) _onSeek(fraction, done);
}
- (CGFloat)fractionOfEvent:(NSEvent *)event {
    return [self convertPoint:event.locationInWindow fromView:nil].x / fmax(self.bounds.size.width, 1.0);
}

- (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)mouseDown:(NSEvent *)event {
    if (!_onSeek) return;
    _dragging = YES;
    [self placeLine:YES];
    [self seekTo:[self fractionOfEvent:event] done:NO];
}
- (void)mouseDragged:(NSEvent *)event {
    if (_dragging) [self seekTo:[self fractionOfEvent:event] done:NO];
}
- (void)mouseUp:(NSEvent *)event {
    if (!_dragging) return;
    CGFloat at = [self fractionOfEvent:event];
    _dragging = NO;
    [self seekTo:at done:YES];
    [self placeLine:YES];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) _dragging = _under = NO;
}

- (id)accessibilityValue { return @(_fraction); }
- (NSString *)accessibilityValueDescription {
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
- (NSView *)hitTest:(NSPoint)point { return _onSeek ? [super hitTest:point] : nil; }

@end

@implementation BKMacAccessoryBarView {
    NSView *_bgView;
    BKFlippedView *_innerView;
    NSButton *_openBtn;
    NSImageView *_artView;
    NSTextField *_titleField;
    NSTextField *_subtitleField;
    NSButton *_btn1;
    NSButton *_btn2;
    BKMacBarProgressView *_progress;

    float _lastContentX;
    float _lastContentW;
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

- (BOOL)isFlipped { return YES; }

- (instancetype)initWithHandle:(uint64_t)handle {
    self = [super initWithFrame:NSMakeRect(0, 0, 320, 54)];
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
                [_bgView setValue:@(18.0) forKey:@"cornerRadius"];
            } @catch (NSException *ex) { (void)ex; }
        } else {
            NSVisualEffectView *ve = [[NSVisualEffectView alloc] initWithFrame:self.bounds];
            ve.wantsLayer = YES;
            ve.blendingMode = NSVisualEffectBlendingModeWithinWindow;
            ve.material = NSVisualEffectMaterialHUDWindow;
            ve.state = NSVisualEffectStateFollowsWindowActiveState;
            ve.layer.cornerRadius = 18.0;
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
        _artView.layer.cornerRadius = 6.0;
        _artView.layer.cornerCurve = kCACornerCurveContinuous;
        _artView.layer.masksToBounds = YES;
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
        _subtitleField.font = [NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightRegular];
        _subtitleField.textColor = [NSColor secondaryLabelColor];
        _subtitleField.lineBreakMode = NSLineBreakByTruncatingTail;
        _subtitleField.usesSingleLineMode = YES;
        _subtitleField.cell.accessibilityElement = NO;
        [_innerView addSubview:_subtitleField];

        _btn1 = [[NSButton alloc] initWithFrame:NSMakeRect(0, 12, 30, 30)];
        _btn1.bordered = NO;
        _btn1.title = @"";
        _btn1.bezelStyle = NSBezelStyleInline;
        _btn1.imagePosition = NSImageOnly;
        _btn1.contentTintColor = [NSColor labelColor];
        _btn1.target = self;
        _btn1.action = @selector(onPrimaryTap:);
        _btn1.refusesFirstResponder = YES;
        [_innerView addSubview:_btn1];

        _btn2 = [[NSButton alloc] initWithFrame:NSMakeRect(0, 12, 30, 30)];
        _btn2.bordered = NO;
        _btn2.title = @"";
        _btn2.bezelStyle = NSBezelStyleInline;
        _btn2.imagePosition = NSImageOnly;
        _btn2.contentTintColor = [NSColor labelColor];
        _btn2.target = self;
        _btn2.action = @selector(onSecondaryTap:);
        _btn2.refusesFirstResponder = YES;
        [_innerView addSubview:_btn2];

        _progress = [[BKMacBarProgressView alloc] initWithFrame:NSMakeRect(14.0, 43.0, 292.0, 11.0)];
        _progress.hidden = YES;
        [_innerView addSubview:_progress];
    }
    return self;
}

- (BOOL)wantsUpdateLayer { return YES; }

- (void)updateLayer {
    _artView.layer.backgroundColor = NSColor.quaternaryLabelColor.CGColor;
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

- (void)layoutInternal {
    CGFloat barW = self.bounds.size.width;
    CGFloat barH = self.bounds.size.height;
    _bgView.frame = self.bounds;
    _innerView.frame = self.bounds;

    BOOL has1 = (_lastFlags & 2u) != 0u;
    BOOL has2 = (_lastFlags & 4u) != 0u;
    CGFloat rightEdge = barW - 10.0;
    if (has2) {
        _btn2.hidden = NO;
        _btn2.frame = NSMakeRect(rightEdge - 30.0, (barH - 30.0) * 0.5, 30.0, 30.0);
        rightEdge -= 34.0;
    } else {
        _btn2.hidden = YES;
    }
    if (has1) {
        _btn1.hidden = NO;
        _btn1.frame = NSMakeRect(rightEdge - 30.0, (barH - 30.0) * 0.5, 30.0, 30.0);
        rightEdge -= 34.0;
    } else {
        _btn1.hidden = YES;
    }
    _openBtn.frame = NSMakeRect(0, 0, fmax(40.0, rightEdge), barH);
    _artView.frame = NSMakeRect(8.0, 8.0, 38.0, 38.0);
    CGFloat textX = 56.0;
    CGFloat textW = fmax(40.0, rightEdge - textX - 8.0);
    BOOL hasSub = (_lastSubtitle && _lastSubtitle.length > 0);
    if (hasSub) {
        _titleField.frame = NSMakeRect(textX, 9.0, textW, 17.0);
        _subtitleField.hidden = NO;
        _subtitleField.frame = NSMakeRect(textX, 27.0, textW, 16.0);
    } else {
        _titleField.frame = NSMakeRect(textX, 18.0, textW, 18.0);
        _subtitleField.hidden = YES;
    }
    [self updateProgress];
}

- (void)updateProgress {
    BOOL showProg = (_lastProgress >= 0.0f && _lastProgress <= 1.0f);
    _progress.hidden = !showProg;
    if (!showProg) return;
    _progress.frame = NSMakeRect(14.0, 43.0, fmax(0.0, self.bounds.size.width - 28.0), 11.0);
    if (!_progress.dragging) _progress.fraction = _lastProgress;
}

- (void)repositionInCanvasBounds:(NSRect)canvasBounds {
    CGFloat cw = (_lastContentW > 1.0f) ? (CGFloat)_lastContentW : canvasBounds.size.width;
    CGFloat cx = (_lastContentW > 1.0f) ? (CGFloat)_lastContentX : 0.0;
    CGFloat barW = fmin(560.0, fmax(220.0, cw - 24.0));
    CGFloat barH = 54.0;
    CGFloat barX = round(cx + (cw - barW) * 0.5);
    CGFloat barY = round(canvasBounds.size.height - barH - 12.0);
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

    NSString *title = bk_slice_utf8(strings, stringsLen, cfg->title_off, cfg->title_len);
    NSString *sub = bk_slice_utf8(strings, stringsLen, cfg->subtitle_off, cfg->subtitle_len);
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
    if (titleChanged || subChanged) {
        NSString *ax = (sub.length > 0) ? [NSString stringWithFormat:@"%@, %@", title, sub] : title;
        _openBtn.accessibilityTitle = ax;
    }

    NSString *art = bk_slice_utf8(strings, stringsLen, cfg->artwork_off, cfg->artwork_len);
    NSString *ph = bk_slice_utf8(strings, stringsLen, cfg->placeholder_off, cfg->placeholder_len);
    // The path too: a texture's number is used again for another picture.
    if (cfg->artwork_tex != _lastArtworkTex || !_lastArtwork || ![_lastArtwork isEqualToString:art]
        || !_lastPlaceholder || ![_lastPlaceholder isEqualToString:ph]) {
        _lastArtworkTex = cfg->artwork_tex;
        _lastArtwork = art;
        _lastPlaceholder = ph;
        [self showArtworkTexture:cfg->artwork_tex placeholder:ph];
    }

    NSString *b1Sym = bk_slice_utf8(strings, stringsLen, cfg->btn1_sym_off, cfg->btn1_sym_len);
    NSString *b1Lbl = bk_slice_utf8(strings, stringsLen, cfg->btn1_lbl_off, cfg->btn1_lbl_len);
    if (!_lastBtn1Sym || ![_lastBtn1Sym isEqualToString:b1Sym]) {
        _lastBtn1Sym = b1Sym;
        NSImage *img = (b1Sym.length > 0) ? [NSImage imageWithSystemSymbolName:b1Sym accessibilityDescription:b1Lbl] : nil;
        if (img) {
            img = [img imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:15.0 weight:NSFontWeightMedium]];
        }
        _btn1.image = img;
    }
    if (!_lastBtn1Lbl || ![_lastBtn1Lbl isEqualToString:b1Lbl]) {
        _lastBtn1Lbl = b1Lbl;
        _btn1.accessibilityLabel = b1Lbl;
        _btn1.toolTip = b1Lbl;
    }

    NSString *b2Sym = bk_slice_utf8(strings, stringsLen, cfg->btn2_sym_off, cfg->btn2_sym_len);
    NSString *b2Lbl = bk_slice_utf8(strings, stringsLen, cfg->btn2_lbl_off, cfg->btn2_lbl_len);
    if (!_lastBtn2Sym || ![_lastBtn2Sym isEqualToString:b2Sym]) {
        _lastBtn2Sym = b2Sym;
        NSImage *img = (b2Sym.length > 0) ? [NSImage imageWithSystemSymbolName:b2Sym accessibilityDescription:b2Lbl] : nil;
        if (img) {
            img = [img imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:15.0 weight:NSFontWeightMedium]];
        }
        _btn2.image = img;
    }
    if (!_lastBtn2Lbl || ![_lastBtn2Lbl isEqualToString:b2Lbl]) {
        _lastBtn2Lbl = b2Lbl;
        _btn2.accessibilityLabel = b2Lbl;
        _btn2.toolTip = b2Lbl;
    }

    BOOL progChanged = (fabsf(cfg->progress_01 - _lastProgress) > 0.0005f);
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

- (BOOL)isFlipped { return YES; }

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
