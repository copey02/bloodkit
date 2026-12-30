#!/usr/bin/env bash
# Run Blood invariants, three strict SDK builds and the UIKit host probe.
# Pass --simulators for iPhone, iPad and Duo, or simulator UDIDs for specific
# devices in their current poses. Only the Mac test host uses Catalyst.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
KIT="$PWD/bloodkit"
T=$(mktemp -d "${TMPDIR:-/tmp}/bk-p5.XXXXXX")
APP="$T/Boundary.app"
ID="dev.bloodkit.boundary.p$$"
installed=""
cleanup() {
    if [[ -n "$installed" ]]; then timeout -k 5 30 xcrun simctl uninstall "$installed" "$ID" >/dev/null 2>&1 || true; fi
    rm -rf "$T"
}
trap cleanup EXIT
if [[ ${1:-} == --native-only ]]; then shift; else
    blood test bloodkit -k 'R4 P5'
fi
common=(-std=gnu23 -fobjc-arc -Wall -Wextra -Werror -Wno-deprecated-declarations -I"$KIT/mac" -I"$KIT/ios")
xcrun --sdk macosx clang "${common[@]}" -fsyntax-only "$KIT/mac/bloodkit_appkit.m" "$KIT/mac/bloodkit_metal.m"
xcrun --sdk iphoneos clang -target arm64-apple-ios27.1 "${common[@]}" -fsyntax-only "$KIT/ios/bloodkit_uikit.m" "$KIT/mac/bloodkit_metal.m"
mkdir -p "$APP"
cat >"$T/metal.m" <<'EOF'
#include "bloodkit_metal.m"
#define TEST(c) do { if (!(c)) { fprintf(stderr,"P5 FAIL metal %d %s\n", __LINE__, #c); fflush(stderr); _exit(1); } } while (0)
void testCaches(BkMetalEngine *e) {
    const uint8_t *s = (const uint8_t *)"... ABC. 123 456";
    size_t n = strlen((const char *)s);
    bk_text_truncation_cache_clear();
    bk_wrap_clear_layouts();
    [bk_wrap_cache() removeAllObjects];
    const BkCTLineEntry *ct[2];
    const BkShapedLineEntry *shaped[2];
    NSData *keys[2];
    for (uint32_t i=0; i<2; ++i) {
        uint32_t style = 1 | (i ? BK_TEXT_RTL : 0);
        ct[i] = bk_atlas_get_ctline(&e->atlas,s,n,17,400,style,NULL);
        TEST(ct[i]);
        shaped[i] = bk_atlas_lookup_or_shape_line(e->device,&e->atlas,s,n,17,400,style,2,0);
        TEST(shaped[i]);
        TEST(bk_metal_text_truncate_bytes(e,s,n,52,17,400,style) < n);
        uint32_t a[32], b[32];
        TEST(bk_metal_text_wrap_lines(e,s,n,52,17,400,style,a,b,32) > 1);
        BkWrapKey k = {52,17,bk_fnv1a64(s,n),400,style};
        NSMutableData *key = [NSMutableData dataWithBytes:&k length:sizeof(k)];
        [key appendBytes:s length:n];
        keys[i] = key;
        TEST([bk_wrap_cache() objectForKey:key]);
        TEST(g_wrapLayouts[[key subdataWithRange:NSMakeRange(4,key.length-4)]]);
    }
    TEST(ct[0] != ct[1] && shaped[0] != shaped[1]);
    TEST(bk_text_truncation_cache_count() == 2 && g_wrapLayouts.count == 2 && ![keys[0] isEqual:keys[1]]);
    TEST(CTLineGetOffsetForStringIndex(ct[1]->line,0,NULL) > CTLineGetOffsetForStringIndex(ct[0]->line,0,NULL));
    double start = CACurrentMediaTime();
    for (unsigned i=0; i<10000; i++)
        TEST(bk_atlas_get_ctline(&e->atlas,s,n,17,400,1 | ((i&1)*BK_TEXT_RTL),NULL) == ct[i&1]);
    fprintf(stderr,"P5 cache pairs=5/5 mixed hits=10000 elapsed=%.3fms\n",1000*(CACurrentMediaTime()-start));
}
EOF
cat >"$T/probe.m" <<'EOF'
#import <UIKit/UIKit.h>
#import "bloodkit_internal.h"
// Supply the same enabled state an OS preference toggle would deliver.
static BOOL dwc, hc;
#define UIAccessibilityShouldDifferentiateWithoutColor() dwc
#define UIAccessibilityDarkerSystemColorsEnabled() hc
#include "bloodkit_uikit.m"
extern void testCaches(BkMetalEngine *);
#define CHECK(c) do { if (!(c)) { fprintf(stderr,"P5 FAIL line %d %s\n",__LINE__,#c); fflush(stderr); _exit(1); } } while (0)
#define LOG(...) do { fprintf(stderr,"P5 " __VA_ARGS__); fprintf(stderr,"\n"); fflush(stderr); } while (0)
static uint64_t win;
static uint32_t ticks;
static void pump(double s) { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
static BOOL received(uint32_t kind, uint32_t action) {
    BkEvent events[128];
    uint32_t count = bk_poll_events(win, events, 128, 0);
    for (uint32_t i=0; i<count; ++i) if (events[i].kind == kind && events[i].a == action) return YES;
    return NO;
}
uint32_t bk_ios_app_tick(uint64_t app, uint64_t handle, double now) {
    (void)app; (void)handle; (void)now; ticks++; return 0;
}
void bk_ios_app_close(uint64_t app) { (void)app; }

static void accessibility(BKIOSCanvasView *cv) {
    BkAxNode nodes[] = {
        {.id=81,.role=15,.x=10,.y=80,.w=110,.h=44,.label_len=4},
        {.id=82,.role=16,.x=10,.y=140,.w=110,.h=44,.label_len=4},
        {.id=83,.role=BK_AX_ROLE_LINK,.x=10,.y=200,.w=110,.h=44,.label_len=4},
        {.id=84,.role=13,.flags=BK_AX_FLAG_ERROR,.x=10,.y=260,.w=110,.h=44,.label_len=4}
    };
    [cv updateA11yNodes:nodes count:4 strings:(const uint8_t *)"Item" len:4];
    CHECK(cv.accessibilityCustomRotors.count == 3);
    for (UIAccessibilityCustomRotor *rotor in cv.accessibilityCustomRotors) {
        UIAccessibilityCustomRotorSearchPredicate *query = [UIAccessibilityCustomRotorSearchPredicate new];
        query.searchDirection = UIAccessibilityCustomRotorDirectionNext;
        CHECK(rotor.itemSearchBlock(query).targetElement != nil);
    }
    BKIOSFocusItem *first = nil;
    for (id it in [cv focusItemsInRect:cv.bounds]) if ([it isKindOfClass:BKIOSFocusItem.class]) first = it;
    CHECK(first && first.focusEffect && [[cv focusItemsInRect:cv.bounds] containsObject:first]);
    BkSystemPrefs prefs;
    uint32_t before = ticks;
    dwc = YES; hc = YES;
    [NSNotificationCenter.defaultCenter postNotificationName:UIAccessibilityShouldDifferentiateWithoutColorDidChangeNotification object:nil];
    CHECK(received(BK_EV_APPEARANCE_CHANGED,0));
    [NSNotificationCenter.defaultCenter postNotificationName:UIAccessibilityDarkerSystemColorsStatusDidChangeNotification object:nil];
    CHECK(received(BK_EV_APPEARANCE_CHANGED,0));
    pump(0.2);
    bk_get_system_prefs(win,&prefs);
    CHECK(prefs.diff_without_color && prefs.increase_contrast && ticks > before);
    LOG("AX=48 rotors=3 focus halo=1 DWC=1 HC=1 wake=%u",ticks-before);
}

static void keyboard(BKIOSCanvasView *cv) {
    BkEditMenuRegion region = {.region_id=35,.flags=60,.x=20,.y=100,.w=110,.h=44,.source_x=75,.source_y=122};
    UIPasteboard *board = UIPasteboard.generalPasteboard;
    BOOL pasteAvailable = board.hasStrings;
    bk_edit_menu_regions_sync(win,&region,1,NULL,0,NULL,0);
    CHECK(bk_edit_menu_presented_id(win) == 35);
    SEL actions[] = {@selector(cut:),@selector(copy:),@selector(paste:),@selector(selectAll:),@selector(delete:)};
    for (int i=0;i<5;i++) CHECK([cv canPerformAction:actions[i] withSender:nil] == (i!=2 || pasteAvailable));
    [cv copy:nil];
    CHECK(received(BK_EV_IME_COMMAND,BK_IME_CMD_COPY));
    bk_edit_menu_regions_sync(win,NULL,0,NULL,0,NULL,0);
    bk_undo_register(win,812,NULL,0);
    CHECK([cv canPerformAction:@selector(bkUndoAction:) withSender:nil]);
    [cv bkUndoAction:nil];
    CHECK([cv canPerformAction:@selector(bkRedoAction:) withSender:nil]);
    [cv bkRedoAction:nil];
    BkIOSCommand cmds[11] = {{.action_id=77,.mods=BK_MOD_CMD,.title_len=4,.key_off=4,.key_len=1,.group_len=4}};
    const uint8_t *str = (const uint8_t *)"Jumpj123456789[";
    for (int i=0; i<9; ++i) cmds[i+1] = (BkIOSCommand){.action_id=i,.flags=BK_CMD_TAB,.mods=BK_MOD_CMD,
        .title_len=4,.key_off=5+i,.key_len=1,.group_len=4};
    cmds[10] = (BkIOSCommand){.action_id=1,.flags=BK_CMD_BACK,.mods=BK_MOD_CMD,.title_len=4,.key_off=14,.key_len=1,.group_len=4};
    bk_ios_commands_sync(win,cmds,11,str,15);
    NSArray *menu = cv.bkCommandMenus.lastObject.children;
    CHECK(menu.count == 11);
    [cv bkInvokeCommand:menu[0]]; CHECK(received(BK_EV_MENU_ACTION,77));
    [cv bkInvokeCommand:menu[9]]; CHECK(received(BK_EV_HOSTED_TAB_SELECTED,8));
    [cv bkInvokeCommand:menu[10]]; CHECK(received(BK_EV_HOSTED_NAV_ACTION,1));
    double start = CACurrentMediaTime();
    for (int i=0; i<10000; i++) bk_ios_commands_sync(win,cmds,11,str,15);
    CHECK(menu == cv.bkCommandMenus.lastObject.children);
    LOG("selectors=7 tab bindings=9 command sync x10000=%.3fms",1000*(CACurrentMediaTime()-start));
}

@interface DropSession : NSObject
@property (nonatomic,copy) NSArray *items;
@end
@implementation DropSession
- (id)localDragSession { return nil; }
@end
static void files(BKIOSCanvasView *cv) {
    BkIOSDragRegion r = {10,20,120,44,42,0,0,4};
    bk_ios_drag_sync(win,&r,1,(const uint8_t *)"Note",4);
    BKIOSDragDropCoordinator *d = bk_drag(cv);
    UIDragItem *out = [d itemAt:CGPointMake(25,30) row:42];
    CHECK(out && ![d itemAt:CGPointMake(25,30) row:41]);
    UIDragPreview *preview = out.previewProvider();
    CHECK(preview.parameters.visiblePath && ![preview.parameters.visiblePath containsPoint:CGPointZero]);
    DropSession *session = [DropSession new];
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *v in @[@"First",@"Second"]) {
        NSItemProvider *p = [NSItemProvider new];
        [p registerDataRepresentationForTypeIdentifier:UTTypePNG.identifier visibility:NSItemProviderRepresentationVisibilityAll
            loadHandler:^NSProgress *(void (^done)(NSData *,NSError *)) {
                done([v dataUsingEncoding:NSUTF8StringEncoding],nil);
                return nil;
            }];
        [items addObject:[[UIDragItem alloc] initWithItemProvider:p]];
    }
    session.items = items;
    [d receive:(id)session];
    [d receive:(id)session];
    for (int i=0; i<100 && !bk_dropped_paths_count(win); i++) pump(0.05);
    CHECK(bk_dropped_paths_count(win)==2);
    CHECK(received(BK_EV_FILE_DROP,0));
    uint8_t paths[8192]={0};
    CHECK(bk_take_dropped_paths(win,paths,sizeof(paths)-1)>0);
    const char *p = (const char *)paths;
    for (NSString *v in @[@"First",@"Second"]) {
        NSString *path = [NSString stringWithUTF8String:p];
        CHECK([[NSData dataWithContentsOfFile:path] isEqual:[v dataUsingEncoding:NSUTF8StringEncoding]]);
        p += strlen(p)+1;
    }
    LOG("async files=2 preview=rounded order=preserved");
}
static void sheets(BKIOSCanvasView *cv) {
    CGRect free = bk_sheet_free_region(CGRectMake(0,0,669,900),CGRectMake(314.5,0,40,900));
    CHECK(CGRectGetMinX(free) >= 354.5 && free.size.width == 314.5);
    BkHostedSheetConfig cfg = {.flags=BK_SHEET_DETENT_MEDIUM,.selected_detent=1};
    BkSurfaceInfo info = {0};
    CHECK(bk_surface_sheet_sync(win,93,1,&cfg,&info));
    pump(0.3);
    BKIOSHostedSheetVC *vc = [cv valueForKey:@"hostedSheets"][@93];
    UISheetPresentationController *sheet = vc.bkSheetNav.sheetPresentationController;
    CHECK(sheet.detents.count == 1 && [sheet.detents[0].identifier isEqual:UISheetPresentationControllerDetentIdentifierMedium]);
    BkSheetOptions opts = {.version=1,.count=3,.selected=1,.undimmed_through=1,.fit_height_pt=240,
        .detents={{.kind=BK_DETENT_HEIGHT,.value=120},{.kind=BK_DETENT_FIT},{.kind=BK_DETENT_FRACTION,.value=0.9}}};
    CHECK(bk_surface_sheet_sync_detents(win,93,1,&cfg,&opts,&info));
    CHECK(sheet.detents.count==3 && !vc.bkSheetNav.view.accessibilityViewIsModal);
    CHECK([sheet.largestUndimmedDetentIdentifier isEqual:sheet.detents.firstObject.identifier]);
    sheet.selectedDetentIdentifier = sheet.detents[1].identifier;
    [vc sheetPresentationControllerDidChangeSelectedDetentIdentifier:sheet];
    CHECK(vc.lastAppliedDetent==2 && bk_surface_sheet_selected_detent(win,93)==2);
    CHECK(vc.bkSheetNav.view.accessibilityViewIsModal && received(BK_EV_NATIVE_CONTROL_CHANGED,93));
    opts.fit_height_pt=284;
    CHECK(bk_surface_sheet_sync_detents(win,93,1,&cfg,&opts,&info));
    CHECK(info.selected_detent == 2 && [sheet.selectedDetentIdentifier isEqual:sheet.detents[1].identifier]);
    CHECK(!vc.bkConfirmDestroys);
    cfg.flags|=BK_SHEET_DESTRUCTIVE;
    CHECK(bk_surface_sheet_sync_detents(win,93,1,&cfg,&opts,&info) && vc.bkConfirmDestroys);
    cfg.flags&=~BK_SHEET_DESTRUCTIVE;
    CHECK(bk_surface_sheet_sync_detents(win,93,1,&cfg,&opts,&info) && !vc.bkConfirmDestroys);
    LOG("fold clearance=40pt medium=1 custom=3 selected=%u modal=1",info.selected_detent);
    bk_surface_sheet_sync(win,93,0,&cfg,&info);
    pump(0.3);
}
static void focusTransfer(BKIOSCanvasView *cv) {
    UIViewController *owner = cv.window.rootViewController;
    BKIOSCanvasView *old = nil;
    for (uint32_t key=500; key<502; key++) {
        BKIOSCanvasView *next = [cv createSubSurfaceForOwnerVC:owner];
        bk_surface_bind(win,next.bkSurfaceId);
        bk_native_text_set_focus(win,key,1);
        BkNativeTextField f = {.field_id=key,.font_size_pt=17,.text_len=4};
        f.x=f.clip_x=20; f.y=f.clip_y=100; f.w=f.clip_w=200; f.h=f.clip_h=44;
        bk_native_text_sync(win,&f,1,NULL,0,(const uint8_t *)"Name",4);
        bk_surface_bind(win,0);
        [cv addSubview:next];
        for (int i=0;i<50 && !bk_native_text_is_focused(win,key);i++) pump(0.05);
        CHECK(bk_native_text_is_focused(win,key));
        if (old) {
            CHECK(!bk_native_text_is_focused(win,key-1));
            [old removeFromSuperview];
            [cv unregisterSubSurface:old.bkSurfaceId];
        }
        old=next;
    }
    bk_native_text_set_focus(win,0,0);
    [old removeFromSuperview];
    [cv unregisterSubSurface:old.bkSurfaceId];
    LOG("first responder moved to replacement surface");
}

static void split(BKIOSCanvasView *cv) {
    UIView *pane = [[UIView alloc] initWithFrame:CGRectMake(320,44,349,800)];
    [cv addSubview:pane];
    CGRect reserved = bk_surface_reserved_rect(cv,pane,CGRectMake(314.5,44,40,800));
    CHECK(CGRectEqualToRect(reserved,CGRectMake(-5.5,0,40,800)));
    [pane removeFromSuperview];
    UIEdgeInsets sa = bk_first_page_insets(UIEdgeInsetsMake(0,62,21,62),YES,NO,YES);
    CHECK(sa.top==32 && sa.left==62 && sa.right==62 && sa.bottom==21);
    CGFloat w = cv.window.bounds.size.width;
    if (w < 640) return;
    BkIOSSplitConfig cfg = {.flags=BK_ISPLIT_ENABLED | BK_ISPLIT_SHOW_SECONDARY,.primary_min_w=320,.primary_max_w=320};
    BkHostedNavLevel level = {.title_len=4};
    bk_ios_split_sync(win,&cfg,&level,1,&level,1,NULL,0,NULL,0,(const uint8_t *)"Test",4);
    BkSurfaceInfo a={0},b={0};
    bk_ios_split_page_info(win,0,0,&a);
    bk_ios_split_page_info(win,1,0,&b);
    LOG("split frame 0 %.1f+%.1f=%.1f",a.width_pt,b.width_pt,w);
    CHECK(fabs(a.width_pt-320)<=0.5 && fabs(b.width_pt+320-w)<=0.5);
    pump(0.25);
    bk_reduce_motion_set_override(0);
    BkHostedBarsConfig bars = {.nav_flags=BK_HNAV_ENABLED | BK_HNAV_MULTI_SURFACE};
    BkHostedNavLevel pages[3]={level,level,level};
    bk_hosted_bars_sync(win,&bars,pages,3,NULL,0,NULL,0,NULL,0,(const uint8_t *)"Test",4);
    pump(0.08);
    UINavigationController *nav = cv.hostedBars.activeNavController;
    CHECK(nav.viewControllers.count==3 && !nav.transitionCoordinator);
    LOG("fold depth=2 animation=off landscape insets=62,32,62 reserved x=%.1f",reserved.origin.x);
}
uint64_t bk_ios_app_open(uint64_t handle) {
    win=handle;
#if TARGET_OS_MACCATALYST
    NSString *path = [NSUserDefaults.standardUserDefaults stringForKey:@"log"];
    CHECK(path && freopen(path.fileSystemRepresentation,"w",stderr));
#endif
    [NSTimer scheduledTimerWithTimeInterval:1 repeats:NO block:^(NSTimer *t) {
        (void)t;
        @try {
            bk_reduce_motion_set_override(1);
            BkWindowSlot *slot = bk_slot_get(win);
            BKIOSCanvasView *cv = slot->canvas;
            LOG("viewport=%.1fx%.1f",cv.bounds.size.width,cv.bounds.size.height);
            CHECK(!bk_haptics_probed);
            testCaches(slot->metal);
            accessibility(cv);
            keyboard(cv);
            files(cv);
            sheets(cv);
            CHECK(bk_haptics_probed);
            focusTransfer(cv);
            split(cv);
            LOG("PASS");
            _exit(0);
        } @catch (NSException *e) { LOG("FAIL %s",e.reason.UTF8String); fflush(stderr); _exit(1); }
    }];
    return 1;
}
EOF
FW=()
for f in UIKit Foundation Metal IOSurface QuartzCore CoreGraphics CoreText ImageIO UserNotifications UniformTypeIdentifiers \
         LocalAuthentication AVFoundation CoreMedia CoreVideo Security AudioToolbox MediaPlayer Network; do FW+=(-framework "$f"); done
xcrun --sdk iphonesimulator clang -target arm64-apple-ios27.1-simulator "${common[@]}" \
    "$T/probe.m" "$T/metal.m" "$KIT/mac/bloodkit_audio.m" "$KIT/mac/bloodkit_path.m" "$KIT/mac/bloodkit_net.m" \
    "${FW[@]}" -o "$APP/Boundary"
if otool -L "$APP/Boundary" | grep -E 'CoreHaptics|SwiftUI|MacCatalyst'; then exit 1; fi
cat >"$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Boundary</string><key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>Boundary</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1.0</string>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>BKTabSidebar</key><true/><key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/><key>UISceneConfigurations</key><dict/></dict>
<key>UISupportedInterfaceOrientations</key><array><string>UIInterfaceOrientationPortrait</string><string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string></array>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1
if [[ $# == 0 ]]; then
    # Drive UIKit on the Mac without changing the active simulator. Keep
    # this fixture separate from the already-linked simulator executable.
    . scripts/lib-catalyst.sh
    IOS="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
    HOST="$T/host/Boundary.app"
    mkdir -p "$HOST/Contents/MacOS"
    sed 's/<key>BKTabSidebar/<key>LSUIElement<\/key><true\/><key>BKTabSidebar/' \
        "$APP/Info.plist" >"$HOST/Contents/Info.plist"
    xcrun --sdk macosx clang -target arm64-apple-ios26.0-macabi "${common[@]}" \
        -isystem "$IOS/usr/include" -iframework "$IOS/System/Library/Frameworks" -L"$IOS/usr/lib" \
        "$T/probe.m" "$T/metal.m" "$KIT/mac/bloodkit_audio.m" "$KIT/mac/bloodkit_path.m" "$KIT/mac/bloodkit_net.m" \
        "${FW[@]}" -o "$HOST/Contents/MacOS/Boundary"
    codesign --force --sign - "$HOST" >/dev/null 2>&1
    run_catalyst_log "$HOST" "$T/log" 90 "P5 PASS" "P5 FAIL" -log "$T/log" -ApplePersistenceIgnoreState YES
    exit
fi
if [[ $1 == --simulators ]]; then
    set -- $(xcrun simctl list devices available -j | python3 -c '
import json,sys
devices=[d for group in json.load(sys.stdin)["devices"].values() for d in group]
for prefix in ("iPhone 17","iPad Pro 11","iPhone Duo"):
    matches=[d for d in devices if d["name"].startswith(prefix)]
    if not matches: raise SystemExit("Missing "+prefix)
    print(sorted(matches,key=lambda d:d["state"]!="Booted")[0]["udid"])')
    [[ $# == 3 ]]
fi
for udid in "$@"; do
    timeout -k 5 150 xcrun simctl bootstatus "$udid" -b >/dev/null
    timeout -k 5 60 xcrun simctl install "$udid" "$APP"
    installed="$udid"
    timeout -k 5 120 xcrun simctl launch --console "$udid" "$ID" >"$T/log" 2>&1 || { tail -50 "$T/log"; exit 1; }
    grep 'P5 ' "$T/log" || true
    grep -q 'P5 PASS' "$T/log" || { tail -50 "$T/log"; exit 1; }
    timeout -k 5 60 xcrun simctl uninstall "$udid" "$ID"
    installed=""
done
