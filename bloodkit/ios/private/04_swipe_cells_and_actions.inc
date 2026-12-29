
// ----------------------------------------------------------------------------
// Hosted Native UIKit Swipe Rows (Clear insetGrouped UICollectionView inside BKIOSHostedScrollView)
// ----------------------------------------------------------------------------

@class BKIOSSwipeRowModel;

@interface BKIOSCanvasView (HostedSwipeBridge)
- (UIImage *)snapshotRowForegroundImageForRect:(CGRect)rectPt keepBottomSeparator:(BOOL)keepBotSep;
- (UIImage *)snapshotPreviewImageForRect:(CGRect)rectPt;
- (BOOL)bkTiledBgOnly;
- (void)emitSwipeActionForRowId:(uint32_t)rowId
                       actionId:(uint32_t)actionId
                         rowStr:(NSString *)rowStr
                      actionStr:(NSString *)actionStr;
- (void)clearCanvasTouchesForSwipeTakeover;
- (UINavigationController *)bkOwningNavigationController;
- (void)invalidateAxForSwipeButtons;
- (void)emitReorderOfRow:(BKIOSSwipeRowModel *)row toIdx:(uint32_t)toIdx;
/// The row `index` of the same section as `row`, if the last frame drew it.
- (BKIOSSwipeRowModel *)drawnReorderRow:(uint32_t)index likeRow:(BKIOSSwipeRowModel *)row;
- (UIContextMenuConfiguration *)contextMenuConfigurationForCanvasPoint:(CGPoint)location;
- (UIContextMenuConfiguration *)rowContextMenuConfigurationAtCanvasPoint:(CGPoint)location
                                                             outRegionId:(uint32_t *)outRegionId
                                                      outPrimaryActionId:(uint32_t *)outPrimaryActionId;
- (UITargetedPreview *)makeLiftedTargetedPreview:(BOOL)forDismiss;
- (void)applyLiftedContextMenuStyle;
- (void)cleanupLiftedContextMenuPreview;
- (void)performLiftedContextMenuPrimaryActionWithAnimator:(id<UIContextMenuInteractionCommitAnimating>)animator;
- (void)performContextMenuPrimaryAction:(uint32_t)actionId regionId:(uint32_t)regionId animator:(id<UIContextMenuInteractionCommitAnimating>)animator;
@end

@interface BKIOSDragDropCoordinator : NSObject <UIDragInteractionDelegate, UIDropInteractionDelegate>
@property (nonatomic, weak) BKIOSCanvasView *canvas;
@property (nonatomic, copy) NSData *regions;
@property (nonatomic, copy) NSData *strings;
@property (nonatomic, weak) id<UIDropSession> lastDrop;
- (UIDragItem *)itemAt:(CGPoint)point row:(uint32_t)row;
- (BOOL)accepts:(id<UIDropSession>)session;
- (void)receive:(id<UIDropSession>)session;
@end

static char bk_drag_key;
static BKIOSDragDropCoordinator *bk_drag(BKIOSCanvasView *canvas) {
    return objc_getAssociatedObject(canvas, &bk_drag_key);
}
static NSString *bk_file_type(NSItemProvider *p) {
    for (NSString *identifier in p.registeredTypeIdentifiers) {
        UTType *type = [UTType typeWithIdentifier:identifier];
        if ([type conformsToType:UTTypeText] || [type conformsToType:UTTypeURL]) continue;
        if ([type conformsToType:UTTypeData]) return identifier;
    }
    return nil;
}

@implementation BKIOSDragDropCoordinator
- (UIDragItem *)itemAt:(CGPoint)point row:(uint32_t)row {
    const BkIOSDragRegion *regions = self.regions.bytes;
    for (NSUInteger i = 0; i < self.regions.length / sizeof(*regions); i++) {
        BkIOSDragRegion r = regions[i];
        CGRect rect = CGRectMake(r.x, r.y, r.w, r.h);
        if ((row && row != r.row_id) || !CGRectContainsPoint(rect, point)) continue;
        if ((size_t)r.payload_off + r.payload_len > self.strings.length) continue;
        NSString *value = [[NSString alloc] initWithBytes:(const uint8_t *)self.strings.bytes + r.payload_off
                                                 length:r.payload_len encoding:NSUTF8StringEncoding];
        if (!value.length) continue;
        NSItemProvider *provider = r.file ? [[NSItemProvider alloc] initWithContentsOfURL:[NSURL fileURLWithPath:value]]
                                         : [[NSItemProvider alloc] initWithObject:value];
        if (!provider) continue;
        UIDragItem *item = [[UIDragItem alloc] initWithItemProvider:provider];
        item.localObject = [NSValue valueWithCGRect:rect];
        __weak BKIOSCanvasView *canvas = self.canvas;
        item.previewProvider = ^UIDragPreview *{
            BKIOSCanvasView *cv = canvas;
            if (!cv) return nil;
            UIImage *image = [cv snapshotRowForegroundImageForRect:rect keepBottomSeparator:NO] ?: [cv snapshotPreviewImageForRect:rect];
            UIGraphicsImageRendererFormat *format = UIGraphicsImageRendererFormat.defaultFormat;
            format.opaque = YES;
            CGRect bounds = (CGRect){CGPointZero, rect.size};
            UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:rect.size format:format];
            UIImage *plate = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                [ctx fillRect:bounds];
                [[UIColor.secondarySystemGroupedBackgroundColor resolvedColorWithTraitCollection:cv.traitCollection] setFill];
                UIRectFill(bounds);
                [image drawInRect:bounds];
            }];
            UIDragPreviewParameters *params = [UIDragPreviewParameters new];
            params.visiblePath = [UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:12];
            return [[UIDragPreview alloc] initWithView:[[UIImageView alloc] initWithImage:plate] parameters:params];
        };
        return item;
    }
    return nil;
}
- (NSArray<UIDragItem *> *)dragInteraction:(UIDragInteraction *)interaction itemsForBeginningSession:(id<UIDragSession>)session {
    (void)interaction;
    CGPoint pt = [session locationInView:self.canvas];
    for (UIView *v = [self.canvas hitTest:pt withEvent:nil]; v && v != self.canvas; v = v.superview)
        if ([v isKindOfClass:UICollectionView.class] || [v conformsToProtocol:@protocol(UITextInput)]) return @[];
    UIDragItem *item = [self itemAt:pt row:0];
    return item ? @[item] : @[];
}
- (UITargetedDragPreview *)dragInteraction:(UIDragInteraction *)interaction previewForLiftingItem:(UIDragItem *)item
                                  session:(id<UIDragSession>)session {
    (void)interaction; (void)session;
    UIDragPreview *preview = item.previewProvider ? item.previewProvider() : nil;
    if (!preview) return nil;
    CGRect r = [item.localObject CGRectValue];
    UIDragPreviewTarget *target = [[UIDragPreviewTarget alloc] initWithContainer:self.canvas center:CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r))];
    return [[UITargetedDragPreview alloc] initWithView:preview.view parameters:preview.parameters target:target];
}
- (BOOL)accepts:(id<UIDropSession>)session {
    if (session.localDragSession) return NO;
    for (UIDragItem *item in session.items) if (bk_file_type(item.itemProvider)) return YES;
    return NO;
}
- (BOOL)dropInteraction:(UIDropInteraction *)interaction canHandleSession:(id<UIDropSession>)session {
    (void)interaction;
    return [self accepts:session];
}
- (UIDropProposal *)dropInteraction:(UIDropInteraction *)interaction sessionDidUpdate:(id<UIDropSession>)session {
    (void)interaction; (void)session;
    return [[UIDropProposal alloc] initWithDropOperation:UIDropOperationCopy];
}
- (void)dropInteraction:(UIDropInteraction *)interaction performDrop:(id<UIDropSession>)session {
    (void)interaction;
    [self receive:session];
}
- (void)receive:(id<UIDropSession>)session {
    if (self.lastDrop == session || ![self accepts:session]) return;
    self.lastDrop = session;
    uint64_t handle = self.canvas.bkHandle;
    dispatch_group_t group = dispatch_group_create();
    NSMutableDictionary *paths = [NSMutableDictionary dictionary];
    NSArray<UIDragItem *> *items = session.items;
    [items enumerateObjectsUsingBlock:^(UIDragItem *item, NSUInteger idx, BOOL *stop) {
        (void)stop;
        NSString *type = bk_file_type(item.itemProvider);
        if (!type) return;
        dispatch_group_enter(group);
        [item.itemProvider loadFileRepresentationForTypeIdentifier:type completionHandler:^(NSURL *url, NSError *error) {
            // The provider is allowed to unlink url as soon as this callback returns.
            if (url.isFileURL && !error) {
                NSFileManager *fm = NSFileManager.defaultManager;
                NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"bk-drop-" stringByAppendingString:NSUUID.UUID.UUIDString]];
                NSString *path = [dir stringByAppendingPathComponent:url.lastPathComponent];
                if ([fm createDirectoryAtPath:dir withIntermediateDirectories:NO attributes:nil error:nil]) {
                    if ([fm copyItemAtPath:url.path toPath:path error:nil]) {
                        @synchronized (paths) { paths[@(idx)] = path; }
                    } else [fm removeItemAtPath:dir error:nil];
                }
            }
            dispatch_group_leave(group);
        }];
    }];
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        NSMutableArray *ordered = [NSMutableArray array];
        for (NSUInteger i = 0; i < items.count; ++i) {
            NSString *path = paths[@(i)];
            if (!path) continue;
            bk_ios_track_paste_temp_dir(path.stringByDeletingLastPathComponent);
            [ordered addObject:path];
        }
        if (ordered.count && bk_slot_get(handle)) bk_ios_queue_dropped_paths(handle, ordered);
    });
}
@end

static void bk_install_drag(BKIOSCanvasView *cv) {
    BKIOSDragDropCoordinator *coordinator = [BKIOSDragDropCoordinator new];
    coordinator.canvas = cv;
    objc_setAssociatedObject(cv, &bk_drag_key, coordinator, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIDragInteraction *drag = [[UIDragInteraction alloc] initWithDelegate:coordinator];
    drag.enabled = YES;
    [cv addInteraction:drag];
    [cv addInteraction:[[UIDropInteraction alloc] initWithDelegate:coordinator]];
}

@interface BKIOSSwipeActionModel : NSObject
@property (nonatomic, assign) uint32_t actionId;
@property (nonatomic, copy) NSString *actionIdStr;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *symbol;
@property (nonatomic, assign) BOOL destructive;
@property (nonatomic, assign) BOOL leading;
@property (nonatomic, assign) BOOL hasColor;
@property (nonatomic, strong) UIColor *color;
@end

@implementation BKIOSSwipeActionModel
@end

@interface BKIOSSwipeRowModel : NSObject
@property (nonatomic, assign) uint32_t rowId;
@property (nonatomic, copy) NSString *rowIdStr;
@property (nonatomic, assign) CGRect rectInCanvas;
@property (nonatomic, assign) CGRect rectInScroll;
@property (nonatomic, assign) BOOL fullLeading;
@property (nonatomic, assign) BOOL fullTrailing;
@property (nonatomic, assign) BOOL isLightMode;
@property (nonatomic, assign) BOOL reorderable;
@property (nonatomic, assign) BOOL editModeGrabber;
@property (nonatomic, assign) BOOL variedHeights; // the rows of its section differ in height
@property (nonatomic, assign) uint32_t colIdHash;
@property (nonatomic, assign) uint32_t sectionHash;
@property (nonatomic, assign) uint32_t rowIndex;
@property (nonatomic, assign) uint32_t totalRows;
@property (nonatomic, copy) NSArray<BKIOSSwipeActionModel *> *leadingActions;
@property (nonatomic, copy) NSArray<BKIOSSwipeActionModel *> *trailingActions;
@end

@implementation BKIOSSwipeRowModel
@end

@interface BKIOSSwipeSectionModel : NSObject
@property (nonatomic, assign) CGFloat topInset;
@property (nonatomic, assign) CGFloat leadingInset;
@property (nonatomic, assign) CGFloat trailingInset;
@property (nonatomic, copy) NSArray<BKIOSSwipeRowModel *> *rows;
@end

@implementation BKIOSSwipeSectionModel
@end

static UIViewController *bk_view_owning_vc(UIView *v) {
    UIResponder *r = v.nextResponder;
    while (r) {
        if ([r isKindOfClass:[UIViewController class]]) return (UIViewController *)r;
        r = r.nextResponder;
    }
    return nil;
}

static BOOL bk_canvas_in_expanded_split_primary(BKIOSCanvasView *canvas) {
    if (!canvas) return NO;
    UIViewController *vc = canvas.bkOwnerVC ?: bk_view_owning_vc(canvas);
    if (!vc) return NO;
    UISplitViewController *svc = vc.splitViewController;
    if (!svc || svc.isCollapsed) return NO;
    UIViewController *pri = [svc viewControllerForColumn:UISplitViewControllerColumnPrimary];
    if (!pri) return NO;
    UIViewController *cur = vc;
    while (cur && cur != svc) {
        if (cur == pri) return YES;
        cur = cur.parentViewController;
    }
    return NO;
}

static BOOL bk_canvas_in_expanded_split_secondary(BKIOSCanvasView *canvas) {
    if (!canvas) return NO;
    UIViewController *vc = canvas.bkOwnerVC ?: bk_view_owning_vc(canvas);
    if (!vc) return NO;
    UISplitViewController *svc = vc.splitViewController;
    if (!svc || svc.isCollapsed) return NO;
    UIViewController *sec = [svc viewControllerForColumn:UISplitViewControllerColumnSecondary];
    if (!sec) return NO;
    UIViewController *cur = vc;
    while (cur && cur != svc) {
        if (cur == sec) return YES;
        cur = cur.parentViewController;
    }
    return NO;
}

static UIColor *bk_concrete_opaque_color(UIColor *c, UITraitCollection *tc) {
    UIColor *res = (c && tc) ? [c resolvedColorWithTraitCollection:tc] : c;
    CGFloat r = 0.0, g = 0.0, b = 0.0, a = 1.0;
    if (res && ![res getRed:&r green:&g blue:&b alpha:&a]) {
        CGFloat w = 0.0;
        if ([res getWhite:&w alpha:&a]) { r = w; g = w; b = w; }
    }
    return [UIColor colorWithRed:fmax(0.0, fmin(1.0, r))
                           green:fmax(0.0, fmin(1.0, g))
                            blue:fmax(0.0, fmin(1.0, b))
                           alpha:1.0];
}

static void bk_resolve_grouped_colors(BKIOSCanvasView *canvas,
                                      UITraitCollection *tc,
                                      BOOL isLight,
                                      UIColor **outPageBg,
                                      UIColor **outCardBg) {
    if (bk_canvas_in_expanded_split_primary(canvas)) {
        // In an expanded UISplitViewController primary (sidebar) column (both tiled and portrait
        // overlay), iOS 27 uses the sidebar surface (systemBackgroundColor — white in Light, base
        // or elevated dark in Dark) and UIKit's listCellConfiguration applies a ±15/255
        // vibrantColorMatrix shift for inset-grouped cards. Returning concrete opaque sRGB UIColors
        // prevents UIKit from replacing dynamic systemGroupedBackgroundColor with a translucent
        // sidebar material on backing views, eliminating canvas bleed-through and matching SwiftUI.
        UIColor *page = bk_concrete_opaque_color([UIColor systemBackgroundColor], tc);
        CGFloat r = 0.0, g = 0.0, b = 0.0, a = 1.0;
        [page getRed:&r green:&g blue:&b alpha:&a];
        CGFloat delta = isLight ? (-15.0 / 255.0) : (15.0 / 255.0);
        UIColor *card = [UIColor colorWithRed:fmax(0.0, fmin(1.0, r + delta))
                                        green:fmax(0.0, fmin(1.0, g + delta))
                                         blue:fmax(0.0, fmin(1.0, b + delta))
                                        alpha:1.0];
        if (outPageBg) *outPageBg = page;
        if (outCardBg) *outCardBg = card;
        return;
    }
    UIColor *page = bk_concrete_opaque_color([UIColor systemGroupedBackgroundColor], tc);
    UIColor *card = bk_concrete_opaque_color([UIColor secondarySystemGroupedBackgroundColor], tc);
    if (outPageBg) *outPageBg = page;
    if (outCardBg) *outCardBg = card;
}

@interface BKIOSSwipeRowCell : UICollectionViewListCell
@property (nonatomic, strong) UIImageView *picture;
@property (nonatomic, assign) BOOL holding;
@property (nonatomic, assign) BOOL left;
@property (nonatomic, assign) double holdStartTime;
@property (nonatomic, assign) uint32_t bkRowId;
@property (nonatomic, assign) CGFloat bkRowHeight;
@property (nonatomic, assign) CGFloat bkRestMinX;
@property (nonatomic, strong) BKIOSSwipeRowModel *bkRow;
@property (nonatomic, assign) BOOL bkPictureIsWhole;
@property (nonatomic, weak) UIView *lineCover;
@property (nonatomic, copy) void (^bkOnSwiped)(BKIOSSwipeRowCell *cell);
@property (nonatomic, copy) void (^bkOnSwipeStateChanged)(BKIOSSwipeRowCell *cell, BOOL swiped);
- (void)bkClear;
- (void)bkHoldImage:(UIImage *)image topOffset:(CGFloat)topOffset restMinX:(CGFloat)restMinX;
@end

/// The colour of the card a row's picture was cut from: grey in a sidebar and in a selected row.
static const char kBKRowCardKey = 0;

@implementation BKIOSSwipeRowCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _picture = [[UIImageView alloc] initWithFrame:CGRectZero];
    _picture.contentMode = UIViewContentModeTopLeft;
    _picture.clipsToBounds = YES;
    _picture.backgroundColor = [UIColor clearColor];
    _picture.userInteractionEnabled = NO;
    [self.contentView addSubview:_picture];
    self.contentView.backgroundColor = [UIColor clearColor];
    self.backgroundColor = [UIColor clearColor];
    self.isAccessibilityElement = NO;
    [self bkClear];
    return self;
}

- (void)bkClear {
    self.holding = NO;
    self.left = NO;
    self.holdStartTime = 0.0;
    self.picture.image = nil;
    [self.lineCover removeFromSuperview];
    self.automaticallyUpdatesBackgroundConfiguration = NO;
    self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
}

- (void)bkHoldImage:(UIImage *)image topOffset:(CGFloat)topOffset restMinX:(CGFloat)restMinX {
    self.holding = YES;
    self.left = NO;
    self.holdStartTime = CACurrentMediaTime();
    self.bkRestMinX = restMinX;
    self.picture.image = image;
    CGSize imgSz = image ? image.size : self.bounds.size;
    // Snap initial plain listCell background (with zero corner radius) and picture frame WITHOUT
    // animation BEFORE applying the swiped configuration inside UIKit's animation block so both
    // the grey fade-in and growing 26pt corners animate cleanly without growing the picture from (0,0).
    UIColor *card = image ? objc_getAssociatedObject(image, &kBKRowCardKey) : nil;
    [UIView performWithoutAnimation:^{
        self.picture.frame = CGRectMake(0.0, topOffset, imgSz.width, imgSz.height);
        UIBackgroundConfiguration *baseBg = nil;
        if (@available(iOS 18.0, *)) {
            baseBg = [UIBackgroundConfiguration listCellConfiguration];
        } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            baseBg = [UIBackgroundConfiguration listGroupedCellConfiguration];
#pragma clang diagnostic pop
        }
        UICellConfigurationState *plain = [self.configurationState copy];
        plain.swiped = NO;
        baseBg = [baseBg updatedConfigurationForState:plain];
        baseBg.cornerRadius = 0.0;
        if (card) baseBg.backgroundColor = card;
        self.automaticallyUpdatesBackgroundConfiguration = NO;
        self.backgroundConfiguration = baseBg;
        [self layoutIfNeeded];
    }];
    // Now apply UIKit's swiped look inside the animation it has already begun: corners grow & grey fades in.
    UIBackgroundConfiguration *look = nil;
    if (@available(iOS 18.0, *)) {
        look = [UIBackgroundConfiguration listCellConfiguration];
    } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        look = [UIBackgroundConfiguration listGroupedCellConfiguration];
#pragma clang diagnostic pop
    }
    look = [look updatedConfigurationForState:self.configurationState];
    BOOL still = card && !self.configurationState.swiped;  // a row that only moves up looks as it did
    if (still) look.backgroundColor = card;
    self.backgroundConfiguration = look;
    self.automaticallyUpdatesBackgroundConfiguration = !still;
}

- (void)updateConfigurationUsingState:(UICellConfigurationState *)state {
    if (state.isSwiped && !self.holding && self.bkOnSwiped) {
        self.bkOnSwiped(self);
    } else if (self.holding && self.bkOnSwipeStateChanged) {
        self.bkOnSwipeStateChanged(self, state.isSwiped);
    }
    [super updateConfigurationUsingState:state];
}

- (UICollectionViewLayoutAttributes *)preferredLayoutAttributesFittingAttributes:(UICollectionViewLayoutAttributes *)layoutAttributes {
    UICollectionViewLayoutAttributes *a = [super preferredLayoutAttributesFittingAttributes:layoutAttributes];
    if (self.bkRowHeight > 1.0) {
        CGRect f = a.frame;
        f.size.height = self.bkRowHeight;
        a.frame = f;
    }
    return a;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self bkClear];
}

@end

@interface BKIOSSwipeCollectionView : UICollectionView
@property (nonatomic, weak) BKIOSCanvasView *bkCanvasView;
@property (nonatomic, assign) BOOL bkHasHeldRow;
@property (nonatomic, assign) BOOL bkSwallowedTouchesForHeld;
@property (nonatomic, assign, readonly) uint64_t bkReloadCount;
@end

@implementation BKIOSSwipeCollectionView

- (void)reloadData {
    _bkReloadCount++;
    [super reloadData];
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || !self.userInteractionEnabled || self.alpha < 0.01) return nil;
    if (![self pointInside:point withEvent:event]) return nil;
    UIView *hit = [super hitTest:point withEvent:event];
    if (!hit) return nil;
    if (self.bkHasHeldRow) {
        return hit;
    }
    // At rest, only intercept hits inside an actual swipeable row cell (section gaps / non-swipeable rows fall through)
    UIView *v = hit;
    while (v && v != self) {
        if ([v isKindOfClass:[BKIOSSwipeRowCell class]]) return hit;
        v = v.superview;
    }
    return nil;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    if (self.bkHasHeldRow) {
        self.bkSwallowedTouchesForHeld = YES;
        return;
    }
    self.bkSwallowedTouchesForHeld = NO;
    [self.bkCanvasView touchesBegan:touches withEvent:event];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];
    if (self.bkSwallowedTouchesForHeld || self.bkHasHeldRow) return;
    [self.bkCanvasView touchesMoved:touches withEvent:event];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    if (self.bkSwallowedTouchesForHeld) {
        self.bkSwallowedTouchesForHeld = NO;
        return;
    }
    if (self.bkHasHeldRow) return;
    [self.bkCanvasView touchesEnded:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    if (self.bkSwallowedTouchesForHeld) {
        self.bkSwallowedTouchesForHeld = NO;
        return;
    }
    [self.bkCanvasView touchesCancelled:touches withEvent:event];
}

@end

@interface BKIOSSwipeRowHost : NSObject <UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDragDelegate, UICollectionViewDropDelegate> {
    NSMutableSet<NSNumber *> *_heldRowIds;
    NSMutableDictionary<NSNumber *, UIView *> *_backingViews;
    NSMutableArray<UIView *> *_deleteBackingViews;
    uint64_t _lastLayoutHash;
    NSArray<BKIOSSwipeRowModel *> *_waitingRows;
    uint32_t _pendingDestructiveRowId;
    NSIndexPath *_pendingDestructiveIndexPath;
    void (^_pendingDestructiveHandler)(BOOL);
    NSUInteger _pendingDestructiveRowCount;
    double _pendingDestructiveContentH;
    NSDictionary<NSNumber *, UIImage *> *_rowPictures;  // the rows as they were when a delete was asked for
    NSArray<UIImageView *> *_gapPictures;  // and what stands above that section and each one after it, and below the last
    CGFloat _pendingDestructiveRowH;
    int _pendingDestructiveFrames;
    BOOL _closingDelete;
    BOOL _hasDeferredSync;
    BOOL _showsEditGrabbers; // the cells on screen were laid out in edit mode
    BOOL _isLightMode;
    // Native UICollectionView drag-and-drop reorder state
    BOOL _dragActive;
    BOOL _dragSettling;
    NSIndexPath *_dragSourceIP;
    uint32_t _dragColHash;
    uint32_t _dragSectionHash;
    uint32_t _dragTotalRows;
    uint64_t _dragGen;
    NSIndexPath *_ctxMenuIP;
    uint32_t _ctxMenuRegionId;
    uint32_t _ctxMenuPrimaryActionId;
    UIView *_dragBackdropView;
    __weak id<UIDragSession> _dragSession;
    double _dragScrollTime;
    CGFloat _dragLastOffsetY;
}
@property (nonatomic, weak) BKIOSCanvasView *canvas;
@property (nonatomic, weak) BKIOSHostedScrollView *scrollView;
@property (nonatomic, strong) BKIOSSwipeCollectionView *collectionView;
@property (nonatomic, copy) NSArray<BKIOSSwipeSectionModel *> *sections;
- (instancetype)initWithCanvas:(BKIOSCanvasView *)canvas scrollView:(BKIOSHostedScrollView *)sv;
- (void)syncRows:(NSArray<BKIOSSwipeRowModel *> *)rows isLight:(BOOL)isLight requestedContentH:(double)requestedContentH;
- (BOOL)tick;
- (BOOL)hasHeldRow;
- (BOOL)heldRowMoves;
- (BOOL)isRowHeld:(uint32_t)rowId;
- (BOOL)isDeferringScrollContentShrink;
- (NSArray<UIButton *> *)revealedSwipeButtons;
- (void)cancelActiveSwipeGestures;
- (void)endReorderSnapshotMode;
- (void)teardown;
@end

@implementation BKIOSSwipeRowHost

- (instancetype)initWithCanvas:(BKIOSCanvasView *)canvas scrollView:(BKIOSHostedScrollView *)sv {
    self = [super init];
    if (!self) return nil;
    _canvas = canvas;
    _scrollView = sv;
    _heldRowIds = [NSMutableSet set];
    _backingViews = [NSMutableDictionary dictionary];
    _deleteBackingViews = [NSMutableArray array];
    _sections = @[];
    _isLightMode = YES;

    __weak typeof(self) weakSelf = self;
    UICollectionViewCompositionalLayout *layout = [[UICollectionViewCompositionalLayout alloc]
        initWithSectionProvider:^NSCollectionLayoutSection *(NSInteger sectionIndex, id<NSCollectionLayoutEnvironment> env) {
            BKIOSSwipeRowHost *s = weakSelf;
            UICollectionLayoutListConfiguration *cfg = [[UICollectionLayoutListConfiguration alloc]
                initWithAppearance:UICollectionLayoutListAppearanceInsetGrouped];
            cfg.showsSeparators = NO;
            cfg.backgroundColor = [UIColor clearColor];
            cfg.trailingSwipeActionsConfigurationProvider = ^UISwipeActionsConfiguration *(NSIndexPath *ip) {
                BKIOSSwipeRowHost *hs = weakSelf;
                return hs ? [hs swipeConfigurationForIndexPath:ip leading:NO] : nil;
            };
            cfg.leadingSwipeActionsConfigurationProvider = ^UISwipeActionsConfiguration *(NSIndexPath *ip) {
                BKIOSSwipeRowHost *hs = weakSelf;
                return hs ? [hs swipeConfigurationForIndexPath:ip leading:YES] : nil;
            };
            NSCollectionLayoutSection *sec = [NSCollectionLayoutSection sectionWithListConfiguration:cfg layoutEnvironment:env];
            sec.contentInsetsReference = UIContentInsetsReferenceNone;
            if (s && sectionIndex >= 0 && (NSUInteger)sectionIndex < s.sections.count) {
                BKIOSSwipeSectionModel *sm = s.sections[(NSUInteger)sectionIndex];
                sec.contentInsets = NSDirectionalEdgeInsetsMake(sm.topInset, sm.leadingInset, 0.0, sm.trailingInset);
            } else {
                sec.contentInsets = NSDirectionalEdgeInsetsZero;
            }
            return sec;
        }];

    _collectionView = [[BKIOSSwipeCollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    _collectionView.bkCanvasView = canvas;
    _collectionView.backgroundColor = [UIColor clearColor];
    _collectionView.opaque = NO;
    _collectionView.scrollEnabled = NO;
    _collectionView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _collectionView.showsVerticalScrollIndicator = NO;
    _collectionView.showsHorizontalScrollIndicator = NO;
    _collectionView.isAccessibilityElement = NO;
    _collectionView.accessibilityElementsHidden = YES;
    // The page shows which row is pressed. A row that was tapped once would be a selected cell from then on, and UIKit makes
    // that one grey as soon as the cells show: while rows close the gap of a deleted one.
    _collectionView.allowsSelection = NO;
    _collectionView.dataSource = self;
    _collectionView.delegate = self;
    _collectionView.dragDelegate = self;
    _collectionView.dropDelegate = self;
    _collectionView.reorderingCadence = UICollectionViewReorderingCadenceImmediate;
    _collectionView.dragInteractionEnabled = NO;
    [_collectionView registerClass:[BKIOSSwipeRowCell class] forCellWithReuseIdentifier:@"bk_swipe_cell"];
    [sv addSubview:_collectionView];
    sv.bkSwipeCollectionView = _collectionView;
    sv.bkBeforeTouch = ^{ [weakSelf layOutRowsForTouch]; };
    sv.bkHasHostedSwipeRows = YES;
    return self;
}

- (BKIOSSwipeRowModel *)rowModelAtIndexPath:(NSIndexPath *)ip {
    if (!ip || ip.section < 0 || (NSUInteger)ip.section >= _sections.count) return nil;
    BKIOSSwipeSectionModel *sm = _sections[(NSUInteger)ip.section];
    if (ip.item < 0 || (NSUInteger)ip.item >= sm.rows.count) return nil;
    return sm.rows[(NSUInteger)ip.item];
}

- (UISwipeActionsConfiguration *)swipeConfigurationForIndexPath:(NSIndexPath *)ip leading:(BOOL)leading {
    BKIOSSwipeRowModel *rm = [self rowModelAtIndexPath:ip];
    if (!rm) return nil;
    NSArray<BKIOSSwipeActionModel *> *src = leading ? rm.leadingActions : rm.trailingActions;
    if (src.count == 0) return nil;

    // On UIKit trailing UISwipeActionsConfiguration, index 0 is the rightmost (outermost / full-swipe) action.
    // BloodKit trailing_actions places the primary/destructive action last, so iterate trailing in reverse!
    NSMutableArray<UIContextualAction *> *acts = [NSMutableArray arrayWithCapacity:src.count];
    __weak typeof(self) weakSelf = self;
    NSInteger startIdx = leading ? 0 : (NSInteger)src.count - 1;
    NSInteger endIdx = leading ? (NSInteger)src.count : -1;
    NSInteger step = leading ? 1 : -1;
    for (NSInteger idx = startIdx; idx != endIdx; idx += step) {
        BKIOSSwipeActionModel *am = src[(NSUInteger)idx];
        uint32_t rowId = rm.rowId;
        uint32_t actionId = am.actionId;
        BOOL isDestructive = am.destructive;
        NSString *rowStr = rm.rowIdStr;
        NSString *actStr = am.actionIdStr;
        UIContextualActionStyle st = isDestructive ? UIContextualActionStyleDestructive : UIContextualActionStyleNormal;
        UIContextualAction *ua = [UIContextualAction contextualActionWithStyle:st
                                                                         title:(am.title.length > 0 ? am.title : nil)
                                                                       handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
            (void)action; (void)sourceView;
            BKIOSSwipeRowHost *hs = weakSelf;
            if (!hs || hs->_closingDelete) {
                completionHandler(NO);
                return;
            }
            if (isDestructive) {
                // Cancel any prior unresolved destructive handler safely
                if (hs->_pendingDestructiveHandler) {
                    void (^oldDone)(BOOL) = hs->_pendingDestructiveHandler;
                    hs->_pendingDestructiveHandler = nil;
                    oldDone(NO);
                }
                hs->_pendingDestructiveRowId = rowId;
                hs->_pendingDestructiveIndexPath = ip;
                hs->_pendingDestructiveHandler = [completionHandler copy];
                NSUInteger totalR = 0;
                for (BKIOSSwipeSectionModel *sm in hs->_sections) totalR += sm.rows.count;
                hs->_pendingDestructiveRowCount = totalR;
                hs->_pendingDestructiveContentH = (double)(hs->_scrollView ? hs->_scrollView.contentSize.height : 0.0);
                hs->_pendingDestructiveRowH = rm.rectInScroll.size.height;
                hs->_pendingDestructiveFrames = 0;
                [hs takeRowPicturesForDeleteAt:ip];
                [hs.canvas emitSwipeActionForRowId:rowId actionId:actionId rowStr:rowStr actionStr:actStr];
                [hs.canvas requestDisplayLinkWake:YES];
            } else {
                [hs.canvas emitSwipeActionForRowId:rowId actionId:actionId rowStr:rowStr actionStr:actStr];
                completionHandler(YES);
                [hs.canvas requestDisplayLinkWake:YES];
            }
        }];
        if (am.symbol.length > 0) {
            UIImage *sym = [UIImage systemImageNamed:am.symbol];
            if (sym) ua.image = sym;
        }
        if (am.hasColor && am.color && !isDestructive) {
            ua.backgroundColor = am.color;
        }
        [acts addObject:ua];
    }

    UISwipeActionsConfiguration *cfg = [UISwipeActionsConfiguration configurationWithActions:acts];
    // Opt-in only: full swipe is enabled solely when the row flags BK_SWIPE_ROW_FULL_* explicitly.
    BOOL fullSwipe = leading ? rm.fullLeading : rm.fullTrailing;
    cfg.performsFirstActionWithFullSwipe = fullSwipe;
    return cfg;
}
