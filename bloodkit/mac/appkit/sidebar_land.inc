// ----------------------------------------------------------------------------
// How a dragged row or card lands: it is pulled into its place and pressed home, the dashes close around it, and the rows
// beside it give way.
//
// AppKit carries the picture while the button is down. After that it is ours: one thing goes all the way from the hand to
// its place, with the speed of the hand and in the shape it will have there. The motion is worked out beforehand and Core
// Animation plays it, so what the app does with the move can't hold it up.
// ----------------------------------------------------------------------------

static const double BKLandPull = 0.13;       // seconds until it is there
static const double BKLandPress = 0.025;     // how much smaller it gets when it is pressed home
static const double BKLandGive = 1.0;        // points that the rows beside it give way
static const double BKLandHandSpeed = 420.0; // points a second, the most that is taken over from the hand
static const CGFloat BKLandChip = 34.0;      // the width of a row that goes into a folder: its symbol is left
static const double BKLandStep = 1.0 / 120.0;

/// Its size in the hand.
static CGFloat bk_drag_grow(void) { return bk_reduce_motion_enabled() ? 1.0 : 1.05; }

/// A spring by how long it seems to take and how much it bounces, as SwiftUI has them.
typedef struct { double at, to, v, k, d; } BKLandSpring;
static BKLandSpring bk_land_spring(double at, double to, double v, double seconds, double bounce) {
    double w = 2.0 * M_PI / (seconds * 1.2);
    return (BKLandSpring){at, to, v, w * w, 2.0 * (1.0 - bounce) * w};
}
static double bk_land_go(BKLandSpring *s, double dt) {
    int n = (int)ceil(dt / 0.001);
    double h = dt / n;
    for (int i = 0; i < n; i++) {
        s->v += (-s->k * (s->at - s->to) - s->d * s->v) * h;
        s->at += s->v * h;
    }
    return s->at;
}
/// A spring at rest that gets a push and goes `far` before it comes back.
static BKLandSpring bk_land_push(double far) {
    BKLandSpring s = bk_land_spring(0.0, 0.0, 0.0, 0.26, 0.35);
    s.v = far * sqrt(s.k) / 0.478;
    return s;
}
static double bk_land_ramp(double from, double to, double v) {
    double t = fmin(1.0, fmax(0.0, (v - from) / (to - from)));
    return t * t * (3.0 - 2.0 * t);
}
static double bk_land_mix(double a, double b, double t) { return a + (b - a) * t; }

static void bk_land_play(CALayer *layer, NSString *path, NSArray *values) {
    CAKeyframeAnimation *a = [CAKeyframeAnimation animationWithKeyPath:path];
    a.values = values;
    a.duration = fmax(BKLandStep, (double)(values.count - 1u) * BKLandStep);
    [layer addAnimation:a forKey:[@"bk.land." stringByAppendingString:path]];
}

/// One part of the picture, a symbol or a text: how it is in a row and how it is on a card.
@interface BKSidebarLandPart : NSObject
@property (nonatomic, strong) CALayer *row, *card; // the same one when it doesn't change
@property (nonatomic, assign) NSPoint rowAt, cardAt; // from the lower left corner of its shape
@property (nonatomic, assign) BOOL icon;
@end
@implementation BKSidebarLandPart
@end

/// The window the picture is in while it lands, for it may start outside of the sidebar. To put a window on the screen takes
/// longer than a frame, so this one is there from the start of the drag, too small to be seen or to be dropped on.
@interface BKSidebarStage : NSPanel
- (instancetype)initAbove:(NSWindow *)window;
- (void)leave;
@end
@implementation BKSidebarStage
- (instancetype)initAbove:(NSWindow *)window {
    self = [super initWithContentRect:NSMakeRect(NSMidX(window.frame), NSMidY(window.frame), 1.0, 1.0)
                            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    if (!self) return nil;
    self.releasedWhenClosed = NO;
    self.opaque = NO;
    self.backgroundColor = NSColor.clearColor;
    self.hasShadow = NO;
    self.ignoresMouseEvents = YES;
    self.hidesOnDeactivate = NO;
    self.animationBehavior = NSWindowAnimationBehaviorNone;
    self.excludedFromWindowsMenu = YES;
    self.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
    self.accessibilityElement = NO;
    NSView *v = [[NSView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 1.0, 1.0)];
    v.layer = [CALayer layer];
    v.wantsLayer = YES;
    self.contentView = v;
    [window addChildWindow:self ordered:NSWindowAbove];
    return self;
}
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
- (NSRect)constrainFrameRect:(NSRect)r toScreen:(NSScreen *)screen { (void)screen; return r; }
- (void)leave {
    [self.parentWindow removeChildWindow:self];
    [self orderOut:nil];
}
@end

/// The picture on its way from the hand to its place.
@interface BKSidebarLanding : NSObject
/// `row` and `card` are its parts in both shapes, `held` is where it is on the screen, without the growth.
- (instancetype)initOn:(BKSidebarStage *)stage fill:(NSColor *)fill dark:(BOOL)dark rtl:(BOOL)rtl scale:(CGFloat)scale
                   row:(NSArray<NSDraggingImageComponent *> *)row size:(NSSize)rowSize
                  card:(NSArray<NSDraggingImageComponent *> *)card size:(NSSize)cardSize
                  held:(NSRect)held shape:(double)shape shift:(CGFloat)shift velocity:(NSPoint)velocity;
/// Goes to `place` on the screen, as a card or a row. Answers the seconds until it is there.
- (double)pullTo:(NSRect)place asCard:(BOOL)asCard;
/// Goes into the row whose symbol has its middle at `symbol`, and is gone there.
- (double)pullInto:(NSPoint)symbol;
/// It is there, and what it was a picture of stands below it. `ring` closes, on the screen; an empty one doesn't.
- (void)settleWithRing:(NSRect)ring radius:(CGFloat)radius accent:(NSColor *)accent;
/// It has no way to go: it only fades.
- (void)fadeAt:(NSRect)place asCard:(BOOL)asCard;
- (void)stop;
@end

@implementation BKSidebarLanding {
    BKSidebarStage *_stage;
    CALayer *_body, *_back;
    NSArray<BKSidebarLandPart *> *_parts;
    NSSize _row, _card;
    BKLandSpring _x, _top, _shape, _shift, _chip, _lift, _press; // left and upper edge on the screen, card or row, indent
    BOOL _inside;
}

- (instancetype)initOn:(BKSidebarStage *)stage fill:(NSColor *)fill dark:(BOOL)dark rtl:(BOOL)rtl scale:(CGFloat)scale
                   row:(NSArray<NSDraggingImageComponent *> *)row size:(NSSize)rowSize
                  card:(NSArray<NSDraggingImageComponent *> *)card size:(NSSize)cardSize
                  held:(NSRect)held shape:(double)shape shift:(CGFloat)shift velocity:(NSPoint)velocity {
    self = [super init];
    if (!self) return nil;
    _stage = stage;
    _row = rowSize;
    _card = cardSize;
    double (^kept)(double) = ^(double v) { return BKLandHandSpeed * tanh(v / BKLandHandSpeed); };
    _x = bk_land_spring(NSMinX(held), NSMinX(held), kept(velocity.x), BKLandPull, 0.0);
    _top = bk_land_spring(NSMaxY(held), NSMaxY(held), kept(velocity.y), BKLandPull, 0.0);
    _shape = bk_land_spring(shape, shape, 0.0, BKLandPull, 0.0);
    _shift = bk_land_spring(shift, 0.0, 0.0, BKLandPull, 0.0);
    _chip = bk_land_spring(0.0, 0.0, 0.0, BKLandPull * 2.0, 0.0);
    _lift = bk_land_spring(1.0, 1.0, 0.0, 0.15, 0.0);
    _press = bk_land_push(0.0);

    _body = [CALayer layer];
    _back = [CALayer layer];
    _back.backgroundColor = fill.CGColor;
    _back.cornerCurve = kCACornerCurveContinuous;
    _back.shadowColor = NSColor.blackColor.CGColor;
    _back.shadowOpacity = dark ? 0.55f : 0.28f;
    _back.shadowRadius = 4.5;
    _back.shadowOffset = CGSizeMake(0.0, -3.0);
    [_body addSublayer:_back];
    NSMutableArray<BKSidebarLandPart *> *parts = [NSMutableArray array];
    // Texts are held at the edge they begin or end at: a name is as wide as it needs to be in a row, and wraps on a card
    double (^edge)(NSDraggingImageComponent *) = ^double(NSDraggingImageComponent *c) {
        if ([c.key isEqualToString:NSDraggingImageComponentIconKey]) return 0.5;
        return [c.key isEqualToString:NSDraggingImageComponentLabelKey] != rtl ? 0.0 : 1.0;
    };
    CALayer *(^layer)(NSDraggingImageComponent *) = ^CALayer *(NSDraggingImageComponent *c) {
        NSImage *img = c.contents;
        CALayer *l = [CALayer layer];
        l.contents = (__bridge id)[img CGImageForProposedRect:NULL context:nil hints:nil];
        l.contentsScale = scale;
        l.bounds = CGRectMake(0.0, 0.0, c.frame.size.width, c.frame.size.height);
        l.anchorPoint = CGPointMake(edge(c), 0.5);
        [self->_body addSublayer:l];
        return l;
    };
    NSPoint (^spot)(NSDraggingImageComponent *) = ^(NSDraggingImageComponent *c) { return NSMakePoint(NSMinX(c.frame) + edge(c) * NSWidth(c.frame), NSMidY(c.frame)); };
    for (NSDraggingImageComponent *r in row) {
        BKSidebarLandPart *p = [BKSidebarLandPart new];
        p.icon = [r.key isEqualToString:NSDraggingImageComponentIconKey];
        p.rowAt = p.cardAt = spot(r);
        p.row = p.card = layer(r);
        for (NSDraggingImageComponent *c in card) {
            if (![c.key isEqualToString:r.key]) continue;
            p.cardAt = spot(c);
            if (!p.icon) p.card = layer(c);
        }
        [parts addObject:p];
    }
    _parts = parts;
    return self;
}

- (void)openAround:(NSRect)place {
    NSRect all = NSInsetRect(NSUnionRect(NSMakeRect(_x.at, _top.at - _card.height, _row.width, _card.height), place), -48.0, -48.0);
    [CATransaction begin];
    [CATransaction setDisableActions:YES]; // or it would fade in
    [_stage setFrame:NSIntegralRect(all) display:NO];
    [_stage.contentView.layer addSublayer:_body];
    [CATransaction commit];
}

/// Plays on from where it is, for as long as `more` says, and leaves everything as it is then. Answers how long that is.
- (double)playWhile:(BOOL (^)(double t))more {
    NSMutableArray *at = [NSMutableArray array], *size = [NSMutableArray array], *grow = [NSMutableArray array], *seen = [NSMutableArray array];
    NSMutableArray *mid = [NSMutableArray array], *round = [NSMutableArray array];
    NSMutableArray<NSMutableArray *> *partAt = [NSMutableArray array], *rowSeen = [NSMutableArray array], *cardSeen = [NSMutableArray array];
    for (NSUInteger i = 0u; i < _parts.count; i++) {
        [partAt addObject:[NSMutableArray array]];
        [rowSeen addObject:[NSMutableArray array]];
        [cardSeen addObject:[NSMutableArray array]];
    }
    NSPoint o = _stage.frame.origin;
    double t = 0.0;
    for (;; t += BKLandStep) {
        double c = fmin(1.0, fmax(0.0, _shape.at)), q = fmin(1.0, fmax(0.0, _chip.at)), lift = fmin(1.0, fmax(0.0, _lift.at));
        double w = bk_land_mix(bk_land_mix(_row.width, _card.width, c), BKLandChip, q), h = bk_land_mix(_row.height, _card.height, c);
        [at addObject:[NSValue valueWithPoint:NSMakePoint(_x.at + w * 0.5 - o.x, _top.at - h * 0.5 - o.y)]];
        [size addObject:[NSValue valueWithRect:NSMakeRect(0.0, 0.0, w, h)]];
        [mid addObject:[NSValue valueWithPoint:NSMakePoint(w * 0.5, h * 0.5)]];
        [round addObject:@(bk_land_mix(BKSidebarRowRadius, BKSidebarCardRadius, c))];
        [grow addObject:@(bk_land_mix(1.0, bk_drag_grow(), lift) * bk_land_mix(1.0, 0.6, bk_land_ramp(0.5, 1.0, q)) * (1.0 - _press.at))];
        [seen addObject:@((_inside ? 1.0 : lift) * (1.0 - bk_land_ramp(0.78, 0.985, q)))];
        for (NSUInteger i = 0u; i < _parts.count; i++) {
            BKSidebarLandPart *p = _parts[i];
            NSPoint m = NSMakePoint(bk_land_mix(p.rowAt.x + _shift.at, p.cardAt.x, c), bk_land_mix(p.rowAt.y, p.cardAt.y, c));
            if (p.icon) m.x = bk_land_mix(m.x, BKLandChip * 0.5, q);
            [partAt[i] addObject:[NSValue valueWithPoint:m]];
            double words = p.icon ? 1.0 : 1.0 - bk_land_ramp(0.0, 0.4, q);
            [rowSeen[i] addObject:@(p.row == p.card ? words : words * (1.0 - bk_land_ramp(0.0, 0.55, c)))];
            [cardSeen[i] addObject:@(words * bk_land_ramp(0.45, 1.0, c))];
        }
        if (!more(t)) break;
        BKLandSpring *all[] = {&_x, &_top, &_shape, &_shift, &_chip, &_lift, &_press};
        for (size_t i = 0u; i < sizeof all / sizeof *all; i++) bk_land_go(all[i], BKLandStep);
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _body.position = [at.lastObject pointValue];
    _body.bounds = [size.lastObject rectValue];
    _body.transform = CATransform3DMakeScale([grow.lastObject doubleValue], [grow.lastObject doubleValue], 1.0);
    _body.opacity = [seen.lastObject floatValue];
    _back.position = [mid.lastObject pointValue];
    _back.bounds = [size.lastObject rectValue];
    _back.cornerRadius = [round.lastObject doubleValue];
    for (NSUInteger i = 0u; i < _parts.count; i++) {
        BKSidebarLandPart *p = _parts[i];
        p.row.position = p.card.position = [partAt[i].lastObject pointValue];
        if (p.card != p.row) p.card.opacity = [cardSeen[i].lastObject floatValue];
        p.row.opacity = [rowSeen[i].lastObject floatValue];
    }
    if (at.count > 1u) {
        bk_land_play(_body, @"position", at);
        bk_land_play(_body, @"bounds", size);
        bk_land_play(_body, @"transform.scale", grow);
        bk_land_play(_body, @"opacity", seen);
        bk_land_play(_back, @"position", mid);
        bk_land_play(_back, @"bounds", size);
        bk_land_play(_back, @"cornerRadius", round);
        for (NSUInteger i = 0u; i < _parts.count; i++) {
            BKSidebarLandPart *p = _parts[i];
            bk_land_play(p.row, @"position", partAt[i]);
            bk_land_play(p.row, @"opacity", rowSeen[i]);
            if (p.card == p.row) continue;
            bk_land_play(p.card, @"position", partAt[i]);
            bk_land_play(p.card, @"opacity", cardSeen[i]);
        }
    }
    [CATransaction commit];
    return t;
}

/// On the screen before AppKit takes its own picture away.
- (void)show {
    [_stage displayIfNeeded];
    [CATransaction flush];
}

- (double)pullTo:(NSRect)place asCard:(BOOL)asCard {
    _x.to = NSMinX(place);
    _top.to = NSMaxY(place);
    _shape.to = asCard ? 1.0 : 0.0;
    double from = hypot(_x.to - _x.at, _top.to - _top.at);
    [self openAround:place];
    double t = [self playWhile:^BOOL(double at) {
        double far = hypot(self->_x.to - self->_x.at, self->_top.to - self->_top.at);
        return far > fmax(1.0, from * 0.05) && at < BKLandPull * 1.3;
    }];
    [self show];
    return t;
}

- (double)pullInto:(NSPoint)symbol {
    _inside = YES;
    _x.to = symbol.x - BKLandChip * 0.5;
    _top.to = symbol.y + _row.height * 0.5;
    _shape.to = 0.0;
    _chip.to = 1.0;
    [self openAround:NSMakeRect(_x.to, _top.to - _row.height, _row.width, _row.height)];
    double t = [self playWhile:^BOOL(double at) { return self->_chip.at < 0.85 && at < 0.6; }];
    [self show];
    return t;
}

- (void)settleWithRing:(NSRect)ring radius:(CGFloat)radius accent:(NSColor *)accent {
    if (!_stage) return;
    if (!NSIsEmptyRect(ring)) {
        if (!_inside) _press = bk_land_push(BKLandPress);
        ring = NSInsetRect(NSOffsetRect(ring, -_stage.frame.origin.x, -_stage.frame.origin.y), 1.0, 1.0);
        CGPathRef path = CGPathCreateWithRoundedRect(ring, radius, radius, NULL);
        NSMutableArray *open = [NSMutableArray array], *shut = [NSMutableArray array], *line = [NSMutableArray array];
        for (double t = 0.0; t < 0.38 + BKLandStep; t += BKLandStep) {
            double gone = 1.0 - bk_land_ramp(0.1, 0.38, t), closed = bk_land_ramp(0.0, 0.07, t);
            [open addObject:@(gone * (1.0 - closed))];
            [shut addObject:@(gone * closed)];
            [line addObject:@(1.25 + 0.5 * closed)];
        }
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        for (int solid = 0; solid < 2; solid++) {
            CAShapeLayer *l = [CAShapeLayer layer];
            l.path = path;
            l.lineWidth = solid ? 1.75 : 1.25;
            if (!solid) l.lineDashPattern = @[@4, @3];
            l.strokeColor = [accent colorWithAlphaComponent:solid ? 1.0 : 0.65].CGColor;
            l.fillColor = solid ? NULL : [accent colorWithAlphaComponent:0.16].CGColor;
            l.opacity = 0.0f;
            [_stage.contentView.layer addSublayer:l];
            bk_land_play(l, @"opacity", solid ? shut : open);
            if (solid) bk_land_play(l, @"lineWidth", line);
        }
        [CATransaction commit];
        CGPathRelease(path);
    }
    if (!_inside) _lift.to = 0.0;
    [self playWhile:^BOOL(double at) { return self->_inside ? self->_chip.at < 0.99 : at < 0.38; }];
    [self closeAfter:0.4];
}

- (void)fadeAt:(NSRect)place asCard:(BOOL)asCard {
    _x.at = _x.to = NSMinX(place);
    _top.at = _top.to = NSMaxY(place);
    _shape.at = _shape.to = asCard ? 1.0 : 0.0;
    _x.v = _top.v = _shift.at = 0.0;
    _lift.to = 0.0;
    [self openAround:place];
    [self playWhile:^BOOL(double at) { return at < 0.2; }];
    [self show];
    [self closeAfter:0.22];
}

- (void)closeAfter:(double)seconds {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self stop]; });
}

- (void)stop {
    [_stage leave];
    _stage = nil;
}
@end

/// The layer of a view. AppKit gives a new row its own only when it draws it, which is too late to move it.
static CALayer *bk_land_layer(NSView *v) {
    if (!v.layer) v.wantsLayer = YES;
    return v.layer;
}

/// Presses a row or a card in and lets it come back.
static void bk_land_press(NSView *v) {
    CALayer *l = bk_land_layer(v);
    if (!l) return;
    BKLandSpring s = bk_land_push(BKLandPress);
    CGFloat mx = (0.5 - l.anchorPoint.x) * l.bounds.size.width, my = (0.5 - l.anchorPoint.y) * l.bounds.size.height;
    NSMutableArray *values = [NSMutableArray array];
    for (double t = 0.0; t < 0.5; t += BKLandStep) {
        double k = 1.0 - s.at;
        CATransform3D m = CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(mx, my, 0.0), k, k, 1.0), -mx, -my, 0.0);
        [values addObject:[NSValue valueWithCATransform3D:m]];
        bk_land_go(&s, BKLandStep);
    }
    bk_land_play(l, @"transform", values);
}

/// Pushes `v` away by `x` and `y`, in its superview's directions, and lets it come back.
static void bk_land_give(NSView *v, double x, double y) {
    CALayer *l = bk_land_layer(v);
    if (!l || hypot(x, y) < 0.05) return;
    BKLandSpring s = bk_land_push(1.0);
    NSMutableArray *values = [NSMutableArray array];
    for (double t = 0.0; t < 0.5; t += BKLandStep) {
        [values addObject:[NSValue valueWithCATransform3D:CATransform3DMakeTranslation(x * s.at, y * s.at, 0.0)]];
        bk_land_go(&s, BKLandStep);
    }
    bk_land_play(l, @"transform", values);
}
