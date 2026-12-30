// ----------------------------------------------------------------------------
// The full player
// ----------------------------------------------------------------------------
// The player bar turns into it, in one Metal pass (nowPlayingFragment): springs move the edges of the shape, the artwork
// and the colours, a finger can take hold of them at any time, and the controls are UIKit's own on top of it.
// UIKit presents it without an animation, over a window that stays where it is, so nothing here waits for a transition.

@interface BKIOSCanvasView (NowPlaying)
- (BKIOSHostedSheetVC *)hostedSheetWithSurface:(uint32_t)surfaceId;
@end

/// A damped spring. `t` seconds to about where it is going, `z` 1 for no overshoot.
typedef struct { double x, v; } BkSpring;
static void bk_spring_step(BkSpring *s, double to, double t, double z, double dt) {
    double w = 2.0 * M_PI / t;
    int n = (int)ceil(dt * 480.0);
    double h = dt / n;
    for (int i = 0; i < n; i++) {
        s->v += (-w * w * (s->x - to) - 2.0 * z * w * s->v) * h;
        s->x += s->v * h;
    }
}
static BOOL bk_spring_rests(BkSpring s, double at) { return fabs(s.x - at) < 0.0008 && fabs(s.v) < 0.01; }
static double bk_mix(double a, double b, double t) { return a + (b - a) * t; }
/// C1 UIScrollView rubber-band: f(x,d) = x*d*0.55/(d + 0.55*x), odd in x, asymptote ±d.
static double bk_now_rubber(double x, double dim) {
    double a = fabs(x), d = dim > 1e-6 ? dim : 1.0;
    double r = (a * d * 0.55) / (d + 0.55 * a);
    return x < 0.0 ? -r : r;
}
/// Inverse of the rubber-band curve: seeds raw finger travel when catching a mid-flight bounce.
static double bk_now_rubber_inv(double shown, double dim) {
    double d = dim > 1e-6 ? dim : 1.0;
    double a = fmin(fabs(shown), d * 0.999999);
    double raw = (1.0 / (1.0 - a / d) - 1.0) * d / 0.55;
    return shown < 0.0 ? -raw : raw;
}
/// Apple `.normal` momentum projection (rate 0.998 => 0.499 s of travel).
static double bk_now_project(double v, double rate) {
    return (v / 1000.0) * rate / (1.0 - rate);
}
static double bk_ramp(double a, double b, double x) {
    double t = fmin(1.0, fmax(0.0, (x - a) / (b - a)));
    return t * t * (3.0 - 2.0 * t);
}

typedef struct {
    float shape[4], art[4], base[4], size[2];
    float corner, artCorner, flood, time, bulge, bulgeX, pinch, shadow, dim, artMix, colorMix, rim, hasArt, scale;
    float words[4], ink[4], tint[4];
} BkNowPlayingUniforms;

static NSString *bk_now_clock(double s) {
    long t = (long)fmax(0.0, floor(s));
    return t >= 3600 ? [NSString stringWithFormat:@"%ld:%02ld:%02ld", t / 3600, t / 60 % 60, t % 60]
                     : [NSString stringWithFormat:@"%ld:%02ld", t / 60, t % 60];
}

/// A symbol that answers a finger: it draws back while it is held, over a soft disc.
@interface BKIOSNowButton : UIButton
@property (nonatomic, strong) UIImageView *glyph;
@property (nonatomic, strong) UILabel *words;
@property (nonatomic, strong) UIView *disc;
@property (nonatomic, copy) NSString *symbolName;
@property (nonatomic, assign) CGFloat points;
@property (nonatomic, assign) UIImageSymbolWeight weight;
@property (nonatomic, assign) BOOL lit;  // on: drawn as a filled disc with a dark symbol
@end
@implementation BKIOSNowButton
- (instancetype)initWithPoints:(CGFloat)points weight:(UIImageSymbolWeight)weight {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    _points = points;
    _weight = weight;
    _disc = [[UIView alloc] init];
    _disc.userInteractionEnabled = NO;
    _disc.backgroundColor = UIColor.whiteColor;
    _disc.alpha = 0.0;
    [self addSubview:_disc];
    _glyph = [[UIImageView alloc] init];
    _glyph.contentMode = UIViewContentModeCenter;
    _glyph.tintColor = UIColor.whiteColor;
    [self addSubview:_glyph];
    _words = [[UILabel alloc] init];
    _words.textColor = UIColor.whiteColor;
    _words.textAlignment = NSTextAlignmentCenter;
    _words.adjustsFontSizeToFitWidth = YES;
    _words.minimumScaleFactor = 0.6;
    [self addSubview:_words];
    return self;
}
- (void)setSymbol:(NSString *)name animated:(BOOL)animated {
    if ([name isEqualToString:_symbolName ?: @""]) return;
    _symbolName = [name copy];
    UIImage *img = name.length ? [UIImage systemImageNamed:name withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:_points weight:_weight]] : nil;
    Class replace = NSClassFromString(@"NSSymbolReplaceContentTransition");
    if (animated && img && _glyph.image && replace && self.window && !bk_reduce_motion_enabled()) {
        id transition = [replace performSelector:@selector(transition)];
        [_glyph setSymbolImage:img withContentTransition:transition];
    } else {
        _glyph.image = img;
    }
}
- (void)setLit:(BOOL)lit {
    _lit = lit;
    _glyph.tintColor = _words.textColor = lit ? [UIColor colorWithWhite:0.08 alpha:1.0] : UIColor.whiteColor;
    [self setHighlighted:self.highlighted];
}
- (void)setHighlighted:(BOOL)on {
    [super setHighlighted:on];
    CGFloat rest = _lit ? 0.92 : 0.0;
    BOOL still = bk_reduce_motion_enabled();
    [UIView animateWithDuration:on ? 0.12 : 0.26 delay:0.0 usingSpringWithDamping:on ? 1.0 : 0.9 initialSpringVelocity:0.0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.disc.alpha = on ? fmax(rest, 0.16) : rest;
        self.disc.transform = on && !self.lit && !still ? CGAffineTransformMakeScale(1.06, 1.06) : CGAffineTransformIdentity;
        CGAffineTransform t = on && !still ? CGAffineTransformMakeScale(0.84, 0.84) : CGAffineTransformIdentity;
        self.glyph.transform = self.words.transform = t;
    } completion:nil];
}
- (void)setEnabled:(BOOL)on {
    [super setEnabled:on];
    _glyph.alpha = _words.alpha = on ? 1.0 : 0.35;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    CGFloat side = fmin(b.size.width, b.size.height);
    CGPoint mid = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
    CGFloat dw = _words.text.length ? fmax(side, fmin(b.size.width, _words.intrinsicContentSize.width + 18.0)) : side;
    _disc.bounds = CGRectMake(0, 0, dw, side);
    _disc.center = mid;
    _disc.layer.cornerRadius = side * 0.5;
    _glyph.bounds = _words.bounds = b;
    _glyph.center = _words.center = mid;
}
@end

/// A finger that moved less than this over the slider only touched it.
static const CGFloat BKNowScrubSlop = 8.0;

/// The place in what plays. It gets thicker under a finger, which moves it from where it is, wherever it was touched.
@interface BKIOSNowSlider : UIControl
@property (nonatomic, assign) double at, length;
@property (nonatomic, assign) BOOL held, canSeek;
@property (nonatomic, copy) NSData *marks;  // pairs of float seconds
@property (nonatomic, copy) void (^onMove)(double at);
@property (nonatomic, copy) void (^onSeek)(double at);
@end
@implementation BKIOSNowSlider {
    CALayer *_track, *_fill;
    CAShapeLayer *_cut;
    double _from, _letGo;
    CGFloat _touchX, _travel; // where the finger came down, and the farthest it was from there
    double _target;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _track = [CALayer layer];
    _track.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.26].CGColor;
    _track.masksToBounds = YES;
    _track.cornerCurve = kCACornerCurveContinuous;
    _fill = [CALayer layer];
    _fill.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.86].CGColor;
    _cut = [CAShapeLayer layer];
    _cut.fillColor = [UIColor colorWithWhite:0.0 alpha:0.46].CGColor;
    [_track addSublayer:_fill];
    [_track addSublayer:_cut];
    [self.layer addSublayer:_track];
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitAdjustable;
    self.accessibilityLabel = @"Position";
    return self;
}
- (void)setAt:(double)at {
    if (_held) return;
    // The app hears of a jump a moment later. Until it does, its old place must not pull the slider back.
    if (_letGo > 0.0) {
        if (CACurrentMediaTime() - _letGo < 1.2 && fabs(at - _target) > 1.5) return;
        _letGo = 0.0;
    }
    if (at == _at) return;
    _at = at;
    [self setNeedsLayout];
    if (_onMove) _onMove(_at);
}
- (void)setLength:(double)length { if (_length != length) { _length = length; [self setNeedsLayout]; } }
- (void)setMarks:(NSData *)marks { if (![_marks isEqual:marks]) { _marks = [marks copy]; [self setNeedsLayout]; } }
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    CGFloat h = _held ? 14.0 : 7.0;
    // As wide while it is held: the place goes exactly as far as the finger, and doesn't jump when the finger comes down
    CGRect r = CGRectMake(0, (b.size.height - h) * 0.5, b.size.width, h);
    double f = _length > 0.0 ? fmin(1.0, fmax(0.0, _at / _length)) : 0.0;
    _track.frame = r;
    _track.cornerRadius = h * 0.5;
    _fill.frame = CGRectMake(0, 0, r.size.width * f, h);
    UIBezierPath *cut = [UIBezierPath bezierPath];
    const float *m = _marks.bytes;
    if (_length > 0.0) for (NSUInteger i = 0; i + 1 < _marks.length / sizeof(float); i += 2) {
        CGFloat x = r.size.width * fmin(1.0, m[i] / _length), e = r.size.width * fmin(1.0, m[i + 1] / _length);
        [cut appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(x, 0, fmax(2.0, e - x), h)]];
    }
    _cut.frame = _track.bounds;
    _cut.path = cut.CGPath;
}
- (void)setHeld:(BOOL)held {
    _held = held;
    [self setNeedsLayout];
    if (bk_reduce_motion_enabled()) [UIView performWithoutAnimation:^{ [self layoutIfNeeded]; }];
    [UIView animateWithDuration:0.32 delay:0.0 usingSpringWithDamping:0.72 initialSpringVelocity:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        [CATransaction begin];
        [CATransaction setAnimationDuration:0.22];
        self->_fill.backgroundColor = [UIColor colorWithWhite:1.0 alpha:held ? 1.0 : 0.86].CGColor;
        [self layoutIfNeeded];
        [CATransaction commit];
    } completion:nil];
    if (_onMove) _onMove(_at);
}
- (BOOL)pointInside:(CGPoint)p withEvent:(UIEvent *)e { (void)e; return CGRectContainsPoint(CGRectInset(self.bounds, -10.0, -14.0), p); }
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g { (void)g; return NO; }
- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    (void)event;
    if (!_canSeek || _length <= 0.0) return NO;
    _touchX = [touch locationInView:self].x;
    _travel = 0.0;
    _from = _at;
    self.held = YES;
    return YES;
}
- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    (void)event;
    if (!_held) return NO; // it started over
    CGFloat dx = [touch locationInView:self].x - _touchX;
    _travel = fmax(_travel, fabs(dx));
    double was = _at;
    _at = fmin(_length, fmax(0.0, _from + dx / fmax(1.0, self.bounds.size.width) * _length));
    if ((_at == 0.0 || _at == _length) && was != _at) bk_ios_tick(0.35f, 0.65f);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self setNeedsLayout];
    [self layoutIfNeeded];
    [CATransaction commit];
    if (_onMove) _onMove(_at);
    return YES;
}
/// Something else plays. A finger that is still down moved the slider for what played before, and says nothing more.
- (void)startOver {
    _letGo = 0.0;
    if (_held) { _at = _from; self.held = NO; }
}
- (void)letGo:(BOOL)seek {
    if (!_held) return;
    BOOL moved = seek && _travel >= BKNowScrubSlop;
    if (!moved) _at = _from;
    else { _target = _at; _letGo = CACurrentMediaTime(); }
    self.held = NO;
    if (moved && _onSeek) _onSeek(_at);
}
- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event { (void)touch; (void)event; [self letGo:YES]; }
- (void)cancelTrackingWithEvent:(UIEvent *)event { (void)event; [self letGo:NO]; }
static NSString *bk_now_spoken(double s) {
    static NSDateComponentsFormatter *f;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [[NSDateComponentsFormatter alloc] init];
        f.unitsStyle = NSDateComponentsFormatterUnitsStyleSpellOut;
        f.allowedUnits = NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond;
    });
    return [f stringFromTimeInterval:floor(s)] ?: @"";
}
- (NSString *)accessibilityValue { return [NSString stringWithFormat:@"%@ of %@", bk_now_spoken(_at), bk_now_spoken(_length)]; }
- (void)stepBy:(double)s {
    if (!_canSeek) return;
    double to = fmin(_length, fmax(0.0, _at + s));
    _at = _target = to;
    _letGo = CACurrentMediaTime();
    [self setNeedsLayout];
    if (_onMove) _onMove(to);
    if (_onSeek) _onSeek(to);
}
- (void)accessibilityIncrement { [self stepBy:15.0]; }
- (void)accessibilityDecrement { [self stepBy:-15.0]; }
@end

/// A line that is too long for its place passes by, waits and passes again.
@interface BKIOSNowMarquee : UIView
@property (nonatomic, strong) UILabel *label, *next;
@end
@implementation BKIOSNowMarquee {
    CAGradientLayer *_fade;
    CGSize _madeFor;
    CGFloat _madeWide;
    NSString *_madeText;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _label = [[UILabel alloc] init];
    _next = [[UILabel alloc] init];
    _label.adjustsFontForContentSizeCategory = _next.adjustsFontForContentSizeCategory = YES;
    _next.isAccessibilityElement = NO;
    [self addSubview:_label];
    [self addSubview:_next];
    _fade = [CAGradientLayer layer];
    _fade.startPoint = CGPointMake(0, 0.5);
    _fade.endPoint = CGPointMake(1, 0.5);
    return self;
}
- (void)setText:(NSString *)text font:(UIFont *)font color:(UIColor *)color {
    BOOL changed = ![_label.text isEqualToString:text]
        || !((_label.font == font) || [_label.font isEqual:font])
        || !((_label.textColor == color) || [_label.textColor isEqual:color]);
    if (!changed) return;
    _label.font = _next.font = font;
    _label.textColor = _next.textColor = color;
    if (![_label.text isEqualToString:text]) { _label.text = _next.text = text; _madeText = nil; }
    [self setNeedsLayout];
}
- (void)didMoveToWindow { [super didMoveToWindow]; _madeText = nil; [self setNeedsLayout]; }
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    CGSize s = _label.intrinsicContentSize;
    BOOL runs = s.width > b.size.width + 1.0 && !bk_reduce_motion_enabled() && self.window;
    if ([_madeText isEqualToString:_label.text ?: @""] && CGSizeEqualToSize(_madeFor, b.size) && _madeWide == s.width) return;
    _madeText = [_label.text copy] ?: @"";
    _madeFor = b.size;
    _madeWide = s.width;
    [_label.layer removeAllAnimations];
    [_next.layer removeAllAnimations];
    _next.hidden = !runs;
    _label.frame = CGRectMake(0, 0, runs ? s.width : b.size.width, b.size.height);
    self.layer.mask = nil;
    if (!runs) return;
    CGFloat gap = 44.0, way = s.width + gap;
    _next.frame = CGRectMake(way, 0, s.width, b.size.height);
    // The fade needs room at both ends, or it would eat the first letter
    _fade.frame = CGRectMake(-12.0, 0, b.size.width + 24.0, b.size.height);
    CGFloat e = 14.0 / (b.size.width + 24.0);
    _fade.colors = @[(id)UIColor.clearColor.CGColor, (id)UIColor.blackColor.CGColor, (id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor];
    _fade.locations = @[@0, @(e), @(1.0 - 1.6 * e), @1];
    self.layer.mask = _fade;
    double pass = way / 32.0, all = pass + 4.0;
    CAKeyframeAnimation *a = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
    a.values = @[@0, @0, @(-way)];
    a.keyTimes = @[@0, @(4.0 / all), @1];
    a.timingFunctions = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear], [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
    a.duration = all;
    a.repeatCount = HUGE_VALF;
    [_label.layer addAnimation:a forKey:@"bk"];
    [_next.layer addAnimation:a forKey:@"bk"];
}
@end

@interface BKIOSNowPlayingView : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, weak) BKIOSCanvasView *master;
@property (nonatomic, weak) BKIOSHostedSheetVC *owner;
- (void)syncConfig:(const BkNowPlayingConfig *)cfg items:(const BkNowPlayingItem *)items count:(size_t)count
           options:(const BkNowPlayingOption *)options optionCount:(size_t)optionCount
             marks:(const float *)marks markCount:(size_t)markCount
           strings:(const uint8_t *)strings length:(size_t)length;
/// Back into the bar, then `done`. For when the app takes the player away.
- (void)closeThen:(dispatch_block_t)done;
/// What VoiceOver begins at.
@property (nonatomic, readonly) UIView *firstElement;
@end

/// Where a finger that pulls the bar up is. The player takes over from it as soon as it is there.
static struct { BOOL on, ended; CGFloat dy, vy, x; } g_now_lift;
static __weak BKIOSNowPlayingView *g_now_view;

@implementation BKIOSNowPlayingView {
    CAMetalLayer *_metal;
    CADisplayLink *_link;
    double _last, _time;
    // Where things are between the bar (0) and the player (1). The top leads, or follows the finger, and the rest comes after.
    BkSpring _top, _side, _bottom, _artAt, _flood, _press;
    BOOL _open, _wasShown, _dragging, _reported;
    CGFloat _dragFrom, _dragX, _dragRawFrom;
    dispatch_block_t _closed;
    CGRect _bar, _barArt;
    CGFloat _barRadius;
    __weak UIView *_barView;
    id<MTLTexture> _barWords;
    CGRect _wordsAt;
    // Artwork
    uint32_t _artTex, _artAsk, _artTries;
    __weak id<MTLTexture> _artSeen; // the picture under `_artTex`
    id<MTLTexture> _artNext;        // the picture still to be made ready
    BOOL _artBusy;
    BOOL _hasArt;
    id<MTLTexture> _artNew, _artOld, _colNew, _colOld;
    double _artMix, _colorMix;
    // What it shows
    uint32_t _flags, _surface, _generation, _track;
    uint64_t _itemsHash;
    double _length;
    UIButton *_grabber, *_note;
    UIImageView *_placeholder;
    BKIOSNowMarquee *_title;
    UIButton *_subtitle;
    BKIOSNowSlider *_slider;
    UILabel *_elapsed, *_left, *_detail;
    BKIOSNowButton *_play, *_back, *_forward, *_more;
    UIView *_volume, *_quiet, *_loud;
    UIView *_words, *_times, *_transport, *_volumeRow, *_items; // the groups that arrive one after the other
    NSMutableArray<UIView *> *_itemViews;
    CGRect _artPlace;
    NSString *_noteText, *_noteButton;
    // The note's fitted title and size, remembered on what it was fitted to, so playback ticks do not re-measure it.
    BOOL _noteFitValid;
    CGFloat _noteFitWide, _noteFitHigh;
    NSString *_noteFitText, *_noteFitButton;
    UIFont *_noteFitPlainFont, *_noteFitBoldFont;
    UITraitCollection *_noteFitTraits;
    CGSize _noteFitSize;
    NSAttributedString *_noteFitTitle;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.maximumContentSizeCategory = UIContentSizeCategoryAccessibilityMedium;
    id<MTLCommandQueue> queue = nil;
    id<MTLRenderPipelineState> pipeline = bk_metal_now_playing_pipeline(&queue);
    _metal = [CAMetalLayer layer];
    _metal.device = pipeline ? queue.device : nil;
    _metal.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _metal.framebufferOnly = YES;
    _metal.opaque = NO;
    _metal.presentsWithTransaction = YES;
    _metal.maximumDrawableCount = 3;
    [self.layer addSublayer:_metal];
    _artMix = _colorMix = 1.0;
    _press.x = 1.0;
    _barRadius = 24.0;

    _placeholder = [[UIImageView alloc] init];
    _placeholder.tintColor = [UIColor colorWithWhite:1.0 alpha:0.5];
    _placeholder.contentMode = UIViewContentModeScaleAspectFit;
    [self addSubview:_placeholder];

    _words = [[UIView alloc] init];
    _times = [[UIView alloc] init];
    _transport = [[UIView alloc] init];
    _volumeRow = [[UIView alloc] init];
    _items = [[UIView alloc] init];
    for (UIView *v in @[_words, _times, _transport, _volumeRow, _items]) [self addSubview:v];

    _grabber = [UIButton buttonWithType:UIButtonTypeCustom];
    _grabber.accessibilityLabel = @"Close";
    UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 38, 5)];
    bar.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.42];
    bar.layer.cornerRadius = 2.5;
    bar.userInteractionEnabled = NO;
    bar.tag = 1;
    [_grabber addSubview:bar];
    [_grabber addTarget:self action:@selector(tapClose) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_grabber];

    _title = [[BKIOSNowMarquee alloc] init];
    [_words addSubview:_title];
    _subtitle = [UIButton buttonWithType:UIButtonTypeSystem];
    _subtitle.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    _subtitle.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _subtitle.tintColor = [UIColor colorWithWhite:1.0 alpha:0.66];
    [_subtitle addTarget:self action:@selector(tapSubtitle) forControlEvents:UIControlEventTouchUpInside];
    [_words addSubview:_subtitle];
    _more = [[BKIOSNowButton alloc] initWithPoints:17.0 weight:UIImageSymbolWeightSemibold];
    _more.showsMenuAsPrimaryAction = YES;
    _more.hidden = YES;
    UIView *moreDisc = [[UIView alloc] initWithFrame:CGRectMake(7, 7, 30, 30)];
    moreDisc.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    moreDisc.layer.cornerRadius = 15.0;
    moreDisc.userInteractionEnabled = NO;
    [_more insertSubview:moreDisc atIndex:0];
    [_words addSubview:_more];

    __weak typeof(self) weak = self;
    _slider = [[BKIOSNowSlider alloc] init];
    _slider.onMove = ^(double at) { (void)at; [weak showTimes]; };
    _slider.onSeek = ^(double at) { [weak tell:BK_NOW_SEEK item:0u option:0u seconds:at]; };
    [_times addSubview:_slider];
    _elapsed = [self timeLabel:NSTextAlignmentLeft];
    _left = [self timeLabel:NSTextAlignmentRight];
    _detail = [self timeLabel:NSTextAlignmentCenter];
    _detail.isAccessibilityElement = YES;

    _back = [[BKIOSNowButton alloc] initWithPoints:31.0 weight:UIImageSymbolWeightMedium];
    _play = [[BKIOSNowButton alloc] initWithPoints:46.0 weight:UIImageSymbolWeightBold];
    _forward = [[BKIOSNowButton alloc] initWithPoints:31.0 weight:UIImageSymbolWeightMedium];
    [_back addTarget:self action:@selector(tapBack) forControlEvents:UIControlEventTouchUpInside];
    [_play addTarget:self action:@selector(tapPlay) forControlEvents:UIControlEventTouchUpInside];
    [_forward addTarget:self action:@selector(tapForward) forControlEvents:UIControlEventTouchUpInside];
    for (UIView *v in @[_back, _play, _forward]) [_transport addSubview:v];

    _note = [UIButton buttonWithType:UIButtonTypeCustom];
    _note.hidden = YES;
    [_note addTarget:self action:@selector(tapNote) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_note];
    [self addInteraction:[UILargeContentViewerInteraction new]];
    bk_large_content(self, @"Now Playing", nil);
    bk_large_content(_grabber, @"Close", [UIImage systemImageNamed:@"chevron.down"]);
    bk_large_content(_subtitle, @"Artist", nil);
    bk_large_content(_more, @"More", [UIImage systemImageNamed:@"ellipsis"]);
    bk_large_content(_back, @"Previous", nil);
    bk_large_content(_play, @"Play", nil);
    bk_large_content(_forward, @"Next", nil);
    bk_large_content(_note, @"Note", nil);
    bk_large_content(_slider, @"Position", nil);

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pull:)];
    pan.delegate = self;
    pan.maximumNumberOfTouches = 1;
    [self addGestureRecognizer:pan];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(wake) name:UIApplicationWillEnterForegroundNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(contentSizeCategoryChanged:) name:UIContentSizeCategoryDidChangeNotification object:nil];
    return self;
}

- (void)contentSizeCategoryChanged:(NSNotification *)note {
    (void)note;
    _noteFitValid = NO;
    [self setNeedsLayout];
}

static UIFontMetrics *bk_now_metrics(UIFontTextStyle style) {
    static NSCache<NSString *, UIFontMetrics *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [[NSCache alloc] init]; });
    UIFontMetrics *m = [cache objectForKey:style];
    if (!m) {
        m = [UIFontMetrics metricsForTextStyle:style];
        [cache setObject:m forKey:style];
    }
    return m;
}

- (UILabel *)timeLabel:(NSTextAlignment)side {
    UILabel *l = [[UILabel alloc] init];
    l.textAlignment = side;
    l.textColor = [UIColor colorWithWhite:1.0 alpha:0.62];
    l.isAccessibilityElement = NO; // the slider says it
    [_times addSubview:l];
    return l;
}

- (void)tell:(uint32_t)what item:(uint32_t)item option:(uint32_t)option seconds:(double)s {
    if (_closed) return; // the app is taking it away
    BKIOSCanvasView *master = _master;
    BkWindowSlot *slot = master ? bk_slot_get(master.bkHandle) : NULL;
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_NOW_PLAYING;
    ev.a = what;
    ev.mods = what == BK_NOW_SEEK ? _track : _generation;
    ev.b = item;
    ev.c = option;
    ev.d = _surface;
    ev.x = (float)s;
    ev.timestamp_s = CACurrentMediaTime();
    bk_slot_push_event(slot, ev);
    [master requestDisplayLinkWake:YES];
}
- (void)knock:(UIImpactFeedbackStyle)style { bk_ios_tick(style == UIImpactFeedbackStyleMedium ? 0.65f : 0.35f, 0.5f); }
- (void)tapPlay { [self knock:UIImpactFeedbackStyleMedium]; [self tell:BK_NOW_PLAY item:0u option:0u seconds:0.0]; }
- (void)tapBack { [self knock:UIImpactFeedbackStyleLight]; [self tell:BK_NOW_BACK item:0u option:0u seconds:0.0]; }
- (void)tapForward { [self knock:UIImpactFeedbackStyleLight]; [self tell:BK_NOW_FORWARD item:0u option:0u seconds:0.0]; }
- (void)tapSubtitle { [self tell:BK_NOW_SUBTITLE item:0u option:0u seconds:0.0]; }
- (void)tapNote { [self tell:BK_NOW_NOTE item:0u option:0u seconds:0.0]; }
- (void)tapItem:(UIView *)b { [self knock:UIImpactFeedbackStyleLight]; [self tell:BK_NOW_ITEM item:(uint32_t)b.tag option:0u seconds:0.0]; }
- (UIView *)firstElement { return _title.label; }
- (BOOL)accessibilityPerformEscape { [self tapClose]; return YES; }
- (BOOL)accessibilityPerformMagicTap { [self tapPlay]; return YES; }
/// The app hears of it, and takes the player away if it wants to.
- (void)tapClose {
    [self tell:BK_NOW_CLOSE item:0u option:0u seconds:0.0];
}

// --- What it shows ---

- (void)syncConfig:(const BkNowPlayingConfig *)c items:(const BkNowPlayingItem *)items count:(size_t)count
           options:(const BkNowPlayingOption *)options optionCount:(size_t)optionCount
             marks:(const float *)marks markCount:(size_t)markCount
           strings:(const uint8_t *)strings length:(size_t)length {
#define BK_NOW_STR(f) bk_hosted_str(strings, length, c->f##_off, c->f##_len)
    BOOL was = (_flags & BK_NOW_IS_PLAYING) != 0u, plays = (c->flags & BK_NOW_IS_PLAYING) != 0u;
    _flags = c->flags;
    _generation = c->generation;
    if (_track != c->track) [_slider startOver];
    _track = c->track;
    _surface = _owner.bkSurfaceCanvas.bkSurfaceId;
    [_title setText:BK_NOW_STR(title) font:[self font:21.0 weight:UIFontWeightBold style:UIFontTextStyleTitle3] color:UIColor.whiteColor];
    NSString *sub = BK_NOW_STR(subtitle);
    if (![sub isEqualToString:_subtitle.currentTitle ?: @""]) [UIView performWithoutAnimation:^{
        [self->_subtitle setTitle:sub forState:UIControlStateNormal];
        [self->_subtitle layoutIfNeeded];
    }];
    UIFont *subFont = [self font:18.0 weight:UIFontWeightRegular style:UIFontTextStyleBody];
    if (!(_subtitle.titleLabel.font == subFont || [_subtitle.titleLabel.font isEqual:subFont])) {
        _subtitle.titleLabel.font = subFont;
        [self setNeedsLayout];
    }
    _subtitle.userInteractionEnabled = (c->flags & BK_NOW_SUBTITLE_TAPS) != 0u;
    _subtitle.accessibilityTraits = _subtitle.userInteractionEnabled ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText;
    _detail.text = BK_NOW_STR(detail);
    _length = c->length_s;
    _slider.length = c->length_s;
    _slider.at = c->at_s;
    _slider.canSeek = (c->flags & BK_NOW_CAN_SEEK) != 0u;
    _slider.marks = [NSData dataWithBytes:marks length:markCount * sizeof(float)];
    [self showTimes];
    [_play setSymbol:plays ? @"pause.fill" : @"play.fill" animated:YES];
    _play.accessibilityLabel = plays ? @"Pause" : @"Play";
    [_back setSymbol:BK_NOW_STR(back_sym) animated:YES];
    _back.accessibilityLabel = BK_NOW_STR(back_label);
    _back.hidden = _back.symbolName.length == 0;
    [_forward setSymbol:BK_NOW_STR(forward_sym) animated:YES];
    _forward.accessibilityLabel = BK_NOW_STR(forward_label);
    bk_large_content(self, _title.label.text.length ? _title.label.text : @"Now Playing", nil);
    bk_large_content(_subtitle, sub.length ? sub : @"Artist", nil);
    bk_large_content(_play, _play.accessibilityLabel, _play.glyph.image);
    bk_large_content(_back, _back.accessibilityLabel.length ? _back.accessibilityLabel : @"Previous", _back.glyph.image);
    bk_large_content(_forward, _forward.accessibilityLabel.length ? _forward.accessibilityLabel : @"Next", _forward.glyph.image);
    _forward.hidden = _forward.symbolName.length == 0;
    NSString *ph = BK_NOW_STR(placeholder);
    _placeholder.image = ph.length ? [UIImage systemImageNamed:ph withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:80.0 weight:UIImageSymbolWeightLight]] : nil;
    [self showNote:BK_NOW_STR(note) button:BK_NOW_STR(note_button)];
    [self showItems:items count:count options:options optionCount:optionCount strings:strings length:length];
    [self showVolume:(c->flags & BK_NOW_VOLUME) != 0u];
    [self takeArtwork:c->art_tex];
#undef BK_NOW_STR
    if (was != plays) [self wake];
}

- (UIFont *)font:(CGFloat)size weight:(UIFontWeight)weight style:(UIFontTextStyle)style {
    return [bk_now_metrics(style) scaledFontForFont:[UIFont systemFontOfSize:size weight:weight] compatibleWithTraitCollection:self.traitCollection];
}

- (void)showTimes {
    double at = _slider.at;
    NSString *elapsed = bk_now_clock(at);
    NSString *left = _length > 0.0 ? [@"\u2212" stringByAppendingString:bk_now_clock(_length - floor(at))] : @"";
    if (![_elapsed.text isEqualToString:elapsed]) _elapsed.text = elapsed;
    if (![_left.text isEqualToString:left]) _left.text = left;
    UIFont *f = [bk_now_metrics(UIFontTextStyleFootnote) scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightSemibold]
                                                              compatibleWithTraitCollection:self.traitCollection];
    if (!(_elapsed.font == f || [_elapsed.font isEqual:f])) _elapsed.font = _left.font = f;
    UIFont *detailFont = [self font:12.0 weight:UIFontWeightMedium style:UIFontTextStyleFootnote];
    if (!(_detail.font == detailFont || [_detail.font isEqual:detailFont])) _detail.font = detailFont;
    CGFloat a = _slider.held ? 1.0 : 0.62;
    UIColor *c = [UIColor colorWithWhite:1.0 alpha:a];
    if (!(_elapsed.textColor == c || [_elapsed.textColor isEqual:c])) _elapsed.textColor = _left.textColor = c;
}

static CGSize bk_now_note_size(NSAttributedString *t, CGFloat room) {
    CGSize s = [t boundingRectWithSize:CGSizeMake(room, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading context:nil].size;
    return CGSizeMake(ceil(s.width), ceil(s.height));
}

/// The longest start of `text` that fits with `tail` after it, without cutting a character in two. The shortest one if none fits.
static NSAttributedString *bk_now_note_cut(NSString *text, NSDictionary *look, NSAttributedString *tail, CGFloat room, CGFloat high) {
    NSAttributedString *(^cut)(NSUInteger) = ^NSAttributedString *(NSUInteger n) {
        NSUInteger end = NSMaxRange([text rangeOfComposedCharacterSequenceAtIndex:n - 1]);
        while (end > 0 && [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:[text characterAtIndex:end - 1]]) end--;
        NSMutableAttributedString *t = [[NSMutableAttributedString alloc] initWithString:[text substringToIndex:end] attributes:look];
        [t appendAttributedString:tail];
        return t;
    };
    if (!text.length) return tail;
    NSAttributedString *best = nil;
    NSUInteger lo = 1, hi = text.length;
    while (lo <= hi) {
        NSUInteger mid = lo + (hi - lo) / 2;
        NSAttributedString *t = cut(mid);
        if (bk_now_note_size(t, room).height <= high) { best = t; lo = mid + 1; } else hi = mid - 1;
    }
    return best ?: cut(1);
}

/// The note and its button on one line, or the button on a line of its own under a note that needs the room. A note that is
/// too tall for the picture ends in "…", so that its button always shows.
- (CGSize)fitNote:(CGFloat)wide height:(CGFloat)high {
    wide = fmax(34.0, wide);
    high = fmax(36.0, high);
    UIFont *plainFont = [self font:14.0 weight:UIFontWeightMedium style:UIFontTextStyleSubheadline];
    UIFont *boldFont = [self font:14.0 weight:UIFontWeightBold style:UIFontTextStyleSubheadline];
    UITraitCollection *traits = self.traitCollection;
    if (_noteFitValid && _noteFitWide == wide && _noteFitHigh == high
        && [_noteFitText isEqualToString:_noteText ?: @""] && [_noteFitButton isEqualToString:_noteButton ?: @""]
        && ((_noteFitPlainFont == plainFont) || [_noteFitPlainFont isEqual:plainFont])
        && ((_noteFitBoldFont == boldFont) || [_noteFitBoldFont isEqual:boldFont])
        && ((_noteFitTraits == traits) || [_noteFitTraits isEqual:traits])) {
        UIButtonConfiguration *cfg = _note.configuration;
        if (![cfg.attributedTitle isEqualToAttributedString:_noteFitTitle]) { cfg.attributedTitle = _noteFitTitle; _note.configuration = cfg; }
        return _noteFitSize;
    }
    CGFloat room = fmax(1.0, wide - 32.0), tall = high - 18.0;
    NSMutableParagraphStyle *middle = [[NSMutableParagraphStyle alloc] init];
    middle.alignment = NSTextAlignmentCenter;
    middle.lineBreakMode = NSLineBreakByWordWrapping;
    NSDictionary *plain = @{ NSFontAttributeName: plainFont, NSForegroundColorAttributeName: UIColor.whiteColor, NSParagraphStyleAttributeName: middle };
    NSDictionary *bold = @{ NSFontAttributeName: boldFont, NSForegroundColorAttributeName: UIColor.whiteColor, NSParagraphStyleAttributeName: middle };
    NSAttributedString *(^with)(NSString *, NSString *) = ^NSAttributedString *(NSString *text, NSString *gap) {
        NSMutableAttributedString *t = [[NSMutableAttributedString alloc] initWithString:[text stringByAppendingString:gap] attributes:plain];
        [t appendAttributedString:[[NSAttributedString alloc] initWithString:self->_noteButton attributes:bold]];
        return t;
    };
    BOOL (^fits)(NSAttributedString *) = ^BOOL(NSAttributedString *t) { return bk_now_note_size(t, room).height <= tall; };
    NSAttributedString *t;
    if (_noteButton.length) {
        t = with(_noteText, @"   ");
        if (bk_now_note_size(t, CGFLOAT_MAX).width > room) t = with(_noteText, @"\n");
        if (!fits(t)) t = bk_now_note_cut(_noteText, plain, with(@"…", @"\n"), room, tall);
        if (!fits(t)) t = [[NSAttributedString alloc] initWithString:_noteButton attributes:bold];
        if (!fits(t)) t = bk_now_note_cut(_noteButton, bold, [[NSAttributedString alloc] initWithString:@"…" attributes:bold], room, tall);
    } else {
        t = [[NSAttributedString alloc] initWithString:_noteText attributes:plain];
        if (!fits(t)) t = bk_now_note_cut(_noteText, plain, [[NSAttributedString alloc] initWithString:@"…" attributes:plain], room, tall);
    }
    UIButtonConfiguration *cfg = _note.configuration;
    if (![cfg.attributedTitle isEqualToAttributedString:t]) { cfg.attributedTitle = t; _note.configuration = cfg; }
    CGSize s = bk_now_note_size(t, room);
    CGSize size = CGSizeMake(fmin(wide, s.width + 34.0), fmin(high, fmax(36.0, s.height + 18.0)));
    _noteFitValid = YES;
    _noteFitWide = wide;
    _noteFitHigh = high;
    _noteFitText = [_noteText copy] ?: @"";
    _noteFitButton = [_noteButton copy] ?: @"";
    _noteFitPlainFont = plainFont;
    _noteFitBoldFont = boldFont;
    _noteFitTraits = traits;
    _noteFitTitle = t;
    _noteFitSize = size;
    return size;
}

- (void)showNote:(NSString *)note button:(NSString *)button {
    note = note ?: @"";
    button = button ?: @"";
    NSString *label = button.length ? [NSString stringWithFormat:@"%@, %@", note, button] : note;
    bk_large_content(_note, label.length ? label : @"Note", _note.currentImage);
    if (![_note.accessibilityLabel isEqualToString:label]) _note.accessibilityLabel = label;
    BOOL show = note.length > 0;
    BOOL same = [(_noteText ?: @"") isEqualToString:note] && [(_noteButton ?: @"") isEqualToString:button];
    BOOL needsLayout = NO;
    if (show) {
        if (!same) {
            _noteText = [note copy];
            _noteButton = [button copy];
            _noteFitValid = NO;
            needsLayout = YES;
        }
        if (!_note.configuration) {
            UIButtonConfiguration *cfg = nil;
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
            if (@available(iOS 26.0, *)) cfg = [UIButtonConfiguration glassButtonConfiguration];
#endif
            if (!cfg) { cfg = [UIButtonConfiguration filledButtonConfiguration]; cfg.baseBackgroundColor = [UIColor colorWithWhite:0.0 alpha:0.6]; }
            cfg.cornerStyle = UIButtonConfigurationCornerStyleFixed;
            cfg.background.cornerRadius = 18.0;
            cfg.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
            cfg.contentInsets = NSDirectionalEdgeInsetsMake(9, 16, 9, 16);
            cfg.titleLineBreakMode = NSLineBreakByWordWrapping;
            _note.configuration = cfg;
            needsLayout = YES;
        }
        BOOL interact = button.length > 0;
        if (_note.userInteractionEnabled != interact) _note.userInteractionEnabled = interact;
    }
    BOOL visible = !_note.hidden;
    if (show == visible) {
        if (needsLayout) [self setNeedsLayout];
        return;
    }
    CGAffineTransform small = bk_reduce_motion_enabled() ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.94, 0.94);
    if (show) { _note.hidden = NO; _note.alpha = 0.0; _note.transform = small; [self setNeedsLayout]; [self layoutIfNeeded]; }
    else if (needsLayout) [self setNeedsLayout];
    [UIView animateWithDuration:0.26 delay:0.0 usingSpringWithDamping:0.9 initialSpringVelocity:0.0 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState animations:^{
        self->_note.alpha = show ? 1.0 : 0.0;
        self->_note.transform = show ? CGAffineTransformIdentity : small;
    } completion:^(BOOL finished) { if (finished && !show) self->_note.hidden = YES; }];
}

- (UIMenu *)menuFor:(const BkNowPlayingItem *)it options:(const BkNowPlayingOption *)options count:(size_t)optionCount strings:(const uint8_t *)strings length:(size_t)length {
    NSMutableArray<UIMenuElement *> *groups = [NSMutableArray array];
    NSMutableArray<UIMenuElement *> *group = [NSMutableArray array];
    __weak typeof(self) weak = self;
    uint32_t item = it->id;
    for (uint32_t i = 0; i < it->option_count && it->first_option + i < optionCount; i++) {
        const BkNowPlayingOption *o = &options[it->first_option + i];
        NSString *sym = bk_hosted_str(strings, length, o->symbol_off, o->symbol_len);
        UIAction *a = [UIAction actionWithTitle:bk_hosted_str(strings, length, o->text_off, o->text_len) ?: @""
                                          image:sym.length ? [UIImage systemImageNamed:sym] : nil identifier:nil
                                        handler:^(UIAction *action) { (void)action; [weak tell:BK_NOW_ITEM item:item option:i seconds:0.0]; }];
        if ((o->flags & 1u) != 0u) a.state = UIMenuElementStateOn;
        if ((o->flags & 2u) != 0u) a.attributes = UIMenuElementAttributesDestructive;
        if ((o->flags & 4u) != 0u && group.count) {
            [groups addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:group]];
            group = [NSMutableArray array];
        }
        [group addObject:a];
    }
    if (!groups.count) return [UIMenu menuWithTitle:@"" children:group];
    [groups addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:group]];
    return [UIMenu menuWithTitle:@"" children:groups];
}

- (void)showItems:(const BkNowPlayingItem *)items count:(size_t)count options:(const BkNowPlayingOption *)options optionCount:(size_t)optionCount
          strings:(const uint8_t *)strings length:(size_t)length {
    // An open menu closes when it is replaced, so nothing is made anew that did not change.
    uint64_t h = 0xcbf29ce484222325ull;
    for (size_t i = 0; i < count; i++) {
        h = bk_hash_bytes_acc(h, &items[i].kind, 3 * sizeof(uint32_t));
        const uint32_t spans[6] = { items[i].symbol_off, items[i].symbol_len, items[i].text_off, items[i].text_len, items[i].label_off, items[i].label_len };
        for (int k = 0; k < 6; k += 2) if ((size_t)spans[k] + spans[k + 1] <= length) { h = bk_hash_bytes_acc(h, strings + spans[k], spans[k + 1]); h = bk_hash_bytes_acc(h, "|", 1); }
        for (uint32_t o = 0; o < items[i].option_count && items[i].first_option + o < optionCount; o++) {
            const BkNowPlayingOption *op = &options[items[i].first_option + o];
            h = bk_hash_bytes_acc(h, &op->flags, sizeof op->flags);
            const uint32_t words[4] = { op->symbol_off, op->symbol_len, op->text_off, op->text_len };
            for (int k = 0; k < 4; k += 2) if ((size_t)words[k] + words[k + 1] <= length) { h = bk_hash_bytes_acc(h, strings + words[k], words[k + 1]); h = bk_hash_bytes_acc(h, "|", 1); }
        }
    }
    if (h == _itemsHash && _itemViews) return;
    _itemsHash = h;
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    BOOL more = NO;
    for (size_t i = 0; i < count; i++) {
        const BkNowPlayingItem *it = &items[i];
        NSString *sym = bk_hosted_str(strings, length, it->symbol_off, it->symbol_len);
        NSString *text = bk_hosted_str(strings, length, it->text_off, it->text_len);
        NSString *label = bk_hosted_str(strings, length, it->label_off, it->label_len);
        if (it->kind == BK_NOW_KIND_MORE) {
            [_more setSymbol:sym.length ? sym : @"ellipsis" animated:NO];
            _more.accessibilityLabel = label;
            bk_large_content(_more, label.length ? label : @"More", _more.glyph.image);
            _more.menu = [self menuFor:it options:options count:optionCount strings:strings length:length];
            more = YES;
            continue;
        }
        UIView *v = nil;
        for (UIView *old in _itemViews) if ((uint32_t)old.tag == it->id) v = old;
        if (it->kind == BK_NOW_KIND_ROUTE) {
            if (!v || [v isKindOfClass:BKIOSNowButton.class]) v = [self makeRouteButton];
            if (!v) continue;
            v.accessibilityLabel = label;
        } else {
            BKIOSNowButton *b = [v isKindOfClass:BKIOSNowButton.class] ? (BKIOSNowButton *)v : nil;
            if (!b) {
                b = [[BKIOSNowButton alloc] initWithPoints:20.0 weight:UIImageSymbolWeightSemibold];
                [b addTarget:self action:@selector(tapItem:) forControlEvents:UIControlEventTouchUpInside];
            }
            [b setSymbol:text.length ? @"" : sym animated:YES];
            b.words.text = text;
            b.words.font = [UIFont monospacedDigitSystemFontOfSize:17.0 weight:UIFontWeightBold];
            b.lit = (it->flags & 1u) != 0u;
            b.enabled = (it->flags & 2u) == 0u;
            b.accessibilityLabel = label;
            b.accessibilityValue = text;
            b.accessibilityTraits = UIAccessibilityTraitButton | (b.lit ? UIAccessibilityTraitSelected : 0) | (b.enabled ? 0 : UIAccessibilityTraitNotEnabled);
            BOOL menu = it->kind == BK_NOW_KIND_MENU; // the same id may have been the other kind
            b.menu = menu ? [self menuFor:it options:options count:optionCount strings:strings length:length] : nil;
            b.showsMenuAsPrimaryAction = menu;
            v = b;
        }
        bk_large_content(v, label.length ? label : (text.length ? text : sym), sym.length ? [UIImage systemImageNamed:sym] : nil);
        v.tag = (NSInteger)it->id;
        [views addObject:v];
    }
    for (UIView *old in _itemViews) if (![views containsObject:old]) [old removeFromSuperview];
    for (UIView *v in views) if (v.superview != _items) [_items addSubview:v];
    _itemViews = views;
    _more.hidden = !more;
    [self setNeedsLayout];
}

/// The system's own button for AirPlay and other speakers. AVKit is loaded when the first one is made.
- (UIView *)makeRouteButton {
    (void)dlopen("/System/Library/Frameworks/AVKit.framework/AVKit", RTLD_LAZY);
    Class cls = NSClassFromString(@"AVRoutePickerView");
    UIView *v = cls ? [[cls alloc] initWithFrame:CGRectMake(0, 0, 44, 44)] : nil;
    v.tintColor = UIColor.whiteColor;
    @try { [v setValue:UIColor.whiteColor forKey:@"activeTintColor"]; } @catch (NSException *e) { (void)e; }
    return v;
}

/// The system's own volume slider, from MediaPlayer. A simulator has no volume, and shows a plain one in its place.
- (void)showVolume:(BOOL)on {
    if (on == (_volume != nil)) return;
    for (UIView *v in _volumeRow.subviews) [v removeFromSuperview];
    _volume = _quiet = _loud = nil;
    [self setNeedsLayout];
    if (!on) return;
#if TARGET_OS_SIMULATOR
    UISlider *s = [[UISlider alloc] init];
    s.value = 0.6f;
    _volume = s;
#else
    (void)dlopen("/System/Library/Frameworks/MediaPlayer.framework/MediaPlayer", RTLD_LAZY);
    Class cls = NSClassFromString(@"MPVolumeView");
    _volume = cls ? [[cls alloc] init] : nil;
    @try { [_volume setValue:@NO forKey:@"showsRouteButton"]; } @catch (NSException *e) { (void)e; }
#endif
    if (!_volume) return;
    for (UIView *v in [@[_volume] arrayByAddingObjectsFromArray:_volume.subviews]) if ([v isKindOfClass:UISlider.class]) {
        UISlider *sl = (UISlider *)v;
        sl.minimumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.86];
        sl.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.26];
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
        if (@available(iOS 26.0, *)) sl.sliderStyle = UISliderStyleThumbless;
#endif
    }
    UIImageSymbolConfiguration *sc = [UIImageSymbolConfiguration configurationWithPointSize:12.0 weight:UIImageSymbolWeightSemibold];
    _quiet = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"speaker.fill" withConfiguration:sc]];
    _loud = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"speaker.wave.3.fill" withConfiguration:sc]];
    for (UIView *v in @[_quiet, _loud]) { v.tintColor = [UIColor colorWithWhite:1.0 alpha:0.62]; v.contentMode = UIViewContentModeCenter; [_volumeRow addSubview:v]; }
    [_volumeRow addSubview:_volume];
    bk_large_content(_volume, @"Volume", [UIImage systemImageNamed:@"speaker.wave.2"]);
}

// --- Artwork and its colours ---

/// A texture of `side` pixels square, cut from the middle of the picture as the artwork's frame does.
static uint8_t *bk_now_pixels(CGImageRef img, size_t side) {
    uint8_t *px = calloc(side * side, 4);
    if (!px) return NULL;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(px, side, side, 8, side * 4, cs, (CGBitmapInfo)kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst);
    CGColorSpaceRelease(cs);
    if (!ctx) { free(px); return NULL; }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGFloat w = CGImageGetWidth(img), h = CGImageGetHeight(img), k = side / fmin(w, h);
    CGContextDrawImage(ctx, CGRectMake((side - w * k) * 0.5, (side - h * k) * 0.5, w * k, h * k), img);
    CGContextRelease(ctx);
    return px;
}
static id<MTLTexture> bk_now_texture(id<MTLDevice> device, const uint8_t *px, size_t side) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:side height:side mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [device newTextureWithDescriptor:d];
    [t replaceRegion:MTLRegionMake2D(0, 0, side, side) mipmapLevel:0 withBytes:px bytesPerRow:side * 4];
    return t;
}
/// The middle square of a picture, with smaller copies of itself so that it stays calm while it grows. Made without the GPU:
/// an episode ends and its artwork changes while the screen is off, and iOS ends an app that uses the GPU then.
static id<MTLTexture> bk_now_square(id<MTLDevice> device, id<MTLTexture> from) {
    MTLPixelFormat f = from.pixelFormat;
    if (f != MTLPixelFormatBGRA8Unorm && f != MTLPixelFormatBGRA8Unorm_sRGB && f != MTLPixelFormatRGBA8Unorm && f != MTLPixelFormatRGBA8Unorm_sRGB) return nil;
    NSUInteger side = from.width < from.height ? from.width : from.height;
    if (from.storageMode == MTLStorageModePrivate || side < 1 || side > 8192) return nil;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:side height:side mipmapped:YES];
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [device newTextureWithDescriptor:d];
    uint8_t *px = t ? malloc(side * side * 4) : NULL;
    if (!px) return nil;
    [from getBytes:px bytesPerRow:side * 4 fromRegion:MTLRegionMake2D((from.width - side) / 2, (from.height - side) / 2, side, side) mipmapLevel:0];
    for (NSUInteger level = 0, n = side;; level++) {
        [t replaceRegion:MTLRegionMake2D(0, 0, n, n) mipmapLevel:level withBytes:px bytesPerRow:n * 4];
        if (level + 1 >= t.mipmapLevelCount) break;
        // Each pixel of the next is four of this one. What is written is never ahead of what is read.
        NSUInteger half = n / 2;
        for (NSUInteger y = 0; y < half; y++) {
            const uint8_t *r0 = px + 2 * y * n * 4, *r1 = r0 + n * 4;
            uint8_t *w = px + y * half * 4;
            for (NSUInteger x = 0; x < half; x++) for (NSUInteger c = 0; c < 4; c++)
                w[x * 4 + c] = (uint8_t)((r0[x * 8 + c] + r0[x * 8 + 4 + c] + r1[x * 8 + c] + r1[x * 8 + 4 + c] + 2) / 4);
        }
        n = half;
    }
    free(px);
    return t;
}
/// The colours to swim in: the picture small and soft, richer than it is, and never so light that white text is lost on it.
static void bk_now_soften(uint8_t *px, size_t side) {
    size_t n = side * side;
    float *a = malloc(n * 3 * sizeof(float)), *b = malloc(n * 3 * sizeof(float));
    if (!a || !b) { free(a); free(b); return; }
    double sum = 0.0;
    for (size_t i = 0; i < n; i++) {
        float bl = px[i * 4] / 255.0f, g = px[i * 4 + 1] / 255.0f, r = px[i * 4 + 2] / 255.0f;
        float l = 0.2126f * r + 0.7152f * g + 0.0722f * bl;
        a[i * 3] = fmaxf(0.0f, l + (bl - l) * 1.5f); a[i * 3 + 1] = fmaxf(0.0f, l + (g - l) * 1.5f); a[i * 3 + 2] = fmaxf(0.0f, l + (r - l) * 1.5f);
        sum += l;
    }
    double avg = sum / (double)n;
    float k = (float)(avg > 0.38 ? 0.38 / avg : 1.0), up = (float)(avg < 0.12 ? 0.10 - avg * 0.5 : 0.0);
    int s = (int)side, rad = s / 7;
    for (int pass = 0; pass < 4; pass++) { // across, down, across, down
        BOOL down = (pass & 1) != 0;
        for (int y = 0; y < s; y++) for (int x = 0; x < s; x++) for (int c = 0; c < 3; c++) {
            float t = 0.0f;
            for (int o = -rad; o <= rad; o++) {
                int xx = down ? x : (x + o + s) % s, yy = down ? (y + o + s) % s : y;
                t += a[(yy * s + xx) * 3 + c];
            }
            b[(y * s + x) * 3 + c] = t / (float)(2 * rad + 1);
        }
        float *swap = a; a = b; b = swap;
    }
    for (size_t i = 0; i < n; i++) {
        float v[3], l;
        for (int c = 0; c < 3; c++) v[c] = a[i * 3 + c] * k + up;
        l = 0.2126f * v[2] + 0.7152f * v[1] + 0.0722f * v[0];
        float cap = l > 0.46f ? 0.46f / l : 1.0f;
        for (int c = 0; c < 3; c++) px[i * 4 + c] = (uint8_t)(255.0f * fminf(1.0f, v[c] * cap));
        px[i * 4 + 3] = 255;
    }
    free(a); free(b);
}

enum { BK_NOW_SMALL = 48 };

/// Dark, with a breath of the app's own colour: for an episode without a picture, and for a picture that cannot be read.
- (id<MTLTexture>)plainColours:(id<MTLDevice>)device {
    CGFloat r = 0.5, g = 0.5, b = 0.5, a = 1.0;
    [[self.tintColor resolvedColorWithTraitCollection:self.traitCollection] getRed:&r green:&g blue:&b alpha:&a];
    uint8_t px[BK_NOW_SMALL * BK_NOW_SMALL * 4];
    for (size_t i = 0; i < BK_NOW_SMALL * BK_NOW_SMALL; i++) {
        CGFloat k = 0.10 + 0.22 * (CGFloat)(i / BK_NOW_SMALL) / (CGFloat)BK_NOW_SMALL;
        px[i * 4] = (uint8_t)(255 * (0.08 + b * k)); px[i * 4 + 1] = (uint8_t)(255 * (0.08 + g * k)); px[i * 4 + 2] = (uint8_t)(255 * (0.08 + r * k)); px[i * 4 + 3] = 255;
    }
    return bk_now_texture(device, px, BK_NOW_SMALL);
}

- (void)takeArtwork:(uint32_t)tex {
    BKIOSCanvasView *master = _master;
    BkWindowSlot *slot = master ? bk_slot_get(master.bkHandle) : NULL;
    if (!slot || !slot->metal) return;
    id<MTLTexture> from = bk_metal_texture(slot->metal, tex);
    // Another picture can be given the number of one that was let go. One that is only gone stays as it is shown.
    if (_colNew && tex == _artTex && (!from || from == _artSeen)) return;
    id<MTLCommandQueue> queue = nil;
    (void)bk_metal_now_playing_pipeline(&queue);
    id<MTLDevice> device = queue.device;
    if (!device) return;
    _artTex = tex;
    _artSeen = _artNext = from;
    _artAsk++;
    _artTries = 0;
    if (!from) [self showArt:nil colours:[self plainColours:device]];
    else [self makeArt:device];
}

/// Makes what is asked for last. One picture is made at a time, and those that were passed over meanwhile never are.
- (void)makeArt:(id<MTLDevice>)device {
    id<MTLTexture> from = _artNext;
    if (_artBusy || !from) return;
    _artBusy = YES;
    uint32_t ask = _artAsk;
    __weak typeof(self) weakSelf = self;
    dispatch_block_t work = ^{
        CGImageRef img = bk_texture_copy_cgimage(from, 256u);
        uint8_t *soft = img ? bk_now_pixels(img, BK_NOW_SMALL) : NULL;
        CGImageRelease(img);
        id<MTLTexture> art = nil, colours = nil;
        if (soft) {
            bk_now_soften(soft, BK_NOW_SMALL);
            colours = bk_now_texture(device, soft, BK_NOW_SMALL);
            art = colours ? bk_now_square(device, from) : nil;
            free(soft);
        }
        dispatch_block_t show = ^{ [weakSelf madeArt:art colours:colours ask:ask device:device]; };
        if (NSThread.isMainThread) show(); else dispatch_async(dispatch_get_main_queue(), show);
    };
    // The first has to be there before anything moves. One that comes later must not hold up what moves.
    if (!_colNew) work(); else dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), work);
}

- (void)madeArt:(id<MTLTexture>)art colours:(id<MTLTexture>)colours ask:(uint32_t)ask device:(id<MTLDevice>)device {
    _artBusy = NO;
    if (ask != _artAsk) { [self makeArt:device]; return; }
    if (art) {
        _artNext = nil;
        [self showArt:art colours:colours];
        return;
    }
    // Short of memory, most likely. The last episode's picture would be wrong, so none is shown until it works.
    if (_artTries == 0) [self showArt:nil colours:[self plainColours:device]];
    if (++_artTries > 3) { _artNext = nil; return; }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)_artTries * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        BKIOSNowPlayingView *s = weakSelf;
        if (s && s->_artAsk == ask) [s makeArt:device];
    });
}

- (void)showArt:(id<MTLTexture>)art colours:(id<MTLTexture>)colours {
    BOOL first = _colNew == nil;
    _artOld = _hasArt ? _artNew : (art ?: _artNew);
    _colOld = first ? colours : _colNew;
    _hasArt = art != nil;
    if (art) _artNew = art;
    _colNew = colours;
    _artMix = first ? 1.0 : 0.0;
    _colorMix = first ? 1.0 : 0.0;
    _placeholder.hidden = _hasArt;
    [self wake];
}

// --- Where things go ---

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    if (b.size.width < 2.0 || b.size.height < 2.0) return;
    // The groups move with `transform`, so their places are set by centre and bounds
    UIEdgeInsets in = self.safeAreaInsets;
    CGRect area = UIEdgeInsetsInsetRect(b, in);
    BOOL wide = area.size.width > area.size.height * 1.12;
    CGFloat titleH = ceil([self font:21.0 weight:UIFontWeightBold style:UIFontTextStyleTitle3].lineHeight);
    CGFloat subH = ceil(_subtitle.titleLabel.font.lineHeight) + 4.0, timeH = ceil(_elapsed.font.lineHeight);
    CGFloat wordsH = titleH + subH, timesH = 22.0 + timeH, playH = 76.0, itemsH = 44.0, volumeH = 32.0;
    BOOL volume = _volume != nil;
    CGFloat rows = wordsH + timesH + playH + itemsH;
    CGFloat x, w, top, height, side;
    if (wide) {
        CGFloat half = b.size.width * 0.5;
        CGFloat lx = area.origin.x, lw = half - lx;
        CGFloat rw = CGRectGetMaxX(area) - half;
        side = floor(fmin(area.size.height - 56.0, lw - 56.0));
        _artPlace = CGRectMake(floor(lx + (lw - side) * 0.5) + 8.0, floor(area.origin.y + (area.size.height - side) * 0.5) + 4.0, side, side);
        w = floor(fmin(rw - 56.0, 460.0));
        x = floor(half + (rw - w) * 0.5);
        if (rows + volumeH + 90.0 > area.size.height) volume = NO;
        height = fmin(area.size.height - 24.0, fmax(side, rows + (volume ? volumeH : 0.0) + 84.0));
        height = fmin(height, rows + (volume ? volumeH : 0.0) + 150.0);
        top = floor(area.origin.y + (area.size.height - height) * 0.5) + 4.0;
    } else {
        CGFloat margin = area.size.width >= 500.0 ? 48.0 : area.size.width >= 385.0 ? 30.0 : 24.0;
        w = floor(fmin(area.size.width - 2.0 * margin, 520.0));
        x = floor(area.origin.x + (area.size.width - w) * 0.5);
        CGFloat above = 26.0, below = in.bottom > 0.0 ? 4.0 : 16.0;
        CGFloat need = rows + 4.0 * 14.0;
        CGFloat room = area.size.height - above - below;
        if (volume && room - need - volumeH - 14.0 < fmin(w, 250.0)) volume = NO;
        if (volume) need += volumeH + 14.0;
        side = floor(fmin(w, room - need));
        CGFloat spare = fmax(0.0, room - need - side);
        CGFloat artTop = above + floor(fmin(spare * 0.30, 34.0));
        _artPlace = CGRectMake(floor(area.origin.x + (area.size.width - side) * 0.5), area.origin.y + artTop, side, side);
        top = CGRectGetMaxY(_artPlace) + 14.0 + floor(fmin(spare * 0.24, 26.0));
        height = CGRectGetMaxY(area) - below - top;
    }
    CGFloat gaps = volume ? 4.0 : 3.0;
    CGFloat gap = fmax(4.0, (height - rows - (volume ? volumeH : 0.0)) / gaps);
    CGFloat y = top;
    CGRect (^row)(CGFloat) = ^CGRect(CGFloat h) { return CGRectMake(x, 0.0, w, h); };
    void (^put)(UIView *, CGFloat, CGFloat) = ^(UIView *v, CGFloat at, CGFloat h) {
        CGRect r = row(h);
        v.bounds = CGRectMake(0, 0, r.size.width, h);
        v.center = CGPointMake(CGRectGetMidX(r), at + h * 0.5);
    };
    put(_words, y, wordsH); y += wordsH + gap * 0.82;
    put(_times, y, timesH); y += timesH + gap;
    put(_transport, y, playH); y += playH + gap;
    if (volume) { put(_volumeRow, y, volumeH); y += volumeH + gap; }
    put(_items, wide ? y : fmin(y, top + height - itemsH), itemsH);
    _volumeRow.hidden = !volume;

    CGFloat moreW = _more.hidden ? 0.0 : 44.0;
    _title.frame = CGRectMake(0, 0, w - moreW - (moreW > 0.0 ? 8.0 : 0.0), titleH);
    _subtitle.frame = CGRectMake(0, titleH, _title.frame.size.width, subH);
    _more.frame = CGRectMake(w - 44.0 + 7.0, (wordsH - 44.0) * 0.5, 44.0, 44.0);
    _slider.frame = CGRectMake(0, 0, w, 18.0);
    CGFloat tw = fmin(110.0, w * 0.26);
    _elapsed.frame = CGRectMake(0, 22.0, tw, timeH);
    _left.frame = CGRectMake(w - tw, 22.0, tw, timeH);
    _detail.frame = CGRectMake(tw + 6.0, 22.0, w - 2.0 * tw - 12.0, timeH);
    CGFloat apart = fmin(118.0, w * 0.33);
    _play.frame = CGRectMake(w * 0.5 - 38.0, 0, 76.0, 76.0);
    _back.frame = CGRectMake(w * 0.5 - apart - 32.0, 6.0, 64.0, 64.0);
    _forward.frame = CGRectMake(w * 0.5 + apart - 32.0, 6.0, 64.0, 64.0);
    if (_volume) {
        _quiet.frame = CGRectMake(0, 0, 14.0, volumeH);
        _loud.frame = CGRectMake(w - 20.0, 0, 20.0, volumeH);
        CGFloat vh = 32.0;
        _volume.frame = CGRectMake(24.0, (volumeH - vh) * 0.5, w - 54.0, vh);
    }
    NSUInteger n = _itemViews.count;
    CGFloat iw = 56.0, span = n > 1 ? (w - iw) / (CGFloat)(n - 1) : 0.0;
    for (NSUInteger i = 0; i < n; i++) {
        CGFloat cx = n > 1 ? iw * 0.5 + span * (CGFloat)i : w * 0.5;
        // The outer ones line up with the text's edges
        if (n > 1 && i == 0) cx -= 14.0;
        if (n > 1 && i == n - 1) cx += 14.0;
        _itemViews[i].bounds = CGRectMake(0, 0, [_itemViews[i] isKindOfClass:BKIOSNowButton.class] ? iw : 44.0, 44.0);
        _itemViews[i].center = CGPointMake(cx, 22.0);
    }
    _grabber.bounds = CGRectMake(0, 0, 120.0, 32.0);
    _grabber.center = CGPointMake(CGRectGetMidX(b), area.origin.y + 10.0);
    [_grabber viewWithTag:1].center = CGPointMake(60.0, 16.0);
    if (_noteText.length) {
        CGSize ns = [self fitNote:side - 24.0 height:side - 28.0];
        _note.bounds = CGRectMake(0, 0, ns.width, ns.height);
    }
    _note.center = CGPointMake(CGRectGetMidX(_artPlace), CGRectGetMaxY(_artPlace) - _note.bounds.size.height * 0.5 - 14.0);

    CGFloat px = self.window ? self.window.screen.scale : self.traitCollection.displayScale;
    CGSize ds = CGSizeMake(ceil(b.size.width * px), ceil(b.size.height * px));
    BOOL sized = NO;
    if (!CGRectEqualToRect(_metal.frame, b) || !CGSizeEqualToSize(_metal.drawableSize, ds)) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _metal.frame = b;
        _metal.contentsScale = px;
        _metal.drawableSize = ds;
        [CATransaction commit];
        sized = YES;
    }
    [self place];
    // While it moves the next frame draws it anyway, and each drawing waits for the GPU's turn
    if (sized || !_link || _link.paused) [self draw];
}
- (void)safeAreaInsetsDidChange { [super safeAreaInsetsDidChange]; [self setNeedsLayout]; }

/// Where the bar is now. It moves when the device folds or turns while the player is open.
- (void)findBar {
    UIView *src = [_master.hostedBars accessoryZoomSourceView];
    BKIOSAccessoryContentView *acc = _master.hostedBars.accessoryView;
    if (_barView != src) { _barView.alpha = 1.0; _barView = src; }
    CGRect b = self.bounds;
    if (!src.window || src.bounds.size.width < 2.0) {
        // Nothing to come out of or to go back to: the foot of the screen
        if (CGRectIsEmpty(_bar)) _bar = CGRectMake(24.0, b.size.height - 90.0, b.size.width - 48.0, 48.0);
        _barArt = CGRectMake(_bar.origin.x + 10.0, _bar.origin.y + 7.0, 34.0, 34.0);
        return;
    }
    _bar = [src convertRect:src.bounds toView:self];
    _barRadius = _bar.size.height * 0.5;
    UIView *art = acc.artworkView.hidden ? acc.placeholderView : acc.artworkView;
    _barArt = art && !art.hidden ? [art convertRect:art.bounds toView:self] : CGRectMake(_bar.origin.x + 10.0, CGRectGetMidY(_bar) - 17.0, 34.0, 34.0);
}

/// The bar's own text and buttons, which go as it grows: the title in red, the subtitle in green and the buttons in blue.
/// Only their shapes, as a glass bar colours its text by itself. The artwork is not among them: it is on its way.
- (void)takeWords {
    BKIOSAccessoryContentView *acc = _master.hostedBars.accessoryView;
    id<MTLCommandQueue> queue = nil;
    CGFloat k = _metal.contentsScale;
    size_t w = (size_t)ceil(acc.bounds.size.width * k), h = (size_t)ceil(acc.bounds.size.height * k);
    _barWords = nil;
    if (!acc.window || w < 2 || h < 2 || w > 4096 || h > 1024 || !bk_metal_now_playing_pipeline(&queue)) return;
    uint8_t *all = calloc(w * h, 4), *one = malloc(w * h);
    CGColorSpaceRef none = NULL;
    NSArray<NSArray<UIView *> *> *kinds = @[@[acc.btn1, acc.btn2], @[acc.subtitleLabel], @[acc.titleLabel]];
    for (int i = 0; all && one && i < 3; i++) {
        memset(one, 0, w * h);
        CGContextRef ctx = CGBitmapContextCreate(one, w, h, 8, w, none, (CGBitmapInfo)kCGImageAlphaOnly);
        if (!ctx) break;
        CGContextTranslateCTM(ctx, 0.0, (CGFloat)h);
        CGContextScaleCTM(ctx, k, -k);
        for (UIView *v in kinds[(NSUInteger)i]) {
            if (v.hidden || v.alpha < 0.01) continue;
            CGContextSaveGState(ctx);
            CGContextTranslateCTM(ctx, v.frame.origin.x, v.frame.origin.y);
            [v.layer renderInContext:ctx];
            CGContextRestoreGState(ctx);
        }
        CGContextRelease(ctx);
        for (size_t j = 0; j < w * h; j++) all[j * 4 + (size_t)i] = one[j];
    }
    if (all && one) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        _barWords = [queue.device newTextureWithDescriptor:d];
        [_barWords replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:all bytesPerRow:w * 4];
        _wordsAt = [acc convertRect:acc.bounds toView:_barView];
    }
    free(all);
    free(one);
}

/// Puts the controls where the springs are.
- (void)place {
    double p = _top.x;
    CGFloat top = (1.0 - p) * _bar.origin.y;
    NSArray<UIView *> *groups = @[_words, _times, _transport, _volumeRow, _items];
    for (NSUInteger i = 0; i < groups.count; i++) {
        double from = 0.42 + 0.075 * (double)i;
        groups[i].alpha = bk_ramp(from, from + 0.30, p);
        groups[i].transform = CGAffineTransformMakeTranslation(0, fmax(0.0, top) + (1.0 - p) * (34.0 + 26.0 * (double)i));
    }
    _grabber.alpha = bk_ramp(0.90, 0.99, p);
    _grabber.transform = CGAffineTransformMakeTranslation(0, fmax(0.0, top));
    CGRect art = [self artRect];
    if (_note.hidden == NO) {
        if (!_note.layer.animationKeys.count) _note.alpha = bk_ramp(0.7, 1.0, p);
        _note.center = CGPointMake(CGRectGetMidX(art), CGRectGetMaxY(art) - _note.bounds.size.height * 0.5 - 14.0);
    }
    _placeholder.bounds = CGRectMake(0, 0, art.size.width * 0.42, art.size.height * 0.42);
    _placeholder.center = CGPointMake(CGRectGetMidX(art), CGRectGetMidY(art));
}

- (CGRect)artRect {
    double a = _artAt.x, k = bk_mix(1.0, _press.x, fmin(1.0, fmax(0.0, a)));
    CGFloat side = bk_mix(_barArt.size.width, _artPlace.size.width, a);
    // Up first and then across, on a curve like a thing that is thrown
    double across = a * a * (3.0 - 2.0 * fmin(1.0, fmax(0.0, a)));
    CGFloat cx = a > 1.0 ? CGRectGetMidX(_artPlace) : bk_mix(CGRectGetMinX(_barArt), CGRectGetMinX(_artPlace), across) + side * 0.5;
    CGFloat cy = bk_mix(CGRectGetMidY(_barArt), CGRectGetMidY(_artPlace), a);
    side = fmax(8.0, side * k);
    return CGRectMake(cx - side * 0.5, cy - side * 0.5, side, side);
}

- (void)draw {
    id<MTLCommandQueue> queue = nil;
    id<MTLRenderPipelineState> pipeline = bk_metal_now_playing_pipeline(&queue);
    if (!pipeline || !_colNew || !_wasShown || !self.window || _metal.drawableSize.width < 2.0) return;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) return;
    CGRect b = self.bounds;
    float k = (float)_metal.contentsScale;
    double p = _top.x;
    BOOL still = (_open || bk_reduce_motion_enabled()) && !_dragging && bk_spring_rests(_top, 1.0) && bk_spring_rests(_side, 1.0) && bk_spring_rests(_bottom, 1.0);
    CGFloat l = bk_mix(_bar.origin.x, 0.0, _side.x), r = bk_mix(CGRectGetMaxX(_bar), b.size.width, _side.x);
    CGFloat t = bk_mix(_bar.origin.y, 0.0, p), e = bk_mix(CGRectGetMaxY(_bar), b.size.height, _bottom.x);
    if (e < t + _bar.size.height * 0.7) e = t + _bar.size.height * 0.7;
    CGRect art = [self artRect];
    double speed = fmin(1.0, fabs(_top.v) / 5.0), out = 1.0 - fmin(1.0, fmax(0.0, p));
    BkNowPlayingUniforms u = {0};
    u.shape[0] = (float)l * k; u.shape[1] = (float)t * k; u.shape[2] = (float)r * k; u.shape[3] = (float)e * k;
    u.art[0] = (float)CGRectGetMinX(art) * k; u.art[1] = (float)CGRectGetMinY(art) * k; u.art[2] = (float)CGRectGetMaxX(art) * k; u.art[3] = (float)CGRectGetMaxY(art) * k;
    BOOL dark = _master.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    for (int i = 0; i < 3; i++) u.base[i] = dark ? 0.16f : 0.96f;
    // At the very end the bar itself comes through
    double own = bk_ramp(0.0, 0.012, p);
    u.base[3] = (float)own;
    // The artwork pushes them along as it grows
    CGRect words = CGRectOffset(_wordsAt, _bar.origin.x + fmax(0.0, CGRectGetMaxX(art) - CGRectGetMaxX(_barArt)), t);
    u.words[0] = (float)CGRectGetMinX(words) * k; u.words[1] = (float)CGRectGetMinY(words) * k; u.words[2] = (float)CGRectGetMaxX(words) * k; u.words[3] = (float)CGRectGetMaxY(words) * k;
    for (int i = 0; i < 3; i++) u.ink[i] = dark ? 1.0f : 0.0f;
    u.ink[3] = _barWords ? (float)(own * (1.0 - bk_ramp(0.04, 0.26, p))) : 0.0f;
    CGFloat tr = 0.0, tg = 0.0, tb = 0.0, ta = 1.0;
    [[_master.hostedBars.accessoryView.btn1.tintColor resolvedColorWithTraitCollection:_master.traitCollection] getRed:&tr green:&tg blue:&tb alpha:&ta];
    u.tint[0] = (float)tr; u.tint[1] = (float)tg; u.tint[2] = (float)tb;
    u.size[0] = (float)b.size.width * k; u.size[1] = (float)b.size.height * k;
    u.corner = still ? 0.0f : (float)bk_mix(_barRadius, 54.0, bk_ramp(0.0, 0.7, p)) * k;
    u.artCorner = (float)bk_mix(7.0, 14.0, fmin(1.0, fmax(0.0, _artAt.x))) * k;
    u.flood = (float)fmin(1.0, fmax(0.0, _flood.x));
    u.time = (float)fmod(_time, 3600.0);
    u.bulge = (float)(speed * 58.0 * (0.25 + 0.75 * bk_ramp(0.0, 0.2, out))) * k;
    if (still) u.bulge = 0.0f;
    u.bulgeX = (float)(_dragX > 0.0 ? _dragX : b.size.width * 0.5) * k;
    u.pinch = (float)(speed * 0.04 * out);
    u.shadow = (float)bk_ramp(0.25, 1.0, _artAt.x) * (float)bk_mix(0.55, 1.0, (_press.x - 0.76) / 0.24);
    u.dim = (float)(0.42 * bk_ramp(0.0, 0.8, p));
    u.artMix = (float)_artMix;
    u.colorMix = (float)_colorMix;
    u.rim = (float)(0.55 * bk_ramp(0.0, 0.10, p) * out);
    u.hasArt = _hasArt ? 1.0f : 0.0f;
    u.scale = k;

    if (_metal.opaque != still) _metal.opaque = still;
    id<CAMetalDrawable> drawable = [_metal nextDrawable];
    if (!drawable) return;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = drawable.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
    [enc setRenderPipelineState:pipeline];
    [enc setFragmentBytes:&u length:sizeof u atIndex:0];
    [enc setFragmentTexture:_artNew ?: _colNew atIndex:0];
    [enc setFragmentTexture:_artOld ?: _artNew ?: _colNew atIndex:1];
    [enc setFragmentTexture:_colNew atIndex:2];
    [enc setFragmentTexture:_colOld ?: _colNew atIndex:3];
    [enc setFragmentTexture:_barWords ?: _colNew atIndex:4];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
    [cb commit];
    [cb waitUntilScheduled]; // so that the controls and what is under them move in the same frame
    [drawable present];
}

// --- Moving ---

- (void)wake {
    if (!_wasShown || !self.window) return;
    if (!_link) {
        _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
        [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        _last = 0.0;
    }
    _link.preferredFrameRateRange = CAFrameRateRangeMake(80, 120, 120);
    _link.paused = NO;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) {
        [_link invalidate];
        _link = nil;
        _barView.alpha = 1.0;
        return;
    }
    if (_wasShown) { [self wake]; return; }
    _wasShown = YES;
    g_now_view = self;
    _open = YES;
    [self findBar];
    [self takeWords];
    if (bk_reduce_motion_enabled()) {
        _top.x = _side.x = _bottom.x = _artAt.x = _flood.x = 1.0;
        self.alpha = 0.0;
        [UIView animateWithDuration:0.25 animations:^{ self.alpha = 1.0; }];
    }
    _press.x = [self restingSize];
    if (g_now_lift.on) { _dragging = YES; _dragFrom = 0.0; _dragRawFrom = 0.0; _dragX = g_now_lift.x; [self liftMoved]; }
    [self setNeedsLayout];
    [self layoutIfNeeded];
    [self wake];
}

- (void)willMoveToWindow:(UIWindow *)w { [super willMoveToWindow:w]; if (!w) _barView.alpha = 1.0; }
- (void)dealloc { _barView.alpha = 1.0; [_link invalidate]; }

- (double)restingSize { return (_flags & BK_NOW_IS_PLAYING) != 0u ? 1.0 : 0.76; }

- (void)tick:(CADisplayLink *)link {
    // A frame that came late holds everything up for a moment, which is seen less than a jump
    double now = link.targetTimestamp, dt = _last > 0.0 ? fmin(1.0 / 55.0, fmax(1.0 / 240.0, now - _last)) : 1.0 / 120.0;
    _last = now;
    BOOL calm = bk_reduce_motion_enabled();
    double to = _open ? 1.0 : 0.0;
    if (_dragging) {
        // The top is where the finger is. The rest hangs on to it.
        bk_spring_step(&_side, _top.x, 0.26, 0.86, dt);
        bk_spring_step(&_bottom, _top.x, 0.30, 0.82, dt);
        bk_spring_step(&_artAt, _top.x, 0.30, 0.80, dt);
        bk_spring_step(&_flood, _top.x > 0.06 ? 1.0 : 0.0, 0.5, 1.0, dt);
        _top.v *= exp(-dt * 9.0);
    } else if (!calm) {
        if (_open) {
            bk_spring_step(&_top, to, 0.50, 0.86, dt);
            bk_spring_step(&_side, to, 0.36, 0.80, dt);
            bk_spring_step(&_bottom, to, 0.34, 0.95, dt);
            bk_spring_step(&_artAt, to, 0.54, 0.76, dt);
            bk_spring_step(&_flood, to, 0.46, 1.0, dt);
        } else {
            bk_spring_step(&_top, to, 0.42, 0.84, dt);
            bk_spring_step(&_side, to, 0.48, 0.80, dt);
            bk_spring_step(&_bottom, to, 0.50, 0.90, dt);
            bk_spring_step(&_artAt, to, 0.42, 0.84, dt);
            bk_spring_step(&_flood, _top.x < 0.42 ? 0.0 : 1.0, 0.26, 1.0, dt);
        }
    } else if (_open) {
        // Let go of half way: back to its place without a bounce
        BkSpring *all[] = {&_top, &_side, &_bottom, &_artAt, &_flood};
        for (int i = 0; i < 5; i++) bk_spring_step(all[i], 1.0, 0.36, 1.0, dt);
    } else {
        _top.v = 0.0;
        if (self.alpha > 0.0) self.alpha = fmax(0.0, self.alpha - dt / 0.22);
    }
    bk_spring_step(&_press, [self restingSize], calm ? 0.2 : 0.46, calm ? 1.0 : 0.66, dt);
    _artMix = fmin(1.0, _artMix + dt / 0.35);
    _colorMix = fmin(1.0, _colorMix + dt / 0.9);
    if (_artMix >= 1.0) { _artOld = nil; if (!_hasArt) _artNew = nil; }
    if (_colorMix >= 1.0) _colOld = nil;

    BOOL there = _open && !_dragging && bk_spring_rests(_top, 1.0) && bk_spring_rests(_side, 1.0) && bk_spring_rests(_bottom, 1.0) && bk_spring_rests(_artAt, 1.0) && bk_spring_rests(_flood, 1.0);
    BOOL rests = there && bk_spring_rests(_press, [self restingSize]) && _artMix >= 1.0 && _colorMix >= 1.0;
    // The current is quick while things move, and settles
    double flow = there ? 1.0 : 3.2;
    _time += dt * flow;
    if (!_open && !_dragging) {
        BOOL back = calm ? self.alpha <= 0.0 : bk_spring_rests(_top, 0.0) && bk_spring_rests(_side, 0.0) && bk_spring_rests(_bottom, 0.0) && bk_spring_rests(_artAt, 0.0);
        // The last hundredths are not seen, and the bar should answer again
        if (!calm && fabs(_top.x) < 0.004 && fabs(_top.v) < 0.12 && fabs(_side.x) < 0.01 && fabs(_artAt.x) < 0.01 && _flood.x < 0.04) back = YES;
        if (back) { [self finish]; return; }
    }
    if (_top.x < 0.98) [self findBar];
    _barView.alpha = calm ? 1.0 - self.alpha : 1.0 - bk_ramp(0.0, 0.012, _top.x);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self place];
    [self draw];
    [CATransaction commit];
    if (self.isUp != _reported) { _reported = _owner.bkPlayerIsUp = self.isUp; [_owner.bkSheetNav setNeedsStatusBarAppearanceUpdate]; }
    if (rests) {
        BOOL flows = (_flags & BK_NOW_IS_PLAYING) != 0u && !calm && !NSProcessInfo.processInfo.lowPowerModeEnabled && !_owner.presentedViewController && !_owner.bkSheetNav.presentedViewController;
        if (flows) link.preferredFrameRateRange = CAFrameRateRangeMake(20, 30, 30);
        else { link.paused = YES; _last = 0.0; }
    }
}

/// The status bar is over it, and not over the page behind it.
- (BOOL)isUp { return _top.x > 0.93; }

- (void)finish {
    [_link invalidate];
    _link = nil;
    _barView.alpha = 1.0;
    dispatch_block_t done = _closed;
    _closed = nil;
    BKIOSHostedSheetVC *owner = _owner;
    if (done) { done(); return; }
    // Closed by hand: the app hears of it as it does of a sheet that was swiped away
    owner.userDismissed = YES;
    [owner restoreModalHiddenView];
    [owner.bkSheetNav.presentingViewController dismissViewControllerAnimated:NO completion:^{
        [owner.bkMasterCanvas requestDisplayLinkWake:YES];
    }];
}

/// The app took it away. `done` is called once, also if a finger is closing it already.
- (void)closeThen:(dispatch_block_t)done {
    _closed = [done copy];
    self.userInteractionEnabled = NO;
    // The bar may be another size than it was, or say something else
    [self findBar];
    [self takeWords];
    _open = NO;
    _dragging = NO;
    if (!_link) { _wasShown = YES; }
    if (!self.window) { [self finish]; return; }
    [self wake];
}

// --- By hand ---

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    (void)g;
    return ![touch.view isDescendantOfView:_slider] && ![touch.view isDescendantOfView:_volumeRow] && (_flags & BK_NOW_CAN_PULL) != 0u;
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g {
    if (![g isKindOfClass:UIPanGestureRecognizer.class]) return YES;
    CGPoint v = [(UIPanGestureRecognizer *)g velocityInView:self];
    return !_open || _top.x < 0.97 || (v.y > 0.0 && fabs(v.y) > fabs(v.x));
}
- (void)moveTop:(double)p velocity:(double)v {
    // Raw finger progress -> C1 rubber-band soft boundary at [0, 1] (matches UIScrollView).
    double x = p;
    if (x < 0.0) _top.x = -bk_now_rubber(-x, 1.0);
    else if (x > 1.0) _top.x = 1.0 + bk_now_rubber(x - 1.0, 1.0);
    else _top.x = x;
    _top.v = v;
    [self wake];
}
- (void)letTopGo:(double)v {
    _dragging = NO;
    _top.v = fmin(20.0, fmax(-20.0, v));
    // Apple `.normal` momentum projection (0.499 s), then nearest endpoint.
    double projected = _top.x + bk_now_project(_top.v, 0.998);
    _open = projected > 0.5;
    if ((_flags & BK_NOW_CAN_PULL) == 0u) _open = YES; // a short pull at the bar opened it all the same
    if (_closed) _open = NO; // the app already took it away
    [self wake];
}
- (void)pull:(UIPanGestureRecognizer *)g {
    if (_closed) return;
    double way = fmax(120.0, _bar.origin.y);
    double v = -[g velocityInView:self].y / way;
    switch (g.state) {
        case UIGestureRecognizerStateBegan: {
            [self findBar];
            [self takeWords];
            _dragFrom = _top.x;
            // Catch mid-bounce without a jump: invert the rubber band to seed raw finger travel.
            if (_top.x < 0.0) _dragRawFrom = -bk_now_rubber_inv(-_top.x, 1.0);
            else if (_top.x > 1.0) _dragRawFrom = 1.0 + bk_now_rubber_inv(_top.x - 1.0, 1.0);
            else _dragRawFrom = _top.x;
            _dragging = YES;
            _dragX = [g locationInView:self].x;
            [self wake];
            break;
        }
        case UIGestureRecognizerStateChanged:
            _dragX = bk_mix(_dragX, [g locationInView:self].x, 0.35);
            [self moveTop:_dragRawFrom - [g translationInView:self].y / way velocity:v];
            break;
        case UIGestureRecognizerStateEnded: [self letTopGo:v]; break;
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: [self letTopGo:0.0]; break;
        default: break;
    }
}
/// The finger that pulled the bar up moved on.
- (void)liftMoved {
    double way = fmax(120.0, _bar.origin.y), v = -g_now_lift.vy / way;
    if (!_dragging) return;
    _dragX = g_now_lift.x;
    if (g_now_lift.ended) { g_now_lift.on = NO; [self letTopGo:v]; return; }
    [self moveTop:-g_now_lift.dy / way velocity:v]; // below the bar it pulls against the finger, as `pull:` does
}
@end

/// The bar is pulled up. The app hears of it first, and shows the player a moment later: it goes to the finger then.
static void bk_now_lift(UIPanGestureRecognizer *g) {
    UIView *w = g.view.window;
    if (!w) return;
    if (g.state == UIGestureRecognizerStateBegan) { g_now_lift.on = YES; g_now_lift.ended = NO; }
    if (!g_now_lift.on) return;
    g_now_lift.dy = [g translationInView:w].y;
    g_now_lift.vy = [g velocityInView:w].y;
    g_now_lift.x = [g locationInView:w].x;
    if (g.state == UIGestureRecognizerStateCancelled || g.state == UIGestureRecognizerStateFailed) g_now_lift.vy = 0.0;
    if (g.state != UIGestureRecognizerStateBegan && g.state != UIGestureRecognizerStateChanged) {
        g_now_lift.ended = YES;
        // Whatever opened was not the full player
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (g_now_lift.ended) g_now_lift.on = NO; });
    }
    [g_now_view liftMoved];
}

void bk_now_playing_sync(uint64_t handle, uint32_t surface_id, const BkNowPlayingConfig *cfg,
                         const BkNowPlayingItem *items, size_t item_count,
                         const BkNowPlayingOption *options, size_t option_count,
                         const float *marks, size_t mark_count,
                         const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || !cfg) return;
    BKIOSHostedSheetVC *owner = [slot->canvas hostedSheetWithSurface:surface_id];
    if (!owner) return;
    BKIOSNowPlayingView *v = owner.bkNowPlaying;
    if (!v) {
        v = [[BKIOSNowPlayingView alloc] initWithFrame:owner.view.bounds];
        v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        v.master = slot->canvas;
        v.owner = owner;
        owner.bkNowPlaying = v;
        owner.bkSurfaceCanvas.hidden = YES;
        [owner.view addSubview:v];
    }
    [v syncConfig:cfg items:items count:item_count options:options optionCount:option_count marks:marks markCount:mark_count strings:strings length:strings_len];
}
