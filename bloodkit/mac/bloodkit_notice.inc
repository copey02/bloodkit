#import <objc/runtime.h>

// Called on the main queue only when the path snapshot changes.
void bk_network_changed(void) {
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        BkWindowSlot *slot = &g_slots[i];
        if (!slot->in_use || slot->is_headless) continue;
        bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_WAKE, .d = (uint32_t)slot->handle});
        [slot->canvas requestDisplayLinkWake:YES];
    }
}

// Notices: up to three cards over the bottom of a page, the newest one lowest. A window keeps one center for them. A card stays
// the same view for as long as its key is on screen, and every animation starts from what can be seen at that moment, so a
// notice can change, make room or be caught by a finger at any time.

static const NSUInteger BK_NOTICE_MOST = 3;
static const CGFloat BK_NOTICE_GAP = 8.0;
static const CGFloat BK_NOTICE_EDGE = 16.0;       // to the bottom of the page, or to the bar there
static const CGFloat BK_NOTICE_CLEAR_GAP = 12.0;  // to what the page itself has at its bottom

typedef NS_OPTIONS(NSUInteger, BKNoticePause) {
    BKNoticePauseHover = 1u << 0,
    BKNoticePauseDrag = 1u << 1,
    BKNoticePauseAway = 1u << 2,  // the person went to another app or window
};

@class BKNotice;

@interface BKNoticeCenter : NSObject
@property (nonatomic) uint64_t handle;
@property (nonatomic, readonly) NSMutableArray<BKNotice *> *stack; // the oldest one first; none that is on its way out
@property (nonatomic) CGFloat clearance;
@property (nonatomic) BKNoticePause pauses; // the time of every notice stands still while there is one
#if TARGET_OS_IPHONE
@property (nonatomic) CFTimeInterval keyboardMovesUntil;
#endif
@end

static char noticeKey;

static BKNoticeCenter *bk_notice_center(BkWindowSlot *slot) {
    return slot && slot->window ? objc_getAssociatedObject(slot->window, &noticeKey) : nil;
}

static void bk_notice_reflow(BkWindowSlot *slot, BOOL animated);

#if TARGET_OS_IPHONE
// UIButton measures its title as one line. This one is as tall as the lines its title wraps to.
@interface BKNoticeButton : UIButton
@property (nonatomic) CGSize measured;
@end

@implementation BKNoticeButton
- (CGSize)intrinsicContentSize {
    CGSize size = [self.titleLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    CGFloat width = CGRectGetWidth(self.bounds);
    if (width > 0 && width < size.width) size.height = [self.titleLabel sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)].height;
    return self.measured = CGSizeMake(ceil(size.width), ceil(size.height));
}
- (void)layoutSubviews {
    [super layoutSubviews];
    // The width or the text size changed.
    CGSize old = self.measured;
    if (!CGSizeEqualToSize(old, self.intrinsicContentSize)) [self invalidateIntrinsicContentSize];
    // A title with more lines than there is room for ends in an ellipsis, not outside the button.
    self.titleLabel.frame = CGRectIntersection(self.titleLabel.frame, self.bounds);
}
@end

// As wide as a notice can be where it is now, also when its text needs less.
@interface BKNoticeRoom : UIView
@end

@interface BKNotice : UIStackView <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UILabel *label;
@property (nonatomic, strong) BKNoticeButton *button;
@property (nonatomic, strong) UIImageView *symbol;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UIVisualEffectView *glass;
@property (nonatomic, strong) BKNoticeRoom *room;
@property (nonatomic, strong) NSLayoutConstraint *messageLine;
@property (nonatomic, strong) NSLayoutConstraint *barLimit;
@property (nonatomic, strong) NSLayoutConstraint *keyboardLimit;
@property (nonatomic, strong) NSLayoutConstraint *clearLimit;
#else
@interface BKNotice : NSStackView <NSGestureRecognizerDelegate>
@property (nonatomic, strong) NSTextField *label;
@property (nonatomic, strong) NSButton *button;
@property (nonatomic, strong) NSImageView *symbol;
@property (nonatomic, strong) NSProgressIndicator *spinner;
@property (nonatomic, strong) NSVisualEffectView *glass;
@property (nonatomic, strong) NSTrackingArea *hoverArea;
@property (nonatomic, strong) NSLayoutConstraint *horizontal;
@property (nonatomic, strong) NSLayoutConstraint *columnWidth;
@property (nonatomic) BOOL slides; // to the place the next layout gives it
@property (nonatomic) BOOL wheels; // two fingers on the trackpad pull it
@property (nonatomic) CGPoint wheel;
@property (nonatomic) CGFloat wheelSpeed;
@property (nonatomic) NSTimeInterval wheelTime;
#endif
@property (nonatomic, strong) NSArray<NSLayoutConstraint *> *place;
@property (nonatomic, strong) NSLayoutConstraint *bottom;
@property (nonatomic, weak) BKNotice *under; // the newer one it stands on
@property (nonatomic) uint64_t handle;
@property (nonatomic) uint32_t requestID;
@property (nonatomic) uint32_t flags;
@property (nonatomic, copy) NSString *key;
@property (nonatomic) BOOL comes;   // its first layout lets it in
@property (nonatomic) BOOL leaves;  // it answered; what is left of it can't be pressed or read
@property (nonatomic) CGPoint held; // how far it was from its place as it was caught
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic) NSTimeInterval left;
- (void)finish:(BOOL)accepted;
- (void)finish:(BOOL)accepted toward:(CGPoint)way speed:(CGPoint)speed;
- (void)runTime;
- (void)stopTime;
@end

// --- Motion ---

// A card that is `x` and `y` away from its place and `scale` as large, around its middle. AppKit's layers turn around a corner.
static CATransform3D bk_notice_pose(CALayer *layer, CGFloat x, CGFloat y, CGFloat scale) {
    CGFloat cx = (0.5 - layer.anchorPoint.x) * CGRectGetWidth(layer.bounds);
    CGFloat cy = (0.5 - layer.anchorPoint.y) * CGRectGetHeight(layer.bounds);
    CATransform3D t = CATransform3DMakeTranslation(x + cx * (1.0 - scale), y + cy * (1.0 - scale), 0.0);
    return CATransform3DScale(t, scale, scale, 1.0);
}

// How far the middle of the card is from its place right now.
static CGPoint bk_notice_offset(CALayer *layer) {
    CALayer *shown = layer.presentationLayer ?: layer;
    CATransform3D t = shown.transform;
    CGFloat cx = (0.5 - layer.anchorPoint.x) * CGRectGetWidth(layer.bounds);
    CGFloat cy = (0.5 - layer.anchorPoint.y) * CGRectGetHeight(layer.bounds);
    return CGPointMake(t.m41 - cx * (1.0 - t.m11), t.m42 - cy * (1.0 - t.m22));
}

// From what is on screen, or from `start`, to `end`. `speed` is a finger's, in points a second. Returns how long it takes.
static NSTimeInterval bk_notice_move(BKNotice *notice, const CATransform3D *start, CATransform3D end, float startOpacity, float opacity,
                                     CGFloat response, CGFloat damping, CGPoint speed) {
    CALayer *layer = notice.layer;
    CALayer *shown = layer.presentationLayer ?: layer;
    CATransform3D from = start ? *start : shown.transform;
    float fromOpacity = startOpacity >= 0.0f ? startOpacity : shown.opacity;
    CGFloat dx = end.m41 - from.m41, dy = end.m42 - from.m42;
    CASpringAnimation *move = [CASpringAnimation animationWithKeyPath:@"transform"];
    move.mass = 1.0;
    move.stiffness = pow(2.0 * M_PI / response, 2.0);
    move.damping = 4.0 * M_PI * damping / response;
    CGFloat way = dx * dx + dy * dy;
    move.initialVelocity = way > 1.0 ? MAX(-20.0, MIN(20.0, (speed.x * dx + speed.y * dy) / way)) : 0.0;
    move.duration = MIN(move.settlingDuration, 0.8);
    move.fromValue = [NSValue valueWithCATransform3D:from];
    move.toValue = [NSValue valueWithCATransform3D:end];
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(fromOpacity);
    fade.toValue = @(opacity);
    fade.duration = 0.15;
    fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.transform = end;
    layer.opacity = opacity;
    [CATransaction commit];
    // Less motion: it appears and disappears where it is
    if (bk_reduce_motion_enabled()) [layer removeAnimationForKey:@"bkMove"];
    else [layer addAnimation:move forKey:@"bkMove"];
    if (fabsf(fromOpacity - opacity) > 0.001f) [layer addAnimation:fade forKey:@"bkFade"];
    else [layer removeAnimationForKey:@"bkFade"];
    return move.duration;
}

@implementation BKNoticeCenter
- (instancetype)initWithSlot:(BkWindowSlot *)slot {
    if (!(self = [super init])) return nil;
    _handle = slot->handle;
    _stack = [NSMutableArray array];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    // Only somebody who goes away stops the time: a window that was never in front lets its notices go as usual
#if TARGET_OS_IPHONE
    [nc addObserver:self selector:@selector(wentAway:) name:UIApplicationWillResignActiveNotification object:nil];
    [nc addObserver:self selector:@selector(cameBack:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [nc addObserver:self selector:@selector(keyboardMoves:) name:UIKeyboardWillChangeFrameNotification object:nil];
#else
    [nc addObserver:self selector:@selector(wentAway:) name:NSWindowDidResignKeyNotification object:slot->window];
    [nc addObserver:self selector:@selector(cameBack:) name:NSWindowDidBecomeKeyNotification object:slot->window];
#endif
    return self;
}
- (void)wentAway:(NSNotification *)note { (void)note; self.pauses |= BKNoticePauseAway; }
- (void)cameBack:(NSNotification *)note { (void)note; self.pauses &= ~BKNoticePauseAway; }
- (void)setPauses:(BKNoticePause)pauses {
    BOOL ran = !_pauses;
    _pauses = pauses;
    if (ran == !pauses) return;
    for (BKNotice *notice in _stack) { if (pauses) [notice stopTime]; else [notice runTime]; }
}
#if TARGET_OS_IPHONE
// The notice goes along with the keyboard instead of after it.
- (void)keyboardMoves:(NSNotification *)note {
    if (!_stack.count) return;
    NSTimeInterval duration = [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    NSUInteger curve = [note.userInfo[UIKeyboardAnimationCurveUserInfoKey] unsignedIntegerValue];
    if (duration <= 0.0) return;
    _keyboardMovesUntil = CACurrentMediaTime() + duration + 0.05;
    UIView *host = _stack.lastObject.superview;
    [UIView animateWithDuration:duration delay:0.0
                        options:(curve << 16) | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ [host layoutIfNeeded]; } completion:nil];
}
#endif
@end

#if !TARGET_OS_IPHONE
// Stands for all notices of a canvas: they are read through it, and what is brought forward goes below it. It shows nothing.
@interface BKNoticeGroup : NSView
@property (nonatomic, weak) BKNoticeCenter *center;
@property (nonatomic, strong) NSArray<NSLayoutConstraint *> *place;
@end

@implementation BKNoticeGroup
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (BOOL)isAccessibilityElement { return NO; }
- (NSArray *)accessibilityChildren {
    NSMutableArray *all = [NSMutableArray array];
    for (BKNotice *notice in _center.stack) [all addObjectsFromArray:NSAccessibilityUnignoredChildrenForOnlyChild(notice)];
    return all;
}
- (id)accessibilityHitTest:(NSPoint)point {
    if (!self.window) return nil;
    NSPoint local = [self.superview convertPoint:[self.window convertPointFromScreen:point] fromView:nil];
    for (BKNotice *notice in _center.stack.reverseObjectEnumerator)
        if (NSPointInRect(local, notice.frame)) return [notice accessibilityHitTest:point];
    return nil;
}
@end
#endif

@implementation BKNotice

// --- What it says ---

- (void)showText:(NSString *)text action:(NSString *)action symbolName:(NSString *)name flags:(uint32_t)flags {
    self.flags = flags;
    BOOL failed = (flags & BK_NOTICE_FLAG_ERROR) != 0, spins = (flags & BK_NOTICE_FLAG_SPINNER) != 0;
    if (!name.length && failed) name = @"exclamationmark.triangle.fill";
#if TARGET_OS_IPHONE
    self.label.text = text;
    [self.button setTitle:action forState:UIControlStateNormal];
    UIImage *image = name.length && !spins ? [UIImage systemImageNamed:name] : nil;
    if (image && !self.symbol) {
        self.symbol = [UIImageView new];
        self.symbol.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleBody];
        self.symbol.adjustsImageSizeForAccessibilityContentSizeCategory = YES;
        self.symbol.contentMode = UIViewContentModeCenter;
        [self.symbol setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [self.symbol setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [self insertArrangedSubview:self.symbol atIndex:0];
    }
    self.symbol.tintColor = failed ? UIColor.systemRedColor : UIColor.secondaryLabelColor;
    if (spins && !self.spinner) {
        self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [self insertArrangedSubview:self.spinner atIndex:0];
    }
    if (spins) [self.spinner startAnimating]; else [self.spinner stopAnimating];
    [self arrange];
#else
    self.label.stringValue = text;
    self.button.title = action;
    NSImage *image = name.length && !spins ? [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil] : nil;
    if (image && !self.symbol) {
        self.symbol = [NSImageView new];
        self.symbol.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:14.0 weight:NSFontWeightMedium];
        [self.symbol setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [self insertArrangedSubview:self.symbol atIndex:0];
    }
    self.symbol.contentTintColor = failed ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
    if (spins && !self.spinner) {
        self.spinner = [NSProgressIndicator new];
        self.spinner.style = NSProgressIndicatorStyleSpinning;
        self.spinner.controlSize = NSControlSizeSmall;
        [self insertArrangedSubview:self.spinner atIndex:0];
    }
    if (spins) [self.spinner startAnimation:nil]; else [self.spinner stopAnimation:nil];
#endif
    self.symbol.image = image;
    self.symbol.hidden = !image;
    self.spinner.hidden = !spins;
    self.button.hidden = !action.length;
}

// The same card with other words: they fade over while the card stays where it is.
- (void)changeText:(NSString *)text action:(NSString *)action symbolName:(NSString *)name flags:(uint32_t)flags {
    [self showText:text action:action symbolName:name flags:flags];
    NSArray *parts = @[self.label, self.button, self.symbol ?: self.label, self.spinner ?: self.label];
#if TARGET_OS_IPHONE
    for (UIView *part in parts) {
#else
    for (NSView *part in parts) {
#endif
        CATransition *fade = [CATransition animation];
        fade.type = kCATransitionFade;
        fade.duration = 0.14;
        [part.layer addAnimation:fade forKey:@"bkWords"];
    }
}

// --- Its time ---

- (void)runTime {
    [self.timer invalidate];
    self.timer = nil;
    BKNoticeCenter *center = bk_notice_center(bk_slot_get(self.handle));
    if (self.leaves || (self.flags & BK_NOTICE_FLAG_STICKY) || center.pauses) return;
    __weak BKNotice *weakSelf = self;
    self.timer = [NSTimer timerWithTimeInterval:self.left repeats:NO block:^(NSTimer *timer) {
        (void)timer;
        BKNotice *notice = weakSelf;
        notice.timer = nil;
        if (![notice isBeingRead]) { [notice finish:NO]; return; }
        notice.left = 2.0;
        [notice runTime];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
}
- (void)stopTime {
    if (!self.timer) return;
    // Whoever comes back gets a moment to look at it
    self.left = MAX(1.0, self.timer.fireDate.timeIntervalSinceNow);
    [self.timer invalidate];
    self.timer = nil;
}
// VoiceOver or the keyboard is on it.
- (BOOL)isBeingRead {
#if TARGET_OS_IPHONE
    id element = UIAccessibilityIsVoiceOverRunning() ? UIAccessibilityFocusedElement(UIAccessibilityNotificationVoiceOverIdentifier) : nil;
    return [element isKindOfClass:UIView.class] && [element isDescendantOfView:self];
#else
    NSResponder *first = self.window.isKeyWindow ? self.window.firstResponder : nil;
    return [first isKindOfClass:NSView.class] && [(NSView *)first isDescendantOf:self];
#endif
}

// --- Its end ---

- (void)answer:(BOOL)accepted {
    BkWindowSlot *slot = bk_slot_get(self.handle);
    if (!slot) return;
    if (self.requestID & BK_NOTICE_UNDO) {
        // The step's own message arrives through BK_EV_UNDO, as it does for Cmd-Z.
        if (accepted) bk_undo_perform(self.handle);
    } else {
        bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_ALERT_RESULT, .a = accepted, .b = self.requestID,
                                         .d = (uint32_t)self.handle});
    }
    [slot->canvas requestDisplayLinkWake:YES];
}
- (void)finish:(BOOL)accepted {
    [self finish:accepted toward:CGPointMake(0.0, 8.0) speed:CGPointZero];
}
// It answers at once. Only the picture of it is still there for a moment, and moves by `way`.
- (void)finish:(BOOL)accepted toward:(CGPoint)way speed:(CGPoint)speed {
    BkWindowSlot *slot = bk_slot_get(self.handle);
    BKNoticeCenter *center = bk_notice_center(slot);
    if (self.leaves || ![center.stack containsObject:self]) return;
    self.leaves = YES;
    [self.timer invalidate];
    self.timer = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [center.stack removeObjectIdenticalTo:self];
    // It takes the pointer along
    center.pauses &= ~(BKNoticePauseHover | BKNoticePauseDrag);
    if (self.superview && self.window) {
        // The others move without it
        CGFloat bottom = CGRectGetMaxY(self.frame) - CGRectGetHeight(self.superview.bounds);
#if TARGET_OS_IPHONE
        bottom = self.center.y + CGRectGetHeight(self.bounds) / 2.0 - CGRectGetHeight(self.superview.bounds);
        self.barLimit.active = self.keyboardLimit.active = self.clearLimit.active = NO;
        self.userInteractionEnabled = NO;
        self.accessibilityElementsHidden = YES;
#endif
        self.bottom.active = NO;
        self.bottom = [self.bottomAnchor constraintEqualToAnchor:self.superview.bottomAnchor constant:bottom];
        self.bottom.active = YES;
        CGPoint at = bk_notice_offset(self.layer);
        BOOL thrown = fabs(way.x) > 1.0;
        NSTimeInterval time = bk_notice_move(self, NULL, bk_notice_pose(self.layer, at.x + way.x, at.y + way.y, thrown ? 1.0 : 0.97),
                                             -1.0f, 0.0f, thrown ? 0.3 : 0.2, 1.0, speed);
        __weak BKNotice *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MIN(time, thrown ? 0.3 : 0.2) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf removeFromSuperview];
        });
        // Out of sight for good, whichever of the two animations ends last
        self.layer.opacity = 0.0f;
    } else [self removeFromSuperview];
    bk_notice_reflow(slot, YES);
    [self answer:accepted];
}
- (void)activateNotice:(id)sender {
    (void)sender;
    [self finish:YES];
}
// The step this notice offers to undo is no longer the latest one.
- (void)undoStackMoved:(NSNotification *)note {
    (void)note;
    [self finish:NO];
}
- (void)watchUndo:(NSUndoManager *)manager {
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSNotificationName moved in @[NSUndoManagerDidUndoChangeNotification, NSUndoManagerDidRedoChangeNotification]) {
        [nc removeObserver:self name:moved object:nil];
        if (manager) [nc addObserver:self selector:@selector(undoStackMoved:) name:moved object:manager];
    }
}

// --- A finger, a mouse or two fingers on the trackpad ---

- (void)grab {
    // Wherever it is on its way, it is held there
    self.held = bk_notice_offset(self.layer);
    CALayer *shown = self.layer.presentationLayer ?: self.layer;
    float opacity = shown.opacity;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.transform = bk_notice_pose(self.layer, self.held.x, self.held.y, 1.0);
    self.layer.opacity = opacity;
    [self.layer removeAnimationForKey:@"bkMove"];
    [self.layer removeAnimationForKey:@"bkFade"];
    [CATransaction commit];
    bk_notice_center(bk_slot_get(self.handle)).pauses |= BKNoticePauseDrag;
}
- (void)pull:(CGPoint)by {
    CGFloat x = self.held.x + by.x, y = self.held.y + by.y;
    // It can go to the sides and down. Upwards it only gives a little
    if (y < 0.0) y = -12.0 * (1.0 - exp(y / 40.0));
    CGFloat far = MIN(1.0, MAX(fabs(x) / MAX(1.0, CGRectGetWidth(self.bounds)), MAX(0.0, y) / 120.0));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.transform = bk_notice_pose(self.layer, x, y, 1.0 - 0.02 * far);
    self.layer.opacity = (float)(1.0 - 0.35 * far);
    [CATransaction commit];
}
// It goes where it was thrown to, or back to its place, at the speed it has.
- (void)letGoAt:(CGPoint)speed cancelled:(BOOL)cancelled {
    CGPoint at = bk_notice_offset(self.layer);
    CGFloat width = MAX(1.0, CGRectGetWidth(self.bounds));
    CGFloat x = at.x + speed.x * 0.15, y = at.y + speed.y * 0.15;
    if (!cancelled && (fabs(x) > 0.4 * width || (fabs(speed.x) > 800.0 && fabs(at.x) > 8.0)) && fabs(x) >= y) {
        [self finish:NO toward:CGPointMake((x < 0.0 ? -1.0 : 1.0) * (width + 40.0) - at.x, 0.0) speed:speed];
        return;
    }
    if (!cancelled && (y > 60.0 || (speed.y > 900.0 && at.y > 8.0))) {
        [self finish:NO toward:CGPointMake(0.0, CGRectGetHeight(self.bounds) + 24.0) speed:speed];
        return;
    }
    bk_notice_move(self, NULL, CATransform3DIdentity, -1.0f, 1.0f, 0.32, 0.85, speed);
    bk_notice_center(bk_slot_get(self.handle)).pauses &= ~BKNoticePauseDrag;
}
#if TARGET_OS_IPHONE
- (void)pan:(UIPanGestureRecognizer *)pan {
    if (self.leaves) return;
    CGPoint by = [pan translationInView:self.superview];
    if (pan.state == UIGestureRecognizerStateBegan) [self grab];
    if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) [self pull:by];
    else if (pan.state >= UIGestureRecognizerStateEnded) {
        [self letGoAt:[pan velocityInView:self.superview] cancelled:pan.state != UIGestureRecognizerStateEnded];
    }
}
- (void)hover:(UIHoverGestureRecognizer *)hover {
    if (self.leaves) return;
    BKNoticeCenter *center = bk_notice_center(bk_slot_get(self.handle));
    if (hover.state == UIGestureRecognizerStateBegan || hover.state == UIGestureRecognizerStateChanged) center.pauses |= BKNoticePauseHover;
    else center.pauses &= ~BKNoticePauseHover;
}
- (BOOL)accessibilityPerformEscape {
    [self finish:NO];
    return YES;
}
#else
- (void)pan:(NSPanGestureRecognizer *)pan {
    if (self.leaves) return;
    NSPoint by = [pan translationInView:self.superview];
    if (pan.state == NSGestureRecognizerStateBegan) [self grab];
    if (pan.state == NSGestureRecognizerStateBegan || pan.state == NSGestureRecognizerStateChanged) [self pull:by];
    else if (pan.state >= NSGestureRecognizerStateEnded) {
        [self letGoAt:[pan velocityInView:self.superview] cancelled:pan.state != NSGestureRecognizerStateEnded];
    }
}
// The button gets its clicks without a delay.
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gesture shouldAttemptToRecognizeWithEvent:(NSEvent *)event {
    (void)gesture;
    return !NSPointInRect([self.button convertPoint:event.locationInWindow fromView:nil], self.button.bounds) || self.button.hidden;
}
- (void)scrollWheel:(NSEvent *)event {
    if (event.phase == NSEventPhaseBegan) {
        self.wheels = !self.leaves && event.hasPreciseScrollingDeltas && fabs(event.scrollingDeltaX) > fabs(event.scrollingDeltaY);
        if (self.wheels) { self.wheel = CGPointZero; self.wheelSpeed = 0.0; self.wheelTime = event.timestamp; [self grab]; }
    }
    if (!self.wheels) { [super scrollWheel:event]; return; }
    if (self.leaves || event.momentumPhase != NSEventPhaseNone) return; // the rest of the swipe that took it away
    if (event.phase & (NSEventPhaseEnded | NSEventPhaseCancelled)) {
        BOOL stood = event.timestamp - self.wheelTime > 0.1;
        [self letGoAt:CGPointMake(stood ? 0.0 : self.wheelSpeed, 0.0) cancelled:(event.phase & NSEventPhaseCancelled) != 0];
        return;
    }
    NSTimeInterval dt = event.timestamp - self.wheelTime;
    if (dt > 0.001) self.wheelSpeed = self.wheelSpeed * 0.4 + event.scrollingDeltaX / dt * 0.6;
    self.wheelTime = event.timestamp;
    self.wheel = CGPointMake(self.wheel.x + event.scrollingDeltaX, 0.0);
    [self pull:self.wheel];
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (self.hoverArea) [self removeTrackingArea:self.hoverArea];
    self.hoverArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:self.hoverArea];
}
- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    if (!self.leaves) bk_notice_center(bk_slot_get(self.handle)).pauses |= BKNoticePauseHover;
}
- (void)mouseExited:(NSEvent *)event {
    (void)event;
    if (!self.leaves) bk_notice_center(bk_slot_get(self.handle)).pauses &= ~BKNoticePauseHover;
}
- (void)cancelOperation:(id)sender {
    (void)sender;
    [self finish:NO];
}
- (NSView *)hitTest:(NSPoint)point {
    return self.leaves ? nil : [super hitTest:point];
}
#endif

// --- How it looks ---

- (void)comeIn {
    if (!self.comes || CGRectIsEmpty(self.bounds)) return;
    self.comes = NO;
    CATransform3D from = bk_notice_pose(self.layer, 0.0, 10.0, 0.96);
    bk_notice_move(self, &from, CATransform3DIdentity, 0.0f, 1.0f, 0.3, 0.86, CGPointZero);
}
#if TARGET_OS_IPHONE
// Side by side, the largest text sizes would break a short message inside its words, and a long action would leave no
// room for the message at any size.
- (void)arrange {
    UILabel *label = self.label;
    UIButton *button = self.button;
    // The label and the button can still have the font of the old text size.
    UIFont *font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody compatibleWithTraitCollection:self.traitCollection];
    self.messageLine.constant = ceil(font.lineHeight);
    BOOL stacked = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    BOOL acts = button.currentTitle.length > 0;
    CGFloat room = CGRectGetWidth(self.room.bounds) - 32 - 12; // the margins and the gap of a row
    if (self.symbol.image || self.spinner.isAnimating) room -= ceil(font.lineHeight) + 12;
    if (!stacked && acts && room > 0) {
        // The message gets its own width, or half of the row if it is longer.
        NSDictionary *attributes = @{NSFontAttributeName: font};
        CGFloat message = ceil([label.text sizeWithAttributes:attributes].width);
        CGFloat action = MAX(44, ceil([button.currentTitle sizeWithAttributes:attributes].width));
        stacked = action + MIN(message, room / 2) > room;
    }
    self.axis = stacked ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    self.alignment = stacked ? UIStackViewAlignmentFill : UIStackViewAlignmentCenter;
    self.spacing = stacked ? 4 : 12;
    self.layoutMargins = UIEdgeInsetsMake(stacked || !acts ? 12 : 4, 16, acts ? 4 : 12, 16);
    label.textAlignment = stacked ? NSTextAlignmentCenter : NSTextAlignmentNatural;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.borderColor = [UIColor.separatorColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
    // The glass casts no shadow by itself
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:self.layer.cornerRadius].CGPath;
    [self comeIn];
}
- (void)refreshColors {
    BOOL solid = UIAccessibilityIsReduceTransparencyEnabled();
    self.glass.hidden = solid;
    self.backgroundColor = solid ? UIColor.secondarySystemBackgroundColor : nil;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window || self.leaves) return;
    // Its sheet closed, or a cover took the place of the page. Wait until UIKit is done with the view hierarchy.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.window) bk_notice_sync(bk_slot_get(self.handle));
    });
}
#else
- (void)layout {
    [super layout];
    [self comeIn];
}
// Auto Layout gave it another place: it goes there from where it can be seen.
- (void)setFrameOrigin:(NSPoint)origin {
    NSPoint old = self.frame.origin;
    [super setFrameOrigin:origin];
    if (!self.slides || self.leaves) return;
    self.slides = NO;
    if (self.comes || !self.window || bk_reduce_motion_enabled() || (fabs(old.x - origin.x) < 0.5 && fabs(old.y - origin.y) < 0.5)) return;
    CGPoint at = bk_notice_offset(self.layer);
    CATransform3D from = bk_notice_pose(self.layer, at.x + old.x - origin.x, at.y + old.y - origin.y, 1.0);
    bk_notice_move(self, &from, CATransform3DIdentity, -1.0f, 1.0f, 0.32, 0.9, CGPointZero);
}
- (void)refreshColors {
    BOOL solid = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency;
    self.glass.hidden = solid;
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        // Under the glass it keeps the words readable over any page
        self.layer.backgroundColor = [NSColor.windowBackgroundColor colorWithAlphaComponent:solid ? 1.0 : 0.35].CGColor;
        self.layer.borderColor = NSColor.separatorColor.CGColor;
    }];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self refreshColors];
}
#endif

+ (instancetype)noticeForSlot:(BkWindowSlot *)slot {
    BKNotice *notice = [BKNotice new];
    notice.handle = slot->handle;
    notice.comes = YES;
    notice.translatesAutoresizingMaskIntoConstraints = NO;
#if TARGET_OS_IPHONE
    notice.layer.borderWidth = 1;
    notice.layer.shadowOpacity = 0.18;
    notice.layer.shadowRadius = 6;
    notice.layer.shadowOffset = CGSizeMake(0, 2);
    notice.layer.cornerRadius = 18;
    notice.layer.cornerCurve = kCACornerCurveContinuous;
    notice.layoutMarginsRelativeArrangement = YES;
    UILabel *label = notice.label = [UILabel new];
    label.numberOfLines = 0;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    label.adjustsFontForContentSizeCategory = YES;
    // Without room for both texts, the message gets shorter first, down to one line, and then the action.
    [label setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh - 2 forAxis:UILayoutConstraintAxisVertical];
    notice.messageLine = [label.heightAnchor constraintGreaterThanOrEqualToConstant:0];
    notice.messageLine.priority = UILayoutPriorityRequired - 2;
    notice.messageLine.active = YES;
    BKNoticeButton *button = notice.button = [BKNoticeButton buttonWithType:UIButtonTypeSystem];
    button.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.titleLabel.numberOfLines = 0;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.textAlignment = NSTextAlignmentCenter;
    [button.widthAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [button setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh - 1 forAxis:UILayoutConstraintAxisVertical];
    // Below the width of the screen, so that a long title wraps.
    [button setContentCompressionResistancePriority:UILayoutPriorityRequired - 1 forAxis:UILayoutConstraintAxisHorizontal];
    [button addTarget:notice action:@selector(activateNotice:) forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:notice action:@selector(pan:)];
    pan.maximumNumberOfTouches = 1;
    [notice addGestureRecognizer:pan];
    [notice addGestureRecognizer:[[UIHoverGestureRecognizer alloc] initWithTarget:notice action:@selector(hover:)]];
#else
    notice.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    notice.spacing = 12;
    notice.alignment = NSLayoutAttributeCenterY;
    notice.edgeInsets = NSEdgeInsetsMake(10, 16, 10, 16);
    notice.wantsLayer = YES;
    notice.layer.borderWidth = 1;
    notice.layer.cornerRadius = 12;
    notice.layer.cornerCurve = kCACornerCurveContinuous;
    notice.layer.zPosition = BK_Z_NOTICE;
    // AppKit takes a shadow away that only the layer knows about
    NSShadow *shadow = [NSShadow new];
    shadow.shadowColor = [NSColor colorWithWhite:0.0 alpha:0.18];
    shadow.shadowBlurRadius = 12;
    shadow.shadowOffset = NSMakeSize(0, -2);
    notice.shadow = shadow;
    notice.layer.masksToBounds = NO;
    notice.label = [NSTextField wrappingLabelWithString:@""];
    notice.button = [NSButton buttonWithTitle:@"" target:notice action:@selector(activateNotice:)];
    [notice.button setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSPanGestureRecognizer *pan = [[NSPanGestureRecognizer alloc] initWithTarget:notice action:@selector(pan:)];
    pan.delegate = notice;
    [notice addGestureRecognizer:pan];
#endif
    [notice addArrangedSubview:notice.label];
    [notice addArrangedSubview:notice.button];
#if TARGET_OS_IPHONE
    notice.room = [BKNoticeRoom new];
    notice.room.userInteractionEnabled = NO;
    notice.room.translatesAutoresizingMaskIntoConstraints = NO;
    [notice addSubview:notice.room];
    [NSLayoutConstraint activateConstraints:@[
        [notice.widthAnchor constraintLessThanOrEqualToConstant:520],
        [notice.room.widthAnchor constraintLessThanOrEqualToConstant:520],
        [notice.room.heightAnchor constraintEqualToConstant:0],
        [notice.room.centerXAnchor constraintEqualToAnchor:notice.centerXAnchor],
        [notice.room.topAnchor constraintEqualToAnchor:notice.topAnchor]
    ]];
    UIVisualEffect *effect = nil;
    if (@available(iOS 26.0, *)) effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:effect ?: [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    glass.userInteractionEnabled = NO;
    glass.layer.zPosition = -1.0;
    glass.layer.cornerRadius = 18;
    glass.layer.cornerCurve = kCACornerCurveContinuous;
    glass.clipsToBounds = YES;
    [notice addSubview:glass];
    [notice registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withAction:@selector(arrange)];
    [NSNotificationCenter.defaultCenter addObserver:notice selector:@selector(refreshColors)
                                               name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
#else
    NSVisualEffectView *glass = [NSVisualEffectView new];
    glass.material = NSVisualEffectMaterialPopover;
    glass.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    glass.state = NSVisualEffectStateActive;
    glass.wantsLayer = YES;
    glass.layer.cornerRadius = 12;
    glass.layer.cornerCurve = kCACornerCurveContinuous;
    glass.layer.masksToBounds = YES;
    [notice addSubview:glass positioned:NSWindowBelow relativeTo:nil];
#endif
    notice.glass = glass;
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [glass.leadingAnchor constraintEqualToAnchor:notice.leadingAnchor],
        [glass.trailingAnchor constraintEqualToAnchor:notice.trailingAnchor],
        [glass.topAnchor constraintEqualToAnchor:notice.topAnchor],
        [glass.bottomAnchor constraintEqualToAnchor:notice.bottomAnchor]
    ]];
    [notice refreshColors];
    return notice;
}
@end

#if TARGET_OS_IPHONE
@implementation BKNoticeRoom
- (void)layoutSubviews {
    [super layoutSubviews];
    [(BKNotice *)self.superview arrange];
}
@end

// VoiceOver stays inside the topmost sheet or cover, so a notice belongs to its page. The page's safe area leaves room
// for the sheet's own bars. A system alert or picker on top is left alone: the notice waits on the page below it.
static UIView *bk_notice_host(BkWindowSlot *slot) {
    for (UIViewController *vc = bk_top_staying_view_controller(slot); vc; vc = vc.presentingViewController) {
        if (![vc isKindOfClass:UINavigationController.class] || vc.isBeingDismissed) continue;
        UIViewController *page = ((UINavigationController *)vc).viewControllers.firstObject;
        if ([page isKindOfClass:BKIOSHostedSheetVC.class]) return page.view;
    }
    return slot->window;
}

// UIKit drops a limit itself when the view it belongs to leaves the window, so an inactive one is made again.
static NSLayoutConstraint *bk_notice_limit(BKNotice *notice, NSLayoutConstraint *old, NSLayoutYAxisAnchor *limit, CGFloat gap) {
    if (old.active && [old.secondAnchor isEqual:limit]) {
        if (old.constant != -gap) old.constant = -gap;
        return old;
    }
    old.active = NO;
    NSLayoutConstraint *new = limit ? [notice.bottomAnchor constraintLessThanOrEqualToAnchor:limit constant:-gap] : nil;
    new.active = YES;
    return new;
}

// Puts a notice on `host`, on top of the newer one `under` or at the end of the page.
static void bk_notice_place(BkWindowSlot *slot, BKNotice *notice, UIView *host, BKNotice *under) {
    if (notice.superview == host && notice.under == under && notice.bottom.active) return;
    // Moving a view drops its constraints to the old place.
    [NSLayoutConstraint deactivateConstraints:notice.place ?: @[]];
    if (notice.superview != host) [host addSubview:notice];
    notice.under = under;
    UILayoutGuide *safe = host.safeAreaLayoutGuide;
    // Without a keyboard, its guide ends at the safe area. A window's own guide puts the notice off the screen.
    NSLayoutYAxisAnchor *end = host == slot->window ? safe.bottomAnchor : host.keyboardLayoutGuide.topAnchor;
    notice.bottom = under ? [notice.bottomAnchor constraintEqualToAnchor:under.topAnchor constant:-BK_NOTICE_GAP]
                          : [notice.bottomAnchor constraintEqualToAnchor:end constant:-BK_NOTICE_EDGE];
    if (!under) notice.bottom.priority = UILayoutPriorityDefaultHigh;
    // A message too long for the screen is cut off at its end.
    NSLayoutConstraint *top = [notice.topAnchor constraintGreaterThanOrEqualToAnchor:safe.topAnchor constant:8];
    top.priority = UILayoutPriorityRequired - 1;
    NSLayoutConstraint *room = [notice.room.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-24];
    room.priority = UILayoutPriorityRequired - 1; // up to 520
    notice.place = @[
        [notice.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        notice.bottom,
        top,
        room,
        [notice.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-24]
    ];
    [NSLayoutConstraint activateConstraints:notice.place];
}

static void bk_notice_sync(BkWindowSlot *slot) {
    BKNoticeCenter *center = bk_notice_center(slot);
    BKNotice *newest = center.stack.lastObject;
    if (!newest) return;
    UIView *host = bk_notice_host(slot);
    BOOL fresh = !newest.superview;
    bk_notice_place(slot, newest, host, nil);
    // Startup effects can run before the tab controller attaches to the window.
    UITabBarController *tabs = slot->canvas.hostedBars.tabController;
    NSLayoutYAxisAnchor *limit = nil;
    if (host == slot->window && tabs.viewIfLoaded.window == host) {
        if (@available(iOS 26.0, *)) {
            limit = tabs.contentLayoutGuide.bottomAnchor;
        } else if (!tabs.tabBar.hidden) {
            limit = tabs.tabBar.topAnchor;
        }
    }
    newest.barLimit = bk_notice_limit(newest, newest.barLimit, limit, BK_NOTICE_EDGE);
    // UIKit takes the root view out of the window under a full-screen cover, also while that closes. A limit to it would
    // then raise an exception. The sync after the cover has closed brings it back.
    UIView *root = slot->window.rootViewController.viewIfLoaded;
    BOOL onRoot = host == slot->window && root.window == host;
    newest.keyboardLimit = bk_notice_limit(newest, newest.keyboardLimit, onRoot ? root.keyboardLayoutGuide.topAnchor : nil, BK_NOTICE_EDGE);
    // A sheet covers what the page has at its bottom
    BOOL clears = host == slot->window && center.clearance > 0.0;
    newest.clearLimit = bk_notice_limit(newest, newest.clearLimit, clears ? host.bottomAnchor : nil, center.clearance + BK_NOTICE_CLEAR_GAP);
    // The new one is in its place before the others make room for it
    if (fresh && center.stack.count > 1) [UIView performWithoutAnimation:^{ [host layoutIfNeeded]; }];
    for (NSInteger i = (NSInteger)center.stack.count - 2; i >= 0; i--) {
        BKNotice *notice = center.stack[(NSUInteger)i];
        notice.barLimit.active = notice.keyboardLimit.active = notice.clearLimit.active = NO;
        bk_notice_place(slot, notice, host, center.stack[(NSUInteger)i + 1]);
    }
}

static void bk_notice_reflow(BkWindowSlot *slot, BOOL animated) {
    BKNoticeCenter *center = bk_notice_center(slot);
    if (!center.stack.count) return;
    bk_notice_sync(slot);
    UIView *host = center.stack.lastObject.superview;
    if (!host.window) return;
    if (!animated || bk_reduce_motion_enabled()) { [UIView performWithoutAnimation:^{ [host layoutIfNeeded]; }]; return; }
    [UIView animateWithDuration:0.32 delay:0.0 usingSpringWithDamping:0.9 initialSpringVelocity:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ [host layoutIfNeeded]; } completion:nil];
}
#else
static NSInteger bk_notice_rank(NSView *view) {
    if ([view isKindOfClass:BKNotice.class]) return ((BKNotice *)view).leaves ? 2 : 3;
    return [view isKindOfClass:BKNoticeGroup.class] ? 1 : 0;
}

static NSComparisonResult bk_notice_order(NSView *a, NSView *b, void *was) {
    NSInteger x = bk_notice_rank(a), y = bk_notice_rank(b);
    if (x == y) { // everything else stays as it was
        NSArray *before = (__bridge NSArray *)was;
        x = (NSInteger)[before indexOfObjectIdenticalTo:a];
        y = (NSInteger)[before indexOfObjectIdenticalTo:b];
    }
    return x < y ? NSOrderedAscending : x > y ? NSOrderedDescending : NSOrderedSame;
}

// The canvas survives split installation. Its flipped coordinates put the bar's top at minY.
static void bk_notice_layout(BKCanvasView *canvas) {
    BKNoticeGroup *group = (BKNoticeGroup *)canvas.noticeView;
    BKNoticeCenter *center = group.center;
    NSView *bar = [canvas viewOverPage];
    BOOL hasBar = [bar isKindOfClass:BKMacAccessoryBarView.class];
    BkMacSplitLayout panes = {0};
    if (!bar) [canvas.splitManager getLayout:&panes];
    CGFloat width = panes.content_w > 0 ? panes.content_w : NSWidth(canvas.bounds);
    CGFloat middle = hasBar ? NSMidX(bar.frame) : panes.content_x + width / 2;
    CGFloat bottom = BK_NOTICE_EDGE + (hasBar ? NSMaxY(canvas.bounds) - NSMinY(bar.frame) : 0);
    if (center.clearance > 0.0) bottom = MAX(bottom, center.clearance + BK_NOTICE_CLEAR_GAP);
    // Clicks go to the last view, and a page can have added others since the notice came
    if (center.stack.count && canvas.subviews.lastObject != center.stack.lastObject) {
        NSArray *before = [canvas.subviews copy];
        [canvas sortSubviewsUsingFunction:bk_notice_order context:(__bridge void *)before];
    }
    BKNotice *under = nil;
    for (BKNotice *notice in center.stack.reverseObjectEnumerator) {
        notice.horizontal.constant = middle - NSMidX(canvas.bounds);
        notice.columnWidth.constant = MIN(520, hasBar ? NSWidth(bar.frame) : MAX(0, width - 24));
        if (!notice.bottom.active || notice.under != under) {
            notice.bottom.active = NO;
            notice.under = under;
            notice.bottom = [notice.bottomAnchor constraintEqualToAnchor:under ? under.topAnchor : canvas.safeAreaLayoutGuide.bottomAnchor];
            notice.bottom.active = YES;
        }
        notice.bottom.constant = under ? -BK_NOTICE_GAP : -bottom;
        under = notice;
    }
}

static void bk_notice_reflow(BkWindowSlot *slot, BOOL animated) {
    BKNoticeCenter *center = bk_notice_center(slot);
    BKCanvasView *canvas = slot->canvas;
    BKNoticeGroup *group = (BKNoticeGroup *)canvas.noticeView;
    [NSLayoutConstraint deactivateConstraints:group.place ?: @[]];
    if (!center.stack.count) {
        [group removeFromSuperview];
        canvas.noticeView = nil;
        return;
    }
    if (!group) {
        group = [BKNoticeGroup new];
        group.center = center;
        group.translatesAutoresizingMaskIntoConstraints = NO;
        [canvas addSubview:group positioned:NSWindowBelow relativeTo:center.stack.firstObject];
        canvas.noticeView = group;
    }
    for (BKNotice *notice in center.stack) notice.slides = animated;
    bk_notice_layout(canvas);
    // The group is as large as all of them
    NSMutableArray *place = [NSMutableArray arrayWithObjects:
        [group.topAnchor constraintEqualToAnchor:center.stack.firstObject.topAnchor],
        [group.bottomAnchor constraintEqualToAnchor:center.stack.lastObject.bottomAnchor], nil];
    NSLayoutConstraint *narrow = [group.widthAnchor constraintEqualToConstant:0];
    narrow.priority = NSLayoutPriorityDefaultLow;
    [place addObject:narrow];
    for (BKNotice *notice in center.stack) {
        [place addObject:[group.leadingAnchor constraintLessThanOrEqualToAnchor:notice.leadingAnchor]];
        [place addObject:[group.trailingAnchor constraintGreaterThanOrEqualToAnchor:notice.trailingAnchor]];
    }
    group.place = place;
    [NSLayoutConstraint activateConstraints:place];
}
#endif

// Speaks `text` through VoiceOver. An alert interrupts what is being read; anything else waits its turn.
static void bk_announce_text(BkWindowSlot *slot, NSString *text, BOOL alert) {
#if TARGET_OS_IPHONE
    (void)slot;
    NSAttributedString *spoken = [[NSAttributedString alloc] initWithString:text
        attributes:@{UIAccessibilitySpeechAttributeQueueAnnouncement: @(!alert)}];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, spoken);
#else
    // VoiceOver reads announcements from the window in front, which is the sheet while one is open.
    id element = slot->window.attachedSheet ?: slot->canvas;
    NSAccessibilityPostNotificationWithUserInfo(element, NSAccessibilityAnnouncementRequestedNotification,
        @{NSAccessibilityAnnouncementKey: text,
          NSAccessibilityPriorityKey: @(alert ? NSAccessibilityPriorityHigh : NSAccessibilityPriorityMedium)});
#endif
}

void bk_announce(uint64_t handle, const uint8_t *text, size_t text_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || slot->is_headless || !slot->window || !text_len) return;
    NSString *spoken = [[NSString alloc] initWithBytes:text length:text_len encoding:NSUTF8StringEncoding];
    if (!spoken) return;
#if TARGET_OS_IPHONE
    if (!UIAccessibilityIsVoiceOverRunning()) return;
    // UIKit drops an announcement made while a control is taking focus, as after a rejected form.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{
        BkWindowSlot *live = bk_slot_get(handle);
        if (live) bk_announce_text(live, spoken, NO);
    });
#else
    bk_announce_text(slot, spoken, YES);
#endif
}

void bk_notice_undo_stale(uint64_t handle) {
    for (BKNotice *notice in [bk_notice_center(bk_slot_get(handle)).stack copy])
        if (notice.requestID & BK_NOTICE_UNDO) [notice finish:NO];
}

static NSString *bk_notice_string(const uint8_t *text, size_t len) {
    return len ? [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding] : @"";
}

uint32_t bk_notice_show_ex(uint64_t handle, uint32_t request_id, const uint8_t *message, size_t message_len,
                           const uint8_t *action, size_t action_len, const uint8_t *key, size_t key_len,
                           const uint8_t *symbol, size_t symbol_len, float duration_s, uint32_t flags) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || slot->is_headless || !slot->window || !slot->canvas || !message_len) return 0;
    NSString *text = bk_notice_string(message, message_len), *title = bk_notice_string(action, action_len);
    NSString *name = bk_notice_string(key, key_len), *image = bk_notice_string(symbol, symbol_len);
    if (!text || !title || !name || !image) return 0;
    BOOL undoes = (request_id & BK_NOTICE_UNDO) != 0;
    if (undoes && !slot->undo_mgr.canUndo) return 0;
    BKNoticeCenter *center = bk_notice_center(slot);
    if (!center) {
        center = [[BKNoticeCenter alloc] initWithSlot:slot];
        objc_setAssociatedObject(slot->window, &noticeKey, center, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    BKNotice *notice = nil;
    for (BKNotice *known in center.stack) if ([known.key isEqualToString:name]) notice = known;
    if (notice) {
        // What it asked before is answered: no
        [notice answer:NO];
        notice.requestID = request_id;
        [notice changeText:text action:title symbolName:image flags:flags];
    } else {
        while (center.stack.count >= BK_NOTICE_MOST) {
            BKNotice *oldest = nil;
            for (BKNotice *known in center.stack) if (!oldest && !(known.flags & BK_NOTICE_FLAG_STICKY)) oldest = known;
            [oldest ?: center.stack.firstObject finish:NO];
        }
        notice = [BKNotice noticeForSlot:slot];
        notice.key = name;
        notice.requestID = request_id;
        [notice showText:text action:title symbolName:image flags:flags];
        [center.stack addObject:notice];
#if !TARGET_OS_IPHONE
        BKCanvasView *parent = slot->canvas;
        [parent addSubview:notice];
        [notice refreshColors];
        notice.horizontal = [notice.centerXAnchor constraintEqualToAnchor:parent.centerXAnchor];
        notice.columnWidth = [notice.widthAnchor constraintLessThanOrEqualToConstant:520];
        [NSLayoutConstraint activateConstraints:@[notice.horizontal, notice.columnWidth]];
#endif
    }
    [notice watchUndo:undoes ? slot->undo_mgr : nil];
    bk_notice_reflow(slot, YES);
#if TARGET_OS_IPHONE
    BOOL voiceOver = UIAccessibilityIsVoiceOverRunning();
#else
    BOOL voiceOver = NSWorkspace.sharedWorkspace.isVoiceOverEnabled;
#endif
    notice.left = duration_s > 0.0f ? duration_s : 5.0;
    if (voiceOver) notice.left = MAX(notice.left, 15.0);
    [notice runTime];
    // What went wrong and what can be answered for a while only is said at once. The rest waits until VoiceOver is done.
    bk_announce_text(slot, title.length ? [NSString stringWithFormat:@"%@. %@", text, title] : text,
                     (flags & BK_NOTICE_FLAG_ERROR) || title.length);
    return 1;
}

uint32_t bk_notice_show(uint64_t handle, uint32_t request_id, const uint8_t *message, size_t message_len,
                        const uint8_t *action, size_t action_len) {
    if (!action_len) return 0;
    return bk_notice_show_ex(handle, request_id, message, message_len, action, action_len, NULL, 0, NULL, 0, 0.0f, 0);
}

void bk_notice_dismiss(uint64_t handle, const uint8_t *key, size_t key_len) {
    NSString *name = bk_notice_string(key, key_len);
    for (BKNotice *notice in [bk_notice_center(bk_slot_get(handle)).stack copy])
        if (!name.length || [notice.key isEqualToString:name]) [notice finish:NO];
}

void bk_notice_set_clearance(uint64_t handle, float bottom_pt) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || slot->is_headless || !slot->window) return;
    BKNoticeCenter *center = bk_notice_center(slot);
    if (!center) {
        if (bottom_pt <= 0.0f) return;
        center = [[BKNoticeCenter alloc] initWithSlot:slot];
        objc_setAssociatedObject(slot->window, &noticeKey, center, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (fabs(center.clearance - bottom_pt) < 0.25) return;
    center.clearance = bottom_pt;
#if TARGET_OS_IPHONE
    // The composer follows the keyboard frame by frame, and so does the notice above it
    bk_notice_reflow(slot, CACurrentMediaTime() > center.keyboardMovesUntil);
#else
    if (center.stack.count) bk_notice_reflow(slot, YES);
#endif
}
