#!/usr/bin/env bash
# Exercise both sides of split-view installation in a real draw/on app.
set -euo pipefail
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d /tmp/bk-notice.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-$TMP_DIR/cache}"
"$ROOT/scripts/new-app.sh" NoticeLab dev.bloodkit.noticelab "$TMP_DIR/app" >/dev/null
cat > "$TMP_DIR/app/notice_lab/src/state.blood" <<'EOF'
namespace notice_lab

pub struct Data { pub unused: bool }
pub struct Win { pub tab: str }
pub enum Msg { Start, Later, Undo }
pub fn init_data() -> Data { Data { unused: false } }
pub fn init_win() -> Win { Win { tab: "songs" } }

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .Start => {
            fx.notice("Startup", "Undo", .Undo)
            fx.after("later", 1200u32, .Later)
        }
        .Later => fx.notice("Later", "Undo", .Undo),
        .Undo => {}
    }
}
EOF
cat > "$TMP_DIR/app/notice_lab/src/draw.blood" <<'EOF'
namespace notice_lab

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("NoticeLab")
    app.on_startup(.Start)
    app.active_destination(mut win.tab)
    app.destination("songs", "Songs", "music.note") { p => p.title("Songs") }
    app.destination("albums", "Albums", "square") { p => p.title("Albums") }
    app.accessory { a => a.title("Playing") }
}
EOF
(cd "$TMP_DIR/app" && ./scripts/build-mac.sh --app notice_lab --name NoticeLab --bundle-id dev.bloodkit.noticelab) >/dev/null

cat > "$TMP_DIR/driver.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>

static NSView *find(NSView *view, Class cls) {
    if ([view isKindOfClass:cls]) return view;
    for (NSView *child in view.subviews) {
        NSView *match = find(child, cls);
        if (match) return match;
    }
    return nil;
}

static void check(NSString *phase, int tries) {
    NSView *root = NSApp.windows.firstObject.contentView;
    NSView *canvas = find(root, NSClassFromString(@"BKCanvasView"));
    NSView *bar = find(canvas, NSClassFromString(@"BKMacAccessoryBarView"));
    NSView *notice = find(root, NSClassFromString(@"BKNotice"));
    NSTextField *label = (NSTextField *)find(notice, NSTextField.class);
    NSButton *undo = (NSButton *)find(notice, NSButton.class);
    if (tries && (!bar || bar.hidden || NSMidX(bar.frame) <= NSMidX(canvas.bounds) + 50 ||
                  ![label.stringValue isEqual:phase] || NSIsEmptyRect(notice.frame) || NSIsEmptyRect(undo.bounds))) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            check(phase, tries - 1);
        });
        return;
    }
    NSPoint center = NSMakePoint(NSMidX(undo.bounds), NSMidY(undo.bounds));
    NSView *hit = [root hitTest:[undo convertPoint:center toView:root.superview]];
    NSLog(@"%@ notice=%@ bar=%@ hit=%@", phase, NSStringFromRect(notice.frame), NSStringFromRect(bar.frame), hit);
    if (!bar || bar.hidden || ![label.stringValue isEqual:phase] || ![undo.title isEqual:@"Undo"] ||
        notice.superview != canvas || canvas.subviews.lastObject != notice ||
        notice.layer.zPosition <= bar.layer.zPosition || NSMidX(bar.frame) <= NSMidX(canvas.bounds) + 50 ||
        fabs(NSMidX(notice.frame) - NSMidX(bar.frame)) > 1 ||
        NSIntersectsRect(notice.frame, bar.frame) || NSMaxY(notice.frame) > NSMinY(bar.frame) - 15 ||
        hit != undo) _exit(1);
    if (!notice.layer.borderColor || !notice.layer.backgroundColor || !notice.layer.borderWidth ||
        !notice.layer.shadowOpacity || notice.layer.masksToBounds) _exit(1);
    notice.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    NSColor *light = [NSColor colorWithCGColor:notice.layer.borderColor];
    notice.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    if (CGColorEqualToColor(light.CGColor, notice.layer.borderColor)) {
        fprintf(stderr, "Notice border did not adapt to dark mode\n");
        _exit(1);
    }
    if ([phase isEqual:@"Startup"]) check(@"Later", 100);
    else { fprintf(stderr, "MAC_NOTICE_PASS\n"); _exit(0); }
}

__attribute__((constructor)) static void start(void) {
    if (getenv("BK_TEST_NOTICE")) dispatch_async(dispatch_get_main_queue(), ^{ check(@"Startup", 100); });
}
EOF
xcrun --sdk macosx clang -dynamiclib -fobjc-arc -Wall -Wextra -Werror "$TMP_DIR/driver.m" \
    -framework Cocoa -framework QuartzCore -o "$TMP_DIR/driver.dylib"
DYLD_INSERT_LIBRARIES="$TMP_DIR/driver.dylib" BK_TEST_NOTICE=1 \
    "$TMP_DIR/app/build/NoticeLab.app/Contents/MacOS/NoticeLab" --bk-background
