#!/usr/bin/env bash
# Tests Undo and Escape live against AppKit, with typed keys and no BloodKit drawing:
#   (1) Cmd+Z undoes the typing in the field with the focus and tells the app; with nothing left the menu's Undo is dimmed
#   (2) it does so before it takes a step of the app
#   (3) out of a field it takes the app's step, unless a text field the app draws itself has the focus
#   (4) the same in a real draw/on app: Undo in a field, then fx.undo once the field has lost the focus
#   (5) Escape answers an alert, an action sheet and a prompt with the cancel button, whatever its name
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOODKIT_DIR="$ROOT/bloodkit"
TMP_DIR="$(mktemp -d /tmp/bk_undo_mac.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache"

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#include "bloodkit_abi.h"

#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "UNDO_MAC_FAIL line %d: %s\n", __LINE__, [NSString stringWithFormat:@fmt, ##__VA_ARGS__].UTF8String); \
        exit(1); \
    } \
} while (0)
#define PASS(msg) fprintf(stderr, "PASS: %s\n", msg)

static NSString *g_text = @""; // what the app keeps for its one field
static uint32_t g_rev, g_undos, g_answers, g_answer;

static void spin(double s) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }

static void presentEmpty(uint64_t h) {
    BkFrameHeader hdr;
    memset(&hdr, 0, sizeof(hdr));
    hdr.width_pt = 700; hdr.height_pt = 500; hdr.backing_scale = 2.0f;
    bk_present_frame(h, &hdr, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

static void frame(uint64_t h) {
    BkEvent evs[256];
    uint32_t n = bk_poll_events(h, evs, 256, 0);
    for (uint32_t i = 0; i < n; i++) {
        if (evs[i].kind == BK_EV_UNDO) g_undos++;
        if (evs[i].kind == BK_EV_ALERT_RESULT) { g_answers++; g_answer = evs[i].a; }
        if (evs[i].kind != BK_EV_NATIVE_TEXT_CHANGED) continue;
        char buf[256];
        buf[bk_event_text_copy(h, evs[i].text_off, evs[i].text_len, (uint8_t *)buf, sizeof(buf) - 1)] = 0;
        g_text = [NSString stringWithUTF8String:buf];
        g_rev = evs[i].c & BK_NTF_POLL_REV_MASK;
    }
    NSData *t = [g_text dataUsingEncoding:NSUTF8StringEncoding];
    BkNativeTextField f;
    memset(&f, 0, sizeof(f));
    f.field_id = 1u; f.flags = BK_NTF_PLAIN; f.edit_rev = g_rev; f.font_size_pt = 13.0f;
    f.x = f.clip_x = 200.0f; f.y = f.clip_y = 20.0f; f.w = f.clip_w = 250.0f; f.h = f.clip_h = 20.0f;
    f.text_len = (uint32_t)t.length;
    bk_native_text_sync(h, &f, 1, NULL, 0, t.bytes, t.length);
    presentEmpty(h);
}
static void frames(uint64_t h) { for (int i = 0; i < 4; i++) { frame(h); spin(0.02); } }

// Keys go through the queue, because AppKit looks at NSApp.currentEvent for Escape
static void key(NSWindow *w, NSString *chars, unsigned short code) {
    [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
                                     timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                    characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:code] atStart:NO];
    NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskKeyDown untilDate:[NSDate dateWithTimeIntervalSinceNow:1.0]
                                       inMode:NSDefaultRunLoopMode dequeue:YES];
    CHECK(e, "the key did not come out of the queue");
    [NSApp sendEvent:e];
}
static void menuUndo(NSWindow *w) { CHECK([w.firstResponder tryToPerform:@selector(undo:) with:nil], "nobody takes Undo"); }

static NSView *findView(NSView *v, NSString *cls) {
    if ([v isKindOfClass:NSClassFromString(cls)]) return v;
    for (NSView *s in v.subviews) {
        NSView *hit = findView(s, cls);
        if (hit) return hit;
    }
    return nil;
}

static void testUndo(uint64_t h, NSWindow *win) {
    frames(h);
    NSView *canvas = findView(win.contentView, @"BKCanvasView"), *field = findView(canvas, @"BKMacHostedTextField");
    CHECK(canvas && field, "no field in the window");
    NSMenuItem *undo = [[NSMenuItem alloc] initWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@""];
    BOOL (^enabled)(void) = ^BOOL { return [(id<NSUserInterfaceValidations>)canvas validateUserInterfaceItem:undo]; };

    void (^typeX)(void) = ^{
        [win makeFirstResponder:field];
        key(win, @"x", 0);
        frames(h);
        CHECK([g_text isEqualToString:@"x"], "the app got '%@', not x", g_text);
        CHECK(enabled(), "Undo is off after typing");
    };

    [win makeKeyWindow];
    typeX();
    for (int i = 0; i < 2; i++) { // the second time with nothing left
        menuUndo(win);
        frames(h);
        CHECK(g_text.length == 0, "after Undo the app still has '%@'", g_text);
        CHECK(!enabled() && [undo.title isEqualToString:@"Undo"], "nothing left to undo, but the menu says %@", undo.title);
    }
    PASS("Undo in a field of an app without steps");

    bk_undo_register(h, 7u, (const uint8_t *)"Add", 3);
    typeX();
    menuUndo(win);
    frames(h);
    CHECK(g_text.length == 0 && bk_undo_can_undo(h) && g_undos == 0, "Undo in a field took the app's step and left '%@'", g_text);
    typeX();
    PASS("Undo in a field of an app with a step");

    [win makeFirstResponder:canvas];
    frames(h);
    CHECK(enabled() && [undo.title isEqualToString:@"Undo Add"], "the app has a step to undo, but the menu says %@", undo.title);
    bk_set_ime_rect(h, 40.0f, 80.0f, 2.0f, 20.0f);
    menuUndo(win);
    frames(h);
    CHECK(bk_undo_can_undo(h) && g_undos == 0, "Undo in a drawn text field took the app's step");
    bk_set_ime_rect(h, 0.0f, 0.0f, 0.0f, 0.0f);
    menuUndo(win);
    frames(h);
    CHECK(!bk_undo_can_undo(h) && bk_undo_can_redo(h) && g_undos == 1, "Undo did not take the app's step");
    PASS("the app's own steps");
}

static void testEscape(uint64_t h, NSWindow *win) {
    for (int kind = 0; kind < 3; kind++) {
        g_answers = 0; g_answer = 99u;
        const uint8_t *q = (const uint8_t *)"Discard Changes?", *yes = (const uint8_t *)"Discard", *no = (const uint8_t *)"Keep Editing";
        if (kind == 0) CHECK(bk_alert_show_id(h, 9u, q, 16, NULL, 0, yes, 7, no, 12, 0u) == 2u, "no alert");
        BkContextMenuItem item;
        memset(&item, 0, sizeof(item));
        item.item_id = 5u; item.title_len = 7u;
        if (kind == 1) CHECK(bk_action_sheet_show(h, 9u, 0, 0, q, 16, NULL, 0, no, 12, &item, 1, yes, 7) == 2u, "no action sheet");
        if (kind == 2) CHECK(bk_alert_prompt(h, 9u, q, 16, NULL, 0, NULL, 0, NULL, 0, yes, 7, no, 12, 0u) == 2u, "no prompt");
        spin(0.5);
        NSWindow *asked = win.attachedSheet;
        CHECK(asked.visible, "question %d is not on the window", kind);
        [asked makeFirstResponder:nil]; // a field in a window that isn't key keeps Escape, even from a button named Cancel
        key(asked, @"\e", 53);
        spin(0.5);
        frames(h);
        CHECK(!win.attachedSheet && g_answers == 1 && g_answer == 0u, "Escape in question %d gave %u answers, the last %u", kind, g_answers, g_answer);
    }
    PASS("Escape in an alert, an action sheet and a prompt");
}

int main(void) {
    @autoreleasepool {
        setenv("BK_BACKGROUND", "1", 1);
        uint64_t h = bk_window_create((const uint8_t *)"Undo", 4, 700, 500, 300, 300, 0u, BK_WINF_NO_ACTIVATE);
        CHECK(h != 0, "bk_window_create failed");
        presentEmpty(h);
        spin(0.1);
        NSWindow *win = nil;
        for (NSWindow *w in NSApp.windows) if ([w.title isEqualToString:@"Undo"]) win = w;
        CHECK(win.visible, "the window is not visible");
        testUndo(h, win);
        testEscape(h, win);
        bk_window_destroy(h);
        fprintf(stderr, "UNDO_MAC_PASS\n");
    }
    return 0;
}
EOF

echo "[test-mac-undo-and-alerts] Compiling native macOS host + test harness (-Werror)..."
clang -x objective-c -fobjc-arc -fmodules -O2 -Wall -Wextra -Werror \
    -Wno-deprecated-declarations -Wno-c23-extensions \
    -I "$BLOODKIT_DIR/mac" \
    "$BLOODKIT_DIR/mac/bloodkit_appkit.m" \
    "$BLOODKIT_DIR/mac/bloodkit_metal.m" \
    "$BLOODKIT_DIR/mac/bloodkit_net.m" \
    "$BLOODKIT_DIR/mac/bloodkit_audio.m" \
    "$TMP_DIR/harness.m" \
    -framework Cocoa -framework Metal -framework IOSurface -framework QuartzCore \
    -framework CoreGraphics -framework CoreText -framework ImageIO \
    -framework AVFoundation -framework CoreMedia -framework CoreVideo \
    -framework AudioToolbox -framework UserNotifications -framework LocalAuthentication \
    -framework UniformTypeIdentifiers -framework Security \
    -o "$TMP_DIR/mac_undo_test"

echo "[test-mac-undo-and-alerts] Running live macOS test..."
OUT="$("$TMP_DIR/mac_undo_test" 2>&1 || true)"
echo "$OUT"
if ! echo "$OUT" | grep -q "UNDO_MAC_PASS"; then
    echo "error: macOS undo and alert test failed" >&2
    exit 1
fi

# A real app: Undo has to go through its run loop to its state
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
"$ROOT/scripts/new-app.sh" UndoLab dev.bloodkit.undolab "$TMP_DIR/app" >/dev/null
cat > "$TMP_DIR/app/undo_lab/src/state.blood" <<'EOF'
namespace undo_lab

pub struct Data { pub name: str, pub n: i64 }
pub struct Win { pub unused: bool }
pub enum Msg { Add, Remove }

pub fn init_data() -> Data { Data { name: "Fern", n: 0i64 } }
pub fn init_win() -> Win { Win { unused: false } }

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .Add => { data.n = data.n + 1i64; fx.undo("Add", .Remove, .Add) }
        .Remove => { data.n = data.n - 1i64 }
    }
}
EOF
cat > "$TMP_DIR/app/undo_lab/src/draw.blood" <<'EOF'
namespace undo_lab

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("UndoLab")
    app.page("page", "Page") { p => p.form { f => f.section("") { s =>
        s.text_field("name", "Name", mut data.name, "")
        s.value("State", "${data.name} ${data.n}")
        s.button("add", "Add", .Add)
    } } }
}
EOF
(cd "$TMP_DIR/app" && ./scripts/build-mac.sh --app undo_lab --name UndoLab --bundle-id dev.bloodkit.undolab) >/dev/null

cat > "$TMP_DIR/driver.m" <<'EOF'
#import <Cocoa/Cocoa.h>

static NSView *find(NSView *v, Class c) {
    if (c && [v isKindOfClass:c]) return v;
    for (NSView *s in v.subviews) {
        NSView *hit = find(s, c);
        if (hit) return hit;
    }
    return nil;
}
static id<NSAccessibility> element(NSView *canvas, NSString *role, NSString *text) {
    for (id<NSAccessibility> e in canvas.accessibilityChildren)
        if ([e.accessibilityRole isEqualToString:role] && (!text || [e.accessibilityLabel hasPrefix:text] || [[e.accessibilityValue description] hasPrefix:text])) return e;
    return nil;
}
static void expect(NSView *canvas, NSString *want, const char *when) {
    if (element(canvas, NSAccessibilityStaticTextRole, want)) return;
    fprintf(stderr, "UNDO_APP_FAIL: %s the state is not \"%s\"\n", when, want.UTF8String);
    _exit(1);
}
static void after(NSArray<dispatch_block_t> *steps, NSUInteger i) {
    if (i == steps.count) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ steps[i](); after(steps, i + 1); });
}
static void start(int tries) {
    NSWindow *win = NSApp.windows.firstObject;
    NSView *canvas = win ? find(win.contentView, NSClassFromString(@"BKCanvasView")) : nil;
    NSView *field = canvas ? find(canvas, NSClassFromString(@"BKMacHostedTextField")) : nil;
    if (tries > 0 && !(field && element(canvas, NSAccessibilityStaticTextRole, @"Fern 0"))) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ start(tries - 1); });
        return;
    }
    if (!field) { fprintf(stderr, "UNDO_APP_FAIL: no text field\n"); _exit(1); }
    dispatch_block_t undo = ^{ [win.firstResponder tryToPerform:@selector(undo:) with:nil]; };
    after(@[
        ^{ [win makeFirstResponder:field]; [(NSTextView *)win.firstResponder insertText:@"x" replacementRange:NSMakeRange(4, 0)]; },
        ^{ expect(canvas, @"Fernx 0", "after typing"); undo(); },
        ^{ expect(canvas, @"Fern 0", "after Undo in the field"); [win makeFirstResponder:canvas]; [(NSButton *)find(canvas, NSButton.class) performClick:nil]; },
        ^{ expect(canvas, @"Fern 1", "after Add"); undo(); },
        ^{ expect(canvas, @"Fern 0", "after undoing Add"); fprintf(stderr, "PASS: a real app\nUNDO_APP_PASS\n"); _exit(0); },
    ], 0);
}
__attribute__((constructor)) static void init(void) {
    if (getenv("BK_RUN_UNDO_TEST")) dispatch_async(dispatch_get_main_queue(), ^{ start(100); });
}
EOF
xcrun --sdk macosx clang -dynamiclib -fobjc-arc -O2 -Wall -Wextra -Werror "$TMP_DIR/driver.m" -framework Cocoa -o "$TMP_DIR/libdriver.dylib"
DYLD_INSERT_LIBRARIES="$TMP_DIR/libdriver.dylib" BK_RUN_UNDO_TEST=1 "$TMP_DIR/app/build/UndoLab.app/Contents/MacOS/UndoLab" --bk-background
echo "ALL_UNDO_AND_ALERT_TESTS_PASSED"
