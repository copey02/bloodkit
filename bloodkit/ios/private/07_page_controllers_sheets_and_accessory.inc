
// ----------------------------------------------------------------------------
// Hosted Native iOS UINavigationBar, UITabBarController, Multi-Surface Pages & Sheets
// ----------------------------------------------------------------------------

#include "../../mac/bloodkit_ui_tokens.h"

@class BKIOSHostedBarsManager;
@class BKIOSViewController;
@class BKIOSHostedSheetVC;
@class BKIOSZoomHandle;

@interface BKIOSZoomSourceView : UIImageView
@end

@implementation BKIOSZoomSourceView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.userInteractionEnabled = NO;
    self.clipsToBounds = YES;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.contentMode = UIViewContentModeScaleToFill;
    self.backgroundColor = [UIColor clearColor];
    self.isAccessibilityElement = NO;
    return self;
}
@end

@interface BKIOSZoomHandle : NSObject
@property (nonatomic, weak) BKIOSCanvasView *sourceCanvas;
@property (nonatomic, strong) BKIOSZoomSourceView *sourceView;
@property (nonatomic, assign) uint32_t sourceId;
@property (nonatomic, assign) CGRect liveRect;
@property (nonatomic, assign) CGRect lastCfgRect;
@property (nonatomic, assign) CGFloat cornerRadius;
@property (nonatomic, assign) BOOL sourceVisible;
@property (nonatomic, assign) BOOL hasAlignRect;
@property (nonatomic, assign) CGRect alignRect;
@property (nonatomic, assign) BOOL hasLiveAlign;
@property (nonatomic, assign) CGRect liveAlignRect;
@property (nonatomic, assign) BOOL fromAccessory;
@property (nonatomic, assign) BOOL dimBlur;
@property (nonatomic, assign) float dimmingAlpha;
@property (nonatomic, assign) BOOL dismissDisabled;
@property (nonatomic, assign) BOOL active;
@end

@implementation BKIOSZoomHandle
@end

@class BKIOSHostedBarsManager;

@interface BKIOSCanvasView (MultiSurfaceInternal)
@property (nonatomic, readonly) BKIOSHostedBarsManager *hostedBars;
@property (nonatomic, assign) BOOL bkHasPresentedFrame;
@property (nonatomic, assign) BOOL bkOutOfSight;
@property (nonatomic, readonly) double bkFrameTarget;
- (BKIOSCanvasView *)createSubSurfaceForOwnerVC:(UIViewController *)ownerVC;
- (void)unregisterSubSurface:(uint32_t)surfaceId;
- (BKIOSCanvasView *)activeSurfaceCanvas;
- (BKIOSCanvasView *)canvasForSurfaceId:(uint32_t)surfaceId;
- (void)bindSurfaceId:(uint32_t)surfaceId;
- (uint32_t)fillPageSurfaceInfo:(uint32_t)navLevel outInfo:(BkSurfaceInfo *)outInfo;
- (void)syncIOSSplit:(const BkIOSSplitConfig *)cfg
       primaryLevels:(const BkHostedNavLevel *)primaryLevels primaryCount:(size_t)primaryCount
     secondaryLevels:(const BkHostedNavLevel *)secondaryLevels secondaryCount:(size_t)secondaryCount
             buttons:(const BkHostedBarButton *)buttons buttonCount:(size_t)buttonCount
           menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
             strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
- (void)fillIOSSplitLayout:(BkIOSSplitLayout *)outLayout;
- (uint32_t)fillIOSSplitPageInfo:(uint32_t)column navLevel:(uint32_t)navLevel outInfo:(BkSurfaceInfo *)outInfo;
- (uint32_t)syncHostedSheet:(uint32_t)sheetId open:(BOOL)open cfg:(const BkHostedSheetConfig *)cfg outInfo:(BkSurfaceInfo *)outInfo;
- (uint32_t)syncHostedSheet:(uint32_t)sheetId open:(BOOL)open cfg:(const BkHostedSheetConfig *)cfg options:(const BkSheetOptions *)opts outInfo:(BkSurfaceInfo *)outInfo;
- (uint32_t)selectedDetentForSheet:(uint32_t)sheetId;
- (BOOL)isDismissingSheet:(uint32_t)sheetId;
- (void)fillSurfaceInfo:(BkSurfaceInfo *)outInfo visible:(BOOL)visible dismissed:(BOOL)dismissed detent:(uint32_t)detent;
- (void)setBehindWindowMode:(uint32_t)mode;
- (void)updateDrawableMetrics;
- (void)updateSubSurfaceDrawableMetrics;
- (void)syncRenderForTransition;
- (CGRect)liveBounds;
- (void)showPageColorOf:(const BkUIInstance *)u frame:(const BkFrameHeader *)hdr;
- (void)beginLiveResize;
- (void)endLiveResize;
- (void)endRowPress:(BOOL)animated;
- (void)rowPressForTransition:(id<UIViewControllerTransitionCoordinator>)tc arriving:(BOOL)arriving;
- (UIImage *)snapshotPreviewImageForRect:(CGRect)rectPt;
- (uint32_t)activeZoomSourceId;
- (void)registerOutgoingZoom:(BKIOSZoomHandle *)zh;
- (void)updateOutgoingZoomSourceId:(uint32_t)sourceId rect:(CGRect)rect cornerRadius:(CGFloat)cr visible:(BOOL)visible;
- (void)setIncomingZoomAlignmentRect:(CGRect)rect;
- (void)runPreTransitionDrawPass;
- (BOOL)drawnWithCurrentRoom;
- (void)syncZoomHandle:(BKIOSZoomHandle *)zh sourceId:(uint32_t)sourceId rect:(CGRect)rect cornerRadius:(CGFloat)cr
              hasAlign:(BOOL)hasAlign alignRect:(CGRect)alignRect dismissDisabled:(BOOL)dismissDisabled;
- (void)releaseOutgoingZoom:(BKIOSZoomHandle *)zh;
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 180000
- (UIViewControllerTransition *)makeZoomTransitionForHandle:(BKIOSZoomHandle *)zh API_AVAILABLE(ios(18.0));
#endif
@end

@interface BKIOSCanvasView (ScrollEdges)
- (UIScrollView *)bkEdgeScroll;
/// How high a sheet has to be to show all of this canvas's form, without the room for the home indicator. 0 before the form is
/// laid out at the canvas's width. `bar` is what the bar above it takes, for as long as UIKit hasn't put it there.
- (CGFloat)formHeightWithBar:(CGFloat)bar;
@end

/// One region of glass behind a canvas (`syncGlassRegions:`), or the solid plate that stands in for it.
@interface BKIOSGlassView : UIVisualEffectView
@property (nonatomic, strong) UIVisualEffect *glass; // nil for a plate
@property (nonatomic, readonly) BOOL gone;           // it is on its way out, or was already
/// Turns a new view into a plate in the colour of the page, with `tint` over it.
- (void)showSolidWithTint:(UIColor *)tint;
/// Melts the glass away or brings it back, from wherever it is on the way. `then` runs once it has gone for good.
- (void)setGone:(BOOL)gone then:(dispatch_block_t)then;
@end
@implementation BKIOSGlassView {
    uint32_t _turn;
}
- (void)showSolidWithTint:(UIColor *)tint {
    self.contentView.backgroundColor = !tint ? UIColor.systemBackgroundColor : [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
        CGFloat r = 0, g = 0, b = 0, a = 0, pr = 0, pg = 0, pb = 0, pa = 0;
        [tint getRed:&r green:&g blue:&b alpha:&a];
        [[UIColor.systemBackgroundColor resolvedColorWithTraitCollection:t] getRed:&pr green:&pg blue:&pb alpha:&pa];
        return [UIColor colorWithRed:pr + (r - pr) * a green:pg + (g - pg) * a blue:pb + (b - pb) * a alpha:1.0];
    }];
    if (self.layer.borderWidth > 0.0) return; // it is a plate already
    self.clipsToBounds = YES;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 0.5;
    [self takeEdge];
    [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class, UITraitAccessibilityContrast.class] withAction:@selector(takeEdge)];
}
- (void)takeEdge {
    self.layer.borderColor = [UIColor.separatorColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}
- (void)setGone:(BOOL)gone then:(dispatch_block_t)then {
    _gone = gone;
    uint32_t turn = ++_turn;
    if (bk_reduce_motion_enabled()) {
        [UIView performWithoutAnimation:^{ self.effect = gone ? nil : self.glass; }];
        if (then) then();
        return;
    }
    [UIView animateWithDuration:0.2 delay:0.0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
        self.effect = gone ? nil : self.glass;
    } completion:^(BOOL finished) {
        (void)finished;
        if (self->_turn == turn && then) then();
    }];
}
@end

/// The tabs of a page, in the navigation bar.
@interface BKIOSNavTabs : UISegmentedControl
@property (nonatomic, assign) uint64_t bkKey;        // which tabs it was made for
@property (nonatomic, assign) uint64_t bkPickEvent;  // the event of the last pick
@end
@implementation BKIOSNavTabs
@end

@interface BKIOSNavPageViewController : UIViewController
@property (nonatomic, strong) UIView *bkSnapshot;
@property (nonatomic, assign) uint32_t bkLevelIndex;
@property (nonatomic, assign) uint64_t bkLastNavHash;
@property (nonatomic, assign) uint32_t bkLargeTitleMode;
@property (nonatomic, strong) UISearchController *bkSearchController;
@property (nonatomic, assign) BOOL bkSuppressSearchEvent;
@property (nonatomic, assign) BOOL bkMultiSurface;
@property (nonatomic, strong) BKIOSCanvasView *bkSurfaceCanvas;
@property (nonatomic, weak) BKIOSCanvasView *bkCanvasView;
@property (nonatomic, strong) BKIOSZoomHandle *bkZoomHandle;
@end

@implementation BKIOSNavPageViewController
- (UIScrollView *)contentScrollViewForEdge:(NSDirectionalRectEdge)edge {
    return [(_bkSurfaceCanvas ?: _bkCanvasView) bkEdgeScroll] ?: [super contentScrollViewForEdge:edge];
}
- (void)preserveCanvas:(UIView *)canvas {
    if (canvas.superview != self.view || _bkSnapshot) return;
    _bkSnapshot = [canvas snapshotViewAfterScreenUpdates:NO];
    if (!_bkSnapshot) return;
    _bkSnapshot.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _bkSnapshot.userInteractionEnabled = NO;
    [self.view addSubview:_bkSnapshot];
}
- (void)loadView {
    CGRect f = (_bkCanvasView && _bkCanvasView.bounds.size.width > 1.0) ? _bkCanvasView.bounds : CGRectMake(0, 0, 393, 852);
    UIView *v = [[UIView alloc] initWithFrame:f];
    v.backgroundColor = _bkMultiSurface ? [UIColor systemBackgroundColor] : [UIColor clearColor];
    v.opaque = _bkMultiSurface;
    self.view = v;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if (_bkMultiSurface && _bkSurfaceCanvas && _bkSurfaceCanvas.superview != self.view) {
        _bkSurfaceCanvas.frame = self.view.bounds;
        _bkSurfaceCanvas.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.view insertSubview:_bkSurfaceCanvas atIndex:0];
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (_bkSurfaceCanvas) {
        if (!CGRectEqualToRect(_bkSurfaceCanvas.frame, self.view.bounds)) {
            _bkSurfaceCanvas.frame = self.view.bounds;
        }
        [_bkSurfaceCanvas updateSubSurfaceDrawableMetrics];
    }
}
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    _bkSurfaceCanvas.bkOutOfSight = YES;
}
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    if (_bkSurfaceCanvas) {
        [_bkSurfaceCanvas safeAreaInsetsDidChange];
    } else if (self.bkCanvasView) {
        [self.bkCanvasView safeAreaInsetsDidChange];
    }
}
- (UIStatusBarStyle)preferredStatusBarStyle {
    BKIOSCanvasView *cv = _bkCanvasView ?: _bkSurfaceCanvas;
    BkWindowSlot *slot = cv ? bk_slot_get(cv.bkHandle) : NULL;
    if (slot) {
        uint32_t eff = (slot->status_bar_style != 0u) ? slot->status_bar_style : slot->inferred_status_bar_style;
        if (eff == 1u) return UIStatusBarStyleLightContent;
        if (eff == 2u) return UIStatusBarStyleDarkContent;
    }
    return UIStatusBarStyleDefault;
}
- (void)dealloc {
    if (_bkZoomHandle && _bkZoomHandle.sourceCanvas) {
        [_bkZoomHandle.sourceCanvas releaseOutgoingZoom:_bkZoomHandle];
        _bkZoomHandle = nil;
    }
    if (_bkSurfaceCanvas && _bkCanvasView) {
        uint32_t sid = _bkSurfaceCanvas.bkSurfaceId;
        [_bkCanvasView unregisterSubSurface:sid];
    }
}
@end

@interface BKIOSSplitHolder : NSObject
@property (nonatomic, strong) UISplitViewController *splitVC;
@property (nonatomic, strong) UINavigationController *primaryNav;
@property (nonatomic, strong) UINavigationController *secondaryNav;
@property (nonatomic, copy) NSArray<UIViewController *> *primaryPending;
@property (nonatomic, copy) NSArray<UIViewController *> *secondaryPending;
@property (nonatomic, assign) BOOL lastShowSecondary;
@property (nonatomic, assign) BOOL hasLastShowSecondary;
@property (nonatomic, assign) BOOL secondaryIsUp;      // in the narrow layout, UIKit has the second column's page on top of the list
@property (nonatomic, assign) BOOL secondaryPopPending; // UIKit took it off, but the app must hear of it in this tab
@property (nonatomic, assign) BOOL secondaryPopped;    // the narrow layout took the second column's page off the screen
@property (nonatomic, assign) BOOL secondaryCovered;   // that layout started with the list on top of it
@property (nonatomic, assign) BOOL expanding;          // UIKit takes that page off the list to put it beside it: nobody popped it
@property (nonatomic, assign) uint32_t secondaryPage;  // what that column shows, as the app calls it
@property (nonatomic, assign) uint32_t lastFlags;
@property (nonatomic, assign) double slideAnimUntil;
@property (nonatomic, assign) CGFloat sidebarExtraGap;
@property (nonatomic, strong) CALayer *slideLayer;
@property (nonatomic, assign) BOOL wasOverPage;
@property (nonatomic, assign) double lastSlideTarget;
@property (nonatomic, assign) double slideFallbackBeginTime;
@property (nonatomic, assign) CGFloat lastSlideOffset;
@property (nonatomic, assign) BOOL hasSteppedSlide;
@property (nonatomic, assign) double forcePrimaryVisibleUntil;
@property (nonatomic, assign) BOOL turning;  // the window changes size: what moves the sidebar then is not a slide of its own
- (BOOL)sidebarIsOverPage;
- (BOOL)stepSlideTo:(double)target from:(CALayer *)layer root:(CALayer *)root offset:(CGFloat *)offset;
- (void)endSlide;
@end

/// What is left of a spring `t` seconds in: 1 at the start, 0 at rest.
static double bk_spring_left(CASpringAnimation *a, double t) {
    if (t <= 0.0) return 1.0;
    if (a.mass <= 0.0 || a.stiffness <= 0.0) return 0.0;
    double w = sqrt(a.stiffness / a.mass), z = a.damping / (2.0 * sqrt(a.stiffness * a.mass)), v = a.initialVelocity;
    if (z < 0.9999) { double d = w * sqrt(1.0 - z * z); return exp(-z * w * t) * (cos(d * t) + (z * w - v) / d * sin(d * t)); }
    if (z < 1.0001) return exp(-w * t) * (1.0 + (w - v) * t);
    double q = w * sqrt(z * z - 1.0), r1 = -z * w + q, r2 = -z * w - q, c = (-v - r2) / (r1 - r2);
    return c * exp(r1 * t) + (1.0 - c) * exp(r2 * t);
}

@implementation BKIOSSplitHolder
- (void)dealloc {
    [self endSlide];
}
/// While UIKit's spring slides the sidebar, holds the column's clock and moves it on once per frame of ours, as interactive
/// transitions do. The render server would otherwise move the column on its own time, up to a frame away from our page.
/// `offset` is how far the column is from its resting place in this frame. Returns NO when there is no slide to step.
- (BOOL)stepSlideTo:(double)target from:(CALayer *)layer root:(CALayer *)root offset:(CGFloat *)offset {
    if (self.turning) return NO;
    // Reuse the stepped offset if layout & page info both query the same frame target.
    if (self.hasSteppedSlide && self.slideLayer && fabs(target - self.lastSlideTarget) < 1e-6) {
        if (offset) *offset = self.lastSlideOffset;
        return YES;
    }
    CALayer *moving = nil; CGFloat dx = 0.0; BOOL running = NO;
    BOOL anyUnresolvedBegin = NO;
    for (CALayer *l = layer; l && l != root && !moving; l = l.superlayer) {
        for (NSString *k in l.animationKeys) {
            CASpringAnimation *a = (CASpringAnimation *)[l animationForKey:k];
            if (![a isKindOfClass:[CASpringAnimation class]] || !a.additive || ![a.keyPath isEqualToString:@"position"]) continue;
            moving = l;
            double bt = a.beginTime;
            if (bt <= 0.0) {
                anyUnresolvedBegin = YES;
                if (self.slideLayer == l && self.slideFallbackBeginTime > 0.0) {
                    bt = self.slideFallbackBeginTime;
                } else {
                    bt = target;
                }
            }
            double t = fmax(0.0, target - bt);
            if (t < a.duration) running = YES;
            dx += [a.fromValue CGPointValue].x * bk_spring_left(a, t);
        }
    }
    if (self.slideLayer && (self.slideLayer != moving || !running)) [self endSlide];
    if (!running) {
        self.hasSteppedSlide = NO;
        return NO;
    }
    if (!self.slideLayer) {
        self.slideLayer = moving;
        self.slideFallbackBeginTime = anyUnresolvedBegin ? target : 0.0;
    } else if (anyUnresolvedBegin && self.slideFallbackBeginTime <= 0.0) {
        self.slideFallbackBeginTime = target;
    }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    moving.speed = 0.0f; moving.timeOffset = target;
    [CATransaction commit];
    // A page that stops drawing must not leave the column half way.
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(endSlide) object:nil];
    [self performSelector:@selector(endSlide) withObject:nil afterDelay:0.25 inModes:@[NSRunLoopCommonModes]];
    self.lastSlideTarget = target;
    self.lastSlideOffset = dx;
    self.hasSteppedSlide = YES;
    if (offset) *offset = dx;
    return YES;
}
/// YES when the sidebar slides over the page instead of beside it. While it's hidden, or on its way out, the last answer stands.
- (BOOL)sidebarIsOverPage {
    UISplitViewControllerDisplayMode m = self.splitVC.displayMode;
    if (m == UISplitViewControllerDisplayModeOneOverSecondary) self.wasOverPage = YES;
    else if (m != UISplitViewControllerDisplayModeSecondaryOnly) self.wasOverPage = NO;
    else if (self.splitVC.splitBehavior == UISplitViewControllerSplitBehaviorOverlay) self.wasOverPage = YES;
    else if (self.splitVC.splitBehavior == UISplitViewControllerSplitBehaviorTile) self.wasOverPage = NO;
    return self.wasOverPage;
}
- (void)endSlide {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(endSlide) object:nil];
    self.hasSteppedSlide = NO;
    self.lastSlideOffset = 0.0;
    self.slideFallbackBeginTime = 0.0;
    if (!self.slideLayer) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    self.slideLayer.speed = 1.0f; self.slideLayer.timeOffset = 0.0;
    [CATransaction commit];
    self.slideLayer = nil;
}
@end

@interface BKIOSHostedTabSlotVC : UIViewController
@property (nonatomic, assign) uint32_t bkTabIndex;
@property (nonatomic, assign) uint32_t bkTabToken;
@property (nonatomic, assign) BOOL bkIsSearch;
@property (nonatomic, strong) UINavigationController *bkTabNavController;
@property (nonatomic, strong) BKIOSSplitHolder *bkSplitHolder;
@property (nonatomic, weak) BKIOSCanvasView *bkCanvasView;
@end

@implementation BKIOSHostedTabSlotVC
- (UIScrollView *)contentScrollViewForEdge:(NSDirectionalRectEdge)edge {
    return [_bkTabNavController.topViewController contentScrollViewForEdge:edge] ?: [super contentScrollViewForEdge:edge];
}
- (void)loadView {
    CGRect f = (_bkCanvasView && _bkCanvasView.bounds.size.width > 1.0) ? _bkCanvasView.bounds : CGRectMake(0, 0, 393, 852);
    UIView *v = [[UIView alloc] initWithFrame:f];
    v.backgroundColor = [UIColor clearColor];
    v.opaque = NO;
    self.view = v;
}
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    if (!_bkTabNavController && !_bkSplitHolder && self.bkCanvasView) {
        [self.bkCanvasView safeAreaInsetsDidChange];
    }
}
@end

@interface BKIOSNavigationController : UINavigationController
@property (nonatomic, assign) uint32_t bkOwnerToken; // Remains with the stack, including during a delayed Back.
@property (nonatomic, assign) uint32_t bkAppDepth;  // the pages above the first one, as the app knows them
@property (nonatomic, assign) uint64_t bkPopEvent;  // the number of the last event that told it of a page UIKit took away
@end

@implementation BKIOSNavigationController
- (void)bkHideUnusedToolbarFromAX {
    if (!self.toolbarHidden) return;
    for (UIView *sub in self.view.subviews) {
        if (sub == self.navigationBar) continue;
        // Only hide genuinely empty UIToolbar instances (never floating/side-rail bar containers with buttons!)
        if ([sub isKindOfClass:[UIToolbar class]]) {
            UIToolbar *tb = (UIToolbar *)sub;
            if (tb.items.count == 0) {
                tb.accessibilityElementsHidden = YES;
                tb.isAccessibilityElement = NO;
                tb.accessibilityContainerType = UIAccessibilityContainerTypeNone;
                tb.hidden = YES;
            }
        }
    }
}
- (void)viewDidLoad {
    [super viewDidLoad];
    [self bkHideUnusedToolbarFromAX];
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withAction:@selector(bkTextSizeChanged)];
}
- (void)bkTextSizeChanged {
    // The bar may get the new text size after this controller.
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf bkFitLargeTitle]; });
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self bkHideUnusedToolbarFromAX];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self bkHideUnusedToolbarFromAX];
}
/// When the text size changes, UIKit gives the large title another size. It makes the bar as high as that needs only through
/// the page's scroll view: on a page without one, larger text lost its top under the old bar.
- (void)bkFitLargeTitle {
    UINavigationBar *bar = self.navigationBar;
    if (self.navigationBarHidden || !bar.prefersLargeTitles || self.transitionCoordinator || !bar.window ||
        [self.topViewController contentScrollViewForEdge:NSDirectionalRectEdgeTop]) return;
    CGFloat height = [bar sizeThatFits:CGSizeMake(bar.bounds.size.width, 0.0)].height;
    if (fabs(height - bar.bounds.size.height) <= 0.5) return;
    [bar sizeToFit];
    [self.view setNeedsLayout];
}
@end

@class BKIOSNowPlayingView;
@interface BKIOSHostedSheetVC : UIViewController <UISheetPresentationControllerDelegate, UIAdaptivePresentationControllerDelegate>
@property (nonatomic, assign) uint32_t bkSheetId;
@property (nonatomic, strong) BKIOSCanvasView *bkSurfaceCanvas;
@property (nonatomic, weak) BKIOSCanvasView *bkMasterCanvas;
// The navigation stack owns this controller as its root.
@property (nonatomic, weak) UINavigationController *bkSheetNav;
@property (nonatomic, weak) UIView *bkModalHiddenView;
@property (nonatomic, weak) UIView *bkPresenterView;
@property (nonatomic) BkSheetOptions bkOptions;
@property (nonatomic) BOOL bkUsesOrdinals;
@property (nonatomic) uint32_t bkRequestedDetent;
@property (nonatomic) UIView *bkFoldAnchor;
@property (nonatomic) CGRect bkFreeRegion;
@property (nonatomic, assign) uint64_t bkLastNavHash;
@property (nonatomic, assign) BOOL bkHasNavBar;
@property (nonatomic, assign) BOOL bkHasFormHeaderBar;
/// The first frame was laid out before its header became a navigation bar, and has to be drawn once more to be shown.
@property (nonatomic, assign) BOOL bkHeaderCameLate;
@property (nonatomic, copy) NSString *bkFormHeaderTitle;
@property (nonatomic, copy) NSString *bkFormHeaderConfirmSym;
@property (nonatomic, copy) NSString *bkFormHeaderConfirmTitle;
@property (nonatomic, assign) uint32_t bkFormHeaderCloseAxId;
@property (nonatomic, assign) uint32_t bkFormHeaderConfirmAxId;
@property (nonatomic, assign) BOOL bkFormHeaderConfirmEnabled;
@property (nonatomic, assign) uint32_t bkFormHeaderTintArgb;
@property (nonatomic, strong) UIBarButtonItem *bkFormHeaderCloseItem;
@property (nonatomic, strong) UIBarButtonItem *bkFormHeaderConfirmItem;
/// The confirm button destroys something, and is red whatever the sheet's tint is.
@property (nonatomic, assign) BOOL bkConfirmDestroys;
@property (nonatomic, assign) BOOL bkIsFullScreen;
/// The full player, which covers the canvas. It opens out of the player bar and closes into it by itself.
@property (nonatomic, strong) BKIOSNowPlayingView *bkNowPlaying;
@property (nonatomic, assign) BOOL bkIsPlayer;
/// The full player reaches the status bar
@property (nonatomic, assign) BOOL bkPlayerIsUp;
@property (nonatomic, assign) BOOL userDismissed;
@property (nonatomic, assign) uint32_t currentDetent;
@property (nonatomic, assign) uint32_t lastAppliedDetent;
@property (nonatomic, assign) uint32_t lastFlags;
@property (nonatomic, strong) BKIOSZoomHandle *bkZoomHandle;
/// How high the form is in the free part of a folded window, 0 where the window isn't divided or that isn't known yet.
@property (nonatomic, assign) CGFloat bkFoldFit;
- (void)restoreModalHiddenView;
- (void)updateModalAccessibilityForDetent;
- (BOOL)takeCanvasBacking;
@end

static CGRect bk_sheet_free_region(CGRect bounds, CGRect band) {
    band = CGRectIntersection(bounds, band);
    if (CGRectIsEmpty(band)) return bounds;
    BOOL vertical = band.size.height > band.size.width;
    CGFloat center = vertical ? CGRectGetMidX(band) : CGRectGetMidY(band);
    CGFloat half = MAX(20, (vertical ? band.size.width : band.size.height) / 2);
    CGRect a = bounds, b = bounds;
    if (vertical) {
        a.size.width = center - half - CGRectGetMinX(bounds);
        b.origin.x = center + half;
        b.size.width = CGRectGetMaxX(bounds) - b.origin.x;
        return a.size.width > b.size.width ? a : b;
    }
    a.size.height = center - half - CGRectGetMinY(bounds);
    b.origin.y = center + half;
    b.size.height = CGRectGetMaxY(bounds) - b.origin.y;
    // Of two equal halves the upper one: on a phone that stands like a laptop the keyboard fills the lower one
    return a.size.height >= b.size.height ? a : b;
}

@implementation BKIOSHostedSheetVC
- (void)fitFold {
    UIWindow *window = _bkMasterCanvas.window;
    if (!window || _bkIsFullScreen || _bkSheetNav.isBeingDismissed) return;
    CGRect free = window.bounds;
    if (@available(iOS 27.1, *)) {
        for (UIViewReservedRegion *r in [window reservedRegionsOfKind:UIViewReservedRegionKind.divisionRegionKind options:0]) {
            if (r.active) free = bk_sheet_free_region(free, r.frame);
        }
    }
    if (!CGRectEqualToRect(free, window.bounds)) {
        // After this frame the form's scroll view knows how high the form is
        __weak typeof(self) weakSelf = self;
        bk_after_frame(^{ [weakSelf fitFormBesideFold]; });
    }
    if (CGRectEqualToRect(free, _bkFreeRegion)) return;
    _bkFreeRegion = free;
    _bkFoldFit = 0.0;
    UISheetPresentationController *sheet = _bkSheetNav.sheetPresentationController;
    BOOL split = !CGRectEqualToRect(free, window.bounds);
    sheet.prefersPageSizing = !split;
    sheet.widthFollowsPreferredContentSizeWhenEdgeAttached = split;
    if (split) {
        if (!_bkFoldAnchor) {
            _bkFoldAnchor = [[UIView alloc] init];
            _bkFoldAnchor.userInteractionEnabled = NO;
            _bkFoldAnchor.accessibilityElementsHidden = YES;
            [window insertSubview:_bkFoldAnchor atIndex:0];
        }
        _bkFoldAnchor.frame = free;
        sheet.sourceView = _bkFoldAnchor;
        _bkSheetNav.preferredContentSize = CGSizeMake(MIN(540, MAX(1, free.size.width - 16)), MAX(1, free.size.height - 16));
    } else {
        sheet.sourceView = nil;
        [_bkFoldAnchor removeFromSuperview];
        _bkFoldAnchor = nil;
        _bkSheetNav.preferredContentSize = CGSizeZero;
    }
    [sheet invalidateDetents];
}

/// An app's form is measured for a sheet as wide as the window allows. Beside a fold the sheet is narrower, its rows wrap sooner
/// and the form is higher, so there the sheet goes by the height that the form really got.
- (void)fitFormBesideFold {
    if (!_bkFoldAnchor || _bkIsFullScreen || _userDismissed || _bkSheetNav.isBeingDismissed) return;
    BOOL fits = NO;
    for (uint32_t i = 0; i < _bkOptions.count; i++) fits |= _bkOptions.detents[i].kind == BK_DETENT_FIT;
    CGFloat h = fits ? [_bkSurfaceCanvas formHeightWithBar:_bkHasFormHeaderBar ? 56.0 : 0.0] : 0.0;
    if (h <= 0.0 || fabs(h - _bkFoldFit) < 0.5) return;
    _bkFoldFit = h;
    UISheetPresentationController *sheet = _bkSheetNav.sheetPresentationController;
    if (!_bkSheetNav.presentingViewController || _bkSheetNav.isBeingPresented || bk_reduce_motion_enabled()) [sheet invalidateDetents];
    else [sheet animateChanges:^{ [sheet invalidateDetents]; }];
}

- (void)setBkConfirmDestroys:(BOOL)destroys {
    if (_bkConfirmDestroys == destroys) return;
    _bkConfirmDestroys = destroys;
    _bkFormHeaderConfirmItem.tintColor = destroys ? UIColor.systemRedColor : nil;
}
- (void)setBkFormHeaderConfirmItem:(UIBarButtonItem *)item {
    _bkFormHeaderConfirmItem = item;
    if (_bkConfirmDestroys) item.tintColor = UIColor.systemRedColor;
}
- (void)configureSheet:(UISheetPresentationController *)sheet options:(BkSheetOptions)o
             ordinals:(BOOL)ordinals flags:(uint32_t)flags initial:(BOOL)initial {
    self.bkConfirmDestroys = (flags & BK_SHEET_DESTRUCTIVE) != 0u;
    if (!sheet || _bkSheetNav.isBeingDismissed) return;
    BOOL update = initial || ordinals != _bkUsesOrdinals || o.count != _bkOptions.count ||
        memcmp(o.detents, _bkOptions.detents, sizeof(o.detents)) != 0 ||
        o.undimmed_through != _bkOptions.undimmed_through ||
        o.corner_radius_pt != _bkOptions.corner_radius_pt || o.fit_height_pt != _bkOptions.fit_height_pt;
    // Repeating the initial declaration after a drag must not snap back.
    BOOL requested = o.selected && (o.selected != _bkRequestedDetent || (flags & BK_SHEET_FORCE_DETENT));
    _bkRequestedDetent = o.selected;
    _bkUsesOrdinals = ordinals;
    _bkOptions = o;
    uint32_t next = requested ? o.selected : _currentDetent;
    if (ordinals) {
        if (!next || next > o.count) next = 1;
    } else if (o.count == 1) next = o.detents[0].kind + 1;
    else if (!next || next > 2) next = 1;
    if (!update && next == _lastAppliedDetent) return;
    _currentDetent = _lastAppliedDetent = next;
    NSMutableArray<UISheetPresentationControllerDetent *> *stops = [NSMutableArray array];
    for (uint32_t i = 0; i < o.count; i++) {
        BkSheetDetent d = o.detents[i];
        if (d.kind == BK_DETENT_MEDIUM) [stops addObject:UISheetPresentationControllerDetent.mediumDetent];
        else if (d.kind == BK_DETENT_LARGE) [stops addObject:UISheetPresentationControllerDetent.largeDetent];
        else {
            CGFloat fit = o.fit_height_pt;
            NSString *key = [NSString stringWithFormat:@"bk.d%u", i+1];
            __weak typeof(self) weakSelf = self;
            [stops addObject:[UISheetPresentationControllerDetent customDetentWithIdentifier:key resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> ctx) {
                CGFloat max = ctx.maximumDetentValue, besideFold = weakSelf.bkFoldFit;
                CGFloat h = d.kind == BK_DETENT_FRACTION ? d.value * max : d.kind == BK_DETENT_FIT ? (besideFold > 0.0 ? besideFold : fit) : d.value;
                return MIN(max, h > 0 ? h : max / 2);
            }]];
        }
    }
    NSUInteger selected = ordinals ? next - 1 : MIN(next - 1, o.count - 1);
    void (^apply)(void) = ^{
        if (update) {
            sheet.largestUndimmedDetentIdentifier = nil;
            sheet.detents = stops;
            if (o.undimmed_through && o.undimmed_through <= o.count)
                sheet.largestUndimmedDetentIdentifier = stops[o.undimmed_through - 1].identifier;
            sheet.preferredCornerRadius = o.corner_radius_pt > 0 ? o.corner_radius_pt : UISheetPresentationControllerAutomaticDimension;
            [sheet invalidateDetents];
        }
        sheet.selectedDetentIdentifier = stops[selected].identifier;
    };
    if (initial || bk_reduce_motion_enabled()) apply();
    else [sheet animateChanges:apply];
    if (!initial) [self updateModalAccessibilityForDetent];
    [self fitFold];
}
- (UIStatusBarStyle)preferredStatusBarStyle {
    if (!_bkIsPlayer) return super.preferredStatusBarStyle;
    if (_bkPlayerIsUp) return UIStatusBarStyleLightContent;
    // Until then the page behind it is what the status bar stands on
    UIView *page = _bkMasterCanvas;
    BkWindowSlot *slot = page ? bk_slot_get(_bkMasterCanvas.bkHandle) : NULL;
    uint32_t eff = !slot ? 0u : slot->status_bar_style != 0u ? slot->status_bar_style : slot->inferred_status_bar_style;
    if (eff == 0u) eff = page.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark ? 1u : 2u;
    return eff == 1u ? UIStatusBarStyleLightContent : UIStatusBarStyleDarkContent;
}
- (void)restoreModalHiddenView {
    UIView *v = _bkModalHiddenView;
    _bkModalHiddenView = nil;
    if (v) {
        v.accessibilityElementsHidden = NO;
        UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, nil);
    }
}
/// Dynamic modal VoiceOver isolation: an undimmed-medium sheet stops hiding its presenter at
/// medium but must hide it again once dragged to large (and restore on the way back).
- (void)updateModalAccessibilityForDetent {
    if (_bkIsPlayer) return;
    BOOL modal = _bkIsFullScreen || !_bkOptions.undimmed_through || _currentDetent > _bkOptions.undimmed_through;
    _bkSheetNav.view.accessibilityViewIsModal = modal;
    UIView *presenter = _bkPresenterView ?: (_bkMasterCanvas ? _bkMasterCanvas.superview : nil);
    if (modal) {
        if (presenter && !presenter.accessibilityElementsHidden) {
            _bkModalHiddenView = presenter;
            presenter.accessibilityElementsHidden = YES;
        }
        if (@available(iOS 15.0, *)) {
            UIView *container = _bkSheetNav.presentationController.containerView;
            UIView *presented = _bkSheetNav.presentationController.presentedView;
            if (container) container.accessibilityViewIsModal = YES;
            if (presented) presented.accessibilityViewIsModal = YES;
        }
    } else {
        if (_bkModalHiddenView) [self restoreModalHiddenView];
        if (@available(iOS 15.0, *)) {
            UIView *container = _bkSheetNav.presentationController.containerView;
            UIView *presented = _bkSheetNav.presentationController.presentedView;
            if (container) container.accessibilityViewIsModal = NO;
            if (presented) presented.accessibilityViewIsModal = NO;
        }
    }
}
- (void)loadView {
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 390, 500)];
    // Do NOT set v.accessibilityViewIsModal = YES on the child VC inside UINavigationController:
    // sheetNav.view / presentedView already has accessibilityViewIsModal = YES, and setting it on
    // this inner child would hide sibling UINavigationBar / _UIFloatingBarContainerView (Close & Done on Duo!).
    self.view = v;
    [self takeBacking];
}
/// From iOS 26 on UIKit puts glass under a sheet, which shows wherever the app draws nothing. A cover has nothing under it, nor
/// has a sheet of an older iOS, and with Reduce Transparency nothing may shine through.
- (void)takeBacking {
    BOOL glass = [self takeCanvasBacking];
    BOOL solid = !_bkIsPlayer && !glass;
    self.view.backgroundColor = solid ? UIColor.systemBackgroundColor : UIColor.clearColor;
    self.view.opaque = solid;
}
/// Whether there is glass under the sheet, as there is below its full height in a narrow window. Its canvas is clear then, and
/// the page it draws fades (`BK_SURFACE_CLEAR`). In a wide window a sheet stands in the middle, on plain white.
- (BOOL)takeCanvasBacking {
    BOOL glass = NO;
    if (@available(iOS 26.0, *)) glass = !_bkIsPlayer && !_bkIsFullScreen && !UIAccessibilityIsReduceTransparencyEnabled() &&
        _bkMasterCanvas.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassCompact;
    if (_bkSurfaceCanvas && _bkSurfaceCanvas.opaque == glass) {
        [_bkSurfaceCanvas setBehindWindowMode:glass ? BK_BACKDROP_TRANSPARENT_OVERLAY : BK_BACKDROP_OPAQUE];
        [_bkMasterCanvas requestDisplayLinkWake:YES];
    }
    return glass;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(takeBacking) name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
    if (_bkSurfaceCanvas && _bkSurfaceCanvas.superview != self.view) {
        _bkSurfaceCanvas.frame = self.view.bounds;
        _bkSurfaceCanvas.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.view insertSubview:_bkSurfaceCanvas atIndex:0];
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // A cover can leave the master offscreen for the whole rotation. Update
    // the window before the presentation's synchronous draw, even under a sheet.
    if (self.view.window && !_bkMasterCanvas.window) [_bkMasterCanvas updateDrawableMetrics];
    [self takeBacking]; // an iPhone Duo may have been opened
    if (_bkSurfaceCanvas) {
        if (!CGRectEqualToRect(_bkSurfaceCanvas.frame, self.view.bounds)) {
            _bkSurfaceCanvas.frame = self.view.bounds;
        }
        [_bkSurfaceCanvas updateSubSurfaceDrawableMetrics];
        // The first frame was drawn before the sheet had a place, from an estimate. Now it stands in its window, and on a
        // closed iPhone Duo leaves room for the bars at its side. It is drawn again before it shows, because a keyboard that
        // loads next can hold the main thread for half a second.
        if (self.bkSheetNav.isBeingPresented && self.view.window && ![_bkSurfaceCanvas drawnWithCurrentRoom]) {
            [_bkMasterCanvas runPreTransitionDrawPass];
        }
    }
    if (_bkMasterCanvas) [_bkMasterCanvas requestDisplayLinkWake:YES];
}
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    if (self.view.window && !_bkMasterCanvas.window) [_bkMasterCanvas updateDrawableMetrics];
    if (_bkSurfaceCanvas) [_bkSurfaceCanvas safeAreaInsetsDidChange];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (_bkMasterCanvas) [_bkMasterCanvas requestDisplayLinkWake:YES];
    id<UIViewControllerTransitionCoordinator> tc = self.transitionCoordinator ?: self.bkSheetNav.transitionCoordinator;
    if (tc) {
        __weak typeof(self) weakSelf = self;
        [tc animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
            BKIOSHostedSheetVC *s = weakSelf;
            if (!s) return;
            if (!ctx.isCancelled) {
                BOOL dismissed = s.isBeingDismissed ||
                    (s.bkSheetNav && s.bkSheetNav.isBeingDismissed) ||
                    (s.bkSheetNav && s.bkSheetNav.presentingViewController == nil);
                if (dismissed) {
                    s.userDismissed = YES;
                    [s restoreModalHiddenView];
                    if (s.bkZoomHandle) {
                        [s.bkZoomHandle.sourceCanvas releaseOutgoingZoom:s.bkZoomHandle];
                        s.bkZoomHandle = nil;
                    }
                }
            } else if (s.bkZoomHandle && s.bkZoomHandle.sourceView) {
                // Interactive dismiss cancelled: keep source view hidden while zoomed copy remains up!
                s.bkZoomHandle.sourceView.alpha = 0.0;
            }
            if (s.bkMasterCanvas) {
                bk_notice_sync(bk_slot_get(s.bkMasterCanvas.bkHandle)); // a cancelled pull keeps the sheet
                [s.bkMasterCanvas requestDisplayLinkWake:YES];
            }
        }];
    }
}
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    BOOL dismissed = self.isBeingDismissed ||
        (_bkSheetNav && _bkSheetNav.isBeingDismissed) ||
        (_bkSheetNav && _bkSheetNav.presentingViewController == nil);
    if (dismissed) {
        _userDismissed = YES;
        [self restoreModalHiddenView];
        if (_bkZoomHandle) {
            [_bkZoomHandle.sourceCanvas releaseOutgoingZoom:_bkZoomHandle];
            _bkZoomHandle = nil;
        }
        UIWindow *win = self.view.window ?: (_bkMasterCanvas ? _bkMasterCanvas.window : nil);
        if (win && win.rootViewController) {
            [win.rootViewController setNeedsStatusBarAppearanceUpdate];
        }
        if (_bkMasterCanvas) [_bkMasterCanvas requestDisplayLinkWake:YES];
    }
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    (void)presentationController;
    _userDismissed = YES;
    [self restoreModalHiddenView];
    if (_bkZoomHandle) {
        [_bkZoomHandle.sourceCanvas releaseOutgoingZoom:_bkZoomHandle];
        _bkZoomHandle = nil;
    }
    if (_bkMasterCanvas) [_bkMasterCanvas requestDisplayLinkWake:YES];
}
- (void)presentationControllerDidAttemptToDismiss:(UIPresentationController *)presentationController {
    (void)presentationController;
    BKIOSCanvasView *master = _bkMasterCanvas;
    if (!master || [master canvasForSurfaceId:_bkSurfaceCanvas.bkSurfaceId] != _bkSurfaceCanvas) return;
    BkWindowSlot *slot = bk_slot_get(master.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_SHEET_DISMISS_ATTEMPT;
        ev.a = _bkSheetId;
        ev.d = _bkSurfaceCanvas ? _bkSurfaceCanvas.bkSurfaceId : 0u;
        ev.timestamp_s = CACurrentMediaTime();
        bk_slot_push_event(slot, ev);
    }
    [master requestDisplayLinkWake:YES];
}
- (void)sheetPresentationControllerDidChangeSelectedDetentIdentifier:(UISheetPresentationController *)sheetPresentationController {
    UISheetPresentationControllerDetentIdentifier detId = sheetPresentationController.selectedDetentIdentifier;
    if (_userDismissed || !detId || _bkSheetNav.isBeingDismissed) return;
    NSUInteger index = [[sheetPresentationController.detents valueForKey:@"identifier"] indexOfObject:detId];
    if (index == NSNotFound) return;
    uint32_t selected = _bkUsesOrdinals ? (uint32_t)index + 1u :
        ([detId isEqual:UISheetPresentationControllerDetentIdentifierMedium] ? 1u : 2u);
    if (_currentDetent == selected) return;
    _currentDetent = _lastAppliedDetent = selected;
    bk_ios_tick(0.3f, 0.55f);
    BkWindowSlot *slot = _bkMasterCanvas ? bk_slot_get(_bkMasterCanvas.bkHandle) : NULL;
    if (_bkUsesOrdinals && slot && [_bkMasterCanvas canvasForSurfaceId:_bkSurfaceCanvas.bkSurfaceId] == _bkSurfaceCanvas) {
        BkEvent ev = { .kind = BK_EV_NATIVE_CONTROL_CHANGED, .a = _bkSheetId, .b = BK_NCTL_KIND_SEGMENTED,
                       .c = selected, .d = _bkSurfaceCanvas.bkSurfaceId, .timestamp_s = CACurrentMediaTime() };
        bk_slot_push_event(slot, ev);
    }
    [self updateModalAccessibilityForDetent];
    if (_bkMasterCanvas) [_bkMasterCanvas requestDisplayLinkWake:YES];
}
- (void)dealloc {
    [_bkFoldAnchor removeFromSuperview];
    UIView *v = _bkModalHiddenView;
    _bkModalHiddenView = nil;
    if (v) {
        if ([NSThread isMainThread]) {
            v.accessibilityElementsHidden = NO;
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{ v.accessibilityElementsHidden = NO; });
        }
    }
    if (_bkZoomHandle && _bkZoomHandle.sourceCanvas) {
        [_bkZoomHandle.sourceCanvas releaseOutgoingZoom:_bkZoomHandle];
        _bkZoomHandle = nil;
    }
    if (_bkSurfaceCanvas && _bkMasterCanvas) {
        uint32_t sid = _bkSurfaceCanvas.bkSurfaceId;
        [_bkMasterCanvas unregisterSubSurface:sid];
    }
}
@end

// Only the low-level, caller-driven percent API needs a custom interaction controller.
@interface BKIOSDrivenPop : NSObject <UIViewControllerAnimatedTransitioning, UINavigationControllerDelegate>
@property (nonatomic, strong) UIPercentDrivenInteractiveTransition *driver;
@property (nonatomic, copy) dispatch_block_t onComplete;
@end

@implementation BKIOSDrivenPop
- (id<UIViewControllerAnimatedTransitioning>)navigationController:(UINavigationController *)nav
    animationControllerForOperation:(UINavigationControllerOperation)operation
    fromViewController:(UIViewController *)from toViewController:(UIViewController *)to {
    return self;
}
- (id<UIViewControllerInteractiveTransitioning>)navigationController:(UINavigationController *)nav
    interactionControllerForAnimationController:(id<UIViewControllerAnimatedTransitioning>)animator {
    return self.driver;
}
- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)transitionContext {
    (void)transitionContext;
    return 0.35;
}
- (void)animateTransition:(id<UIViewControllerContextTransitioning>)transitionContext {
    UIViewController *fromVC = [transitionContext viewControllerForKey:UITransitionContextFromViewControllerKey];
    UIViewController *toVC = [transitionContext viewControllerForKey:UITransitionContextToViewControllerKey];
    UIView *container = transitionContext.containerView;
    toVC.view.frame = [transitionContext finalFrameForViewController:toVC];
    [container insertSubview:toVC.view belowSubview:fromVC.view];
    CGFloat dx = container.bounds.size.width;
    if (container.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) dx = -dx;
    toVC.view.transform = CGAffineTransformMakeTranslation(-dx / 3, 0);
    [UIView animateWithDuration:[self transitionDuration:transitionContext] animations:^{
        fromVC.view.transform = CGAffineTransformMakeTranslation(dx, 0);
        toVC.view.transform = CGAffineTransformIdentity;
    } completion:^(BOOL finished) {
        (void)finished;
        [transitionContext completeTransition:!transitionContext.transitionWasCancelled];
        fromVC.view.transform = CGAffineTransformIdentity;
        toVC.view.transform = CGAffineTransformIdentity;
        if (self.onComplete) self.onComplete();
    }];
}
@end

static void bk_now_lift(UIPanGestureRecognizer *g);
@interface BKIOSAccessoryContentView : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, weak) BKIOSCanvasView *bkCanvasView;
@property (nonatomic, strong) UIImageView *artworkView;
/// Stands in the artwork's place until it is there
@property (nonatomic, strong) UIImageView *placeholderView;
@property (nonatomic, assign) uint32_t artworkTexId;
@property (nonatomic, assign) uint32_t artworkTexVer;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UIButton *btn1;
@property (nonatomic, strong) UIButton *btn2;
@property (nonatomic, assign) uint32_t btn1Id;
@property (nonatomic, assign) uint32_t btn2Id;
@property (nonatomic, assign) BOOL isInlineEnv;
@property (nonatomic, assign) BOOL customMetalMode;
- (void)updateTitle:(NSString *)title subtitle:(NSString *)sub
               sym1:(NSString *)sym1 btn1Id:(uint32_t)id1
               sym2:(NSString *)sym2 btn2Id:(uint32_t)id2
       artworkTexId:(uint32_t)texId placeholder:(NSString *)placeholder
         buttonTint:(UIColor *)btnTint;
@end

static void bk_large_content(UIView *view, NSString *title, UIImage *image) {
    view.showsLargeContentViewer = YES;
    view.largeContentTitle = title.length ? title : @"Action";
    view.largeContentImage = image;
    view.scalesLargeContentImage = YES;
}

@implementation BKIOSAccessoryContentView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor clearColor];
    self.opaque = NO;

    // The bar stays 48 points high at any text size: larger text than this would be cut off
    self.maximumContentSizeCategory = UIContentSizeCategoryExtraExtraExtraLarge;

    _placeholderView = [[UIImageView alloc] initWithFrame:CGRectZero];
    _placeholderView.contentMode = UIViewContentModeCenter;
    _placeholderView.clipsToBounds = YES;
    _placeholderView.layer.cornerCurve = kCACornerCurveContinuous;
    // In a glass bar UIKit draws its own fill colours far too dark, so these are SwiftUI's quaternary and secondary by value
    _placeholderView.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
        return tc.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithWhite:1.0 alpha:0.22] : [UIColor colorWithWhite:0.0 alpha:0.19];
    }];
    _placeholderView.tintColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
        return tc.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithWhite:1.0 alpha:0.6] : [UIColor colorWithWhite:0.0 alpha:0.5];
    }];
    _placeholderView.hidden = YES;
    [self addSubview:_placeholderView];

    _artworkView = [[UIImageView alloc] initWithFrame:CGRectZero];
    _artworkView.contentMode = UIViewContentModeScaleAspectFill;
    _artworkView.clipsToBounds = YES;
    _artworkView.layer.cornerCurve = kCACornerCurveContinuous;
    _artworkView.layer.cornerRadius = 7.0;
    _artworkView.layer.borderWidth = BK_ARTWORK_RIM_W;
    [self takeRim];
    [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withAction:@selector(takeRim)];
    _artworkView.hidden = YES;
    [self addSubview:_artworkView];

    _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _titleLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline]
        scaledFontForFont:[UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold]];
    _titleLabel.adjustsFontForContentSizeCategory = YES;
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_titleLabel];

    _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _subtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _subtitleLabel.adjustsFontForContentSizeCategory = YES;
    _subtitleLabel.textColor = [UIColor secondaryLabelColor];
    _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_subtitleLabel];

    _btn1 = [UIButton buttonWithType:UIButtonTypeSystem];
    [_btn1 addTarget:self action:@selector(onBtn1Tap) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_btn1];

    _btn2 = [UIButton buttonWithType:UIButtonTypeSystem];
    [_btn2 addTarget:self action:@selector(onBtn2Tap) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_btn2];
    [self addInteraction:[UILargeContentViewerInteraction new]];
    bk_large_content(self, @"Now Playing", nil);
    bk_large_content(_btn1, @"Play", nil);
    bk_large_content(_btn2, @"Next", nil);

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onBodyTap)];
    tap.delegate = self;
    tap.cancelsTouchesInView = NO;
    [self addGestureRecognizer:tap];
    UIPanGestureRecognizer *lift = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onLift:)];
    lift.delegate = self;
    lift.maximumNumberOfTouches = 1;
    [self addGestureRecognizer:lift];

    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withAction:@selector(textSizeChanged)];
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) {
        _isInlineEnv = self.traitCollection.tabAccessoryEnvironment == UITabAccessoryEnvironmentInline;
        __weak typeof(self) weakSelf = self;
        [self registerForTraitChanges:@[UITraitTabAccessoryEnvironment.class]
                          withHandler:^(__kindof id<UITraitEnvironment> te, UITraitCollection *prev) {
            (void)te; (void)prev;
            BKIOSAccessoryContentView *s = weakSelf;
            if (!s) return;
            s.isInlineEnv = (s.traitCollection.tabAccessoryEnvironment == UITabAccessoryEnvironmentInline);
            [s setNeedsLayout];
            [s.bkCanvasView requestDisplayLinkWake:YES];
        }];
    }
#endif
    return self;
}

/// The hairline that keeps a pale picture from running into the bar. Pure black or white, or it would tint the picture.
- (void)takeRim {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    _artworkView.layer.borderColor = [UIColor colorWithWhite:dark ? 1.0 : 0.0 alpha:dark ? BK_ARTWORK_RIM_ALPHA_DARK : BK_ARTWORK_RIM_ALPHA_LIGHT].CGColor;
}

- (void)emitAccessoryTap:(uint32_t)buttonId {
    BKIOSCanvasView *c = self.bkCanvasView;
    if (!c) return;
    BkWindowSlot *slot = bk_slot_get(c.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_HOSTED_ACCESSORY_TAP;
    ev.a = buttonId;
    ev.timestamp_s = CACurrentMediaTime();
    bk_slot_push_event(slot, ev);
    [c requestDisplayLinkWake:YES];
}

// A tap on a transport button belongs to that button even when it lands on its image.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    (void)recognizer;
    return ![touch.view isDescendantOfView:_btn1] && ![touch.view isDescendantOfView:_btn2];
}

/// Only upwards: a finger along the bar is the system's.
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    if (![recognizer isKindOfClass:UIPanGestureRecognizer.class]) return YES;
    CGPoint v = [(UIPanGestureRecognizer *)recognizer velocityInView:self];
    return v.y < 0.0 && fabs(v.y) > fabs(v.x);
}

/// Pulled up it opens what a tap opens. The full player stays with the finger from there.
- (void)onLift:(UIPanGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan) [self emitAccessoryTap:0u];
    bk_now_lift(g);
}

- (void)onBodyTap { [self emitAccessoryTap:0u]; }
- (void)onBtn1Tap { [self emitAccessoryTap:_btn1Id ? _btn1Id : 1u]; }
- (void)onBtn2Tap { [self emitAccessoryTap:_btn2Id ? _btn2Id : 2u]; }

- (void)updateTitle:(NSString *)title subtitle:(NSString *)sub
               sym1:(NSString *)sym1 btn1Id:(uint32_t)id1
               sym2:(NSString *)sym2 btn2Id:(uint32_t)id2
       artworkTexId:(uint32_t)texId placeholder:(NSString *)placeholder
         buttonTint:(UIColor *)btnTint {
    _customMetalMode = (title.length == 0 && sub.length == 0 && sym1.length == 0 && sym2.length == 0 && texId == 0u && placeholder.length == 0);
    _titleLabel.hidden = _customMetalMode;
    _subtitleLabel.hidden = _customMetalMode || (sub.length == 0);
    _titleLabel.text = title;
    _subtitleLabel.text = sub;
    _btn1Id = id1;
    _btn2Id = id2;

    if (texId == 0u || _customMetalMode) {
        _artworkView.image = nil;
        _artworkView.hidden = YES;
        _artworkTexId = 0u;
        _artworkTexVer = 0u;
    } else {
        BKIOSCanvasView *c = self.bkCanvasView;
        BkWindowSlot *slot = c ? bk_slot_get(c.bkHandle) : NULL;
        uint32_t curVer = (slot && slot->metal) ? bk_metal_texture_version(slot->metal) : 0u;
        if (texId != _artworkTexId || curVer != _artworkTexVer || _artworkView.image == nil) {
            UIImage *img = nil;
            if (slot && slot->metal) {
                CGImageRef cg = bk_metal_texture_copy_cgimage(slot->metal, texId, 512u);
                if (cg) {
                    CGFloat sc = self.traitCollection.displayScale >= 1.0 ? self.traitCollection.displayScale : 3.0;
                    img = [UIImage imageWithCGImage:cg scale:sc orientation:UIImageOrientationUp];
                    CGImageRelease(cg);
                }
            }
            _artworkView.image = img;
            _artworkView.hidden = (img == nil);
            _artworkTexId = texId;
            _artworkTexVer = curVer;
        }
    }
    _placeholderView.hidden = placeholder.length == 0 || !_artworkView.hidden;
    _placeholderView.image = _placeholderView.hidden ? nil
        : [UIImage systemImageNamed:placeholder withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15.0 weight:UIImageSymbolWeightMedium]];

    NSString *s1 = sym1;
    NSString *l1 = nil;
    NSRange t1 = [sym1 rangeOfString:@"\t"];
    if (t1.location != NSNotFound) {
        s1 = [sym1 substringToIndex:t1.location];
        NSString *r = [sym1 substringFromIndex:t1.location + 1];
        if (r.length > 0) l1 = r;
    }
    if (s1.length > 0) {
        [_btn1 setImage:[UIImage systemImageNamed:s1] forState:UIControlStateNormal];
        _btn1.accessibilityLabel = l1;
        _btn1.tintColor = btnTint;
        _btn1.hidden = NO;
    } else {
        _btn1.accessibilityLabel = nil;
        _btn1.hidden = YES;
    }

    NSString *s2 = sym2;
    NSString *l2 = nil;
    NSRange t2 = [sym2 rangeOfString:@"\t"];
    if (t2.location != NSNotFound) {
        s2 = [sym2 substringToIndex:t2.location];
        NSString *r = [sym2 substringFromIndex:t2.location + 1];
        if (r.length > 0) l2 = r;
    }
    if (s2.length > 0) {
        [_btn2 setImage:[UIImage systemImageNamed:s2] forState:UIControlStateNormal];
        _btn2.accessibilityLabel = l2;
        _btn2.tintColor = btnTint;
        _btn2.hidden = NO;
    } else {
        _btn2.accessibilityLabel = nil;
        _btn2.hidden = YES;
    }
    bk_large_content(self, _titleLabel.text.length ? _titleLabel.text : @"Now Playing", _artworkView.image ?: _placeholderView.image);
    bk_large_content(_btn1, l1 ?: _btn1.currentImage.accessibilityLabel ?: s1, _btn1.currentImage);
    bk_large_content(_btn2, l2 ?: _btn2.currentImage.accessibilityLabel ?: s2, _btn2.currentImage);
    [self textSizeChanged];
}

/// The symbols grow with the text, up to the size where the bar's own limit is.
- (void)textSizeChanged {
    CGFloat pt = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleCallout] scaledValueForValue:16.0 compatibleWithTraitCollection:self.traitCollection];
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:pt weight:UIImageSymbolWeightMedium];
    [_btn1 setPreferredSymbolConfiguration:cfg forImageInState:UIControlStateNormal];
    [_btn2 setPreferredSymbolConfiguration:cfg forImageInState:UIControlStateNormal];
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (_customMetalMode) return;
    CGRect b = self.bounds;
    CGFloat pad = _isInlineEnv ? 8.0 : 10.0;
    CGFloat leftX = pad;
    if (!_artworkView.hidden || !_placeholderView.hidden) {
        CGFloat artSz = _isInlineEnv
            ? fmin(26.0, fmax(20.0, b.size.height - 10.0))
            : fmin(34.0, fmax(24.0, b.size.height - 12.0));
        _artworkView.layer.cornerRadius = _isInlineEnv ? 5.5 : 7.0;
        _artworkView.frame = CGRectMake(pad, (b.size.height - artSz) * 0.5, artSz, artSz);
        _placeholderView.layer.cornerRadius = _artworkView.layer.cornerRadius;
        _placeholderView.frame = _artworkView.frame;
        leftX = pad + artSz + (_isInlineEnv ? 8.0 : 10.0);
    } else {
        leftX = _isInlineEnv ? 10.0 : 14.0;
    }
    CGFloat btnW = 36.0;
    CGFloat rightX = b.size.width - (_isInlineEnv ? 10.0 : 14.0);
    if (!_btn2.hidden && !_isInlineEnv) {
        rightX -= btnW;
        _btn2.frame = CGRectMake(rightX, (b.size.height - btnW) * 0.5, btnW, btnW);
        rightX -= 4.0;
    } else if (_isInlineEnv) {
        _btn2.frame = CGRectZero;
    }
    if (!_btn1.hidden) {
        rightX -= btnW;
        _btn1.frame = CGRectMake(rightX, (b.size.height - btnW) * 0.5, btnW, btnW);
        rightX -= 6.0;
    }
    CGFloat textW = fmax(0.0, rightX - leftX);
    CGFloat px = fmax(1.0, self.traitCollection.displayScale);
    CGFloat titleH = ceil(_titleLabel.font.lineHeight * px) / px, subH = ceil(_subtitleLabel.font.lineHeight * px) / px;
    BOOL showSub = !_subtitleLabel.hidden && !_isInlineEnv && b.size.height >= 40.0;
    _subtitleLabel.alpha = showSub ? 1.0 : 0.0;
    if (showSub) {
        CGFloat y = round((b.size.height - titleH - subH) * 0.5 * px) / px;
        _titleLabel.frame = CGRectMake(leftX, y, textW, titleH);
        _subtitleLabel.frame = CGRectMake(leftX, y + titleH, textW, subH);
    } else {
        _titleLabel.frame = CGRectMake(leftX, (b.size.height - titleH) * 0.5, textW, titleH);
    }
}
@end

/// Work that must start UIKit animations. The frame tick runs inside a CATransaction with actions
/// disabled so Metal drawables and hosted view frames commit in lockstep; UIKit creates no animations
/// inside that transaction, so animated transitions/controls run right after it commits.
static BOOL g_in_frame_tick = NO;
/// A tick of an app that plays sound in the background runs. It draws nothing.
static BOOL g_in_background_tick = NO;
/// iOS stops an app within moments of its last sound. The next song may still have to be loaded, so ask for time, and give
/// it back 10 s after the last tick. Main thread.
static UIBackgroundTaskIdentifier g_background_time;
static BOOL g_has_background_time;
static void bk_end_background_time(void) {
    if (g_has_background_time) [UIApplication.sharedApplication endBackgroundTask:g_background_time];
    g_has_background_time = NO;
}
static void bk_ask_background_time(void) {
    static uint64_t asks;
    uint64_t me = ++asks;
    if (!g_has_background_time) {
        g_background_time = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"BloodKit sound"
                                                                       expirationHandler:^{ bk_end_background_time(); }];
        g_has_background_time = g_background_time != UIBackgroundTaskInvalid;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (me == asks) bk_end_background_time();
    });
}
static NSMutableArray<dispatch_block_t> *g_after_frame = nil;
static void bk_after_frame(dispatch_block_t b) {
    if (!b) return;
    if (!g_in_frame_tick) {
        b();
        return;
    }
    if (!g_after_frame) g_after_frame = [NSMutableArray array];
    [g_after_frame addObject:[b copy]];
}

@interface BKIOSHostedBarsManager : NSObject <UINavigationControllerDelegate, UITabBarControllerDelegate, UISplitViewControllerDelegate, UISearchResultsUpdating, UISearchBarDelegate, UISearchControllerDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, assign) BOOL tabChangedInThisTap;
@property (nonatomic, weak) BKIOSCanvasView *canvasView;
@property (nonatomic, weak) UIViewController *rootVC;
@property (nonatomic, strong) UITabBarController *tabController;
@property (nonatomic, strong) UINavigationController *navController;
@property (nonatomic, strong) BKIOSSplitHolder *rootSplitHolder;
@property (nonatomic, strong) BKIOSAccessoryContentView *accessoryView;
@property (nonatomic, strong) UIPercentDrivenInteractiveTransition *interactivePop;
@property (nonatomic, assign) BOOL interactivePopActive;
@property (nonatomic, assign) BOOL navEnabled;
@property (nonatomic, assign) BOOL tabEnabled;
@property (nonatomic, assign) BOOL multiSurface;
@property (nonatomic, assign) BOOL suppressPopEvent;
@property (nonatomic, assign) BOOL navTransitioning;
@property (nonatomic, assign) BOOL suppressTabEvent;
@property (nonatomic, assign) uint32_t currentSelectedTab;
@property (nonatomic, assign) uint32_t rootTabToken;
@property (nonatomic, assign) BOOL deferredTabRebuild;
@property (nonatomic, assign) double lastTabEventTime;
@property (nonatomic, assign) uint32_t lastTabEventIdx;
@property (nonatomic, assign) uint32_t lastTabEventToken;
@property (nonatomic, assign) BOOL wantTabBarHidden;
@property (nonatomic, copy) NSArray *hostedTabs; // a UITab for each of tabSlotVCs, from iOS 18. The tab controller may have fewer
@property (nonatomic, strong) UIViewController *sidebar; // BKIOSSidebarVC, beside the tab controller
@property (nonatomic, assign) CGFloat sidebarWidth;      // 0 while it is hidden
@property (nonatomic, assign) uint64_t lastTabsHash;
@property (nonatomic, assign) uint64_t lastAccessoryHash;
@property (nonatomic, copy) NSString *lastSearchText;
@property (nonatomic, assign) BOOL lastSearchActive;
@property (nonatomic, assign) BOOL hasEmittedSearch;
@property (nonatomic, assign) uint32_t searchRev;
@property (nonatomic, strong) NSMutableArray<BKIOSHostedTabSlotVC *> *tabSlotVCs;
/// Pages drawn this frame and pushed right after CATransaction commit so UIKit sees frame-0 pixels & scroll view immediately.
@property (nonatomic, copy) NSArray<UIViewController *> *pendingPages;
- (UINavigationController *)activeNavController;
- (void)tellPops;
- (UIViewController *)activeContentViewController;
- (UIView *)accessoryZoomSourceView;
- (void)reattachCanvasToActiveContainer;
- (void)attachChildVC:(UIViewController *)child toParent:(UIViewController *)parent;
- (void)applyTabBarHidden:(BOOL)hidden animated:(BOOL)animated;
- (void)reattachActiveSearchController;
- (uint32_t)fillPageInfoForLevel:(uint32_t)level outInfo:(BkSurfaceInfo *)outInfo;
- (void)syncIOSSplit:(const BkIOSSplitConfig *)cfg
       primaryLevels:(const BkHostedNavLevel *)primaryLevels primaryCount:(size_t)primaryCount
     secondaryLevels:(const BkHostedNavLevel *)secondaryLevels secondaryCount:(size_t)secondaryCount
             buttons:(const BkHostedBarButton *)buttons buttonCount:(size_t)buttonCount
           menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
             strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
- (void)fillIOSSplitLayout:(BkIOSSplitLayout *)outLayout;
- (uint32_t)fillIOSSplitPageInfoForColumn:(uint32_t)column level:(uint32_t)level outInfo:(BkSurfaceInfo *)outInfo;
- (BOOL)hasActiveSplitAnimation;
- (void)setSplitTurning:(BOOL)on;
- (void)endAllSplitSlides;
- (void)syncSheetNavBar:(BKIOSHostedSheetVC *)svc
                    cfg:(const BkHostedBarsConfig *)cfg
                 levels:(const BkHostedNavLevel *)levels levelCount:(size_t)levelCount
                buttons:(const BkHostedBarButton *)buttons buttonCount:(size_t)btnCount
              menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
                strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
@end
