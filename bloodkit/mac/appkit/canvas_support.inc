// ----------------------------------------------------------------------------
// BKCanvasView (Single NSView: Metal Layer + MaterialHost + ScrollHost + ControlHost + DisplayLink + IME + A11y)
// ----------------------------------------------------------------------------

/// The part of a refresh between two frames that are shown with their transaction. Such a frame waits for no drawable, so
/// input needn't wait for the next refresh. But the main thread waits for the GPU on each, and only the last one before a
/// refresh is seen, so a mouse that reports 1000 times a second mustn't draw as often. This is for input: other wakes, as
/// when another window changed what this one shows, still get one frame for each refresh.
static const double kBKTransactionFrameGap = 0.25;

/// A scroll frame also goes out in AppKit's transaction (no drawable queue). When the last frame was quick on the main
/// thread (< 20 % of a refresh), allow at most one second input-driven scroll frame after 0.45 refresh so 120 Hz input on a
/// 60 Hz display stays as fresh as NSScrollView. Heavier windows fall back to one frame a refresh automatically.
static const double kBKViewScrollFrameGap = 0.45;
static const double kBKViewScrollBudget = 0.20;

/// Draws the app from the display phase of the transaction that marks it, see `drawInThisTransaction`.
@interface BKStepLayer : CALayer
@property (nonatomic, weak) BKCanvasView *canvas;
@end

// The canvas layers of a window from back to front end with these overlays. Sheets and alerts are windows of their own.
static const CGFloat BK_Z_PLAYER_BAR = 40.0;
static const CGFloat BK_Z_COVER_HEADER = 45.0;
static const CGFloat BK_Z_NOTICE = 50.0;
static void bk_notice_layout(BKCanvasView *canvas);

@interface BKCanvasView () <NSTextFieldDelegate, NSSearchFieldDelegate, NSTextViewDelegate, NSPopoverDelegate> {
    NSEvent *_contextEvent;
    NSMenu *_contextResponse;
    BOOL _askingForContextMenu;
    CADisplayLink *_displayLink;
    BKStepLayer *_stepLayer;
    BOOL _stepWanted;  // the step draws even if no pane has moved since the app last read them
    double _lastStepDraw;
    BOOL _dlPaused;
    BOOL _scrollDirty;
    BOOL _wantsContinuousFrames;
    double _lastTickTime;
    double _lastPresentTime;
    double _lastScrollChangeTime;
    double _displayLinkDuration;
    BOOL _presentedInRefresh;
    BOOL _presentedWithViews;      // that frame went out with AppKit's views in a scroll: no queue of drawables holds up the next
    BOOL _presentedSubsurface;     // a sheet or popover and the parent immediately after it share one input budget
    BOOL _waitForRefresh;          // the last animation frame bypassed the drawable queue
    BOOL _presentedInTransaction;  // that frame went to the step surface, so no drawable is queued for this refresh
    BOOL _presentedQueuedDrawable; // an earlier frame in this refresh queued a Metal drawable
    BOOL _admittingScrollFrame2;   // shouldPaceInputAt: cleared _presentedInRefresh for the second scroll frame
    int _viewScrollFramesInRefresh;
    double _viewScrollRefreshStart;
    double _lastPresentDur;        // wall time of the last present call on the main thread (includes GPU wait in syncTx)
    BOOL _pacingHold;
    BOOL _pacingDeadlineArmed;
    BOOL _releasingFromDeadline;
    BOOL _presentedFromDeadline;
    int _heldEventCount;
    double _lastPacedTime;
    double _lastHeldEventTime;
    double _lastDeadlineEventTime;
    double _dlUnpausedTime;
    double _frameBeginTime;
    double _lastDrawWorkSec;
    dispatch_source_t _pacingDeadlineTimer;
    int _quietDisplayLinkTicks;
    uint64_t _idleVolatileGen;
    double _restSince;
    BOOL _restTimerRuns;
    int _restTries;
    BOOL _wakeAfterStep;  // asked for while AppKit stepped an animation, and no step has drawn since
    int _failedPresents;
    BOOL _nestedStuck;
    uint64_t _nestedStuckPushed;
    NSTrackingArea *_trackingArea;
    NSMutableArray<BKGlassPoolEntry *> *_glassPool;
    NSMutableDictionary<NSNumber *, NSColor *> *_glassTints;
    NSMutableDictionary<NSNumber *, BKMacHostedScrollEntry *> *_hostedScrolls;
    NSMutableDictionary<NSNumber *, BKMacHostedControlEntry *> *_hostedControls;
    NSMutableDictionary<NSNumber *, BKMacHostedTextEntry *> *_hostedTexts;
    NSMutableDictionary<NSNumber *, BKMacPopoverEntry *> *_popovers;
    BKMacHostedSheet *_sheet;
    NSMutableArray<void (^)(NSWindow *)> *_waitingPanels;
    BKMacHostedToolbarManager *_toolbarMgr;
    BKMacHostedSplitManager *_splitMgr;
    BKMacHostedSidebarManager *_sidebarMgr;
    uint32_t _boundSurfaceId;
    BOOL _isSubSurface;
    BOOL _inSheet;
    __weak BKCanvasView *_masterCanvas;
    NSView *_fullBehindGlassView;
    uint32_t _behindMode;

    // Marked text state (NSTextInputClient)
    NSString *_markedText;
    NSRange _markedRange;

    // Lazy Accessibility raw snapshot
    BkAxNode *_axNodes;
    size_t _axCount;
    uint8_t *_axStrings;
    size_t _axStringsLen;
    BOOL _axDirty;
    uint32_t _axBuildCount;
    uint32_t _lastFocusedAxId;
    NSArray<BKAxElement *> *_axCache;

    // Who has the keyboard, see `bk_mac_page_keys`
    BOOL _pageAsksForKeys;
    uint32_t _keyScrollId;

    // Single per-frame CATransaction + byte-for-byte sync caches (eliminates redundant AppKit relayouts!)
    BOOL _syncTxOpen;
    double _hostedMovedAt; // when something last scrolled or changed a view that AppKit draws, see `hostedMovedLately`
    NSData *_lastScrollBytes;
    NSData *_lastScrollOccBytes;
    NSData *_lastCtrlBytes;
    NSData *_lastCtrlOccBytes;
    NSData *_lastCtrlStrBytes;
    BOOL _hadCtrlSuppress;
    NSData *_lastTextBytes;
    NSData *_lastTextOccBytes;
    NSData *_lastTextStrBytes;
    BOOL _tileHitAxStale;
    BOOL _settlingTileHitAx;
    uint64_t _tileSettleGen;
    dispatch_source_t _tileIdleTimer;
    BOOL _tileIdleTimerArmed;

    // Real AppKit Hosted Liquid Glass Player Bar (#7, #8) & Modal Cover Header (Blocker 3, #12)
    BKMacAccessoryBarView *_accessoryBarView;
    BOOL _accessoryWantedVisible;
    BKMacCoverHeaderView *_coverHeaderView;
    BOOL _coverOpen;
    NSWindowTitleVisibility _coverSavedTitleVisibility;
    BOOL _coverSavedToolbarVisible;
    id _coverEscMonitor;

    // Rows being dragged to another place in their list, as in NSTableView
    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *_reorderAxMeta; // row_id -> @[colHash, rowIdx, totalRows, sectionHash]
    CALayer *_reorderLineLayer;
    BOOL _reorderDragActive;
    BOOL _reorderAreaDrawn;       // the last frame drew the section the rows come from
    BkReorderArea _reorderArea;   // where it is, from the last frame
    NSData *_reorderEdges;        // tops of the rows from `_reorderFirst` on and the end of the last, if they differ in height
    uint32_t _reorderFirst;
    uint32_t _reorderColHash;
    uint32_t _reorderFromIdx;
    uint32_t _reorderLiftedCount;
}
@property (nonatomic, weak) NSView *noticeView;
- (void)drawInThisTransaction;
- (void)drawMovedPanesInThisTransaction;
- (void)drawStep;
- (void)frameBegins;
- (void)notePresent:(BOOL)ok;
- (BOOL)hostedMovedLately;
- (void)endSheet;
- (void)fitMetalLayer;
- (NSUndoManager *)focusedUndoManagerForUndo:(BOOL)undo;
- (void)fitSubSurface:(BKCanvasView *)sub size:(CGSize)size outInfo:(BkSurfaceInfo *)outInfo;
- (void)revealEntry:(BKMacHostedEntry *)entry;
- (BKMacHostedScrollEntry *)scrollEntryContainingCanvasRect:(CGRect)r;
- (void)syncReorderAxRows:(const BkNativeReorderRow *)rows count:(size_t)count;
- (void)clearReorderIndicator;
- (void)cancelReorderDragIfActive;
- (uint32_t)beginRowReorderDragColHash:(uint32_t)colHash fromIdx:(uint32_t)fromIdx liftedCount:(uint32_t)liftedCount
                                  area:(BkReorderArea)area
                                  rows:(const BkReorderDragRow *)rows count:(size_t)rowCount picture:(CGImageRef)picture;
- (void)trackRowReorderDragInArea:(const BkReorderArea *)area;
- (void)setReorderEdges:(const double *)edges count:(size_t)count first:(uint32_t)first;
@end

@implementation BKMacHostedClipContainer (Wheel)
/// The wheel over a hosted field or control scrolls the page around it. The scroll view is not its superview, so tell it.
- (void)scrollWheel:(NSEvent *)event {
    NSView *canvas = self.superview.superview;
    BKMacHostedScrollEntry *s = [canvas isKindOfClass:[BKCanvasView class]] ? [(BKCanvasView *)canvas scrollEntryContainingCanvasRect:self.frame] : nil;
    if (s) [s.scrollView scrollWheel:event];
    else [super scrollWheel:event];
}
@end

static NSPasteboardType const BKRowReorderPasteboardType = @"dev.bloodkit.row-reorder";

@interface BKRowReorderDragSource : NSObject <NSDraggingSource>
@property (nonatomic, weak) BKCanvasView *canvas;
@end

@implementation BKRowReorderDragSource
- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)session;
    return (context == NSDraggingContextWithinApplication) ? NSDragOperationMove : NSDragOperationNone;
}
- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)screenPoint operation:(NSDragOperation)operation {
    (void)session; (void)screenPoint; (void)operation;
    BKCanvasView *cv = self.canvas;
    if (cv) {
        [cv cancelReorderDragIfActive];
    }
}
@end

static BKRowReorderDragSource *g_row_reorder_source = nil;

@implementation BKStepLayer
- (id<CAAction>)actionForKey:(NSString *)event { (void)event; return nil; }
- (void)display {
    [self.canvas drawStep];
}
@end
