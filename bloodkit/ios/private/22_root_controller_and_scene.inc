
// ----------------------------------------------------------------------------
// BKIOSViewController (Edge-to-Edge Canvas + Status Bar + Scroll-to-Top Sentinel)
// ----------------------------------------------------------------------------

// Compile-time selector typing for frameworks loaded lazily via dlopen() + NSClassFromString()
// (SafariServices and PhotosUI pull in SwiftUI/WebKit at dyld time if linked eagerly).
@protocol BKSafariVCProto <NSObject>
- (instancetype)initWithURL:(NSURL *)url;
@property (nonatomic, weak) id delegate;
@end

@protocol BKPHPickerFilterProto <NSObject>
+ (id)imagesFilter;
@end

@protocol BKPHPickerConfigProto <NSObject>
@property (nonatomic, assign) NSInteger selectionLimit;
@property (nonatomic, copy) id filter;
@end

@protocol BKPHPickerVCProto <NSObject>
- (instancetype)initWithConfiguration:(id)configuration;
@property (nonatomic, weak) id delegate;
@end

@protocol BKPHPickerResultProto <NSObject>
@property (nonatomic, readonly) NSItemProvider *itemProvider;
@end

static Class bk_lazy_safari_vc_class(void) {
    static Class cls = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        (void)dlopen("/System/Library/Frameworks/SafariServices.framework/SafariServices", RTLD_LAZY);
        cls = NSClassFromString(@"SFSafariViewController");
    });
    return cls;
}

static void bk_lazy_photos_ui_load(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        (void)dlopen("/System/Library/Frameworks/PhotosUI.framework/PhotosUI", RTLD_LAZY);
    });
}

@interface BKIOSViewController : UIViewController <UIScrollViewDelegate, UIColorPickerViewControllerDelegate, UIDocumentPickerDelegate>
@property (nonatomic, assign) uint64_t bkHandle;
@property (nonatomic, strong) BKIOSCanvasView *canvasView;
@property (nonatomic, strong) UIScrollView *scrollToTopSentinel;
@property (nonatomic, weak) UIWindow *watchedWindow;
@end

@implementation BKIOSViewController
- (UIEditingInteractionConfiguration)editingInteractionConfiguration {
    return UIEditingInteractionConfigurationDefault;
}


- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    // 1pt invisible UIScrollView sentinel to capture native iOS status-bar scroll-to-top taps
    _scrollToTopSentinel = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 0, 1, 1)];
    _scrollToTopSentinel.contentSize = CGSizeMake(1, 120);
    _scrollToTopSentinel.contentOffset = CGPointMake(0, 20);
    _scrollToTopSentinel.scrollsToTop = YES;
    _scrollToTopSentinel.delegate = self;
    _scrollToTopSentinel.userInteractionEnabled = NO;
    _scrollToTopSentinel.isAccessibilityElement = NO;
    [self.view addSubview:_scrollToTopSentinel];

    BkWindowSlot *slot = bk_slot_alloc();
    if (slot) {
        self.bkHandle = slot->handle;
        slot->style_mode = BK_WIN_STANDARD;
        slot->behind_window_mode = BK_BACKDROP_OPAQUE;
        _canvasView = [[BKIOSCanvasView alloc] initWithFrame:self.view.bounds handle:slot->handle];
        _canvasView.bkRootViewController = self;
        _canvasView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.view addSubview:_canvasView];

        slot->canvas = _canvasView;
        slot->metal = bk_metal_create(_canvasView.metalLayer, NO);
    }
    [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class, UITraitAccessibilityContrast.class]
                      withHandler:^(__kindof id<UITraitEnvironment> env, UITraitCollection *previous) {
        (void)previous;
        [((BKIOSViewController *)env).canvasView bkSystemAppearanceChanged];
    }];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot && self.view.window) {
        slot->window = self.view.window;
        if (slot->pending_appearance == 1) {
            slot->window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        } else if (slot->pending_appearance == 2) {
            slot->window.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
        }
        [self watchWindowUnderCover:self.view.window];
    }
}

/// While a full-screen cover hides the root, the window still hears about
/// changes in appearance and geometry, including a change of size class alone.
- (void)watchWindowUnderCover:(UIWindow *)window {
    if (window == _watchedWindow) return;
    _watchedWindow = window;
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UITrait> *layoutTraits = [@[UITraitHorizontalSizeClass.class, UITraitVerticalSizeClass.class,
                                              UITraitDisplayScale.class] mutableCopy];
    if (@available(iOS 27.1, *)) {
        [layoutTraits addObjectsFromArray:[UITraitCollection systemTraitsAffectingVerticalBarEdge]];
    }
    [window registerForTraitChanges:layoutTraits
                        withHandler:^(__kindof id<UITraitEnvironment> env, UITraitCollection *previous) {
        (void)previous;
        BKIOSCanvasView *canvas = weakSelf.canvasView;
        if (!canvas || canvas.window || env != weakSelf.watchedWindow) return;
        [canvas updateDrawableMetrics];
        [canvas checkLayoutRegionsChanged:YES];
    }];
    [window registerForTraitChanges:@[UITraitUserInterfaceStyle.class, UITraitAccessibilityContrast.class]
                        withHandler:^(__kindof id<UITraitEnvironment> env, UITraitCollection *previous) {
        (void)previous;
        BKIOSCanvasView *canvas = weakSelf.canvasView;
        BkWindowSlot *slot = canvas && !canvas.window ? bk_slot_get(weakSelf.bkHandle) : NULL;
        if (!slot) return;
        BkEvent ev = {0};
        ev.kind = BK_EV_APPEARANCE_CHANGED;
        ev.b = (env.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark) ? 1u : 0u;
        bk_slot_push_event(slot, ev);
        [canvas requestDisplayLinkWake:YES];
    }];
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    if (coordinator.animated) [_canvasView beginLiveResize];
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    __weak typeof(self) weakSelf = self;
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        (void)ctx;
        BKIOSViewController *s = weakSelf;
        if (!s || !s.canvasView) return;
        [s.view layoutIfNeeded];
        [s.canvasView syncRenderForTransition];
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        (void)ctx;
        BKIOSViewController *s = weakSelf;
        if (s && s.canvasView) {
            [s setNeedsStatusBarAppearanceUpdate];
            [s.canvasView endLiveResize];
            [s.canvasView updateDrawableMetrics];
            [s.canvasView requestDisplayLinkWake:YES];
        }
    }];
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}
- (UIView *)inputView { return bk_no_keyboard(); }
- (void)buildMenuWithBuilder:(id<UIMenuBuilder>)builder {
    [super buildMenuWithBuilder:builder];
    bk_ios_r2_install_menu(builder);
}
- (BKIOSCanvasView *)bkCommandCanvas {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    return slot ? slot->canvas.activeSurfaceCanvas : nil;
}
- (BOOL)canPerformAction:(SEL)action withSender:(id)sender {
    return bk_edit_selector(action) ? [self.bkCommandCanvas canPerformAction:action withSender:sender] :
        [super canPerformAction:action withSender:sender];
}
- (void)validateCommand:(UICommand *)command {
    if (bk_edit_selector(command.action)) [self.bkCommandCanvas validateCommand:command];
    else [super validateCommand:command];
}
- (void)cut:(id)sender { [self.bkCommandCanvas cut:sender]; }
- (void)copy:(id)sender { [self.bkCommandCanvas copy:sender]; }
- (void)paste:(id)sender { [self.bkCommandCanvas paste:sender]; }
- (void)selectAll:(id)sender { [self.bkCommandCanvas selectAll:sender]; }
- (void)delete:(id)sender { [self.bkCommandCanvas delete:sender]; }
- (void)bkUndoAction:(id)sender { [self.bkCommandCanvas bkUndoAction:sender]; }
- (void)bkRedoAction:(id)sender { [self.bkCommandCanvas bkRedoAction:sender]; }
- (void)bkPerformMenuFind:(id)sender { [self.bkCommandCanvas bkPerformMenuFind:sender]; }
- (void)bkInvokeCommand:(id)sender { [self.bkCommandCanvas bkInvokeCommand:sender]; }

- (NSUndoManager *)undoManager {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    return slot ? slot->undo_mgr : [super undoManager];
}

- (UIViewController *)childViewControllerForStatusBarStyle {
    // Always let BKIOSViewController.preferredStatusBarStyle govern (prevents unfold/rotation resetting to dark text!)
    return nil;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return UIStatusBarStyleDefault;
    uint32_t eff = (slot->status_bar_style != 0u) ? slot->status_bar_style : slot->inferred_status_bar_style;
    if (eff == 1u) return UIStatusBarStyleLightContent;
    if (eff == 2u) return UIStatusBarStyleDarkContent;
    return UIStatusBarStyleDefault;
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    [_canvasView handleMemoryPressure];
}

- (BOOL)scrollViewShouldScrollToTop:(UIScrollView *)scrollView {
    (void)scrollView;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (slot) {
        BkEvent ev = {0};
        ev.kind = BK_EV_STATUS_BAR_TAP;
        bk_slot_push_event(slot, ev);
        [_canvasView requestDisplayLinkWake:YES];
    }
    return NO;
}

- (void)colorPickerViewController:(UIColorPickerViewController *)vc didSelectColor:(UIColor *)color continuously:(BOOL)continuously {
    (void)vc; (void)continuously;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    CGFloat r = 0, g = 0, b = 0, a = 1;
    [color getRed:&r green:&g blue:&b alpha:&a];
    BkEvent ev = {0};
    ev.kind = BK_EV_COLOR_CHANGED;
    ev.x = (float)r;
    ev.y = (float)g;
    ev.dx = (float)b;
    ev.dy = (float)a;
    bk_slot_push_event(slot, ev);
    [_canvasView requestDisplayLinkWake:YES];
}

- (void)safariViewControllerDidFinish:(UIViewController *)controller {
    (void)controller;
    [_canvasView requestDisplayLinkWake:YES];
}

static void bk_answer_panel(BkWindowSlot *slot, uint32_t request_id, NSArray<NSString *> *paths);

static void bk_finish_photo_pick(uint64_t handle, uint32_t request_id, NSURL *file) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || (request_id && slot->active_photo_req_id != request_id)) {
        if (file) [NSFileManager.defaultManager removeItemAtURL:file error:NULL];
        return;
    }
    if (request_id) {
        NSString *path = file.path;
        slot->queued_photo_path = path;
        bk_answer_panel(slot, request_id, path ? @[path] : @[]);
    } else if (file) {
        NSData *utf8 = [file.path dataUsingEncoding:NSUTF8StringEncoding];
        BkEvent ev = {0};
        ev.kind = BK_EV_FILE_DROP;
        ev.text_off = bk_slot_push_text(slot, (const uint8_t *)utf8.bytes, (uint32_t)utf8.length, &ev.text_len);
        bk_slot_push_event(slot, ev);
        [slot->canvas requestDisplayLinkWake:YES];
    }
}

- (void)picker:(UIViewController *)picker didFinishPicking:(NSArray *)results {
    uint64_t h = self.bkHandle;
    uint32_t request_id = [objc_getAssociatedObject(picker, _cmd) unsignedIntValue];
    [picker dismissViewControllerAnimated:YES completion:nil];
    id<BKPHPickerResultProto> res = results.firstObject;
    if (![res.itemProvider hasItemConformingToTypeIdentifier:UTTypeImage.identifier]) {
        bk_finish_photo_pick(h, request_id, nil);
        return;
    }
    [res.itemProvider loadFileRepresentationForTypeIdentifier:UTTypeImage.identifier
                                            completionHandler:^(NSURL *url, NSError *err) {
        // The provider's URL is valid only until this callback returns.
        NSURL *copy = nil;
        if (url && !err) {
            NSString *ext = url.pathExtension.length ? url.pathExtension : @"png";
            NSString *name = [NSString stringWithFormat:@"bk_picked_%@.%@", NSUUID.UUID.UUIDString, ext];
            NSURL *dst = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:name];
            if ([NSFileManager.defaultManager copyItemAtURL:url toURL:dst error:NULL]) {
                copy = dst;
            } else {
                [NSFileManager.defaultManager removeItemAtURL:dst error:NULL];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ bk_finish_photo_pick(h, request_id, copy); });
    }];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    if (urls.count == 0) return;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    for (NSURL *url in urls) {
        NSString *p = url.path;
        if (!p || p.length == 0) continue;
        NSData *utf8 = [p dataUsingEncoding:NSUTF8StringEncoding];
        BkEvent ev = {0};
        ev.kind = BK_EV_FILE_DROP;
        ev.text_off = bk_slot_push_text(slot, (const uint8_t *)utf8.bytes, (uint32_t)utf8.length, &ev.text_len);
        bk_slot_push_event(slot, ev);
    }
    [_canvasView requestDisplayLinkWake:YES];
}

static BOOL bk_wants_landscape_launch(void) {
    NSArray<NSString *> *args = [NSProcessInfo processInfo].arguments;
    for (NSUInteger i = 0; i + 1 < args.count; i++) {
        if ([args[i] isEqualToString:@"-bk-orientation"] && [args[i + 1] isEqualToString:@"landscape"]) {
            return YES;
        }
    }
    return NO;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    if (bk_wants_landscape_launch()) {
        return UIInterfaceOrientationMaskLandscapeRight;
    }
    if ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad) {
        return UIInterfaceOrientationMaskAll;
    }
    return UIInterfaceOrientationMaskAllButUpsideDown;
}

@end

// ----------------------------------------------------------------------------
// UIWindowSceneDelegate + UIApplicationDelegate
// ----------------------------------------------------------------------------

@interface BKIOSSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

static void bk_ios_track_scoped_url(uint64_t handle, NSURL *url);
static void bk_ios_install_notifications(void);
static void bk_ios_flush_notifications(BkWindowSlot *slot, UNNotificationResponse *response);

static NSURL *bk_inbound_url(id value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSURL *url = [NSURL URLWithString:value];
    return url.scheme.length && !url.isFileURL ? url : nil;
}

static BOOL bk_deliver_url(BkWindowSlot *slot, NSURL *url) {
    if (!slot || !url.absoluteString.length) return NO;
    if (url.isFileURL) bk_ios_track_scoped_url(slot->handle, url);
    bk_slot_push_open_url(slot, url.absoluteString);
    return YES;
}

@implementation BKIOSSceneDelegate
- (BkWindowSlot *)bkTarget {
    UIViewController *root = self.window.rootViewController;
    return bk_slot_get([root isKindOfClass:BKIOSViewController.class] ? ((BKIOSViewController *)root).bkHandle : g_primary_handle);
}

- (void)bkDeliverURLContexts:(NSSet<UIOpenURLContext *> *)contexts {
    BkWindowSlot *slot = [self bkTarget];
    for (UIOpenURLContext *ctx in contexts) bk_deliver_url(slot, ctx.URL);
}

- (void)scene:(UIScene *)scene continueUserActivity:(NSUserActivity *)activity {
    NSURL *url = bk_inbound_url(activity.userInfo[@"url"]) ?:
                 bk_inbound_url(activity.userInfo[@"kCSSearchableItemActivityIdentifier"]) ?: activity.webpageURL;
    bk_deliver_url([self bkTarget], url);
}

- (void)windowScene:(UIWindowScene *)scene performActionForShortcutItem:(UIApplicationShortcutItem *)item
  completionHandler:(void (^)(BOOL))completion {
    completion(bk_deliver_url([self bkTarget], bk_inbound_url(item.userInfo[@"url"]) ?: bk_inbound_url(item.type)));
}

- (void)windowScene:(UIWindowScene *)scene didUpdateEffectiveGeometry:(UIWindowSceneGeometry *)previous API_AVAILABLE(ios(26.0)) {
    BkWindowSlot *slot = [self bkTarget];
    if (!slot) return;
    [slot->canvas updatePowerPolicy];
    [slot->canvas checkLayoutRegionsChanged:YES];
    [slot->canvas setNeedsLayout];
    [slot->canvas requestDisplayLinkWake:YES];
}

- (void)sceneDidEnterBackground:(UIScene *)scene {
    BkWindowSlot *slot = [self bkTarget];
    if (slot) [slot->canvas onAppDidEnterBackground:nil];
}

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)opts {
    (void)session;
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    [UIApplication sharedApplication].applicationSupportsShakeToEdit = YES;
    UIWindowScene *ws = (UIWindowScene *)scene;
    if (bk_wants_landscape_launch()) {
        UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscapeRight];
        [ws requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError *err) { (void)err; }];
    }
    self.window = [[UIWindow alloc] initWithWindowScene:ws];
    self.window.backgroundColor = [UIColor systemBackgroundColor];
    BKIOSViewController *rootVC = [[BKIOSViewController alloc] init];
    self.window.rootViewController = rootVC;
    [self.window makeKeyAndVisible];
    if (opts.URLContexts.count > 0) {
        [self bkDeliverURLContexts:opts.URLContexts];
    }
    for (NSUserActivity *activity in opts.userActivities) [self scene:scene continueUserActivity:activity];
    if (opts.shortcutItem) [self windowScene:ws performActionForShortcutItem:opts.shortcutItem completionHandler:^(BOOL ok) { (void)ok; }];
    bk_ios_flush_notifications([self bkTarget], opts.notificationResponse);
    if (rootVC.canvasView) {
        [rootVC.canvasView renderSynchronousLaunchFrame];
    }
}

- (void)sceneWillEnterForeground:(UIScene *)scene {
    (void)scene;
    if ([self.window.rootViewController isKindOfClass:[BKIOSViewController class]]) {
        BKIOSViewController *rootVC = (BKIOSViewController *)self.window.rootViewController;
        if (rootVC.canvasView) {
            [rootVC.canvasView renderSynchronousResumeFrame];
        }
    }
}

- (void)sceneDidDisconnect:(UIScene *)scene {
    (void)scene;
    if ([self.window.rootViewController isKindOfClass:[BKIOSViewController class]]) {
        uint64_t h = ((BKIOSViewController *)self.window.rootViewController).bkHandle;
        bk_window_destroy(h);
    }
    self.window = nil;
}

- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts {
    (void)scene;
    [self bkDeliverURLContexts:URLContexts];
}
@end

static uint32_t g_bk_r2_ios_menu_configured = 0u;

uint32_t bk_r2_ios_main_menu_configured(void) { return g_bk_r2_ios_menu_configured; }

@interface BKIOSAppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation BKIOSAppDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)launchOptions;
    bk_ios_install_notifications();
    application.applicationSupportsShakeToEdit = YES;
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) {
        // iPadOS 26 visible menu bar + Cmd-hold HUD: register one build handler on UIMainMenuSystem.
        UIMainMenuSystemConfiguration *cfg = [[UIMainMenuSystemConfiguration alloc] init];
        cfg.newScenePreference = UIMenuSystemElementGroupPreferenceIncluded;
        cfg.documentPreference = UIMenuSystemElementGroupPreferenceIncluded;
        cfg.printingPreference = UIMenuSystemElementGroupPreferenceIncluded;
        cfg.findingPreference = UIMenuSystemElementGroupPreferenceIncluded;
        cfg.toolbarPreference = UIMenuSystemElementGroupPreferenceIncluded;
        cfg.sidebarPreference = UIMenuSystemElementGroupPreferenceIncluded;
        cfg.inspectorPreference = UIMenuSystemElementGroupPreferenceIncluded;
        cfg.textFormattingPreference = UIMenuSystemElementGroupPreferenceIncluded;
        [[UIMainMenuSystem sharedSystem] setBuildConfiguration:cfg buildHandler:^(id<UIMenuBuilder> builder) {
            bk_ios_r2_install_menu(builder);
        }];
        g_bk_r2_ios_menu_configured = 1u;
    }
#endif
    // Fallback for Info.plists without UIApplicationSceneManifest
    if (![[NSBundle mainBundle] objectForInfoDictionaryKey:@"UIApplicationSceneManifest"]) {
        // No main screen: on a two-display (Duo) device the main screen is ambiguous.
        self.window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 393, 852)];
        self.window.backgroundColor = [UIColor systemBackgroundColor];
        BKIOSViewController *rootVC = [[BKIOSViewController alloc] init];
        self.window.rootViewController = rootVC;
        [self.window makeKeyAndVisible];
        bk_ios_flush_notifications(bk_slot_get(rootVC.bkHandle), nil);
        if (rootVC.canvasView) {
            [rootVC.canvasView renderSynchronousLaunchFrame];
        }
    }
    return YES;
}

// Without a scene manifest UIKit calls this after launch and for subsequent URLs.
- (BOOL)application:(UIApplication *)application openURL:(NSURL *)url
            options:(NSDictionary<UIApplicationOpenURLOptionsKey, id> *)options {
    (void)application; (void)options;
    BkWindowSlot *slot = bk_slot_get(g_primary_handle);
    return bk_deliver_url(slot, url);
}

- (UISceneConfiguration *)application:(UIApplication *)application
configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession
                              options:(UISceneConnectionOptions *)options {
    (void)application; (void)options;
    UISceneConfiguration *cfg = [[UISceneConfiguration alloc] initWithName:@"Default Configuration"
                                                               sessionRole:connectingSceneSession.role];
    cfg.delegateClass = [BKIOSSceneDelegate class];
    return cfg;
}

- (void)buildMenuWithBuilder:(id<UIMenuBuilder>)builder {
    [super buildMenuWithBuilder:builder];
    bk_ios_r2_install_menu(builder);
}
@end

#ifndef BK_IOS_NO_MAIN
int main(int argc, char *argv[]) {
    @autoreleasepool {
        bk_metal_prepare();
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([BKIOSAppDelegate class]));
    }
}
#endif
