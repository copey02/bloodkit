#include "../bloodkit_ui_tokens.h"

// ----------------------------------------------------------------------------
// Hosted Native macOS NSSplitViewController (3-pane Sidebar + Content + Inspector)
// Sibling of BKCanvasView inside root contentViewController so AppKit owns the
// native sidebar glass, inspector material, dividers, 0.24s sliding collapse/expand,
// autosaveName, inspector allowsFullHeightLayout, and NSTrackingSeparatorToolbarItem!
// ----------------------------------------------------------------------------

@interface BKMacSplitPaneVC : NSViewController
@property (nonatomic, weak) BKMacHostedSplitManager *splitMgr;
@end

@implementation BKMacSplitPaneVC
- (void)loadView {
    NSView *v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 200, 400)];
    v.postsFrameChangedNotifications = YES;
    self.view = v;
}
// The safe area can change while the frame stays, for one when the toolbar appears.
- (void)viewDidLayout {
    [super viewDidLayout];
    [self.splitMgr paneDidLayout];
}
@end

/// What the page is drawn on. A plain color: a visual effect view here would lie between the glass of the panes and the page.
@interface BKPageBackgroundView : NSView
@end

@implementation BKPageBackgroundView
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer { self.layer.backgroundColor = NSColor.controlBackgroundColor.CGColor; }
@end

@interface BKMacHostedSplitManager ()
- (NSInteger)dividerAtCanvasPoint:(NSPoint)p;
- (void)resetPaneAtDivider:(NSInteger)divider;
@end

/// Tells the manager about every slide, also one that AppKit's own toolbar buttons and menu items start.
@interface BKMacSplitVC : NSSplitViewController <NSGestureRecognizerDelegate>
@property (nonatomic, weak) BKMacHostedSplitManager *splitMgr;
@property (nonatomic, weak) NSView *bkCanvas;
- (void)turnSidebar;
- (void)turnInspector;
@end

@implementation BKMacSplitVC
- (void)viewDidLoad {
    [super viewDidLoad];
    NSClickGestureRecognizer *twice = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(onDividerClickedTwice:)];
    twice.numberOfClicksRequired = 2;
    twice.delegate = self;
    [self.splitView addGestureRecognizer:twice];
}
- (NSInteger)dividerAtWindowPoint:(NSPoint)p {
    NSView *canvas = self.bkCanvas;
    return canvas ? [self.splitMgr dividerAtCanvasPoint:[canvas convertPoint:p fromView:nil]] : NSNotFound;
}
/// The panes lie in the split view too, and a click there must reach them at once.
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)g shouldAttemptToRecognizeWithEvent:(NSEvent *)event {
    (void)g;
    return [self dividerAtWindowPoint:event.locationInWindow] != NSNotFound;
}
- (void)onDividerClickedTwice:(NSClickGestureRecognizer *)g {
    NSInteger divider = [self dividerAtWindowPoint:[g locationInView:nil]];
    if (divider != NSNotFound) [self.splitMgr resetPaneAtDivider:divider];
}
- (IBAction)toggleSidebar:(id)sender {
    (void)sender;
    [self.splitMgr toggleSidebar];
}
- (IBAction)toggleInspector:(id)sender {
    (void)sender;
    [self.splitMgr toggleInspector];
}
- (void)turnSidebar { [super toggleSidebar:nil]; }
- (void)turnInspector { [super toggleInspector:nil]; }
@end

@implementation BKMacHostedSplitManager {
    uint64_t _handle;
    __weak BKCanvasView *_canvas;
    BOOL _active;
    BOOL _hasSidebar;
    BOOL _hasInspector;
    BOOL _inspectorFullHeight;
    BOOL _covered;
    NSViewController *_rootVC;
    BKMacSplitVC *_splitVC;
    NSSplitViewItem *_sidebarItem;
    NSSplitViewItem *_contentItem;
    NSSplitViewItem *_inspectorItem;
    BkMacSplitLayout _lastRead;
    double _lastMotionTime;
    int _slides;             // running, each ends in its completion handler
    double _slideDeadline;   // in case one never does
    BOOL _restWaits;         // all have ended, and `panesCameToRest` is next
    BOOL _paneChangeWaits;   // a pane is to come or go once the slide has ended
    BOOL _inspectorWanted;   // open or hidden, for an inspector that is not there yet
    int _sidebarGoal, _inspectorGoal;    // what was asked for last, while a slide runs: 1 open, -1 hidden, 0 for nothing
    int _sidebarTries, _inspectorTries;  // how often it may still be turned again to get there
    float _sidebarW, _inspectorW;          // as the person left them, 0 when not known
    CGFloat _inspectorLeast;               // the inspector's own least width, while it is held at `_inspectorW`
    float _sidebarInitW, _inspectorInitW;  // the app's widths at that time
    NSData *_lastCfgBytes;
    NSData *_lastStrBytes;
}

- (instancetype)initWithHandle:(uint64_t)handle canvas:(BKCanvasView *)canvas {
    self = [super init];
    if (!self) return nil;
    _handle = handle;
    _canvas = canvas;
    return self;
}

- (BOOL)active { return _active; }
- (NSSplitView *)splitView { return _splitVC ? _splitVC.splitView : nil; }
- (BOOL)hasSidebar { return _hasSidebar; }
- (BOOL)hasInspector { return _hasInspector; }
- (BOOL)covered { return _covered; }
- (NSInteger)sidebarDividerIndex { return 0; }
- (NSInteger)inspectorDividerIndex { return _hasSidebar ? 1 : 0; }
- (NSView *)sidebarContainerView { return (_active && _sidebarItem) ? _sidebarItem.viewController.view : nil; }
- (BOOL)sidebarCollapsed { return _sidebarItem && !self.sidebarOpen; }

- (void)shutdown {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    _active = NO;
    _sidebarItem = nil;
    _contentItem = nil;
    _inspectorItem = nil;
    _splitVC = nil;
    _rootVC = nil;
    _slides = 0;
    _sidebarGoal = _inspectorGoal = 0;
    _inspectorLeast = 0.0;
    _paneChangeWaits = NO;
}

/// Runs `start`, which sets off an AppKit slide, and notes when it has come to rest.
- (void)slide:(void (^)(void))start {
    double now = CACurrentMediaTime();
    _slides++;
    _slideDeadline = now + 1.0;
    _lastMotionTime = now;
    [_canvas requestDisplayLinkWake:YES];
    __weak typeof(self) weakSelf = self;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        (void)ctx;
        start();
    } completionHandler:^{
        BKMacHostedSplitManager *me = weakSelf;
        if (!me || me->_slides == 0) return;
        if (--me->_slides > 0) return;
        me->_restWaits = YES;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf panesCameToRest]; });
    }];
}

/// Whether the sidebar or the inspector is open, or will be when it has come to rest.
- (BOOL)sidebarOpen {
    if (_sidebarGoal != 0 && [self isSliding]) return _sidebarGoal > 0;
    return !_sidebarItem.isCollapsed;
}
- (BOOL)inspectorOpen {
    if (_inspectorGoal != 0 && [self isSliding]) return _inspectorGoal > 0;
    return !_inspectorItem.isCollapsed;
}

/// Opens or hides a pane without a slide, for Reduce Motion or an app that asks for none. A slide that still runs would undo
/// that as it ends, so then the pane is turned once more.
- (void)setPane:(NSSplitViewItem *)item open:(BOOL)open {
    _lastMotionTime = CACurrentMediaTime();
    [_canvas requestDisplayLinkWake:YES];
    item.collapsed = !open;
    int goal = [self isSliding] ? (open ? 1 : -1) : 0;
    if (item == _sidebarItem) { _sidebarGoal = goal; _sidebarTries = 1; }
    else { _inspectorGoal = goal; _inspectorTries = 1; }
}

/// As `bringInspector`, for the sidebar.
- (void)bringSidebar:(BOOL)open {
    if (bk_reduce_motion_enabled()) { [self setPane:_sidebarItem open:open]; return; }
    _sidebarGoal = open ? 1 : -1;
    _sidebarTries = 3;
    [self turnSidebar];
    if (![self isSliding]) _sidebarGoal = 0;
}

- (void)turnSidebar {
    if (!_sidebarItem || _sidebarItem.isCollapsed == (_sidebarGoal < 0)) return;
    if (bk_reduce_motion_enabled()) _sidebarItem.collapsed = _sidebarGoal < 0;
    else [self slide:^{ [self->_splitVC turnSidebar]; }];
}

/// Opens or hides the inspector, also in the middle of a slide. `isCollapsed` says what AppKit's last slide set out to do, and
/// that isn't always what comes of it: a turn in the last frame of a slide is undone as that slide reports its end, and the next
/// press would then go the wrong way. So what was asked for is kept until all slides have ended.
- (void)bringInspector:(BOOL)open {
    if (bk_reduce_motion_enabled()) { [self setPane:_inspectorItem open:open]; return; }
    _inspectorGoal = open ? 1 : -1;
    _inspectorTries = 3;
    [self turnInspector];
    if (![self isSliding]) _inspectorGoal = 0;
}

- (void)turnInspector {
    if (!_inspectorItem || _inspectorItem.isCollapsed == (_inspectorGoal < 0)) return;
    if (bk_reduce_motion_enabled()) { _inspectorItem.collapsed = _inspectorGoal < 0; return; }
    [self holdInspectorWidth];
    if (@available(macOS 14.0, *)) {
        [self slide:^{ [self->_splitVC turnInspector]; }];
    } else {
        [self slide:^{ self->_inspectorItem.animator.collapsed = !self->_inspectorItem.isCollapsed; }];
    }
}

/// The last slide has ended, and AppKit is done with it: what it does at the end of one would undo a turn made there. The width
/// is only let go of now, as that moves the divider.
- (void)panesCameToRest {
    _restWaits = NO;
    if (_slides > 0) return; // turned again since, and that slide comes here too
    if (_sidebarGoal != 0 && _sidebarTries > 0 && _sidebarItem && _sidebarItem.isCollapsed == (_sidebarGoal > 0)) {
        _sidebarTries--;
        [self turnSidebar];
    }
    if (_inspectorGoal != 0 && _inspectorTries > 0 && _inspectorItem && _inspectorItem.isCollapsed == (_inspectorGoal > 0)) {
        _inspectorTries--;
        [self turnInspector];
    }
    if (_slides > 0) return;
    _sidebarGoal = _inspectorGoal = 0;
    [self letGoOfInspectorWidth];
    if (_paneChangeWaits) [_canvas requestDisplayLinkWake:YES];
}

/// AppKit forgets how wide an inspector was when it is turned round on its way in, and opens it as narrow as may be the next
/// time. So it opens with the width the person left as its least one.
- (void)holdInspectorWidth {
    if (!_inspectorItem.isCollapsed || _inspectorLeast > 0.0) return;
    CGFloat side = _sidebarItem && !_sidebarItem.isCollapsed ? _sidebarItem.viewController.view.bounds.size.width : 0.0;
    CGFloat room = _splitVC.view.bounds.size.width - side - _contentItem.minimumThickness;
    if (_inspectorW <= _inspectorItem.minimumThickness || _inspectorW > room) return;
    _inspectorLeast = _inspectorItem.minimumThickness;
    _inspectorItem.minimumThickness = _inspectorW;
}

- (void)letGoOfInspectorWidth {
    if (_inspectorLeast <= 0.0) return;
    CGFloat held = _inspectorItem.minimumThickness;
    _inspectorItem.minimumThickness = _inspectorLeast;
    _inspectorLeast = 0.0;
    if (_inspectorItem.isCollapsed) return;
    // Without this it would go back to what AppKit remembers
    NSSplitView *sv = _splitVC.splitView;
    [sv setPosition:sv.bounds.size.width - held ofDividerAtIndex:(NSInteger)[_splitVC.splitViewItems indexOfObject:_inspectorItem] - 1];
}

- (BOOL)isSliding { return (_slides > 0 || _restWaits) && CACurrentMediaTime() < _slideDeadline; }

- (void)onSplitGeometryChanged:(NSNotification *)note {
    (void)note;
    _lastMotionTime = CACurrentMediaTime();
    // The step itself draws; waking the app's loop as well would draw the same frame twice and run out of drawables.
    [_canvas requestDisplayLinkWake:NO];
    [_canvas toolbarFollowsInspector];
    [_canvas drawMovedPanesInThisTransaction];
}

- (void)paneDidLayout {
    if ([self panesMovedSinceRead]) [_canvas drawMovedPanesInThisTransaction];
}

/// Keeps the widths a person dragged, so a pane that comes back is as wide as it was. Not in a slide: panes are narrow then.
- (void)noteWidths {
    if ([self isSliding]) return;
    if (_sidebarItem && !_sidebarItem.isCollapsed) {
        CGFloat w = _sidebarItem.viewController.view.bounds.size.width;
        if (w > _sidebarItem.minimumThickness - 0.5) _sidebarW = (float)w;
    }
    if (_inspectorItem && !_inspectorItem.isCollapsed) {
        CGFloat w = _inspectorItem.viewController.view.bounds.size.width;
        if (w > _inspectorItem.minimumThickness - 0.5) _inspectorW = (float)w;
    }
}

/// The runtime works the inspector's limits out from the room beside the sidebar as the app last read it. Where the sidebar has
/// to give way, such limits move the panes, the next frame sends others that move them back, and so on until AppKit throws. It
/// keeps the page's least width by itself and takes from the sidebar first, so they need not make the inspector narrower.
- (void)steadyInspectorMin:(float *)inMin max:(float *)inMax sidebarMin:(float)sbMin contentMin:(float)ctMin {
    CGFloat page = _canvas.bounds.size.width - ctMin;
    if (fabs(page - (_lastRead.sidebar_visible ? _lastRead.sidebar_w : 0.0f) - *inMax) > 1.0) return; // the app's own limit
    if (*inMax - *inMin < 0.5f) {
        CGFloat least = _inspectorLeast > 0.0 ? _inspectorLeast : _inspectorItem.minimumThickness;
        CGFloat room = page - (_sidebarItem && !_sidebarItem.isCollapsed ? sbMin : 0.0f);
        *inMin = fmaxf(*inMin, (float)fmin(least, room));
    }
    CGFloat shown = _inspectorItem.isCollapsed ? 0.0 : _inspectorItem.viewController.view.bounds.size.width;
    *inMax = fmaxf(fmaxf(*inMin, *inMax), (float)shown);
}

- (void)syncSplit:(const BkMacSplitConfig *)cfg strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen {
    BkWindowSlot *slot = bk_slot_get(_handle);
    if (!slot || !slot->window || !slot->canvas || slot->is_headless || !cfg) return;

    size_t cfgBytes = sizeof(BkMacSplitConfig);
    if (bk_bytes_match_data(_lastCfgBytes, cfg, cfgBytes) &&
        bk_bytes_match_data(_lastStrBytes, strings, stringsLen)) {
        return;
    }
    _lastCfgBytes = bk_copy_bytes_data(cfg, cfgBytes);
    _lastStrBytes = bk_copy_bytes_data(strings, stringsLen);

    _covered = (cfg->flags & BK_MSPLIT_COVERED) != 0u;
    BOOL enabled = (cfg->flags & BK_MSPLIT_ENABLED) != 0u;
    if (!enabled) {
        if (_active) {
            NSWindow *win = slot->window;
            NSRect savedFrame = win.frame;
            [[NSNotificationCenter defaultCenter] removeObserver:self];
            if (_canvas.superview) [_canvas removeFromSuperview];
            win.contentViewController = nil;
            win.contentView = _canvas;
            [win setFrame:savedFrame display:NO];
            [win makeFirstResponder:_canvas];
            _canvas.metalLayer.opaque = YES;
            _active = NO;
            _splitVC = nil;
            _rootVC = nil;
            _sidebarItem = nil;
            _contentItem = nil;
            _inspectorItem = nil;
        }
        return;
    }

    BOOL wantSidebar = (cfg->flags & BK_MSPLIT_HAS_SIDEBAR) != 0u;
    BOOL wantInspector = (cfg->flags & BK_MSPLIT_HAS_INSPECTOR) != 0u;
    BOOL wantInspFullH = (cfg->flags & BK_MSPLIT_INSPECTOR_FULL_HEIGHT) != 0u;
    float sbMin  = (cfg->sidebar_min_w > 40.0f) ? cfg->sidebar_min_w : (float)BK_SIDEBAR_MIN;
    float sbMax  = (cfg->sidebar_max_w >= sbMin) ? cfg->sidebar_max_w : fmaxf(sbMin, (float)BK_SIDEBAR_MAX);
    // A width below the least one is nobody's choice: the pane would open squeezed.
    float sbInit = (cfg->sidebar_init_w >= sbMin) ? cfg->sidebar_init_w : fminf(fmaxf(sbMin, (float)BK_SIDEBAR_DEFAULT), sbMax);
    float ctMin  = (cfg->content_min_w > 40.0f) ? cfg->content_min_w : 280.0f;
    float inInit = (cfg->inspector_init_w > 40.0f) ? cfg->inspector_init_w : (float)BK_INSPECTOR_DEFAULT;
    float inMin  = (cfg->inspector_min_w > 40.0f) ? cfg->inspector_min_w : (float)BK_INSPECTOR_MIN;
    // Never invert the bounds. An app that names no limit gets one with room to drag.
    float inMax  = fmaxf(inMin, (cfg->inspector_max_w > 40.0f) ? cfg->inspector_max_w : (float)BK_INSPECTOR_FALLBACK_MAX);
    NSString *autosave = bk_utf8_slice(strings, stringsLen, cfg->autosave_off, cfg->autosave_len);
    _inspectorWanted = (cfg->flags & BK_MSPLIT_INSPECTOR_OPEN) != 0u;

    // Adding or removing a pane lays all of them out from their present widths, and in a slide those are not the real ones.
    BOOL panesChange = _active && _splitVC && (_hasSidebar != wantSidebar || _hasInspector != wantInspector);
    _paneChangeWaits = panesChange && [self isSliding];
    if (_paneChangeWaits) {
        _lastCfgBytes = nil;
        return;
    }
    if (panesChange) [self noteWidths];
    // A width the app has changed since counts for more than the one the person left.
    if (fabsf(_sidebarInitW - sbInit) > 0.5f) { _sidebarInitW = sbInit; _sidebarW = 0.0f; }
    if (fabsf(_inspectorInitW - inInit) > 0.5f) { _inspectorInitW = inInit; _inspectorW = 0.0f; }
    if (_sidebarW > 0.0f) sbInit = fminf(fmaxf(_sidebarW, sbMin), sbMax);
    if (_inspectorW > 0.0f) inInit = fminf(fmaxf(_inspectorW, inMin), inMax);

    // Fast in-place inspector add/remove when sidebar topology is unchanged: keeps NSSplitView,
    // sidebar item, and sidebar tracking separator intact (no sidebar-button jump!).
    if (_active && _splitVC && (_hasSidebar == wantSidebar) && (_hasInspector != wantInspector)) {
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        if (wantInspector && !_inspectorItem) {
            BKMacSplitPaneVC *inVC = [[BKMacSplitPaneVC alloc] init];
            inVC.splitMgr = self;
            NSSplitViewItem *inItem = nil;
            if (@available(macOS 11.0, *)) {
                inItem = [NSSplitViewItem inspectorWithViewController:inVC];
                inItem.allowsFullHeightLayout = wantInspFullH;
            } else {
                inItem = [NSSplitViewItem splitViewItemWithViewController:inVC];
            }
            inItem.canCollapse = YES;
            inItem.minimumThickness = inMin;
            inItem.maximumThickness = inMax;
            [_splitVC addSplitViewItem:inItem];
            inItem.viewController.view.postsFrameChangedNotifications = YES;
            [nc addObserver:self selector:@selector(onSplitGeometryChanged:) name:NSViewFrameDidChangeNotification object:inItem.viewController.view];
            [_splitVC.view layoutSubtreeIfNeeded];
            CGFloat curW = _rootVC ? _rootVC.view.bounds.size.width : _splitVC.view.bounds.size.width;
            NSInteger divIdx = _hasSidebar ? 1 : 0;
            CGFloat sbW = (_sidebarItem && !_sidebarItem.collapsed) ? sbInit : 0.0;
            CGFloat pos = fmax(sbW + ctMin, curW - inInit);
            [_splitVC.splitView setPosition:pos ofDividerAtIndex:divIdx];
            inItem.collapsed = ((cfg->flags & BK_MSPLIT_INSPECTOR_OPEN) == 0u);
            [_splitVC.view layoutSubtreeIfNeeded];
            _inspectorItem = inItem;
            _hasInspector = YES;
            _inspectorFullHeight = wantInspFullH;
        } else if (!wantInspector && _inspectorItem) {
            [nc removeObserver:self name:NSViewFrameDidChangeNotification object:_inspectorItem.viewController.view];
            [_splitVC removeSplitViewItem:_inspectorItem];
            _inspectorItem = nil;
            _hasInspector = NO;
            [_splitVC.view layoutSubtreeIfNeeded];
        }
        _lastMotionTime = CACurrentMediaTime();
        [_canvas drawMovedPanesInThisTransaction];
        return;
    }

    BOOL needsBuild = !_active || !_splitVC || (_hasSidebar != wantSidebar) || (_hasInspector != wantInspector);
    if (needsBuild) {
        [[NSNotificationCenter defaultCenter] removeObserver:self];
        NSWindow *win = slot->window;
        NSRect savedWinFrame = win.frame;
        NSRect bounds = win.contentView ? win.contentView.bounds : NSMakeRect(0, 0, slot->width_pt, slot->height_pt);

        BKMacSplitVC *svc = [[BKMacSplitVC alloc] init];
        svc.splitMgr = self;
        svc.bkCanvas = _canvas;
        NSSplitViewItem *sbItem = nil;
        NSSplitViewItem *ctItem = nil;
        NSSplitViewItem *inItem = nil;

        if (wantSidebar) {
            BKMacSplitPaneVC *sbVC = [[BKMacSplitPaneVC alloc] init];
            sbVC.splitMgr = self;
            sbItem = [NSSplitViewItem sidebarWithViewController:sbVC];
            sbItem.canCollapse = YES;
            sbItem.minimumThickness = sbMin;
            sbItem.maximumThickness = sbMax;
            if (@available(macOS 11.0, *)) sbItem.allowsFullHeightLayout = YES;
            [svc addSplitViewItem:sbItem];
        }

        BKMacSplitPaneVC *ctVC = [[BKMacSplitPaneVC alloc] init];
        ctVC.splitMgr = self;
        BKPageBackgroundView *page = [[BKPageBackgroundView alloc] initWithFrame:ctVC.view.bounds];
        page.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [ctVC.view addSubview:page];
        ctItem = [NSSplitViewItem splitViewItemWithViewController:ctVC];
        // The page's color goes on under the floating sidebar and inspector, for their glass to pick up
        if (@available(macOS 26.0, *)) ctItem.automaticallyAdjustsSafeAreaInsets = YES;
        ctItem.minimumThickness = ctMin;
        [svc addSplitViewItem:ctItem];

        if (wantInspector) {
            BKMacSplitPaneVC *inVC = [[BKMacSplitPaneVC alloc] init];
            inVC.splitMgr = self;
            if (@available(macOS 11.0, *)) {
                inItem = [NSSplitViewItem inspectorWithViewController:inVC];
                inItem.allowsFullHeightLayout = wantInspFullH;
            } else {
                inItem = [NSSplitViewItem splitViewItemWithViewController:inVC];
            }
            inItem.canCollapse = YES;
            inItem.minimumThickness = inMin;
            inItem.maximumThickness = inMax;
            [svc addSplitViewItem:inItem];
        }

        // Sibling hierarchy: plain rootView holds splitVC.view underneath and BKCanvasView on top
        // (adding BKCanvasView into NSSplitView directly would make it a pane instead of an overlay!).
        NSViewController *rvc = [[NSViewController alloc] init];
        NSView *rootView = [[NSView alloc] initWithFrame:bounds];
        rvc.view = rootView;
        [rvc addChildViewController:svc];

        if (_canvas.superview) [_canvas removeFromSuperview];
        svc.view.frame = rootView.bounds;
        svc.view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [rootView addSubview:svc.view];

        _canvas.frame = rootView.bounds;
        _canvas.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [rootView addSubview:_canvas];

        // Clear Metal canvas over sidebar & inspector so AppKit's native sidebar glass & inspector
        // surface show straight through underneath!
        _canvas.metalLayer.opaque = NO;

        win.contentViewController = rvc;
        [win setFrame:savedWinFrame display:NO];
        [win makeFirstResponder:_canvas];

        BOOL hasAutosaved = NO;
        if (autosave.length > 0) {
            svc.splitView.autosaveName = autosave;
            NSString *key = [NSString stringWithFormat:@"NSSplitView Subview Frames %@", autosave];
            hasAutosaved = ([[NSUserDefaults standardUserDefaults] objectForKey:key] != nil);
        }
        [svc.view layoutSubtreeIfNeeded];
        if (!hasAutosaved) {
            CGFloat curW = rootView.bounds.size.width;
            if (wantSidebar) {
                [svc.splitView setPosition:sbInit ofDividerAtIndex:0];
            }
            if (wantInspector) {
                NSInteger divIdx = wantSidebar ? 1 : 0;
                CGFloat pos = fmax(sbInit + ctMin, curW - inInit);
                [svc.splitView setPosition:pos ofDividerAtIndex:divIdx];
            }
        }
        // Saved or not, what is open is up to the app: AppKit only keeps how wide the panes were
        if (sbItem) sbItem.collapsed = ((cfg->flags & BK_MSPLIT_SIDEBAR_OPEN) == 0u);
        if (inItem) inItem.collapsed = ((cfg->flags & BK_MSPLIT_INSPECTOR_OPEN) == 0u);
        [svc.view layoutSubtreeIfNeeded];

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(onSplitGeometryChanged:) name:NSSplitViewDidResizeSubviewsNotification object:svc.splitView];
        for (NSSplitViewItem *it in svc.splitViewItems) {
            it.viewController.view.postsFrameChangedNotifications = YES;
            [nc addObserver:self selector:@selector(onSplitGeometryChanged:) name:NSViewFrameDidChangeNotification object:it.viewController.view];
        }

        _rootVC = rvc;
        _splitVC = svc;
        _sidebarItem = sbItem;
        _contentItem = ctItem;
        _inspectorItem = inItem;
        _hasSidebar = wantSidebar;
        _hasInspector = wantInspector;
        _inspectorFullHeight = wantInspFullH;
        _active = YES;
        _lastMotionTime = CACurrentMediaTime();
        [_canvas drawMovedPanesInThisTransaction];
    } else {
        if (_sidebarItem) {
            if (fabs(_sidebarItem.minimumThickness - sbMin) > 0.5) _sidebarItem.minimumThickness = sbMin;
            if (fabs(_sidebarItem.maximumThickness - sbMax) > 0.5) _sidebarItem.maximumThickness = sbMax;
        }
        if (_contentItem && fabs(_contentItem.minimumThickness - ctMin) > 0.5) {
            _contentItem.minimumThickness = ctMin;
        }
        if (_inspectorItem) {
            [self steadyInspectorMin:&inMin max:&inMax sidebarMin:sbMin contentMin:ctMin];
            if (_inspectorLeast > 0.0) _inspectorLeast = inMin;
            else if (fabs(_inspectorItem.minimumThickness - inMin) > 0.5) _inspectorItem.minimumThickness = inMin;
            if (fabs(_inspectorItem.maximumThickness - inMax) > 0.5) _inspectorItem.maximumThickness = inMax;
            if (@available(macOS 11.0, *)) {
                if (_inspectorItem.allowsFullHeightLayout != wantInspFullH) {
                    _inspectorItem.allowsFullHeightLayout = wantInspFullH;
                    _inspectorFullHeight = wantInspFullH;
                }
            }
        }
        if (autosave.length > 0 && ![_splitVC.splitView.autosaveName isEqualToString:autosave]) {
            _splitVC.splitView.autosaveName = autosave;
        }
    }
}

- (NSRect)paneRectForItem:(NSSplitViewItem *)item safeTop:(float *)outSafeTop {
    if (outSafeTop) *outSafeTop = 0.0f;
    if (!item || !_canvas) return NSZeroRect;
    NSView *v = item.viewController.view;
    if (!v || v.isHiddenOrHasHiddenAncestor) return NSZeroRect;
    if (outSafeTop) {
        if (@available(macOS 11.0, *)) {
            *outSafeTop = (float)v.safeAreaInsets.top;
        }
    }
    return [_canvas convertRect:v.bounds fromView:v];
}

/// How much of the inspector is in the window right now, also in the middle of a slide.
- (CGFloat)inspectorShown {
    NSView *v = _active ? _inspectorItem.viewController.view : nil;
    if (!v.window || v.isHiddenOrHasHiddenAncestor) return 0.0;
    return fmax(0.0, v.window.contentView.bounds.size.width - NSMinX([v convertRect:v.bounds toView:nil]));
}

/// How wide the inspector is when it is open. AppKit moves it out of the window whole, or before macOS 26 makes it narrower.
- (CGFloat)inspectorWidth {
    return _active ? fmax(_inspectorItem.viewController.view.bounds.size.width, _inspectorItem.minimumThickness) : 0.0;
}

- (void)readLayout:(BkMacSplitLayout *)outLayout {
    if (!outLayout) return;
    [self getLayout:outLayout];
    _lastRead = *outLayout;
    if (_active) [self noteWidths];
}

/// NO when the app has already read the panes as they are now.
- (BOOL)panesMovedSinceRead {
    if (!_active) return NO;
    BkMacSplitLayout now;
    [self getLayout:&now];
    now.animating = _lastRead.animating;
    return memcmp(&now, &_lastRead, sizeof(now)) != 0;
}

- (void)getLayout:(BkMacSplitLayout *)outLayout {
    memset(outLayout, 0, sizeof(BkMacSplitLayout));
    if (!_active || !_splitVC || !_canvas) return;

    float sbSafe = 0.0f, ctSafe = 0.0f, inSafe = 0.0f;
    NSRect sbR = [self paneRectForItem:_sidebarItem safeTop:&sbSafe];
    NSRect ctR = [self paneRectForItem:_contentItem safeTop:&ctSafe];
    NSRect inR = [self paneRectForItem:_inspectorItem safeTop:&inSafe];

    BOOL sbVis = !NSIsEmptyRect(sbR) && (sbR.origin.x + sbR.size.width) > 0.5;
    BOOL inVis = !NSIsEmptyRect(inR) && inR.origin.x < (_canvas.bounds.size.width - 0.5);
    // From macOS 26 on the content's view goes on under both panes. The page doesn't.
    CGFloat left = NSMinX(ctR), right = NSMaxX(ctR), divider = _splitVC.splitView.dividerThickness;
    if (sbVis && NSMaxX(sbR) > left) left = NSMaxX(sbR) + divider;
    if (inVis && NSMinX(inR) < right) right = NSMinX(inR) - divider;
    if (right > left) {
        ctR.origin.x = left;
        ctR.size.width = right - left;
    }

    outLayout->active = 1u;
    outLayout->sidebar_visible = sbVis ? 1u : 0u;
    outLayout->inspector_visible = inVis ? 1u : 0u;
    outLayout->sidebar_collapsed = self.sidebarCollapsed ? 1u : 0u;
    outLayout->inspector_collapsed = (_inspectorItem ? !self.inspectorOpen : !_inspectorWanted) ? 1u : 0u;
    outLayout->animating = [self isAnimating] ? 1u : 0u;

    outLayout->sidebar_x = (float)sbR.origin.x;
    outLayout->sidebar_y = (float)sbR.origin.y;
    outLayout->sidebar_w = (float)sbR.size.width;
    outLayout->sidebar_h = (float)sbR.size.height;

    outLayout->content_x = (float)ctR.origin.x;
    outLayout->content_y = (float)ctR.origin.y;
    outLayout->content_w = (float)ctR.size.width;
    outLayout->content_h = (float)ctR.size.height;

    outLayout->inspector_x = (float)inR.origin.x;
    outLayout->inspector_y = (float)inR.origin.y;
    outLayout->inspector_w = (float)inR.size.width;
    outLayout->inspector_h = (float)inR.size.height;

    outLayout->sidebar_safe_top = sbSafe;
    outLayout->content_safe_top = ctSafe;
    outLayout->inspector_safe_top = inSafe;
}

- (void)toggleSidebar {
    if (!_active || !_splitVC || !_sidebarItem) return;
    [self bringSidebar:!self.sidebarOpen];
}

- (void)toggleInspector {
    if (!_active || !_splitVC || !_inspectorItem) return;
    [self bringInspector:!self.inspectorOpen];
}

- (void)setOpenSidebar:(int32_t)sidebarOpen inspector:(int32_t)inspectorOpen animated:(BOOL)animated {
    if (!_active || !_splitVC) return;
    if (_sidebarItem && sidebarOpen >= 0) {
        BOOL open = (sidebarOpen != 0);
        if (self.sidebarOpen != open) {
            if (animated) [self bringSidebar:open];
            else [self setPane:_sidebarItem open:open];
        }
    }
    if (_inspectorItem && inspectorOpen >= 0) {
        BOOL open = (inspectorOpen != 0);
        if (self.inspectorOpen != open) {
            if (animated) [self bringInspector:open];
            else [self setPane:_inspectorItem open:open];
        }
    }
}

- (BOOL)isPointOnDivider:(NSPoint)localPt { return [self dividerAtCanvasPoint:localPt] != NSNotFound; }

- (NSInteger)dividerAtCanvasPoint:(NSPoint)localPt {
    if (!_active || !_splitVC || !_canvas || _covered) return NSNotFound;
    if (_sidebarItem && !_sidebarItem.isCollapsed) {
        NSRect sbR = [self paneRectForItem:_sidebarItem safeTop:NULL];
        if (!NSIsEmptyRect(sbR) && fabs(localPt.x - NSMaxX(sbR)) < 5.0 &&
            localPt.y >= sbR.origin.y && localPt.y <= NSMaxY(sbR)) {
            return self.sidebarDividerIndex;
        }
    }
    if (_inspectorItem && !_inspectorItem.isCollapsed) {
        NSRect inR = [self paneRectForItem:_inspectorItem safeTop:NULL];
        if (!NSIsEmptyRect(inR) && fabs(localPt.x - NSMinX(inR)) < 5.0 &&
            localPt.y >= inR.origin.y && localPt.y <= NSMaxY(inR)) {
            return self.inspectorDividerIndex;
        }
    }
    return NSNotFound;
}

/// Gives the pane at that divider the width the app opens it with.
- (void)resetPaneAtDivider:(NSInteger)divider {
    if (!_active || [self isSliding]) return;
    BOOL sidebar = _hasSidebar && divider == self.sidebarDividerIndex;
    NSSplitViewItem *item = sidebar ? _sidebarItem : _inspectorItem;
    if (!item || item.isCollapsed) return;
    CGFloat w = fmin(fmax(sidebar ? _sidebarInitW : _inspectorInitW, item.minimumThickness), item.maximumThickness);
    NSSplitView *sv = _splitVC.splitView;
    [sv setPosition:sidebar ? w : sv.bounds.size.width - w ofDividerAtIndex:divider];
}

/// YES while the app has to go on asking for the panes: AppKit slides one, or one waits to come or go.
- (BOOL)isAnimating { return _active && (_paneChangeWaits || [self isSliding]); }

/// Content is shown together with AppKit's own views as long as those may still move.
- (BOOL)movedLately { return _active && (CACurrentMediaTime() - _lastMotionTime) < 0.30; }

@end

void bk_mac_split_sync(uint64_t handle, const BkMacSplitConfig *cfg,
                       const uint8_t *strings, size_t strings_len) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    [slot->canvas syncMacSplit:cfg strings:strings stringsLen:strings_len];
}

void bk_mac_split_layout(uint64_t handle, BkMacSplitLayout *out_layout) {
    BK_CALL_POOL;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) {
        if (out_layout) memset(out_layout, 0, sizeof(BkMacSplitLayout));
        return;
    }
    [slot->canvas getMacSplitLayout:out_layout];
    if (slot->canvas.noticeView) bk_notice_layout(slot->canvas);
}

void bk_mac_page_keys(uint64_t handle, uint32_t scroll_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) [slot->canvas setPageKeyScrollId:scroll_id];
}

void bk_mac_keys_move(uint64_t handle, uint32_t to) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) [slot->canvas moveKeys:to];
}

void bk_mac_split_toggle_sidebar(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    [slot->canvas toggleMacSplitSidebar];
}

void bk_mac_split_toggle_inspector(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    [slot->canvas toggleMacSplitInspector];
}

void bk_mac_split_set_open(uint64_t handle, int32_t sidebar_open, int32_t inspector_open, uint32_t animated) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    [slot->canvas setMacSplitOpenSidebar:sidebar_open inspector:inspector_open animated:(animated != 0u)];
}
