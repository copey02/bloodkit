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

static char noticeKey;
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

@interface BKNotice : UIStackView
@property (nonatomic, strong) BKNoticeRoom *room;
@property (nonatomic, strong) NSLayoutConstraint *messageLine;
@property (nonatomic, strong) NSLayoutConstraint *barLimit;
@property (nonatomic, strong) NSLayoutConstraint *keyboardLimit;
#else
@interface BKNotice : NSStackView
@property (nonatomic, strong) NSLayoutConstraint *horizontal;
@property (nonatomic, strong) NSLayoutConstraint *bottom;
@property (nonatomic, strong) NSLayoutConstraint *columnWidth;
#endif
@property uint64_t handle;
@property uint32_t requestID;
@end

@implementation BKNotice
#if TARGET_OS_IPHONE
// Side by side, the largest text sizes would break a short message inside its words, and a long action would leave no
// room for the message at any size.
- (void)arrange {
    UILabel *label = self.arrangedSubviews.firstObject;
    UIButton *button = self.arrangedSubviews.lastObject;
    // The label and the button can still have the font of the old text size.
    UIFont *font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody compatibleWithTraitCollection:self.traitCollection];
    self.messageLine.constant = ceil(font.lineHeight);
    BOOL stacked = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    CGFloat room = CGRectGetWidth(self.room.bounds) - 32 - 12; // the margins and the gap of a row
    if (!stacked && room > 0) {
        // The message gets its own width, or half of the row if it is longer.
        NSDictionary *attributes = @{NSFontAttributeName: font};
        CGFloat message = ceil([label.text sizeWithAttributes:attributes].width);
        CGFloat action = MAX(44, ceil([button.currentTitle sizeWithAttributes:attributes].width));
        stacked = action + MIN(message, room / 2) > room;
    }
    self.axis = stacked ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    self.alignment = stacked ? UIStackViewAlignmentFill : UIStackViewAlignmentCenter;
    self.spacing = stacked ? 4 : 12;
    self.layoutMargins = UIEdgeInsetsMake(stacked ? 12 : 4, 16, 4, 16);
    label.textAlignment = stacked ? NSTextAlignmentCenter : NSTextAlignmentNatural;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.borderColor = [UIColor.separatorColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) return;
    // Its sheet closed, or a cover took the place of the page. Wait until UIKit is done with the view hierarchy.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.window) bk_notice_sync(bk_slot_get(self.handle));
    });
}
#else
- (void)refreshColors {
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        self.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
        self.layer.borderColor = NSColor.separatorColor.CGColor;
    }];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self refreshColors];
}
#endif
- (void)finish:(BOOL)accepted {
    BkWindowSlot *slot = bk_slot_get(self.handle);
    if (!slot || objc_getAssociatedObject(slot->window, &noticeKey) != self) return;
    objc_setAssociatedObject(slot->window, &noticeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#if !TARGET_OS_IPHONE
    slot->canvas.noticeView = nil;
#endif
    [self removeFromSuperview];
    if (self.requestID & BK_NOTICE_UNDO) {
        // The step's own message arrives through BK_EV_UNDO, as it does for Cmd-Z.
        if (accepted) bk_undo_perform(self.handle);
        [slot->canvas requestDisplayLinkWake:YES];
        return;
    }
    bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_ALERT_RESULT, .a = accepted, .b = self.requestID,
                                     .d = (uint32_t)self.handle});
    [slot->canvas requestDisplayLinkWake:YES];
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
static NSLayoutConstraint *bk_notice_limit(BKNotice *notice, NSLayoutConstraint *old, NSLayoutYAxisAnchor *limit) {
    if (old.active && [old.secondAnchor isEqual:limit]) return old;
    old.active = NO;
    NSLayoutConstraint *new = limit ? [notice.bottomAnchor constraintLessThanOrEqualToAnchor:limit constant:-16] : nil;
    new.active = YES;
    return new;
}

static void bk_notice_sync(BkWindowSlot *slot) {
    BKNotice *notice = slot && slot->window ? objc_getAssociatedObject(slot->window, &noticeKey) : nil;
    if (!notice) return;
    UIView *host = bk_notice_host(slot);
    if (notice.superview != host) {
        // Moving a view drops its constraints to the old place.
        [host addSubview:notice];
        UILayoutGuide *safe = host.safeAreaLayoutGuide;
        // Without a keyboard, its guide ends at the safe area. A window's own guide puts the notice off the screen.
        NSLayoutYAxisAnchor *end = host == slot->window ? safe.bottomAnchor : host.keyboardLayoutGuide.topAnchor;
        NSLayoutConstraint *bottom = [notice.bottomAnchor constraintEqualToAnchor:end constant:-16];
        bottom.priority = UILayoutPriorityDefaultHigh;
        // A message too long for the screen is cut off at its end.
        NSLayoutConstraint *top = [notice.topAnchor constraintGreaterThanOrEqualToAnchor:safe.topAnchor constant:8];
        top.priority = UILayoutPriorityRequired - 1;
        NSLayoutConstraint *room = [notice.room.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-24];
        room.priority = UILayoutPriorityRequired - 1; // up to 520
        [NSLayoutConstraint activateConstraints:@[
            [notice.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
            bottom,
            top,
            room,
            [notice.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-24]
        ]];
    }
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
    notice.barLimit = bk_notice_limit(notice, notice.barLimit, limit);
    // UIKit takes the root view out of the window under a full-screen cover, also while that closes. A limit to it would
    // then raise an exception. The sync after the cover has closed brings it back.
    UIView *root = slot->window.rootViewController.viewIfLoaded;
    BOOL onRoot = host == slot->window && root.window == host;
    notice.keyboardLimit = bk_notice_limit(notice, notice.keyboardLimit, onRoot ? root.keyboardLayoutGuide.topAnchor : nil);
}
#else
// The canvas survives split installation. Its flipped coordinates put the bar's top at minY.
static void bk_notice_layout(BKCanvasView *canvas) {
    BKNotice *notice = (BKNotice *)canvas.noticeView;
    NSView *bar = [canvas viewOverPage];
    BOOL hasBar = [bar isKindOfClass:BKMacAccessoryBarView.class];
    BkMacSplitLayout panes = {0};
    if (!bar) [canvas.splitManager getLayout:&panes];
    CGFloat width = panes.content_w > 0 ? panes.content_w : NSWidth(canvas.bounds);
    CGFloat center = hasBar ? NSMidX(bar.frame) : panes.content_x + width / 2;
    notice.horizontal.constant = center - NSMidX(canvas.bounds);
    notice.columnWidth.constant = MIN(520, hasBar ? NSWidth(bar.frame) : MAX(0, width - 24));
    notice.bottom.constant = -16 - (hasBar ? NSMaxY(canvas.bounds) - NSMinY(bar.frame) : 0);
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
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window) return;
    BKNotice *notice = objc_getAssociatedObject(slot->window, &noticeKey);
    if (notice.requestID & BK_NOTICE_UNDO) [notice finish:NO];
}

uint32_t bk_notice_show(uint64_t handle, uint32_t request_id, const uint8_t *message, size_t message_len,
                        const uint8_t *action, size_t action_len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || slot->is_headless || !slot->window || !message_len || !action_len) return 0;
    NSString *text = [[NSString alloc] initWithBytes:message length:message_len encoding:NSUTF8StringEncoding];
    NSString *title = [[NSString alloc] initWithBytes:action length:action_len encoding:NSUTF8StringEncoding];
    if (!text || !title) return 0;
    BOOL undoes = (request_id & BK_NOTICE_UNDO) != 0;
    if (undoes && !slot->undo_mgr.canUndo) return 0;
    BKNotice *previous = objc_getAssociatedObject(slot->window, &noticeKey);
    [previous finish:NO];
    BKNotice *notice = [BKNotice new];
    notice.handle = handle;
    notice.requestID = request_id;
    if (undoes) {
        for (NSNotificationName moved in @[NSUndoManagerDidUndoChangeNotification, NSUndoManagerDidRedoChangeNotification]) {
            [NSNotificationCenter.defaultCenter addObserver:notice selector:@selector(undoStackMoved:) name:moved
                                                     object:slot->undo_mgr];
        }
    }
    notice.translatesAutoresizingMaskIntoConstraints = NO;
    NSString *announcement = [NSString stringWithFormat:@"%@. %@", text, title];
#if TARGET_OS_IPHONE
    BOOL voiceOver = UIAccessibilityIsVoiceOverRunning();
    notice.layer.borderWidth = 1;
    notice.layer.shadowOpacity = 0.18;
    notice.layer.shadowRadius = 6;
    notice.layer.shadowOffset = CGSizeMake(0, 2);
    notice.backgroundColor = UIColor.secondarySystemBackgroundColor;
    notice.layer.cornerRadius = 14;
    notice.layoutMarginsRelativeArrangement = YES;
    UILabel *label = [UILabel new];
    label.text = text;
    label.numberOfLines = 0;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    label.adjustsFontForContentSizeCategory = YES;
    // Without room for both texts, the message gets shorter first, down to one line, and then the action.
    [label setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh - 2 forAxis:UILayoutConstraintAxisVertical];
    notice.messageLine = [label.heightAnchor constraintGreaterThanOrEqualToConstant:0];
    notice.messageLine.priority = UILayoutPriorityRequired - 2;
    notice.messageLine.active = YES;
    BKNoticeButton *button = [BKNoticeButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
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
#else
    BKCanvasView *parent = slot->canvas;
    BOOL voiceOver = NSWorkspace.sharedWorkspace.isVoiceOverEnabled;
    notice.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    notice.spacing = 12;
    notice.alignment = NSLayoutAttributeCenterY;
    notice.edgeInsets = NSEdgeInsetsMake(10, 16, 10, 16);
    notice.wantsLayer = YES;
    notice.layer.cornerRadius = 12;
    notice.layer.zPosition = BK_Z_NOTICE;
    notice.layer.borderWidth = 1;
    notice.layer.shadowOpacity = 0.18;
    notice.layer.shadowRadius = 6;
    notice.layer.shadowOffset = CGSizeMake(0, -2);
    notice.layer.masksToBounds = NO;
    NSTextField *label = [NSTextField wrappingLabelWithString:text];
    NSButton *button = [NSButton buttonWithTitle:title target:notice action:@selector(activateNotice:)];
    [button setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
#endif
    [notice addArrangedSubview:label];
    [notice addArrangedSubview:button];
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
    [notice arrange];
    [notice registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withAction:@selector(arrange)];
#else
    [parent addSubview:notice];
    [notice refreshColors];
    parent.noticeView = notice;
    notice.horizontal = [notice.centerXAnchor constraintEqualToAnchor:parent.centerXAnchor];
    notice.bottom = [notice.bottomAnchor constraintEqualToAnchor:parent.safeAreaLayoutGuide.bottomAnchor];
    notice.columnWidth = [notice.widthAnchor constraintLessThanOrEqualToConstant:520];
    bk_notice_layout(parent);
    [NSLayoutConstraint activateConstraints:@[notice.horizontal, notice.bottom, notice.columnWidth]];
#endif
    objc_setAssociatedObject(slot->window, &noticeKey, notice, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#if TARGET_OS_IPHONE
    bk_notice_sync(slot);
#endif
    bk_announce_text(slot, announcement, YES);
    __weak BKNotice *weakNotice = notice;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (voiceOver ? 15 : 5) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [weakNotice finish:NO];
    });
    return 1;
}

uint32_t bk_notice_show_ex(uint64_t handle, uint32_t request_id, const uint8_t *message, size_t message_len,
                           const uint8_t *action, size_t action_len, const uint8_t *key, size_t key_len,
                           const uint8_t *symbol, size_t symbol_len, float duration_s, uint32_t flags) {
    (void)key; (void)key_len; (void)symbol; (void)symbol_len; (void)duration_s; (void)flags;
    return bk_notice_show(handle, request_id, message, message_len, action, action_len);
}

void bk_notice_dismiss(uint64_t handle, const uint8_t *key, size_t key_len) {
    (void)handle; (void)key; (void)key_len;
}

void bk_notice_set_clearance(uint64_t handle, float bottom_pt) {
    (void)handle; (void)bottom_pt;
}
