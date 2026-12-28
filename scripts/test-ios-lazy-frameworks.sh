#!/usr/bin/env bash
# Verifies that BloodKit omits SafariServices, PhotosUI and MediaPlayer from the link
# and opens them only on first use, even if UIKit already loaded them for accessibility,
# and that opening a URL (SFSafariViewController + Done delegate, twice),
# picking a photo (PHPickerViewController + Cancel + Pick delegate delivering a file, twice),
# and Now Playing / Media Commands (MediaPlayer) all load lazily and work cleanly on iOS Simulator.
#
# Usage: ./scripts/test-ios-lazy-frameworks.sh [--udid UDID | --build-only DIR]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"
UDID="" BUILD=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --udid|--build-only)
            [[ -n "${2:-}" && "$2" != --* ]] || { echo "$1 needs a value" >&2; exit 2; }
            if [[ "$1" == --udid ]]; then UDID="$2"; else BUILD="$2"; fi
            shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done
if [[ -n "$BUILD" && -n "$UDID" ]]; then echo "Choose --udid or --build-only." >&2; exit 2; fi
if [[ -z "$UDID" && -z "$BUILD" ]]; then
    UDID="$(xcrun simctl list devices booted | grep -Eo '[A-F0-9]{8}-([A-F0-9]{4}-){3}[A-F0-9]{12}' | head -n 1 || true)"
    [[ -n "$UDID" ]] || { echo "error: no booted iOS Simulator found." >&2; exit 1; }
fi

ID="dev.bloodkit.test.lazyfw"
TMP_DIR="$(mktemp -d /tmp/bk_lazy_fw.XXXXXX)"
INSTALLED=0
cleanup() {
    if [[ "$INSTALLED" -eq 1 ]]; then
        xcrun simctl terminate "$UDID" "$ID" >/dev/null 2>&1 || true
        xcrun simctl uninstall "$UDID" "$ID" >/dev/null 2>&1 || true
    fi
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache"

# 1. Build a real BloodKit app via build-ios.sh --sim (no SafariServices/PhotosUI/MediaPlayer)
WS="$TMP_DIR/ws"
mkdir -p "$WS/lazyapp/src"
cp -R "$ROOT/bloodkit" "$WS/bloodkit"
TOOLCHAIN="$("$ROOT/scripts/workspace-toolchain.sh")"
printf 'Workspace {\n    toolchain: "%s"\n    members: ["bloodkit", "lazyapp"]\n}\n' "$TOOLCHAIN" > "$WS/workspace.blood"
cat > "$WS/lazyapp/package.blood" <<'EOF'
Package {
    name: "lazyapp"
    caps: [.Env, .Fs, .Stdio]
    deps: [ Dep { name: "bloodkit", allow_ffi: true } ]
    ffi: .Some { value: Ffi { symbols: ["bk_macos_live_tick", "bk_ios_app_*"] } }
}
EOF
cat > "$WS/lazyapp/src/app.blood" <<'EOF'
namespace lazyapp

pub struct Data {
    pub picked_count: u32
    pub last_picked: str
}
pub struct Win { pub dummy: u32 }
pub enum Msg {
    OpenUrl,
    PickPhoto,
    GotPhoto(str),
}

pub fn init_data() -> Data { Data { picked_count: 0u32, last_picked: "" } }
pub fn init_win() -> Win { Win { dummy: 0u32 } }

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    let _ = win
    if app.photo_picked("p") is .Some(path) {
        app.emit(.GotPhoto(path))
    }
    app.title("LazyFW")
    app.page("root", "LazyFW") { p =>
        p.toolbar_button("tb_url", "OpenURL", "safari", .Plain, .OpenUrl)
        p.toolbar_button("tb_pic", "PickPhoto", "photo", .Plain, .PickPhoto)
        p.form { f =>
            f.section("Status") { s =>
                s.value("Picked", "${data.picked_count}")
                s.value("Path", data.last_picked)
            }
        }
    }
}

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    let _ = win
    match msg {
        .OpenUrl => fx.open_url("https://example.com"),
        .PickPhoto => fx.pick_photo("p"),
        .GotPhoto(path) => {
            data.picked_count = data.picked_count + 1u32
            data.last_picked = path.clone()
            fx.save_json("/tmp/bk_lazy_fw_picked.txt", path)
        }
    }
}
EOF

echo "[1/4] Checking build-ios.sh --sim output with otool -L ..."
mkdir -p "$WS/scripts"
cp "$ROOT/scripts/build-ios.sh" "$ROOT/scripts/gen-entry.sh" "$ROOT/scripts/app-metadata.sh" "$ROOT/scripts/compile-metallib.sh" "$WS/scripts/"
(cd "$WS" && "$WS/scripts/build-ios.sh" --app "$WS/lazyapp" --name LazyApp --display-name "LazyApp" \
    --bundle-id "$ID" --sim >/dev/null)

OUT_SIM="$WS/build/ios-sim"
BUILT_BIN="$OUT_SIM/LazyApp.app/LazyApp"
OTOOL_OUT="$(otool -L "$BUILT_BIN")"
for fw in SafariServices PhotosUI MediaPlayer; do
    if grep -q "$fw" <<< "$OTOOL_OUT"; then
        echo "FAIL: $fw still linked in $BUILT_BIN!" >&2
        echo "$OTOOL_OUT" >&2
        exit 1
    fi
done
echo "PASS: otool -L confirms SafariServices, PhotosUI, and MediaPlayer are absent from LazyApp"

# 2. Verify an app whose custom script STILL passes -framework SafariServices -framework PhotosUI -framework MediaPlayer still links cleanly
echo "[2/4] Verifying backward-compatible linking when custom scripts still pass those flags ..."
xcrun --sdk iphonesimulator clang -arch arm64 -target arm64-apple-ios17.4-simulator -fobjc-arc -O2 -Wl,-dead_strip \
    "$OUT_SIM/bloodkit_uikit.o" \
    "$OUT_SIM/bloodkit_metal.o" \
    "$OUT_SIM/bloodkit_audio.o" \
    "$OUT_SIM/bloodkit_net.o" \
    "$OUT_SIM/bloodkit_path.o" \
    "$OUT_SIM/libapp.a" \
    -framework UIKit -framework Foundation -framework Network -framework Metal -framework QuartzCore \
    -framework CoreText -framework CoreGraphics -framework ImageIO -framework UniformTypeIdentifiers \
    -framework Security -framework UserNotifications -framework LocalAuthentication \
    -framework SafariServices -framework PhotosUI -framework MediaPlayer \
    -framework AVFoundation -framework AVFAudio -framework CoreVideo -framework CoreMedia \
    -o "$TMP_DIR/LegacyLinkCheck"
echo "PASS: custom link command with explicit -framework SafariServices/PhotosUI/MediaPlayer succeeds"

# 3. Build simulator test harness linked WITHOUT SafariServices/PhotosUI/MediaPlayer
echo "[3/4] Building simulator test for first use of Safari, Photos and MediaPlayer ..."
# Keep the shipping binary and the legacy link check above unmodified. Intercept dlopen
# only in the test copies of the host objects. UIKit and the harness use the system loader.
HOST=()
for src in ios/bloodkit_uikit.m mac/bloodkit_{metal,audio,net,path,dev}.m; do
    obj="$TMP_DIR/$(basename "$src" .m).o"
    xcrun --sdk iphonesimulator clang -arch arm64 -target arm64-apple-ios17.4-simulator -std=c23 -fobjc-arc -O2 \
        -Wall -Wextra -Werror -Wno-c23-extensions -Ddlopen=bk_test_dlopen -I"$WS/bloodkit/mac" \
        -c "$WS/bloodkit/$src" -o "$obj"
    HOST+=("$obj")
done
cat > "$TMP_DIR/harness.m" <<'EOF'
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/message.h>
#include "bloodkit_abi.h"
#include <dlfcn.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static NSString *g_logPath = nil;
static int g_fail = 0;
typedef struct {
    atomic_bool requested;
    atomic_uint calls;
} Framework;
static Framework safari, photos, media;
static atomic_bool premature, failed;

void *bk_test_dlopen(const char *path, int mode) {
    Framework *fw = NULL;
    if (path) {
        const char *name = strrchr(path, '/');
        name = name ? name + 1 : path;
        if (!strcmp(name, "SafariServices")) fw = &safari;
        if (!strcmp(name, "PhotosUI")) fw = &photos;
        if (!strcmp(name, "MediaPlayer")) fw = &media;
    }
    if (fw) {
        if (!atomic_load(&fw->requested)) atomic_store(&premature, true);
        atomic_fetch_add(&fw->calls, 1);
    }
    void *handle = dlopen(path, mode);
    if (fw && !handle) atomic_store(&failed, true);
    return handle;
}

static void logLine(NSString *s) {
    FILE *f = fopen(g_logPath.UTF8String, "a");
    if (f) { fprintf(f, "%s\n", s.UTF8String); fflush(f); fclose(f); }
}

static void check(BOOL cond, NSString *msg) {
    if (cond) {
        logLine([NSString stringWithFormat:@"PASS: %@", msg]);
    } else {
        g_fail++;
        logLine([NSString stringWithFormat:@"FAIL: %@", msg]);
    }
}

static void checkOpens(NSString *stage, unsigned s, unsigned p, unsigned m) {
    unsigned sf = atomic_load(&safari.calls), ph = atomic_load(&photos.calls), mp = atomic_load(&media.calls);
    check(sf == s && ph == p && mp == m, [NSString stringWithFormat:
        @"%@, host opens of SafariServices/PhotosUI/MediaPlayer %u/%u/%u (expected %u/%u/%u)",
        stage, sf, ph, mp, s, p, m]);
}

static void onMain(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }

static UIWindow *mainWin(void) {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w.rootViewController) return w;
    }
    return nil;
}

static void findVCs(UIViewController *vc, Class cls, NSMutableArray *out) {
    if (!vc) return;
    if ([vc isKindOfClass:cls]) [out addObject:vc];
    for (UIViewController *c in vc.childViewControllers) findVCs(c, cls, out);
}

static void pressToolbar(NSString *label, Framework *fw) {
    onMain(^{
        NSMutableArray *navs = [NSMutableArray array];
        findVCs(mainWin().rootViewController, UINavigationController.class, navs);
        UINavigationController *nav = navs.firstObject;
        for (UIBarButtonItem *b in nav.topViewController.navigationItem.rightBarButtonItems) {
            NSString *t = b.accessibilityLabel ?: b.title ?: b.primaryAction.title;
            if ([t isEqualToString:label] && b.primaryAction) {
                atomic_store(&fw->requested, true);
                [b.primaryAction performWithSender:b target:nil];
                return;
            }
        }
        check(NO, [NSString stringWithFormat:@"found toolbar button %@", label]);
    });
}

static UIViewController *topPresented(void) {
    __block UIViewController *p = nil;
    onMain(^{
        UIViewController *cur = mainWin().rootViewController;
        while (cur.presentedViewController) cur = cur.presentedViewController;
        if (cur != mainWin().rootViewController) p = cur;
    });
    return p;
}

static UIViewController *waitPresented(NSString *className) {
    for (int i = 0; i < 60; i++) {
        UIViewController *p = topPresented();
        if (p && [NSStringFromClass(p.class) isEqualToString:className]) return p;
        usleep(50000);
    }
    return topPresented();
}

static void waitDismissed(void) {
    for (int i = 0; i < 60; i++) {
        if (!topPresented()) return;
        usleep(50000);
    }
}

@interface FakePickerResult : NSObject
@property (nonatomic, strong) NSItemProvider *itemProvider;
@end
@implementation FakePickerResult
@end

static void runChecks(void) {
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    NSUInteger idx = [args indexOfObject:@"--log"];
    g_logPath = (idx != NSNotFound && idx + 1 < args.count) ? args[idx + 1] : @"/tmp/bk_lazy_fw.log";
    unlink("/tmp/bk_lazy_fw_picked.txt");
    usleep(800000);

    // UIKit's accessibility bundle can bring in all three even in a plain UIKit app.
    // Class availability describes the whole process. The counts below belong to BloodKit.
    onMain(^{
        logLine([NSString stringWithFormat:@"INFO: classes already present at launch, Safari %d Photos %d Media %d",
            NSClassFromString(@"SFSafariViewController") != Nil, NSClassFromString(@"PHPickerViewController") != Nil,
            NSClassFromString(@"MPNowPlayingInfoCenter") != Nil]);
    });
    checkOpens(@"launch", 0, 0, 0);

    // 1. Open URL via fx.open_url -> SFSafariViewController, TWICE, verifying delegate responds to Done
    for (int round = 1; round <= 2; round++) {
        pressToolbar(@"OpenURL", &safari);
        UIViewController *sf = waitPresented(@"SFSafariViewController");
        check(sf != nil && [NSStringFromClass(sf.class) isEqualToString:@"SFSafariViewController"],
              [NSString stringWithFormat:@"round %d: SFSafariViewController presented", round]);
        __block BOOL delOk = NO;
        onMain(^{
            id del = [sf valueForKey:@"delegate"];
            delOk = (del != nil && [del respondsToSelector:NSSelectorFromString(@"safariViewControllerDidFinish:")]);
            if (delOk) {
                ((void (*)(id, SEL, id))objc_msgSend)(del, NSSelectorFromString(@"safariViewControllerDidFinish:"), sf);
            }
            [sf dismissViewControllerAnimated:NO completion:nil];
        });
        waitDismissed();
        check(delOk && topPresented() == nil,
              [NSString stringWithFormat:@"round %d: SFSafariViewControllerDelegate answered Done & dismissed", round]);
        checkOpens(@"after opening a URL", 1, 0, 0);
        usleep(200000);
    }

    // 2a. Pick photo #1: Cancel (empty results -> delegate dismisses cleanly)
    pressToolbar(@"PickPhoto", &photos);
    UIViewController *pk1 = waitPresented(@"PHPickerViewController");
    check(pk1 != nil && [NSStringFromClass(pk1.class) isEqualToString:@"PHPickerViewController"],
          @"round 1: PHPickerViewController presented");
    __block BOOL pkDel1 = NO;
    onMain(^{
        id del = [pk1 valueForKey:@"delegate"];
        SEL sel = NSSelectorFromString(@"picker:didFinishPicking:");
        pkDel1 = (del != nil && [del respondsToSelector:sel]);
        if (pkDel1) {
            ((void (*)(id, SEL, id, id))objc_msgSend)(del, sel, pk1, @[]);
        }
    });
    waitDismissed();
    check(pkDel1 && topPresented() == nil, @"round 1: PHPickerViewControllerDelegate answered Cancel & dismissed");
    checkOpens(@"after cancelling a photo", 1, 1, 0);
    usleep(250000);

    // 2b. Pick photo #2: Deliver real PNG image via itemProvider -> verify Blood app receives photo_picked("p")!
    NSString *srcPng = [NSTemporaryDirectory() stringByAppendingPathComponent:@"lazy_src.png"];
    onMain(^{
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(16, 16)];
        NSData *png = [r PNGDataWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [[UIColor systemGreenColor] setFill];
            [ctx fillRect:CGRectMake(0, 0, 16, 16)];
        }];
        [png writeToFile:srcPng atomically:YES];
    });
    pressToolbar(@"PickPhoto", &photos);
    UIViewController *pk2 = waitPresented(@"PHPickerViewController");
    check(pk2 != nil && [NSStringFromClass(pk2.class) isEqualToString:@"PHPickerViewController"],
          @"round 2: PHPickerViewController presented");
    onMain(^{
        id del = [pk2 valueForKey:@"delegate"];
        SEL sel = NSSelectorFromString(@"picker:didFinishPicking:");
        NSItemProvider *prov = [[NSItemProvider alloc] init];
        [prov registerFileRepresentationForTypeIdentifier:UTTypeImage.identifier
                                              fileOptions:0
                                               visibility:NSItemProviderRepresentationVisibilityAll
                                              loadHandler:^NSProgress *(void (^cb)(NSURL *, BOOL, NSError *)) {
            cb([NSURL fileURLWithPath:srcPng], NO, nil);
            return nil;
        }];
        FakePickerResult *fake = [FakePickerResult new];
        fake.itemProvider = prov;
        ((void (*)(id, SEL, id, id))objc_msgSend)(del, sel, pk2, @[fake]);
    });
    waitDismissed();
    NSString *picked = nil;
    for (int i = 0; i < 60; i++) {
        picked = [NSString stringWithContentsOfFile:@"/tmp/bk_lazy_fw_picked.txt" encoding:NSUTF8StringEncoding error:nil];
        if (picked.length > 0) break;
        usleep(50000);
    }
    check(picked.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:picked],
          [NSString stringWithFormat:@"round 2: PHPickerViewControllerDelegate delivered image to Blood (%@)", picked ?: @"nil"]);
    checkOpens(@"after picking a photo", 1, 1, 0);

    // 3. Lazy MediaPlayer: bk_now_playing_set, bk_media_commands_enable, bk_now_playing_clear
    __block BOOL mpOk = NO;
    onMain(^{
        const char *title = "Blue in Green";
        const char *artist = "Miles Davis";
        const char *album = "Kind of Blue";
        bk_now_playing_clear();
        bk_media_commands_enable(1ULL, 0u);
        checkOpens(@"after cold Now Playing clear and command disable", 1, 1, 0);
        atomic_store(&media.requested, true);
        bk_now_playing_set((const uint8_t *)title, strlen(title),
                           (const uint8_t *)artist, strlen(artist),
                           (const uint8_t *)album, strlen(album),
                           NULL, 0, 337.0, 42.0, 1.0f, 1u);
        checkOpens(@"after setting Now Playing", 1, 1, 1);
        Class npCls = NSClassFromString(@"MPNowPlayingInfoCenter");
        id center = npCls ? ((id (*)(id, SEL))objc_msgSend)(npCls, NSSelectorFromString(@"defaultCenter")) : nil;
        NSDictionary *info = [center valueForKey:@"nowPlayingInfo"];
        BOOL titleMatched = [[info objectForKey:@"title"] isEqualToString:@"Blue in Green"];

        bk_media_commands_enable(1ULL, BK_MEDIA_CMD_PLAY | BK_MEDIA_CMD_PAUSE);
        Class rccCls = NSClassFromString(@"MPRemoteCommandCenter");
        id rcc = rccCls ? ((id (*)(id, SEL))objc_msgSend)(rccCls, NSSelectorFromString(@"sharedCommandCenter")) : nil;
        id playCmd = [rcc valueForKey:@"playCommand"];
        BOOL playOn = [[playCmd valueForKey:@"enabled"] boolValue];

        bk_media_commands_enable(1ULL, 0u);
        bk_now_playing_clear();
        NSDictionary *after = [center valueForKey:@"nowPlayingInfo"];
        mpOk = (npCls != Nil && titleMatched && playOn && after == nil);
    });
    check(mpOk, @"MediaPlayer lazy-loaded and set/cleared Now Playing & Remote Commands");
    checkOpens(@"after Now Playing and remote commands", 1, 1, 1);
    check(!atomic_load(&premature), @"every host open followed a request for that feature");
    check(!atomic_load(&failed), @"every host open returned a handle");

    logLine(g_fail == 0 ? @"LAZY_FW_PASS" : [NSString stringWithFormat:@"LAZY_FW_FAIL (%d)", g_fail]);
    exit(g_fail == 0 ? 0 : 1);
}

__attribute__((constructor)) static void startLazyTest(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ runChecks(); });
}
EOF

xcrun --sdk iphonesimulator clang -arch arm64 -target arm64-apple-ios17.4-simulator -std=c23 -fobjc-arc -O2 \
    -I"$WS/bloodkit/mac" -c "$TMP_DIR/harness.m" -o "$TMP_DIR/harness.o"

TEST_APP="$TMP_DIR/LazyTest.app"
cp -R "$OUT_SIM/LazyApp.app" "$TEST_APP"
xcrun --sdk iphonesimulator clang -arch arm64 -target arm64-apple-ios17.4-simulator -fobjc-arc -O2 -Wl,-dead_strip \
    "${HOST[@]}" \
    "$TMP_DIR/harness.o" \
    "$OUT_SIM/libapp.a" \
    -framework UIKit -framework Foundation -framework Network -framework Metal -framework QuartzCore \
    -framework CoreText -framework CoreGraphics -framework ImageIO -framework UniformTypeIdentifiers \
    -framework Security -framework UserNotifications -framework LocalAuthentication \
    -framework AVFoundation -framework AVFAudio -framework CoreVideo -framework CoreMedia \
    -o "$TEST_APP/LazyApp"
codesign --force --sign - "$TEST_APP" 2>/dev/null

# Double-check otool -L on the test binary too!
OTOOL_OUT="$(otool -L "$TEST_APP/LazyApp")"
if grep -Eq 'SafariServices|PhotosUI|MediaPlayer' <<< "$OTOOL_OUT"; then
    echo "FAIL: test binary unexpectedly links a lazy framework!" >&2
    exit 1
fi

if [[ -n "$BUILD" ]]; then
    mkdir -p "$BUILD"
    [[ ! -e "$BUILD/LazyTest.app" ]] || { echo "$BUILD/LazyTest.app already exists" >&2; exit 1; }
    mv "$TEST_APP" "$BUILD/"
    echo "$BUILD/LazyTest.app"
    exit 0
fi

LOG="$TMP_DIR/log.txt"
rm -f "$LOG"
xcrun simctl install "$UDID" "$TEST_APP"
INSTALLED=1
xcrun simctl launch "$UDID" "$ID" --log "$LOG" >/dev/null

for _ in $(seq 1 60); do
    grep -q '^LAZY_FW_' "$LOG" 2>/dev/null && break
    sleep 0.5
done

echo "[4/4] Simulator test output:"
cat "$LOG" 2>/dev/null || { echo "FAIL: no log written" >&2; exit 1; }
grep -q '^LAZY_FW_PASS' "$LOG"
