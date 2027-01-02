// ----------------------------------------------------------------------------
// Hosted Native macOS NSScrollView Overlay (Authentic AppKit Elastic Bounce,
// Native Overlay/Legacy NSScrollers, 2D Table Scroll & Unified Toolbar Edge Blur)
// ----------------------------------------------------------------------------

@interface BKMacHostedDocView : BKFlippedView
@end

@implementation BKMacHostedDocView
- (BOOL)isOpaque { return NO; }
+ (BOOL)isCompatibleWithResponsiveScrolling { return NO; }
- (BOOL)isAccessibilityElement { return NO; }
// Hosted clips live inside docView; wheel events over them bubble here and scroll this list.
- (void)scrollWheel:(NSEvent *)event {
    NSScrollView *sv = self.enclosingScrollView;
    if (sv) [sv scrollWheel:event];
    else [super scrollWheel:event];
}
@end

@interface BKMacHostedScrollView : NSScrollView
@property (nonatomic, assign) uint32_t bkScrollId;
@property (nonatomic, assign) int32_t bkZIndex;
@property (nonatomic, copy) NSArray<NSValue *> *bkOccluders;
@end

@implementation BKMacHostedScrollView
+ (BOOL)isCompatibleWithResponsiveScrolling { return NO; }
- (BOOL)isAccessibilityElement { return NO; }
- (NSView *)hitTest:(NSPoint)point {
    if (self.hidden || self.alphaValue < 0.01) return nil;
    if (self.bkOccluders.count > 0) {
        for (NSValue *v in self.bkOccluders) {
            if (NSPointInRect(point, v.rectValue)) return nil;
        }
    }
    NSView *hit = [super hitTest:point];
    if (!hit) return nil;
    if ([hit isKindOfClass:[NSScroller class]]) return hit;
    // Hosted AppKit controls/text fields live inside docView: descendant controls always
    // receive clicks (including mouseDown); only scroll background passes through to the canvas.
    if (hit != self && hit != self.contentView && hit != self.documentView) return hit;
    NSEvent *ev = [NSApp currentEvent];
    if (ev) {
        NSEventType t = ev.type;
        if (t == NSEventTypeScrollWheel || t == NSEventTypeMagnify || t == NSEventTypeSmartMagnify) {
            return hit;
        }
    }
    return nil;
}
@end

@implementation BKMacScrollHostView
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

@interface BKMacHostedScrollEntry : NSObject
@property (nonatomic, assign) uint32_t scrollId;
@property (nonatomic, strong) BKMacHostedScrollView *scrollView;
@property (nonatomic, strong) BKMacHostedDocView *docView;
@property (nonatomic, assign) CGRect lastFrame;
@property (nonatomic, assign) double lastDocW;
@property (nonatomic, assign) double lastDocH;
@property (nonatomic, assign) double offsetX;
@property (nonatomic, assign) double offsetY;
@property (nonatomic, assign) double contentY;
@property (nonatomic, assign) float velY;
@property (nonatomic, assign) double lastChangeTime;
@property (nonatomic, assign) BOOL isLiveScrolling;
/// BK_NSV_POLL_TO_TOP or _TO_END while Home or End scrolls there, and until the rows it came to have been drawn
@property (nonatomic, assign) uint32_t edgeFlag;
/// While the Page Up and Page Down keys scroll: AppKit's animation goes to a place of its own
@property (nonatomic, assign) BOOL isPaging;
/// The number of the animated scroll now running, 0 for none
@property (nonatomic, assign) uint32_t animation;
@property (nonatomic, assign) BOOL usedThisFrame;
@property (nonatomic, assign) BOOL suppressingBounds;
@property (nonatomic, strong) BKTiledScrollPool *tilePool;
- (void)drawnAtX:(double)x y:(double)y;
- (void)drawnFromY:(double)y;
- (BOOL)takeMovedSinceDrawn;
- (void)animateToOrigin:(NSPoint)p done:(void (^)(void))done;
- (void)putAtOrigin:(NSPoint)p;
- (void)stopAnimationAt:(NSPoint)p;
- (BOOL)isHeld;
@end

@implementation BKMacHostedScrollEntry {
    BOOL _drawn;
    double _drawnX, _drawnY;
    BOOL _drawnFrom;
    double _drawnContentY;
}
/// The place the app draws the rows for in this frame.
- (void)drawnAtX:(double)x y:(double)y { _drawn = YES; _drawnFrom = NO; _drawnX = x; _drawnY = y; }
/// Where on the canvas the app takes the first row to be. It is told so before the scroll view gets its frame for this frame.
- (void)drawnFromY:(double)y { _drawnFrom = YES; _drawnContentY = y; }
- (BOOL)takeMovedSinceDrawn {
    BOOL moved = _drawn && (fabs(_offsetX - _drawnX) > 0.5 || fabs(_offsetY - _drawnY) > 0.5 ||
                            (_drawnFrom && fabs(_contentY - _drawnContentY) > 0.5));
    _drawn = NO;
    _drawnFrom = NO;
    return moved;
}
/// Whether AppKit animates the list by a page, for the keys or a click beside the scroll bar's knob. Put elsewhere before
/// that ends, the list would stop on the way.
- (BOOL)isHeld {
    if (!_isLiveScrolling) return NO;
    NSScrollerPart part = _scrollView.verticalScroller.hitPart;
    return _isPaging || part == NSScrollerDecrementPage || part == NSScrollerIncrementPage;
}
/// The app scrolls the list while it is paging, and AppKit won't say any more that this has ended.
- (void)endPaging {
    if (!_isPaging) return;
    _isPaging = NO;
    _isLiveScrolling = NO;
}
- (void)animateToOrigin:(NSPoint)p done:(void (^)(void))done {
    [self endPaging];
    static uint32_t runs = 0;
    uint32_t run = ++runs;
    _animation = run;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ac) {
        ac.allowsImplicitAnimation = YES;
        ac.duration = bk_reduce_motion_enabled() ? 0.0 : 0.28;
        [self.scrollView.contentView.animator setBoundsOrigin:p];
    } completionHandler:^{
        if (self.animation != run) return;
        self.animation = 0u;
        done();
    }];
    [self.scrollView reflectScrolledClipView:self.scrollView.contentView];
}
/// Before the app puts the list somewhere.
- (void)putAtOrigin:(NSPoint)p {
    [self endPaging];
    [self stopAnimationAt:p];
}
/// An animation still running would take the list to its own end in the next step.
- (void)stopAnimationAt:(NSPoint)p {
    if (_animation == 0u) return;
    _animation = 0u;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ac) {
        ac.duration = 0.0;
        [self.scrollView.contentView.animator setBoundsOrigin:p];
    }];
}
@end

static NSComparisonResult bk_compare_mac_scroll_views(__kindof NSView *a, __kindof NSView *b, void *ctx) {
    (void)ctx;
    int32_t za = [a isKindOfClass:[BKMacHostedScrollView class]] ? ((BKMacHostedScrollView *)a).bkZIndex : 0;
    int32_t zb = [b isKindOfClass:[BKMacHostedScrollView class]] ? ((BKMacHostedScrollView *)b).bkZIndex : 0;
    if (za < zb) return NSOrderedAscending;
    if (za > zb) return NSOrderedDescending;
    return NSOrderedSame;
}
