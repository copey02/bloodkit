#!/usr/bin/env bash
# R2-P4 Pi Desk PR 1 (8 general UI pieces) — iOS pure UIKit (Mac Catalyst) verification.
# Proves:
#   1. bk_haptic re-arms after impact (recorded prepare/impact order).
#   2. bk_ios_build_uimenu builds real nested child UIMenus for flags 32/64 and preserves separators
#      inside the submenu (inline section UIMenus).
#   3. bk_context_menu_show_from anchors to activeSurfaceCanvas (not master slot->canvas).
#   4. BKIOSPulseGridView: explicit BK_NCTL_KIND_PULSE_GRID, AX label non-empty, ticks visible,
#      0 ticks when occluded / Reduce Motion live notification.
#   5. UITextView return-sends + Shift+Return alternate + marked-text guard + UITextPasteDelegate
#      image/file paste -> dropped paths; single-line Return with RET_GOOGLE=2 sends b=1 (no false alternate).
#   6. BKIOSPictureViewerViewController via bk_lightbox_show: explicit handle, newline path,
#      async image load, VoiceOver "Image X of Y", arrow navigation, double-tap zoom, backdrop/Escape close,
#      keyCommands Escape/Space/arrows.
#   7. All shared Blood pidesk tests (plan helpers, text flags, menu flags, inspector bounds).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT="$ROOT/bloodkit"
. "$ROOT/scripts/lib-local-lock.sh"
. "$ROOT/scripts/lib-catalyst.sh"
bk_heavy_lock test-pidesk-pr1-ios.sh
TMP="$(mktemp -d /tmp/bk_pidesk_pr1_ios.XXXXXX)"
trap 'stop_catalyst_test "$TMP/PidekIOS.app"; rm -rf "$TMP"; bk_heavy_unlock' EXIT
export BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-$TMP/blood-cache}"
BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"

# 1. Shared Blood tests
OUT="$("$BLOOD" test -k "pidesk pr1" 2>&1 || true)"
if ! echo "$OUT" | grep -q 'picked=10 executed=10 passed=10 failed=0'; then
    echo "$OUT" >&2
    echo "PIDEK_PR1_IOS_FAIL blood tests failed" >&2
    exit 1
fi
echo "PASS: blood pidesk pr1 tests 10/10"

APP="$TMP/PidekIOS.app"
mkdir -p "$APP/Contents/MacOS"

cat > "$TMP/harness.m" <<'EOF'
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <ImageIO/ImageIO.h>
#import <objc/message.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

UIMenu *bk_ios_build_uimenu(uint64_t handle, const BkContextMenuItem *items, size_t item_count,
                            const uint8_t *strings, size_t strings_len);

static FILE *out;
static int failures;
static uint64_t win;
static const uint64_t appHandle = 0x123456789abcdef0ULL;

#define FAIL(...) do { fprintf(stderr, "PIDEK_PR1_IOS_FAIL: " __VA_ARGS__); fputc('\n', stderr); fflush(stderr); failures++; } while (0)
#define CHECK(cond, ...) do { if (!(cond)) { FAIL(__VA_ARGS__); } } while (0)

@interface BKIOSCanvasView (PidekTestPrivate)
- (BKIOSCanvasView *)activeSurfaceCanvas;
- (void)bindSurfaceId:(uint32_t)surfaceId;
- (BKIOSCanvasView *)canvasForSurfaceId:(uint32_t)surfaceId;
- (BKIOSCanvasView *)createSubSurfaceForOwnerVC:(UIViewController *)ownerVC;
@end
@interface NSObject (PidekTestViewer)
- (void)bkKeyNext;
- (void)bkKeyPrev;
- (void)bkKeyClose;
- (void)bkKeyCloseAction:(id)sender;
- (void)bkKeyNextAction:(id)sender;
- (void)bkKeyPrevAction:(id)sender;
- (NSString *)bkCounterText;
- (CGFloat)bkZoomScale;
- (void)bkTapAtPoint:(CGPoint)pt;
- (void)bkDoubleTapAtPoint:(CGPoint)pt;
- (void)bkHandleReturnKeyWithShift:(BOOL)shift;
@end

static void pump(double s) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:s];
    while ([until timeIntervalSinceNow] > 0.0) {
        @autoreleasepool {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
    }
}

static UIView *findView(UIView *v, Class c) {
    if (!v) return nil;
    if ([v isKindOfClass:c]) return v;
    for (UIView *sub in v.subviews) {
        UIView *f = findView(sub, c);
        if (f) return f;
    }
    return nil;
}
static UIView *findViewNamed(UIView *v, NSString *name) {
    if (!v) return nil;
    if ([NSStringFromClass(v.class) isEqualToString:name]) return v;
    for (UIView *sub in v.subviews) {
        UIView *f = findViewNamed(sub, name);
        if (f) return f;
    }
    return nil;
}

static NSArray<NSString *> *drainEventsText(uint64_t h, uint32_t *outKinds, uint32_t *outB, int max, int *outCount) {
    BkEvent evs[64];
    size_t n = bk_poll_events(h, evs, 64, 0u);
    if ((int)n > max) n = (size_t)max;
    if (outCount) *outCount = (int)n;
    for (size_t i = 0; i < n; i++) {
        if (outKinds) outKinds[i] = evs[i].kind;
        if (outB) outB[i] = evs[i].b;
    }
    return nil;
}

// ---------------------------------------------------------------------------
// 1. Haptic re-arm order
// ---------------------------------------------------------------------------
static int gHapticOrder = 0;
static const char *gHapticEvents[8];
static IMP gOrigImpact, gOrigPrepare;
static void (*origImpact)(id, SEL);
static void (*origPrepare)(id, SEL);
static void recPrepare(id self, SEL _cmd) {
    if (gHapticOrder < 8) gHapticEvents[gHapticOrder++] = "prepare";
    if (origPrepare) origPrepare(self, _cmd);
}
static void recImpact(id self, SEL _cmd) {
    if (gHapticOrder < 8) gHapticEvents[gHapticOrder++] = "impact";
    if (origImpact) origImpact(self, _cmd);
}

static void test_haptics(void) {
    Method mPrep = class_getInstanceMethod([UIImpactFeedbackGenerator class], @selector(prepare));
    Method mImp = class_getInstanceMethod([UIImpactFeedbackGenerator class], @selector(impactOccurred));
    if (!mPrep || !mImp) { FAIL("haptic methods unavailable"); return; }
    gOrigPrepare = method_getImplementation(mPrep);
    gOrigImpact = method_getImplementation(mImp);
    origPrepare = (void (*)(id, SEL))gOrigPrepare;
    origImpact = (void (*)(id, SEL))gOrigImpact;
    method_setImplementation(mPrep, (IMP)recPrepare);
    method_setImplementation(mImp, (IMP)recImpact);

    gHapticOrder = 0;
    bk_haptic(0u, BK_HAPTIC_GENERIC);
    int n = gHapticOrder;
    CHECK(n >= 2 && strcmp(gHapticEvents[0], "impact") == 0 && strcmp(gHapticEvents[1], "prepare") == 0,
          "haptic order should be impact then prepare, got %d events (%s,%s)",
          n, n > 0 ? gHapticEvents[0] : "-", n > 1 ? gHapticEvents[1] : "-");
    if (n >= 2) fprintf(stderr, "PIDEK_METRICS haptic_order=%s,%s\n", gHapticEvents[0], gHapticEvents[1]);
    // bk_haptic_prepare still calls prepare on its own.
    gHapticOrder = 0;
    bk_haptic_prepare(0u, BK_HAPTIC_GENERIC);
    CHECK(gHapticOrder == 1 && strcmp(gHapticEvents[0], "prepare") == 0, "haptic_prepare did not call prepare");
}

// ---------------------------------------------------------------------------
// 2. Menu builder submenus + active surface anchor
// ---------------------------------------------------------------------------
static uint32_t add_menu_item(BkContextMenuItem *items, uint32_t n, NSMutableData *strs, uint32_t itemId, uint32_t flags, NSString *title) {
    NSData *d = [title dataUsingEncoding:NSUTF8StringEncoding];
    BkContextMenuItem it;
    memset(&it, 0, sizeof(it));
    it.item_id = itemId;
    it.flags = flags;
    it.title_off = (uint32_t)strs.length;
    it.title_len = (uint32_t)d.length;
    if (d.length > 0u) [strs appendData:d];
    items[n] = it;
    return n + 1u;
}

static void test_ios_menu_builder(void) {
    BkContextMenuItem items[8];
    memset(items, 0, sizeof(items));
    NSMutableData *strs = [NSMutableData data];
    uint32_t n = 0u;
    n = add_menu_item(items, n, strs, 1u, 0u, @"Top");
    n = add_menu_item(items, n, strs, 0u, 32u, @"Models");
    n = add_menu_item(items, n, strs, 2u, 4u, @"Fast");
    n = add_menu_item(items, n, strs, 0u, 1u, @"");
    n = add_menu_item(items, n, strs, 3u, 2u, @"Deep");
    n = add_menu_item(items, n, strs, 0u, 64u, @"");
    n = add_menu_item(items, n, strs, 4u, 0u, @"Bottom");
    UIMenu *root = bk_ios_build_uimenu(0u, items, n, (const uint8_t *)strs.bytes, strs.length);
    CHECK(root != nil && root.children.count == 3u, "root children expected 3, got %lu", (unsigned long)root.children.count);
    if (root && root.children.count == 3u) {
        CHECK([root.children[0] isKindOfClass:[UIAction class]] && [((UIAction *)root.children[0]).title isEqualToString:@"Top"], "first root child Top");
        UIMenu *sub = (UIMenu *)root.children[1];
        CHECK([sub isKindOfClass:[UIMenu class]] && [sub.title isEqualToString:@"Models"], "nested child UIMenu Models missing");
        CHECK([root.children[2] isKindOfClass:[UIAction class]] && [((UIAction *)root.children[2]).title isEqualToString:@"Bottom"], "last root child Bottom");
        CHECK(sub.children.count == 2u, "submenu separator should split into 2 inline groups, got %lu", (unsigned long)sub.children.count);
        if (sub.children.count == 2u) {
            UIMenu *g0 = (UIMenu *)sub.children[0];
            UIMenu *g1 = (UIMenu *)sub.children[1];
            CHECK([g0 isKindOfClass:[UIMenu class]] && [g1 isKindOfClass:[UIMenu class]], "submenu groups are UIMenu");
            CHECK((g0.options & UIMenuOptionsDisplayInline) != 0u && (g1.options & UIMenuOptionsDisplayInline) != 0u, "submenu groups inline");
            UIAction *fast = (UIAction *)g0.children.firstObject;
            UIAction *deep = (UIAction *)g1.children.firstObject;
            CHECK([fast isKindOfClass:[UIAction class]] && [fast.title isEqualToString:@"Fast"] && fast.state == UIMenuElementStateOn, "Fast action checked state");
            CHECK([deep isKindOfClass:[UIAction class]] && [deep.title isEqualToString:@"Deep"] && (deep.attributes & UIMenuElementAttributesDisabled) != 0u, "Deep action disabled");
            fprintf(stderr, "PIDEK_METRICS ios_menu root_children=%lu submenu_children=%lu submenu_title=\"%s\"\n",
                    (unsigned long)root.children.count, (unsigned long)sub.children.count, sub.title.UTF8String);
        }
    }
}

static void test_context_menu_active_surface(void) {
    BkWindowSlot *slot = bk_slot_get(win);
    if (!slot || !slot->canvas) { FAIL("no canvas for active surface test"); return; }
    BKIOSCanvasView *master = slot->canvas;
    UIViewController *dummy = [[UIViewController alloc] init];
    BKIOSCanvasView *sub = [master createSubSurfaceForOwnerVC:dummy];
    if (!sub) { FAIL("could not create sub-surface"); return; }
    [master bindSurfaceId:sub.bkSurfaceId];
    pump(0.05);
    CHECK([master activeSurfaceCanvas] == sub, "activeSurfaceCanvas should resolve to sub-surface");
    BkContextMenuItem items[2];
    memset(items, 0, sizeof(items));
    NSMutableData *strs = [NSMutableData data];
    uint32_t n = add_menu_item(items, 0u, strs, 1u, 0u, @"Open");
    setenv("BK_TEST_SKIP_MENU_PRESENT", "1", 1);
    bk_context_menu_show_from(win, 20.0f, 100.0f, 40.0f, 24.0f, items, n, (const uint8_t *)strs.bytes, strs.length);
    unsetenv("BK_TEST_SKIP_MENU_PRESENT");
    pump(0.08);
    BOOL onSub = NO, onMaster = NO;
    for (UIView *v in sub.subviews) if ([NSStringFromClass(v.class) isEqualToString:@"BKIOSMenuAnchorButton"]) onSub = YES;
    for (UIView *v in master.subviews) if ([NSStringFromClass(v.class) isEqualToString:@"BKIOSMenuAnchorButton"]) onMaster = YES;
    CHECK(onSub && !onMaster, "context menu anchor not on activeSurfaceCanvas (sub=%d master=%d)", onSub, onMaster);
    [master bindSurfaceId:0u];
    pump(0.05);
    fprintf(stderr, "PIDEK_METRICS ios_menu_anchor active_surface=%d master=%d\n", onSub, onMaster);
}

// ---------------------------------------------------------------------------
// 3. Pulse grid
// ---------------------------------------------------------------------------
static void test_pulse_grid(void) {
    BkWindowSlot *slot = bk_slot_get(win);
    if (!slot || !slot->canvas) { FAIL("no canvas"); return; }
    BKIOSCanvasView *canvas = slot->canvas;
    setenv("BK_TEST_FORCE_WINDOW_VISIBLE", "1", 1);
    setenv("BK_TEST_REDUCE_MOTION", "0", 1);
    const char *lbl = "Working";
    BkNativeControl c;
    memset(&c, 0, sizeof(c));
    c.control_id = 9301u;
    c.kind = BK_NCTL_KIND_PULSE_GRID;
    c.flags = BK_NCTL_LIGHT_MODE;
    c.x = 24.0f; c.y = 80.0f; c.w = 20.0f; c.h = 20.0f;
    c.clip_x = 0.0f; c.clip_y = 0.0f; c.clip_w = canvas.bounds.size.width; c.clip_h = canvas.bounds.size.height;
    c.label_len = (uint32_t)strlen(lbl);
    bk_native_controls_sync(win, &c, 1, NULL, 0, (const uint8_t *)lbl, strlen(lbl));
    pump(0.1);
    UIView *grid = findViewNamed(canvas, @"BKIOSPulseGridView");
    if (!grid) { FAIL("BKIOSPulseGridView not mounted"); return; }
    CHECK(grid.isAccessibilityElement, "pulse grid not AX element");
    CHECK([grid.accessibilityLabel isEqualToString:@"Working"], "pulse grid AX label = %s", grid.accessibilityLabel.UTF8String);
    NSUInteger t0 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    pump(0.25);
    NSUInteger t1 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    CHECK(t1 > t0, "iOS pulse grid did not tick while visible (%lu -> %lu)", (unsigned long)t0, (unsigned long)t1);

    c.flags |= BK_NCTL_OCCLUDED;
    bk_native_controls_sync(win, &c, 1, NULL, 0, (const uint8_t *)lbl, strlen(lbl));
    pump(0.1);
    NSUInteger o0 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    pump(0.22);
    NSUInteger o1 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    CHECK(o1 == o0, "iOS pulse grid ticked while occluded (%lu -> %lu)", (unsigned long)o0, (unsigned long)o1);

    c.flags &= ~(uint32_t)BK_NCTL_OCCLUDED;
    bk_native_controls_sync(win, &c, 1, NULL, 0, (const uint8_t *)lbl, strlen(lbl));
    pump(0.12);
    NSUInteger r0 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    pump(0.2);
    NSUInteger r1 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    CHECK(r1 > r0, "iOS pulse grid did not resume after occlusion");

    setenv("BK_TEST_REDUCE_MOTION", "1", 1);
    [[NSNotificationCenter defaultCenter] postNotificationName:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
    bk_native_controls_sync(win, &c, 1, NULL, 0, (const uint8_t *)lbl, strlen(lbl));
    pump(0.1);
    NSUInteger m0 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    pump(0.22);
    NSUInteger m1 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    CHECK(m1 == m0, "iOS pulse grid ticked under Reduce Motion (%lu -> %lu)", (unsigned long)m0, (unsigned long)m1);
    unsetenv("BK_TEST_REDUCE_MOTION");
    [[NSNotificationCenter defaultCenter] postNotificationName:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
    bk_native_controls_sync(win, &c, 1, NULL, 0, (const uint8_t *)lbl, strlen(lbl));
    pump(0.12);
    NSUInteger u0 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    pump(0.2);
    NSUInteger u1 = [[grid valueForKey:@"bkTickCount"] unsignedIntegerValue];
    CHECK(u1 > u0, "iOS pulse grid did not resume after Reduce Motion off");
    bk_native_controls_sync(win, NULL, 0, NULL, 0, NULL, 0);
    unsetenv("BK_TEST_FORCE_WINDOW_VISIBLE");
    unsetenv("BK_TEST_REDUCE_MOTION");
    pump(0.05);
    fprintf(stderr, "PIDEK_METRICS ios_pulse_grid ax_label=1 visible_ticks=%lu occluded_delta=%lu reduce_motion_delta=%lu\n",
            (unsigned long)(t1 - t0), (unsigned long)(o1 - o0), (unsigned long)(m1 - m0));
}

// ---------------------------------------------------------------------------
// 4. Text inputs: options, return sends/alternate, IME guard, paste delegate, RET_GOOGLE
// ---------------------------------------------------------------------------
@interface PidekPasteItem : NSObject <UITextPasteItem>
@property (nonatomic, strong) NSItemProvider *itemProvider;
@property (nonatomic, strong) id localObject;
@property (nonatomic, strong) NSDictionary<NSAttributedStringKey, id> *defaultAttributes;
@property (nonatomic, assign) BOOL noResult;
@property (nonatomic, assign) BOOL defaultResult;
@end
@implementation PidekPasteItem
- (void)setStringResult:(NSString *)string { (void)string; }
- (void)setAttributedStringResult:(NSAttributedString *)string { (void)string; }
- (void)setAttachmentResult:(NSTextAttachment *)textAttachment { (void)textAttachment; }
- (void)setNoResult { self.noResult = YES; }
- (void)setDefaultResult { self.defaultResult = YES; }
@end

static void sync_text_field(uint64_t h, uint32_t fid, uint32_t flags, uint32_t returnKey, float fontPt, const char *label, NSString *text, float y, float ht) {
    NSMutableData *sb = [NSMutableData data];
    NSData *td = [text dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t toff = (uint32_t)sb.length;
    if (td.length) [sb appendData:td];
    uint32_t poff = (uint32_t)sb.length;
    [sb appendBytes:"Write..." length:8];
    uint32_t loff = (uint32_t)sb.length;
    [sb appendBytes:label length:strlen(label)];
    BkNativeTextField f;
    memset(&f, 0, sizeof(f));
    f.field_id = fid;
    f.flags = flags;
    f.x = 24.0f; f.y = y; f.w = 320.0f; f.h = ht;
    f.clip_x = 0.0f; f.clip_y = 0.0f; f.clip_w = 393.0f; f.clip_h = 852.0f;
    f.font_size_pt = fontPt; f.font_weight = 400u;
    f.return_key_type = returnKey;
    f.z_index = 20;
    f.text_r = 0.31f; f.text_g = 0.52f; f.text_b = 0.73f; f.text_a = 1.0f;
    f.ph_r = 0.5f; f.ph_g = 0.5f; f.ph_b = 0.5f; f.ph_a = 0.5f;
    f.tint_r = 0.81f; f.tint_g = 0.22f; f.tint_b = 0.33f; f.tint_a = 1.0f;
    f.text_off = toff; f.text_len = (uint32_t)td.length;
    f.ph_off = poff; f.ph_len = 8u;
    f.label_off = loff; f.label_len = (uint32_t)strlen(label);
    bk_native_text_sync(h, &f, 1, NULL, 0, (const uint8_t *)sb.bytes, sb.length);
}

static void test_text_inputs(void) {
    BkWindowSlot *slot = bk_slot_get(win);
    if (!slot || !slot->canvas) { FAIL("no canvas"); return; }
    UIView *root = (UIView *)slot->canvas;
    uint32_t multiFlags = BK_NTF_MULTILINE | BK_NTF_PLAIN | BK_NTF_CODE | BK_NTF_FIND_BAR | BK_NTF_SPELL
        | BK_NTF_RETURN_SENDS | BK_NTF_ALTERNATE_RETURN | BK_NTF_ACCEPTS_FILES | BK_NTF_LIGHT_MODE;
    sync_text_field(win, 9401u, multiFlags, 7u, 16.0f, "Draft", @"hello", 120.0f, 120.0f);
    pump(0.12);
    UIView *tvView = findViewNamed(root, @"BKIOSHostedTextView");
    if (!tvView) { FAIL("BKIOSHostedTextView not mounted"); return; }
    UITextView *tv = (UITextView *)tvView;
    CHECK(fabs(tv.font.pointSize - 16.0) < 0.1, "UITextView font size = %.2f", tv.font.pointSize);
    CHECK(tv.smartQuotesType == UITextSmartQuotesTypeNo && tv.smartDashesType == UITextSmartDashesTypeNo &&
          tv.smartInsertDeleteType == UITextSmartInsertDeleteTypeNo && tv.spellCheckingType == UITextSpellCheckingTypeNo &&
          tv.autocorrectionType == UITextAutocorrectionTypeNo, "code mode UITextView smart substitution defaults not disabled");
    CHECK([tv.accessibilityLabel isEqualToString:@"Draft"], "UITextView AX label = %s", tv.accessibilityLabel.UTF8String);
    CHECK(tv.pasteDelegate != nil, "UITextView pasteDelegate not wired for accepts_files");
    CGFloat tr = 0.0, tg = 0.0, tb = 0.0, ta = 0.0;
    CHECK([tv.textColor getRed:&tr green:&tg blue:&tb alpha:&ta] && fabs(tr - 0.31) < 0.02, "textColor not respected");
    CGFloat ir = 0.0, ig = 0.0, ib = 0.0, ia = 0.0;
    CHECK([tv.tintColor getRed:&ir green:&ig blue:&ib alpha:&ia] && fabs(ir - 0.81) < 0.02, "tintColor not respected");
    CHECK([[tv valueForKey:@"bkReturnSends"] boolValue], "return_sends not propagated to UIKit view");

    id<UITextViewDelegate> tvDel = tv.delegate;
    int count = 0; uint32_t kinds[64]; uint32_t bs[64];
    // Normal Return -> submitted b=1, no newline inserted.
    BOOL allow = [tvDel textView:tv shouldChangeTextInRange:NSMakeRange(0, 0) replacementText:@"\n"];
    CHECK(!allow, "Return should be consumed when return_sends");
    drainEventsText(win, kinds, bs, 64, &count);
    int sawNormal = 0;
    for (int i = 0; i < count; i++) if (kinds[i] == BK_EV_NATIVE_TEXT_SUBMITTED) { sawNormal++; CHECK(bs[i] == 1u, "normal return b=%u", bs[i]); }
    CHECK(sawNormal == 1, "normal return submit events=%d", sawNormal);

    // Shift+Return -> alternate flag bit (not RET_GOOGLE=2 confusion).
    [(id)tv bkHandleReturnKeyWithShift:YES];
    drainEventsText(win, kinds, bs, 64, &count);
    int sawAlt = 0;
    for (int i = 0; i < count; i++) if (kinds[i] == BK_EV_NATIVE_TEXT_SUBMITTED) { sawAlt++; CHECK(bs[i] == BK_EVTEXT_FLAG_ALTERNATE, "alternate b=%u", bs[i]); }
    CHECK(sawAlt == 1, "alternate submit events=%d", sawAlt);

    // Marked text blocks Return submit and delegate newline replacement.
    [tv setMarkedText:@"にほんご" selectedRange:NSMakeRange(0, 5)];
    drainEventsText(win, kinds, bs, 64, &count);
    allow = [tvDel textView:tv shouldChangeTextInRange:NSMakeRange(0, 0) replacementText:@"\n"];
    CHECK(allow, "marked text should let IME own newline");
    [(id)tv bkHandleReturnKeyWithShift:NO];
    drainEventsText(win, kinds, bs, 64, &count);
    int markedSub = 0;
    for (int i = 0; i < count; i++) if (kinds[i] == BK_EV_NATIVE_TEXT_SUBMITTED) markedSub++;
    CHECK(markedSub == 0, "marked text produced %d submits", markedSub);
    [tv unmarkText];

    // Paste delegate: image data -> temp PNG queue; file URL -> temp copy queue.
    id<UITextPasteDelegate> pasteDel = tv.pasteDelegate;
    NSData *pngData = NULL;
    {
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(8.0, 8.0)];
        pngData = [r PNGDataWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [UIColor.redColor setFill];
            [ctx fillRect:CGRectMake(0, 0, 8, 8)];
        }];
    }
    NSItemProvider *imgProvider = [[NSItemProvider alloc] init];
    [imgProvider registerDataRepresentationForTypeIdentifier:UTTypePNG.identifier visibility:NSItemProviderRepresentationVisibilityAll
        loadHandler:^NSProgress *(void (^completion)(NSData *data, NSError *error)) {
            completion(pngData, nil);
            return nil;
        }];
    PidekPasteItem *imgItem = [[PidekPasteItem alloc] init];
    imgItem.itemProvider = imgProvider;
    [pasteDel textPasteConfigurationSupporting:(id<UITextPasteConfigurationSupporting>)tv transformPasteItem:(id<UITextPasteItem>)imgItem];
    double waited = 0.0;
    while (bk_dropped_paths_count(win) == 0u && waited < 2.0) { pump(0.05); waited += 0.05; }
    uint8_t pathbuf[2048];
    uint32_t got = bk_take_dropped_paths(win, pathbuf, sizeof(pathbuf) - 1u);
    CHECK(got > 0u && imgItem.noResult, "image paste dropped=%u noResult=%d", got, imgItem.noResult);
    BOOL imgPasteOK = NO;
    if (got > 0u) {
        pathbuf[got] = 0;
        NSString *p = [NSString stringWithUTF8String:(const char *)pathbuf];
        NSData *d = [NSData dataWithContentsOfFile:p];
        imgPasteOK = d.length > 0u && [[NSFileManager defaultManager] fileExistsAtPath:p];
        CHECK(imgPasteOK, "pasted image temp path missing/empty: %s", p ? p.UTF8String : "");
        [[NSFileManager defaultManager] removeItemAtPath:[p stringByDeletingLastPathComponent] error:nil];
    }

    // File URL provider paste.
    NSString *srcFile = [NSTemporaryDirectory() stringByAppendingPathComponent:@"bk-pidek-src\nfile.txt"];
    [[@"hello paste" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:srcFile atomically:YES];
    NSItemProvider *fileProvider = [[NSItemProvider alloc] init];
    [fileProvider registerFileRepresentationForTypeIdentifier:UTTypeFileURL.identifier fileOptions:NSItemProviderFileOptionOpenInPlace
                                                   visibility:NSItemProviderRepresentationVisibilityAll
                                                  loadHandler:^NSProgress *(void (^completion)(NSURL *url, BOOL coordinated, NSError *error)) {
        completion([NSURL fileURLWithPath:srcFile], NO, nil);
        return nil;
    }];
    PidekPasteItem *fileItem = [[PidekPasteItem alloc] init];
    fileItem.itemProvider = fileProvider;
    [pasteDel textPasteConfigurationSupporting:(id<UITextPasteConfigurationSupporting>)tv transformPasteItem:(id<UITextPasteItem>)fileItem];
    waited = 0.0;
    while (bk_dropped_paths_count(win) == 0u && waited < 2.0) { pump(0.05); waited += 0.05; }
    got = bk_take_dropped_paths(win, pathbuf, sizeof(pathbuf) - 1u);
    CHECK(got > 0u && fileItem.noResult, "file paste dropped=%u noResult=%d", got, fileItem.noResult);
    BOOL filePasteOK = NO;
    if (got > 0u) {
        pathbuf[got] = 0;
        NSString *p = [NSString stringWithUTF8String:(const char *)pathbuf];
        NSData *d = [NSData dataWithContentsOfFile:p];
        filePasteOK = d.length > 0u;
        CHECK(filePasteOK, "pasted file temp path missing/empty: %s", p ? p.UTF8String : "");
        [[NSFileManager defaultManager] removeItemAtPath:[p stringByDeletingLastPathComponent] error:nil];
    }
    [[NSFileManager defaultManager] removeItemAtPath:srcFile error:nil];

    // Single-line text field with return key type 2 (RET_GOOGLE): submit b must be 1 (not alternate flag).
    sync_text_field(win, 9402u, BK_NTF_LIGHT_MODE, 2u, 17.0f, "Field", @"go", 300.0f, 36.0f);
    pump(0.1);
    UIView *tfView = findViewNamed(root, @"BKIOSHostedTextField");
    if (!tfView) { FAIL("BKIOSHostedTextField not mounted"); return; }
    UITextField *tf = (UITextField *)tfView;
    id<UITextFieldDelegate> tfDel = tf.delegate;
    BOOL tfReturn = [tfDel textFieldShouldReturn:tf];
    drainEventsText(win, kinds, bs, 64, &count);
    int sawTf = 0;
    for (int i = 0; i < count; i++) if (kinds[i] == BK_EV_NATIVE_TEXT_SUBMITTED) { sawTf++; CHECK(bs[i] == 1u, "RET_GOOGLE=2 single-line submit b=%u (must be 1, never alternate)", bs[i]); }
    CHECK(!tfReturn && sawTf == 1, "single-line return events=%d return=%d", sawTf, tfReturn);

    bk_native_text_sync(win, NULL, 0, NULL, 0, NULL, 0);
    pump(0.05);
    fprintf(stderr, "PIDEK_METRICS ios_text options=1 ret_google_alternate=0 shift_return_alternate=1 ime_guard=1 img_paste=%d file_paste=%d\n",
            imgPasteOK ? 1 : 0, filePasteOK ? 1 : 0);
}

// ---------------------------------------------------------------------------
// 5. Lightbox
// ---------------------------------------------------------------------------
static NSData *png_bytes(CGFloat r, CGFloat g, CGFloat b) {
    UIGraphicsImageRenderer *ren = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(48.0, 32.0)];
    return [ren PNGDataWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [[UIColor colorWithRed:r green:g blue:b alpha:1.0] setFill];
        [ctx fillRect:CGRectMake(0, 0, 48, 32)];
    }];
}
static void pack_paths(NSArray<NSString *> *paths, NSMutableData *out) {
    uint32_t count = (uint32_t)paths.count;
    uint8_t c[4] = { (uint8_t)(count & 0xFF), (uint8_t)((count >> 8) & 0xFF), (uint8_t)((count >> 16) & 0xFF), (uint8_t)((count >> 24) & 0xFF) };
    [out appendBytes:c length:4];
    for (NSString *p in paths) {
        NSData *d = [p dataUsingEncoding:NSUTF8StringEncoding];
        uint32_t n = (uint32_t)d.length;
        uint8_t l[4] = { (uint8_t)(n & 0xFF), (uint8_t)((n >> 8) & 0xFF), (uint8_t)((n >> 16) & 0xFF), (uint8_t)((n >> 24) & 0xFF) };
        [out appendBytes:l length:4];
        [out appendData:d];
    }
}

static UIViewController *top_controller(BkWindowSlot *slot) {
    UIViewController *root = slot->window.rootViewController ?: slot->canvas.window.rootViewController;
    UIViewController *top = root;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    return top;
}


static void test_italic_ios(void) {
    const uint8_t *text = (const uint8_t *)"Hamburgefonstiv 123";
    size_t len = strlen((const char *)text);
    float w[4] = {0, 0, 0, 0};
    float h = 0;
    for (uint32_t style = 0; style < 4u; style++) bk_text_measure(win, text, len, 24.0f, 400u, style, &w[style], &h);
    bk_text_truncation_cache_clear();
    uint32_t cuts[4] = {0, 0, 0, 0};
    for (uint32_t style = 0; style < 4u; style++) {
        cuts[style] = bk_text_truncate_bytes(win, text, len, 42.0f, 24.0f, 400u, style);
    }
    uint32_t entries = bk_text_truncation_cache_count();
    CHECK(entries == 4u, "iOS truncation cache entries=%u (want 4)", entries);
    CHECK(w[0] > 1.0f && w[1] > w[0] * 1.2f && w[3] > 1.0f && fabsf(w[3] - w[0]) > 0.01f,
          "iOS font style metrics invalid: %.2f %.2f %.2f %.2f", w[0], w[1], w[2], w[3]);
    fprintf(stderr, "PIDEK_METRICS ios_font truncation_cache_entries=%u widths=%.2f,%.2f,%.2f,%.2f cuts=%u,%u,%u,%u\n",
            entries, w[0], w[1], w[2], w[3], cuts[0], cuts[1], cuts[2], cuts[3]);
}

static void test_lightbox(void) {
    BkWindowSlot *slot = bk_slot_get(win);
    if (!slot || !slot->canvas) { FAIL("no canvas"); return; }
    NSString *p1 = [NSTemporaryDirectory() stringByAppendingPathComponent:@"bk-pidek-first\nimage.png"];
    NSString *p2 = [NSTemporaryDirectory() stringByAppendingPathComponent:@"bk-pidek-second.png"];
    [png_bytes(0.8, 0.2, 0.2) writeToFile:p1 atomically:YES];
    [png_bytes(0.2, 0.4, 0.9) writeToFile:p2 atomically:YES];
    NSArray<NSString *> *paths = @[p1, p2];
    NSMutableData *buf = [NSMutableData data];
    pack_paths(paths, buf);
    bk_lightbox_show(win, (const uint8_t *)buf.bytes, buf.length, 0u);
    pump(0.35);
    UIViewController *vc = top_controller(slot);
    CHECK([NSStringFromClass(vc.class) isEqualToString:@"BKIOSPictureViewerViewController"], "lightbox not presented: %s", NSStringFromClass(vc.class).UTF8String);
    CHECK([[vc.view accessibilityValue] isEqualToString:@"Image 1 of 2"], "VoiceOver value = %s", [vc.view.accessibilityValue description].UTF8String);
    double waited = 0.0;
    while (![[vc valueForKey:@"bkImageLoaded"] boolValue] && waited < 3.0) { pump(0.05); waited += 0.05; }
    UIImageView *iv = [vc valueForKey:@"bkImageView"];
    CHECK([[vc valueForKey:@"bkImageLoaded"] boolValue] && iv.image != nil, "image did not load asynchronously");
    NSArray<UIKeyCommand *> *cmds = [(id)vc keyCommands];
    BOOL hasEsc = NO, hasSpace = NO, hasL = NO, hasR = NO;
    for (UIKeyCommand *cmd in cmds) {
        if ([cmd.input isEqualToString:UIKeyInputEscape]) hasEsc = YES;
        if ([cmd.input isEqualToString:@" "]) hasSpace = YES;
        if ([cmd.input isEqualToString:UIKeyInputLeftArrow]) hasL = YES;
        if ([cmd.input isEqualToString:UIKeyInputRightArrow]) hasR = YES;
    }
    CHECK(hasEsc && hasSpace && hasL && hasR, "keyCommands missing Escape/Space/arrows");
    [(id)vc bkKeyNext];
    pump(0.15);
    CHECK([[(id)vc bkCounterText] isEqualToString:@"Image 2 of 2"], "next counter = %s", [[(id)vc bkCounterText] UTF8String]);
    [(id)vc bkKeyPrev];
    pump(0.15);
    CHECK([[(id)vc bkCounterText] isEqualToString:@"Image 1 of 2"], "prev counter = %s", [[(id)vc bkCounterText] UTF8String]);
    [(id)vc bkDoubleTapAtPoint:CGPointMake(100.0, 120.0)];
    pump(0.05);
    CGFloat z1 = [(id)vc bkZoomScale];
    CHECK(z1 > 1.5, "double-tap zoom scale = %.2f", z1);
    [(id)vc bkDoubleTapAtPoint:CGPointMake(100.0, 120.0)];
    pump(0.05);
    CGFloat z2 = [(id)vc bkZoomScale];
    CHECK(fabs(z2 - 1.0) < 0.05, "double-tap zoom reset = %.2f", z2);
    [(id)vc bkTapAtPoint:CGPointMake(1.0, 1.0)];
    pump(0.35);
    CHECK(top_controller(slot) != vc, "backdrop tap did not dismiss viewer");
    // Reopen at index 1, then Escape/Space key action closes.
    bk_lightbox_show(0u, (const uint8_t *)buf.bytes, buf.length, 1u);  // the app's own window
    pump(0.3);
    UIViewController *vc2 = top_controller(slot);
    CHECK([NSStringFromClass(vc2.class) isEqualToString:@"BKIOSPictureViewerViewController"], "second lightbox missing");
    CHECK([[vc2.view accessibilityValue] isEqualToString:@"Image 2 of 2"], "VoiceOver value second = %s", [vc2.view.accessibilityValue description].UTF8String);
    [(id)vc2 bkKeyClose];
    pump(0.35);
    CHECK(top_controller(slot) != vc2, "key close did not dismiss viewer");
    [[NSFileManager defaultManager] removeItemAtPath:p1 error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:p2 error:nil];
    fprintf(stderr, "PIDEK_METRICS ios_lightbox voiceover=1 async_load=1 keycommands=4 next_prev=1 zoom=%.2f backdrop=1 escape=1\n", z1);
}

static void run_tests(void) {
    test_haptics();
    test_italic_ios();
    test_ios_menu_builder();
    test_context_menu_active_surface();
    test_pulse_grid();
    test_text_inputs();
    test_lightbox();
    fprintf(stderr, failures ? "PIDEK_PR1_IOS_FAIL: %d failures\n" : "ALL_PIDEK_PR1_IOS_PASSED\n", failures);
    fflush(stderr);
    _exit(failures ? 1 : 0);
}

uint64_t bk_ios_app_open(uint64_t handle) {
    win = handle;
    NSString *logPath = [NSUserDefaults.standardUserDefaults stringForKey:@"log"];
    if (logPath.length > 0u) {
        FILE *f = fopen(logPath.UTF8String, "w");
        if (f) { dup2(fileno(f), STDERR_FILENO); out = f; }
    }
    NSTimer *start = [NSTimer timerWithTimeInterval:1.2 repeats:NO block:^(NSTimer *t) {
        (void)t;
        run_tests();
    }];
    [[NSRunLoop mainRunLoop] addTimer:start forMode:NSRunLoopCommonModes];
    return appHandle;
}
uint32_t bk_ios_app_tick(uint64_t app, uint64_t handle, double now) {
    (void)app; (void)handle; (void)now;
    return 0u;
}
void bk_ios_app_close(uint64_t app) { (void)app; }
EOF

SDK="$(xcrun --sdk macosx --show-sdk-path)"
ISDK="$SDK/System/iOSSupport"
FRAMEWORKS=()
for f in UIKit Network Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVKit AudioToolbox \
         UniformTypeIdentifiers UserNotifications ImageIO CoreMedia MediaPlayer Security LocalAuthentication CoreHaptics \
         SafariServices PhotosUI Photos StoreKit; do FRAMEWORKS+=(-framework "$f"); done
xcrun --sdk macosx clang -target arm64-apple-ios26.0-macabi -std=gnu23 -fobjc-arc -O2 -Wno-deprecated-declarations -Wno-unused-command-line-argument \
    -isystem "$ISDK/usr/include" -iframework "$ISDK/System/Library/Frameworks" -L"$ISDK/usr/lib" \
    -I"$KIT/mac" -I"$ROOT/scripts/tiled-jumps" \
    "$TMP/harness.m" "$KIT/ios/bloodkit_uikit.m" "$KIT/mac/bloodkit_metal.m" "$KIT/mac/bloodkit_audio.m" \
    "$KIT/mac/bloodkit_path.m" "$KIT/mac/bloodkit_net.m" \
    "${FRAMEWORKS[@]}" -o "$APP/Contents/MacOS/PidekIOS"
codesign -s - -f "$APP" 2>/dev/null

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.bloodkit.pidesk-pr1-test</string>
  <key>CFBundleExecutable</key><string>PidekIOS</string>
  <key>CFBundleName</key><string>PidekIOS</string>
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
PLIST
codesign -s - -f "$APP" 2>/dev/null

source "$ROOT/scripts/lib-catalyst.sh"
run_catalyst_log "$APP" "$TMP/ios.log" 90 'ALL_PIDEK_PR1_IOS_PASSED$' 'PIDEK_PR1_IOS_FAIL' \
    -log "$TMP/ios.log" -ApplePersistenceIgnoreState YES > "$TMP/run.out" 2>&1 || true
cat "$TMP/ios.log" 2>/dev/null || true
cat "$TMP/run.out" 2>/dev/null || true
if ! grep -q 'ALL_PIDEK_PR1_IOS_PASSED' "$TMP/ios.log" 2>/dev/null; then
    echo "PIDEK_PR1_IOS_FAIL: ios harness did not pass" >&2
    exit 1
fi
grep '^PIDEK_METRICS' "$TMP/ios.log" || true
echo "PIDEK_PR1_IOS_PASS"
