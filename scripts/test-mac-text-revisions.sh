#!/usr/bin/env bash
# Automated macOS Native Regression Test for Hosted Text Edit Revisions (PR #88).
# Verifies live against real AppKit NSTextField, NSSearchField, and NSSearchToolbarItem:
#   (1) 25-char burst ("The quick brown fox jumps") in a single runloop turn + stale echo syncs
#   (2) 100 ms slow draw per frame while keys arrive every 80 ms
#   (3) App uppercases every edit (including during slow frames / stale echoes)
#   (4) Clear on submit, then immediately type a 25-char burst at once
#   (5) Japanese IME marked text ("にほんご" -> "日本語") preserved through (1), (2), and (3)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOODKIT_DIR="$ROOT/bloodkit"
TMP_DIR="$(mktemp -d /tmp/bk_text_rev_mac.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#include "bloodkit_abi.h"

static const NSString *kBurst = @"The quick brown fox jumps";
static const NSString *kBurstUpper = @"THE QUICK BROWN FOX JUMPS";

#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        NSString *_bkMsg = [NSString stringWithFormat:@fmt, ##__VA_ARGS__]; \
        fprintf(stderr, "TEXT_REV_MAC_FAIL: %s\n", _bkMsg.UTF8String); \
        fflush(stderr); \
        exit(1); \
    } \
} while (0)

static NSTextField *findHostedField(NSView *root) {
    if (!root) return nil;
    if ([root isKindOfClass:[NSTextField class]]) return (NSTextField *)root;
    for (NSView *sub in root.subviews) {
        NSTextField *f = findHostedField(sub);
        if (f) return f;
    }
    return nil;
}

static void syncHostedField(uint64_t handle, uint32_t fieldId, BOOL isSearch, NSString *text, uint32_t editRev, BOOL forceText) {
    NSMutableData *sb = [NSMutableData data];
    NSData *td = [text dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t toff = (uint32_t)sb.length;
    if (td.length > 0) [sb appendData:td];
    uint32_t phOff = (uint32_t)sb.length;
    [sb appendBytes:"Title" length:5];

    BkNativeTextField f;
    memset(&f, 0, sizeof(f));
    f.field_id = fieldId;
    f.flags = BK_NTF_LIGHT_MODE | (isSearch ? BK_NTF_SEARCH : 0u) | (forceText ? BK_NTF_FORCE_TEXT : 0u);
    f.x = 20.0f; f.y = 80.0f; f.w = 260.0f; f.h = 28.0f;
    f.clip_x = f.x; f.clip_y = f.y; f.clip_w = f.w; f.clip_h = f.h;
    f.font_size_pt = 13.0f; f.font_weight = 400u;
    f.text_a = 1.0f; f.ph_a = 0.5f; f.tint_b = 1.0f; f.tint_a = 1.0f;
    f.text_off = toff; f.text_len = (uint32_t)td.length;
    f.ph_off = phOff; f.ph_len = 5u;
    f.label_off = phOff; f.label_len = 5u;
    f.edit_rev = editRev;
    bk_native_text_sync(handle, &f, 1, NULL, 0, (const uint8_t *)sb.bytes, sb.length);
}

static void syncToolbarSearch(uint64_t handle, uint32_t itemId, NSString *query, uint32_t editRev, BOOL forceText) {
    NSMutableData *sb = [NSMutableData data];
    uint32_t tOff = (uint32_t)sb.length; [sb appendBytes:"Test" length:4];
    uint32_t lOff = (uint32_t)sb.length; [sb appendBytes:"Search" length:6];
    NSString *packed = [NSString stringWithFormat:@"Search\t%@", query ?: @""];
    NSData *pd = [packed dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t pOff = (uint32_t)sb.length;
    if (pd.length > 0) [sb appendData:pd];

    BkMacToolbarConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.flags = BK_MTB_ENABLED;
    cfg.title_off = tOff; cfg.title_len = 4u;

    BkMacToolbarItem it;
    memset(&it, 0, sizeof(it));
    it.item_id = itemId;
    it.kind = BK_MTB_ITEM_SEARCH;
    it.flags = forceText ? BK_MTB_IFLAG_FORCE_VALUE : 0u;
    it.label_off = lOff; it.label_len = 6u;
    it.tooltip_off = lOff; it.tooltip_len = 6u;
    it.items_off = pOff; it.items_len = (uint32_t)pd.length;
    it.preferred_w = 210.0f;
    it.edit_rev = editRev;
    bk_mac_toolbar_sync(handle, &cfg, &it, 1, NULL, 0, (const uint8_t *)sb.bytes, sb.length);
}

static void drainMacEvents(uint64_t handle, uint32_t fieldId,
                           NSString **outLatestText, uint32_t *outLatestRev, BOOL *outSubmitted,
                           NSString **outFirstText, uint32_t *outFirstRev) {
    BkEvent evs[256];
    uint32_t n = bk_poll_events(handle, evs, 256, 0);
    for (uint32_t i = 0; i < n; i++) {
        if ((evs[i].kind != BK_EV_NATIVE_TEXT_CHANGED && evs[i].kind != BK_EV_NATIVE_TEXT_SUBMITTED) ||
            evs[i].a != fieldId) {
            continue;
        }
        char buf[1024];
        uint32_t cp = bk_event_text_copy(handle, evs[i].text_off, evs[i].text_len, (uint8_t *)buf, sizeof(buf) - 1);
        buf[cp] = '\0';
        NSString *txt = [NSString stringWithUTF8String:buf] ?: @"";
        uint32_t rev = evs[i].c & BK_NTF_POLL_REV_MASK;
        if (outFirstText && !*outFirstText) {
            *outFirstText = txt;
            if (outFirstRev) *outFirstRev = rev;
        }
        if (outLatestText) *outLatestText = txt;
        if (outLatestRev && rev != 0u) *outLatestRev = rev;
        if (outSubmitted && evs[i].kind == BK_EV_NATIVE_TEXT_SUBMITTED) *outSubmitted = YES;
    }
}

static void simMacChar(NSTextField *tf, NSString *ch) {
    NSText *ed = tf.currentEditor;
    NSString *cur = (ed && ed.string) ? ed.string : (tf.stringValue ?: @"");
    NSString *next = [cur stringByAppendingString:ch];
    tf.stringValue = next;
    if (ed) ed.string = next;
    if (tf.delegate && [tf.delegate respondsToSelector:@selector(controlTextDidChange:)]) {
        NSNotification *n = [NSNotification notificationWithName:NSControlTextDidChangeNotification object:tf];
        [tf.delegate controlTextDidChange:n];
    }
}

static NSString *readMacText(NSTextField *tf) {
    NSText *ed = tf.currentEditor;
    return (ed && ed.string) ? ed.string : (tf.stringValue ?: @"");
}

static void runMacSuite(NSString *suiteName, uint64_t handle, uint32_t fieldId,
                        NSTextField *tf, BOOL isToolbar, BOOL isSearch) {
    NSWindow *win = tf.window;
    CHECK(win != nil, "%@ missing window", suiteName);
    [win makeFirstResponder:tf];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];

    NSString *tmpT = nil; uint32_t curRev = 0; BOOL tmpSub = NO;
    drainMacEvents(handle, fieldId, &tmpT, &curRev, &tmpSub, NULL, NULL);

    // (1) 25-char burst in ONE runloop turn + stale echo syncs
    for (NSUInteger i = 0; i < kBurst.length; i++) {
        simMacChar(tf, [kBurst substringWithRange:NSMakeRange(i, 1)]);
    }
    NSString *firstT = nil, *latestT = nil;
    uint32_t firstRev = 0, latestRev = 0;
    drainMacEvents(handle, fieldId, &latestT, &latestRev, &tmpSub, &firstT, &firstRev);
    CHECK([latestT isEqualToString:(NSString *)kBurst], "%@ (1) latest mismatch: '%s'", suiteName, latestT.UTF8String);
    CHECK(firstRev != 0 && latestRev != 0 && firstRev != latestRev, "%@ (1) revisions must advance", suiteName);

    if (isToolbar) {
        syncToolbarSearch(handle, fieldId, firstT, firstRev, NO);
        syncToolbarSearch(handle, fieldId, @"The qu", firstRev + 4u, NO);
    } else {
        syncHostedField(handle, fieldId, isSearch, firstT, firstRev, NO);
        syncHostedField(handle, fieldId, isSearch, @"The qu", firstRev + 4u, NO);
    }
    CHECK([readMacText(tf) isEqualToString:(NSString *)kBurst], "%@ (1) stale echo clobbered burst: '%s'", suiteName, readMacText(tf).UTF8String);

    if (isToolbar) syncToolbarSearch(handle, fieldId, @"", latestRev, NO);
    else syncHostedField(handle, fieldId, isSearch, @"", latestRev, NO);
    CHECK([readMacText(tf) isEqualToString:@""], "%@ clear before (2) failed: '%s'", suiteName, readMacText(tf).UTF8String);
    drainMacEvents(handle, fieldId, &tmpT, &latestRev, &tmpSub, NULL, NULL);

    // (2) Slow 100 ms draw / 80 ms per key
    NSUInteger nextKey = 0;
    NSString *appText = @"";
    uint32_t appRev = latestRev;
    double elapsedMs = 0.0, nextKeyMs = 0.0;
    while (nextKey < kBurst.length || ![appText isEqualToString:(NSString *)kBurst]) {
        while (nextKey < kBurst.length && nextKeyMs <= elapsedMs) {
            simMacChar(tf, [kBurst substringWithRange:NSMakeRange(nextKey, 1)]);
            nextKey++; nextKeyMs += 80.0;
        }
        NSString *gotT = nil; uint32_t gotRev = appRev;
        drainMacEvents(handle, fieldId, &gotT, &gotRev, &tmpSub, NULL, NULL);
        if (gotT) { appText = gotT; appRev = gotRev; }
        if (nextKey == 3) usleep(100000);
        elapsedMs += 100.0;
        while (nextKey < kBurst.length && nextKeyMs <= elapsedMs) {
            simMacChar(tf, [kBurst substringWithRange:NSMakeRange(nextKey, 1)]);
            nextKey++; nextKeyMs += 80.0;
        }
        if (isToolbar) syncToolbarSearch(handle, fieldId, appText, appRev, NO);
        else syncHostedField(handle, fieldId, isSearch, appText, appRev, NO);
    }
    CHECK([readMacText(tf) isEqualToString:(NSString *)kBurst], "%@ (2) slow draw lost letters: '%s'", suiteName, readMacText(tf).UTF8String);

    // (3) App uppercases what is typed (including stale uppercase echo mid-burst!)
    if (isToolbar) syncToolbarSearch(handle, fieldId, @"", appRev, NO);
    else syncHostedField(handle, fieldId, isSearch, @"", appRev, NO);
    for (NSUInteger i = 0; i < 10; i++) simMacChar(tf, [kBurst substringWithRange:NSMakeRange(i, 1)]);
    NSString *uT1 = nil; uint32_t uRev1 = appRev;
    drainMacEvents(handle, fieldId, &uT1, &uRev1, &tmpSub, NULL, NULL);
    for (NSUInteger i = 10; i < 15; i++) simMacChar(tf, [kBurst substringWithRange:NSMakeRange(i, 1)]);
    if (isToolbar) syncToolbarSearch(handle, fieldId, [uT1 uppercaseString], uRev1, NO);
    else syncHostedField(handle, fieldId, isSearch, [uT1 uppercaseString], uRev1, NO);
    CHECK(readMacText(tf).length == 15, "%@ (3) stale uppercase dropped chars: '%s'", suiteName, readMacText(tf).UTF8String);

    for (NSUInteger i = 15; i < kBurst.length; i++) simMacChar(tf, [kBurst substringWithRange:NSMakeRange(i, 1)]);
    NSString *uT2 = nil; uint32_t uRev2 = uRev1;
    drainMacEvents(handle, fieldId, &uT2, &uRev2, &tmpSub, NULL, NULL);
    if (isToolbar) syncToolbarSearch(handle, fieldId, [uT2 uppercaseString], uRev2, NO);
    else syncHostedField(handle, fieldId, isSearch, [uT2 uppercaseString], uRev2, NO);
    CHECK([readMacText(tf) isEqualToString:(NSString *)kBurstUpper], "%@ (3) uppercase failed: '%s'", suiteName, readMacText(tf).UTF8String);

    // (4) Clear on submit, then type at once
    BOOL didSub = NO;
    uint32_t subRev = uRev2;
    if (tf.delegate && [tf.delegate respondsToSelector:@selector(control:textView:doCommandBySelector:)]) {
        NSTextView *tvEd = [tf.currentEditor isKindOfClass:[NSTextView class]] ? (NSTextView *)tf.currentEditor : nil;
        [tf.delegate control:tf textView:tvEd doCommandBySelector:@selector(insertNewline:)];
        drainMacEvents(handle, fieldId, &tmpT, &subRev, &didSub, NULL, NULL);
        CHECK(didSub, "%@ (4) insertNewline did not emit SUBMITTED", suiteName);
    }
    if (isToolbar) syncToolbarSearch(handle, fieldId, @"", subRev, NO);
    else syncHostedField(handle, fieldId, isSearch, @"", subRev, NO);
    CHECK([readMacText(tf) isEqualToString:@""], "%@ (4) clear on submit failed", suiteName);
    for (NSUInteger i = 0; i < kBurst.length; i++) simMacChar(tf, [kBurst substringWithRange:NSMakeRange(i, 1)]);
    NSString *postT = nil; uint32_t postRev = subRev;
    drainMacEvents(handle, fieldId, &postT, &postRev, &tmpSub, NULL, NULL);
    if (isToolbar) syncToolbarSearch(handle, fieldId, @"", subRev, NO);
    else syncHostedField(handle, fieldId, isSearch, @"", subRev, NO);
    CHECK([readMacText(tf) isEqualToString:(NSString *)kBurst], "%@ (4) stale submit clear wiped typing: '%s'", suiteName, readMacText(tf).UTF8String);

    // (5) Marked text (Japanese IME) on NSTextView field editor!
    if (isToolbar) syncToolbarSearch(handle, fieldId, @"", postRev, NO);
    else syncHostedField(handle, fieldId, isSearch, @"", postRev, NO);
    [win makeFirstResponder:tf];
    NSText *fe = tf.currentEditor ?: [win fieldEditor:YES forObject:tf];
    CHECK([fe isKindOfClass:[NSTextView class]], "%@ (5) expected NSTextView field editor", suiteName);
    NSTextView *tvEd = (NSTextView *)fe;
    [tvEd setMarkedText:@"にほんご" selectedRange:NSMakeRange(4, 0) replacementRange:NSMakeRange(0, tvEd.string.length)];
    tf.stringValue = tvEd.string;
    if (tf.delegate && [tf.delegate respondsToSelector:@selector(controlTextDidChange:)]) {
        [tf.delegate controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:tf]];
    }
    NSString *mT = nil; uint32_t mRev = postRev;
    drainMacEvents(handle, fieldId, &mT, &mRev, &tmpSub, NULL, NULL);
    CHECK(tvEd.hasMarkedText, "%@ (5) hasMarkedText should be YES", suiteName);
    if (isToolbar) {
        syncToolbarSearch(handle, fieldId, @"STALE", postRev, NO);
        syncToolbarSearch(handle, fieldId, @"REPLACED", mRev, NO);
    } else {
        syncHostedField(handle, fieldId, isSearch, @"STALE", postRev, NO);
        syncHostedField(handle, fieldId, isSearch, @"REPLACED", mRev, NO);
    }
    CHECK(tvEd.hasMarkedText, "%@ (5) sync destroyed macOS marked text!", suiteName);
    CHECK([tvEd.string isEqualToString:@"にほんご"], "%@ (5) clobbered marked Japanese text: '%s'", suiteName, tvEd.string.UTF8String);

    [tvEd insertText:@"日本語" replacementRange:tvEd.markedRange];
    [tvEd unmarkText];
    tf.stringValue = tvEd.string;
    if (tf.delegate && [tf.delegate respondsToSelector:@selector(controlTextDidChange:)]) {
        [tf.delegate controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:tf]];
    }
    NSString *cT = nil; uint32_t cRev = mRev;
    drainMacEvents(handle, fieldId, &cT, &cRev, &tmpSub, NULL, NULL);
    CHECK(!tvEd.hasMarkedText && [cT isEqualToString:@"日本語"], "%@ (5) commit kanji mismatch: '%s'", suiteName, cT.UTF8String);

    fprintf(stderr, "PASS_SUITE: %s\n", suiteName.UTF8String);
    fflush(stderr);
}

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        const char *title = "MacTextRevTest";
        uint64_t h = bk_window_create((const uint8_t *)title, strlen(title), 600, 420, 400, 300, 0u, 0u);
        CHECK(h != 0, "bk_window_create failed");
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];

        NSWindow *win = [NSApp windows].firstObject;
        CHECK(win != nil, "no NSWindow");

        // 1. Hosted NSTextField
        syncHostedField(h, 3001u, NO, @"", 0u, YES);
        NSTextField *tf = findHostedField(win.contentView);
        CHECK(tf != nil, "hosted NSTextField not mounted");
        runMacSuite(@"mac_hosted_textfield", h, 3001u, tf, NO, NO);

        // 2. Hosted NSSearchField
        syncHostedField(h, 3002u, YES, @"", 0u, YES);
        NSTextField *sf = findHostedField(win.contentView);
        CHECK([sf isKindOfClass:[NSSearchField class]], "hosted NSSearchField not mounted");
        runMacSuite(@"mac_hosted_searchfield", h, 3002u, sf, NO, YES);

        // Clear hosted content fields
        bk_native_text_sync(h, NULL, 0, NULL, 0, NULL, 0);

        // 3. Hosted NSToolbar NSSearchToolbarItem
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [win setFrame:NSMakeRect(100, 100, 960, 480) display:YES];
        [win makeKeyAndOrderFront:nil];
        syncToolbarSearch(h, 4001u, @"", 0u, NO);
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
        NSSearchToolbarItem *tbItem = nil;
        for (NSToolbarItem *it in win.toolbar.items) {
            if ([it isKindOfClass:[NSSearchToolbarItem class]]) {
                tbItem = (NSSearchToolbarItem *)it;
                break;
            }
        }
        CHECK(tbItem != nil, "NSSearchToolbarItem not mounted");
        [tbItem beginSearchInteraction];
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
        NSSearchField *tbSearch = tbItem.searchField;
        CHECK(tbSearch != nil, "NSSearchToolbarItem searchField not mounted");
        if (!tbSearch.window) {
            // In headless non-bundled CLI runs, AppKit may defer NSToolbarView attachment
            // until the window becomes key; attach fallback view to exercise live field editor.
            [win.contentView addSubview:tbSearch];
        }
        runMacSuite(@"mac_toolbar_search", h, 4001u, tbSearch, YES, YES);

        bk_window_destroy(h);
        fprintf(stderr, "TEXT_REV_MAC_PASS suites=3\n");
        fflush(stderr);
    }
    return 0;
}
EOF

echo "[test-mac-text-revisions] Compiling native macOS host + test harness (-Werror)..."
clang -x objective-c -fobjc-arc -fmodules -O2 -Wall -Wextra -Werror \
    -Wno-unused-function -Wno-unused-parameter -Wno-unused-variable -Wno-deprecated-declarations -Wno-c23-extensions \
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
    -o "$TMP_DIR/mac_text_rev_test"

echo "[test-mac-text-revisions] Running live macOS test..."
OUT="$("$TMP_DIR/mac_text_rev_test" 2>&1 || true)"
echo "$OUT"
if ! echo "$OUT" | grep -q "TEXT_REV_MAC_PASS"; then
    echo "error: macOS text edit-revision test failed" >&2
    exit 1
fi
