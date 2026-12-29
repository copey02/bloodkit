#!/usr/bin/env bash
# Catalyst by default, or pass an iOS 27.1+ simulator UDID. The Catalyst
# process redirects its two store directories into the temporary test root.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT="$ROOT/bloodkit"
UDID="${1:-${BK_SIM_UDID:-}}"
T="$(mktemp -d "${BLOOD_CACHE_DIR:-/tmp}/bk-p3.XXXXXX")"
APP="$T/PowerGlass.app"
ID="dev.bloodkit.powerglass.p$$"
SIM=(xcrun simctl)
if [[ -n "${BK_SIM_SET:-}" ]]; then SIM+=(--set "$BK_SIM_SET"); fi
trap 'if [[ -n "$UDID" ]]; then timeout 15 "${SIM[@]}" uninstall "$UDID" "$ID" >/dev/null 2>&1 || true; fi; rm -rf "$T"' EXIT
mkdir "$APP"
cat >"$T/net.m" <<'EOF'
#include "bloodkit_net.m"
NSURLCache *testNetworkCache(void) {
    bk_net_ensure_init();
    return g_net_cache;
}
EOF
cat >"$T/metal.m" <<'EOF'
#include "bloodkit_metal.m"
NSUInteger httpLimit(void) { return bk_image_http_limit(); }
unsigned decodeLimit(void) {
    dispatch_semaphore_t sem = bk_image_decode_limit();
    unsigned n = 0;
    while (!dispatch_semaphore_wait(sem, DISPATCH_TIME_NOW)) n++;
    for (unsigned i = 0; i < n; i++) dispatch_semaphore_signal(sem);
    return n;
}
EOF

cat >"$T/probe.m" <<'EOF'
#import <UIKit/UIKit.h>
#include "bloodkit_internal.h"
static void gate(BOOL allowed);
#define bk_metal_allow_gpu gate
#include "bloodkit_uikit.m"
#undef bk_metal_allow_gpu
extern NSURLCache *testNetworkCache(void);
extern NSUInteger httpLimit(void);
extern unsigned decodeLimit(void);
#define CHECK(c) do { if (!(c)) { fprintf(stderr, "P3 FAIL line %d: %s\n", __LINE__, #c); fflush(stderr); _exit(1); } } while (0)
#define LOG(...) do { fprintf(stderr, "P3 " __VA_ARGS__); fprintf(stderr,"\n"); fflush(stderr); } while (0)

static uint64_t win;
static uint32_t photo;
static NSString *photoPath;
static unsigned warnings, gates, stage;
static NSMutableArray<NSString *> *links;
static uint64_t resident(void) {
    uint64_t bytes = 0;
    bk_texture_pool_stats(win, NULL, NULL, &bytes);
    return bytes;
}
static void gate(BOOL allowed) {
    if (!allowed) {
        NSUInteger images = bk_shared_image_url_cache().currentMemoryUsage;
        NSUInteger shared = NSURLCache.sharedURLCache.currentMemoryUsage;
        LOG("GPU off: warnings=%u photoBytes=%llu imageCache=%lu sharedCache=%lu networkCache=%lu", warnings, resident(), images, shared, testNetworkCache().currentMemoryUsage);
        CHECK(stage == 2 && warnings == 1 && resident() == 0 && !images && !shared && !testNetworkCache().currentMemoryUsage);
        gates++;
    }
    bk_metal_allow_gpu(allowed);
}

// Poll like a suspended app but deliberately hold its visible photo ID. The
// native host must reclaim the backing storage even without a Blood eviction.
uint32_t bk_ios_app_tick(uint64_t app, uint64_t h, double now) {
    BkEvent evs[64];
    unsigned n = bk_poll_events(h, evs, 64, 0);
    for (unsigned i = 0; i < n; i++) {
        BkEvent e = evs[i];
        if (e.kind == BK_EV_LIFECYCLE && e.a == 2) stage = 1;
        if (e.kind == BK_EV_MEMORY_WARNING) {
            CHECK(stage == 1 && bk_window_is_suspended(h) && g_in_background_tick && resident() > 0);
            warnings++;
            stage = 2;
        }
        if (e.kind == BK_EV_TEXTURE_LOADED && e.b == 73) {
            LOG("loaded id=%u status=%u %.0fx%.0f", e.a, e.c, e.x, e.y);
            CHECK(e.a);
            photo = e.a;
        }
        if (e.kind == BK_EV_OPEN_URL) {
            uint8_t buf[512] = {0};
            CHECK(e.text_len < sizeof(buf));
            CHECK(bk_event_text_copy(h, e.text_off, e.text_len, buf, sizeof(buf)) == e.text_len);
            [links addObject:[NSString stringWithUTF8String:(char *)buf]];
        }
    }
    return 0;
}
void bk_ios_app_close(uint64_t app) {}
static void pump(void) {
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.025]];
}
static void checkBar(UIView *bar, NSArray<UIButton *> *buttons) {
    BOOL attached = NO;
    for (id obj in bar.interactions) if ([obj isKindOfClass:UILargeContentViewerInteraction.class]) attached = YES;
    CHECK(attached && bar.showsLargeContentViewer && bar.largeContentTitle.length);
    for (UIButton *b in buttons) CHECK(b.showsLargeContentViewer && b.largeContentTitle.length && b.scalesLargeContentImage);
    LOG("%s LCV=1 titles=%lu/%lu", NSStringFromClass(bar.class).UTF8String, buttons.count, buttons.count);
}
static void controls(BKIOSCanvasView *canvas) {
    BKIOSAccessoryContentView *bar = [[BKIOSAccessoryContentView alloc] initWithFrame:CGRectMake(0,0,340,48)];
    [bar updateTitle:@"Music" subtitle:@"Album" sym1:@"play.fill\tPlay" btn1Id:1 sym2:@"forward.fill\tNext"
               btn2Id:2 artworkTexId:0 placeholder:@"music.note" buttonTint:UIColor.blueColor];
    checkBar(bar, @[bar.btn1, bar.btn2]);
    CHECK(bar.btn1.largeContentImage && [bar.btn2.largeContentTitle isEqual:@"Next"]);
    BKIOSNowPlayingView *player = [[BKIOSNowPlayingView alloc] initWithFrame:canvas.bounds];
    NSMutableArray *controls = [NSMutableArray array];
    for (NSString *key in @[@"play", @"back", @"forward", @"more", @"subtitle", @"grabber", @"note"])
        [controls addObject:[player valueForKey:key]];
    checkBar(player, controls);
    BKIOSHostedScrollView *scroll = [BKIOSHostedScrollView new];
    BKIOSSwipeRowHost *rows = [[BKIOSSwipeRowHost alloc] initWithCanvas:canvas scrollView:scroll];
    BKIOSSwipeRowModel *row = [BKIOSSwipeRowModel new];
    row.reorderable = YES; row.totalRows = 2; row.rowId = 456; row.rowIdStr = @"456";
    BKIOSSwipeSectionModel *section = [BKIOSSwipeSectionModel new];
    section.rows = @[row];
    rows.sections = @[section];
    NSArray *items = [rows collectionView:rows.collectionView itemsForBeginningDragSession:(id)[NSObject new] atIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]];
    UIDragItem *item = items.firstObject;
    CHECK(item.localObject == row && [item.itemProvider.registeredTypeIdentifiers isEqual:@[@"com.bloodkit.row-token"]]);
    CHECK([rows collectionView:rows.collectionView dragSessionIsRestrictedToDraggingApplication:(id)[NSObject new]]);
    LOG("drag types=%s count=1 restricted=1 text=0", item.itemProvider.registeredTypeIdentifiers.firstObject.UTF8String);
    [rows teardown];
    UITextField *input = [canvas valueForKey:@"hiddenInput"];
    UISearchTextField *search = [[UISearchTextField alloc] initWithFrame:CGRectMake(0,50,200,44)];
    [canvas.window addSubview:search];
    for (UITextField *field in @[input, search]) {
        CHECK([field becomeFirstResponder]);
        CHECK(bk_undo_add(win, 1, NULL, 0, NO));
        CHECK(field.isFirstResponder);
        bk_set_uitextinput_preserving_caret(field, @"", @"a", ^(NSString *s) {
            CHECK(!field.undoManager.isUndoRegistrationEnabled);
            field.text = s;
        });
        CHECK(field.undoManager.isUndoRegistrationEnabled);
        [field resignFirstResponder];
    }
    [search removeFromSuperview];
    CHECK(canvas.editingInteractionConfiguration == UIEditingInteractionConfigurationDefault);
    CHECK(canvas.bkRootViewController.editingInteractionConfiguration == UIEditingInteractionConfigurationDefault);
    LOG("undo focused=2/2 editing=default registration=restored");
}
static void chrome(BKIOSCanvasView *canvas) {
    BkHostedBarsConfig cfg = {.nav_flags=BK_HNAV_ENABLED|BK_HNAV_LIGHT_MODE|BK_HNAV_MULTI_SURFACE,
                             .tab_flags=BK_HTAB_ENABLED|BK_HTAB_LIGHT_MODE|BK_HTAB_HAS_ACCESSORY,.acc_title_len=3};
    BkHostedNavLevel level = {.title_len=3, .pad=BK_HNAV_LV_SEARCHABLE};
    BkHostedTabItem tabs[2] = {{.title_len=3,.owner_token=1},{.tab_index=1,.title_off=3,.title_len=3,.owner_token=2}};
    bk_hosted_bars_sync(win, &cfg, &level, 1, NULL, 0, NULL, 0, tabs, 2, (const uint8_t *)"OneTwo", 6);
    pump();
    BKIOSHostedBarsManager *bars = canvas.hostedBars;
    CHECK(bars.tabController.mode == UITabBarControllerModeTabSidebar);
    CHECK(bars.tabController.sidebar.preferredPlacement == UITabBarControllerSidebarPlacementSidebar);
    BKIOSHostedTabSlotVC *slot = bars.tabSlotVCs.firstObject;
    CHECK(slot.tabBarItem.springLoaded);
    BKIOSNavPageViewController *page = (id)slot.bkTabNavController.topViewController;
    UINavigationItem *ni = page.navigationItem;
    CHECK(ni.searchController && !ni.searchController.hidesNavigationBarDuringPresentation && !page.navigationController.toolbarHidden);
    CHECK(ni.preferredSearchBarPlacement == UINavigationItemSearchBarPlacementIntegrated && ni.searchBarPlacementAllowsToolbarIntegration && ni.searchBarPlacementAllowsExternalIntegration);
    BKIOSCanvasView *sub = page.bkSurfaceCanvas;
    CHECK(sub && [sub valueForKey:@"materialHost"]);
    BkGlassRegion glass[2] = {{.id=1,.w=64,.h=36,.radius_pt=18,.alpha=1},{.id=2,.x=68,.w=64,.h=36,.radius_pt=8,.alpha=1}};
    [sub syncGlassRegions:glass count:2];
    UIVisualEffectView *group = [sub valueForKey:@"glassContainer"];
    NSDictionary *views = [sub valueForKey:@"glassViews"];
    CHECK([group.effect isKindOfClass:UIGlassContainerEffect.class] && views.count == 2);
    for (UIVisualEffectView *v in views.allValues) CHECK(v.cornerConfiguration && v.superview == group.contentView && v.alpha == 1);
    BkNativeScrollRegion reg = {.scroll_id=10,.w=200,.h=200,.clip_w=200,.clip_h=200,.content_w=200,.content_h=900,.top_edge_style=BK_NSV_EDGE_AUTO};
    [sub syncNativeScrollRegions:&reg count:1 occluders:NULL occluderCount:0];
    UIScrollView *edge = [page contentScrollViewForEdge:NSDirectionalRectEdgeTop];
    CHECK(edge && [slot contentScrollViewForEdge:NSDirectionalRectEdgeBottom] == edge);
    BOOL bound = NO;
    for (id interaction in bars.accessoryView.interactions) {
        if ([interaction isKindOfClass:UIScrollEdgeElementContainerInteraction.class]) {
            UIScrollEdgeElementContainerInteraction *binding = interaction;
            bound = binding.scrollView == edge && binding.edge == UIRectEdgeBottom;
        }
    }
    CHECK(bound);
    LOG("tabSidebar=1 springLoaded=1 integratedSearch=1 glassCorners=2/2 group=1 edge=1 bounds=%.0fx%.0f",
        canvas.window.bounds.size.width, canvas.window.bounds.size.height);
    for (int state = 0; state <= 3; state++) {
        [canvas applyPowerState:state lowPower:NO screenHz:state == 0 ? 60 : 120];
        CADisplayLink *link = [canvas valueForKey:@"displayLink"];
        CAFrameRateRange range = link.preferredFrameRateRange;
        CHECK(range.maximum <= (state >= 2 ? 30 : 60) && range.minimum <= range.maximum);
        CHECK(httpLimit() == (state >= 2 ? 2 : 6) && decodeLimit() == (state >= 2 ? 2 : 4));
        LOG("thermal=%d Hz=%.0f..%.0f HTTP=%lu decode=%u", state, range.minimum, range.maximum, httpLimit(), decodeLimit());
    }
    [sub syncGlassRegions:glass count:2];
    CHECK(!views.count && ![sub valueForKey:@"glassContainer"] && [[canvas valueForKey:@"onDemand"] boolValue]);
    CAFrameRateRange low = bk_power_range(120, NSProcessInfoThermalStateNominal, YES);
    CHECK(low.minimum == 30 && low.maximum == 60);
    LOG("criticalBlur=0 onDemand=1 lowPower=%.0f..%.0f", low.minimum, low.maximum);
    [canvas updatePowerPolicy];
    BkHostedSheetConfig sheet = {.flags=BK_SHEET_DETENT_LARGE|BK_SHEET_ZOOM,.zoom_w=40,.zoom_h=40};
    BkSurfaceInfo info = {0};
    CHECK(bk_surface_sheet_sync(win, 4242, 1, &sheet, &info));
    BKIOSHostedSheetVC *vc = [canvas valueForKey:@"hostedSheets"][@4242];
    CHECK(vc.bkZoomHandle && vc.bkSheetNav.preferredTransition);
    LOG("accessoryEdge=1 sheetZoom=1");
    bk_surface_sheet_sync(win, 4242, 0, &sheet, &info);
}
// The simulator cannot mint third-party Files grants. Count start/stop calls
// on a URL double while exercising the actual scene callback and event ring.
@interface Grant : NSObject
@property(nonatomic) NSURL *file;
@property(nonatomic) int starts, stops;
@end
@implementation Grant
- (id)URL { return self; }
- (BOOL)isFileURL { return YES; }
- (NSString *)path { return self.file.path; }
- (NSString *)absoluteString { return self.file.absoluteString; }
- (BOOL)startAccessingSecurityScopedResource { self.starts++; return YES; }
- (void)stopAccessingSecurityScopedResource { self.stops++; }
@end
@interface Tap : NSObject
@property(nonatomic) UNNotificationRequest *request;
@property(nonatomic) NSDate *date;
@end
@implementation Tap
- (id)notification { return self; }
- (NSString *)actionIdentifier { return UNNotificationDefaultActionIdentifier; }
@end

#if TARGET_OS_MACCATALYST
static IMP originalURLs;
static NSArray *fixtureURLs(NSFileManager *fm, SEL sel, NSSearchPathDirectory dir, NSSearchPathDomainMask domain) {
    if (dir == NSDocumentDirectory || dir == NSApplicationSupportDirectory) {
        NSString *base = [NSUserDefaults.standardUserDefaults stringForKey:@"fixture"];
        CHECK(base.length);
        NSString *name = dir == NSDocumentDirectory ? @"Documents" : @"Library/Application Support";
        return @[[NSURL fileURLWithPath:[base stringByAppendingPathComponent:name] isDirectory:YES]];
    }
    return ((NSArray *(*)(id,SEL,NSSearchPathDirectory,NSSearchPathDomainMask))originalURLs)(fm,sel,dir,domain);
}
#endif

static void inbound(BKIOSCanvasView *canvas) {
#if TARGET_OS_MACCATALYST
    Method urls = class_getInstanceMethod(NSFileManager.class, @selector(URLsForDirectory:inDomains:));
    originalURLs = method_setImplementation(urls, (IMP)fixtureURLs);
#endif
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *docs = [fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *support = [fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *folder = [support URLByAppendingPathComponent:NSBundle.mainBundle.bundleIdentifier];
#if TARGET_OS_MACCATALYST
    CHECK([docs.path hasPrefix:[NSUserDefaults.standardUserDefaults stringForKey:@"fixture"]]);
    CHECK([fm createDirectoryAtURL:docs withIntermediateDirectories:YES attributes:nil error:nil]);
#endif
    NSURL *old = [docs URLByAppendingPathComponent:@"store.json"];
    NSURL *dest = [folder URLByAppendingPathComponent:@"store.json"];
    NSData *data = [@"{\"v\":42}" dataUsingEncoding:NSUTF8StringEncoding];
    CHECK([data writeToURL:old atomically:YES]);
    uint32_t status = 0, length = 0;
    uint64_t token = bk_app_data_read_begin((const uint8_t *)"store.json", 10, &status, &length, NULL, 0, NULL);
    uint8_t buf[64];
    CHECK(token && length == data.length && status == BK_DATA_OK);
    CHECK(bk_app_data_read_finish(token, buf, sizeof buf) == length && !memcmp(buf, data.bytes, length));
    CHECK([[NSData dataWithContentsOfURL:dest] isEqual:data] && ![fm fileExistsAtPath:old.path]);
    CHECK([fm contentsOfDirectoryAtPath:docs.path error:nil].count == 0);
#if TARGET_OS_MACCATALYST
    method_setImplementation(urls, originalURLs);
#endif
    LOG("migration bytes=%u Application Support=1 Documents=0", length);
    BKIOSSceneDelegate *scene = (id)canvas.window.windowScene.delegate;
    links = [NSMutableArray array];
    NSUserActivity *activity = [[NSUserActivity alloc] initWithActivityType:@"test"];
    activity.userInfo = @{@"url":@"test://handoff"};
    [scene scene:canvas.window.windowScene continueUserActivity:activity];
    NSUserActivity *spot = [[NSUserActivity alloc] initWithActivityType:@"com.apple.corespotlightitem"];
    spot.userInfo = @{@"kCSSearchableItemActivityIdentifier":@"test://spotlight"};
    [scene scene:canvas.window.windowScene continueUserActivity:spot];
    NSUserActivity *web = [[NSUserActivity alloc] initWithActivityType:NSUserActivityTypeBrowsingWeb];
    web.webpageURL = [NSURL URLWithString:@"https://example.org/open"];
    [scene scene:canvas.window.windowScene continueUserActivity:web];
    UIApplicationShortcutItem *item = [[UIApplicationShortcutItem alloc] initWithType:@"test" localizedTitle:@"Go" localizedSubtitle:nil icon:nil userInfo:@{@"url":@"test://shortcut"}];
    __block BOOL handled = NO;
    [scene windowScene:canvas.window.windowScene performActionForShortcutItem:item completionHandler:^(BOOL ok) { handled = ok; }];
    CHECK(handled);
    id delegate = UNUserNotificationCenter.currentNotificationCenter.delegate;
    __block NSUInteger mask = 0;
    [delegate userNotificationCenter:UNUserNotificationCenter.currentNotificationCenter willPresentNotification:(id)[NSObject new]
               withCompletionHandler:^(UNNotificationPresentationOptions opts) { mask = opts; }];
    CHECK(mask == (UNNotificationPresentationOptionBanner|UNNotificationPresentationOptionList|UNNotificationPresentationOptionBadge|UNNotificationPresentationOptionSound));
    Tap *tap = [Tap new];
    tap.date = NSDate.date;
    tap.request = [UNNotificationRequest requestWithIdentifier:@"test://notification" content:[UNMutableNotificationContent new] trigger:nil];
    bk_ios_flush_notifications(NULL, (id)tap);
    CHECK(bk_pending_responses.count == 1);
    bk_ios_flush_notifications(bk_slot_get(win), (id)tap);
    NSMutableArray<Grant *> *grants = [NSMutableArray array];
    for (int i = 0; i < 10; i++) {
        Grant *g = [Grant new];
        g.file = [docs URLByAppendingPathComponent:[NSString stringWithFormat:@"test %d", i]];
        [grants addObject:g];
        [scene scene:canvas.window.windowScene openURLContexts:[NSSet setWithObject:(id)g]];
        bk_ios_track_scoped_url(999, (id)g);
        CHECK(g.starts == 1 && !g.stops);
    }
    bk_ios_app_tick(1, win, 0);
    NSArray *expected = @[@"test://handoff", @"test://spotlight", @"https://example.org/open", @"test://shortcut", @"test://notification"];
    CHECK(links.count == 15 && [[links subarrayWithRange:NSMakeRange(0,5)] isEqual:expected]);
    bk_ios_release_scopes(win);
    for (Grant *g in grants) CHECK(!g.stops && [links containsObject:g.file.absoluteString]);
    bk_ios_release_scopes(999);
    for (Grant *g in grants) CHECK(g.stops == 1);
    LOG("URLs=15/15 scoped starts=10 stops=10 earlyStops=0 willPresent=%lu coldTap=1", mask);
}

static void loaded(BKIOSCanvasView *canvas, unsigned attempts);
static void restored(uint64_t before, unsigned attempts);
static void purge(BKIOSCanvasView *canvas) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(1024,1024) format:format];
    NSData *png = [renderer PNGDataWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [UIColor.orangeColor setFill]; [ctx fillRect:CGRectMake(0,0,1024,1024)];
    }];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"png"]];
#if TARGET_OS_MACCATALYST
    path = [[NSUserDefaults.standardUserDefaults stringForKey:@"fixture"] stringByAppendingPathComponent:@"photo.png"];
#endif
    photoPath = path;
    CHECK([png writeToFile:path atomically:YES]);
    CHECK(bk_texture_load_file_async(win, 73, (const uint8_t *)path.UTF8String, strlen(path.UTF8String), 1024));
    loaded(canvas, 0);
}
static void loaded(BKIOSCanvasView *canvas, unsigned attempts) {
    if (!photo && attempts < 200) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            loaded(canvas, attempts + 1);
        });
        return;
    }
    uint64_t before = resident();
    CHECK(photo && before >= 4194304);
    NSURL *url = [NSURL URLWithString:@"https://example.org/a.png"];
    NSURLRequest *req = [NSURLRequest requestWithURL:url];
    NSData *body = [NSMutableData dataWithLength:16384];
    NSURLResponse *res = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{@"Cache-Control":@"max-age=3600", @"Content-Type":@"image/png"}];
    NSCachedURLResponse *entry = [[NSCachedURLResponse alloc] initWithResponse:res data:body userInfo:nil storagePolicy:NSURLCacheStorageAllowedInMemoryOnly];
    for (NSURLCache *cache in @[bk_shared_image_url_cache(), NSURLCache.sharedURLCache, testNetworkCache()]) {
        [cache storeCachedResponse:entry forRequest:req];
        LOG("cache cap=%lu response=%lu used=%lu", cache.memoryCapacity, [cache cachedResponseForRequest:req].data.length, cache.currentMemoryUsage);
        CHECK([cache cachedResponseForRequest:req] && cache.currentMemoryUsage > 0);
    }
    LOG("before photoBytes=%llu imageCache=%lu sharedCache=%lu networkCache=%lu", before, bk_shared_image_url_cache().currentMemoryUsage, NSURLCache.sharedURLCache.currentMemoryUsage, testNetworkCache().currentMemoryUsage);
    [canvas onAppDidEnterBackground:nil];
    [canvas onAppDidEnterBackground:nil]; // scene and app notifications can both arrive
    CHECK(gates == 1 && canvas.isSuspended);
    [canvas renderSynchronousResumeFrame];
    restored(before, 0);
}
static void restored(uint64_t before, unsigned attempts) {
    if (!resident() && attempts < 200) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            restored(before, attempts + 1);
        });
        return;
    }
    CHECK(resident() == before && bk_metal_texture(bk_slot_get(win)->metal, photo).width == 1024);
    LOG("restored photoBytes=%llu sameID=%u", resident(), photo);
    bk_texture_release(win, photo);
    [NSFileManager.defaultManager removeItemAtPath:photoPath error:nil];
    BKIOSCanvasView *canvasForPressure = bk_slot_get(win)->canvas;
    [canvasForPressure handleMemoryPressure];
    CHECK(![canvasForPressure allowsBlur]);
    LOG("pressureBlur=0");
    LOG("PASS");
    _exit(0);
}
uint64_t bk_ios_app_open(uint64_t h) {
#if TARGET_OS_MACCATALYST
    CHECK(freopen([[NSUserDefaults.standardUserDefaults stringForKey:@"log"] fileSystemRepresentation], "w", stderr));
#endif
    win = h;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        @try {
            bk_reduce_motion_set_override(1);
            BKIOSCanvasView *canvas = bk_slot_get(win)->canvas;
            controls(canvas);
            inbound(canvas);
            chrome(canvas);
            purge(canvas);
        } @catch (NSException *e) {
            LOG("FAIL %s %s", e.name.UTF8String, e.reason.UTF8String);
            _exit(1);
        }
    });
    return 1;
}
EOF
FW=()
for f in UIKit Foundation Metal IOSurface QuartzCore CoreGraphics CoreText ImageIO CoreHaptics UserNotifications UniformTypeIdentifiers \
         LocalAuthentication AVFoundation CoreMedia CoreVideo Security AudioToolbox MediaPlayer Network; do FW+=(-framework "$f"); done
PLIST_DIR="$APP"
BIN="$APP/PowerGlass"
SDK=iphonesimulator
FLAGS=(-target arm64-apple-ios27.1-simulator)
if [[ -z "$UDID" ]]; then
    SDK=macosx
    SUPPORT="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
    FLAGS=(-target arm64-apple-ios27.1-macabi -isystem "$SUPPORT/usr/include" -iframework "$SUPPORT/System/Library/Frameworks" -L"$SUPPORT/usr/lib")
    PLIST_DIR="$APP/Contents"
    mkdir -p "$PLIST_DIR/MacOS"
    BIN="$PLIST_DIR/MacOS/PowerGlass"
fi
xcrun --sdk "$SDK" clang "${FLAGS[@]}" -std=gnu23 -fobjc-arc -Wno-deprecated-declarations -I"$KIT/mac" -I"$KIT/ios" \
    "$T/probe.m" "$T/metal.m" "$KIT/mac/bloodkit_audio.m" "$KIT/mac/bloodkit_path.m" "$T/net.m" \
    "${FW[@]}" -o "$BIN"
cat >"$PLIST_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PowerGlass</string><key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>PowerGlass</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1.0</string>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>BKTabSidebar</key><true/><key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/><key>UISceneConfigurations</key><dict/></dict>
<key>UISupportedInterfaceOrientations</key><array><string>UIInterfaceOrientationPortrait</string><string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string></array>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1
if [[ -z "$UDID" ]]; then
    source "$ROOT/scripts/lib-catalyst.sh"
    run_catalyst_log "$APP" "$T/log" 45 'P3 PASS$' 'P3 FAIL' -log "$T/log" -fixture "$T" -ApplePersistenceIgnoreState YES
    exit
fi
timeout 50 "${SIM[@]}" install "$UDID" "$APP"
"${SIM[@]}" launch --console "$UDID" "$ID" >"$T/log" 2>&1 &
pid=$!
for i in {1..150}; do
    if grep -q 'P3 \(PASS\|FAIL\)' "$T/log" || ! kill -0 "$pid" 2>/dev/null; then break; fi
    sleep 0.2
done
if ! grep -q 'P3 PASS' "$T/log"; then tail -60 "$T/log" >&2; exit 1; fi
grep 'P3 ' "$T/log"
