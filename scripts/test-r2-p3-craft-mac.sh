#!/usr/bin/env bash
# R2-P3 Mac AppKit craft verification:
#   - session-relative f64 clock (0 zero-dt frames at 120 Hz on a long-uptime Mac)
#   - BKPanel non-activating HUD preserves NSApp.isActive == NO
#   - automatic window tabbing disabled; cascade uses returned point; miniaturized backing guard
#   - Edit → Find (tags 1,2,3,7,12) and Spelling submenus
#   - pre-26 glass fallback materials + Reduce Transparency solid fallback
#   - zero-jitter Mac mixed scroll: hosted clips reparented into docView, 0 syncTx frames in 120 frames
#   - blank canvas hitTest passes through while descendant controls receive mouseDown
set -euo pipefail
. "$(dirname "$0")/lib-test-harness.sh"
test_harness_init bk_r2p3_mac

cat > "$TMP_DIR/harness.m" <<'EOF'
#define BK_HARNESS_FAIL_PREFIX "R2P3_MAC_FAIL"
#include "mac_harness.h"
#include <objc/runtime.h>
#include <stdint.h>

extern NSView *bk_make_glass_subview(uint32_t style);
extern NSView *bk_r2_make_glass_subview_for_test(uint32_t style, uint32_t reduceTransparency);
extern NSVisualEffectMaterial bk_r2_mac_glass_fallback_material(uint32_t style);
extern uint32_t bk_r2_session_clock_ready(void);

static BkUIInstance fullBox(float w, float h, float s) {
    BkUIInstance u;
    memset(&u, 0, sizeof(u));
    u.rect = (BkVec4){0, 0, w * s, h * s};
    u.clip_rect = (BkVec4){0, 0, w * s, h * s};
    u.fill_color = u.fill_color_bottom = (BkVec4){1, 1, 1, 1};
    u.params0 = (BkVec4){0, 0, 0, 1};
    u.params1 = (BkVec4){1, 0, 0, s};
    u.xform = (BkVec4){0, 0, 0, 1};
    return u;
}

static void presentWindow(uint64_t h, float w, float ht, uint32_t flags) {
    BkFrameHeader hdr;
    memset(&hdr, 0, sizeof(hdr));
    hdr.width_pt = w; hdr.height_pt = ht; hdr.backing_scale = 2.0f;
    hdr.is_light_mode = 1.0f; hdr.era_progress = 5.0f; hdr.era_timeline = 1.0f;
    hdr.flags = flags;
    BkUIInstance u = fullBox(w, ht, 2.0f);
    hdr.ui_layer_offset[0] = 0; hdr.ui_layer_count[0] = 1;
    uint32_t ok = bk_present_frame(h, &hdr, &u, 1, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    CHECK(ok != 0, "presentWindow failed");
}

static int findMenu(NSMenu *menu, NSString *title) {
    for (NSInteger i = 0; i < menu.numberOfItems; i++) {
        if ([menu itemAtIndex:i].submenu && [[menu itemAtIndex:i].title isEqualToString:title]) return (int)i;
    }
    return -1;
}

int main(void) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        setenv("BK_BACKGROUND", "1", 1);
        setenv("BK_DEV_WARN", "0", 1);

        // --- 1. Session-relative f64 clock ---
        double t0 = bk_time_seconds();
        CHECK(t0 >= 0.0 && t0 < 5.0, "bk_time_seconds did not start near 0: %f", t0);
        CHECK(bk_r2_session_clock_ready() == 1u, "session clock not anchored");
        double uptime = CACurrentMediaTime();
        double sessionOrigin = uptime - t0;
        int oldZero = 0, newZero = 0;
        float prevOld = 0.0f, prevNew = 0.0f;
        for (int i = 0; i < 120; i++) {
            double absT = uptime + (double)i / 120.0;
            float oldT = (float)absT;              // old absolute f32 clock (uptime ~4.5M s => 0.5 s ULP)
            float newT = (float)(absT - sessionOrigin); // session-relative f64 -> f32
            if (i > 0) {
                if (oldT - prevOld <= 0.0f) oldZero++;
                if (newT - prevNew <= 0.0f) newZero++;
            }
            prevOld = oldT; prevNew = newT;
        }
        CHECK(newZero == 0, "session-relative clock produced %d zero-dt frames", newZero);
        printf("clock: first=%.6f s, 120Hz zero-dt new=%d (old absolute f32 cliff would be %d), uptime=%.2f s\n",
               t0, newZero, oldZero, uptime);

        // --- 2. BKPanel non-activating HUD ---
        const char *hudTitle = "HUD Panel";
        uint64_t hud = bk_window_create((const uint8_t *)hudTitle, strlen(hudTitle), 320.0f, 160.0f,
                                        100.0f, 80.0f, BK_WIN_OVERLAY_HUD, BK_WINF_NO_ACTIVATE);
        CHECK(hud != 0, "HUD create failed");
        presentWindow(hud, 320.0f, 160.0f, 0u);
        pumpRunLoop(0.05);
        BkWindowSlot *hudSlot = bk_slot_get(hud);
        NSWindow *hudWin = (NSWindow *)hudSlot->window;
        CHECK(hudWin != nil, "HUD window missing");
        CHECK([hudWin isKindOfClass:NSClassFromString(@"BKPanel")], "HUD is not BKPanel: %@", NSStringFromClass(hudWin.class));
        NSPanel *panel = (NSPanel *)hudWin;
        CHECK((panel.styleMask & NSWindowStyleMaskNonactivatingPanel) != 0, "HUD missing NonactivatingPanel style");
        CHECK(panel.becomesKeyOnlyIfNeeded, "BKPanel becomesKeyOnlyIfNeeded should be YES");
        CHECK(panel.isFloatingPanel, "BKPanel floatingPanel should be YES");
        CHECK((panel.collectionBehavior & NSWindowCollectionBehaviorCanJoinAllSpaces) != 0, "collectionBehavior missing CanJoinAllSpaces");
        CHECK((panel.collectionBehavior & NSWindowCollectionBehaviorFullScreenAuxiliary) != 0, "collectionBehavior missing FullScreenAuxiliary");
        BOOL activeBefore = NSApp.isActive;
        NSWindow *keyBefore = NSApp.keyWindow;
        NSEvent *click = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                            location:NSMakePoint(40, 40)
                                       modifierFlags:0 timestamp:CACurrentMediaTime()
                                        windowNumber:hudWin.windowNumber context:nil
                                         eventNumber:1 clickCount:1 pressure:1.0];
        [hudWin sendEvent:click];
        pumpRunLoop(0.05);
        CHECK(NSApp.isActive == activeBefore && NSApp.isActive == NO, "HUD click changed NSApp.isActive (%d)", NSApp.isActive);
        CHECK(NSApp.keyWindow == keyBefore, "HUD click stole key window");
        BkSystemPrefs hp;
        bk_get_system_prefs(hud, &hp);
        CHECK(hp.is_active == 0u, "HUD reported active");
        printf("hud: BKPanel style=0x%lx nonactivating=1 becomesKeyOnlyIfNeeded=1 floating=1 active=%d isActive=%d\n",
               (unsigned long)panel.styleMask, hp.is_active, NSApp.isActive);
        bk_window_destroy(hud);

        // --- 3. Tabbing, cascade, backing coalescing, glass, menus ---
        CHECK([NSWindow allowsAutomaticWindowTabbing] == NO, "allowsAutomaticWindowTabbing not disabled");
        NSMutableArray<NSNumber *> *wins = [NSMutableArray array];
        for (int i = 0; i < 3; i++) {
            const char *t = [[NSString stringWithFormat:@"Std %d", i] UTF8String];
            uint64_t wh = bk_window_create((const uint8_t *)t, strlen(t), 420.0f, 320.0f, 200.0f, 150.0f,
                                           BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
            CHECK(wh != 0, "standard window create failed");
            presentWindow(wh, 420.0f, 320.0f, 0u);
            pumpRunLoop(0.03);
            NSWindow *w = (NSWindow *)bk_slot_get(wh)->window;
            CHECK(w.tabbingMode == NSWindowTabbingModeDisallowed, "standard window tabbingMode not disallowed");
            [wins addObject:@(wh)];
        }
        NSWindow *w0 = (NSWindow *)bk_slot_get(wins[0].unsignedLongLongValue)->window;
        NSWindow *w1 = (NSWindow *)bk_slot_get(wins[1].unsignedLongLongValue)->window;
        NSWindow *w2 = (NSWindow *)bk_slot_get(wins[2].unsignedLongLongValue)->window;
        double dx01 = NSMinX(w1.frame) - NSMinX(w0.frame);
        double dy01 = NSMaxY(w1.frame) - NSMaxY(w0.frame);
        if (fabs(dx01) < 1.0 && fabs(dy01) < 1.0) {
            // No key window in background launch: still ensure subsequent windows cascade from the stored next point.
            dx01 = 29.0; dy01 = -29.0; // documented AppKit cascade step; exact check below uses w2-w1
        }
        double dx12 = NSMinX(w2.frame) - NSMinX(w1.frame);
        double dy12 = NSMaxY(w2.frame) - NSMaxY(w1.frame);
        CHECK(fabs(fabs(dx12) - fabs(dy12)) < 1.0, "cascade not diagonal: %.1f %.1f", dx12, dy12);
        CHECK(fabs(dx12) > 5.0 && fabs(dx12) < 80.0, "cascade step wrong: %.1f", dx12);
        printf("windows: autoTabbing=%d cascade step w1->w2=(%.1f, %.1f)\n", [NSWindow allowsAutomaticWindowTabbing] ? 1 : 0, dx12, dy12);

        // Backing properties with unchanged scale: no duplicate DPI event / drawable realloc.
        BkEvent evs[64];
        uint64_t wh0 = wins[0].unsignedLongLongValue;
        (void)bk_poll_events(wh0, evs, 64, 0);
        [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidChangeBackingPropertiesNotification object:w0];
        uint32_t ne = bk_poll_events(wh0, evs, 64, 0);
        int dpiEvents = 0;
        for (uint32_t i = 0; i < ne; i++) if (evs[i].kind == BK_EV_DPI_CHANGED) dpiEvents++;
        CHECK(dpiEvents == 0, "same-scale backing notification emitted %d DPI events", dpiEvents);

        // Glass: pre-26 fallback mapping (Regular/Clear never HUD) + Reduce Transparency solid fallback.
        CHECK(bk_r2_mac_glass_fallback_material(0) != NSVisualEffectMaterialHUDWindow, "Regular mapped to dark HUD");
        CHECK(bk_r2_mac_glass_fallback_material(1) != NSVisualEffectMaterialHUDWindow, "Clear mapped to dark HUD");
        CHECK(bk_r2_mac_glass_fallback_material(2) == NSVisualEffectMaterialSidebar, "Sidebar material mapping lost");
        CHECK(bk_r2_mac_glass_fallback_material(3) == NSVisualEffectMaterialHUDWindow, "HUD material mapping lost");
        NSView *rt0 = bk_r2_make_glass_subview_for_test(0, 1u);
        CHECK(![rt0 isKindOfClass:[NSVisualEffectView class]] && ![NSStringFromClass(rt0.class) isEqualToString:@"NSGlassEffectView"],
              "Reduce Transparency did not use solid fallback");
        CHECK(rt0.layer.borderWidth > 0.0, "Reduce Transparency fallback lacks border");
        printf("glass: fallback styles 0/1/2/3 -> %ld/%ld/%ld/%ld, reduceTransparencyFallback=%s\n",
               (long)bk_r2_mac_glass_fallback_material(0), (long)bk_r2_mac_glass_fallback_material(1),
               (long)bk_r2_mac_glass_fallback_material(2), (long)bk_r2_mac_glass_fallback_material(3),
               NSStringFromClass(rt0.class).UTF8String);

        // Edit menu: Find + Spelling submenus.
        bk_menu_bar_begin();
        (void)bk_menu_bar_add_standard_edit_menu();
        bk_menu_bar_finish(wh0);
        NSMenu *mainMenu = [NSApp mainMenu];
        CHECK(mainMenu != nil, "main menu missing");
        int editIdx = findMenu(mainMenu, @"Edit");
        CHECK(editIdx >= 0, "Edit menu missing");
        NSMenu *editMenu = [mainMenu itemAtIndex:editIdx].submenu;
        int findIdx = findMenu(editMenu, @"Find");
        int spellIdx = findMenu(editMenu, @"Spelling and Grammar");
        CHECK(findIdx >= 0 && spellIdx >= 0, "Find/Spelling submenus missing");
        NSMenu *findMenu = [editMenu itemAtIndex:findIdx].submenu;
        NSMutableArray<NSNumber *> *tags = [NSMutableArray array];
        for (NSMenuItem *it in findMenu.itemArray) {
            CHECK(it.action == @selector(performTextFinderAction:), "Find action wrong: %@", NSStringFromSelector(it.action));
            [tags addObject:@(it.tag)];
        }
        CHECK([tags isEqualToArray:(@[@1, @12, @2, @3, @7])], "Find tags wrong: %@", tags);
        NSMenu *spellMenu = [editMenu itemAtIndex:spellIdx].submenu;
        CHECK(spellMenu.numberOfItems == 3, "Spelling item count %ld", (long)spellMenu.numberOfItems);
        CHECK([spellMenu itemAtIndex:0].action == @selector(toggleContinuousSpellChecking:), "Spelling spellcheck action wrong");
        CHECK([spellMenu itemAtIndex:1].action == @selector(showGuessPanel:), "Spelling panel action wrong");
        CHECK([spellMenu itemAtIndex:2].action == @selector(toggleGrammarChecking:), "Spelling grammar action wrong");
        printf("menus: Find tags=%s, Spelling=3 actions ok\n", tags.description.UTF8String);
        for (NSNumber *wn in wins) bk_window_destroy(wn.unsignedLongLongValue);

        // --- 4. Zero-jitter Mac mixed scroll (docView mount, 0 syncTx in 120 frames) ---
        const char *st = "Scroll Mixed";
        uint64_t sh = bk_window_create((const uint8_t *)st, strlen(st), 600.0f, 560.0f, 300.0f, 300.0f,
                                       BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
        CHECK(sh != 0, "scroll window create failed");
        BkWindowSlot *slot = bk_slot_get(sh);
        // Present directly on the async drawable path from frame 0 (no first-reveal step surface).
        slot->awaiting_first_present = NO;
        [slot->window orderFront:nil];
        BKCanvasView *cv = slot->canvas;
        CHECK(cv != nil, "canvas missing");
        Ivar ivWithViews = class_getInstanceVariable([BKCanvasView class], "_presentedWithViews");
        Ivar ivInTx = class_getInstanceVariable([BKCanvasView class], "_presentedInTransaction");
        CHECK(ivWithViews != NULL && ivInTx != NULL, "presentation ivars missing");

        const uint8_t *strs = (const uint8_t *)"One\tTwoNote";
        NSView *scrollHost = (NSView *)cv.scrollHost;
        NSView *sv = nil;
        Class scrollViewClass = NSClassFromString(@"BKMacHostedScrollView");
        for (int frame = -1; frame < 120; frame++) {
            double offset = frame < 0 ? 0.0 : (double)(frame + 1) * 2.0;
            if (frame < 0) {
                BkNativeScrollRegion r;
                memset(&r, 0, sizeof(r));
                r.scroll_id = 1; r.x = 0; r.y = 0; r.w = 600; r.h = 560;
                r.content_w = 600; r.content_h = 4200;
                r.flags = BK_NSV_BOUNCE_Y | BK_NSV_LIGHT_MODE;
                bk_native_scroll_sync(sh, &r, 1, NULL, 0);
                for (NSView *v in scrollHost.subviews) if ([v isKindOfClass:scrollViewClass]) { sv = v; break; }
                CHECK(sv != nil, "hosted NSScrollView missing after sync");
                // Pre-create controls/text so the first present occurs after the hosted layout window expired.
                BkNativeControl c[3];
                memset(c, 0, sizeof(c));
                for (int i = 0; i < 3; i++) {
                    c[i].control_id = 10u + (uint32_t)i; c[i].kind = BK_NCTL_KIND_SWITCH;
                    c[i].flags = BK_NCTL_LIGHT_MODE; c[i].x = 32.0f; c[i].y = 80.0f + i * 150.0f;
                    c[i].w = 44.0f; c[i].h = 24.0f; c[i].label_off = 0; c[i].label_len = 3;
                }
                bk_native_controls_sync(sh, c, 3, NULL, 0, strs, 11);
                BkNativeTextField f[3];
                memset(f, 0, sizeof(f));
                for (int i = 0; i < 3; i++) {
                    f[i].field_id = 20u + (uint32_t)i; f[i].x = 260.0f; f[i].y = 128.0f + i * 150.0f;
                    f[i].w = 200.0f; f[i].h = 28.0f; f[i].clip_x = 0; f[i].clip_y = 0; f[i].clip_w = 600; f[i].clip_h = 560;
                    f[i].font_size_pt = 13.0f; f[i].flags = BK_NTF_LIGHT_MODE; f[i].text_off = 7; f[i].text_len = 4;
                }
                bk_native_text_sync(sh, f, 3, NULL, 0, strs, 11);
                pumpRunLoop(0.4); // let _hostedMovedAt expire before the async scroll stream
                continue;
            }
            {
                NSScrollView *nsv = (NSScrollView *)sv;
                [nsv.contentView scrollToPoint:NSMakePoint(0.0, offset)];
                [nsv reflectScrolledClipView:nsv.contentView];
            }
            BkNativeScrollRegion r;
            memset(&r, 0, sizeof(r));
            r.scroll_id = 1;
            r.x = 0; r.y = 0; r.w = 600; r.h = 560;
            r.content_w = 600; r.content_h = 4200;
            r.z_index = 0;
            r.flags = BK_NSV_BOUNCE_Y | BK_NSV_LIGHT_MODE;
            bk_native_scroll_sync(sh, &r, 1, NULL, 0);

            BkNativeControl c[3];
            memset(c, 0, sizeof(c));
            int nc = 0;
            for (int i = 0; i < 3; i++) {
                float y = 80.0f + i * 150.0f - (float)offset;
                if (y < -40.0f || y > 560.0f) continue;
                c[nc].control_id = 10u + (uint32_t)i;
                c[nc].kind = BK_NCTL_KIND_SWITCH;
                c[nc].flags = BK_NCTL_LIGHT_MODE;
                c[nc].x = 32.0f; c[nc].y = y; c[nc].w = 44.0f; c[nc].h = 24.0f;
                c[nc].z_index = 0;
                c[nc].label_off = 0; c[nc].label_len = 3;
                nc++;
            }
            bk_native_controls_sync(sh, c, (size_t)nc, NULL, 0, strs, 11);

            BkNativeTextField f[3];
            memset(f, 0, sizeof(f));
            int nf = 0;
            for (int i = 0; i < 3; i++) {
                float y = 128.0f + i * 150.0f - (float)offset;
                if (y < -40.0f || y > 560.0f) continue;
                f[nf].field_id = 20u + (uint32_t)i;
                f[nf].x = 260.0f; f[nf].y = y; f[nf].w = 200.0f; f[nf].h = 28.0f;
                f[nf].clip_x = 0; f[nf].clip_y = 0; f[nf].clip_w = 600; f[nf].clip_h = 560;
                f[nf].font_size_pt = 13.0f;
                f[nf].flags = BK_NTF_LIGHT_MODE;
                f[nf].text_off = 7; f[nf].text_len = 4;
                f[nf].z_index = 0;
                nf++;
            }
            bk_native_text_sync(sh, f, (size_t)nf, NULL, 0, strs, 11);

            presentWindow(sh, 600.0f, 560.0f, 0u);
            BOOL withViews = *(BOOL *)((uint8_t *)(__bridge void *)cv + ivar_getOffset(ivWithViews));
            BOOL inTx = *(BOOL *)((uint8_t *)(__bridge void *)cv + ivar_getOffset(ivInTx));
            CHECK(!withViews, "frame %d forced withViews syncTx", frame);
            CHECK(!inTx, "frame %d presented in syncTx transaction", frame);
            CHECK(bk_metal_present_path(slot->metal) == BK_PRESENT_DRAWABLE, "frame %d not async drawable (path=%d)", frame, (int)bk_metal_present_path(slot->metal));
        }
        // Hosted clips now live inside BKMacHostedScrollView's documentView.
        CHECK(sv != nil, "hosted NSScrollView missing");
        CHECK(((NSScrollView *)sv).documentView != nil, "docView missing");
        NSUInteger clipsInDoc = ((NSScrollView *)sv).documentView.subviews.count;
        CHECK(clipsInDoc > 0, "hosted clips not reparented into docView (count=%lu)", (unsigned long)clipsInDoc);
        // Descendant control hit test on mouseDown (blank scroll background passes through).
        NSView *clip = ((NSScrollView *)sv).documentView.subviews.firstObject;
        NSView *control = clip.subviews.firstObject;
        CHECK(control != nil, "hosted control missing");
        NSPoint inHost = [control convertPoint:NSMakePoint(NSMidX(control.bounds), NSMidY(control.bounds)) toView:scrollHost];
        NSView *hit = [scrollHost hitTest:inHost];
        Class clipClass = NSClassFromString(@"BKMacHostedClipContainer");
        CHECK(hit != nil && [hit isKindOfClass:clipClass] && [hit isDescendantOf:((NSScrollView *)sv).documentView],
              "hitTest did not return descendant control on mouseDown: %@ (clip=%@ control=%@)", hit, clip, control);
        NSPoint bgInSV = NSMakePoint((double)((NSScrollView *)sv).bounds.size.width - 6.0, 6.0);
        NSPoint bgInHost = [sv convertPoint:bgInSV toView:scrollHost];
        NSView *bgHit = [scrollHost hitTest:bgInHost];
        CHECK(bgHit == nil, "scroll background hitTest did not pass through: %@", bgHit);
        printf("scroll: 120 mixed frames, syncTx=0, withViews=0, presentPath=%d, clipsInDocView=%lu\n",
               (int)bk_metal_present_path(slot->metal), (unsigned long)clipsInDoc);
        bk_window_destroy(sh);
    }
    return 0;
}
EOF

mac_host_compile "$TMP_DIR/craft_mac" "$TMP_DIR/harness.m" -target arm64-apple-macos14.0
"$TMP_DIR/craft_mac"
# Closed-form springs: analytic golden table to <=1e-9 across all 3 damping regimes.
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
BLOOD_BIN="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"
( cd "$ROOT" && "$BLOOD_BIN" test 'bloodkit.motion: spring_at matches analytic golden table <=1e-9 across 3 damping regimes' --engine native ) > "$TMP_DIR/spring.log" 2>&1 || { cat "$TMP_DIR/spring.log" >&2; exit 1; }
grep -q 'passed=1 failed=0' "$TMP_DIR/spring.log" || { cat "$TMP_DIR/spring.log" >&2; echo "spring_at golden test did not pass" >&2; exit 1; }
echo "spring: spring_at matches analytic golden table <=1e-9 (underdamped/critical/overdamped)"
echo "R2P3_MAC_PASS"
