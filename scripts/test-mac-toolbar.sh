#!/usr/bin/env bash
# A real draw/on Mac app in a background window: a toolbar button or menu without a symbol, or with a name the system
# doesn't have, shows its label. One with a symbol shows only that, also after the symbol changes while the app runs.
# Every one keeps its name for VoiceOver and in the menu of a toolbar that is too narrow, and answers a press.
set -euo pipefail

export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d /tmp/bk_mac_toolbar.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache"

"$ROOT/scripts/new-app.sh" BarLab dev.bloodkit.barlab "$TMP_DIR/app" >/dev/null

cat > "$TMP_DIR/app/bar_lab/src/state.blood" <<'EOF'
namespace bar_lab

pub struct Data { pub step: u64, pub pressed: str }
pub struct Win { pub unused: bool }
pub enum Msg { Step, Press(str) }

pub fn init_data() -> Data { Data { step: 0u64, pressed: "" } }
pub fn init_win() -> Win { Win { unused: false } }

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .Step => data.step = data.step + 1u64,
        .Press(what) => data.pressed = what,
    }
}
EOF

cat > "$TMP_DIR/app/bar_lab/src/draw.blood" <<'EOF'
namespace bar_lab

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.tint(bloodkit.Color.rgba(0.1, 0.55, 0.25, 1.0))
    app.page("bar", "Pressed ${data.pressed}") { p =>
        // The same symbols and labels as kSteps in the driver
        let symbols = ["star", "", "no.such.symbol", "no.such.symbol", "heart", "no.such.symbol", "star"]
        let labels = ["Star", "Words", "Typo", "Renamed", "Heart", "Again", "Back"]
        let k = data.step % 7u64
        p.toolbar_button("step", labels[k], symbols[k], .Plain, .Step)
        p.toolbar_menu("stepmenu", "${labels[k]} Menu", symbols[k]) { m => m.option("One", false, .Press("one")) }
        p.toolbar_button("archive", "Archive", "", .Plain, .Press("archive"))
        p.toolbar_button("save", "Save", "", .Primary, .Press("save"))
        p.toolbar_button_disabled("locked", "Locked", "", .Plain, true, .Press("locked"))
        p.toolbar_button("add", "Add", "plus", .Plain, .Press("add"))
        p.toolbar_button("share", "Share", "no.such.symbol", .Plain, .Press("share"))
        p.toolbar_menu("sort", "Sort", "") { m => m.option("Name", true, .Press("name")) }
        p.toolbar_menu("show", "Show", "eye") { m => m.option("All", false, .Press("all")) }
        p.toolbar_menu("group", "Group", "no.such.symbol") { m => m.option("Bed", false, .Press("bed")) }
    }
}
EOF

(cd "$TMP_DIR/app" && ./scripts/build-mac.sh --app bar_lab --name BarLab --bundle-id dev.bloodkit.barlab) >/dev/null

cat > "$TMP_DIR/driver.m" <<'EOF'
#import <Cocoa/Cocoa.h>

typedef struct { const char *label; BOOL symbol; } Item;
static const Item kSteps[] = {{"Star", YES}, {"Words", NO}, {"Typo", NO}, {"Renamed", NO}, {"Heart", YES}, {"Again", NO}, {"Back", YES}};
static const Item kFixed[] = {{"Archive", NO}, {"Save", NO}, {"Locked", NO}, {"Add", YES}, {"Share", NO}, {"Sort", NO}, {"Show", YES}, {"Group", NO}};
static const int kStepCount = sizeof(kSteps) / sizeof(kSteps[0]), kFixedCount = sizeof(kFixed) / sizeof(kFixed[0]);
static int g_failures = 0;

static void check(BOOL ok, NSString *what) {
    if (ok) return;
    fprintf(stderr, "FAIL: %s\n", what.UTF8String);
    g_failures++;
}

static void finish(void) {
    if (g_failures == 0) fprintf(stderr, "ALL_MAC_TOOLBAR_TESTS_PASSED\n");
    _exit(g_failures == 0 ? 0 : 1);
}

// Goes on as soon as `ready` holds, and after 10 s in any case, so that the checks can say what is wrong
static void whenReady(int tries, BOOL (^ready)(void), dispatch_block_t run) {
    if (ready() || tries <= 0) { run(); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ whenReady(tries - 1, ready, run); });
}

static NSToolbarItem *itemLabeled(NSWindow *win, NSString *label) {
    for (NSToolbarItem *it in win.toolbar.items) if ([it.label isEqualToString:label]) return it;
    return nil;
}

// What VoiceOver finds in the toolbar
static id elementLabeled(id parent, NSString *label, int depth) {
    if (depth > 8 || ![parent respondsToSelector:@selector(accessibilityChildren)]) return nil;
    for (id e in [parent accessibilityChildren]) {
        NSString *role = [e respondsToSelector:@selector(accessibilityRole)] ? [e accessibilityRole] : nil;
        if (([role isEqualToString:NSAccessibilityButtonRole] || [role isEqualToString:NSAccessibilityMenuButtonRole]) &&
            [[e accessibilityLabel] isEqualToString:label]) return e;
        id found = elementLabeled(e, label, depth + 1);
        if (found) return found;
    }
    return nil;
}

static void checkItem(NSWindow *win, NSString *label, BOOL symbol, BOOL menu) {
    NSToolbarItem *it = itemLabeled(win, label);
    if (!it) { check(NO, [NSString stringWithFormat:@"no toolbar item '%@'", label]); return; }
    check((it.image != nil) == symbol, [NSString stringWithFormat:@"'%@' has a picture: %d", label, it.image != nil]);
    check([it.title isEqualToString:symbol ? @"" : label], [NSString stringWithFormat:@"'%@' shows the text '%@'", label, it.title]);
    check([it isKindOfClass:[NSMenuToolbarItem class]] == menu, [NSString stringWithFormat:@"'%@' is a menu: %d", label, !menu]);
    NSMenuItem *form = it.menuFormRepresentation;
    check([form.title isEqualToString:label], [NSString stringWithFormat:@"'%@' is '%@' in the overflow menu", label, form.title]);
    id e = elementLabeled(win, label, 0);
    check(e != nil, [NSString stringWithFormat:@"VoiceOver finds no button '%@'", label]);
    if (e) check([e isAccessibilityEnabled] == it.enabled, [NSString stringWithFormat:@"'%@' is enabled for VoiceOver: %d", label, !it.enabled]);
}

static void checkStep(NSWindow *win, int step) {
    NSString *label = @(kSteps[step].label);
    whenReady(200, ^{ return (BOOL)(itemLabeled(win, label) != nil); }, ^{
        checkItem(win, label, kSteps[step].symbol, NO);
        checkItem(win, [label stringByAppendingString:@" Menu"], kSteps[step].symbol, YES);
        if (step + 1 == kStepCount) { finish(); return; }
        [elementLabeled(win, label, 0) accessibilityPerformPress];
        checkStep(win, step + 1);
    });
}

static void press(NSWindow *win, NSArray<NSString *> *labels, NSUInteger i) {
    if (i == labels.count) { checkStep(win, 0); return; }
    [elementLabeled(win, labels[i], 0) accessibilityPerformPress];
    NSString *title = [@"Pressed " stringByAppendingString:labels[i].lowercaseString];
    whenReady(200, ^{ return [win.title isEqualToString:title]; }, ^{
        check([win.title isEqualToString:title], [NSString stringWithFormat:@"'%@' did not answer a press", labels[i]]);
        press(win, labels, i + 1);
    });
}

__attribute__((constructor))
static void bk_bar_lab_driver_init(void) {
    if (!getenv("BK_RUN_TOOLBAR_TEST")) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        whenReady(200, ^{ return (BOOL)(itemLabeled(NSApp.windows.firstObject, @"Group") != nil); }, ^{
            NSWindow *win = NSApp.windows.firstObject;
            [win setContentSize:NSMakeSize(1300, 500)];
            whenReady(200, ^{ return (BOOL)(elementLabeled(win, @"Group", 0) != nil); }, ^{
                for (int i = 0; i < kFixedCount; i++) checkItem(win, @(kFixed[i].label), kFixed[i].symbol, i >= 5);
                check(!itemLabeled(win, @"Locked").enabled, @"'Locked' is enabled");
                if (@available(macOS 26.0, *)) {
                    NSToolbarItem *save = itemLabeled(win, @"Save");
                    check(save.style == NSToolbarItemStyleProminent && save.backgroundTintColor != nil, @"'Save' lost its tint");
                }
                press(win, @[@"Archive", @"Save", @"Add", @"Share"], 0);
            });
        });
    });
}
EOF

xcrun --sdk macosx clang -dynamiclib -fobjc-arc -O2 -Wall -Wextra -Werror \
    "$TMP_DIR/driver.m" -framework Cocoa -o "$TMP_DIR/libdriver.dylib"
DYLD_INSERT_LIBRARIES="$TMP_DIR/libdriver.dylib" BK_RUN_TOOLBAR_TEST=1 \
    "$TMP_DIR/app/build/BarLab.app/Contents/MacOS/BarLab" --bk-background
