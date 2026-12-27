#!/usr/bin/env bash
# Real draw/on macOS integration test for PR #92:
#   1. A (has inspector) -> B (no inspector) -> A (has inspector) preserves:
#      - sidebar toggle button anchored left of the sidebar divider (never jumps beside title)
#      - inspector removed cleanly on B (no empty grey pane)
#      - inspector automatically restored on return to A
#      - user's explicit inspector collapse/expand choice preserved across A -> B -> A
#   2. Row accessibility exposes title/subtitle in AXLabel and value ONLY in AXValue
#      (never duplicated in AXLabel, and no redundant AXStaticText siblings beside AXRow),
#      and offers VoiceOver's Show Menu where a right click shows one, and only there
# Runs both with tiles OFF and tiles ON (--bk-tiled-scroll) in background (--bk-background).
set -euo pipefail

export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"

TMP_DIR="$(mktemp -d /tmp/bk_mac_insp_ax.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache"

# Create a self-contained real draw+on Blood app using new-app.sh (vendors bloodkit cleanly)
"$ROOT/scripts/new-app.sh" InspLab dev.bloodkit.insplab "$TMP_DIR/app" >/dev/null

cat > "$TMP_DIR/app/insp_lab/src/state.blood" <<'EOF'
namespace insp_lab

pub struct Plant {
    pub id: str
    pub name: str
    pub bed: str
    pub level: str
}

pub struct Data {
    pub plants: Vec<Plant>
}

pub struct Win {
    pub tab: str
    pub selected: bloodkit.SelectionSet
}

pub enum Msg {
    Pick(str)
}

pub fn init_data() -> Data {
    let items: Vec<Plant> = Vec.new()
    for i in 0..8u64 {
        items.push(Plant {
            id: "plant_${i}",
            name: "Plant ${i}",
            bed: "Bed ${i}",
            level: "lvl ${i}",
        })
    }
    Data { plants: move items }
}

pub fn init_win() -> Win {
    let sel = bloodkit.SelectionSet.new()
    sel.set_single("plant_0")
    Win { tab: "plants", selected: move sel }
}

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .Pick(id) => win.selected.set_single(id),
    }
}
EOF

cat > "$TMP_DIR/app/insp_lab/src/draw.blood" <<'EOF'
namespace insp_lab

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("InspLab")
    app.active_destination(mut win.tab)

    app.destination("plants", "Plants", "leaf.fill") { d =>
        d.count(data.plants.len().to_u32())
        d.collection("plants_list", data.plants.len()) { c =>
            c.with_selection(mut win.selected) { c =>
                c.rows { r =>
                    let pl = data.plants[r.index].clone()
                    r.id(pl.id)
                    r.title(pl.name)
                    r.subtitle(pl.bed)
                    r.value(pl.level)
                    r.on_tap(.Pick(pl.id.clone()))
                    if r.index == 0u64 { r.context_action("Water", "drop", .Plain, .Pick(pl.id)) }
                }
            }
        }
        d.detail("plant_detail", "Plant Info") { p =>
            p.form { f =>
                f.section("Details") { s =>
                    let sel_v = if win.selected.first() is .Some(v) { v } else { "none" }
                    s.value("Selected", sel_v)
                }
            }
        }
    }

    app.destination("short", "Short", "list.bullet") { d =>
        d.form { f =>
            f.section("Summary") { s =>
                s.value("Count", "${data.plants.len()}")
            }
        }
    }
}
EOF

# Build the unmodified real draw+on macOS app bundle using build-mac.sh
(cd "$TMP_DIR/app" && ./scripts/build-mac.sh --app insp_lab --name InspLab --bundle-id dev.bloodkit.insplab) >/dev/null

# In-process AppKit driver dylib injected via DYLD_INSERT_LIBRARIES (background, no focus stolen)
cat > "$TMP_DIR/driver.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <stdio.h>
#import <stdlib.h>

static NSOutlineView *findOutlineView(NSView *v) {
    if (!v) return nil;
    if ([v isKindOfClass:[NSOutlineView class]]) return (NSOutlineView *)v;
    for (NSView *sub in v.subviews) {
        NSOutlineView *f = findOutlineView(sub);
        if (f) return f;
    }
    return nil;
}

static NSSplitView *findSplitView(NSView *v) {
    if (!v) return nil;
    if ([v isKindOfClass:[NSSplitView class]]) return (NSSplitView *)v;
    for (NSView *sub in v.subviews) {
        NSSplitView *f = findSplitView(sub);
        if (f) return f;
    }
    return nil;
}

static NSView *findCanvasView(NSView *v) {
    if (!v) return nil;
    if ([NSStringFromClass([v class]) isEqualToString:@"BKCanvasView"]) return v;
    for (NSView *sub in v.subviews) {
        NSView *f = findCanvasView(sub);
        if (f) return f;
    }
    return nil;
}

static NSButton *findSidebarToggleButton(NSView *v) {
    if (!v) return nil;
    if ([v isKindOfClass:[NSButton class]]) {
        NSButton *b = (NSButton *)v;
        NSString *act = b.action ? NSStringFromSelector(b.action) : @"";
        NSString *lbl = b.accessibilityLabel ?: b.title ?: @"";
        NSString *tip = b.toolTip ?: @"";
        if ([act containsString:@"toggleSidebar"] ||
            [act containsString:@"onToggleSidebar"] ||
            [lbl isEqualToString:@"Sidebar"] ||
            [tip isEqualToString:@"Toggle Sidebar"]) {
            return b;
        }
    }
    for (NSView *sub in v.subviews) {
        NSButton *f = findSidebarToggleButton(sub);
        if (f) return f;
    }
    return nil;
}

static int g_failures = 0;
static void recordFailure(NSString *msg) {
    fprintf(stderr, "FAIL: %s\n", msg.UTF8String);
    fflush(stderr);
    g_failures++;
}
static void failAndExit(NSString *msg) {
    recordFailure(msg);
    _exit(1);
}

static BOOL selectSidebarItemTitled(NSOutlineView *ov, NSString *target) {
    if (!ov) return NO;
    NSInteger n = ov.numberOfRows;
    for (NSInteger r = 0; r < n; r++) {
        NSTableRowView *rv = [ov rowViewAtRow:r makeIfNecessary:YES];
        NSString *txt = nil;
        if (rv) {
            NSMutableArray<NSView *> *q = [NSMutableArray arrayWithObject:rv];
            while (q.count > 0) {
                NSView *cur = q.firstObject;
                [q removeObjectAtIndex:0];
                if ([cur isKindOfClass:[NSTextField class]]) {
                    NSString *s = ((NSTextField *)cur).stringValue;
                    if (s.length > 0) { txt = s; break; }
                }
                [q addObjectsFromArray:cur.subviews];
            }
        }
        if (txt && [txt isEqualToString:target]) {
            [ov selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)r] byExtendingSelection:NO];
            if ([ov.delegate respondsToSelector:@selector(outlineViewSelectionDidChange:)]) {
                [(id)ov.delegate outlineViewSelectionDidChange:[NSNotification notificationWithName:NSOutlineViewSelectionDidChangeNotification object:ov]];
            }
            return YES;
        }
    }
    return NO;
}

static CGFloat sidebarToggleX(NSWindow *win) {
    NSView *themeFrame = win.contentView.superview;
    NSButton *btn = findSidebarToggleButton(themeFrame);
    if (!btn) return -1.0;
    NSRect r = [btn convertRect:btn.bounds toView:nil];
    return r.origin.x;
}

static CGFloat sidebarPaneWidth(NSWindow *win) {
    NSSplitView *sv = findSplitView(win.contentView);
    if (!sv || sv.arrangedSubviews.count < 2) return 0.0;
    return sv.arrangedSubviews[0].frame.size.width;
}

static NSUInteger splitPaneCount(NSWindow *win) {
    NSSplitView *sv = findSplitView(win.contentView);
    return sv ? sv.arrangedSubviews.count : 0;
}

static CGFloat inspectorPaneWidth(NSWindow *win) {
    NSSplitView *sv = findSplitView(win.contentView);
    if (!sv || sv.arrangedSubviews.count < 3) return 0.0;
    NSView *insp = sv.arrangedSubviews[2];
    if (insp.hidden || [sv isSubviewCollapsed:insp]) return 0.0;
    return insp.frame.size.width;
}

static void checkRowAccessibility(NSWindow *win, const char *mode) {
    NSView *cv = findCanvasView(win.contentView);
    if (!cv) failAndExit(@"BKCanvasView not found");
    NSArray *children = [cv accessibilityChildren];
    BOOL sawPlant0Row = NO;
    BOOL sawDupStaticPlant0 = NO;
    BOOL sawDupStaticLvl0 = NO;
    for (id el in children) {
        NSString *role = [el respondsToSelector:@selector(accessibilityRole)] ? [el accessibilityRole] : @"";
        NSString *lbl = [el respondsToSelector:@selector(accessibilityLabel)] ? ([el accessibilityLabel] ?: @"") : @"";
        id valObj = [el respondsToSelector:@selector(accessibilityValue)] ? [el accessibilityValue] : nil;
        NSString *val = [valObj isKindOfClass:[NSString class]] ? (NSString *)valObj : @"";
        if ([role isEqualToString:NSAccessibilityRowRole] && [lbl containsString:@"Plant "]) {
            BOOL offers = [el isAccessibilitySelectorAllowed:@selector(accessibilityPerformShowMenu)];
            if (offers != [lbl containsString:@"Plant 0"]) {
                recordFailure([NSString stringWithFormat:@"[%s] '%@' offers Show Menu: %d; only Plant 0 has a menu", mode, lbl, offers]);
            }
        }
        if ([role isEqualToString:NSAccessibilityRowRole] && [lbl containsString:@"Plant 0"]) {
            sawPlant0Row = YES;
            if ([lbl containsString:@"lvl 0"]) {
                recordFailure([NSString stringWithFormat:@"[%s] AXRow label duplicates value! label='%@' value='%@'", mode, lbl, val]);
            }
            if (![val isEqualToString:@"lvl 0"]) {
                recordFailure([NSString stringWithFormat:@"[%s] AXRow value mismatch! expected 'lvl 0', got '%@' (label='%@')", mode, val, lbl]);
            }
            if (![lbl containsString:@"Bed 0"]) {
                recordFailure([NSString stringWithFormat:@"[%s] AXRow label missing subtitle 'Bed 0'! label='%@'", mode, lbl]);
            }
        }
        if ([role isEqualToString:NSAccessibilityStaticTextRole]) {
            if ([lbl isEqualToString:@"Plant 0"] || [val isEqualToString:@"Plant 0"]) sawDupStaticPlant0 = YES;
            if ([lbl isEqualToString:@"lvl 0"] || [val isEqualToString:@"lvl 0"]) sawDupStaticLvl0 = YES;
        }
    }
    if (!sawPlant0Row) {
        recordFailure([NSString stringWithFormat:@"[%s] Did not find AXRow for 'Plant 0' in %lu accessibility children", mode, (unsigned long)children.count]);
    }
    if (sawDupStaticPlant0 || sawDupStaticLvl0) {
        recordFailure([NSString stringWithFormat:@"[%s] Found redundant AXStaticText sibling beside AXRow (plant0=%d lvl0=%d)", mode, sawDupStaticPlant0, sawDupStaticLvl0]);
    }
}

static void toggleInspectorViaToolbar(NSWindow *win) {
    for (NSToolbarItem *it in win.toolbar.items) {
        BOOL match = [it.itemIdentifier isEqualToString:@"bk.tb.toggle_inspector"];
        if (@available(macOS 14.0, *)) {
            if ([it.itemIdentifier isEqualToString:NSToolbarToggleInspectorItemIdentifier]) match = YES;
        }
        if (match) {
            if (it.action) {
                [NSApp sendAction:it.action to:it.target from:it];
                return;
            }
        }
    }
    failAndExit(@"Could not find toggle inspector toolbar item");
}

// Waits for the first real layout (up to 10 s) instead of a fixed delay, so a busy Mac can't fail the test.
static void whenReady(int triesLeft, dispatch_block_t run) {
    NSWindow *win = NSApp.windows.firstObject;
    BOOL ready = win && findOutlineView(win.contentView) && splitPaneCount(win) == 3 && inspectorPaneWidth(win) >= 150.0;
    double wait = (ready || triesLeft <= 0) ? 0.3 : 0.1;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (ready || triesLeft <= 0) run();
        else whenReady(triesLeft - 1, run);
    });
}

__attribute__((constructor))
static void bk_insp_lab_driver_init(void) {
    if (!getenv("BK_RUN_INSP_AX_TEST")) return;
    const char *mode = getenv("BK_TEST_MODE") ? getenv("BK_TEST_MODE") : "untiled";
    dispatch_async(dispatch_get_main_queue(), ^{ whenReady(100, ^{
        NSWindow *win = NSApp.windows.firstObject;
        if (!win) failAndExit(@"No NSWindow opened");
        NSOutlineView *ov = findOutlineView(win.contentView);
        if (!ov) failAndExit(@"No sidebar NSOutlineView found");

        // Step 1: Page A (Plants, has inspector)
        CGFloat sbW0 = sidebarPaneWidth(win);
        CGFloat togX0 = sidebarToggleX(win);
        CGFloat inspW0 = inspectorPaneWidth(win);
        NSUInteger panes0 = splitPaneCount(win);
        if (panes0 != 3 || inspW0 < 150.0) {
            failAndExit([NSString stringWithFormat:@"[%s] Step 1 (Plants): expected 3 panes & open inspector, got panes=%lu inspW=%.1f", mode, (unsigned long)panes0, inspW0]);
        }
        if (togX0 < 0.0 || togX0 > sbW0) {
            failAndExit([NSString stringWithFormat:@"[%s] Step 1 (Plants): sidebar toggle x=%.1f outside sidebar width %.1f", mode, togX0, sbW0]);
        }
        checkRowAccessibility(win, mode);

        // Step 2: Navigate A -> B (Short, NO inspector)
        if (!selectSidebarItemTitled(ov, @"Short")) failAndExit(@"Failed to select 'Short' in sidebar");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CGFloat sbW1 = sidebarPaneWidth(win);
            CGFloat togX1 = sidebarToggleX(win);
            CGFloat inspW1 = inspectorPaneWidth(win);
            NSUInteger panes1 = splitPaneCount(win);
            if (panes1 != 2 || inspW1 > 1.0) {
                recordFailure([NSString stringWithFormat:@"[%s] Step 2 (Short): expected 2 panes & no inspector, got panes=%lu inspW=%.1f", mode, (unsigned long)panes1, inspW1]);
            }
            if (togX1 < 0.0 || fabs(togX1 - togX0) > 20.0 || togX1 > sbW1) {
                recordFailure([NSString stringWithFormat:@"[%s] Step 2 (Short): sidebar toggle jumped! x0=%.1f x1=%.1f sbW=%.1f", mode, togX0, togX1, sbW1]);
            }

            // Step 3: Navigate B -> A (Plants, WITH inspector) -> inspector MUST come back open & toggle stays put!
            if (!selectSidebarItemTitled(ov, @"Plants")) failAndExit(@"Failed to return to 'Plants' in sidebar");
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                CGFloat sbW2 = sidebarPaneWidth(win);
                CGFloat togX2 = sidebarToggleX(win);
                CGFloat inspW2 = inspectorPaneWidth(win);
                NSUInteger panes2 = splitPaneCount(win);
                if (panes2 != 3 || inspW2 < 150.0) {
                    recordFailure([NSString stringWithFormat:@"[%s] Step 3 (Return to Plants): inspector did NOT come back open! panes=%lu inspW=%.1f", mode, (unsigned long)panes2, inspW2]);
                }
                if (togX2 < 0.0 || fabs(togX2 - togX0) > 20.0 || togX2 > sbW2) {
                    recordFailure([NSString stringWithFormat:@"[%s] Step 3 (Return to Plants): sidebar toggle jumped! x0=%.1f x2=%.1f sbW=%.1f", mode, togX0, togX2, sbW2]);
                }
                if (g_failures > 0) _exit(1);

                // Step 4: User explicitly closes inspector on A, goes A -> B -> A -> MUST stay closed!
                toggleInspectorViaToolbar(win);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.40 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    CGFloat inspWClosed = inspectorPaneWidth(win);
                    if (inspWClosed > 1.0) {
                        failAndExit([NSString stringWithFormat:@"[%s] Step 4a: user closed inspector but inspW=%.1f", mode, inspWClosed]);
                    }
                    if (!selectSidebarItemTitled(ov, @"Short")) failAndExit(@"Step 4b select Short failed");
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        if (!selectSidebarItemTitled(ov, @"Plants")) failAndExit(@"Step 4c select Plants failed");
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            CGFloat inspWStillClosed = inspectorPaneWidth(win);
                            if (inspWStillClosed > 1.0) {
                                failAndExit([NSString stringWithFormat:@"[%s] Step 4c: inspector reopened despite user closing it! inspW=%.1f", mode, inspWStillClosed]);
                            }
                            // Step 5: User opens inspector again, goes A -> B -> A -> MUST reopen!
                            toggleInspectorViaToolbar(win);
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.40 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                if (inspectorPaneWidth(win) < 150.0) {
                                    failAndExit([NSString stringWithFormat:@"[%s] Step 5a: user reopened inspector but inspW=%.1f", mode, inspectorPaneWidth(win)]);
                                }
                                if (!selectSidebarItemTitled(ov, @"Short")) failAndExit(@"Step 5b select Short failed");
                                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                    if (!selectSidebarItemTitled(ov, @"Plants")) failAndExit(@"Step 5c select Plants failed");
                                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                        CGFloat inspWFinal = inspectorPaneWidth(win);
                                        CGFloat togXFinal = sidebarToggleX(win);
                                        if (inspWFinal < 150.0) {
                                            failAndExit([NSString stringWithFormat:@"[%s] Step 5c: inspector did not stay open after reopen + A->B->A! inspW=%.1f", mode, inspWFinal]);
                                        }
                                        if (fabs(togXFinal - togX0) > 20.0) {
                                            failAndExit([NSString stringWithFormat:@"[%s] Step 5c: sidebar toggle drifted! x0=%.1f xFinal=%.1f", mode, togX0, togXFinal]);
                                        }
                                        fprintf(stderr, "PASS [%s]: A->B->A inspector restore, user choice, sidebar toggle anchor (x0=%.0f xFinal=%.0f), and AXRow value/label clean!\n",
                                                mode, togX0, togXFinal);
                                        fflush(stderr);
                                        _exit(0);
                                    });
                                });
                            });
                        });
                    });
                });
            });
        });
    }); });
}
EOF

xcrun --sdk macosx clang -dynamiclib -fobjc-arc -O2 -Wall -Wextra -Werror \
    "$TMP_DIR/driver.m" -framework Cocoa -o "$TMP_DIR/libdriver.dylib"
APP_BIN="$TMP_DIR/app/build/InspLab.app/Contents/MacOS/InspLab"

echo "=== Running InspLab test (tiles OFF) ==="
DYLD_INSERT_LIBRARIES="$TMP_DIR/libdriver.dylib" BK_RUN_INSP_AX_TEST=1 BK_TEST_MODE=untiled "$APP_BIN" --bk-background

echo "=== Running InspLab test (tiles ON) ==="
DYLD_INSERT_LIBRARIES="$TMP_DIR/libdriver.dylib" BK_RUN_INSP_AX_TEST=1 BK_TEST_MODE=tiled "$APP_BIN" --bk-background --bk-tiled-scroll

echo "ALL_MAC_INSPECTOR_AND_AX_TESTS_PASSED"
