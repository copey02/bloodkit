#!/usr/bin/env bash
# iPhone host test that runs on the Mac: builds bloodkit_uikit.m for Mac Catalyst with a small C app and checks that
#   1. one change is one tick, and rest is no tick;
#   2. a frame asked for while a tick runs is still drawn, whoever asks and whatever the app says about being idle;
#   3. a loading row is the system's spinner: it turns without a tick, and stops when it is out of sight;
#   4. `bk_native_text_set_focus` reaches a field in a sheet, takes the keyboard from it, and a field out of sight refuses it;
#   5. the page and the canvas can be the first responder without a keyboard, which UIKit would show with every menu;
#   6. an app takes the sound from other apps when it plays, not when it opens a file or turns the media buttons on;
#      An app with its own audio engine sets up the session itself, hears of interruptions and unplugged headphones, and shows
#      a picture and skip buttons on the lock screen;
#   7. what an app draws above a control or a text field follows a change of it;
#   8. a finger moves a slider that lies in a scroll view and nothing else, scrolls when it starts on its track and goes up, and
#      hits a bar that the app draws over it;
#   9. an app that turns tiled scroll on but draws its rows itself is told that this does nothing;
#  10. a row that rests swiped open costs no tick, and is let go when it closes, or when the
#      list changes under it. A clipped row belongs to the list showing it;
#  11. an app that plays sound runs in the background, once for each thing that happens, draws nothing there and gives the time
#      it asked iOS for back; an app that plays none does not run,
#      but takes the news of its workers, and draws nothing then either. Both are told that they go to the background before
#      iOS can suspend them, and that they are back before a frame shows, once each and in order, also when 65 older events
#      wait and a tick reads only 64;
#  12. a list that gets shorter and lower at once, as when the phone is turned, keeps its place;
#  13. the second column of a split view opens at its top with its large title, after a pop and when another row is picked, also
#      while the last page still slides away, over a list that is scrolled, and after the window was made narrow.
#      Folding keeps three detail pages in order and Back removes one at a time.
#      A pop on an inactive tab waits for that tab, even across a fold or unfold, one event per page.
#  14. while UIKit animates the size of a page (the phone is turned), the page is drawn at the size it has on screen.
#  15. a row under the finger is grey as a whole, and round where its card is; a button in it leaves it as it is.
#  16. disconnecting the scene closes the app once and releases the window slot.
#  17. a player bar button and the bar around it each send just their own tap.
#  18. the root controller allows upside-down portrait on iPad and excludes it on iPhone.
#  19. compact multi-surface and single-canvas stacks install three pages above the root without a transition.
#      Back on the multi-surface stack reveals each preceding page and then the original root.
#  20. the path snapshot, incoming URL, and notice action, replacement and expiry work while idle.
#  21. a notice is on the topmost sheet or cover, where VoiceOver and a finger reach its action. It moves there when one
#      opens, back when it closes, above the tab and player bars, and is let go when it is over.
#      Its action grows with the text size, and is under the message at the accessibility sizes, also when the size changes,
#      and at any size without room for both in a row. The message keeps a line, and the action is at least 44 by 44 points.
# It opens a window behind the others for about two and a half minutes.
#   scripts/test-ios-host-catalyst.sh                 build and run
#   scripts/test-ios-host-catalyst.sh --build-only D  only leave D/BKHostTest.app (run it with "-log FILE")
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT="$ROOT/bloodkit"
. "$ROOT/scripts/lib-local-lock.sh"
bk_heavy_lock test-ios-host-catalyst.sh
trap 'bk_heavy_unlock' EXIT
if [[ "${1:-}" == "--build-only" ]]; then
    DIR="$2"; mkdir -p "$DIR"
else
    DIR="$(mktemp -d /tmp/bk_ios_host.XXXXXX)"
    trap 'rm -rf "$DIR"; bk_heavy_unlock' EXIT
fi
APP="$DIR/BKHostTest.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"

cat > "$DIR/harness.m" <<'EOF'
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"
#include "finger.h"

static FILE *out;
static void singlePage(void);
static NSString *errors;       // the file with what the app says on stderr
static uint64_t win;
static BOOL observeSlider, sawPreview, sawDone;
static double sliderValue;
static uint32_t ticks, wants, presses, commands;
static unsigned barTaps, lastBarAction, backgrounds, foregrounds;
static uint32_t drawn;        // drawables taken
static BOOL onePoll;          // a tick reads once, as an app in Blood does
static uint32_t queuedRead, queuedBad, readBeforeChange, drawnBeforeChange; // of the numbered events in the queue
static BkEvent heard;          // the last media command
static unsigned noticeReplies, noticeActions, openedURLs;
static BOOL detailShown, ordinaryNav, replacing;
static __weak UIViewController *returnSlot, *originalStack;
static uint32_t tab, detailDepth, phoneDepth;
static unsigned pops;
static void tabPage(void);
static int failures;
static void (^inTick)(void);  // runs once, inside the next tick
static void (*page)(void);    // what the app draws in every tick

// Distinct from the window handle, with high bits set to catch truncation.
static const uint64_t appHandle = 0x123456789abcdef0ULL;
static uint64_t closedApp;
static unsigned closes;
uint64_t bk_ios_app_open(uint64_t handle) { win = handle; return appHandle; }
void bk_ios_app_close(uint64_t app) { closedApp = app; closes++; }
uint32_t bk_ios_app_tick(uint64_t app, uint64_t handle, double now) {
    if (app != appHandle || handle != win || !(now > 0.0)) failures++;
    ticks++;
    BkEvent evs[64];
    for (size_t n; (n = bk_poll_events(handle, evs, 64, 0u)) > 0;) {
        for (size_t i = 0; i < n; i++) {
            if (evs[i].kind == BK_EV_NET_DONE) queuedBad += evs[i].a != queuedRead++;
            if (evs[i].kind == BK_EV_LIFECYCLE && evs[i].a >= 2u) { readBeforeChange = queuedRead; drawnBeforeChange = drawn; }
            if (observeSlider && evs[i].kind == BK_EV_NATIVE_CONTROL_CHANGED && evs[i].a == 600u) {
                if (sawDone) failures++; // No repeat or preview may follow the commit.
                sliderValue = evs[i].x;
                if (evs[i].c == 1) sawDone = YES;
                else sawPreview = YES;
            }
            if (evs[i].kind == BK_EV_ALERT_RESULT && evs[i].b >= 901 && evs[i].b <= 914) {
                noticeReplies++;
                noticeActions += evs[i].a;
                if (evs[i].a != (evs[i].b == 902 || evs[i].b == 904 || evs[i].b == 907 || evs[i].b == 909 ||
                                 evs[i].b == 910 || evs[i].b == 914)) failures++;
            }
            if (evs[i].kind == BK_EV_OPEN_URL) {
                uint8_t buf[64] = {0};
                bk_event_text_copy(handle, evs[i].text_off, evs[i].text_len, buf, sizeof buf);
                if (strcmp((char *)buf, "bk://test/open")) failures++;
                openedURLs++;
            }
            presses += evs[i].kind == BK_EV_MOUSE_DOWN;
            backgrounds += evs[i].kind == BK_EV_LIFECYCLE && evs[i].a == 2u;
            foregrounds += evs[i].kind == BK_EV_LIFECYCLE && evs[i].a == 3u;
            if (evs[i].kind == BK_EV_MEDIA_COMMAND) { commands++; heard = evs[i]; }
            if (evs[i].kind == BK_EV_HOSTED_ACCESSORY_TAP) { barTaps++; lastBarAction = evs[i].a; }
            if (evs[i].kind == BK_EV_HOSTED_NAV_ACTION && evs[i].b == 2u) {
                pops++;
                if (evs[i].mods != (page == tabPage ? 701u : 0u)) failures++;
                if (replacing) {
                    // The original stack must still be attached after UIKit committed the tab switch.
                    if (!originalStack || !returnSlot || originalStack.parentViewController != returnSlot ||
                        ![returnSlot.childViewControllers containsObject:originalStack]) failures++;
                    for (UIViewController *child in returnSlot.childViewControllers)
                        if ([child isKindOfClass:ordinaryNav ? UINavigationController.class : UISplitViewController.class]) failures++;
                    if (tab != 0 || evs[i].a || evs[i].c != (ordinaryNav ? BK_ISPLIT_COL_SECONDARY : 0u)) failures++;
                    detailShown = replacing = NO;
                } else if ((page == singlePage || (ordinaryNav && page == tabPage)) && phoneDepth) {
                    phoneDepth--;
                    if (evs[i].c || evs[i].a != phoneDepth) failures++;
                } else if (evs[i].c == BK_ISPLIT_COL_SECONDARY) {
                    if (detailDepth) {
                        detailDepth--;
                        if (evs[i].a != detailDepth) failures++;
                    } else detailShown = NO;
                }
            }
        }
        if (onePoll) break;
    }
    CGSize size = bk_slot_get(handle)->canvas.bounds.size;
    BkFrameHeader f = {0};
    f.width_pt = (float)size.width; f.height_pt = (float)size.height; f.backing_scale = 2.0f;
    f.is_light_mode = 1.0f; f.era_progress = 5.0f; f.era_timeline = 1.0f;
    if (page) page();
    bk_present_frame(handle, &f, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    if (inTick) {
        void (^b)(void) = inTick;
        inTick = nil;
        b();
    }
    return wants;
}

static void after(double s, dispatch_block_t b) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(s * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
}

typedef struct { const char *name; void (*start)(void); double seconds; uint32_t least, most; BOOL (*holds)(void); } Step;

static void pushOnly(void) {
    BkEvent ev = {0};
    ev.kind = BK_EV_MEMORY_WARNING;
    bk_slot_push_event(bk_slot_get(win), ev);
}
static void rest(void) {}
static void draw(void) { bk_request_frame(win, 1u); }
static void oneChange(void) { bk_request_frame(win, 1u); }
static void wakeInTick(void) { inTick = ^{ bk_request_frame(win, 1u); }; bk_request_frame(win, 1u); }
static void pushInTick(void) { inTick = ^{ pushOnly(); }; bk_request_frame(win, 1u); }
static void wakeThenIdleInTick(void) { inTick = ^{ bk_request_frame(win, 1u); bk_set_idle_paused(win, 1u); }; bk_request_frame(win, 1u); }
static void wakeThenIdle(void) { bk_request_frame(win, 1u); bk_set_idle_paused(win, 1u); }
static void animate(void) { wants = 1u; bk_request_frame(win, 1u); after(0.2, ^{ wants = 0u; }); }
static void tenChanges(void) { for (int i = 0; i < 10; i++) after(0.05 * i, ^{ bk_request_frame(win, 1u); }); }

// The loading row: shown, scrolled away, back, and gone.
static void showSpinner(uint32_t flags, size_t count) {
    BkNativeControl c = {0};
    c.control_id = 500u; c.kind = BK_NCTL_KIND_SPINNER; c.flags = flags | BK_NCTL_LIGHT_MODE;
    c.x = 40.0f; c.y = 120.0f; c.w = 20.0f; c.h = 20.0f;
    c.clip_x = 36.0f; c.clip_y = 116.0f; c.clip_w = 28.0f; c.clip_h = 28.0f;
    c.label_len = 8u;
    bk_native_controls_sync(win, &c, count, NULL, 0, (const uint8_t *)"Fetching", 8u);
}
static id find(UIView *v, Class c) {
    if ([v isKindOfClass:c]) return v;
    for (UIView *sub in v.subviews) {
        id f = find(sub, c);
        if (f) return f;
    }
    return nil;
}
static BOOL shown(UIView *v) {
    for (; v; v = v.superview) if (v.hidden) return NO;
    return YES;
}
static UIActivityIndicatorView *spinner(void) { return find(bk_slot_get(win)->canvas, UIActivityIndicatorView.class); }
static void spinnerOn(void) { showSpinner(0u, 1u); }
static void spinnerCovered(void) { showSpinner(BK_NCTL_OCCLUDED, 1u); }
static void spinnerOff(void) { showSpinner(0u, 0u); }
static BOOL spinnerTurns(void) {
    UIActivityIndicatorView *s = spinner();
    UIView *canvas = bk_slot_get(win)->canvas;
    CGPoint mid = [canvas convertPoint:CGPointMake(CGRectGetMidX(s.bounds), CGRectGetMidY(s.bounds)) fromView:s];
    return s && s.isAnimating && shown(s) && fabs(mid.x - 50.0) < 1.0 && fabs(mid.y - 130.0) < 1.0 &&
        [s.superview.accessibilityLabel isEqualToString:@"Fetching"] && ![[canvas hitTest:mid withEvent:nil] isDescendantOfView:s.superview];
}
static BOOL spinnerStopped(void) { return spinner() && !spinner().isAnimating && !shown(spinner()); }
static BOOL spinnerGone(void) { return !spinner(); }

// A text field in a sheet, which has a window of its own here.
static void syncSheet(uint32_t flags, uint32_t open, size_t fields) {
    BkHostedSheetConfig cfg = { .flags = BK_SHEET_DETENT_LARGE, .dimming_alpha = -1.0f };
    BkSurfaceInfo info = {0};
    if (!bk_surface_sheet_sync(win, 9u, open, &cfg, &info) || !open) return;
    BkNativeTextField f = {0};
    f.field_id = 600u; f.flags = flags; f.font_size_pt = 17.0f; f.text_len = 4u;
    f.x = f.clip_x = 20.0f; f.y = f.clip_y = 100.0f; f.w = f.clip_w = 200.0f; f.h = f.clip_h = 44.0f;
    bk_surface_bind(win, info.surface_id);
    bk_native_text_sync(win, &f, fields, NULL, 0, (const uint8_t *)"Name", 4u);
    bk_surface_bind(win, 0u);
}
static UITextField *findField(UIView *v) {
    if ([v isKindOfClass:UITextField.class]) return (UITextField *)v;
    for (UIView *sub in v.subviews) {
        UITextField *f = findField(sub);
        if (f) return f;
    }
    return nil;
}
static UITextField *sheetField(void) {
    return findField(bk_slot_get(win)->canvas.window.rootViewController.presentedViewController.view);
}
static void focusField(void) { bk_native_text_set_focus(win, 600u, 1u); syncSheet(0u, 1u, 1u); }
static BOOL fieldFocused(void) { return sheetField().isFirstResponder; }
static void unfocus(void) { bk_native_text_set_focus(win, 0u, 0u); }
static BOOL fieldNotFocused(void) { return sheetField() && !sheetField().isFirstResponder; }
/// The page takes the focus at launch, the canvas when there is something to undo. A text field keeps the system's keyboard.
static BOOL noKeyboard(UIResponder *r) { return r.canBecomeFirstResponder && r.inputView && CGRectIsEmpty(r.inputView.bounds); }
static BOOL menusWithoutKeyboard(void) {
    UIView *c = bk_slot_get(win)->canvas;
    return noKeyboard(c) && noKeyboard(c.window.rootViewController) && sheetField() && !sheetField().inputView;
}
static void hideField(void) { syncSheet(BK_NTF_OCCLUDED, 1u, 1u); }
static BOOL fieldRefuses(void) { return sheetField() && ![sheetField() becomeFirstResponder]; }
// The page of the sheet gets narrower the way a page does when the phone is turned.
@interface BKIOSCanvasView (Turning)
- (void)beginLiveResize;
- (void)endLiveResize;
@end
static float wideW, midW, endW;
static float sheetWidth(void) {
    BkHostedSheetConfig cfg = { .flags = BK_SHEET_DETENT_LARGE, .dimming_alpha = -1.0f };
    BkSurfaceInfo info = {0};
    bk_surface_sheet_sync(win, 9u, 1u, &cfg, &info);
    return info.width_pt;
}
static void turnSheetPage(void) {
    BKIOSCanvasView *root = bk_slot_get(win)->canvas;
    UIView *page = sheetField();
    while (page && ![page isKindOfClass:root.class]) page = page.superview;
    page = page.superview;  // the view of the sheet's controller, which the page fills
    CGRect f = page.frame;
    wideW = sheetWidth();
    [root beginLiveResize];
    [UIView animateWithDuration:0.4 delay:0.0 options:UIViewAnimationOptionCurveLinear animations:^{
        page.frame = CGRectMake(f.origin.x, f.origin.y, f.size.width * 0.5, f.size.height);
        [page layoutIfNeeded];
    } completion:^(BOOL done) {
        (void)done;
        [root endLiveResize];
        endW = sheetWidth();
        page.frame = f;
    }];
    after(0.2, ^{ midW = sheetWidth(); });
}
static BOOL pageFollowed(void) {
    fprintf(out, "width %.0f, half way %.0f, at the end %.0f\n", wideW, midW, endW);
    return wideW > 100.0f && midW < wideW * 0.95f && midW > wideW * 0.55f && fabsf(endW - wideW * 0.5f) < 1.0f;
}
// Three rows of a card under the finger, one after the other: the grey is the whole row, and round where the card is.
@interface BKIOSCanvasView (Pressing)
- (void)showRowPressAtCanvasPoint:(CGPoint)pt;
- (void)endRowPress:(BOOL)animated;
@end
static UIView *findGrey(UIView *v) {
    if ([v.superview isKindOfClass:UIScrollView.class] && CGRectGetWidth(v.frame) == 300.0 && v.backgroundColor) return v;
    for (UIView *sub in v.subviews) {
        UIView *f = findGrey(sub);
        if (f) return f;
    }
    return nil;
}
static int rowsRight;
static BOOL pressRow(BKIOSCanvasView *page, CGFloat y, CACornerMask corners) {
    [page showRowPressAtCanvasPoint:CGPointMake(100.0, y + 30.0)];
    UIView *g = findGrey(page);
    CGRect f = g ? [page convertRect:g.bounds fromView:g] : CGRectNull;
    return g && g.alpha == 1.0 && fabs(CGRectGetMinY(f) - y) < 0.6 && CGRectGetHeight(f) == 60.0 && g.layer.maskedCorners == corners;
}
static void pressRows(void) {
    bk_tiled_scroll_set_enabled(1u); // the app is told about it a second after its first list, which is this one
    BkHostedSheetConfig cfg = { .flags = BK_SHEET_DETENT_LARGE, .dimming_alpha = -1.0f };
    BkSurfaceInfo info = {0};
    bk_surface_sheet_sync(win, 9u, 1u, &cfg, &info);
    BkNativeScrollRegion r = {0};
    r.scroll_id = 700u; r.y = 200.0f; r.w = 340.0f; r.h = 300.0f; r.content_w = 340.0; r.content_h = 300.0; r.inset_top = 1.0f;
    BkAxNode n[4] = {0};
    for (int i = 0; i < 3; i++) n[i] = (BkAxNode){ .x = 20.0f, .y = 200.0f + 60.0f * i, .w = 300.0f, .h = 60.0f, .id = 701u + i, .role = 1u,
                                                   .flags = BK_AX_FLAG_PRESS_ROW, .z_index = 20 };
    n[3] = (BkAxNode){ .x = 270.0f, .y = 330.0f, .w = 40.0f, .h = 40.0f, .id = 710u, .role = 1u, .z_index = 28 }; // a button in the last row
    bk_surface_bind(win, info.surface_id);
    bk_native_scroll_sync(win, &r, 1, NULL, 0);
    bk_set_a11y_nodes(win, n, 4, (const uint8_t *)"", 0);
    bk_surface_bind(win, 0u);
    UIView *v = sheetField();
    while (v && ![v isKindOfClass:[bk_slot_get(win)->canvas class]]) v = v.superview;
    BKIOSCanvasView *page = (BKIOSCanvasView *)v;
    const CACornerMask top = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner, bottom = kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    rowsRight = pressRow(page, 200.0, top) + pressRow(page, 260.0, 0) + pressRow(page, 320.0, bottom);
    [page showRowPressAtCanvasPoint:CGPointMake(290.0, 350.0)];
    n[0].flags |= BK_AX_FLAG_ROW_ABOVE; // below a text, which is no row here
    bk_surface_bind(win, info.surface_id);
    bk_set_a11y_nodes(win, n, 4, (const uint8_t *)"", 0);
    bk_surface_bind(win, 0u);
    rowsRight += pressRow(page, 200.0, 0);
    bk_surface_sheet_sync(win, 9u, 1u, &cfg, &info);
    if ((info.flags & BK_SURFACE_ROW_PRESS) != 0u) rowsRight++;
    [page endRowPress:YES];
}
static BOOL greyGone(void) {
    fprintf(out, "%d of 5 presses right\n", rowsRight);
    return rowsRight == 5 && !findGrey(bk_slot_get(win)->canvas.window.rootViewController.presentedViewController.view);
}
static void closeSheet(void) { syncSheet(0u, 0u, 0u); }

// The draw just before presentation can withdraw the sheet or replace it under the same ID.
static uint32_t pendingSheet;
static void changeOpeningSheet(BOOL replace) {
    inTick = ^{
        BkHostedSheetConfig cfg = { .flags = BK_SHEET_DETENT_LARGE | BK_SHEET_ZOOM, .dimming_alpha = -1.0f,
                                    .zoom_source_id = 71u, .zoom_w = 44.0f, .zoom_h = 44.0f };
        BkSurfaceInfo info = {0};
        bk_surface_sheet_sync(win, 9u, 1u, &cfg, &info);
        pendingSheet = info.surface_id;
        inTick = ^{
            closeSheet();
            if (replace) syncSheet(0u, 1u, 1u);
        };
    };
    draw();
}
static void withdrawSheet(void) { changeOpeningSheet(NO); }
static void replaceSheet(void) { changeOpeningSheet(YES); }
static BOOL pendingSheetGone(void) {
    return pendingSheet && !bk_zoom_active_source_id(win) &&
           !bk_surface_sheet_header_sync(win, pendingSheet, NULL, 0, 0, 0, NULL, 0, NULL, 0, 0, 0);
}
static BOOL sheetStayedClosed(void) {
    UIViewController *root = bk_slot_get(win)->window.rootViewController;
    return pendingSheetGone() && root && !root.presentedViewController && !root.view.accessibilityElementsHidden;
}
static BOOL replacementShown(void) { return pendingSheetGone() && sheetField(); }

// Sound: a silent file, and how often the app took the sound for itself. `prepareToPlay` does so as well.
static int taken;
static uint32_t song;
static void countCalls(Class c, SEL s) {
    Method m = class_getInstanceMethod(c, s);
    IMP was = method_getImplementation(m);
    method_setImplementation(m, s == @selector(prepareToPlay)
        ? imp_implementationWithBlock(^BOOL(id o) { taken++; return ((BOOL (*)(id, SEL))was)(o, s); })
        : imp_implementationWithBlock(^BOOL(id o, BOOL on, NSError **e) { if (on) taken++; return ((BOOL (*)(id, SEL, BOOL, NSError **))was)(o, s, on, e); }));
}
static void openSong(void) {
    countCalls(AVAudioPlayer.class, @selector(prepareToPlay));
    countCalls(AVAudioSession.class, @selector(setActive:error:));
    uint32_t bytes = 44100u * 2u, all = bytes + 36u, sixteen = 16u, rate = 44100u, perSecond = 88200u;
    uint16_t pcm[] = { 1u, 1u }, frame[] = { 2u, 16u };
    NSMutableData *d = [NSMutableData dataWithBytes:"RIFF" length:4u];
    [d appendBytes:&all length:4u]; [d appendBytes:"WAVEfmt " length:8u]; [d appendBytes:&sixteen length:4u];
    [d appendBytes:pcm length:4u]; [d appendBytes:&rate length:4u]; [d appendBytes:&perSecond length:4u]; [d appendBytes:frame length:4u];
    [d appendBytes:"data" length:4u]; [d appendBytes:&bytes length:4u]; [d increaseLengthBy:bytes];
    NSString *file = [NSTemporaryDirectory() stringByAppendingPathComponent:@"bk-host-test.wav"];
    [d writeToFile:file atomically:YES];
    bk_media_commands_enable(win, BK_MEDIA_CMD_ALL);
    song = bk_audio_open_file((const uint8_t *)file.UTF8String, strlen(file.UTF8String));
    [NSFileManager.defaultManager removeItemAtPath:file error:nil];
}
static BOOL soundNotTaken(void) { return song && taken == 0; }
static void playSong(void) { bk_audio_play(song); }
static BOOL soundTaken(void) { return taken > 0; }
static void stopSong(void) { bk_audio_stop(song); bk_media_commands_enable(win, 0u); }

// The same app with an audio engine of its own, against the system's real audio session and MediaPlayer.
static void ownSession(void) {
    bk_audio_close(song);
    taken = 0;
    if (bk_audio_session_set(BK_AUDIO_SESSION_SPOKEN_AUDIO) != 1u) failures++;
}
static BOOL sessionIsSpoken(void) {
    AVAudioSession *s = AVAudioSession.sharedInstance;
    return taken == 1 && [s.category isEqual:AVAudioSessionCategoryPlayback] && [s.mode isEqual:AVAudioSessionModeSpokenAudio] &&
        s.routeSharingPolicy == AVAudioSessionRouteSharingPolicyLongFormAudio;
}
static void sessionNews(NSNotificationName name, NSDictionary *info) {
    [NSNotificationCenter.defaultCenter postNotificationName:name object:AVAudioSession.sharedInstance userInfo:info];
}
static void interrupt(void) {
    sessionNews(AVAudioSessionInterruptionNotification, @{ AVAudioSessionInterruptionTypeKey: @(AVAudioSessionInterruptionTypeBegan) });
}
static BOOL interrupted(void) { return heard.a == BK_MEDIA_EV_INTERRUPTION_BEGAN; }
static void endInterruption(void) {
    sessionNews(AVAudioSessionInterruptionNotification, @{ AVAudioSessionInterruptionTypeKey: @(AVAudioSessionInterruptionTypeEnded) });
}
static BOOL endedWithoutResume(void) { return heard.a == BK_MEDIA_EV_INTERRUPTION_ENDED && heard.x == 0.0f; }
static void unplug(void) {
    sessionNews(AVAudioSessionRouteChangeNotification,
                @{ AVAudioSessionRouteChangeReasonKey: @(AVAudioSessionRouteChangeReasonOldDeviceUnavailable) });
}
static BOOL unplugged(void) { return heard.a == BK_MEDIA_EV_ROUTE_UNPLUGGED; }
static id mediaObject(NSString *cls, NSString *shared) { return [NSClassFromString(cls) valueForKey:shared]; }
static NSString *cover;
static void nowPlayingWithCover(void) {
    cover = [NSTemporaryDirectory() stringByAppendingPathComponent:@"bk-host-cover.png"];
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(1500.0, 750.0)];
    [[r PNGDataWithActions:^(UIGraphicsImageRendererContext *c) { [UIColor.redColor setFill]; [c fillRect:c.format.bounds]; }]
        writeToFile:cover atomically:YES];
    bk_media_commands_enable_skip(win, BK_MEDIA_CMD_PLAY, 30.0, 15.0);
    bk_now_playing_set((const uint8_t *)"Episode", 7u, NULL, 0u, NULL, 0u, (const uint8_t *)cover.UTF8String, strlen(cover.UTF8String),
                       600.0, 10.0, 1.5f, 1u);
}
static BOOL coverShown(void) {
    [NSFileManager.defaultManager removeItemAtPath:cover error:nil];
    NSDictionary *info = [mediaObject(@"MPNowPlayingInfoCenter", @"defaultCenter") valueForKey:@"nowPlayingInfo"];
    id art = info[@"artwork"], buttons = mediaObject(@"MPRemoteCommandCenter", @"sharedCommandCenter");
    UIImage *(*imageAt)(id, SEL, CGSize) = (void *)[art methodForSelector:@selector(imageWithSize:)];
    CGSize size = art ? imageAt(art, @selector(imageWithSize:), CGSizeMake(1024.0, 512.0)).size : CGSizeZero;
    return [info[@"title"] isEqual:@"Episode"] && size.width > 0.0 && size.width <= 1024.0 &&
        [info[@"MPNowPlayingInfoPropertyPlaybackRate"] isEqual:@1.5] &&
        [[buttons valueForKeyPath:@"skipForwardCommand.enabled"] boolValue] &&
        [[buttons valueForKeyPath:@"skipForwardCommand.preferredIntervals"] isEqual:@[@30.0]] &&
        [[buttons valueForKeyPath:@"skipBackwardCommand.preferredIntervals"] isEqual:@[@15.0]];
}
static void endSession(void) {
    bk_media_commands_enable(win, 0u);
    bk_now_playing_clear();
    if (bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) != 1u) failures++;
    interrupt();  // nobody is told any more
}
static BOOL sessionEnded(void) {
    return unplugged() && ![mediaObject(@"MPNowPlayingInfoCenter", @"defaultCenter") valueForKey:@"nowPlayingInfo"];
}

// A page with a line of text above a slider and a text field, and that line shows what they hold. As in any low-level app, it is
// drawn before the app asks them.
static double sliderInLine;
static char typed[64], typedInLine[64];
static uint32_t returns, returnsInLine;
static void formPage(void) {
    sliderInLine = sliderValue; returnsInLine = returns;
    memcpy(typedInLine, typed, sizeof typed);
    double v = 0.0;
    if (bk_native_control_poll(win, 600u, &v) & BK_NCTL_POLL_CHANGED) sliderValue = v;
    BkNativeControl c = {0};
    c.control_id = 600u; c.kind = BK_NCTL_KIND_SLIDER; c.flags = BK_NCTL_LIGHT_MODE | BK_NCTL_CONTINUOUS;
    if (observeSlider) c.flags |= BK_NCTL_EVENT_DRIVEN;
    c.x = c.clip_x = 40.0f; c.y = c.clip_y = 200.0f; c.w = c.clip_w = 240.0f; c.h = c.clip_h = 32.0f; c.z_index = 45;
    c.value = sliderValue; c.max_val = 1.0;
    bk_native_controls_sync(win, &c, 1u, NULL, 0, (const uint8_t *)"", 0u);
    uint32_t fl = 0u, len = bk_native_text_poll(win, 601u, &fl, NULL, 0u);
    if (fl & 2u) returns++;
    if (len > 0u && len < sizeof typed) typed[bk_native_text_poll(win, 601u, &fl, (uint8_t *)typed, sizeof typed)] = 0;
    BkNativeTextField t = {0};
    t.field_id = 601u; t.flags = BK_NTF_LIGHT_MODE; t.font_size_pt = 17.0f; t.z_index = 45;
    t.x = t.clip_x = 40.0f; t.y = t.clip_y = 260.0f; t.w = t.clip_w = 240.0f; t.h = t.clip_h = 32.0f; t.text_a = 1.0f;
    bk_native_text_sync(win, &t, 1u, NULL, 0, (const uint8_t *)"", 0u);
}
static UISlider *slider(void) { return find(bk_slot_get(win)->canvas, UISlider.class); }
static UITextField *textField(void) { return find(bk_slot_get(win)->canvas, NSClassFromString(@"BKIOSHostedTextField")); }
static void formOn(void) { page = formPage; bk_request_frame(win, 1u); }
static void slide(void) { slider().value = 0.75f; [slider() sendActionsForControlEvents:UIControlEventValueChanged]; }
static void type(void) { textField().text = @"abc"; [textField() sendActionsForControlEvents:UIControlEventEditingChanged]; }
static void pressReturn(void) { UITextField *t = textField(); [t.delegate textFieldShouldReturn:t]; }
static BOOL sliderShown(void) { return sliderInLine == 0.75; }
static BOOL typedShown(void) { return strcmp(typedInLine, "abc") == 0; }
static BOOL returnShown(void) { return returnsInLine == 1u; }
static void pageOff(void) {
    page = NULL;
    bk_native_controls_sync(win, NULL, 0u, NULL, 0, NULL, 0u);
    bk_native_text_sync(win, NULL, 0u, NULL, 0, NULL, 0u);
    bk_native_scroll_sync(win, NULL, 0u, NULL, 0);
}

static void touch(UITouchPhase phase, CGPoint p) {
    UIView *canvas = bk_slot_get(win)->canvas;
    finger(canvas.window, phase, [canvas convertPoint:p toView:nil]);
}
/// From one point of the canvas to another in 0.2 s, after `held` seconds of rest.
static void drag(CGPoint from, CGPoint to, double held) {
    touch(UITouchPhaseBegan, from);
    for (int i = 1; i <= 20; i++) after(held + 0.01 * i, ^{
        touch(UITouchPhaseMoved, CGPointMake(from.x + (to.x - from.x) * i / 20, from.y + (to.y - from.y) * i / 20));
    });
    after(held + 0.22, ^{ touch(UITouchPhaseEnded, to); });
}

// The same slider in a scroll view, with a bar of the app over its left end.
static BOOL barShown;
static void scrollRegion(double height) {
    BkNativeScrollRegion r = {0};
    r.scroll_id = 610u; r.flags = BK_NSV_BOUNCE_Y | BK_NSV_LIGHT_MODE; r.z_index = 55; r.nav_level = -1;
    CGSize size = bk_slot_get(win)->canvas.bounds.size;
    r.w = (float)size.width; r.h = (float)size.height; r.content_w = size.width; r.content_h = height;
    r.occ_count = barShown ? 1u : 0u;
    BkTextOccluder bar = { 0.0f, 190.0f, 100.0f, 60.0f, 0.0f };
    bk_native_scroll_sync(win, &r, 1u, &bar, 1u);
}
static void scrollPage(void) { scrollRegion(3000.0); formPage(); }
static UIScrollView *scroller(void) { return find(bk_slot_get(win)->canvas, NSClassFromString(@"BKIOSHostedScrollView")); }
static void scrollPageOn(void) {
    bk_tiled_scroll_set_enabled(1u);
    observeSlider = YES;
    page = scrollPage;
    draw();
    after(1.2, ^{ bk_tiled_scroll_set_enabled(0u); });
}
static BOOL told(void) {
    fflush(stderr);
    NSString *said = errors ? [NSString stringWithContentsOfFile:errors encoding:NSUTF8StringEncoding error:NULL] : @"";
    return !errors || [said componentsSeparatedByString:@"BKTiledScroll has no effect"].count == 2;
}
static CGPoint thumb(void) {
    UISlider *s = slider();
    CGRect track = [s trackRectForBounds:s.bounds], r = [s thumbRectForBounds:s.bounds trackRect:track value:s.value];
    return [bk_slot_get(win)->canvas convertPoint:CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)) fromView:s];
}
static void dragSlider(void) { presses = 0u; drag(thumb(), CGPointMake(thumb().x - 100.0, thumb().y), 0.0); }
static BOOL sliderDragged(void) { return sawPreview && sawDone && sliderInLine > 0.2 && sliderInLine < 0.6 && presses == 0u && scroller().contentOffset.y == 0.0; }
static void dragTrack(void) { observeSlider = NO; presses = 0u; CGPoint p = thumb(); p.x += 60.0; drag(p, CGPointMake(p.x + 60.0, p.y), 0.0); }
// On the track: what starts on the knob is the slider's own in any scroll view of UIKit.
static void flickFromSlider(void) { CGPoint p = thumb(); p.x += 100.0; drag(p, CGPointMake(p.x, p.y - 100.0), 0.0); }
static BOOL trackIgnored(void) { return presses == 0u && fabs(slider().value - sliderInLine) < 0.001; }
static BOOL scrolled(void) { return scroller().contentOffset.y > 60.0 && sliderInLine < 0.6; }
static void barOn(void) { barShown = YES; scroller().contentOffset = CGPointZero; bk_request_frame(win, 1u); }
static BOOL barWins(void) {
    UIView *c = bk_slot_get(win)->canvas;
    return ![[c hitTest:CGPointMake(60.0, 216.0) withEvent:nil] isDescendantOfView:slider()] &&
        [[c hitTest:CGPointMake(200.0, 216.0) withEvent:nil] isDescendantOfView:slider()];
}

// A row that a finger swipes open.
static float rowTop = 300.0f;
static void syncSwipeRow(float y, float height, float clipWidth, float clipHeight) {
    BkNativeSwipeAction a = {0};
    a.action_id = 631u; a.title_len = 4u; a.id_str_len = 4u;
    BkNativeSwipeRow row = {0};
    row.row_id = 630u; row.flags = BK_SWIPE_ROW_LIGHT_MODE; row.z_index = 50; row.action_count = 1u; row.id_str_off = 4u; row.id_str_len = 3u;
    row.x = 16.0f; row.y = y; row.w = 340.0f; row.h = height;
    row.clip_w = clipWidth; row.clip_h = clipHeight;
    bk_native_swipe_rows_sync(win, &row, 1u, &a, 1u, (const uint8_t *)"Donerow", 7u);
}
static void swipePage(void) {
    scrollRegion(3000.0);
    syncSwipeRow(rowTop, 52.0f, 2000.0f, 2000.0f);
}
static void stackedLists(void) {
    BkNativeScrollRegion r[2] = {0};
    for (int i = 0; i < 2; i++) {
        r[i].scroll_id = 610u + i; r[i].flags = BK_NSV_BOUNCE_Y | BK_NSV_LIGHT_MODE;
        r[i].z_index = 55 + i; r[i].nav_level = -1;
        r[i].y = 208.0f * i; r[i].w = 380.0f; r[i].h = 200.0f;
        r[i].content_w = 380.0; r[i].content_h = 3000.0;
    }
    bk_native_scroll_sync(win, r, 2u, NULL, 0u);
}
static BOOL swipeRowOwners(void) {
    UIView *canvas = bk_slot_get(win)->canvas;
    BOOL ok = YES;
    // The full row's center is in the upper list, the gap, then the lower list.
    for (int h = 32; h <= 64; h += 16) {
        syncSwipeRow(180.0f, h, 380.0f, 200.0f);
        NSDictionary<NSNumber *, NSArray *> *rows = [canvas valueForKey:@"swipeRowsByScroll"];
        NSUInteger upper = rows[@610].count, lower = rows[@611].count;
        fprintf(out, "clipped row h=%d upper=%lu lower=%lu\n", h, (unsigned long)upper, (unsigned long)lower);
        if (upper != 1 || lower != 0) ok = NO;
    }
    // An unclipped row just below the lower list must be ready to slide up on delete.
    syncSwipeRow(420.0f, 48.0f, 0.0f, 0.0f);
    NSDictionary<NSNumber *, NSArray *> *rows = [canvas valueForKey:@"swipeRowsByScroll"];
    return ok && rows[@610].count == 0 && rows[@611].count == 1;
}
static void swipeOn(void) { page = swipePage; draw(); }
static void swipeRow(void) { drag(CGPointMake(300.0, 326.0), CGPointMake(200.0, 326.0), 0.0); }
static BOOL rowOpen(void) { return bk_native_swipe_is_held(win, 630u) != 0u; }
static BOOL rowClosed(void) { return !rowOpen(); }
static void pushDown(void) { rowTop += 52.0f; draw(); }
static BOOL rowShut(void) {
    UICollectionViewListCell *cell = find(bk_slot_get(win)->canvas, UICollectionViewListCell.class);
    return rowClosed() && !cell.configurationState.isSwiped;
}
static void closeRow(void) { drag(CGPointMake(120.0, 326.0), CGPointMake(260.0, 326.0), 0.0); }

// A list of a phone that is turned: the screen gets lower, and so does the page, whose rows are wider now.
static BOOL lying;
static void turnPage(void) {
    BkNativeScrollRegion r = {0};
    r.scroll_id = 640u; r.flags = BK_NSV_BOUNCE_Y | BK_NSV_LIGHT_MODE; r.z_index = 55; r.nav_level = -1;
    r.w = lying ? 800.0f : 380.0f; r.h = lying ? 380.0f : 800.0f; r.content_w = r.w; r.content_h = lying ? 800.0 : 1010.0;
    bk_native_scroll_sync(win, &r, 1u, NULL, 0u);
}
static void turnOn(void) { page = turnPage; draw(); after(0.2, ^{ scroller().contentOffset = CGPointMake(0.0, 200.0); }); }
static void turn(void) { lying = !lying; draw(); }
static BOOL keptPlace(void) { return scroller().contentOffset.y == 200.0 && scroller().contentSize.height == (lying ? 800.0 : 1010.0); }

// The app in the background, as with the phone locked.
static BOOL plays = YES, toldInTime;
static uint32_t asked, given;
static id (*bundleValue)(id, SEL, NSString *);
static id valueOfBundle(id b, SEL s, NSString *k) {
    return [k isEqualToString:@"UIBackgroundModes"] ? (plays ? @[ @"audio" ] : nil) : bundleValue(b, s, k);
}
static id (*nextDrawable)(id, SEL);
static id countDrawable(id l, SEL s) { drawn++; return nextDrawable(l, s); }
static UIBackgroundTaskIdentifier ourTime;
static UIBackgroundTaskIdentifier (*askTime)(id, SEL, NSString *, id);
static UIBackgroundTaskIdentifier countAsk(id a, SEL s, NSString *n, id e) {
    UIBackgroundTaskIdentifier t = askTime(a, s, n, e);
    if ([n hasPrefix:@"BloodKit"]) { asked++; ourTime = t; }  // UIKit asks for time of its own
    return t;
}
static void (*giveTime)(id, SEL, UIBackgroundTaskIdentifier);
static void countGive(id a, SEL s, UIBackgroundTaskIdentifier t) { given += t == ourTime; giveTime(a, s, t); }
static IMP instead(Class c, SEL s, IMP by) { return method_setImplementation(class_getInstanceMethod(c, s), by); }
static void note(NSNotificationName n) { [NSNotificationCenter.defaultCenter postNotificationName:n object:UIApplication.sharedApplication]; }
static void leave(void) {
    if (!nextDrawable) {
        bundleValue = (void *)instead(NSBundle.class, @selector(objectForInfoDictionaryKey:), (IMP)valueOfBundle);
        nextDrawable = (void *)instead(CAMetalLayer.class, @selector(nextDrawable), (IMP)countDrawable);
        askTime = (void *)instead(UIApplication.class, @selector(beginBackgroundTaskWithName:expirationHandler:), (IMP)countAsk);
        giveTime = (void *)instead(UIApplication.class, @selector(endBackgroundTask:), (IMP)countGive);
    }
    ticks = drawn = asked = given = backgrounds = foregrounds = 0u;
    note(UIApplicationWillResignActiveNotification);
    note(UIApplicationDidEnterBackgroundNotification);
    toldInTime = backgrounds == 1u && ticks == 1u; // iOS may suspend the app from here on
}
static BOOL toldOnce(void) { return toldInTime && backgrounds == 1u && foregrounds == 0u && drawn == 0u && asked == 0u; }
/// A white picture that the app loads. Its smaller sizes are made on the GPU.
static id<MTLTexture> picture;
static uint8_t smallestSize(void) {
    uint8_t px[4] = {0};
    [picture getBytes:px bytesPerRow:4 fromRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:picture.mipmapLevelCount - 1];
    return px[0];
}
static void loadPicture(void) {
    UIImage *white = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(64.0, 64.0)] imageWithActions:^(UIGraphicsImageRendererContext *c) {
        [UIColor.whiteColor setFill];
        [c fillRect:CGRectMake(0.0, 0.0, 64.0, 64.0)];
    }];
    NSString *file = [NSTemporaryDirectory() stringByAppendingPathComponent:@"bk-white.png"];
    [UIImagePNGRepresentation(white) writeToFile:file atomically:YES];
    bk_metal_texture_load_file_async(bk_slot_get(win)->metal, file, 64u, ^(id<MTLTexture> t, uint32_t w, uint32_t h, uint32_t rgb) {
        (void)w; (void)h; (void)rgb;
        picture = t;
        [NSFileManager.defaultManager removeItemAtPath:file error:NULL];
    });
}
static void songEnds(void) { inTick = ^{ loadPicture(); }; bk_app_wake(); }
static void lockScreenButton(void) { commands = 0u; bk_host_push_media_event(win, BK_MEDIA_EV_NEXT, 0.0f); }
static BOOL ranUnseen(void) { return drawn == 0u && asked == 1u && given == 0u && picture && smallestSize() == 0u; }
static BOOL commandCame(void) { return commands == 1u && ranUnseen(); }
static BOOL timeGivenBack(void) { return asked == 1u && given == 1u && drawn == 0u; }
static void songEndsInSilentApp(void) { plays = NO; bk_app_wake(); }
static BOOL silentStays(void) { return drawn == 0u && asked == 1u; }
/// A worker's messages reach that app too. It draws although it should not, and nothing of it may reach the GPU.
static void newsInSilentApp(void) {
    inTick = ^{
        BkFrameHeader f = {0};
        f.width_pt = 380.0f; f.height_pt = 800.0f; f.backing_scale = 2.0f; f.is_light_mode = 1.0f; f.era_progress = 5.0f; f.era_timeline = 1.0f;
        bk_present_frame(win, &f, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    };
    bk_app_wake_window(win);
}
static BOOL newsRead(void) { BkEvent e; return drawn == 0u && inTick == nil && bk_poll_events(win, &e, 1u, 0u) == 0u; }
static void comeBack(void) { note(UIApplicationWillEnterForegroundNotification); note(UIApplicationDidBecomeActiveNotification); }
static BOOL drawnAgain(void) { return drawn > 0u && smallestSize() == 255u && backgrounds == 1u && foregrounds == 1u; }

// More events than one tick reads wait in front of the change.
static void queue65(void) {
    onePoll = YES;
    queuedRead = queuedBad = 0u;
    readBeforeChange = drawnBeforeChange = UINT32_MAX;
    for (uint32_t i = 0; i < 65u; i++) bk_slot_push_event(bk_slot_get(win), (BkEvent){.kind = BK_EV_NET_DONE, .a = i});
}
static BOOL inOrder(void) { return queuedRead == 65u && queuedBad == 0u && readBeforeChange == 65u && drawnBeforeChange == 0u; }
static void leaveBehind65(void) {
    queue65();
    leave();
    toldInTime = backgrounds == 1u && ticks == 2u && inOrder() && drawn == 0u && asked == 0u;
}
static void leaveBehind65WithSound(void) { plays = YES; leaveBehind65(); }
static void leaveBehind65InSilence(void) { plays = NO; leaveBehind65(); }
static void comeBackBehind65(void) {
    queue65();
    foregrounds = 0u;
    note(UIApplicationWillEnterForegroundNotification);
    toldInTime = foregrounds == 1u && inOrder() && drawn > 0u; // read before the first frame, which is there now
    note(UIApplicationDidBecomeActiveNotification);
}
static BOOL backInOrder(void) { onePoll = NO; return toldInTime && backgrounds == 1u && foregrounds == 1u && asked == 0u; }

// A split view: a list of rows and the page of the row that was picked.
static uint32_t detailRow = 7u;
static double opensAt, opensBar; // the place of the detail page's list and the height of its bar in the first tick that drew it
static void drawColumn(uint32_t column, uint32_t level, uint32_t scroll) {
    BkSurfaceInfo s = {0};
    if (!bk_ios_split_page_info(win, column, level, &s) || !(s.flags & BK_SURFACE_VISIBLE)) return;
    bk_surface_bind(win, s.surface_id);
    BkNativeScrollRegion r = {0};
    r.scroll_id = scroll; r.flags = BK_NSV_BOUNCE_Y | BK_NSV_LIGHT_MODE; r.z_index = 55; r.nav_level = -1;
    r.top_edge_style = r.bottom_edge_style = BK_NSV_EDGE_AUTO; // the bars belong to this list, as in any app in Blood
    r.w = s.width_pt; r.h = s.height_pt; r.content_w = s.width_pt; r.content_h = 3000.0;
    bk_native_scroll_sync(win, &r, 1u, NULL, 0u);
    BkFrameHeader f = {0};
    f.width_pt = s.width_pt; f.height_pt = s.height_pt; f.backing_scale = s.backing_scale;
    f.is_light_mode = 1.0f; f.era_progress = 5.0f; f.era_timeline = 1.0f;
    bk_present_frame(win, &f, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    bk_surface_bind(win, 0u);
}
static id activeChild(Class cls) {
    UIViewController *root = bk_slot_get(win)->canvas.window.rootViewController;
    for (UIViewController *c in root.childViewControllers)
        if ([c isKindOfClass:UITabBarController.class]) root = ((UITabBarController *)c).selectedViewController;
    for (UIViewController *c in root.childViewControllers)
        if ([c isKindOfClass:cls]) return c;
    return nil;
}
static UISplitViewController *split(void) { return activeChild(UISplitViewController.class); }
static UINavigationController *stack(void) { return activeChild(UINavigationController.class); }
static UINavigationController *column(UISplitViewControllerColumn c) { return (UINavigationController *)[split() viewControllerForColumn:c]; }
static UINavigationController *detail(void) { return column(UISplitViewControllerColumnSecondary); }
static UIScrollView *listOf(UIViewController *c) { return find(c.viewIfLoaded, NSClassFromString(@"BKIOSHostedScrollView")); }
static UIScrollView *detailList(void) { return listOf(detail().topViewController); }
/// The bar over the detail page: the list's own in a narrow window, where the detail page is pushed on the list.
static double detailBar(void) {
    UINavigationController *n = split().isCollapsed ? column(UISplitViewControllerColumnPrimary) : detail();
    return n.navigationBar.bounds.size.height;
}
static double detailAt(void) { UIScrollView *v = detailList(); return v ? v.contentOffset.y + v.adjustedContentInset.top : -1.0; }
static void splitPage(void) {
    BkIOSSplitConfig cfg = {0};
    cfg.flags = BK_ISPLIT_ENABLED | BK_ISPLIT_LIGHT_MODE | BK_ISPLIT_PRIMARY_PREF_LARGE | BK_ISPLIT_SECONDARY_PREF_LARGE |
         (detailShown ? BK_ISPLIT_SHOW_SECONDARY : 0u);
    cfg.secondary_page = detailRow;
    BkHostedNavLevel list = {0}, row = {0};
    list.title_len = 5u;
    row.title_off = 5u; row.title_len = 6u; row.large_title_mode = BK_HNAV_LARGE_ALWAYS;
    BkHostedNavLevel rows[] = {row, row, row};
    uint32_t depth = tab == 0 ? detailDepth : 0;
    bk_ios_split_sync(win, &cfg, &list, 1u, rows, depth + 1, NULL, 0u, NULL, 0u, (const uint8_t *)"BeansDetail", 11u);
    drawColumn(BK_ISPLIT_COL_PRIMARY, 0u, 620u);
    for (uint32_t i = 0; i <= depth; i++) drawColumn(BK_ISPLIT_COL_SECONDARY, i, 621u + i);
    if (opensAt < -1000.0 && detailList()) { opensAt = detailAt(); opensBar = detail().navigationBar.bounds.size.height; }
}
// AppKit puts the line under the title bar nowhere (NaN) for a split view that has one column, and Core Animation throws.
static void (*place)(CALayer *, SEL, CGRect);
static void placeSomewhere(CALayer *l, SEL s, CGRect r) { if (!isnan(r.origin.x) && !isnan(r.size.width)) place(l, s, r); }
static void narrow(BOOL yes) {
    if (!place) place = (void (*)(CALayer *, SEL, CGRect))method_setImplementation(
        class_getInstanceMethod(CALayer.class, @selector(setFrame:)), (IMP)placeSomewhere);
    UIWindow *w = bk_slot_get(win)->canvas.window;
    UIWindowScene *sc = w.windowScene;
    // The width alone does not make a Mac window compact.
    w.rootViewController.traitOverrides.horizontalSizeClass = yes ? UIUserInterfaceSizeClassCompact : UIUserInterfaceSizeClassRegular;
    CGRect f = sc.effectiveGeometry.systemFrame;
    // Resizing during the trait change can give AppKit a NaN toolbar frame.
    f.size = CGSizeMake(1080.0, 820.0);
    [sc requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesMac alloc] initWithSystemFrame:f] errorHandler:nil];
}
static void makeNarrow(void) { narrow(YES); }
static void splitOn(void) { page = splitPage; draw(); }
static void showDetail(void) { detailShown = YES; opensAt = -2000.0; draw(); }
static void scrollDetail(void) { detailList().contentOffset = CGPointMake(0.0, 600.0); }
static void goBack(void) { [column(UISplitViewControllerColumnPrimary) popViewControllerAnimated:YES]; }
static void backAndPick(void) { goBack(); after(0.12, ^{ detailRow++; showDetail(); }); }
static void hideDetail(void) { detailShown = NO; draw(); }
static void unfold(void) { detailShown = YES; narrow(NO); draw(); }
static void pickAnother(void) { detailRow++; opensAt = -2000.0; draw(); }
static void scrollList(void) { listOf(column(UISplitViewControllerColumnPrimary).viewControllers.firstObject).contentOffset = CGPointMake(0.0, 600.0); }
static void leaveDetail(void) { detailShown = NO; draw(); }
static void fold(void) { narrow(YES); draw(); }
static BOOL listShown(void) { return split().isCollapsed && !detail().view.window; }
static BOOL atTop(void) {
    return detail().view.window && fabs(detailAt()) < 1.0 && fabs(opensAt) < 1.0 && detailBar() > 80.0;
}
static BOOL openAtTop(void) { return detailShown && detail().view.window && fabs(detailAt()) < 1.0 && detailBar() > 80.0; }
static BOOL scrolledDetail(void) {
    return detail().view.window && detailAt() > 500.0 && detailBar() < 80.0;
}
static BOOL atTopAtOnce(void) { return atTop() && opensBar > 80.0; }
static BOOL stillScrolled(void) { return detailShown && !split().isCollapsed && scrolledDetail(); }

// A delayed navigation callback belongs to the tab that went away.
static __weak UINavigationController *firstList;
static const uint8_t phoneTitles[] = "OneTwoThreeFour";
static const BkHostedNavLevel phoneLevels[] = {
    {.title_len = 3}, {.title_off = 3, .title_len = 3}, {.title_off = 6, .title_len = 5}, {.title_off = 11, .title_len = 4}
};
static void tabPage(void) {
    BkHostedBarsConfig cfg = {0};
    cfg.tab_flags = BK_HTAB_ENABLED | BK_HTAB_LIGHT_MODE;
    cfg.selected_tab = tab;
    BkHostedTabItem tabs[2] = {{.title_len = 3, .owner_token = 701},
                               {.tab_index = 1, .title_off = 3, .title_len = 3, .owner_token = 702}};
    if (ordinaryNav) cfg.nav_flags = BK_HNAV_ENABLED | BK_HNAV_LIGHT_MODE | BK_HNAV_MULTI_SURFACE;
    bk_hosted_bars_sync(win, &cfg, phoneLevels, ordinaryNav ? (detailShown ? 2u : phoneDepth + 1u) : 0u,
                        NULL, 0, NULL, 0, tabs, 2, phoneTitles, sizeof(phoneTitles) - 1);
    if (ordinaryNav) {
        BkIOSSplitConfig none = {0};
        bk_ios_split_sync(win, &none, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    } else splitPage();
}
static void showTabs(void) {
    BkIOSSplitConfig none = {0};
    bk_ios_split_sync(win, &none, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    page = tabPage;
    showDetail();
}
static void switchTabs(void) {
    originalStack = ordinaryNav ? (UIViewController *)stack() : split();
    returnSlot = originalStack.parentViewController;
    firstList = ordinaryNav ? stack() : column(UISplitViewControllerColumnPrimary);
    pops = 0;
    tab = 1;
    draw();
}
static void popInFirstTab(void) {
    if (![firstList popViewControllerAnimated:NO]) failures++;
    [firstList.delegate navigationController:firstList didShowViewController:firstList.topViewController animated:NO];
}
static BOOL noPop(void) {
    return pops == 0 && detailShown && detail().view.window && column(UISplitViewControllerColumnPrimary) != firstList;
}
static void returnToFirstTab(void) { tab = 0; draw(); }
static void returnInOtherLayout(void) {
    replacing = YES;
    ordinaryNav = !ordinaryNav;
    returnToFirstTab();
}
static BOOL stackDetail(void) { return stack().viewControllers.count == 2 && detailShown; }
static BOOL otherStack(void) { return !pops && stackDetail() && stack() != firstList; }
static BOOL deliveredOnce(void) {
    return !replacing && !tab && pops == 1 && !detailShown &&
        (ordinaryNav ? stack().viewControllers.count == 1 : listShown());
}
static BOOL otherTabWide(void) { return noPop() && !split().isCollapsed; }
static BOOL otherTabNarrow(void) { return noPop() && split().isCollapsed; }
static BOOL firstTab(void) { return firstList && column(UISplitViewControllerColumnPrimary) == firstList; }
static BOOL onePopWide(void) { return firstTab() && !split().isCollapsed && pops == 1 && !detailShown; }
static BOOL onePop(void) { return firstTab() && listShown() && pops == 1 && !detailShown; }
static BOOL keptDetailWide(void) { return firstTab() && !split().isCollapsed && !pops && detailShown && detail().view.window; }
static BOOL keptDetailNarrow(void) { return firstTab() && split().isCollapsed && !pops && detailShown && detail().view.window; }

static void pushDetails(void) { pops = 0; detailDepth = 2; draw(); }
static BOOL threeDetails(void) { return keptDetailNarrow() && detail().viewControllers.count == 3; }
static BOOL threePops(void) { return firstTab() && listShown() && pops == 3 && !detailDepth && !detailShown; }

// Observe the first main-queue turn after the host applies its after-frame replacement (#38).
// Waiting for the step to settle would hide an animated replacement that briefly reports fewer pages.
static NSArray<UIViewController *> *installedPages;
static BOOL replacingPages;
static void reopenDetail(void) { pops = 0; showDetail(); }
static void observeReplacement(UINavigationController *nav) {
    UIViewController *root = nav.viewControllers.firstObject;
    installedPages = nil;
    bk_reduce_motion_set_override(0);  // Reduce Motion on this Mac would hide an animated replacement
    inTick = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            installedPages = nav.viewControllers;
            replacingPages = nav.transitionCoordinator != nil;
            bk_reduce_motion_set_override(-1);
            if (!root || installedPages.firstObject != root) failures++;
        });
    };
}
static void openThreeWide(void) {
    observeReplacement(detail());
    pushDetails();
}
static BOOL threeWide(void) { return !replacingPages && keptDetailWide() && detailDepth == 2 && installedPages.count == 3; }
static BOOL keptThree(void) { return threeDetails() && detailDepth == 2 && [detail().viewControllers isEqual:installedPages]; }
static void backInDetail(void) { if (![detail() popViewControllerAnimated:YES]) failures++; }
static BOOL backToSecond(void) {
    return installedPages.count == 3 && pops == 1 && detailDepth == 1 && detailShown && detail().viewControllers.count == 2 &&
           detail().visibleViewController == installedPages[1];
}
static BOOL backToFirst(void) {
    BOOL ok = pops == 2 && !detailDepth && detailShown && detail().viewControllers.count == 1 &&
              detail().visibleViewController == installedPages.firstObject;
    installedPages = nil;
    return ok;
}

static void openThreePhone(void) {
    observeReplacement(stack());
    pops = 0;
    phoneDepth = 3;
    draw();
}
static BOOL phoneAtDepth(unsigned depth) {
    UINavigationController *nav = stack();
    return !split() && nav.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassCompact &&
           installedPages.count == 4 && phoneDepth == depth && pops == 3 - depth &&
           nav.viewControllers.count == depth + 1 && nav.visibleViewController == installedPages[depth];
}
static BOOL threePhone(void) { return !replacingPages && phoneAtDepth(3); }
static void backOnPhone(void) { if (![stack() popViewControllerAnimated:YES]) failures++; }
static BOOL phoneSecond(void) { return phoneAtDepth(2); }
static BOOL phoneFirst(void) { return phoneAtDepth(1); }
static BOOL phoneRoot(void) {
    BOOL ok = phoneAtDepth(0);
    installedPages = nil;
    return ok;
}

// A real tabs-only layout must release its page controllers. A tab that becomes a split must keep them until then.
static void useStacks(void) { ordinaryNav = YES; showDetail(); }
static void plainTabPage(void) {
    BkHostedBarsConfig cfg = {.tab_flags = BK_HTAB_ENABLED | BK_HTAB_LIGHT_MODE | BK_HTAB_HAS_ACCESSORY,
                               .acc_title_len = 3, .acc_sym1_off = 6, .acc_sym1_len = 9, .acc_btn1_id = 10,
                               .acc_sym2_off = 15, .acc_sym2_len = 12, .acc_btn2_id = 11};
    BkHostedTabItem tabs[2] = {{.title_len = 3, .owner_token = 701},
                               {.tab_index = 1, .title_off = 3, .title_len = 3, .owner_token = 702}};
    const uint8_t names[] = "OneTwo" "play.fill" "forward.fill";
    bk_hosted_bars_sync(win, &cfg, NULL, 0, NULL, 0, NULL, 0, tabs, 2, names, sizeof(names) - 1);
}
static void onlyTabs(void) { page = plainTabPage; draw(); }
static BOOL noStacks(void) {
    UIViewController *root = bk_slot_get(win)->canvas.window.rootViewController;
    for (UIViewController *c in root.childViewControllers) {
        if (![c isKindOfClass:UITabBarController.class]) continue;
        id manager = ((UITabBarController *)c).delegate;
        NSArray *slots = [manager valueForKey:@"tabSlotVCs"];
        for (UIViewController *slot in slots) {
            if ([slot valueForKey:@"bkTabNavController"] || slot.childViewControllers.count) return NO;
        }
        return slots.count == 2;
    }
    return NO;
}

// Sending the button action directly skips the bar's tap recognizer.
static void tapBarPart(NSString *part) {
    barTaps = 0;
    UIWindow *w = bk_slot_get(win)->canvas.window;
    UIView *bar = find(w, NSClassFromString(@"BKIOSAccessoryContentView"));
    UIView *v = [bar valueForKey:part];
    if (!v.window || CGRectIsEmpty(v.bounds)) return;
    CGPoint p = [v convertPoint:CGPointMake(CGRectGetMidX(v.bounds), CGRectGetMidY(v.bounds)) toView:w];
    finger(w, UITouchPhaseBegan, p);
    after(0.06, ^{ finger(w, UITouchPhaseEnded, p); });
}
static void tapPlay(void) { tapBarPart(@"btn1"); }
static void tapNext(void) {
    // The inline bar on Catalyst has room for just the first button.
    UIView *bar = find(bk_slot_get(win)->canvas.window, NSClassFromString(@"BKIOSAccessoryContentView"));
    bar.traitOverrides.tabAccessoryEnvironment = UITabAccessoryEnvironmentRegular;
    after(0.1, ^{ tapBarPart(@"btn2"); });
}
static void tapTitle(void) { tapBarPart(@"titleLabel"); }
static BOOL onlyPlay(void) { return barTaps == 1 && lastBarAction == 10; }
static BOOL onlyNext(void) { return barTaps == 1 && lastBarAction == 11; }
static BOOL onlyBody(void) { return barTaps == 1 && lastBarAction == 0; }

// A caller driving a single-canvas pop can withdraw navigation before it sends finish or cancel.
static BOOL dragging;
static __weak id barManager;
static void singlePage(void) {
    BkHostedBarsConfig cfg = {.nav_flags = BK_HNAV_ENABLED | BK_HNAV_LIGHT_MODE};
    if (dragging) { cfg.nav_flags |= BK_HNAV_INTERACTIVE_POP; cfg.swipe_back_progress = 0.4f; }
    bk_hosted_bars_sync(win, &cfg, phoneLevels, phoneDepth + 1u, NULL, 0, NULL, 0, NULL, 0,
                        phoneTitles, sizeof(phoneTitles) - 1);
}
static void singleRoot(void) { pops = phoneDepth = 0; page = singlePage; draw(); }
static BOOL atSingleRoot(void) { return !pops && stack().viewControllers.count == 1; }
static void useSinglePage(void) { pops = 0; installedPages = nil; phoneDepth = 1; draw(); }
static BOOL nativeStack(void) {
    return stackDetail() && stack().interactivePopGestureRecognizer.enabled &&
        ![stack().delegate respondsToSelector:@selector(navigationController:animationControllerForOperation:fromViewController:toViewController:)];
}
static void holdFinger(void) { touch(UITouchPhaseBegan, CGPointMake(150, 250)); }
static BOOL fingerDown(void) { return [[bk_slot_get(win)->canvas valueForKey:@"touchCount"] intValue] == 1; }
static void resetDrawables(void) { drawn = 0; }
static BOOL fingerStayedIdle(void) {
    BOOL idle = !drawn && fingerDown();
    touch(UITouchPhaseEnded, CGPointMake(150, 250));
    return idle;
}
static BOOL interactive;
static void swipeBack(BOOL cancel) {
    // The canvas moves with the finger, so measure the path in fixed window coordinates.
    UIView *canvas = bk_slot_get(win)->canvas;
    UIWindow *window = canvas.window;
    CGPoint start = [canvas convertPoint:CGPointMake(1, 300) toView:nil];
    interactive = NO;
    finger(window, UITouchPhaseBegan, start);
    for (int i = 1; i <= 30; i++) after(0.01 * i, ^{
        CGFloat dx = cancel ? 8 * (i <= 15 ? i : 30 - i) : (window.bounds.size.width - 10) * i / 30;
        finger(window, UITouchPhaseMoved, CGPointMake(start.x + dx, start.y));
        interactive |= stack().transitionCoordinator.isInteractive;
    });
    after(0.32, ^{
        finger(window, UITouchPhaseEnded, CGPointMake(cancel ? start.x : window.bounds.size.width - 9, start.y));
    });
}
static void reverseSwipe(void) { swipeBack(YES); }
static void finishSwipe(void) { swipeBack(NO); }
static BOOL swipeCancelled(void) { return interactive && !pops && nativeStack(); }
static BOOL swipeFinished(void) { return interactive && pops == 1 && !phoneDepth && stack().viewControllers.count == 1; }
static void beginPop(void) { barManager = stack().delegate; dragging = YES; draw(); }
static BOOL draggingBack(void) {
    return [[barManager valueForKey:@"interactivePopActive"] boolValue] && [barManager valueForKey:@"interactivePop"] && !pops;
}
static void noBarsPage(void) {
    BkHostedBarsConfig cfg = {0};
    bk_hosted_bars_sync(win, &cfg, NULL, 0, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}
static void stopHosting(void) { page = noBarsPage; draw(); }
static BOOL unhosted(void) {
    return !stack() && !pops && ![[barManager valueForKey:@"interactivePopActive"] boolValue] &&
        ![barManager valueForKey:@"interactivePop"];
}

// Ask the real controller under both idioms, restoring Catalyst's before returning to the run loop.
static UIUserInterfaceIdiom phone(id device, SEL cmd) { return UIUserInterfaceIdiomPhone; }
static UIUserInterfaceIdiom pad(id device, SEL cmd) { return UIUserInterfaceIdiomPad; }
static BOOL orientations(void) {
    UIViewController *root = bk_slot_get(win)->canvas.window.rootViewController;
    Class device = UIDevice.currentDevice.class;
    SEL idiom = @selector(userInterfaceIdiom);
    IMP original = instead(device, idiom, (IMP)phone);
    UIInterfaceOrientationMask phoneMask = root.supportedInterfaceOrientations;
    instead(device, idiom, (IMP)pad);
    UIInterfaceOrientationMask padMask = root.supportedInterfaceOrientations;
    instead(device, idiom, original);
    return phoneMask == UIInterfaceOrientationMaskAllButUpsideDown && padMask == UIInterfaceOrientationMaskAll;
}

static UIView *noticeView(void) {
    // A page sheet has a window of its own here.
    UIWindow *w = bk_slot_get(win)->window;
    for (UIViewController *vc = w.rootViewController.presentedViewController; vc; vc = vc.presentedViewController) {
        UIView *v = find(vc.viewIfLoaded, NSClassFromString(@"BKNotice"));
        if (v) return v;
    }
    return find(w, NSClassFromString(@"BKNotice"));
}
static void showNotice(uint32_t rid) {
    if (!bk_notice_show(win, rid, (const uint8_t *)"Removed", 7, (const uint8_t *)"Undo", 4)) failures++;
}
static void testNotice(void) {
    showNotice(901);
    showNotice(902);
    UIButton *button = find(noticeView(), UIButton.class);
    if (![button.currentTitle isEqual:@"Undo"]) failures++;
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
}
static BOOL noticeTapped(void) { return !noticeView() && noticeReplies == 2 && noticeActions == 1; }
static void expireNotice(void) { showNotice(903); }
static BOOL noticeExpired(void) { return !noticeView() && noticeReplies == 3 && noticeActions == 1; }

// Notices and sheets. VoiceOver skips the siblings of a modal view, and hidden parts.
static __weak UIView *lastNotice;
static BOOL noticeReachable(void) {
    UIView *notice = noticeView();
    UIButton *button = find(notice, UIButton.class);
    lastNotice = notice;
    if (!button.window || CGRectIsEmpty(button.bounds)) return NO;
    for (UIView *v = button; v; v = v.superview) {
        if (v.hidden || v.accessibilityElementsHidden) return NO;
        for (UIView *other in v.superview.subviews) if (other != v && other.accessibilityViewIsModal) return NO;
    }
    CGPoint mid = [button convertPoint:CGPointMake(CGRectGetMidX(button.bounds), CGRectGetMidY(button.bounds)) toView:nil];
    CGRect safe = UIEdgeInsetsInsetRect(notice.superview.bounds, notice.superview.safeAreaInsets);
    return [[button.window hitTest:mid withEvent:nil] isDescendantOfView:button] &&
        CGRectContainsRect(safe, notice.frame) && CGRectGetMaxY(notice.frame) <= CGRectGetMaxY(safe) - 15.0 &&
        notice.layer.borderWidth == 1.0 && notice.layer.shadowOpacity > 0.0f;
}
static BOOL noticeOnTopPage(void) {
    UIViewController *top = bk_slot_get(win)->window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    return top.presentingViewController && top.view.accessibilityViewIsModal && [noticeView() isDescendantOfView:top.view] && noticeReachable();
}
static BOOL noticeOnWindow(void) {
    UIWindow *w = bk_slot_get(win)->window;
    return !w.rootViewController.presentedViewController && noticeView().superview == w && noticeReachable();
}
static BOOL noticeOver(unsigned replies, unsigned actions) {
    return !noticeView() && noticeReplies == replies && noticeActions == actions;
}
static void noticeSheet(uint32_t sheet, uint32_t open, uint32_t flags) {
    BkHostedSheetConfig cfg = { .flags = flags, .dimming_alpha = -1.0f };
    BkSurfaceInfo info;
    bk_surface_sheet_sync(win, sheet, open, &cfg, &info);
}
static void openNoticeSheet(void) { noticeSheet(30u, 1u, BK_SHEET_DETENT_LARGE); }
static void openNoticeCover(void) { noticeSheet(31u, 1u, BK_SHEET_FULL_SCREEN); }
static void closeNoticeSheet(void) { noticeSheet(30u, 0u, 0u); }
static void closeNoticeCover(void) { noticeSheet(31u, 0u, 0u); }
static void noticeOverSheet(void) { openNoticeSheet(); after(1.0, ^{ showNotice(904); }); }
static void tapNotice(void) {
    UIView *button = find(noticeView(), UIButton.class);
    UIWindow *w = button.window;
    if (!w) return;
    CGPoint p = [button convertPoint:CGPointMake(CGRectGetMidX(button.bounds), CGRectGetMidY(button.bounds)) toView:nil];
    finger(w, UITouchPhaseBegan, p);
    after(0.06, ^{ finger(w, UITouchPhaseEnded, p); });
}
static BOOL sheetNoticeTapped(void) { return noticeOver(4, 2); }
static void closeUnderNotice(void) { showNotice(905); after(0.2, ^{ closeNoticeSheet(); }); }
static void coverOverNotice(void) { showNotice(906); openNoticeCover(); }
static BOOL coverNoticeExpired(void) { return !lastNotice && noticeOver(6, 2); }
// UIKit closes a pulled sheet itself, and the app hears of it afterwards.
static void pullUnderNotice(void) {
    openNoticeSheet();
    after(1.0, ^{
        showNotice(907);
        after(0.2, ^{ [bk_slot_get(win)->window.rootViewController dismissViewControllerAnimated:YES completion:nil]; });
        after(1.2, ^{ closeNoticeSheet(); });
    });
}
static BOOL pulledNoticeTapped(void) { return noticeOver(7, 3); }
static void coverOverBars(void) { showNotice(908); openNoticeCover(); after(1.2, ^{ closeNoticeCover(); }); }
static BOOL noticeAboveBars(void) {
    UIWindow *w = bk_slot_get(win)->window;
    UIView *bar = find(w, NSClassFromString(@"BKIOSAccessoryContentView"));
    UITabBarController *tabs = nil;
    for (UIViewController *c in w.rootViewController.childViewControllers)
        if ([c isKindOfClass:UITabBarController.class]) tabs = (UITabBarController *)c;
    if (!bar.window || !tabs || !noticeOnWindow()) return NO;
    CGRect f = noticeView().frame, b = [bar convertRect:bar.bounds toView:w];
    double limit = CGRectGetMaxY([tabs.view convertRect:tabs.contentLayoutGuide.layoutFrame toView:w]);
    fprintf(out, "notice %s, player bar %s, content ends at %.1f\n", NSStringFromCGRect(f).UTF8String, NSStringFromCGRect(b).UTF8String, limit);
    return !CGRectIntersectsRect(f, b) && CGRectGetMaxY(f) <= limit - 15.0;
}
static BOOL barNoticeExpired(void) { return !lastNotice && noticeOver(8, 3); }

// Text size. An override on the window changes it for a notice that is already there.
static void textSize(UIContentSizeCategory size) {
    UIWindow *w = bk_slot_get(win)->window;
    if (size) w.traitOverrides.preferredContentSizeCategory = size;
    else [w.traitOverrides removeTrait:UITraitPreferredContentSizeCategory.class];
}
// `cut` is an action with more lines than there is room for.
static BOOL noticeFitsCut(BOOL stacked, UIContentSizeCategory size, BOOL cut) {
    UIView *notice = noticeView();
    UIButton *button = find(notice, UIButton.class);
    UILabel *label = nil;
    for (UIView *v in notice.subviews) if ([v isKindOfClass:UILabel.class]) label = (UILabel *)v;
    if (!label || !noticeReachable()) return NO;
    UITraitCollection *traits = [UITraitCollection traitCollectionWithPreferredContentSizeCategory:size];
    double body = [UIFont preferredFontForTextStyle:UIFontTextStyleBody compatibleWithTraitCollection:traits].pointSize;
    CGRect l = label.frame, b = button.frame, t = button.titleLabel.frame;
    CGSize title = [button.titleLabel sizeThatFits:CGSizeMake(b.size.width, CGFLOAT_MAX)];
    fprintf(out, "notice %s, message %s, action %s, its title %s at %.1f pt of %.1f\n", NSStringFromCGRect(notice.frame).UTF8String,
            NSStringFromCGRect(l).UTF8String, NSStringFromCGRect(b).UTF8String, NSStringFromCGRect(t).UTF8String,
            button.titleLabel.font.pointSize, body);
    return fabs(button.titleLabel.font.pointSize - body) < 0.1 && fabs(label.font.pointSize - body) < 0.1 &&
        l.size.width > 0.0 && l.size.height >= label.font.lineHeight - 1.0 && !CGRectIntersectsRect(l, b) &&
        b.size.width >= 44.0 && b.size.height >= 44.0 && CGRectContainsRect(notice.bounds, l) && CGRectContainsRect(notice.bounds, b) &&
        CGRectContainsRect(CGRectInset(button.bounds, -1.0, -1.0), t) && t.size.height > 0.0 &&
        (cut ? t.size.height < title.height - 1.0 && button.titleLabel.lineBreakMode == NSLineBreakByTruncatingTail
             : t.size.height >= title.height - 1.0) &&
        (stacked ? CGRectGetMinY(b) >= CGRectGetMaxY(l) : CGRectGetMinX(b) >= CGRectGetMaxX(l) && fabs(CGRectGetMidY(l) - CGRectGetMidY(b)) < 1.0);
}
static BOOL noticeFits(BOOL stacked, UIContentSizeCategory size) { return noticeFitsCut(stacked, size, NO); }
static void standardNotice(void) { textSize(UIContentSizeCategoryLarge); showNotice(909); }
static BOOL noticeInRow(void) { return noticeFits(NO, UIContentSizeCategoryLarge) && noticeView().frame.size.height < 60.0; }
static void largestText(void) { textSize(UIContentSizeCategoryAccessibilityExtraExtraExtraLarge); }
// "Removed" stays on one line, as wide as it is.
static BOOL messageWhole(void) {
    UILabel *label = (UILabel *)noticeView().subviews.firstObject;
    return label.frame.size.height < 1.5 * label.font.lineHeight &&
        label.frame.size.width >= [label sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)].width - 1.0;
}
static BOOL noticeStacked(void) { return noticeFits(YES, UIContentSizeCategoryAccessibilityExtraExtraExtraLarge) && messageWhole(); }
static void standardText(void) { textSize(UIContentSizeCategoryLarge); }
static void largestTextAndTap(void) { largestText(); after(0.4, ^{ tapNotice(); }); }
static BOOL largeNoticeTapped(void) { return noticeOver(9, 4); }
static void longNotice(void) {
    NSString *text = [@"" stringByPaddingToLength:900 withString:@"The recording was removed. " startingAtIndex:0];
    const char *action = "Put the recording back in the list where it was before, together with its notes and its cover";
    if (!bk_notice_show(win, 910, (const uint8_t *)text.UTF8String, 900, (const uint8_t *)action, strlen(action))) failures++;
}
static BOOL longNoticeFits(void) {
    UIButton *button = find(noticeView(), UIButton.class);
    return noticeFits(YES, UIContentSizeCategoryAccessibilityExtraExtraExtraLarge) &&
        button.titleLabel.frame.size.height > 1.5 * button.titleLabel.font.lineHeight;
}
static BOOL longNoticeTapped(void) { textSize(nil); return noticeOver(10, 5); }

// A cover whose safe area is as large as a phone's. Zero is all there is.
static void coverRoom(CGFloat width, CGFloat height) {
    UIViewController *top = ((UINavigationController *)bk_slot_get(win)->window.rootViewController.presentedViewController).viewControllers.firstObject;
    top.additionalSafeAreaInsets = UIEdgeInsetsZero;
    [top.view layoutIfNeeded];
    CGSize all = UIEdgeInsetsInsetRect(top.view.bounds, top.view.safeAreaInsets).size;
    top.additionalSafeAreaInsets = UIEdgeInsetsMake(0.0, 0.0, height ? all.height - height : 0.0, width ? all.width - width : 0.0);
}
static void noticeWith(uint32_t rid, const char *action) {
    if (!bk_notice_show(win, rid, (const uint8_t *)"Removed", 7, (const uint8_t *)action, strlen(action))) failures++;
}
static void phoneCover(void) { openNoticeCover(); after(1.0, ^{ coverRoom(440.0, 0.0); }); }
static void longAction(void) { textSize(UIContentSizeCategoryLarge); noticeWith(911, "Restore the deleted recording now"); }
static BOOL longActionInRow(void) { return noticeInRow() && messageWhole(); }
// Text has the same size on a Mac whatever the setting, so the cover gets narrower as well.
static void largestStandardText(void) { textSize(UIContentSizeCategoryExtraExtraExtraLarge); coverRoom(402.0, 0.0); }
static BOOL longActionStacked(void) { return noticeFits(YES, UIContentSizeCategoryExtraExtraExtraLarge) && messageWhole(); }
static void widerCover(void) { coverRoom(0.0, 0.0); }
static BOOL longActionInWideRow(void) { return noticeFits(NO, UIContentSizeCategoryExtraExtraExtraLarge) && messageWhole(); }
static void narrowerCover(void) { coverRoom(320.0, 0.0); }
static void okNotice(void) { textSize(UIContentSizeCategoryLarge); noticeWith(912, "OK"); }
static void undoNotice(void) { noticeWith(913, "Undo"); }
static void lowNotice(void) {
    coverRoom(320.0, 331.0); // the notice is at most 296 by 307
    largestText();
    NSString *action = [@"" stringByPaddingToLength:900 withString:@"Put the recording back in the list. " startingAtIndex:0];
    noticeWith(914, action.UTF8String);
}
static BOOL lowNoticeFits(void) { return noticeFitsCut(YES, UIContentSizeCategoryAccessibilityExtraExtraExtraLarge, YES) && messageWhole(); }
static BOOL lowNoticeTapped(void) { textSize(nil); return noticeOver(14, 6); }
@interface TestURLContext : NSObject
@property(nonatomic, strong) NSURL *URL;
@end
@implementation TestURLContext
@end
static void testOpenURL(void) {
    UIWindowScene *scene = bk_slot_get(win)->window.windowScene;
    TestURLContext *context = [TestURLContext new];
    context.URL = [NSURL URLWithString:@"bk://test/open"];
    [scene.delegate scene:scene openURLContexts:(id)[NSSet setWithObject:context]];
}
static BOOL urlReceived(void) { return openedURLs == 1; }
static void testPath(void) {
    uint32_t flags = bk_network_flags(win);
    if (bk_network_flags(0) != 1 || (flags & ~7u) || (flags && !(flags & 1))) failures++;
}

static const Step steps[] = {
    { "path snapshot", testPath, 0.6, 0, 4, NULL },
    { "scene URL", testOpenURL, 0.4, 1, 3, urlReceived },
    { "notice replacement and single action", testNotice, 0.4, 1, 4, noticeTapped },
    { "notice timeout", expireNotice, 5.6, 1, 4, noticeExpired },
    { "iPhone and iPad orientation masks", rest, 0.1, 0, 0, orientations },
    { "rest", rest, 0.5, 0, 0, NULL },
    { "one change", oneChange, 0.4, 1, 1, NULL },
    { "a frame asked for in a tick", wakeInTick, 0.4, 2, 2, NULL },
    { "an event queued in a tick", pushInTick, 0.4, 2, 2, NULL },
    { "a frame asked for in a tick that says it is idle", wakeThenIdleInTick, 0.4, 2, 2, NULL },
    { "a frame asked for just before the app says it is idle", wakeThenIdle, 0.4, 1, 1, NULL },
    { "0.2 s of animation", animate, 0.6, 5, 40, NULL },
    { "rest after it", rest, 1.0, 0, 0, NULL },
    { "ten changes in half a second", tenChanges, 0.8, 9, 10, NULL },
    { "a loading row", spinnerOn, 0.4, 0, 0, spinnerTurns },
    { "a loading row out of sight", spinnerCovered, 0.3, 0, 0, spinnerStopped },
    { "a loading row back in sight", spinnerOn, 0.3, 0, 0, spinnerTurns },
    { "a loading row that is gone", spinnerOff, 0.3, 0, 0, spinnerGone },
    { "a field that comes with its sheet and the focus", focusField, 1.5, 0, 200, fieldFocused },
    { "unfocus", unfocus, 0.3, 0, 5, fieldNotFocused },
    { "the page and the canvas with the focus", unfocus, 0.2, 0, 5, menusWithoutKeyboard },
    { "a field out of sight", hideField, 0.3, 0, 5, fieldRefuses },
    { "a page that changes size with an animation", turnSheetPage, 1.0, 0, 200, pageFollowed },
    { "a row under the finger", pressRows, 1.0, 0, 200, greyGone },
    { "the sheet closes", closeSheet, 1.0, 0, 200, NULL },
    { "a sheet withdrawn during its opening draw stays closed", withdrawSheet, 1.2, 2, 200, sheetStayedClosed },
    { "a sheet replaces a pending zoom with the same ID", replaceSheet, 1.2, 2, 200, replacementShown },
    { "closing the replacement restores the page", closeSheet, 1.0, 0, 200, sheetStayedClosed },
    { "a notice over a sheet is on its page", noticeOverSheet, 2.0, 0, 200, noticeOnTopPage },
    { "a finger presses its action there", tapNotice, 0.5, 1, 60, sheetNoticeTapped },
    { "a notice whose sheet closes moves to the window", closeUnderNotice, 1.6, 0, 200, noticeOnWindow },
    { "a cover takes over a notice", coverOverNotice, 1.6, 1, 200, noticeOnTopPage },
    { "the notice ends there", rest, 5.0, 1, 200, coverNoticeExpired },
    { "the cover closes", closeNoticeCover, 1.0, 0, 200, sheetStayedClosed },
    { "a notice whose sheet is pulled down moves to the window", pullUnderNotice, 3.4, 0, 200, noticeOnWindow },
    { "a finger presses its action on the window", tapNotice, 0.5, 1, 60, pulledNoticeTapped },
    { "a song that is open but not played", openSong, 0.5, 0, 5, soundNotTaken },
    { "the song plays", playSong, 0.4, 0, 5, soundTaken },
    { "the song stops", stopSong, 0.4, 0, 5, NULL },
    { "an audio session without a player", ownSession, 0.4, 0, 5, sessionIsSpoken },
    { "an interruption of that session", interrupt, 0.4, 1, 5, interrupted },
    { "its end, without leave to resume", endInterruption, 0.4, 1, 5, endedWithoutResume },
    { "headphones unplugged", unplug, 0.4, 1, 5, unplugged },
    { "Now Playing with a picture and skips by seconds", nowPlayingWithCover, 1.0, 0, 5, coverShown },
    { "the session ends", endSession, 0.4, 0, 5, sessionEnded },
    { "a slider and a text field", formOn, 0.4, 1, 3, NULL },
    { "the line above a slider that moved", slide, 0.4, 2, 2, sliderShown },
    { "the line above a text that was typed", type, 0.4, 2, 2, typedShown },
    { "the line above a text field after Return", pressReturn, 0.4, 2, 3, returnShown },
    { "the same page in a scroll view", scrollPageOn, 1.4, 1, 3, told },
    { "a finger that moves the slider", dragSlider, 1.0, 5, 60, sliderDragged },
    { "a finger that goes sideways beside the knob", dragTrack, 0.8, 0, 2, trackIgnored },
    { "a finger that goes up from the slider", flickFromSlider, 3.5, 5, 400, scrolled },
    { "a bar of the app over the slider", barOn, 0.6, 1, 60, barWins },
    { "a page that is gone", pageOff, 0.3, 0, 1, NULL },
    { "clipped and below-edge swipe rows stay with their lists", stackedLists, 0.3, 0, 3, swipeRowOwners },
    { "a list with a row that can be swiped", swipeOn, 0.5, 1, 3, rowClosed },
    { "the row, swiped open", swipeRow, 2.0, 5, 200, rowOpen },
    { "the open row at rest", rest, 1.0, 0, 0, rowOpen },
    { "the row, pushed shut", closeRow, 2.0, 5, 200, rowClosed },
    { "that row, open again", swipeRow, 2.0, 5, 200, rowOpen },
    { "a row that comes above the open one", pushDown, 0.6, 1, 3, rowShut },
    { "a list that is gone", pageOff, 0.3, 0, 1, NULL },
    { "a list, scrolled", turnOn, 0.5, 1, 10, keptPlace },
    { "the list after the phone was turned", turn, 0.4, 1, 10, keptPlace },
    { "and turned back", turn, 0.4, 1, 10, keptPlace },
    { "that list, gone", pageOff, 0.3, 0, 1, NULL },
    { "the app in the background", leave, 0.5, 1, 1, toldOnce },
    { "a song that ends there", songEnds, 0.5, 1, 1, ranUnseen },
    { "a button of the lock screen", lockScreenButton, 0.5, 1, 1, commandCame },
    { "ten seconds later", rest, 10.5, 0, 0, timeGivenBack },
    { "a song that ends in an app without background sound", songEndsInSilentApp, 0.5, 0, 0, silentStays },
    { "news for that app", newsInSilentApp, 0.5, 1, 1, newsRead },
    { "the app in front again", comeBack, 0.8, 1, 4, drawnAgain },
    { "an app without background sound, left", leave, 0.5, 1, 1, toldOnce },
    { "that app in front again", comeBack, 0.8, 1, 4, drawnAgain },
    { "an app with sound, left behind 65 events", leaveBehind65WithSound, 0.5, 2, 2, toldOnce },
    { "that app back behind 65 events", comeBackBehind65, 0.8, 3, 6, backInOrder },
    { "a silent app, left behind 65 events", leaveBehind65InSilence, 0.5, 2, 2, toldOnce },
    { "that silent app back behind 65 events", comeBackBehind65, 0.8, 3, 6, backInOrder },
    { "a narrow window", makeNarrow, 1.5, 0, 60, NULL },
    { "a split view in a narrow window", splitOn, 1.0, 1, 40, listShown },
    { "a detail page", showDetail, 1.5, 1, 100, atTop },
    { "the detail page, scrolled", scrollDetail, 1.0, 0, 60, scrolledDetail },
    { "back from it", goBack, 1.5, 1, 100, listShown },
    { "a detail page after another", showDetail, 1.5, 1, 100, atTop },
    { "the second one, scrolled", scrollDetail, 1.0, 0, 60, scrolledDetail },
    { "a detail page that the app closes", hideDetail, 1.5, 1, 100, listShown },
    { "a detail page after that", showDetail, 1.5, 1, 100, atTop },
    { "the third one, scrolled", scrollDetail, 1.0, 0, 60, scrolledDetail },
    { "back, and another row while the page still slides away", backAndPick, 2.5, 1, 300, openAtTop },
    { "back again", goBack, 1.5, 1, 100, listShown },
    { "the list, scrolled", scrollList, 1.0, 0, 60, listShown },
    { "a detail page over the scrolled list", showDetail, 1.5, 1, 100, openAtTop },
    { "that one, scrolled", scrollDetail, 1.0, 0, 60, scrolledDetail },
    { "the same page in two columns", unfold, 1.5, 1, 100, stillScrolled },
    { "the same page drawn again", draw, 0.5, 1, 40, stillScrolled },
    { "another row picked", pickAnother, 1.0, 1, 60, atTopAtOnce },
    { "its page, scrolled", scrollDetail, 1.0, 0, 60, scrolledDetail },
    { "the app wants the list next", leaveDetail, 0.5, 1, 40, NULL },
    { "a narrow window again, with the list", fold, 2.0, 1, 100, listShown },
    { "the same row picked there", showDetail, 1.5, 1, 100, openAtTop },
    { "a detail page on tab 0", showTabs, 1.5, 1, 100, openAtTop },
    { "a detail page on tab 1", switchTabs, 1.5, 1, 100, noPop },
    { "back on inactive tab 0 sends no pop to tab 1", popInFirstTab, 0.5, 1, 60, noPop },
    { "unfolding sends no pop to tab 1", unfold, 1.5, 1, 100, otherTabWide },
    { "tab 0 receives its pop once on return while wide", returnToFirstTab, 1.5, 1, 100, onePopWide },
    { "folding keeps tab 0 on its list without another pop", fold, 1.5, 1, 100, onePop },
    { "another detail on tab 0", showDetail, 1.5, 1, 100, openAtTop },
    { "leave tab 0 alone", switchTabs, 1.5, 1, 100, noPop },
    { "unfolding keeps tab 1 on its detail", unfold, 1.5, 1, 100, otherTabWide },
    { "tab 0 keeps its detail on return while wide", returnToFirstTab, 1.5, 1, 100, keptDetailWide },
    { "two more pages install together without a transition", openThreeWide, 1.5, 1, 100, threeWide },
    { "folding keeps all three detail pages in order", fold, 1.5, 1, 100, keptThree },
    { "Back from page three reveals page two", backInDetail, 1.5, 1, 100, backToSecond },
    { "Back from page two reveals page one", backInDetail, 1.5, 1, 100, backToFirst },
    { "Back from page one returns to the list", goBack, 1.5, 1, 100, threePops },
    { "reopen tab 0 on its detail", reopenDetail, 1.5, 1, 100, keptDetailNarrow },
    { "switch tabs again", switchTabs, 1.5, 1, 100, noPop },
    { "back on inactive tab 0 while narrow", popInFirstTab, 0.5, 1, 60, noPop },
    { "tab 0 receives its pop once on return", returnToFirstTab, 1.0, 1, 100, onePop },
    { "reopen the detail on tab 0", showDetail, 1.5, 1, 100, openAtTop },
    { "push two more pages on its detail", pushDetails, 1.5, 1, 100, threeDetails },
    { "switch away from all three pages", switchTabs, 1.5, 1, 100, otherTabNarrow },
    { "pop the column on inactive tab 0", popInFirstTab, 0.5, 1, 60, noPop },
    { "unfold on tab 1", unfold, 1.5, 1, 100, otherTabWide },
    { "refold on tab 1", fold, 1.5, 1, 100, otherTabNarrow },
    { "tab 0 receives all three pops after refolding", returnToFirstTab, 1.5, 1, 100, threePops },
    { "another detail before switching layouts", showDetail, 1.5, 1, 100, openAtTop },
    { "switch away from the split", switchTabs, 1.0, 1, 100, otherTabNarrow },
    { "pop in the inactive split", popInFirstTab, 0.5, 1, 60, noPop },
    { "Back survives replacement by one column", returnInOtherLayout, 1.5, 1, 100, deliveredOnce },
    { "the compact list stays at root", draw, 0.5, 1, 40, deliveredOnce },
    { "three pages install together on the compact phone stack", openThreePhone, 1.5, 1, 100, threePhone },
    { "phone Back reveals page two", backOnPhone, 1.5, 1, 100, phoneSecond },
    { "phone Back reveals page one", backOnPhone, 1.5, 1, 100, phoneFirst },
    { "phone Back returns to the root list", backOnPhone, 1.5, 1, 100, phoneRoot },
    { "push on the ordinary stack", showDetail, 1.5, 1, 100, stackDetail },
    { "switch to another ordinary stack", switchTabs, 1.5, 1, 100, otherStack },
    { "pop in the inactive stack", popInFirstTab, 0.5, 1, 60, otherStack },
    { "Back survives replacement by a split", returnInOtherLayout, 1.5, 1, 100, deliveredOnce },
    { "the split stays at root", draw, 0.5, 1, 40, deliveredOnce },
    { "ordinary stacks in both tabs", useStacks, 1.5, 1, 100, stackDetail },
    { "plain tabs let go of both stacks", onlyTabs, 0.7, 1, 60, noStacks },
    { "Play does not also open the player", tapPlay, 0.5, 1, 40, onlyPlay },
    { "Next does not also open the player", tapNext, 0.5, 1, 40, onlyNext },
    { "the player title still opens the player", tapTitle, 0.5, 1, 40, onlyBody },
    { "a notice is above the player bar again after a cover", coverOverBars, 2.6, 1, 200, noticeAboveBars },
    { "that notice ends", rest, 3.5, 1, 60, barNoticeExpired },
    { "a notice in one row at a standard text size", standardNotice, 0.6, 0, 60, noticeInRow },
    { "the action goes under the message at the largest size", largestText, 0.6, 0, 60, noticeStacked },
    { "and beside it again at a standard size", standardText, 0.6, 0, 60, noticeInRow },
    { "a finger presses the action at the largest size", largestTextAndTap, 1.0, 1, 60, largeNoticeTapped },
    { "a long message and action at the largest size", longNotice, 0.6, 0, 60, longNoticeFits },
    { "a finger presses that action", tapNotice, 0.5, 1, 60, longNoticeTapped },
    { "a cover as wide as a phone", phoneCover, 1.6, 0, 200, NULL },
    { "a long action beside a short message", longAction, 0.6, 0, 60, longActionInRow },
    { "it goes under the message at the largest standard size", largestStandardText, 0.6, 0, 60, longActionStacked },
    { "and beside it again with more room", widerCover, 0.6, 0, 60, longActionInWideRow },
    { "and under it with less", narrowerCover, 0.6, 0, 60, longActionStacked },
    { "OK is large enough for a finger", okNotice, 0.6, 0, 60, noticeInRow },
    { "Undo is large enough for a finger", undoNotice, 0.6, 0, 60, noticeInRow },
    { "a long action without the height for it leaves the message a line", lowNotice, 0.6, 0, 60, lowNoticeFits },
    { "a finger presses the shortened action", tapNotice, 0.5, 1, 60, lowNoticeTapped },
    { "the cover as wide as a phone closes", closeNoticeCover, 1.0, 0, 200, sheetStayedClosed },
    { "a single canvas at root", singleRoot, 1.5, 1, 100, atSingleRoot },
    { "three pages install together on a single canvas", openThreePhone, 1.5, 1, 100, threePhone },
    { "a single canvas with native Back", useSinglePage, 1.5, 1, 100, nativeStack },
    { "a finger comes to rest", holdFinger, 0.5, 1, 10, fingerDown },
    { "no drawable for a stationary finger", resetDrawables, 5.0, 0, 0, fingerStayedIdle },
    { "a reversed edge swipe keeps the page", reverseSwipe, 1.4, 1, 100, swipeCancelled },
    { "a completed edge swipe reports one Back", finishSwipe, 1.4, 1, 100, swipeFinished },
    { "a native single-canvas push", useSinglePage, 1.5, 1, 100, nativeStack },
    { "an interactive Back in progress", beginPop, 0.5, 1, 60, draggingBack },
    { "turning off navigation cancels it", stopHosting, 1.5, 1, 100, unhosted },
};

static void failed(NSException *e) {
    fprintf(out, "IOS_HOST_FAIL: %s\n%s\n", e.reason.UTF8String, [e.callStackSymbols componentsJoinedByString:@"\n"].UTF8String);
    fflush(out);
    _exit(1);
}
// Run last, since the ordinary steps need the canvas even to check their result.
static BOOL disconnectScene(void) {
    BkWindowSlot *slot = bk_slot_get(win);
    if (!slot || closes) return NO;
    BKIOSCanvasView *canvas = slot->canvas;
    UIWindowScene *scene = canvas.window.windowScene;
    [scene.delegate sceneDidDisconnect:scene];
    BOOL closed = closes == 1 && closedApp == appHandle && !bk_slot_get(win) &&
                  !slot->canvas && !slot->window && !slot->metal && !slot->undo_mgr;
    [canvas shutdown]; // dealloc calls shutdown again
    return closed && closes == 1;
}
static void runStep(size_t i) {
    if (i == sizeof(steps) / sizeof(steps[0])) {
        BOOL ok = disconnectScene();
        if (!ok) failures++;
        fprintf(out, "%s: scene disconnect, %u closes, app 0x%llx\n", ok ? "PASS" : "FAIL", closes, closedApp);
        fprintf(out, failures ? "IOS_HOST_FAIL: %d steps\n" : "ALL_IOS_HOST_TESTS_PASSED\n", failures);
        fflush(out);
        exit(failures ? 1 : 0);
    }
    const Step *s = &steps[i];
    ticks = 0;
    s->start();
    after(s->seconds, ^{
        BOOL ok = ticks >= s->least && ticks <= s->most && bk_slot_get(win)->canvas.isDisplayLinkPaused && (!s->holds || s->holds());
        if (!ok) failures++;
        fprintf(out, "%s: %s, %u ticks (%u to %u)\n", ok ? "PASS" : "FAIL", s->name, ticks, s->least, s->most);
        if (!ok && page == tabPage) fprintf(out, "tab %u, collapsed %d, pops %u, detailShown %d\n", tab, split().isCollapsed, pops, detailShown);
        fflush(out);
        runStep(i + 1);
    });
}

__attribute__((constructor)) static void boot(void) {
    NSString *path = [NSUserDefaults.standardUserDefaults stringForKey:@"log"];
    out = path ? fopen(path.UTF8String, "w") : stderr;
    errors = [path stringByAppendingString:@".errors"];
    if (errors) freopen(errors.UTF8String, "w", stderr);
    after(2.5, ^{
        NSSetUncaughtExceptionHandler(failed);
        runStep(0);
    });
}
EOF

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.bloodkit.host-test</string>
  <key>CFBundleExecutable</key><string>BKHostTest</string>
  <key>CFBundleName</key><string>BKHostTest</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UIApplicationSceneManifest</key><dict>
    <key>UIApplicationSupportsMultipleScenes</key><false/>
    <key>UISceneConfigurations</key><dict/>
  </dict>
</dict></plist>
EOF

SDK="$(xcrun --sdk macosx --show-sdk-path)"
FRAMEWORKS=()
for f in UIKit Network Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVKit AudioToolbox \
         UniformTypeIdentifiers UserNotifications ImageIO CoreMedia MediaPlayer Security LocalAuthentication CoreHaptics \
         SafariServices PhotosUI Photos StoreKit; do FRAMEWORKS+=(-framework "$f"); done
xcrun --sdk macosx clang -target arm64-apple-ios26.0-macabi -std=gnu23 -fobjc-arc -Wno-deprecated-declarations \
    -isystem "$SDK/System/iOSSupport/usr/include" -iframework "$SDK/System/iOSSupport/System/Library/Frameworks" \
    -L"$SDK/System/iOSSupport/usr/lib" -I"$KIT/mac" -I"$ROOT/scripts/tiled-jumps" \
    "$DIR/harness.m" "$KIT/ios/bloodkit_uikit.m" "$KIT/mac/bloodkit_metal.m" "$KIT/mac/bloodkit_audio.m" "$KIT/mac/bloodkit_path.m" \
    "${FRAMEWORKS[@]}" -o "$APP/Contents/MacOS/BKHostTest"
codesign -s - -f "$APP" 2>/dev/null

if [[ "${1:-}" == "--build-only" ]]; then echo "$APP"; exit 0; fi
source "$ROOT/scripts/lib-catalyst.sh"
run_catalyst_log "$APP" "$DIR/log" 300 'ALL_IOS_HOST_TESTS_PASSED$' IOS_HOST_FAIL: \
    -log "$DIR/log" -ApplePersistenceIgnoreState YES
