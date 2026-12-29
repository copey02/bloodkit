
// ----------------------------------------------------------------------------
// Hosted Native iOS UIScrollView Pool (Real UIKit Flick, Bounce, Edge Effects)
// ----------------------------------------------------------------------------

#define BK_MAX_SCROLL_OCCS 128

// Session-relative f64 clock (anchored once at iOS host startup).
static double g_ios_session_t0 = 0.0;
static void bk_ios_session_anchor(double now) {
    if (g_ios_session_t0 <= 0.0 && now > 0.0) g_ios_session_t0 = now;
}
static double bk_ios_session_now(void) {
    double now = CACurrentMediaTime();
    bk_ios_session_anchor(now);
    return now - g_ios_session_t0;
}
__attribute__((constructor)) static void bk_ios_session_clock_ctor(void) {
    bk_ios_session_anchor(CACurrentMediaTime());
}

static UIButtonConfiguration *bk_row_button_configuration(NSString *title, NSString *symbol, BOOL prominent, BOOL narrow, UIColor *tint);

@interface BKIOSCanvasView (HorizSwipeBridge)
@property (nonatomic, readonly) BOOL bkHorizPanActive;
@property (nonatomic, weak, readonly) UIViewController *bkOwnerVC;
- (void)hostedScrollHorizontalPanBeganAt:(CGPoint)startPt startTime:(double)startTs current:(CGPoint)curPt time:(double)ts;
- (void)hostedScrollHorizontalPanMovedTo:(CGPoint)curPt time:(double)ts;
- (void)hostedScrollHorizontalPanEndedAt:(CGPoint)curPt cancelled:(BOOL)cancelled time:(double)ts;
- (void)settleTileHitAxIfNeeded;
- (BOOL)dragsAtPoint:(CGPoint)pt;
@end

/// Pan recognizer subclass that records the exact UITouch start/last location & monotonic UITouch.timestamp
/// so row swipes never lose ~10pt of recognition slop at start or arrive ~15ms late/short on lift-off!
@interface BKIOSRowSwipePanGestureRecognizer : UIPanGestureRecognizer
@property (nonatomic, weak) UIView *bkCoordView;
@property (nonatomic, assign) BOOL bkHasStart;
@property (nonatomic, assign) CGPoint bkStartPt;
@property (nonatomic, assign) double bkStartTime;
@property (nonatomic, assign) BOOL bkHasLast;
@property (nonatomic, assign) CGPoint bkLastPt;
@property (nonatomic, assign) double bkLastTime;
@end

@implementation BKIOSRowSwipePanGestureRecognizer
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = touches.anyObject;
    if (t && !self.bkHasStart) {
        UIView *cv = self.bkCoordView ?: self.view;
        self.bkStartPt = [t locationInView:cv];
        self.bkStartTime = t.timestamp;
        self.bkHasStart = YES;
        self.bkLastPt = self.bkStartPt;
        self.bkLastTime = self.bkStartTime;
        self.bkHasLast = YES;
    }
    [super touchesBegan:touches withEvent:event];
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = touches.anyObject;
    if (t) {
        UIView *cv = self.bkCoordView ?: self.view;
        self.bkLastPt = [t locationInView:cv];
        self.bkLastTime = t.timestamp;
        self.bkHasLast = YES;
    }
    [super touchesMoved:touches withEvent:event];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = touches.anyObject;
    if (t) {
        UIView *cv = self.bkCoordView ?: self.view;
        self.bkLastPt = [t locationInView:cv];
        self.bkLastTime = t.timestamp;
        self.bkHasLast = YES;
    }
    [super touchesEnded:touches withEvent:event];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = touches.anyObject;
    if (t) {
        UIView *cv = self.bkCoordView ?: self.view;
        self.bkLastPt = [t locationInView:cv];
        self.bkLastTime = t.timestamp;
        self.bkHasLast = YES;
    }
    [super touchesCancelled:touches withEvent:event];
}
- (void)reset {
    self.bkHasStart = NO;
    self.bkHasLast = NO;
    [super reset];
}
@end

@class BKIOSSwipeCollectionView;
@class BKIOSSwipeRowHost;

@interface BKIOSHostedScrollTouchView : UIView
@property (nonatomic, weak) BKIOSCanvasView *bkCanvasView;
@end

@implementation BKIOSHostedScrollTouchView
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.bkCanvasView.bkHorizPanActive) return;
    [self.bkCanvasView touchesBegan:touches withEvent:event];
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.bkCanvasView.bkHorizPanActive) return;
    [self.bkCanvasView touchesMoved:touches withEvent:event];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.bkCanvasView.bkHorizPanActive) return;
    [self.bkCanvasView touchesEnded:touches withEvent:event];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.bkCanvasView.bkHorizPanActive) return;
    [self.bkCanvasView touchesCancelled:touches withEvent:event];
}
@end

@interface BKIOSHostedScrollView : UIScrollView <UIGestureRecognizerDelegate> {
    BkTextOccluder _occs[BK_MAX_SCROLL_OCCS];
    uint32_t _occCount;
    BKIOSRowSwipePanGestureRecognizer *_bkHorizontalPan;
}
@property (nonatomic, assign) uint32_t bkScrollId;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) BOOL bkOccluded;
@property (nonatomic, assign) BOOL bkAllowsHorizontal;
@property (nonatomic, assign) BOOL bkHasHostedSwipeRows;
@property (nonatomic, assign) BOOL bkSwipeRowOpen;
@property (nonatomic, assign) BOOL bkDragActive;
@property (nonatomic, assign) BOOL bkDragClampActive;
@property (nonatomic, assign) CGFloat bkDragMinY;
@property (nonatomic, assign) CGFloat bkDragMaxY;
@property (nonatomic, weak) BKIOSCanvasView *bkCanvasView;
@property (nonatomic, strong) BKIOSHostedScrollTouchView *bkTouchForwardView;
@property (nonatomic, weak) BKIOSSwipeCollectionView *bkSwipeCollectionView;
@property (nonatomic, copy) void (^bkBeforeTouch)(void);
@property (nonatomic, assign) BOOL bkArrives; // it has just come to the screen, and no frame has shown it yet
@property (nonatomic, assign) BOOL bkRefreshLoads;
@property (nonatomic, assign) BOOL bkRefreshBeginPending;
@property (nonatomic, assign) double bkRefreshBeganAt;
- (void)bkEndRefreshing:(UIRefreshControl *)rc;
- (void)bkRescheduleRefreshBegin;
- (void)bkSetOccluders:(const BkTextOccluder *)occs count:(uint32_t)count;
@end

@implementation BKIOSHostedScrollView
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) return;
    self.bkArrives = YES;
    [self bkRescheduleRefreshBegin];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ weakSelf.bkArrives = NO; });
}
/// Programmatic beginRefreshing is dropped while offscreen on iOS 17+; defer until laid out onscreen.
- (void)bkRescheduleRefreshBegin {
    if (!self.bkRefreshBeginPending || !self.bkRefreshLoads) return;
    if (!self.window || self.superview == nil || self.bounds.size.height <= 1.0) return;
    self.bkRefreshBeginPending = NO;
    UIRefreshControl *rc = self.refreshControl;
    if (!rc || rc.isRefreshing) return;
    __weak typeof(self) weakSelf = self;
    __weak UIRefreshControl *weakRC = rc;
    dispatch_async(dispatch_get_main_queue(), ^{
        BKIOSHostedScrollView *sv = weakSelf;
        UIRefreshControl *r = weakRC;
        if (!sv || !r || !sv.bkRefreshLoads || r.isRefreshing) return;
        if (!sv.window || sv.superview == nil || sv.bounds.size.height <= 1.0) {
            sv.bkRefreshBeginPending = YES;
            return;
        }
        [r beginRefreshing];
        sv.bkRefreshBeganAt = CACurrentMediaTime();
    });
}
/// The large title and the search field go up with the rows in an animation, which UIKit makes only outside a frame. A page
/// that loaded out of sight comes back without one: its title would fly in over the search field.
- (void)bkEndRefreshing:(UIRefreshControl *)rc {
    BOOL unseen = self.bkArrives || !self.window;
    if (unseen) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
    }
    [rc endRefreshing];
    if (unseen) [CATransaction commit];
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor clearColor];
    self.opaque = NO;
    self.delaysContentTouches = YES;
    self.canCancelContentTouches = YES;
    self.directionalLockEnabled = YES;
    self.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.isAccessibilityElement = NO;
    self.accessibilityElementsHidden = NO;
    _bkTouchForwardView = [[BKIOSHostedScrollTouchView alloc] initWithFrame:self.bounds];
    _bkTouchForwardView.backgroundColor = [UIColor clearColor];
    _bkTouchForwardView.opaque = NO;
    _bkTouchForwardView.multipleTouchEnabled = YES;
    _bkTouchForwardView.userInteractionEnabled = YES;
    _bkTouchForwardView.isAccessibilityElement = NO;
    _bkTouchForwardView.accessibilityElementsHidden = YES;
    [self addSubview:_bkTouchForwardView];

    // Zero-delay horizontal row-swipe recognizer: bypasses UIScrollView's 150ms delaysContentTouches
    // holdback for horizontal swipes while preserving exact UITouch start/end points & timestamps!
    _bkHorizontalPan = [[BKIOSRowSwipePanGestureRecognizer alloc] initWithTarget:self action:@selector(onHorizontalRowPan:)];
    _bkHorizontalPan.maximumNumberOfTouches = 1;
    _bkHorizontalPan.delaysTouchesBegan = NO;
    _bkHorizontalPan.delaysTouchesEnded = NO;
    _bkHorizontalPan.cancelsTouchesInView = YES;
    _bkHorizontalPan.delegate = self;
    [self addGestureRecognizer:_bkHorizontalPan];
    return self;
}

/// Whether a finger that came down at `p` in this view is on the grabber of a row in edit mode. That finger moves the row,
/// never the page.
- (BOOL)bkIsOnGrabber:(CGPoint)p {
    UICollectionView *cv = (UICollectionView *)self.bkSwipeCollectionView;
    if (!cv || cv.hidden) return NO;
    NSIndexPath *ip = [cv indexPathForItemAtPoint:[self convertPoint:p toView:cv]];
    UICollectionViewCell *cell = ip ? [cv cellForItemAtIndexPath:ip] : nil;
    if (![cell isKindOfClass:UICollectionViewListCell.class]) return NO;
    BOOL grabs = NO;
    for (UICellAccessory *a in ((UICollectionViewListCell *)cell).accessories) {
        if ([a isKindOfClass:UICellAccessoryReorder.class]) grabs = YES;
    }
    if (!grabs) return NO;
    CGFloat x = [self convertPoint:p toView:cell].x;
    BOOL rtl = cell.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    // The grabber grows with the text. It starts where the cell's content ends, or up to 3 points before.
    CGFloat w = cell.bounds.size.width, room = fmax(44.0, w - cell.contentView.bounds.size.width + 3.0);
    return rtl ? x <= room : x >= w - room;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer == _bkHorizontalPan && touch) {
        if ([self bkIsOnGrabber:[touch locationInView:self]]) return NO;
        // A slider or a stepper keeps a finger that moves sideways.
        for (UIView *v = touch.view; v && v != self; v = v.superview) {
            if ([v isKindOfClass:UISlider.class] || [v isKindOfClass:UIStepper.class]) return NO;
        }
        BKIOSCanvasView *canvas = self.bkCanvasView;
        _bkHorizontalPan.bkCoordView = canvas;
        _bkHorizontalPan.bkStartPt = [touch locationInView:(canvas ?: self)];
        _bkHorizontalPan.bkStartTime = touch.timestamp;
        _bkHorizontalPan.bkHasStart = YES;
        _bkHorizontalPan.bkLastPt = _bkHorizontalPan.bkStartPt;
        _bkHorizontalPan.bkLastTime = touch.timestamp;
        _bkHorizontalPan.bkHasLast = YES;
    }
    return YES;
}

- (void)onHorizontalRowPan:(BKIOSRowSwipePanGestureRecognizer *)pan {
    BKIOSCanvasView *canvas = self.bkCanvasView;
    if (!canvas) return;
    CGPoint loc = pan.bkHasLast ? pan.bkLastPt : [pan locationInView:canvas];
    double ts = pan.bkHasLast ? pan.bkLastTime : CACurrentMediaTime();
    if (pan.state == UIGestureRecognizerStateBegan) {
        CGPoint tr = [pan translationInView:canvas];
        CGPoint startPt = pan.bkHasStart ? pan.bkStartPt : CGPointMake(loc.x - tr.x, loc.y - tr.y);
        double startTs = pan.bkHasStart ? pan.bkStartTime : ((ts > 0.016) ? (ts - 0.016) : ts);
        // Ensure vertical scroll pan stands down cleanly while horizontal row swipe owns the finger
        if (self.panGestureRecognizer.state == UIGestureRecognizerStateBegan ||
            self.panGestureRecognizer.state == UIGestureRecognizerStateChanged) {
            self.panGestureRecognizer.enabled = NO;
            self.panGestureRecognizer.enabled = YES;
        }
        [canvas hostedScrollHorizontalPanBeganAt:startPt startTime:startTs current:loc time:ts];
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        [canvas hostedScrollHorizontalPanMovedTo:loc time:ts];
    } else if (pan.state == UIGestureRecognizerStateEnded) {
        [canvas hostedScrollHorizontalPanEndedAt:loc cancelled:NO time:ts];
    } else if (pan.state == UIGestureRecognizerStateCancelled || pan.state == UIGestureRecognizerStateFailed) {
        [canvas hostedScrollHorizontalPanEndedAt:loc cancelled:YES time:ts];
    }
}

- (void)bkSetOccluders:(const BkTextOccluder *)occs count:(uint32_t)count {
    uint32_t n = count > BK_MAX_SCROLL_OCCS ? BK_MAX_SCROLL_OCCS : count;
    _occCount = n;
    if (n > 0 && occs) memcpy(_occs, occs, n * sizeof(BkTextOccluder));
}

- (void)setContentOffset:(CGPoint)contentOffset {
    if (self.bkDragActive && self.bkDragClampActive) {
        contentOffset.y = fmax(self.bkDragMinY, fmin(self.bkDragMaxY, contentOffset.y));
    }
    [super setContentOffset:contentOffset];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self bkRescheduleRefreshBegin];
    // Keep touch forwarder pinned over the visible viewport even at 6M+ pt contentOffset
    CGRect vis = self.bounds;
    if (!CGRectEqualToRect(_bkTouchForwardView.frame, vis)) {
        _bkTouchForwardView.frame = vis;
    }
    if (_bkTouchForwardView.bkCanvasView != _bkCanvasView) {
        _bkTouchForwardView.bkCanvasView = _bkCanvasView;
    }
}

- (BOOL)touchesShouldCancelInContentView:(UIView *)view {
    if ([view isKindOfClass:[UISlider class]]) return NO;
    return YES;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.bkOccluded || !self.userInteractionEnabled || self.alpha < 0.01) {
        return nil;
    }
    if (![self pointInside:point withEvent:event]) {
        return nil;
    }
    BKIOSCanvasView *canvas = self.bkCanvasView;
    if (canvas && _occCount > 0) {
        CGPoint cp = [self convertPoint:point toView:canvas];
        for (uint32_t i = 0; i < _occCount; i++) {
            CGRect r = CGRectMake(_occs[i].x, _occs[i].y, _occs[i].w, _occs[i].h);
            if (CGRectContainsPoint(r, cp)) {
                return nil;
            }
        }
    }
    // Check hosted controls & text fields mounted inside this scroll view first so taps reach them
    // while vertical drags still scroll via UIScrollView.panGestureRecognizer (and UIScrollEdgeEffect blurs them!).
    NSArray<UIView *> *subs = self.subviews;
    for (NSInteger i = (NSInteger)subs.count - 1; i >= 0; i--) {
        UIView *sub = subs[(NSUInteger)i];
        if (![sub isKindOfClass:[BKIOSHostedTextWrapper class]]) continue;
        if (sub.hidden || !sub.userInteractionEnabled || sub.alpha < 0.01) continue;
        CGPoint subPt = [self convertPoint:point toView:sub];
        UIView *hit = [sub hitTest:subPt withEvent:event];
        if (hit) return hit;
    }
    // Pin touch forwarder immediately before returning it so touches land cleanly
    if (!CGRectEqualToRect(_bkTouchForwardView.frame, self.bounds)) {
        _bkTouchForwardView.frame = self.bounds;
    }
    // Route hits on hosted swipeable rows (or anywhere while a row is open) to the clear UICollectionView
    if (canvas && event && event.type == UIEventTypeTouches) {
        [canvas settleTileHitAxIfNeeded];
    }
    if (self.bkBeforeTouch) self.bkBeforeTouch();
    UIView *scv = (UIView *)self.bkSwipeCollectionView;
    if (scv && !scv.hidden && scv.userInteractionEnabled) {
        CGPoint cPt = [self convertPoint:point toView:scv];
        UIView *cvHit = [scv hitTest:cPt withEvent:event];
        if (cvHit) return cvHit;
    }
    return _bkTouchForwardView;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    // Allow vertical scrolling to simultaneously close an open UIKit swipe row and scroll, matching SwiftUI/UIKit lists!
    // Never run simultaneously while a reorder drag is active, or with UICollectionView's drag-lift / hold-menu recognizers.
    if (self.bkDragActive || !self.bkSwipeRowOpen) return NO;
    UIView *scv = (UIView *)self.bkSwipeCollectionView;
    if (gestureRecognizer == self.panGestureRecognizer &&
        scv != nil &&
        otherGestureRecognizer.view == scv &&
        ![otherGestureRecognizer isKindOfClass:[UIPanGestureRecognizer class]] &&
        ![otherGestureRecognizer isKindOfClass:[UILongPressGestureRecognizer class]]) {
        return YES;
    }
    return NO;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer == _bkHorizontalPan) {
        if (self.bkHasHostedSwipeRows || self.bkAllowsHorizontal || self.bkOccluded || self.hidden) return NO;
        BKIOSCanvasView *canvas = self.bkCanvasView;
        CGPoint tr = [_bkHorizontalPan translationInView:self];
        CGPoint vel = [_bkHorizontalPan velocityInView:self];
        BOOL horiz = (fabs(tr.x) > fabs(tr.y) * 1.15 && fabs(tr.x) > 4.0) ||
                     (fabs(vel.x) > fabs(vel.y) * 1.15 && fabs(vel.x) > 12.0);
        if (!horiz) return NO;
        // Let UIKit's interactive swipe-back win rightward swipes on pushed navigation pages.
        // A collapsed split view puts the secondary column's navigation controller on top of the primary's, so look at both.
        UINavigationController *nav = (canvas && canvas.bkOwnerVC) ? canvas.bkOwnerVC.navigationController : nil;
        UINavigationController *outer = [nav.parentViewController isKindOfClass:[UINavigationController class]]
            ? (UINavigationController *)nav.parentViewController : nil;
        if ((tr.x > 0.0 || vel.x > 0.0) && (nav.viewControllers.count > 1 || outer.viewControllers.count > 1)) {
            return NO;
        }
        // Respect occluders (e.g., sheets/popovers/headers above the scroll view) using exact touch-down point
        if (canvas && _occCount > 0) {
            CGPoint loc = [_bkHorizontalPan locationInView:canvas];
            CGPoint startPt = _bkHorizontalPan.bkHasStart ? _bkHorizontalPan.bkStartPt : CGPointMake(loc.x - tr.x, loc.y - tr.y);
            for (uint32_t i = 0; i < _occCount; i++) {
                CGRect r = CGRectMake(_occs[i].x, _occs[i].y, _occs[i].w, _occs[i].h);
                if (CGRectContainsPoint(r, startPt)) return NO;
            }
        }
        return YES;
    }
    if (gestureRecognizer == self.panGestureRecognizer && !self.bkAllowsHorizontal) {
        if (self.bkDragActive) return NO;
        CGPoint vel = [self.panGestureRecognizer velocityInView:self];
        CGPoint tr = [self.panGestureRecognizer translationInView:self];
        CGPoint loc = [self.panGestureRecognizer locationInView:self];
        // Here and not in `shouldReceiveTouch:`, which UIKit does not ask for a scroll view's own pan
        if ([self bkIsOnGrabber:CGPointMake(loc.x - tr.x, loc.y - tr.y)]) return NO;
        CGFloat startX = (loc.x - tr.x) - self.contentOffset.x;
        // Left-edge and mid-screen rightward swipe-back win against vertical scrolling
        if (vel.x > 0.0 && ((startX <= 26.0 && fabs(vel.x) >= fabs(vel.y) * 0.75) ||
                            (fabs(vel.x) >= fabs(vel.y) * 0.90 && fabs(tr.x) > 3.0))) {
            return NO;
        }
        // Horizontal row swipe actions win when motion is predominantly horizontal
        if ((fabs(vel.x) > fabs(vel.y) * 1.15 && fabs(vel.x) > 12.0) ||
            (fabs(tr.x) > fabs(tr.y) * 1.15 && fabs(tr.x) > 4.0)) {
            return NO;
        }
    }
    return [super gestureRecognizerShouldBegin:gestureRecognizer];
}
@end

@interface BKIOSHostedScrollEntry : NSObject
@property (nonatomic, assign) uint32_t scrollId;
@property (nonatomic, assign) int32_t zIndex;
@property (nonatomic, strong) BKIOSPassThroughView *clipView;
@property (nonatomic, strong) BKIOSHostedScrollView *scrollView;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, assign) BOOL loads; // the app says so, and the refresh control follows
@property (nonatomic, assign) double refreshBeganAt; // when the spinner began (450 ms minimum dwell)
@property (nonatomic, assign) BOOL refreshEndPending;
@property (nonatomic, assign) UIEdgeInsets ownInsets; // what the page asked for; a turning refresh control adds its own
@property (nonatomic, assign) CGFloat extraInsetBottom; // the room for the keyboard
@property (nonatomic, assign) BOOL dirtyRefreshTriggered;
@property (nonatomic, assign) BOOL dirtyScrolledToTop;
@property (nonatomic, assign) BOOL voiceOverScrolls; // it is told once the scroll view stands
@property (nonatomic, assign) BOOL voiceOverPulls;   // on the way to the spinner
@property (nonatomic, assign) double lastOffsetY;
@property (nonatomic, assign) double lastOffsetTime;
@property (nonatomic, assign) float velocityY;
@property (nonatomic, assign) BOOL occluded;
@property (nonatomic, assign) BOOL wantsEdgeEffect;
@property (nonatomic, assign) BOOL usesAutoInset;
@property (nonatomic, assign) double rawOriginY;
@property (nonatomic, assign) double latestRequestedContentH;
@property (nonatomic, assign) double pendingScrollAnimUntil;
@property (nonatomic, assign) CGFloat openBar;    // the highest the bar was while the page rested at its top
@property (nonatomic, assign) CGSize openBarSize; // and the size the page had then
@property (nonatomic, assign) BOOL openBarHasSearch; // the search field was in sight then
@property (nonatomic, assign) BOOL goesToTop;     // on its way to the top, also after a tap on the status bar
@property (nonatomic, strong) BKIOSSwipeRowHost *swipeHost;
@property (nonatomic, strong) UIView *tileContainer;
@property (nonatomic, strong) BKTiledScrollPool *tilePool;
@end

@implementation BKIOSHostedScrollEntry
@end

// ----------------------------------------------------------------------------
// UIFocusItem for Metal-drawn rows / tiles (iPadOS keyboard & Full Keyboard Access)
// ----------------------------------------------------------------------------

@interface BKIOSCanvasView (R2P3Focus)
- (void)bkFocusDidMoveToNodeId:(uint32_t)nodeId surfaceId:(uint32_t)sid focused:(BOOL)focused;
@end

@interface BKIOSFocusItem : NSObject <UIFocusItem>
@property (nonatomic, assign) uint32_t nodeId;
@property (nonatomic, assign) uint32_t surfaceId;
@property (nonatomic, assign) CGRect itemFrame;
@property (nonatomic, assign) BOOL focusable;
@property (nonatomic, weak) BKIOSCanvasView *owner;
@property (nonatomic, weak) UIView *containerView;
@end

@implementation BKIOSFocusItem
- (CGRect)frame { return self.itemFrame; }
- (BOOL)canBecomeFocused { return self.focusable && self.owner != nil; }
- (id<UIFocusEnvironment>)parentFocusEnvironment { return self.containerView ?: (id<UIFocusEnvironment>)self.owner; }
- (NSArray<id<UIFocusEnvironment>> *)preferredFocusEnvironments { return @[]; }
- (id<UIFocusItemContainer>)focusItemContainer { return nil; }
- (void)setNeedsFocusUpdate { [(UIView *)self.owner setNeedsFocusUpdate]; }
- (void)updateFocusIfNeeded { [(UIView *)self.owner updateFocusIfNeeded]; }
- (BOOL)shouldUpdateFocusInContext:(UIFocusUpdateContext *)context { (void)context; return YES; }
- (UIFocusEffect *)focusEffect { return [UIFocusHaloEffect effectWithRoundedRect:self.itemFrame cornerRadius:12 curve:kCACornerCurveContinuous]; }
- (UIFocusGroupPriority)focusGroupPriority { return self.focusable ? UIFocusGroupPriorityPrioritized : UIFocusGroupPriorityIgnored; }
- (NSString *)focusGroupIdentifier { return [NSString stringWithFormat:@"bk.%u", self.surfaceId]; }
- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    (void)coordinator;
    BKIOSCanvasView *owner = self.owner;
    if (!owner) return;
    if (context.nextFocusedItem == self) {
        [owner bkFocusDidMoveToNodeId:self.nodeId surfaceId:self.surfaceId focused:YES];
    } else if (context.previouslyFocusedItem == self) {
        [owner bkFocusDidMoveToNodeId:self.nodeId surfaceId:self.surfaceId focused:NO];
    }
}
@end

/// Where the content begins when the page stands at its top. The room a turning refresh control takes is not part of it: a
/// page that shows its spinner is scrolled above its top. Under a large title that room is the navigation bar's.
static CGFloat bk_hosted_scroll_top(BKIOSHostedScrollEntry *e) {
    UIScrollView *sv = e.scrollView;
    if (!e.usesAutoInset) return e.ownInsets.top;
    CGFloat top = sv.adjustedContentInset.top;
    return e.refreshControl ? fmin(top, sv.safeAreaInsets.top + e.ownInsets.top) : top;
}

static void bk_after_frame(dispatch_block_t b);
static UIViewController *bk_view_owning_vc(UIView *v);

/// How high the navigation bar over a page is now. The page's top inset grows and shrinks by as much as the bar does.
static CGFloat bk_hosted_scroll_bar_height(UIScrollView *sv) {
    UINavigationController *nav = bk_view_owning_vc(sv).navigationController;
    return nav && !nav.navigationBarHidden ? nav.navigationBar.bounds.size.height : 0.0;
}

/// Whether the page's search field is in sight. At its top a page can still hide it until it is pulled down.
static BOOL bk_hosted_scroll_shows_search(UIScrollView *sv) {
    UISearchController *search = bk_view_owning_vc(sv).navigationItem.searchController;
    return search && search.searchBar.bounds.size.height > 1.0;
}

/// Notes how high the bar stands over a page that rests at its top: with its large title and its search field open.
static void bk_hosted_scroll_note_open_top(BKIOSHostedScrollEntry *e) {
    UIScrollView *sv = e.scrollView;
    if (!e.usesAutoInset || e.goesToTop || e.refreshControl.isRefreshing || sv.isTracking || sv.isDragging || sv.isDecelerating) return;
    if (fabs(sv.contentOffset.y + sv.adjustedContentInset.top) > 0.5) return;
    // The page can also rest right under a closed bar.
    CGFloat bar = bk_hosted_scroll_bar_height(sv);
    if (CGSizeEqualToSize(e.openBarSize, sv.bounds.size) && bar < e.openBar) return;
    e.openBar = bar;
    e.openBarSize = sv.bounds.size;
    e.openBarHasSearch = bk_hosted_scroll_shows_search(sv);
}

/// The offset of the top of a page. Further down the bar is closed and its inset is smaller, but it opens again on the way
/// up, so a scroll that aims at the inset of now stops with the first row under the title.
static CGFloat bk_hosted_scroll_top_offset(BKIOSHostedScrollEntry *e) {
    UIScrollView *sv = e.scrollView;
    CGFloat top = sv.adjustedContentInset.top;
    if (e.usesAutoInset && CGSizeEqualToSize(e.openBarSize, sv.bounds.size)) top += fmax(0.0, e.openBar - bk_hosted_scroll_bar_height(sv));
    return -top;
}

/// Changes the page's part of the insets. Where the scroll view itself holds the refresh control, UIKit counts the room of
/// the spinner in `contentInset` too and takes the same number away at the end, so that part must stay as it is.
static void bk_hosted_scroll_set_own_insets(BKIOSHostedScrollEntry *e, UIEdgeInsets own) {
    UIScrollView *sv = e.scrollView;
    UIEdgeInsets all = sv.contentInset, was = e.ownInsets;
    CGPoint at = sv.contentOffset;
    e.ownInsets = own;
    sv.contentInset = UIEdgeInsetsMake(all.top + own.top - was.top, all.left + own.left - was.left,
                                       all.bottom + own.bottom - was.bottom, all.right + own.right - was.right);
    // A page that was pulled down while the keyboard was up glides back as the keyboard goes. UIKit puts it at its top at once.
    if (!sv.isTracking && at.y < sv.contentOffset.y - 1.0 && at.y < -sv.adjustedContentInset.top - 1.0) {
        sv.contentOffset = at;
        bk_after_frame(^{ [sv setContentOffset:CGPointMake(at.x, -sv.adjustedContentInset.top) animated:YES]; });
    }
}
