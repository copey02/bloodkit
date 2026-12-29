
#import <ImageIO/ImageIO.h>

void bk_native_text_sync(uint64_t handle,
                         const BkNativeTextField *fields, size_t field_count,
                         const BkTextOccluder *occluders, size_t occluder_count,
                         const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        [cv syncNativeTextFields:fields count:field_count
                       occluders:occluders occluderCount:occluder_count
                         strings:strings stringsLen:strings_len];
    }
}

uint32_t bk_native_text_poll(uint64_t handle, uint32_t field_id,
                             uint32_t *out_flags, uint8_t *out_buf, size_t cap) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        return [cv pollNativeTextField:field_id outFlags:out_flags outBuf:out_buf cap:cap];
    }
    if (out_flags) *out_flags = 0u;
    return 0u;
}

void bk_native_text_set_focus(uint64_t handle, uint32_t field_id, uint32_t focused) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        [cv setNativeTextFocus:field_id focused:(focused != 0u)];
    }
}

uint32_t bk_native_text_caret(uint64_t handle, uint32_t field_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return slot && slot->canvas ? [slot->canvas nativeTextCaret:field_id] : 0u;
}

uint32_t bk_native_text_replace(uint64_t handle, uint32_t field_id, uint64_t from, uint64_t to, const uint8_t *text, size_t len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return 0u;
    NSString *put = len ? [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding] : @"";
    return put && [slot->canvas replaceNativeText:field_id from:from to:to with:put] ? 1u : 0u;
}

uint32_t bk_native_text_is_focused(uint64_t handle, uint32_t field_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        return [slot->canvas isNativeTextFocused:field_id] ? 1u : 0u;
    }
    return 0u;
}

void bk_native_scroll_sync(uint64_t handle,
                           const BkNativeScrollRegion *regions, size_t region_count,
                           const BkTextOccluder *occluders, size_t occluder_count) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        [cv syncNativeScrollRegions:regions count:region_count
                          occluders:occluders occluderCount:occluder_count];
    }
}

uint32_t bk_native_scroll_poll(uint64_t handle, uint32_t scroll_id,
                               double *out_offset_x, double *out_offset_y,
                               double *out_content_y, float *out_vel_y) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        return [cv pollNativeScrollRegion:scroll_id
                               outOffsetX:out_offset_x
                               outOffsetY:out_offset_y
                              outContentY:out_content_y
                                  outVelY:out_vel_y];
    }
    if (out_offset_x) *out_offset_x = 0.0;
    if (out_offset_y) *out_offset_y = 0.0;
    if (out_content_y) *out_content_y = 0.0;
    if (out_vel_y) *out_vel_y = 0.0f;
    return 0u;
}

uint32_t bk_native_scroll_peek(uint64_t handle, uint32_t surface_id, uint32_t scroll_id,
                               double *out_offset_y, double *out_top_y, float *out_vel_y) {
    BkWindowSlot *slot = bk_slot_get(handle);
    BKIOSCanvasView *cv = slot ? [slot->canvas canvasForSurfaceId:surface_id] : nil;
    return [cv peekNativeScrollRegion:scroll_id outOffsetY:out_offset_y outTopY:out_top_y outVelY:out_vel_y];
}

float bk_native_scroll_bar_slack(uint64_t handle, uint32_t surface_id, uint32_t scroll_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    BKIOSCanvasView *cv = slot ? [slot->canvas canvasForSurfaceId:surface_id] : nil;
    return cv ? (float)[cv barSlackForScroll:scroll_id] : 0.0f;
}

void bk_native_scroll_set_offset(uint64_t handle, uint32_t scroll_id,
                                 double offset_x, double offset_y, uint32_t animated) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        [cv setNativeScrollOffset:scroll_id offsetX:offset_x offsetY:offset_y animated:(animated != 0u)];
    }
}

uint32_t bk_window_consume_tap(uint64_t handle, float *out_x, float *out_y) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        return [cv consumeCompletedTap:out_x outY:out_y];
    }
    if (out_x) *out_x = 0.0f;
    if (out_y) *out_y = 0.0f;
    return 0u;
}

void bk_hosted_bars_sync(uint64_t handle,
                         const BkHostedBarsConfig *cfg,
                         const BkHostedNavLevel *levels, size_t level_count,
                         const BkHostedBarButton *buttons, size_t button_count,
                         const BkContextMenuItem *menu_items, size_t menu_item_count,
                         const BkHostedTabItem *tabs, size_t tab_count,
                         const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        if (cv && cv.isSubSurface && [cv.bkOwnerVC isKindOfClass:[BKIOSHostedSheetVC class]]) {
            [slot->canvas syncSheetHostedBars:(BKIOSHostedSheetVC *)cv.bkOwnerVC
                                          cfg:cfg
                                       levels:levels levelCount:level_count
                                      buttons:buttons buttonCount:button_count
                                    menuItems:menu_items menuItemCount:menu_item_count
                                      strings:strings stringsLen:strings_len];
            return;
        }
        [slot->canvas syncHostedBars:cfg
                              levels:levels levelCount:level_count
                             buttons:buttons buttonCount:button_count
                           menuItems:menu_items menuItemCount:menu_item_count
                                tabs:tabs tabCount:tab_count
                             strings:strings stringsLen:strings_len];
    }
}

void bk_hosted_bars_layout(uint64_t handle, BkHostedBarsLayout *out_layout) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [slot->canvas getHostedBarsLayout:out_layout];
    } else if (out_layout) {
        memset(out_layout, 0, sizeof(BkHostedBarsLayout));
    }
}

static const void *kBKIOSPulseGridsKey = &kBKIOSPulseGridsKey;

/// Syncs explicit `BK_NCTL_KIND_PULSE_GRID` controls into `BKIOSPulseGridView`s mounted on the
/// active surface canvas without changing the shared control recycler.
static void bk_ios_sync_pulse_grids(BKIOSCanvasView *canvas,
                                    const BkNativeControl *controls, size_t control_count,
                                    const uint8_t *strings, size_t strings_len) {
    if (!canvas) return;
    NSMutableDictionary<NSNumber *, BKIOSPulseGridView *> *map = objc_getAssociatedObject(canvas, kBKIOSPulseGridsKey);
    if (!map) {
        BOOL any = NO;
        for (size_t i = 0; i < control_count; i++) if (controls[i].kind == BK_NCTL_KIND_PULSE_GRID) { any = YES; break; }
        if (!any) return;
        map = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(canvas, kBKIOSPulseGridsKey, map, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
    for (size_t i = 0; i < control_count; i++) {
        const BkNativeControl *c = &controls[i];
        if (c->kind != BK_NCTL_KIND_PULSE_GRID) continue;
        NSNumber *key = @(c->control_id);
        [seen addObject:key];
        BKIOSPulseGridView *grid = map[key];
        if (!grid) {
            grid = [[BKIOSPulseGridView alloc] initWithFrame:CGRectZero];
            [canvas addSubview:grid];
            map[key] = grid;
        }
        NSString *lbl = bk_slice_nsstring(strings, strings_len, c->label_off, c->label_len);
        grid.accessibilityLabel = lbl.length > 0 ? lbl : @"Working";
        if ((c->flags & BK_NCTL_HAS_TINT) != 0u) {
            grid.bkColor = [UIColor colorWithRed:c->tint_r green:c->tint_g blue:c->tint_b alpha:c->tint_a];
        } else {
            grid.bkColor = [UIColor systemBlueColor];
        }
        CGRect raw = CGRectMake((CGFloat)c->x, (CGFloat)c->y, fmaxf(1.0f, c->w), fmaxf(1.0f, c->h));
        CGRect clip = (c->clip_w > 0.5f && c->clip_h > 0.5f)
            ? CGRectMake((CGFloat)c->clip_x, (CGFloat)c->clip_y, (CGFloat)c->clip_w, (CGFloat)c->clip_h)
            : canvas.bounds;
        CGRect vis = CGRectIntersection(raw, CGRectIntersection(clip, canvas.bounds));
        BOOL occluded = (c->flags & BK_NCTL_OCCLUDED) != 0u ||
            CGRectIsNull(vis) || vis.size.width <= 0.5 || vis.size.height <= 0.5;
        grid.bkOccluded = occluded;
        if (occluded) {
            grid.hidden = YES;
            if (!CGRectIsEmpty(grid.frame)) grid.frame = CGRectZero;
        } else {
            grid.hidden = NO;
            if (!CGRectEqualToRect(grid.frame, vis)) grid.frame = vis;
            [grid setNeedsLayout];
            [grid bkRefreshAnimationState];
        }
    }
    for (NSNumber *key in [map.allKeys copy]) {
        if ([seen containsObject:key]) continue;
        BKIOSPulseGridView *grid = map[key];
        grid.bkOccluded = YES;
        [grid removeFromSuperview];
        [map removeObjectForKey:key];
    }
}

void bk_native_controls_sync(uint64_t handle,
                             const BkNativeControl *controls, size_t control_count,
                             const BkTextOccluder *occluders, size_t occluder_count,
                             const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    bk_ios_sync_pulse_grids(cv, controls, control_count, strings, strings_len);
    size_t other = 0;
    for (size_t i = 0; i < control_count; i++) if (controls[i].kind != BK_NCTL_KIND_PULSE_GRID) other++;
    if (other == control_count) {
        [cv syncNativeControls:controls count:control_count
                     occluders:occluders occluderCount:occluder_count
                       strings:strings stringsLen:strings_len];
        return;
    }
    if (other == 0) {
        [cv syncNativeControls:NULL count:0
                     occluders:occluders occluderCount:occluder_count
                       strings:strings stringsLen:strings_len];
        return;
    }
    BkNativeControl *tmp = malloc(other * sizeof(BkNativeControl));
    if (!tmp) return;
    size_t n = 0;
    for (size_t i = 0; i < control_count; i++) if (controls[i].kind != BK_NCTL_KIND_PULSE_GRID) tmp[n++] = controls[i];
    [cv syncNativeControls:tmp count:n
                 occluders:occluders occluderCount:occluder_count
                   strings:strings stringsLen:strings_len];
    free(tmp);
}

// ----------------------------------------------------------------------------
// Dropped paths from native paste (iOS) + photo paste temp cleanup
// ----------------------------------------------------------------------------

static NSMutableDictionary<NSNumber *, NSMutableArray<NSString *> *> *g_bkIOSDroppedPaths = nil;
static NSMutableArray<NSString *> *g_bkIOSPasteTempDirs = nil;

void bk_ios_track_paste_temp_dir(NSString *dir) {
    if (dir.length == 0u) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_bkIOSPasteTempDirs = [NSMutableArray array];
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            (void)n;
            NSFileManager *fm = [NSFileManager defaultManager];
            for (NSString *d in g_bkIOSPasteTempDirs) [fm removeItemAtPath:d error:nil];
            [g_bkIOSPasteTempDirs removeAllObjects];
        }];
    });
    [g_bkIOSPasteTempDirs addObject:dir];
}

void bk_ios_queue_dropped_paths(uint64_t handle, NSArray<NSString *> *paths) {
    if (!g_bkIOSDroppedPaths) g_bkIOSDroppedPaths = [NSMutableDictionary dictionary];
    NSNumber *key = @(handle);
    NSMutableArray<NSString *> *q = g_bkIOSDroppedPaths[key];
    if (!q) { q = [NSMutableArray array]; g_bkIOSDroppedPaths[key] = q; }
    for (NSString *p in paths) if (p.length > 0u) [q addObject:p];
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_FILE_DROP;
        ev.d = (uint32_t)slot->handle;
        bk_slot_push_event(slot, ev);
        if (slot->canvas) [slot->canvas requestDisplayLinkWake:YES];
    }
}

uint32_t bk_dropped_paths_count(uint64_t handle) {
    NSArray<NSString *> *q = g_bkIOSDroppedPaths[@(handle)];
    return q ? (uint32_t)q.count : 0u;
}

uint32_t bk_take_dropped_paths(uint64_t handle, uint8_t *out_buf, size_t cap) {
    NSNumber *key = @(handle);
    NSMutableArray<NSString *> *q = g_bkIOSDroppedPaths[key];
    if (!q || q.count == 0u || !out_buf || cap == 0u) return 0u;
    NSMutableData *data = [NSMutableData data];
    for (NSUInteger i = 0; i < q.count; i++) {
        if (i > 0u) [data appendBytes:"\0" length:1u];
        NSData *u = [q[(NSUInteger)i] dataUsingEncoding:NSUTF8StringEncoding];
        if (u.length > 0u) [data appendData:u];
    }
    NSUInteger n = data.length < cap ? data.length : cap;
    if (n > 0u) memcpy(out_buf, data.bytes, n);
    [q removeAllObjects];
    return (uint32_t)n;
}

// ----------------------------------------------------------------------------
// Pure UIKit Picture Viewer Lightbox (`bk_lightbox_show`)
// ----------------------------------------------------------------------------

static NSCache<NSString *, UIImage *> *bk_ios_picture_cache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [[NSCache alloc] init]; cache.countLimit = 8; });
    return cache;
}

static NSArray<NSString *> *bk_ios_lightbox_parse_paths(const uint8_t *buf, size_t len) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    if (!buf || len < 4u) return out;
    NSUInteger pos = 0;
    uint32_t count = (uint32_t)buf[0] | ((uint32_t)buf[1] << 8) | ((uint32_t)buf[2] << 16) | ((uint32_t)buf[3] << 24);
    pos = 4u;
    for (uint32_t i = 0; i < count && pos + 4u <= len; i++) {
        uint32_t n = (uint32_t)buf[pos] | ((uint32_t)buf[pos + 1u] << 8) | ((uint32_t)buf[pos + 2u] << 16) | ((uint32_t)buf[pos + 3u] << 24);
        pos += 4u;
        if ((size_t)n > len - pos) break;
        NSString *p = [[NSString alloc] initWithBytes:buf + pos length:n encoding:NSUTF8StringEncoding];
        if (p) [out addObject:p];
        pos += n;
    }
    return out;
}

static UIImage *bk_ios_decode_picture(NSString *path) {
    if (path.length == 0u) return nil;
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!src) return nil;
    NSDictionary *opts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @4096,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
    };
    CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (!cg) return nil;
    UIImage *img = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return img;
}

@interface BKIOSPictureViewerViewController : UIViewController <UIScrollViewDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, copy) NSArray<NSString *> *bkPaths;
@property (nonatomic, assign) NSInteger bkIndex;
@property (nonatomic, assign) BOOL bkImageLoaded;
@property (nonatomic, assign) NSUInteger bkGeneration;
@property (nonatomic, strong) UIScrollView *bkScroll;
@property (nonatomic, strong) UIImageView *bkImageView;
@property (nonatomic, strong) UILabel *bkCounterLabel;
@property (nonatomic, strong) UILabel *bkStatusLabel;
@property (nonatomic, strong) UIButton *bkCloseButton;
- (instancetype)initWithPaths:(NSArray<NSString *> *)paths index:(NSUInteger)index;
- (void)bkShowIndex:(NSInteger)index;
- (void)bkKeyClose;
- (void)bkKeyNext;
- (void)bkKeyPrev;
- (void)bkTapAtPoint:(CGPoint)pt;
- (void)bkDoubleTapAtPoint:(CGPoint)pt;
- (NSString *)bkCounterText;
- (CGFloat)bkZoomScale;
@end

@implementation BKIOSPictureViewerViewController
- (instancetype)initWithPaths:(NSArray<NSString *> *)paths index:(NSUInteger)index {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _bkPaths = [paths copy];
    _bkIndex = (NSInteger)index;
    _bkImageLoaded = NO;
    _bkGeneration = 0u;
    self.modalPresentationStyle = UIModalPresentationFullScreen;
    self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    return self;
}
- (BOOL)canBecomeFirstResponder { return YES; }
- (void)loadView {
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
    v.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.96];
    v.accessibilityViewIsModal = YES;
    self.view = v;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.bkScroll = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    self.bkScroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.bkScroll.backgroundColor = [UIColor clearColor];
    self.bkScroll.showsHorizontalScrollIndicator = NO;
    self.bkScroll.showsVerticalScrollIndicator = NO;
    self.bkScroll.bouncesZoom = YES;
    self.bkScroll.minimumZoomScale = 1.0;
    self.bkScroll.maximumZoomScale = 8.0;
    self.bkScroll.delegate = self;
    [self.view addSubview:self.bkScroll];

    self.bkImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.bkImageView.contentMode = UIViewContentModeScaleAspectFit;
    self.bkImageView.userInteractionEnabled = YES;
    self.bkImageView.isAccessibilityElement = YES;
    self.bkImageView.accessibilityTraits = UIAccessibilityTraitImage;
    [self.bkScroll addSubview:self.bkImageView];

    self.bkCounterLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.bkCounterLabel.textAlignment = NSTextAlignmentCenter;
    self.bkCounterLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    self.bkCounterLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
    self.bkCounterLabel.userInteractionEnabled = NO;
    [self.view addSubview:self.bkCounterLabel];

    self.bkStatusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.bkStatusLabel.textAlignment = NSTextAlignmentCenter;
    self.bkStatusLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular];
    self.bkStatusLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.75];
    self.bkStatusLabel.userInteractionEnabled = NO;
    [self.view addSubview:self.bkStatusLabel];

    self.bkCloseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.bkCloseButton setTitle:@"Close" forState:UIControlStateNormal];
    [self.bkCloseButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.bkCloseButton.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
    self.bkCloseButton.accessibilityLabel = @"Close";
    [self.bkCloseButton addTarget:self action:@selector(bkCloseTapped:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.bkCloseButton];

    UITapGestureRecognizer *single = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onSingleTap:)];
    single.numberOfTapsRequired = 1;
    single.cancelsTouchesInView = NO;
    single.delegate = self;
    [self.view addGestureRecognizer:single];
    UITapGestureRecognizer *dbl = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onDoubleTap:)];
    dbl.numberOfTapsRequired = 2;
    dbl.delegate = self;
    [self.bkScroll addGestureRecognizer:dbl];
    [single requireGestureRecognizerToFail:dbl];
    for (NSNumber *way in @[@(UISwipeGestureRecognizerDirectionLeft), @(UISwipeGestureRecognizerDirectionRight)]) {
        UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(onSwipe:)];
        swipe.direction = way.unsignedIntegerValue;
        swipe.delegate = self;
        [self.view addGestureRecognizer:swipe];
    }

    [self bkShowIndex:self.bkIndex];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.bkScroll.frame = self.view.bounds;
    UIEdgeInsets sa = self.view.safeAreaInsets;
    self.bkCounterLabel.frame = CGRectMake(0.0, sa.top + 10.0, self.view.bounds.size.width, 22.0);
    self.bkStatusLabel.frame = CGRectMake(20.0, (self.view.bounds.size.height - 24.0) * 0.5, self.view.bounds.size.width - 40.0, 24.0);
    self.bkCloseButton.frame = CGRectMake(self.view.bounds.size.width - 76.0, sa.top + 6.0, 64.0, 32.0);
    if (self.bkScroll.zoomScale <= 1.001) [self bkFitImage];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self becomeFirstResponder];
}
- (void)bkFitImage {
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    if (w < 4.0 || h < 4.0) return;
    CGSize sz = self.bkImageView.image ? self.bkImageView.image.size : CGSizeMake(1.0, 1.0);
    if (sz.width < 1.0 || sz.height < 1.0) sz = CGSizeMake(1.0, 1.0);
    CGFloat availW = fmax(1.0, w - 40.0), availH = fmax(1.0, h - 120.0);
    CGFloat k = fmin(availW / sz.width, availH / sz.height);
    if (k > 1.0) k = 1.0;
    CGFloat iw = fmax(1.0, sz.width * k), ih = fmax(1.0, sz.height * k);
    self.bkImageView.frame = CGRectMake((w - iw) * 0.5, (h - ih) * 0.5, iw, ih);
    self.bkScroll.contentSize = CGSizeMake(w, h);
    self.bkScroll.contentInset = UIEdgeInsetsZero;
}
- (void)bkUpdateLabels {
    NSInteger count = (NSInteger)self.bkPaths.count;
    NSInteger cur = count > 0 ? self.bkIndex + 1 : 0;
    NSString *text = [NSString stringWithFormat:@"Image %ld of %ld", (long)cur, (long)count];
    self.bkCounterLabel.text = text;
    self.view.accessibilityValue = text;
    NSString *name = count > 0 ? self.bkPaths[(NSUInteger)self.bkIndex].lastPathComponent : @"";
    self.bkImageView.accessibilityLabel = name.length > 0 ? name : @"Picture";
    self.bkImageView.accessibilityValue = text;
}
- (void)bkShowIndex:(NSInteger)index {
    NSInteger count = (NSInteger)self.bkPaths.count;
    if (count <= 0) return;
    if (index < 0) index = 0;
    if (index >= count) index = count - 1;
    self.bkIndex = index;
    self.bkImageLoaded = NO;
    self.bkGeneration = self.bkGeneration + 1u;
    [self.bkScroll setZoomScale:1.0 animated:NO];
    [self bkUpdateLabels];
    NSString *path = self.bkPaths[(NSUInteger)index];
    self.bkImageView.image = nil;
    UIImage *cached = [bk_ios_picture_cache() objectForKey:path];
    if (cached) {
        self.bkImageView.image = cached;
        self.bkImageLoaded = YES;
        self.bkStatusLabel.text = @"";
        self.bkStatusLabel.hidden = YES;
        [self bkResetScroll];
        return;
    }
    self.bkStatusLabel.text = @"Loading…";
    self.bkStatusLabel.hidden = NO;
    NSUInteger gen = self.bkGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        UIImage *img = bk_ios_decode_picture(path);
        if (img) [bk_ios_picture_cache() setObject:img forKey:path];
        dispatch_async(dispatch_get_main_queue(), ^{
            BKIOSPictureViewerViewController *s = weakSelf;
            if (!s || gen != s.bkGeneration) return;
            s.bkImageLoaded = img != nil;
            s.bkImageView.image = img;
            s.bkStatusLabel.text = img ? @"" : @"Unable to load image";
            s.bkStatusLabel.hidden = (img != nil);
            [s bkFitImage];
            UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, s.bkImageView);
        });
    });
}
- (void)bkResetScroll {
    self.bkScroll.zoomScale = 1.0;
    self.bkScroll.contentOffset = CGPointZero;
    [self bkFitImage];
}
- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    (void)scrollView;
    return self.bkImageView;
}
- (void)scrollViewDidZoom:(UIScrollView *)scrollView {
    CGFloat w = self.bkImageView.frame.size.width, h = self.bkImageView.frame.size.height;
    UIEdgeInsets ins = UIEdgeInsetsZero;
    if (w < scrollView.bounds.size.width) ins.left = (scrollView.bounds.size.width - w) * 0.5;
    if (h < scrollView.bounds.size.height) ins.top = (scrollView.bounds.size.height - h) * 0.5;
    scrollView.contentInset = ins;
}
- (void)bkKeyClose {
    if (self.presentingViewController) [self dismissViewControllerAnimated:NO completion:nil];
    else [self.view removeFromSuperview];
}
- (void)bkKeyNext {
    if (self.bkIndex + 1 < (NSInteger)self.bkPaths.count) [self bkShowIndex:self.bkIndex + 1];
}
- (void)bkKeyPrev {
    if (self.bkIndex > 0) [self bkShowIndex:self.bkIndex - 1];
}
- (void)bkTapAtPoint:(CGPoint)pt {
    CGRect imgInView = [self.bkImageView convertRect:self.bkImageView.bounds toView:self.view];
    if (CGRectIsEmpty(imgInView) || !CGRectContainsPoint(imgInView, pt)) [self bkKeyClose];
}
- (void)bkDoubleTapAtPoint:(CGPoint)pt {
    if (!self.bkImageView.image) return;
    if (self.bkScroll.zoomScale > 1.05) {
        [self.bkScroll setZoomScale:1.0 animated:NO];
        [self bkFitImage];
        return;
    }
    CGPoint p = [self.bkScroll convertPoint:pt fromView:self.view];
    CGSize sz = CGSizeMake(self.bkScroll.bounds.size.width / 2.5, self.bkScroll.bounds.size.height / 2.5);
    CGRect rect = CGRectMake(p.x - sz.width * 0.5, p.y - sz.height * 0.5, sz.width, sz.height);
    [self.bkScroll zoomToRect:rect animated:NO];
}
- (void)onSingleTap:(UITapGestureRecognizer *)gr {
    [self bkTapAtPoint:[gr locationInView:self.view]];
}
/// To the next picture or the one before it. In a zoomed picture the finger moves the picture.
- (void)onSwipe:(UISwipeGestureRecognizer *)gr {
    if (self.bkScroll.zoomScale > 1.05) return;
    if (gr.direction == UISwipeGestureRecognizerDirectionLeft) [self bkKeyNext];
    else [self bkKeyPrev];
}
/// VoiceOver's swipe with three fingers.
- (BOOL)accessibilityScroll:(UIAccessibilityScrollDirection)way {
    NSInteger was = self.bkIndex;
    if (way == UIAccessibilityScrollDirectionLeft || way == UIAccessibilityScrollDirectionNext) [self bkKeyNext];
    else if (way == UIAccessibilityScrollDirectionRight || way == UIAccessibilityScrollDirectionPrevious) [self bkKeyPrev];
    return self.bkIndex != was;
}
- (void)onDoubleTap:(UITapGestureRecognizer *)gr {
    [self bkDoubleTapAtPoint:[gr locationInView:self.view]];
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    (void)gestureRecognizer; (void)other;
    return YES;
}
- (void)bkCloseTapped:(id)sender { (void)sender; [self bkKeyClose]; }
- (void)bkKeyCloseAction:(id)sender { (void)sender; [self bkKeyClose]; }
- (void)bkKeyNextAction:(id)sender { (void)sender; [self bkKeyNext]; }
- (void)bkKeyPrevAction:(id)sender { (void)sender; [self bkKeyPrev]; }
- (NSArray<UIKeyCommand *> *)keyCommands {
    NSMutableArray<UIKeyCommand *> *cmds = [NSMutableArray array];
#if defined(__IPHONE_13_4) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 130400
    UIKeyCommand *esc = [UIKeyCommand keyCommandWithInput:UIKeyInputEscape modifierFlags:0 action:@selector(bkKeyCloseAction:)];
    UIKeyCommand *space = [UIKeyCommand keyCommandWithInput:@" " modifierFlags:0 action:@selector(bkKeyCloseAction:)];
    UIKeyCommand *left = [UIKeyCommand keyCommandWithInput:UIKeyInputLeftArrow modifierFlags:0 action:@selector(bkKeyPrevAction:)];
    UIKeyCommand *right = [UIKeyCommand keyCommandWithInput:UIKeyInputRightArrow modifierFlags:0 action:@selector(bkKeyNextAction:)];
    for (UIKeyCommand *c in @[esc, space, left, right]) {
        if (@available(iOS 15.0, *)) c.wantsPriorityOverSystemBehavior = YES;
        [cmds addObject:c];
    }
#endif
    return cmds;
}
- (NSString *)bkCounterText { return self.bkCounterLabel.text ?: @""; }
- (CGFloat)bkZoomScale { return self.bkScroll.zoomScale; }
@end

void bk_lightbox_show(uint64_t handle, const uint8_t *paths_buf, size_t paths_len, uint32_t index) {
    BkWindowSlot *slot = bk_slot_get(handle ? handle : g_primary_handle);
    if (!slot || !slot->canvas) return;
    @autoreleasepool {
        NSArray<NSString *> *paths = bk_ios_lightbox_parse_paths(paths_buf, paths_len);
        if (paths.count == 0u) return;
        UIViewController *root = slot->window.rootViewController ?: slot->canvas.window.rootViewController ?: slot->canvas.bkRootViewController;
        if (!root) return;
        UIViewController *top = root;
        while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
        BKIOSPictureViewerViewController *viewer = [[BKIOSPictureViewerViewController alloc] initWithPaths:paths index:(NSUInteger)index];
        void (^present)(void) = ^{ [top presentViewController:viewer animated:NO completion:nil]; };
        if ([top isKindOfClass:[BKIOSPictureViewerViewController class]]) {
            [top dismissViewControllerAnimated:NO completion:present];
        } else {
            present();
        }
    }
}

uint32_t bk_native_control_poll(uint64_t handle, uint32_t control_id, double *out_value) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        return [cv pollNativeControl:control_id outValue:out_value];
    }
    if (out_value) *out_value = 0.0;
    return 0u;
}

void bk_surface_bind(uint64_t handle, uint32_t surface_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [slot->canvas bindSurfaceId:surface_id];
    }
}

uint32_t bk_surface_page_info(uint64_t handle, uint32_t nav_level, BkSurfaceInfo *out_info) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        return [slot->canvas fillPageSurfaceInfo:nav_level outInfo:out_info];
    }
    if (out_info) memset(out_info, 0, sizeof(BkSurfaceInfo));
    return 0u;
}

void bk_ios_split_sync(uint64_t handle,
                       const BkIOSSplitConfig *cfg,
                       const BkHostedNavLevel *primary_levels, size_t primary_count,
                       const BkHostedNavLevel *secondary_levels, size_t secondary_count,
                       const BkHostedBarButton *buttons, size_t button_count,
                       const BkContextMenuItem *menu_items, size_t menu_item_count,
                       const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [slot->canvas syncIOSSplit:cfg
                     primaryLevels:primary_levels primaryCount:primary_count
                   secondaryLevels:secondary_levels secondaryCount:secondary_count
                           buttons:buttons buttonCount:button_count
                         menuItems:menu_items menuItemCount:menu_item_count
                           strings:strings stringsLen:strings_len];
    }
}

void bk_ios_split_layout(uint64_t handle, BkIOSSplitLayout *out_layout) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [slot->canvas fillIOSSplitLayout:out_layout];
        return;
    }
    if (out_layout) memset(out_layout, 0, sizeof(BkIOSSplitLayout));
}

uint32_t bk_ios_split_page_info(uint64_t handle, uint32_t column, uint32_t nav_level, BkSurfaceInfo *out_info) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        return [slot->canvas fillIOSSplitPageInfo:column navLevel:nav_level outInfo:out_info];
    }
    if (out_info) memset(out_info, 0, sizeof(BkSurfaceInfo));
    return 0u;
}

uint32_t bk_surface_sheet_sync(uint64_t handle, uint32_t sheet_id, uint32_t open,
                               const BkHostedSheetConfig *cfg, BkSurfaceInfo *out_info) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        return [slot->canvas syncHostedSheet:sheet_id open:(open != 0u) cfg:cfg outInfo:out_info];
    }
    if (out_info) memset(out_info, 0, sizeof(BkSurfaceInfo));
    return 0u;
}

uint32_t bk_surface_sheet_sync_detents(uint64_t handle, uint32_t sheet_id, uint32_t open,
    const BkHostedSheetConfig *cfg, const BkSheetOptions *options, BkSurfaceInfo *out_info) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (out_info) memset(out_info, 0, sizeof(*out_info));
    if (!slot) return 0;
    return [slot->canvas syncHostedSheet:sheet_id open:open != 0 cfg:cfg options:options outInfo:out_info];
}

uint32_t bk_surface_sheet_selected_detent(uint64_t handle, uint32_t sheet_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return slot ? [slot->canvas selectedDetentForSheet:sheet_id] : 0;
}

uint32_t bk_surface_sheet_dismissing(uint64_t handle, uint32_t sheet_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    return slot && [slot->canvas isDismissingSheet:sheet_id] ? 1u : 0u;
}

uint32_t bk_surface_sheet_header_sync(uint64_t handle, uint32_t surface_id,
                                      const uint8_t *title, size_t title_len,
                                      uint32_t close_ax_id, uint32_t confirm_ax_id,
                                      const uint8_t *confirm_symbol, size_t confirm_symbol_len,
                                      const uint8_t *confirm_title, size_t confirm_title_len,
                                      uint32_t confirm_enabled, uint32_t tint_argb) {
    if (surface_id == 0u) return 0u;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return 0u;
    BKIOSCanvasView *master = slot->canvas;
    BKIOSCanvasView *cv = [master canvasForSurfaceId:surface_id];
    if (!cv || !cv.isSubSurface || ![cv.bkOwnerVC isKindOfClass:[BKIOSHostedSheetVC class]]) {
        return 0u;
    }
    BKIOSHostedSheetVC *svc = (BKIOSHostedSheetVC *)cv.bkOwnerVC;
    UINavigationController *nav = svc.bkSheetNav;
    if (!nav) return 0u;

    @autoreleasepool {
        NSString *titleStr = (title && title_len > 0)
            ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding]
            : @"";
        if (!titleStr) titleStr = @"";
        NSString *symStr = (confirm_symbol && confirm_symbol_len > 0)
            ? [[NSString alloc] initWithBytes:confirm_symbol length:confirm_symbol_len encoding:NSUTF8StringEncoding]
            : @"checkmark";
        if (symStr.length == 0) symStr = @"checkmark";
        NSString *confTitleStr = (confirm_title && confirm_title_len > 0)
            ? [[NSString alloc] initWithBytes:confirm_title length:confirm_title_len encoding:NSUTF8StringEncoding]
            : @"Done";
        if (confTitleStr.length == 0) confTitleStr = @"Done";
        BOOL en = (confirm_enabled != 0u);

        BOOL wasBar = svc.bkHasFormHeaderBar;
        svc.bkHasFormHeaderBar = YES;
        if (!wasBar && !cv.window) svc.bkHeaderCameLate = YES;
        svc.bkHasNavBar = YES;
        if (nav.navigationBarHidden) {
            [nav setNavigationBarHidden:NO animated:NO];
        }

        if (wasBar &&
            svc.bkFormHeaderCloseAxId == close_ax_id &&
            svc.bkFormHeaderConfirmAxId == confirm_ax_id &&
            svc.bkFormHeaderConfirmEnabled == en &&
            svc.bkFormHeaderTintArgb == tint_argb &&
            [titleStr isEqualToString:(svc.bkFormHeaderTitle ?: @"")] &&
            [symStr isEqualToString:(svc.bkFormHeaderConfirmSym ?: @"")] &&
            [confTitleStr isEqualToString:(svc.bkFormHeaderConfirmTitle ?: @"")]) {
            return 1u;
        }

        svc.navigationItem.title = titleStr;
        svc.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
        if (tint_argb != 0u) {
            CGFloat a = (CGFloat)((tint_argb >> 24) & 0xFFu) / 255.0;
            CGFloat r = (CGFloat)((tint_argb >> 16) & 0xFFu) / 255.0;
            CGFloat g = (CGFloat)((tint_argb >> 8) & 0xFFu) / 255.0;
            CGFloat b = (CGFloat)(tint_argb & 0xFFu) / 255.0;
            nav.navigationBar.tintColor = (a > 0.01) ? [UIColor colorWithRed:r green:g blue:b alpha:a] : nil;
        } else {
            nav.navigationBar.tintColor = nil;
        }

        if (!svc.bkFormHeaderCloseItem || svc.bkFormHeaderCloseAxId != close_ax_id) {
            __weak BKIOSCanvasView *weakMaster = master;
            uint32_t capSid = surface_id;
            uint32_t capAx = close_ax_id;
            UIAction *closeAct = [UIAction actionWithTitle:@"Close"
                                                     image:[UIImage systemImageNamed:@"xmark"]
                                                identifier:nil
                                                   handler:^(__kindof UIAction *act) {
                (void)act;
                BKIOSCanvasView *m = weakMaster;
                if (![m canvasForSurfaceId:capSid]) return;
                BkWindowSlot *sl = bk_slot_get(m.bkHandle);
                if (sl) {
                    BkEvent ev = {0};
                    ev.kind = BK_EV_AX_PRESS;
                    ev.a = capAx;
                    ev.d = capSid;
                    ev.timestamp_s = CACurrentMediaTime();
                    bk_slot_push_event(sl, ev);
                }
                [m requestDisplayLinkWake:YES];
            }];
            UIBarButtonItem *closeItem = [[UIBarButtonItem alloc] initWithPrimaryAction:closeAct];
            closeItem.accessibilityLabel = @"Close";
            svc.bkFormHeaderCloseItem = closeItem;
            svc.navigationItem.leftBarButtonItem = closeItem;
        }

        if (confirm_ax_id == 0u) {
            svc.bkFormHeaderConfirmItem = nil;
            svc.navigationItem.rightBarButtonItem = nil;
        } else if (!svc.bkFormHeaderConfirmItem ||
            svc.bkFormHeaderConfirmAxId != confirm_ax_id ||
            ![symStr isEqualToString:(svc.bkFormHeaderConfirmSym ?: @"")] ||
            ![confTitleStr isEqualToString:(svc.bkFormHeaderConfirmTitle ?: @"")]) {
            __weak BKIOSCanvasView *weakMaster = master;
            uint32_t capSid = surface_id;
            uint32_t capAx = confirm_ax_id;
            UIAction *confAct = [UIAction actionWithTitle:confTitleStr
                                                    image:[UIImage systemImageNamed:symStr]
                                               identifier:nil
                                                  handler:^(__kindof UIAction *act) {
                (void)act;
                BKIOSCanvasView *m = weakMaster;
                if (![m canvasForSurfaceId:capSid]) return;
                BkWindowSlot *sl = bk_slot_get(m.bkHandle);
                if (sl) {
                    BkEvent ev = {0};
                    ev.kind = BK_EV_AX_PRESS;
                    ev.a = capAx;
                    ev.d = capSid;
                    ev.timestamp_s = CACurrentMediaTime();
                    bk_slot_push_event(sl, ev);
                }
                [m requestDisplayLinkWake:YES];
            }];
            UIBarButtonItem *confItem = [[UIBarButtonItem alloc] initWithPrimaryAction:confAct];
            confItem.accessibilityLabel = confTitleStr;
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
            if (@available(iOS 26.0, *)) {
                confItem.style = UIBarButtonItemStyleProminent;
            }
#endif
            svc.bkFormHeaderConfirmItem = confItem;
            svc.navigationItem.rightBarButtonItem = confItem;
        }

        svc.bkFormHeaderConfirmItem.enabled = en;
        svc.bkFormHeaderTitle = titleStr;
        svc.bkFormHeaderConfirmSym = symStr;
        svc.bkFormHeaderConfirmTitle = confTitleStr;
        svc.bkFormHeaderCloseAxId = close_ax_id;
        svc.bkFormHeaderConfirmAxId = confirm_ax_id;
        svc.bkFormHeaderConfirmEnabled = en;
        svc.bkFormHeaderTintArgb = tint_argb;
        return 1u;
    }
}

uint32_t bk_zoom_active_source_id(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        return [[slot->canvas activeSurfaceCanvas] activeZoomSourceId];
    }
    return 0u;
}

void bk_zoom_update_source_rect(uint64_t handle, uint32_t source_id,
                                float x, float y, float w, float h,
                                float corner_radius, uint32_t visible) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [[slot->canvas activeSurfaceCanvas] updateOutgoingZoomSourceId:source_id
                                                                  rect:CGRectMake(x, y, w, h)
                                                          cornerRadius:(CGFloat)corner_radius
                                                               visible:(visible != 0u)];
    }
}

void bk_zoom_set_alignment_rect(uint64_t handle, float x, float y, float w, float h) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [[slot->canvas activeSurfaceCanvas] setIncomingZoomAlignmentRect:CGRectMake(x, y, w, h)];
    }
}

void bk_context_menu_regions_sync(uint64_t handle,
                                  const BkContextMenuRegion *regions, size_t region_count,
                                  const BkContextMenuItem *items, size_t item_count,
                                  const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        [cv syncContextMenuRegions:regions count:region_count
                             items:items itemCount:item_count
                           strings:strings stringsLen:strings_len];
    }
}

uint32_t bk_context_menu_lifted_id(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        return [cv liftedMenuRegionId];
    }
    return 0u;
}

void bk_surface_layout_margins(uint64_t handle, float *out_leading, float *out_trailing) {
    float lead = 16.0f;
    float trail = 16.0f;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
        UIViewController *vc = (cv && cv.isSubSurface) ? cv.bkOwnerVC : slot->canvas.bkRootViewController;
        if (vc) {
            NSDirectionalEdgeInsets dm = vc.systemMinimumLayoutMargins;
            if (dm.leading > 1.0) lead = (float)dm.leading;
            if (dm.trailing > 1.0) trail = (float)dm.trailing;
        }
        // A view's own margins include its safe area, which the caller adds itself.
        if (cv) {
            BOOL rtl = cv.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
            UIEdgeInsets sa = cv.safeAreaInsets;
            NSDirectionalEdgeInsets own = cv.directionalLayoutMargins;
            if (lead <= 16.0f) lead = fmaxf(lead, (float)(own.leading - (rtl ? sa.right : sa.left)));
            if (trail <= 16.0f) trail = fmaxf(trail, (float)(own.trailing - (rtl ? sa.left : sa.right)));

            // On iPhone Duo (iOS 27.1+ vertical side bar), safeAreaInsets on the vertical bar's
            // edge already includes the full card margin (~60-80pt), unlike a landscape iPhone's
            // symmetric camera area (sa.left == sa.right) or a detail column beside a split sidebar.
            uint32_t vbe = [cv currentVerticalBarEdge];
            if (vbe != BK_VERTICAL_BAR_UNSPECIFIED && fabs(sa.left - sa.right) > 1.0) {
                CGFloat saLead = rtl ? sa.right : sa.left;
                CGFloat saTrail = rtl ? sa.left : sa.right;
                BOOL besideSplitSidebar = bk_canvas_in_expanded_split_secondary(cv);
                if (vbe == BK_VERTICAL_BAR_LEADING && saLead > 40.0 && !besideSplitSidebar) {
                    lead = 0.0f;
                } else if (vbe == BK_VERTICAL_BAR_TRAILING && saTrail > 40.0) {
                    trail = 0.0f;
                }
            }
        }
    }
    if (out_leading) *out_leading = lead;
    if (out_trailing) *out_trailing = trail;
}

static uint32_t bk_pack_uicolor(UIColor *c, UITraitCollection *tc) {
    if (!c) return 0xFF0088FFu;
    UIColor *res = tc ? [c resolvedColorWithTraitCollection:tc] : c;
    CGFloat r = 0, g = 0, b = 0, a = 1;
    if (![res getRed:&r green:&g blue:&b alpha:&a]) {
        CGFloat w = 0;
        if ([res getWhite:&w alpha:&a]) { r = w; g = w; b = w; }
    }
    uint32_t ua = (uint32_t)llround(fmax(0.0, fmin(1.0, a)) * 255.0);
    uint32_t ur = (uint32_t)llround(fmax(0.0, fmin(1.0, r)) * 255.0);
    uint32_t ug = (uint32_t)llround(fmax(0.0, fmin(1.0, g)) * 255.0);
    uint32_t ub = (uint32_t)llround(fmax(0.0, fmin(1.0, b)) * 255.0);
    return (ua << 24) | (ur << 16) | (ug << 8) | ub;
}

void bk_get_system_colors(uint64_t handle, uint32_t is_light, uint32_t high_contrast, BkSystemColors *out_colors) {
    if (!out_colors) return;
    @autoreleasepool {
        BkWindowSlot *slot = bk_slot_get(handle);
        BKIOSCanvasView *activeCanvas = (slot && slot->canvas) ? [slot->canvas activeSurfaceCanvas] : nil;
        UITraitCollection *base = activeCanvas
            ? activeCanvas.traitCollection
            : [UITraitCollection currentTraitCollection];
        UIUserInterfaceStyle style = is_light ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
        UIAccessibilityContrast contrast = high_contrast ? UIAccessibilityContrastHigh : UIAccessibilityContrastNormal;
        UITraitCollection *tc = [base traitCollectionByModifyingTraits:^(id<UIMutableTraits> mt) {
            mt.userInterfaceStyle = style;
            mt.accessibilityContrast = contrast;
        }];
        UIColor *groupedPageBg = nil;
        UIColor *groupedCardBg = nil;
        bk_resolve_grouped_colors(activeCanvas, tc, is_light != 0u, &groupedPageBg, &groupedCardBg);
        out_colors->blue = bk_pack_uicolor([UIColor systemBlueColor], tc);
        out_colors->red = bk_pack_uicolor([UIColor systemRedColor], tc);
        out_colors->orange = bk_pack_uicolor([UIColor systemOrangeColor], tc);
        out_colors->yellow = bk_pack_uicolor([UIColor systemYellowColor], tc);
        out_colors->green = bk_pack_uicolor([UIColor systemGreenColor], tc);
        out_colors->mint = bk_pack_uicolor([UIColor systemMintColor], tc);
        out_colors->teal = bk_pack_uicolor([UIColor systemTealColor], tc);
        out_colors->cyan = bk_pack_uicolor([UIColor systemCyanColor], tc);
        out_colors->indigo = bk_pack_uicolor([UIColor systemIndigoColor], tc);
        out_colors->purple = bk_pack_uicolor([UIColor systemPurpleColor], tc);
        out_colors->pink = bk_pack_uicolor([UIColor systemPinkColor], tc);
        out_colors->brown = bk_pack_uicolor([UIColor systemBrownColor], tc);
        out_colors->gray = bk_pack_uicolor([UIColor systemGrayColor], tc);
        out_colors->gray2 = bk_pack_uicolor([UIColor systemGray2Color], tc);
        out_colors->gray3 = bk_pack_uicolor([UIColor systemGray3Color], tc);
        out_colors->gray4 = bk_pack_uicolor([UIColor systemGray4Color], tc);
        out_colors->gray5 = bk_pack_uicolor([UIColor systemGray5Color], tc);
        out_colors->gray6 = bk_pack_uicolor([UIColor systemGray6Color], tc);
        out_colors->label = bk_pack_uicolor([UIColor labelColor], tc);
        out_colors->secondary_label = bk_pack_uicolor([UIColor secondaryLabelColor], tc);
        out_colors->tertiary_label = bk_pack_uicolor([UIColor tertiaryLabelColor], tc);
        out_colors->bg = bk_pack_uicolor([UIColor systemBackgroundColor], tc);
        out_colors->secondary_bg = bk_pack_uicolor([UIColor secondarySystemBackgroundColor], tc);
        out_colors->grouped_bg = bk_pack_uicolor(groupedPageBg, nil);
        out_colors->secondary_grouped_bg = bk_pack_uicolor(groupedCardBg, nil);
        out_colors->separator = bk_pack_uicolor([UIColor separatorColor], tc);
        UIColor *tintCol = (activeCanvas && activeCanvas.tintColor) ? activeCanvas.tintColor : [UIColor systemBlueColor];
        out_colors->selected_content_bg = bk_pack_uicolor(tintCol, tc);
        out_colors->unemphasized_selected_bg = bk_pack_uicolor([UIColor systemFillColor], tc);
        out_colors->alternating_row_bg = bk_pack_uicolor([UIColor secondarySystemBackgroundColor], tc);
        out_colors->selected_control_text = out_colors->label;
        out_colors->alternate_selected_control_text = 0xFFFFFFFFu;
        out_colors->quinary_label = bk_pack_uicolor([UIColor tertiarySystemFillColor], tc);
    }
}


uint32_t bk_mac_popover_sync(uint64_t handle, uint32_t popover_id, uint32_t open,
                             float anchor_x, float anchor_y, float anchor_w, float anchor_h,
                             float content_w, float content_h,
                             uint32_t preferred_edge, uint32_t flags,
                             BkSurfaceInfo *out_info) {
    (void)handle; (void)popover_id; (void)open;
    (void)anchor_x; (void)anchor_y; (void)anchor_w; (void)anchor_h;
    (void)content_w; (void)content_h; (void)preferred_edge; (void)flags;
    if (out_info) memset(out_info, 0, sizeof(BkSurfaceInfo));
    return 0u;
}

uint32_t bk_mac_sheet_sync(uint64_t handle, uint32_t sheet_id, uint32_t open, float form_h,
                           const uint8_t *title, size_t title_len,
                           const uint8_t *confirm, size_t confirm_len, uint32_t flags,
                           BkSurfaceInfo *out_info) {
    (void)handle; (void)sheet_id; (void)open; (void)form_h;
    (void)title; (void)title_len; (void)confirm; (void)confirm_len; (void)flags;
    if (out_info) memset(out_info, 0, sizeof(BkSurfaceInfo));
    return 0u;
}

void bk_mac_toolbar_sync(uint64_t handle,
                         const BkMacToolbarConfig *cfg,
                         const BkMacToolbarItem *items, size_t item_count,
                         const BkContextMenuItem *menu_items, size_t menu_item_count,
                         const uint8_t *strings, size_t strings_len) {
    (void)handle; (void)cfg; (void)items; (void)item_count;
    (void)menu_items; (void)menu_item_count; (void)strings; (void)strings_len;
}

void bk_mac_toolbar_layout(uint64_t handle, BkMacToolbarLayout *out_layout) {
    (void)handle;
    if (out_layout) memset(out_layout, 0, sizeof(BkMacToolbarLayout));
}

uint32_t bk_mac_toolbar_poll_item(uint64_t handle, uint32_t item_id, double *out_value) {
    (void)handle; (void)item_id;
    if (out_value) *out_value = 0.0;
    return 0u;
}

uint32_t bk_mac_toolbar_poll_search(uint64_t handle, uint32_t item_id,
                                    uint32_t *out_flags, uint8_t *out_buf, size_t cap) {
    (void)handle; (void)item_id; (void)out_buf; (void)cap;
    if (out_flags) *out_flags = 0u;
    return 0u;
}

void bk_mac_toolbar_set_search_focus(uint64_t handle, uint32_t item_id, uint32_t focused) {
    (void)handle; (void)item_id; (void)focused;
}

void bk_mac_split_sync(uint64_t handle, const BkMacSplitConfig *cfg,
                       const uint8_t *strings, size_t strings_len) {
    (void)handle; (void)cfg; (void)strings; (void)strings_len;
}

void bk_mac_split_layout(uint64_t handle, BkMacSplitLayout *out_layout) {
    (void)handle;
    if (out_layout) memset(out_layout, 0, sizeof(BkMacSplitLayout));
}

void bk_mac_sidebar_sync(uint64_t handle,
                         const BkMacSidebarConfig *cfg,
                         const BkMacSidebarItem *items, size_t item_count,
                         const BkContextMenuItem *menu_items, size_t menu_item_count,
                         const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!cfg || !slot || !slot->canvas || slot->is_headless) return;
    BKIOSHostedBarsManager *bars = slot->canvas.hostedBars;
    UIViewController *root = bars.rootVC;
    BOOL on = (cfg->flags & BK_MSBL_ENABLED) != 0u && bars.tabController;
    BKIOSSidebarVC *side = (BKIOSSidebarVC *)bars.sidebar;
    if (!root || (!on && !side)) return;
    if (!side) {
        side = [BKIOSSidebarVC new];
        side.canvas = slot->canvas;
        bars.sidebar = side;
        [root addChildViewController:side];
        [root.view addSubview:side.view];
        [side didMoveToParentViewController:root];
        side.view.hidden = YES;
    }
    BkMacSidebarConfig off = {0};
    [side syncConfig:on ? cfg : &off items:items count:on ? item_count : 0u menu:menu_items menuCount:on ? menu_item_count : 0u strings:strings length:on ? strings_len : 0u];
    BOOL rtl = root.view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat width = on ? BKSidebarWidth + (rtl ? root.view.safeAreaInsets.right : root.view.safeAreaInsets.left) : 0.0;
    CGRect r = CGRectMake(rtl ? root.view.bounds.size.width - width : 0.0, 0.0, width, root.view.bounds.size.height);
    if (on && !CGRectEqualToRect(side.view.frame, r)) side.view.frame = r;
    side.view.autoresizingMask = UIViewAutoresizingFlexibleHeight | (rtl ? UIViewAutoresizingFlexibleLeftMargin : UIViewAutoresizingFlexibleRightMargin);
    if (bars.sidebarWidth != width) {
        bars.sidebarWidth = width;
        if (bars.tabController.parentViewController == root) [bars attachChildVC:bars.tabController toParent:root];
    }
}

void bk_mac_sidebar_poll(uint64_t handle, BkMacSidebarPoll *out_poll) {
    if (!out_poll) return;
    memset(out_poll, 0, sizeof(BkMacSidebarPoll));
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas && !slot->is_headless) [(BKIOSSidebarVC *)slot->canvas.hostedBars.sidebar poll:out_poll];
}

void bk_mac_page_keys(uint64_t handle, uint32_t scroll_id) { (void)handle; (void)scroll_id; }
void bk_mac_keys_move(uint64_t handle, uint32_t to) { (void)handle; (void)to; }
void bk_mac_split_toggle_sidebar(uint64_t handle) { (void)handle; }
void bk_mac_split_toggle_inspector(uint64_t handle) { (void)handle; }
void bk_mac_split_set_open(uint64_t handle, int32_t sidebar_open, int32_t inspector_open, uint32_t animated) {
    (void)handle; (void)sidebar_open; (void)inspector_open; (void)animated;
}

void bk_native_swipe_rows_sync(uint64_t handle,
                               const BkNativeSwipeRow *rows, size_t row_count,
                               const BkNativeSwipeAction *actions, size_t action_count,
                               const uint8_t *strings, size_t strings_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    [cv syncNativeSwipeRows:rows count:row_count actions:actions actionCount:action_count strings:strings stringsLen:strings_len];
}

uint32_t bk_native_swipe_poll(uint64_t handle, uint32_t row_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return 0u;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    return [cv pollNativeSwipeAction:row_id];
}

uint32_t bk_native_swipe_is_held(uint64_t handle, uint32_t row_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return 0u;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    return [cv isNativeSwipeRowHeld:row_id] ? 1u : 0u;
}

void bk_native_reorder_sync(uint64_t handle, const BkNativeReorderRow *rows, size_t count) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless) return;
    BKIOSCanvasView *cv = [slot->canvas activeSurfaceCanvas];
    [cv syncNativeReorderRows:rows count:count];
}

uint32_t bk_mac_begin_row_reorder_drag(uint64_t handle, uint32_t col_id_hash, uint32_t from_index, uint32_t lifted_count,
                                       const BkReorderArea *area, size_t area_count,
                                       const BkReorderDragRow *rows, size_t row_count,
                                       const BkFrameHeader *hdr,
                                       const BkUIInstance *ui, size_t ui_count,
                                       const BkCardInstance *cards, size_t card_count,
                                       const BkGlyphInstance *glyphs, size_t glyph_count) {
    (void)handle; (void)col_id_hash; (void)from_index; (void)lifted_count; (void)area; (void)area_count; (void)rows; (void)row_count;
    (void)hdr; (void)ui; (void)ui_count; (void)cards; (void)card_count; (void)glyphs; (void)glyph_count;
    return 0u;
}

void bk_mac_track_row_reorder_drag(uint64_t handle, const BkReorderArea *area, size_t area_count) {
    (void)handle; (void)area; (void)area_count;
}

void bk_mac_set_reorder_edges(uint64_t handle, uint32_t first, const double *edges, size_t count) {
    (void)handle; (void)first; (void)edges; (void)count;
}

void bk_host_push_media_event(uint64_t handle, uint32_t cmd, float value) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_MEDIA_COMMAND;
    ev.a = cmd;
    ev.x = value;
    ev.d = (uint32_t)slot->handle;
    bk_slot_push_event(slot, ev);
    [slot->canvas requestDisplayLinkWake:YES];
    [slot->canvas runBackgroundTick];
}

void bk_ios_drag_sync(uint64_t handle, const BkIOSDragRegion *regions, size_t count, const uint8_t *strings, size_t len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    BKIOSDragDropCoordinator *drag = bk_drag(slot->canvas.activeSurfaceCanvas);
    if (!count && !drag.regions.length) return;
    drag.regions = [NSData dataWithBytes:regions length:count * sizeof(*regions)];
    drag.strings = [NSData dataWithBytes:strings length:len];
}
