#!/usr/bin/env bash
# Exercise the registered AppKit drag destination and both windows' Blood state.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
tmp="$(mktemp -d /tmp/bk_drop.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT
"$ROOT/scripts/new-app.sh" DropLab dev.bloodkit.droplab "$tmp/app" >/dev/null
cat > "$tmp/app/drop_lab/src/state.blood" <<'EOF'
namespace drop_lab

pub struct Data { pub opened: bool }
pub struct Win { pub paths: str }
pub enum Msg { Start, Drop(str) }
pub fn init_data() -> Data { Data { opened: false } }
pub fn init_win() -> Win { Win { paths: "Empty" } }

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .Start => {
            if !data.opened {
                data.opened = true
                win.paths = "First"
                fx.new_window()
            }
        }
        .Drop(path) => { win.paths = "${win.paths}|${path}" }
    }
}
EOF
cat > "$tmp/app/drop_lab/src/draw.blood" <<'EOF'
namespace drop_lab

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.on_startup(.Start)
    app.on_file_drop { path => .Drop(path.clone()) }
    app.page("page", "Files") { p => p.form { f => f.section("") { s =>
        s.value("Received", win.paths)
    } } }
}
EOF
(cd "$tmp/app" && ./scripts/build-mac.sh --app drop_lab --name DropLab --bundle-id dev.bloodkit.droplab) >/dev/null

cat > "$tmp/driver.m" <<'EOF'
#import <Cocoa/Cocoa.h>

@interface DropInfo : NSObject
@property(strong) NSPasteboard *draggingPasteboard;
@end
@implementation DropInfo
@end

static NSView *canvas(NSView *view) {
    if ([view isKindOfClass:NSClassFromString(@"BKCanvasView")]) return view;
    for (NSView *child in view.subviews) {
        NSView *match = canvas(child);
        if (match) return match;
    }
    return nil;
}

static BOOL shows(NSView *view, NSString *expected) {
    for (id<NSAccessibility> item in view.accessibilityChildren) {
        if ([item.accessibilityLabel isEqualToString:expected] ||
            [[item.accessibilityValue description] isEqualToString:expected]) return YES;
    }
    return NO;
}

static void start(int remaining) {
    NSView *target = nil, *peer = nil;
    for (NSWindow *window in NSApp.windows) {
        NSView *view = canvas(window.contentView);
        if (shows(view, @"First")) peer = view;
        if (shows(view, @"Empty")) target = view;
    }
    if (!target || !peer) {
        if (!remaining) { fprintf(stderr, "Two ready windows required\n"); exit(1); }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{
            start(remaining - 1);
        });
        return;
    }
    DropInfo *info = [DropInfo new];
    NSPasteboard *pb = info.draggingPasteboard = [NSPasteboard pasteboardWithUniqueName];
    BOOL written = [pb writeObjects:@[[NSURL fileURLWithPath:@"/tmp/東京 notes.txt"],
                                     [NSURL fileURLWithPath:@"/tmp/a #2.txt"]]];
    id<NSDraggingDestination> dest = (id)target;
    BOOL accepted = written && [target.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL] &&
        [dest draggingEntered:(id)info] == NSDragOperationCopy && [dest performDragOperation:(id)info];
    [pb releaseGlobally];
    if (!accepted) { fprintf(stderr, "Canvas refused file URLs\n"); exit(1); }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (!shows(target, @"Empty|/tmp/東京 notes.txt|/tmp/a #2.txt") || !shows(peer, @"First")) {
            fprintf(stderr, "Unexpected target or peer paths\n"); exit(1);
        }
        fprintf(stderr, "PASS: ordered paths reached only the drop window\n");
        exit(0);
    });
}

__attribute__((constructor)) static void run(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ start(100); });
}
EOF
xcrun --sdk macosx clang -dynamiclib -fobjc-arc -Wall -Wextra -Werror "$tmp/driver.m" -framework Cocoa -o "$tmp/driver.dylib"
DYLD_INSERT_LIBRARIES="$tmp/driver.dylib" "$tmp/app/build/DropLab.app/Contents/MacOS/DropLab" --bk-background
