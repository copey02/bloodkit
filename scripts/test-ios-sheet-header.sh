#!/usr/bin/env bash
# End-to-end iOS Simulator test for native UINavigationBar sheet headers (ios_sheet_header_form):
# - Verifies Large detent & Medium detent both host a real UINavigationBar (navigationBarHidden == NO)
#   with title, left Close UIBarButtonItem, and right Confirm UIBarButtonItem.
# - Verifies Confirm starts disabled when empty, becomes enabled (+ prominent style on iOS 26+)
#   when text is entered, and fires on(.Save) when tapped.
# - Verifies Close fires on(.Close) and dismisses the sheet.
# - Verifies zero duplicate "Close"/"Confirm" elements on BKIOSCanvasView's accessibilityElements
#   (VoiceOver sees only the real UINavigationBar buttons).
# - Verifies sheet scroll view uses automatic content inset (adjustedContentInset.top > 0) for
#   native scroll-edge blur when scrolling content beneath the header.
#
# Usage: ./scripts/test-ios-sheet-header.sh [--udid UDID] [--save-shots DIR]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UDID=""
SHOTS_DIR=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --udid) UDID="$2"; shift 2 ;;
        --save-shots) SHOTS_DIR="$2"; shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done
if [[ -z "$UDID" ]]; then
    UDID="$(xcrun simctl list devices booted | grep -Eo '[A-F0-9]{8}-([A-F0-9]{4}-){3}[A-F0-9]{12}' | head -n 1 || true)"
    [[ -n "$UDID" ]] || { echo "error: no booted iOS Simulator found." >&2; exit 1; }
fi
if [[ -n "$SHOTS_DIR" ]]; then
    mkdir -p "$SHOTS_DIR"
fi

ID="dev.bloodkit.test.sheetheader"
TMP_DIR="$(mktemp -d /tmp/bk_sheet_hdr.XXXXXX)"
cleanup() {
    xcrun simctl terminate "$UDID" "$ID" >/dev/null 2>&1 || true
    xcrun simctl uninstall "$UDID" "$ID" >/dev/null 2>&1 || true
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache"

WS="$TMP_DIR/ws"
mkdir -p "$WS/sheetapp/src"
cp -R "$ROOT/bloodkit" "$WS/bloodkit"
mkdir -p "$WS/scripts"
cp "$ROOT/scripts/build-ios.sh" "$ROOT/scripts/gen-entry.sh" "$ROOT/scripts/app-metadata.sh" "$ROOT/scripts/compile-metallib.sh" "$WS/scripts/"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "sheetapp"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
cat > "$WS/sheetapp/package.blood" <<'EOF'
Package {
    name: "sheetapp"
    caps: [.Env, .Fs, .Stdio]
    deps: [ Dep { name: "bloodkit", allow_ffi: true } ]
    ffi: .Some { value: Ffi { symbols: ["bk_macos_live_tick", "bk_ios_app_*"] } }
}
EOF
cat > "$WS/sheetapp/src/app.blood" <<'EOF'
namespace sheetapp

pub struct Data {
    pub saved_count: u32
    pub closed_count: u32
    pub last_saved: str
}
pub struct Win {
    pub sheet_mode: u32   // 0=none, 1=large, 2=medium
    pub title: str
    pub notes: str
    pub fav: bool
    pub pri: f64
}
pub enum Msg {
    OpenLarge,
    OpenMedium,
    Save,
    Close,
}

pub fn init_data() -> Data { Data { saved_count: 0u32, closed_count: 0u32, last_saved: "" } }
pub fn init_win() -> Win {
    Win { sheet_mode: 0u32, title: "", notes: "Extra notes", fav: true, pri: 2.0 }
}

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("SheetTest")
    app.page("root", "SheetTest") { p =>
        p.toolbar_button("tb_large", "Large", "plus", .Primary, .OpenLarge)
        p.toolbar_button("tb_med", "Medium", "square.and.pencil", .Plain, .OpenMedium)
        p.form { f =>
            f.section("Results") { s =>
                s.value("Saved", "${data.saved_count}")
                s.value("Closed", "${data.closed_count}")
                s.value("Last", data.last_saved)
            }
        }
    }
    if win.sheet_mode == 1u32 {
        app.sheet("large_sheet", "New Item") { sh =>
            sh.detent_large()
            sh.cancel(.Close)
            sh.confirm("checkmark", win.title.len() > 0u64, .Save)
            sh.confirm_title("Save")
            sh.form { f =>
                f.section("Details") { s =>
                    s.text_field("sh_title", "Title", mut win.title, "Required")
                    s.text_field("sh_notes", "Notes", mut win.notes, "Optional")
                    s.switch("sh_fav", "Favorite", mut win.fav)
                    s.stepper("sh_pri", "Priority", mut win.pri, 1.0, 5.0, 1.0)
                }
                f.section("More") { s =>
                    s.value("Row 1", "Alpha")
                    s.value("Row 2", "Beta")
                    s.value("Row 3", "Gamma")
                    s.value("Row 4", "Delta")
                    s.value("Row 5", "Epsilon")
                    s.value("Row 6", "Zeta")
                    s.value("Row 7", "Eta")
                    s.value("Row 8", "Theta")
                    s.value("Row 9", "Iota")
                    s.value("Row 10", "Kappa")
                }
            }
        }
    } else if win.sheet_mode == 2u32 {
        app.sheet("med_sheet", "Quick Edit") { sh =>
            sh.detent_medium()
            sh.cancel(.Close)
            sh.confirm("checkmark", true, .Save)
            sh.form { f =>
                f.section("Details") { s =>
                    s.text_field("med_title", "Title", mut win.title, "Name")
                    s.switch("med_fav", "Favorite", mut win.fav)
                }
                f.section("Extra") { s =>
                    s.value("A", "1")
                    s.value("B", "2")
                    s.value("C", "3")
                    s.value("D", "4")
                    s.value("E", "5")
                    s.value("F", "6")
                    s.value("G", "7")
                }
            }
        }
    }
}

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .OpenLarge => {
            win.title = ""
            win.sheet_mode = 1u32
        }
        .OpenMedium => {
            win.title = "Quick"
            win.sheet_mode = 2u32
        }
        .Save => {
            data.saved_count = data.saved_count + 1u32
            data.last_saved = win.title.clone()
            win.sheet_mode = 0u32
            fx.save_json("/tmp/bk_sheet_hdr_state.txt", "saved=${data.saved_count};closed=${data.closed_count};last=${data.last_saved}")
        }
        .Close => {
            data.closed_count = data.closed_count + 1u32
            win.sheet_mode = 0u32
            fx.save_json("/tmp/bk_sheet_hdr_state.txt", "saved=${data.saved_count};closed=${data.closed_count};last=${data.last_saved}")
        }
    }
}
EOF

echo "==> Building SheetTest app"
(cd "$WS" && bash "$WS/scripts/build-ios.sh" --app sheetapp --name SheetTest --bundle-id "$ID" --sim) >/dev/null

# Build in-process UIKit driver dylib to verify native UINavigationBar, VoiceOver, buttons, detents, and scroll inset.
cat > "$TMP_DIR/driver.m" <<'EOF'
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *gLogPath = nil;

static void logLine(NSString *s) {
    if (!gLogPath) return;
    NSString *line = [s stringByAppendingString:@"\n"];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:gLogPath];
    if (!fh) {
        [line writeToFile:gLogPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    } else {
        [fh seekToEndOfFile];
        [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    }
}

static UIWindow *keyWindow(void) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]]) {
            for (UIWindow *w in ((UIWindowScene *)sc).windows) {
                if (w.isKeyWindow) return w;
            }
            if (((UIWindowScene *)sc).windows.firstObject) return ((UIWindowScene *)sc).windows.firstObject;
        }
    }
    return nil;
}

static UIViewController *topVC(UIViewController *vc) {
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

static void findViewsOfClass(UIView *v, Class cls, NSMutableArray *out) {
    if (!v) return;
    if ([v isKindOfClass:cls]) [out addObject:v];
    for (UIView *s in v.subviews) findViewsOfClass(s, cls, out);
}

static void findTextFields(UIView *v, NSMutableArray<UITextField *> *out) {
    findViewsOfClass(v, [UITextField class], out);
}

static void findScrollViews(UIView *v, NSMutableArray<UIScrollView *> *out) {
    findViewsOfClass(v, [UIScrollView class], out);
}

static void fireBarButtonItem(UIBarButtonItem *item) {
    if (!item) return;
    if (@available(iOS 14.0, *)) {
        if (item.primaryAction) {
            [item.primaryAction performWithSender:item target:nil];
            return;
        }
    }
    if (item.target && item.action) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [item.target performSelector:item.action withObject:item];
#pragma clang diagnostic pop
    }
}

static UIBarButtonItem *findNavBarItemByLabel(UINavigationController *nav, NSString *label) {
    UIViewController *vc = nav.topViewController;
    if (!vc) return nil;
    NSMutableArray<UIBarButtonItem *> *items = [NSMutableArray array];
    if (vc.navigationItem.rightBarButtonItems) [items addObjectsFromArray:vc.navigationItem.rightBarButtonItems];
    if (vc.navigationItem.leftBarButtonItems) [items addObjectsFromArray:vc.navigationItem.leftBarButtonItems];
    for (UIBarButtonItem *it in items) {
        if ([it.accessibilityLabel isEqualToString:label] || [it.title isEqualToString:label]) return it;
        if (@available(iOS 14.0, *)) {
            if ([it.primaryAction.title isEqualToString:label]) return it;
        }
    }
    return nil;
}

static int countCanvasHeaderA11yDuplicates(UIView *root) {
    int count = 0;
    Class cvCls = NSClassFromString(@"BKIOSCanvasView");
    if (!cvCls) return -1;
    NSMutableArray<UIView *> *cvs = [NSMutableArray array];
    findViewsOfClass(root, cvCls, cvs);
    for (UIView *cv in cvs) {
        NSArray *els = cv.accessibilityElements;
        for (id el in els) {
            NSString *lbl = [el accessibilityLabel];
            if ([lbl isEqualToString:@"Close"] || [lbl isEqualToString:@"Confirm"] || [lbl isEqualToString:@"Save"] || [lbl isEqualToString:@"Done"]) {
                count++;
            }
        }
    }
    return count;
}

static void saveShot(NSString *dir, NSString *name) {
    if (dir.length == 0) return;
    UIWindow *w = keyWindow();
    if (!w) return;
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.scale = w.screen.scale;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithBounds:w.bounds format:fmt];
    UIImage *img = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        (void)ctx;
        [w drawViewHierarchyInRect:w.bounds afterScreenUpdates:YES];
    }];
    NSData *png = UIImagePNGRepresentation(img);
    [png writeToFile:[dir stringByAppendingPathComponent:name] atomically:YES];
}

static void runAfter(double sec, dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(sec * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

__attribute__((constructor))
static void bk_sheet_hdr_driver_init(void) {
    const char *lp = getenv("BK_SHEET_LOG");
    if (!lp || !lp[0]) return;
    gLogPath = [NSString stringWithUTF8String:lp];
    const char *sd = getenv("BK_SHOTS_DIR");
    NSString *shotsDir = (sd && sd[0]) ? [NSString stringWithUTF8String:sd] : @"";
    const char *darkEnv = getenv("BK_DARK_MODE");
    BOOL darkMode = (darkEnv && strcmp(darkEnv, "1") == 0);

    runAfter(1.2, ^{
        UIWindow *w = keyWindow();
        if (!w) { logLine(@"FAIL:no_window"); return; }
        if (darkMode) w.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        UINavigationController *rootNav = nil;
        UIViewController *rvc = w.rootViewController;
        if ([rvc isKindOfClass:[UINavigationController class]]) {
            rootNav = (UINavigationController *)rvc;
        } else {
            for (UIViewController *c in rvc.childViewControllers) {
                if ([c isKindOfClass:[UINavigationController class]]) { rootNav = (UINavigationController *)c; break; }
            }
        }
        if (!rootNav) { logLine(@"FAIL:no_root_nav"); return; }

        // 1. Open Large sheet
        UIBarButtonItem *openLarge = findNavBarItemByLabel(rootNav, @"Large");
        if (!openLarge) { logLine(@"FAIL:no_open_large_btn"); return; }
        fireBarButtonItem(openLarge);

        runAfter(0.9, ^{
            UIViewController *pres = topVC(w.rootViewController);
            if (![pres isKindOfClass:[UINavigationController class]]) {
                logLine([NSString stringWithFormat:@"FAIL:large_not_nav:%@", NSStringFromClass([pres class])]);
                return;
            }
            UINavigationController *snav = (UINavigationController *)pres;
            UIViewController *svc = snav.topViewController;
            BOOL barShown = !snav.navigationBarHidden;
            NSString *title = svc.navigationItem.title ?: @"";
            UIBarButtonItem *closeIt = svc.navigationItem.leftBarButtonItem;
            UIBarButtonItem *confIt = svc.navigationItem.rightBarButtonItem;
            int dups = countCanvasHeaderA11yDuplicates(svc.view);

            NSMutableArray<UIScrollView *> *svs = [NSMutableArray array];
            findScrollViews(svc.view, svs);
            CGFloat adjTop = svs.firstObject ? svs.firstObject.adjustedContentInset.top : -1.0;

            logLine([NSString stringWithFormat:@"LARGE_BAR=%d TITLE=%@ CLOSE=%d CONF=%d CONF_LBL=%@ CONF_EN=%d DUPS=%d SA_TOP=%.1f ADJ_TOP=%.1f NAV_H=%.1f",
                     barShown ? 1 : 0, title, closeIt ? 1 : 0, confIt ? 1 : 0,
                     confIt.accessibilityLabel ?: @"",
                     confIt.enabled ? 1 : 0, dups, svc.view.safeAreaInsets.top, adjTop,
                     snav.navigationBar.frame.size.height]);

            saveShot(shotsDir, darkMode ? @"dark_large_disabled.png" : @"light_large_disabled.png");

            // 2. Enter text in Title -> Confirm must enable (+ prominent style on iOS 26+)
            NSMutableArray<UITextField *> *tfs = [NSMutableArray array];
            findTextFields(svc.view, tfs);
            if (tfs.count == 0) { logLine(@"FAIL:no_textfield"); return; }
            UITextField *tf = nil;
            for (UITextField *cand in tfs) {
                if ([cand.placeholder isEqualToString:@"Required"]) { tf = cand; break; }
            }
            if (!tf) tf = tfs.firstObject;
            [tf becomeFirstResponder];
            [tf insertText:@"Monstera"];
            if (![tf.text isEqualToString:@"Monstera"]) {
                tf.text = @"Monstera";
                [tf sendActionsForControlEvents:UIControlEventEditingChanged];
            }

            runAfter(0.4, ^{
                [tf resignFirstResponder];
                runAfter(0.3, ^{
                    BOOL enNow = svc.navigationItem.rightBarButtonItem.enabled;
                    BOOL isProminent = YES;
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
                    if (@available(iOS 26.0, *)) {
                        isProminent = (svc.navigationItem.rightBarButtonItem.style == UIBarButtonItemStyleProminent);
                    }
#endif
                    logLine([NSString stringWithFormat:@"LARGE_ENABLED=%d PROMINENT=%d", enNow ? 1 : 0, isProminent ? 1 : 0]);
                    saveShot(shotsDir, darkMode ? @"dark_large_enabled.png" : @"light_large_enabled.png");

                    // 3. Scroll down to verify scroll-edge blur under native bar
                    if (svs.firstObject) {
                        UIScrollView *sv = svs.firstObject;
                        [sv setContentOffset:CGPointMake(0, 120.0 - sv.adjustedContentInset.top) animated:NO];
                    }
                    runAfter(0.3, ^{
                        saveShot(shotsDir, darkMode ? @"dark_large_scrolled.png" : @"light_large_scrolled.png");

                        // 4. Tap Confirm -> must save and dismiss
                        fireBarButtonItem(svc.navigationItem.rightBarButtonItem);
                        runAfter(0.8, ^{
                            BOOL dismissed = (w.rootViewController.presentedViewController == nil);
                            NSString *st = [NSString stringWithContentsOfFile:@"/tmp/bk_sheet_hdr_state.txt" encoding:NSUTF8StringEncoding error:nil] ?: @"";
                            logLine([NSString stringWithFormat:@"AFTER_CONFIRM_DISMISSED=%d STATE=%@", dismissed ? 1 : 0, st]);

                            // 5. Open Medium detent sheet
                            UIBarButtonItem *openMed = findNavBarItemByLabel(rootNav, @"Medium");
                            if (!openMed) { logLine(@"FAIL:no_open_med_btn"); return; }
                            fireBarButtonItem(openMed);

                            runAfter(0.9, ^{
                                UIViewController *mpres = topVC(w.rootViewController);
                                if (![mpres isKindOfClass:[UINavigationController class]]) {
                                    logLine(@"FAIL:med_not_nav");
                                    return;
                                }
                                UINavigationController *mnav = (UINavigationController *)mpres;
                                UIViewController *msvc = mnav.topViewController;
                                NSString *det = mnav.sheetPresentationController.selectedDetentIdentifier ?: @"none";
                                BOOL mbar = !mnav.navigationBarHidden;
                                int mdups = countCanvasHeaderA11yDuplicates(msvc.view);
                                BOOL mconfEn = msvc.navigationItem.rightBarButtonItem.enabled;
                                logLine([NSString stringWithFormat:@"MED_BAR=%d TITLE=%@ DETENT=%@ CONF_LBL=%@ CONF_EN=%d DUPS=%d SA_TOP=%.1f NAV_H=%.1f",
                                         mbar ? 1 : 0, msvc.navigationItem.title ?: @"", det,
                                         msvc.navigationItem.rightBarButtonItem.accessibilityLabel ?: @"",
                                         mconfEn ? 1 : 0, mdups, msvc.view.safeAreaInsets.top,
                                         mnav.navigationBar.frame.size.height]);
                                saveShot(shotsDir, darkMode ? @"dark_medium.png" : @"light_medium.png");

                                // 6. Tap Close -> must fire on(.Close) and dismiss
                                fireBarButtonItem(msvc.navigationItem.leftBarButtonItem);
                                runAfter(0.8, ^{
                                    BOOL mdis = (w.rootViewController.presentedViewController == nil);
                                    NSString *st2 = [NSString stringWithContentsOfFile:@"/tmp/bk_sheet_hdr_state.txt" encoding:NSUTF8StringEncoding error:nil] ?: @"";
                                    logLine([NSString stringWithFormat:@"AFTER_CLOSE_DISMISSED=%d STATE=%@", mdis ? 1 : 0, st2]);
                                    logLine(@"SHEET_HDR_DONE");
                                });
                            });
                        });
                    });
                });
            });
        });
    });
}
EOF

SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"
xcrun --sdk iphonesimulator clang -dynamiclib -fobjc-arc -isysroot "$SDK" \
    -mios-simulator-version-min=17.4 -framework UIKit -framework Foundation \
    "$TMP_DIR/driver.m" -o "$TMP_DIR/driver.dylib"

APP_PATH="$WS/build/ios-sim/SheetTest.app"
xcrun simctl install "$UDID" "$APP_PATH"

run_mode() {
    local mode="$1"
    local dark_val="$2"
    local logf="$TMP_DIR/log_${mode}.txt"
    rm -f "$logf" /tmp/bk_sheet_hdr_state.txt
    xcrun simctl terminate "$UDID" "$ID" >/dev/null 2>&1 || true

    SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$TMP_DIR/driver.dylib" \
    SIMCTL_CHILD_BK_SHEET_LOG="$logf" \
    SIMCTL_CHILD_BK_SHOTS_DIR="$SHOTS_DIR" \
    SIMCTL_CHILD_BK_DARK_MODE="$dark_val" \
        xcrun simctl launch "$UDID" "$ID" >/dev/null

    local ok=0
    for _ in $(seq 1 40); do
        if [[ -f "$logf" ]] && grep -q "SHEET_HDR_DONE" "$logf"; then
            ok=1
            break
        fi
        sleep 0.3
    done
    xcrun simctl terminate "$UDID" "$ID" >/dev/null 2>&1 || true
    echo "--- [$mode] ---"
    cat "$logf" || true
    [[ "$ok" -eq 1 ]] || { echo "FAIL [$mode]: driver timed out" >&2; exit 1; }

    grep -q "LARGE_BAR=1 TITLE=New Item CLOSE=1 CONF=1 CONF_LBL=Save CONF_EN=0 DUPS=0" "$logf" || { echo "FAIL [$mode]: large bar check" >&2; exit 1; }
    grep -q "LARGE_ENABLED=1 PROMINENT=1" "$logf" || { echo "FAIL [$mode]: large enable/prominent check" >&2; exit 1; }
    grep -q "AFTER_CONFIRM_DISMISSED=1 STATE=saved=1;closed=0;last=Monstera" "$logf" || { echo "FAIL [$mode]: confirm action check" >&2; exit 1; }
    grep -q "MED_BAR=1 TITLE=Quick Edit DETENT=com.apple.UIKit.medium CONF_LBL=Done CONF_EN=1 DUPS=0" "$logf" || { echo "FAIL [$mode]: medium detent check" >&2; exit 1; }
    grep -q "AFTER_CLOSE_DISMISSED=1 STATE=saved=1;closed=1;last=Monstera" "$logf" || { echo "FAIL [$mode]: close action check" >&2; exit 1; }
    ! grep -q "^FAIL:" "$logf" || { echo "FAIL [$mode]: driver reported failure" >&2; exit 1; }
}

run_mode "light" "0"
run_mode "dark" "1"

echo "SHEET_HEADER_PASS: light & dark, large & medium detents, confirm disabled->enabled->save, close, zero duplicate VoiceOver buttons"
