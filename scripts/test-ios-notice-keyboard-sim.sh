#!/usr/bin/env bash
# Checks in a real draw/on app on an iOS simulator that a notice stays above the software keyboard:
#   on a page with tabs and a player bar, for a text field and for the search field, whichever comes first;
#   in a sheet and in a full-screen cover;
#   on the page again after the cover closed with the notice on it.
# It also checks that the notice is back in its usual place once the keyboard is gone. Each notice's action, pressed by the
# test, starts the next step.
#
# Usage: ./scripts/test-ios-notice-keyboard-sim.sh [--udid UDID]
set -euo pipefail
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UDID=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --udid) UDID="${2:?--udid needs a value}"; shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done
if [[ -z "$UDID" ]]; then
    UDID="$(xcrun simctl list devices booted | grep iPhone | grep -Eo '[A-F0-9]{8}-([A-F0-9]{4}-){3}[A-F0-9]{12}' | head -n 1 || true)"
    [[ -n "$UDID" ]] || { echo "error: no booted iPhone simulator found." >&2; exit 1; }
fi

ID=dev.bloodkit.test.noticekeyboard
TMP_DIR="$(mktemp -d /tmp/bk-notice-kbd-test.XXXXXX)"
INSTALLED=0
cleanup() {
    if [[ "$INSTALLED" == 1 ]]; then
        xcrun simctl terminate "$UDID" "$ID" >/dev/null 2>&1 || true
        xcrun simctl uninstall "$UDID" "$ID" >/dev/null 2>&1 || true
    fi
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT
export BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-$TMP_DIR/cache}"
"$ROOT/scripts/new-app.sh" NoticeKeys "$ID" "$TMP_DIR/app" >/dev/null
cat > "$TMP_DIR/app/notice_keys/src/state.blood" <<'EOF'
namespace notice_keys

pub struct Data { pub unused: bool }
pub struct Win { pub tab: str, pub step: u32, pub text: str, pub query: str, pub sheet: bool, pub cover: bool }
pub enum Msg { Start, Warm, Next, Dismissed }
pub fn init_data() -> Data { Data { unused: false } }
pub fn init_win() -> Win { Win { tab: "songs", step: 0u32, text: "", query: "", sheet: false, cover: false } }

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        // A new simulator takes a few seconds to show its first keyboard, and a notice lasts five.
        .Start => {
            fx.focus_field("page_field")
            fx.after("warm", 5000u32, .Warm)
        }
        .Warm => fx.notice("Page field", "Next", .Next),
        .Next => {
            win.step += 1u32
            if win.step == 1u32 {
                fx.unfocus()
                fx.notice("Page at rest", "Next", .Next)
            } else if win.step == 2u32 {
                fx.notice("Page search", "Next", .Next)
            } else if win.step == 3u32 {
                fx.unfocus()
                win.sheet = true
                fx.focus_field("sheet_field")
                fx.notice("Sheet field", "Next", .Next)
            } else if win.step == 4u32 {
                fx.unfocus()
                fx.notice("Sheet at rest", "Next", .Next)
            } else if win.step == 5u32 {
                win.sheet = false
                win.cover = true
                fx.notice("Cover at rest", "Next", .Next)
            } else if win.step == 6u32 {
                fx.focus_field("cover_field")
                fx.notice("Cover field", "Next", .Next)
            } else if win.step == 7u32 {
                fx.unfocus()
                win.cover = false
                fx.notice("Closed cover", "Next", .Next)
            } else if win.step == 8u32 {
                fx.focus_field("page_field")
                fx.notice("Page again", "Next", .Next)
            }
        }
        .Dismissed => {}
    }
}
EOF
cat > "$TMP_DIR/app/notice_keys/src/draw.blood" <<'EOF'
namespace notice_keys

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("NoticeKeys")
    app.on_startup(.Start)
    app.active_destination(mut win.tab)
    app.destination("songs", "Songs", "music.note") { p =>
        p.search(mut win.query, "Search")
        p.form { f => f.section("") { s => s.text_field("page_field", "Name", mut win.text, "") } }
    }
    app.destination("albums", "Albums", "square") { p => p.title("Albums") }
    app.accessory { a => a.title("Playing") }
    if win.sheet {
        app.sheet("edit", "Edit") { sh =>
            sh.cancel(.Dismissed)
            sh.form { f => f.section("") { s => s.text_field("sheet_field", "Name", mut win.text, "") } }
        }
    }
    if win.cover {
        app.cover("now") { c =>
            c.title("Now")
            c.on_dismiss(.Dismissed)
            c.form { f => f.section("") { s => s.text_field("cover_field", "Name", mut win.text, "") } }
        }
    }
}
EOF

cat > "$TMP_DIR/driver.m" <<'EOF'
#import <UIKit/UIKit.h>

typedef struct { const char *name; BOOL keyboard, onPage, search; } Step;
static const Step steps[] = {
    { "Page field",    YES, NO,  NO },
    { "Page at rest",  NO,  NO,  NO },
    { "Page search",   YES, NO,  YES },
    { "Sheet field",   YES, YES, NO },
    { "Sheet at rest", NO,  YES, NO },
    { "Cover at rest", NO,  YES, NO },
    { "Cover field",   YES, YES, NO },
    { "Closed cover",  NO,  NO,  NO },
    { "Page again",    YES, NO,  NO },
};
static FILE *out;
static CGRect keyboard; // of the screen, null when there is none

static UIView *find(UIView *view, Class cls) {
    if ([view isKindOfClass:cls]) return view;
    for (UIView *child in view.subviews) {
        UIView *match = find(child, cls);
        if (match) return match;
    }
    return nil;
}
static UISearchController *findSearch(UIViewController *vc) {
    if (vc.navigationItem.searchController) return vc.navigationItem.searchController;
    for (UIViewController *child in vc.childViewControllers) {
        UISearchController *match = findSearch(child);
        if (match) return match;
    }
    return nil;
}
static void after(double s, dispatch_block_t b) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(s * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
}
static void finish(BOOL ok) {
    fprintf(out, ok ? "NOTICE_KEYBOARD_PASS\n" : "NOTICE_KEYBOARD_FAIL\n");
    fclose(out);
    _exit(ok ? 0 : 1);
}

// `good` counts the looks in a row that were right: the keyboard and the pages have to be at rest.
static void check(size_t i, int tries, int good, BOOL seen) {
    const Step *s = &steps[i];
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if ([scene isKindOfClass:UIWindowScene.class])
            for (UIWindow *w in ((UIWindowScene *)scene).windows)
                if (find(w, NSClassFromString(@"BKIOSCanvasView"))) window = w;
    UIView *notice = find(window, NSClassFromString(@"BKNotice"));
    UILabel *label = nil;
    for (UIView *v in notice.subviews) if ([v isKindOfClass:UILabel.class]) label = (UILabel *)v;
    UIButton *button = (UIButton *)find(notice, UIButton.class);
    BOOL shown = [label.text isEqualToString:@(s->name)];
    if (shown && !seen) {
        seen = YES;
        tries = 80; // before it goes by itself
        // The keyboard comes after the notice here.
        if (s->search) [findSearch(window.rootViewController).searchBar.searchTextField becomeFirstResponder];
    }
    CGRect f = [notice convertRect:notice.bounds toView:nil];
    CGRect keys = CGRectIsNull(keyboard) ? CGRectNull : [window convertRect:keyboard fromCoordinateSpace:window.screen.coordinateSpace];
    CGRect safe = UIEdgeInsetsInsetRect(window.bounds, window.safeAreaInsets);
    UIView *bar = find(window, NSClassFromString(@"BKIOSAccessoryContentView"));
    CGRect player = bar.window ? [bar convertRect:bar.bounds toView:nil] : CGRectNull;
    CGPoint mid = [button convertPoint:CGPointMake(CGRectGetMidX(button.bounds), CGRectGetMidY(button.bounds)) toView:nil];
    BOOL up = !CGRectIsNull(keys);
    BOOL ok = shown && up == s->keyboard && (notice.superview != window) == s->onPage && f.size.height >= 44 &&
        CGRectContainsRect(safe, f) && [[window hitTest:mid withEvent:nil] isDescendantOfView:button];
    if (ok && up) ok = CGRectGetMaxY(f) <= CGRectGetMinY(keys) - 15;
    // Out of the way of the keyboard, but no further: a cover has only the safe area under it, the page has its bars.
    if (ok && !up && s->onPage) ok = CGRectGetMaxY(f) >= CGRectGetMaxY(safe) - 17;
    if (ok && !up && !s->onPage) ok = !CGRectIsNull(player) && !CGRectIntersectsRect(f, player) &&
        CGRectGetMaxY(f) <= CGRectGetMinY(player) - 8 && CGRectGetMaxY(f) >= CGRectGetMinY(player) - 40;
    good = ok ? good + 1 : 0;
    if (good < 12 && tries) {
        after(0.05, ^{ check(i, tries - 1, good, seen); });
        return;
    }
    ok = good >= 12;
    fprintf(out, "%s: %s, notice %s on %s, keyboard %s, player bar %s, safe area ends at %.1f\n", ok ? "PASS" : "FAIL", s->name,
            notice ? NSStringFromCGRect(f).UTF8String : "gone", notice.superview == window ? "the window" : "a sheet or cover",
            up ? NSStringFromCGRect(keys).UTF8String : "none",
            CGRectIsNull(player) ? "none" : NSStringFromCGRect(player).UTF8String, CGRectGetMaxY(safe));
    fflush(out);
    if (!ok || i + 1 == sizeof(steps) / sizeof(steps[0])) finish(ok);
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    check(i + 1, 180, 0, NO);
}

static void failed(NSException *e) {
    fprintf(out, "%s\n", e.reason.UTF8String);
    finish(NO);
}

__attribute__((constructor)) static void start(void) {
    const char *path = getenv("BK_TEST_LOG");
    if (!path || !(out = fopen(path, "w"))) return;
    keyboard = CGRectNull;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserverForName:UIKeyboardDidShowNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        keyboard = [n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    }];
    [nc addObserverForName:UIKeyboardDidChangeFrameNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        if (!CGRectIsNull(keyboard)) keyboard = [n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    }];
    [nc addObserverForName:UIKeyboardDidHideNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        (void)n;
        keyboard = CGRectNull;
    }];
    dispatch_async(dispatch_get_main_queue(), ^{
        NSSetUncaughtExceptionHandler(failed);
        check(0, 500, 0, NO);
    });
}
EOF
xcrun --sdk iphonesimulator clang -target arm64-apple-ios17.4-simulator -dynamiclib -fobjc-arc -Wall -Wextra -Werror \
    "$TMP_DIR/driver.m" -framework UIKit -framework Foundation -framework CoreGraphics -o "$TMP_DIR/driver.dylib"
codesign -s - -f "$TMP_DIR/driver.dylib" 2>/dev/null
(cd "$TMP_DIR/app" && ./scripts/build-ios.sh --sim --app notice_keys --name NoticeKeys --bundle-id "$ID") > "$TMP_DIR/build.log" 2>&1 ||
    { tail -40 "$TMP_DIR/build.log"; exit 1; }

LOG="$TMP_DIR/log"
xcrun simctl install "$UDID" "$(find "$TMP_DIR/app/build" -name NoticeKeys.app -maxdepth 3 | head -n 1)"
INSTALLED=1
SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$TMP_DIR/driver.dylib" SIMCTL_CHILD_BK_TEST_LOG="$LOG" \
    xcrun simctl launch "$UDID" "$ID" >/dev/null
for _ in $(seq 1 100); do
    grep -q '^NOTICE_KEYBOARD_' "$LOG" 2>/dev/null && break
    sleep 1
done
cat "$LOG"
grep -q '^NOTICE_KEYBOARD_PASS$' "$LOG" || { echo "The notice keyboard test did not pass. Is a hardware keyboard connected to the simulator?" >&2; exit 1; }
