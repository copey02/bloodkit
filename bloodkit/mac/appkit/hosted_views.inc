// ----------------------------------------------------------------------------
// Hosted Native macOS 27 AppKit Controls (NSSwitch, NSSlider, NSSegmentedControl,
// NSStepper, NSPopUpButton, NSButton Glass/Push, NSGlassEffectContainerView),
// NSSearchField / NSTextField, and Native NSPopover Sub-Surfaces
// ----------------------------------------------------------------------------

@interface BKMacHostedClipContainer : BKFlippedView {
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

// ----------------------------------------------------------------------------
// Shimmering Working Grid (BKPulseGridView)
// ----------------------------------------------------------------------------

static BOOL bk_pulse_reduce_motion(void) {
    const char *env = getenv("BK_TEST_REDUCE_MOTION");
    if (env) return env[0] != '\0' && env[0] != '0';
    return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? YES : NO;
}

static BOOL bk_pulse_force_window_visible(void) {
    const char *env = getenv("BK_TEST_FORCE_WINDOW_VISIBLE");
    return env && env[0] != '\0' && env[0] != '0';
}

static CGFloat bk_pulse_linear_component(CGFloat v) {
    return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4);
}

static CGFloat bk_pulse_luminance(NSColor *c) {
    NSColor *s = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (!s) return 0.0;
    return 0.2126 * bk_pulse_linear_component(s.redComponent) +
           0.7152 * bk_pulse_linear_component(s.greenComponent) +
           0.0722 * bk_pulse_linear_component(s.blueComponent);
}

static CGFloat bk_pulse_contrast(NSColor *a, NSColor *b) {
    CGFloat la = bk_pulse_luminance(a), lb = bk_pulse_luminance(b);
    if (la < lb) { CGFloat t = la; la = lb; lb = t; }
    return (la + 0.05) / (lb + 0.05);
}

@interface BKPulseGridView : NSView
@property (nonatomic, assign) NSBackgroundStyle backgroundStyle;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, assign) NSUInteger bkTickCount;
@property (nonatomic, readonly) BOOL bkRunning;
@property (nonatomic, readonly) NSColor *bkDotColor;
- (void)bkRefreshAnimationState;
/// The dots as they are at rest, for a picture of the view.
+ (void)drawStillIn:(NSRect)r color:(NSColor *)color;
@end

@implementation BKPulseGridView {
    NSArray<CALayer *> *_dots;
    NSTimer *_timer;
    double _phase;
    BOOL _windowOccluded;
    NSString *_bkA11yLabel;
}
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.wantsLayer = YES;
    self.layer.backgroundColor = [NSColor clearColor].CGColor;
    NSMutableArray<CALayer *> *dots = [NSMutableArray arrayWithCapacity:12];
    for (int i = 0; i < 12; i++) {
        CALayer *d = [CALayer layer];
        d.cornerRadius = 1.25;
        d.opacity = 0.35f;
        d.actions = @{ @"backgroundColor": [NSNull null], @"opacity": [NSNull null], @"bounds": [NSNull null], @"position": [NSNull null] };
        [self.layer addSublayer:d];
        [dots addObject:d];
    }
    _dots = [dots copy];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(bkEnvironmentChanged:) name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(bkEnvironmentChanged:) name:NSWindowDidChangeOcclusionStateNotification object:nil];
    [nc addObserver:self selector:@selector(bkEnvironmentChanged:) name:NSWindowDidMiniaturizeNotification object:nil];
    [nc addObserver:self selector:@selector(bkEnvironmentChanged:) name:NSWindowDidDeminiaturizeNotification object:nil];
    [nc addObserver:self selector:@selector(bkEnvironmentChanged:) name:NSApplicationDidHideNotification object:nil];
    [nc addObserver:self selector:@selector(bkEnvironmentChanged:) name:NSApplicationDidUnhideNotification object:nil];
    [self bkApplyStaticDots];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_timer invalidate];
    _timer = nil;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityBusyIndicatorRole; }
- (NSString *)accessibilityLabel { return _bkA11yLabel.length > 0u ? _bkA11yLabel : @"Working"; }
- (void)setAccessibilityLabel:(NSString *)label { _bkA11yLabel = [label copy]; }
- (NSString *)accessibilityValue { return @"Busy"; }
- (void)setBackgroundStyle:(NSBackgroundStyle)style {
    if (_backgroundStyle == style) return;
    _backgroundStyle = style;
    [self bkUpdateDotColors];
}
- (void)setBkOccluded:(BOOL)occluded {
    if (_bkOccluded == occluded) return;
    _bkOccluded = occluded;
    [self bkRefreshAnimationState];
}
- (void)setHidden:(BOOL)hidden {
    [super setHidden:hidden];
    [self bkRefreshAnimationState];
}
// Also for a view around it, as in a sidebar that is closed
- (void)viewDidHide { [super viewDidHide]; [self bkRefreshAnimationState]; }
- (void)viewDidUnhide { [super viewDidUnhide]; [self bkRefreshAnimationState]; }
- (NSColor *)bkDotColor {
    __block NSColor *out = nil;
    void (^pick)(void) = ^{
        if (self.backgroundStyle == NSBackgroundStyleEmphasized) {
            NSColor *bg = NSColor.selectedContentBackgroundColor;
            // Pick whichever of white/black gives the stronger WCAG contrast (always >= 4.58:1).
            out = bk_pulse_contrast(NSColor.whiteColor, bg) >= bk_pulse_contrast(NSColor.blackColor, bg)
                ? NSColor.whiteColor : NSColor.blackColor;
        } else {
            out = NSColor.controlAccentColor;
        }
    };
    if (@available(macOS 11.0, *)) {
        [self.effectiveAppearance performAsCurrentDrawingAppearance:pick];
    } else {
        pick();
    }
    return out ?: NSColor.controlAccentColor;
}
- (void)bkUpdateDotColors {
    CGColorRef col = self.bkDotColor.CGColor;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *d in _dots) d.backgroundColor = col;
    [CATransaction commit];
    [self setNeedsDisplay:YES];
}
- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat side = fmin(w, h);
    if (side < 6.0) side = 6.0;
    CGFloat pad = side * 0.14;
    CGFloat step = (side - pad * 2.0) / 3.0;
    CGFloat d = fmax(2.0, side * 0.18);
    int idx = 0;
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            if ((r == 0 || r == 3) && (c == 0 || c == 3)) continue;
            CALayer *dot = _dots[(NSUInteger)idx++];
            CGFloat cx = (w - side) * 0.5 + pad + c * step;
            CGFloat cy = (h - side) * 0.5 + pad + r * step;
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            dot.bounds = CGRectMake(0, 0, d, d);
            dot.cornerRadius = d * 0.5;
            dot.position = CGPointMake(cx, cy);
            [CATransaction commit];
        }
    }
    [self bkUpdateDotColors];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    NSWindow *w = self.window;
    // The initial state only overrides while the app is active; notifications keep it live.
    _windowOccluded = (w && NSApp.isActive) ? ((w.occlusionState & NSWindowOcclusionStateVisible) == 0) : NO;
    [self bkRefreshAnimationState];
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    [super viewWillMoveToWindow:newWindow];
    if (!newWindow) {
        [_timer invalidate];
        _timer = nil;
    }
}
- (void)bkEnvironmentChanged:(NSNotification *)note {
    if ([note.name isEqualToString:NSWindowDidChangeOcclusionStateNotification] && note.object == self.window) {
        NSWindow *w = self.window;
        _windowOccluded = w ? ((w.occlusionState & NSWindowOcclusionStateVisible) == 0) : NO;
    }
    [self bkRefreshAnimationState];
}
static float bk_pulse_still(NSUInteger i) { return (i % 3u == 0u) ? 0.35f : ((i % 3u == 1u) ? 0.55f : 0.75f); }
- (void)bkApplyStaticDots {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger i = 0; i < _dots.count; i++) _dots[i].opacity = bk_pulse_still(i);
    [CATransaction commit];
}
+ (void)drawStillIn:(NSRect)r color:(NSColor *)color {
    CGFloat side = fmin(r.size.width, r.size.height), pad = side * 0.14, step = (side - pad * 2.0) / 3.0, d = fmax(2.0, side * 0.18);
    NSUInteger at = 0u;
    for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) {
        if ((y == 0 || y == 3) && (x == 0 || x == 3)) continue;
        [[color colorWithAlphaComponent:color.alphaComponent * bk_pulse_still(at++)] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMinX(r) + pad + x * step - d * 0.5, NSMaxY(r) - pad - y * step - d * 0.5, d, d)] fill];
    }
}
- (void)bkApplyAnimatedDots {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger i = 0; i < _dots.count; i++) {
        double wave = 0.5 + 0.5 * sin(_phase + (double)i * 0.72);
        _dots[i].opacity = (float)(0.25 + 0.75 * wave);
    }
    [CATransaction commit];
}
- (BOOL)bkRunning { return _timer != nil && _timer.isValid; }
- (BOOL)bkShouldRun {
    if (self.hiddenOrHasHiddenAncestor || self.bkOccluded || bk_pulse_reduce_motion()) return NO;
    NSWindow *w = self.window;
    if (!w || !w.isVisible || w.isMiniaturized) return NO;
    if (_windowOccluded && !bk_pulse_force_window_visible()) return NO;
    if (NSApp.isHidden) return NO;
    return YES;
}
- (void)bkRefreshAnimationState {
    BOOL want = [self bkShouldRun];
    if (want) {
        if (!_timer) {
            __weak typeof(self) weakSelf = self;
            _timer = [NSTimer timerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer) {
                (void)timer;
                BKPulseGridView *s = weakSelf;
                if (s) [s bkTimerFired];
            }];
            [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
        }
        [self bkUpdateDotColors];
    } else {
        if (_timer) { [_timer invalidate]; _timer = nil; }
        [self bkUpdateDotColors];
        [self bkApplyStaticDots];
    }
}
- (void)bkTimerFired {
    if (![self bkShouldRun]) {
        [self bkRefreshAnimationState];
        return;
    }
    self.bkTickCount = self.bkTickCount + 1u;
    _phase += 0.16;
    [self bkApplyAnimatedDots];
}
@end

@implementation BKMacHostedClipContainer
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) self.accessibilityElement = NO;
    return self;
}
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

@protocol BKFileDropReceiver <NSObject>
- (void)bkTakeFilePaths:(NSArray<NSString *> *)paths;
@end

@interface BKMacHostedTextView : NSTextView
@property (nonatomic, copy) void (^bkOnFocus)(void);
@property (nonatomic, assign) BOOL bkReturnSends;
@property (nonatomic, assign) BOOL bkAlternateReturn;
@property (nonatomic, assign) BOOL bkAcceptsFiles;
@property (nonatomic, strong) NSPasteboard *bkPasteboard; // nil = generalPasteboard
@property (nonatomic, strong) NSMutableArray<NSString *> *bkTempDirs;
@end

static NSMutableSet<NSString *> *g_bkPasteTempDirs = nil;

static void bk_paste_cleanup_dirs(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *dir in g_bkPasteTempDirs) [fm removeItemAtPath:dir error:nil];
    [g_bkPasteTempDirs removeAllObjects];
}

static void bk_paste_track_dir(NSString *dir) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_bkPasteTempDirs = [NSMutableSet set];
        [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            (void)n;
            bk_paste_cleanup_dirs();
        }];
    });
    if (dir.length > 0u) [g_bkPasteTempDirs addObject:dir];
}

@implementation BKMacHostedTextView
/// What is selected in the text that the page draws, while nothing is here: Copy means that then. A message field can have the
/// keyboard while some of the conversation above it is selected.
- (NSString *)bkDrawnSelection {
    if (self.selectedRange.length > 0u) return nil;
    for (NSView *v = self.superview; v; v = v.superview) {
        if ([v isKindOfClass:BKCanvasView.class]) return ((BKCanvasView *)v)->_drawnSelection.length > 0u ? ((BKCanvasView *)v)->_drawnSelection : nil;
    }
    return nil;
}
- (void)copy:(id)sender {
    NSString *drawn = self.bkDrawnSelection;
    if (drawn) bk_clipboard_put(drawn);
    else [super copy:sender];
}
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    return (item.action == @selector(copy:) && self.bkDrawnSelection) || [super validateUserInterfaceItem:item];
}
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
- (NSArray<NSPasteboardType> *)readablePasteboardTypes {
    NSArray<NSPasteboardType> *base = [super readablePasteboardTypes] ?: @[];
    if (!self.bkAcceptsFiles) return base;
    NSMutableArray<NSPasteboardType> *out = [NSMutableArray arrayWithArray:base];
    for (NSPasteboardType t in @[NSPasteboardTypeFileURL, NSPasteboardTypePNG, NSPasteboardTypeTIFF]) {
        if (![out containsObject:t]) [out addObject:t];
    }
    return out;
}
- (NSArray<NSPasteboardType> *)acceptableDragTypes {
    if (self.bkAcceptsFiles) return @[NSPasteboardTypeString];
    return [super acceptableDragTypes] ?: @[];
}
- (void)bkDeliverPaths:(NSArray<NSString *> *)paths {
    if (paths.count == 0u) return;
    id<BKFileDropReceiver> recv = (id<BKFileDropReceiver>)self.delegate;
    if ([recv respondsToSelector:@selector(bkTakeFilePaths:)]) [recv bkTakeFilePaths:paths];
    else { /* no receiver: drop silently */ }
}
- (NSString *)bkWritePastedImageData:(NSData *)data {
    if (!data || data.length == 0u) return nil;
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"bk-paste-%@", NSUUID.UUID.UUIDString]];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]) return nil;
    NSString *path = [dir stringByAppendingPathComponent:@"Pasted image.png"];
    if (![data writeToFile:path atomically:YES]) {
        [fm removeItemAtPath:dir error:nil];
        return nil;
    }
    bk_paste_track_dir(dir);
    if (!self.bkTempDirs) self.bkTempDirs = [NSMutableArray array];
    [self.bkTempDirs addObject:dir];
    return path;
}
- (void)paste:(id)sender {
    (void)sender;
    if (!self.bkAcceptsFiles) {
        [super paste:sender];
        return;
    }
    NSPasteboard *pb = self.bkPasteboard ?: NSPasteboard.generalPasteboard;
    NSArray<NSURL *> *urls = [pb readObjectsForClasses:@[NSURL.class] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }];
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSURL *u in urls) if (u.path.length > 0u) [paths addObject:u.path];
    if (paths.count > 0u) {
        [self bkDeliverPaths:paths];
        return;
    }
    NSData *png = [pb dataForType:NSPasteboardTypePNG];
    if (!png) {
        NSData *tiff = [pb dataForType:NSPasteboardTypeTIFF];
        if (tiff) {
            NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
            if (rep) png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        }
    }
    if (png.length > 0u) {
        NSString *path = [self bkWritePastedImageData:png];
        if (path) {
            [self bkDeliverPaths:@[path]];
            return;
        }
    }
    [super paste:sender];
}
- (void)dealloc {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *dir in self.bkTempDirs) {
        [fm removeItemAtPath:dir error:nil];
        [g_bkPasteTempDirs removeObject:dir];
    }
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
/// A small one, for the rows of an inspector.
- (BOOL)bkDense { return self.controlSize == NSControlSizeSmall; }
- (void)setControlSize:(NSControlSize)size {
    BOOL was = self.bkDense;
    [super setControlSize:size];
    if (self.bkFormStyle && was != self.bkDense) self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirtyRect {
    if (self.bkFormStyle) {
        // Exact SwiftUI macOS 27 grouped-form pop-up geometry:
        // 20pt circular grey pill centered 13pt from right edge, title ending 12pt before the circle.
        // A small one has a 16pt circle that ends where the row does, like the switches above and below it.
        NSRect b = self.bounds;
        BOOL dense = self.bkDense;
        CGFloat d = dense ? 16.0 : 20.0;
        CGFloat cx = b.size.width - (dense ? 8.0 : 13.0);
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
                NSImageSymbolConfiguration *sc = [NSImageSymbolConfiguration configurationWithPointSize:(dense ? 8.5 : 10.5) weight:NSFontWeightSemibold];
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
                NSFontAttributeName: [NSFont systemFontOfSize:(dense ? 12.0 : 13.0) weight:NSFontWeightRegular],
                NSForegroundColorAttributeName: ink,
                NSParagraphStyleAttributeName: ps,
            };
            CGFloat textRight = pill.origin.x - (dense ? 6.0 : 12.0);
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
        NSString *title = bk_utf8(label, label_len);
        NSString *sym = bk_utf8(symbol, symbol_len);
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
@property (nonatomic, weak) BKMacHostedScrollEntry *scrollOwner;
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
@property (nonatomic, assign) BOOL largeButton;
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
- (NSView *)view { return (_kind == BK_NCTL_KIND_SPINNER || _kind == BK_NCTL_KIND_PULSE_GRID) ? _containerView : _control; }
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
@property (nonatomic, assign) BOOL escapes;     // BK_NTF_ESCAPES
@property (nonatomic, assign) BOOL lists;       // BK_NTF_LISTS
@property (nonatomic, strong) BKTextMarks *marks;
@property (nonatomic, assign) BOOL appReveals;  // the app's last word on BK_NTF_REVEALED
@property (nonatomic, assign) BOOL usedThisFrame;
- (NSString *)currentText;
- (uint32_t)caretMark;
@end

@implementation BKMacHostedTextEntry
@synthesize view = _view;
- (uint32_t)hostedId { return self.fieldId; }
- (NSString *)currentText { return (self.textView ? self.textView.string : self.field.stringValue) ?: @""; }
- (NSView *)keyView { return self.textView ?: self.field; }
/// See bk_native_text_caret.
- (uint32_t)caretMark {
    NSText *ed = self.textView ?: self.field.currentEditor;
    return ed ? bk_caret_mark(ed.string ?: @"", ed.selectedRange.location) : 0u;
}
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
- (void)followInspector;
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
- (void)holdInspectorWidth;
- (CGFloat)inspectorShown;
- (CGFloat)inspectorWidth;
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
@interface BKMacOverPageView : BKFlippedView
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
- (void)syncPlayer:(const BkMacAccessoryPlayer *)player
             items:(const BkNowPlayingItem *)items itemCount:(size_t)itemCount
           options:(const BkNowPlayingOption *)options optionCount:(size_t)optionCount
             marks:(const float *)marks markCount:(size_t)markCount
           strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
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
