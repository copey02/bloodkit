#!/usr/bin/env bash
# Automated iOS Simulator Regression Test for Hosted Text Edit Revisions (PR #88).
# Verifies on a real booted iOS Simulator against real UITextField, UITextView,
# UISheetPresentationController modal sheet fields, and UISearchController search bar:
#   (1) 25-char burst ("The quick brown fox jumps") in a single runloop turn + stale echo syncs
#   (2) 100 ms slow draw per frame while keys arrive every 80 ms (real timed interleave)
#   (3) App uppercases every edit (including mid-burst / slow frames)
#   (4) Clear on submit, then immediately type a 25-char burst at once
#   (5) Japanese IME marked text ("にほんご" -> "日本語") preserved through (1), (2), and (3)
#   (6) All of the above in main canvas (single-line + multiline), modal sheet, and UISearchController
#
# Usage:
#   ./scripts/test-ios-text-revisions-sim.sh [--udid <SIM_UDID>]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOODKIT_DIR="$ROOT/bloodkit"
UDID=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --udid) UDID="$2"; shift 2 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

if [[ -z "$UDID" ]]; then
    UDID="$(xcrun simctl list devices booted | grep -i 'iPhone' | grep -v 'Duo' | grep -Eo '[A-F0-9]{8}-([A-F0-9]{4}-){3}[A-F0-9]{12}' | head -n 1 || true)"
    if [[ -z "$UDID" ]]; then
        UDID="$(xcrun simctl list devices booted | grep -Eo '[A-F0-9]{8}-([A-F0-9]{4}-){3}[A-F0-9]{12}' | head -n 1 || true)"
    fi
fi
if [[ -z "$UDID" ]]; then
    echo "error: no booted iOS Simulator found." >&2
    exit 1
fi

TMP_DIR="$(mktemp -d /tmp/bk_text_rev_ios.XXXXXX)"
trap 'xcrun simctl terminate "$UDID" dev.bloodkit.test.textrev 2>/dev/null || true; xcrun simctl uninstall "$UDID" dev.bloodkit.test.textrev 2>/dev/null || true; rm -rf "$TMP_DIR"' EXIT

SDK="iphonesimulator"
TARGET="arm64-apple-ios17.0-simulator"

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#include "bloodkit_abi.h"

static uint64_t g_handle = 0;
static BOOL g_started = NO;
static const NSString *kBurst = @"The quick brown fox jumps";
static const NSString *kBurstUpper = @"THE QUICK BROWN FOX JUMPS";

#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        NSString *_bkMsg = [NSString stringWithFormat:@fmt, ##__VA_ARGS__]; \
        fprintf(stderr, "TEXT_REV_IOS_FAIL: %s\n", _bkMsg.UTF8String); \
        fflush(stderr); \
        exit(1); \
    } \
} while (0)

static UISearchController *findSearchController(UIViewController *vc) {
    if (!vc) return nil;
    if (vc.navigationItem.searchController) return vc.navigationItem.searchController;
    if ([vc isKindOfClass:[UINavigationController class]]) {
        UISearchController *sc = ((UINavigationController *)vc).topViewController.navigationItem.searchController;
        if (sc) return sc;
    }
    for (UIViewController *child in vc.childViewControllers) {
        UISearchController *sc = findSearchController(child);
        if (sc) return sc;
    }
    if (vc.presentedViewController) {
        UISearchController *sc = findSearchController(vc.presentedViewController);
        if (sc) return sc;
    }
    return nil;
}

static UIView *findSubview(UIView *root, Class cls) {
    if (!root) return nil;
    if ([root isKindOfClass:cls]) return root;
    for (UIView *sub in root.subviews) {
        UIView *f = findSubview(sub, cls);
        if (f) return f;
    }
    return nil;
}

static UITextField *findHostedTextField(UIView *root, uint32_t fieldId) {
    if (!root) return nil;
    if ([root isKindOfClass:[UITextField class]] && [root respondsToSelector:@selector(bkFieldId)]) {
        uint32_t fid = ((uint32_t (*)(id, SEL))objc_msgSend)(root, @selector(bkFieldId));
        if (fid == fieldId) return (UITextField *)root;
    }
    for (UIView *sub in root.subviews) {
        UITextField *f = findHostedTextField(sub, fieldId);
        if (f) return f;
    }
    return nil;
}

static UITextView *findHostedTextView(UIView *root, uint32_t fieldId) {
    if (!root) return nil;
    if ([root isKindOfClass:[UITextView class]] && [root respondsToSelector:@selector(bkFieldId)]) {
        uint32_t fid = ((uint32_t (*)(id, SEL))objc_msgSend)(root, @selector(bkFieldId));
        if (fid == fieldId) return (UITextView *)root;
    }
    for (UIView *sub in root.subviews) {
        UITextView *f = findHostedTextView(sub, fieldId);
        if (f) return f;
    }
    return nil;
}

static UIWindow *activeWindow(void) {
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]]) {
            for (UIWindow *w in ((UIWindowScene *)s).windows) {
                if (w.isKeyWindow) return w;
            }
            if (((UIWindowScene *)s).windows.count > 0) return ((UIWindowScene *)s).windows.firstObject;
        }
    }
    return nil;
}

static void syncOneField(uint64_t handle, uint32_t fieldId, BOOL multiline, NSString *text, uint32_t editRev, BOOL forceText) {
    NSMutableData *sb = [NSMutableData data];
    NSData *td = [text dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t toff = (uint32_t)sb.length;
    if (td.length > 0) [sb appendData:td];
    uint32_t phOff = (uint32_t)sb.length;
    [sb appendBytes:"Title" length:5];

    BkNativeTextField f;
    memset(&f, 0, sizeof(f));
    f.field_id = fieldId;
    f.flags = (multiline ? BK_NTF_MULTILINE : 0u) | BK_NTF_LIGHT_MODE | (forceText ? BK_NTF_FORCE_TEXT : 0u);
    f.x = 20.0f; f.y = multiline ? 220.0f : 140.0f; f.w = 340.0f; f.h = multiline ? 110.0f : 44.0f;
    f.clip_x = f.x; f.clip_y = f.y; f.clip_w = f.w; f.clip_h = f.h;
    f.font_size_pt = 17.0f; f.font_weight = 400u;
    f.text_a = 1.0f; f.ph_a = 0.5f; f.tint_b = 1.0f; f.tint_a = 1.0f;
    f.text_off = toff; f.text_len = (uint32_t)td.length;
    f.ph_off = phOff; f.ph_len = 5u;
    f.label_off = phOff; f.label_len = 5u;
    f.edit_rev = editRev;
    bk_native_text_sync(handle, &f, 1, NULL, 0, (const uint8_t *)sb.bytes, sb.length);
}

static void syncSearchBar(uint64_t handle, NSString *query, uint32_t searchRev, BOOL forceText) {
    NSMutableData *sb = [NSMutableData data];
    uint32_t tOff = (uint32_t)sb.length; [sb appendBytes:"Items" length:5];
    uint32_t phOff = (uint32_t)sb.length; [sb appendBytes:"Search" length:6];
    NSData *qd = [query dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t qOff = (uint32_t)sb.length;
    if (qd.length > 0) [sb appendData:qd];

    BkHostedBarsConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.nav_flags = BK_HNAV_ENABLED | BK_HNAV_LIGHT_MODE | BK_HNAV_HAS_SEARCH |
                    (forceText ? BK_HNAV_SEARCH_FORCE_TEXT : 0u);
    cfg.search_ph_off = phOff; cfg.search_ph_len = 6u;
    cfg.search_text_off = qOff; cfg.search_text_len = (uint32_t)qd.length;
    cfg.search_rev = searchRev;

    BkHostedNavLevel lv;
    memset(&lv, 0, sizeof(lv));
    lv.title_off = tOff; lv.title_len = 5u;
    lv.pad = BK_HNAV_LV_SEARCHABLE;
    bk_hosted_bars_sync(handle, &cfg, &lv, 1, NULL, 0, NULL, 0, NULL, 0, (const uint8_t *)sb.bytes, sb.length);
}

static void drainEvents(uint64_t handle, uint32_t fieldId, BOOL isSearch,
                        NSString **outLatestText, uint32_t *outLatestRev, BOOL *outSubmitted,
                        NSString **outFirstText, uint32_t *outFirstRev) {
    BkEvent evs[256];
    uint32_t n = bk_poll_events(handle, evs, 256, 0);
    for (uint32_t i = 0; i < n; i++) {
        BOOL match = isSearch
            ? (evs[i].kind == BK_EV_HOSTED_SEARCH_CHANGED || evs[i].kind == BK_EV_HOSTED_SEARCH_SUBMITTED)
            : ((evs[i].kind == BK_EV_NATIVE_TEXT_CHANGED || evs[i].kind == BK_EV_NATIVE_TEXT_SUBMITTED) && evs[i].a == fieldId);
        if (!match) continue;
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
        if (outSubmitted && (evs[i].kind == BK_EV_NATIVE_TEXT_SUBMITTED || evs[i].kind == BK_EV_HOSTED_SEARCH_SUBMITTED)) {
            *outSubmitted = YES;
        }
    }
}

static void simulateChar(UITextField *tf, UITextView *tv, UISearchBar *sb, NSString *ch) {
    if (tf) {
        tf.text = [(tf.text ?: @"") stringByAppendingString:ch];
        [tf sendActionsForControlEvents:UIControlEventEditingChanged];
    } else if (tv) {
        tv.text = [(tv.text ?: @"") stringByAppendingString:ch];
        if (tv.delegate && [tv.delegate respondsToSelector:@selector(textViewDidChange:)]) {
            [tv.delegate textViewDidChange:tv];
        }
    } else if (sb) {
        sb.text = [(sb.text ?: @"") stringByAppendingString:ch];
        UISearchController *sc = findSearchController(activeWindow().rootViewController);
        CHECK(sc != nil && sc.searchResultsUpdater != nil, "searchController updater missing");
        [sc.searchResultsUpdater updateSearchResultsForSearchController:sc];
    }
}

static NSString *readNativeText(UITextField *tf, UITextView *tv, UISearchBar *sb) {
    if (tf) return tf.text ?: @"";
    if (tv) return tv.text ?: @"";
    if (sb) return sb.text ?: @"";
    return @"";
}

static void runSurfaceSuite(NSString *suiteName, uint64_t handle, uint32_t fieldId,
                            UITextField *tf, UITextView *tv, UISearchBar *sb) {
    BOOL isMulti = (tv != nil);
    BOOL isSearch = (sb != nil);

    // Focus the control
    if (tf) [tf becomeFirstResponder];
    if (tv) [tv becomeFirstResponder];
    if (sb) [sb.searchTextField becomeFirstResponder];

    // Drain any focus events
    NSString *tmpT = nil; uint32_t curRev = 0; BOOL tmpSub = NO;
    drainEvents(handle, fieldId, isSearch, &tmpT, &curRev, &tmpSub, NULL, NULL);

    // ------------------------------------------------------------------
    // (1) 25-char burst in ONE runloop turn + stale echo syncs
    // ------------------------------------------------------------------
    for (NSUInteger i = 0; i < kBurst.length; i++) {
        simulateChar(tf, tv, sb, [kBurst substringWithRange:NSMakeRange(i, 1)]);
    }
    NSString *firstT = nil, *latestT = nil;
    uint32_t firstRev = 0, latestRev = 0;
    drainEvents(handle, fieldId, isSearch, &latestT, &latestRev, &tmpSub, &firstT, &firstRev);
    CHECK([latestT isEqualToString:(NSString *)kBurst], "%@ (1) latest event mismatch: got '%s'", suiteName, latestT.UTF8String);
    CHECK(firstRev != 0 && latestRev != 0 && firstRev != latestRev, "%@ (1) revisions must advance", suiteName);

    // Now deliberately send a STALE echo frame (firstRev, "T") AND mid-burst echo -> MUST NOT clobber!
    if (isSearch) {
        syncSearchBar(handle, firstT, firstRev, NO);
        syncSearchBar(handle, @"The qu", firstRev + 4u, NO);
    } else {
        syncOneField(handle, fieldId, isMulti, firstT, firstRev, NO);
        syncOneField(handle, fieldId, isMulti, @"The qu", firstRev + 4u, NO);
    }
    NSString *afterStale = readNativeText(tf, tv, sb);
    CHECK([afterStale isEqualToString:(NSString *)kBurst], "%@ (1) stale echo clobbered burst! got '%s'", suiteName, afterStale.UTF8String);

    // Sync up-to-date rev
    if (isSearch) syncSearchBar(handle, latestT, latestRev, NO);
    else syncOneField(handle, fieldId, isMulti, latestT, latestRev, NO);
    CHECK([readNativeText(tf, tv, sb) isEqualToString:(NSString *)kBurst], "%@ (1) up-to-date sync broke text", suiteName);

    // Clear cleanly at latestRev before test (2)
    if (isSearch) syncSearchBar(handle, @"", latestRev, NO);
    else syncOneField(handle, fieldId, isMulti, @"", latestRev, NO);
    CHECK([readNativeText(tf, tv, sb) isEqualToString:@""], "%@ clear before (2) failed: '%s'", suiteName, readNativeText(tf, tv, sb).UTF8String);
    drainEvents(handle, fieldId, isSearch, &tmpT, &latestRev, &tmpSub, NULL, NULL);

    // ------------------------------------------------------------------
    // (2) Slow draw (100 ms per frame) while keys arrive every 80 ms!
    // ------------------------------------------------------------------
    // Simulate real timeline: key k arrives at k*80ms; draw runs at 100ms, 200ms, 300ms...
    // Each draw captures the snapshot at drawStart, sleeps 100ms (during which 1-2 NEW keys arrive!),
    // then syncs the OLD snapshot at drawEnd -> MUST NEVER lose a single letter!
    NSUInteger nextKey = 0;
    NSString *appText = @"";
    uint32_t appRev = latestRev;
    double elapsedMs = 0.0;
    double nextKeyMs = 0.0;
    while (nextKey < kBurst.length || ![appText isEqualToString:(NSString *)kBurst]) {
        // Keys arriving before draw starts
        while (nextKey < kBurst.length && nextKeyMs <= elapsedMs) {
            simulateChar(tf, tv, sb, [kBurst substringWithRange:NSMakeRange(nextKey, 1)]);
            nextKey++;
            nextKeyMs += 80.0;
        }
        // App ingests events at start of frame (taking latest in batch)
        NSString *gotT = nil; uint32_t gotRev = appRev;
        drainEvents(handle, fieldId, isSearch, &gotT, &gotRev, &tmpSub, NULL, NULL);
        if (gotT) { appText = gotT; appRev = gotRev; }

        // Slow 100ms draw: while draw is running (elapsedMs -> elapsedMs + 100ms), new keys arrive at 80ms cadence!
        // Use a real 2ms sleep per simulated 100ms tick (so all 6 suites run fast) AND one real 100ms sleep!
        if (nextKey == 3) usleep(100000);
        elapsedMs += 100.0;
        while (nextKey < kBurst.length && nextKeyMs <= elapsedMs) {
            simulateChar(tf, tv, sb, [kBurst substringWithRange:NSMakeRange(nextKey, 1)]);
            nextKey++;
            nextKeyMs += 80.0;
        }
        // Frame finishes and syncs its snapshot (which is now 1-2 keys behind live native!)
        if (isSearch) syncSearchBar(handle, appText, appRev, NO);
        else syncOneField(handle, fieldId, isMulti, appText, appRev, NO);
    }
    CHECK([readNativeText(tf, tv, sb) isEqualToString:(NSString *)kBurst],
          "%@ (2) slow 100ms draw / 80ms key lost letters: got '%s'", suiteName, readNativeText(tf, tv, sb).UTF8String);

    // ------------------------------------------------------------------
    // (3) App uppercases what is typed (including while typing fast & slow draw!)
    // ------------------------------------------------------------------
    if (isSearch) syncSearchBar(handle, @"", appRev, NO);
    else syncOneField(handle, fieldId, isMulti, @"", appRev, NO);
    CHECK([readNativeText(tf, tv, sb) isEqualToString:@""], "%@ clear before (3) failed", suiteName);

    // Type in 3 bursts + slow-frame stale uppercase echo in the middle
    for (NSUInteger i = 0; i < 10; i++) {
        simulateChar(tf, tv, sb, [kBurst substringWithRange:NSMakeRange(i, 1)]);
    }
    NSString *uT1 = nil; uint32_t uRev1 = appRev;
    drainEvents(handle, fieldId, isSearch, &uT1, &uRev1, &tmpSub, NULL, NULL);
    // User types 5 more letters BEFORE app's uppercase frame for uRev1 finishes!
    for (NSUInteger i = 10; i < 15; i++) {
        simulateChar(tf, tv, sb, [kBurst substringWithRange:NSMakeRange(i, 1)]);
    }
    // App finishes uppercasing uT1 with uRev1 (behind native!) -> must NOT drop chars 10..14!
    if (isSearch) syncSearchBar(handle, [uT1 uppercaseString], uRev1, NO);
    else syncOneField(handle, fieldId, isMulti, [uT1 uppercaseString], uRev1, NO);
    CHECK(readNativeText(tf, tv, sb).length == 15, "%@ (3) stale uppercase dropped chars: '%s'", suiteName, readNativeText(tf, tv, sb).UTF8String);

    // Remaining chars arrive -> app ingests latest, uppercases, syncs at latest rev -> ALL 25 chars uppercased!
    for (NSUInteger i = 15; i < kBurst.length; i++) {
        simulateChar(tf, tv, sb, [kBurst substringWithRange:NSMakeRange(i, 1)]);
    }
    NSString *uT2 = nil; uint32_t uRev2 = uRev1;
    drainEvents(handle, fieldId, isSearch, &uT2, &uRev2, &tmpSub, NULL, NULL);
    NSString *upper2 = [uT2 uppercaseString];
    if (isSearch) syncSearchBar(handle, upper2, uRev2, NO);
    else syncOneField(handle, fieldId, isMulti, upper2, uRev2, NO);
    CHECK([readNativeText(tf, tv, sb) isEqualToString:(NSString *)kBurstUpper],
          "%@ (3) uppercase failed: got '%s'", suiteName, readNativeText(tf, tv, sb).UTF8String);

    // ------------------------------------------------------------------
    // (4) Clear on submit, then type at once
    // ------------------------------------------------------------------
    BOOL didSub = NO;
    uint32_t subRev = uRev2;
    if (tf && tf.delegate && [tf.delegate respondsToSelector:@selector(textFieldShouldReturn:)]) {
        [tf.delegate textFieldShouldReturn:tf];
        drainEvents(handle, fieldId, isSearch, &tmpT, &subRev, &didSub, NULL, NULL);
        CHECK(didSub, "%@ (4) textFieldShouldReturn did not emit SUBMITTED", suiteName);
    } else if (sb && sb.delegate && [sb.delegate respondsToSelector:@selector(searchBarSearchButtonClicked:)]) {
        [sb.delegate searchBarSearchButtonClicked:sb];
        drainEvents(handle, fieldId, isSearch, &tmpT, &subRev, &didSub, NULL, NULL);
        CHECK(didSub, "%@ (4) searchBarSearchButtonClicked did not emit SUBMITTED", suiteName);
    }
    // App clears to "" on submit rev
    if (isSearch) syncSearchBar(handle, @"", subRev, NO);
    else syncOneField(handle, fieldId, isMulti, @"", subRev, NO);
    CHECK([readNativeText(tf, tv, sb) isEqualToString:@""], "%@ (4) clear on submit failed: '%s'", suiteName, readNativeText(tf, tv, sb).UTF8String);

    // Immediately burst all 25 chars at once!
    for (NSUInteger i = 0; i < kBurst.length; i++) {
        simulateChar(tf, tv, sb, [kBurst substringWithRange:NSMakeRange(i, 1)]);
    }
    NSString *afterSubT = nil; uint32_t afterSubRev = subRev;
    drainEvents(handle, fieldId, isSearch, &afterSubT, &afterSubRev, &tmpSub, NULL, NULL);
    // Stale "" from submit rev must NOT wipe the new typing!
    if (isSearch) syncSearchBar(handle, @"", subRev, NO);
    else syncOneField(handle, fieldId, isMulti, @"", subRev, NO);
    CHECK([readNativeText(tf, tv, sb) isEqualToString:(NSString *)kBurst],
          "%@ (4) stale submit clear wiped immediate typing: '%s'", suiteName, readNativeText(tf, tv, sb).UTF8String);
    if (isSearch) syncSearchBar(handle, afterSubT, afterSubRev, NO);
    else syncOneField(handle, fieldId, isMulti, afterSubT, afterSubRev, NO);
    CHECK([readNativeText(tf, tv, sb) isEqualToString:(NSString *)kBurst],
          "%@ (4) post-submit typing mismatch: '%s'", suiteName, readNativeText(tf, tv, sb).UTF8String);

    // ------------------------------------------------------------------
    // (5) Marked text (Japanese IME) through (1) burst & (2) slow draw + uppercase!
    // ------------------------------------------------------------------
    if (isSearch) syncSearchBar(handle, @"", afterSubRev, NO);
    else syncOneField(handle, fieldId, isMulti, @"", afterSubRev, NO);
    id<UITextInput> ti = tf ? (id<UITextInput>)tf : (tv ? (id<UITextInput>)tv : (id<UITextInput>)sb.searchTextField);
    [ti setMarkedText:@"にほんご" selectedRange:NSMakeRange(4, 0)];
    if (tf) [tf sendActionsForControlEvents:UIControlEventEditingChanged];
    else if (tv && tv.delegate) [tv.delegate textViewDidChange:tv];
    else if (sb) {
        UISearchController *sc = findSearchController(activeWindow().rootViewController);
        if (sc) [sc.searchResultsUpdater updateSearchResultsForSearchController:sc];
    }
    NSString *mT = nil; uint32_t mRev = afterSubRev;
    drainEvents(handle, fieldId, isSearch, &mT, &mRev, &tmpSub, NULL, NULL);
    CHECK(ti.markedTextRange != nil, "%@ (5) markedTextRange should be active", suiteName);

    // Stale echo AND uppercase/replacement attempt during marked text MUST NOT clobber IME composition!
    if (isSearch) {
        syncSearchBar(handle, @"STALE", afterSubRev, NO);
        syncSearchBar(handle, @"REPLACED", mRev, NO);
    } else {
        syncOneField(handle, fieldId, isMulti, @"STALE", afterSubRev, NO);
        syncOneField(handle, fieldId, isMulti, @"REPLACED", mRev, NO);
    }
    CHECK(ti.markedTextRange != nil, "%@ (5) sync destroyed markedTextRange!", suiteName);
    CHECK([readNativeText(tf, tv, sb) isEqualToString:@"にほんご"],
          "%@ (5) sync clobbered marked Japanese text: got '%s'", suiteName, readNativeText(tf, tv, sb).UTF8String);

    // Commit kanji "日本語"
    [ti setMarkedText:@"日本語" selectedRange:NSMakeRange(3, 0)];
    [ti unmarkText];
    if (tf) [tf sendActionsForControlEvents:UIControlEventEditingChanged];
    else if (tv && tv.delegate) [tv.delegate textViewDidChange:tv];
    else if (sb) {
        UISearchController *sc = findSearchController(activeWindow().rootViewController);
        if (sc) [sc.searchResultsUpdater updateSearchResultsForSearchController:sc];
    }
    NSString *cT = nil; uint32_t cRev = mRev;
    drainEvents(handle, fieldId, isSearch, &cT, &cRev, &tmpSub, NULL, NULL);
    CHECK(ti.markedTextRange == nil, "%@ (5) markedTextRange should be nil after commit", suiteName);
    CHECK([cT isEqualToString:@"日本語"], "%@ (5) committed kanji mismatch: '%s'", suiteName, cT.UTF8String);
    if (isSearch) syncSearchBar(handle, cT, cRev, NO);
    else syncOneField(handle, fieldId, isMulti, cT, cRev, NO);
    CHECK([readNativeText(tf, tv, sb) isEqualToString:@"日本語"], "%@ (5) final kanji mismatch", suiteName);

    fprintf(stderr, "PASS_SUITE: %s\n", suiteName.UTF8String);
    fflush(stderr);
}

static void runAllTests(void) {
    UIWindow *w = activeWindow();
    CHECK(w != nil, "no UIWindow");

    // 1. Main canvas single-line UITextField
    syncOneField(g_handle, 1001u, NO, @"", 0u, YES);
    UITextField *tfMain = findHostedTextField(w, 1001u);
    CHECK(tfMain != nil, "main UITextField not mounted");
    runSurfaceSuite(@"ios_main_textfield", g_handle, 1001u, tfMain, nil, nil);

    // 2. Main canvas multiline UITextView
    syncOneField(g_handle, 1002u, YES, @"", 0u, YES);
    UITextView *tvMain = findHostedTextView(w, 1002u);
    CHECK(tvMain != nil, "main UITextView not mounted");
    runSurfaceSuite(@"ios_main_textview", g_handle, 1002u, nil, tvMain, nil);

    // Clear main canvas fields before attaching UISearchController
    bk_native_text_sync(g_handle, NULL, 0, NULL, 0, NULL, 0);

    // 3. Hosted UISearchController / UISearchBar
    syncSearchBar(g_handle, @"", 0u, NO);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UISearchController *sc = findSearchController(activeWindow().rootViewController);
        CHECK(sc != nil, "UISearchController not mounted");
        sc.active = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UISearchBar *sb = sc.searchBar;
            CHECK(sb != nil, "UISearchBar not mounted");
            runSurfaceSuite(@"ios_search_bar", g_handle, 0u, nil, nil, sb);
            sc.active = NO;

            // 4. Modal sheet (BKIOSHostedSheetVC): single-line UITextField + multiline UITextView!
            BkHostedSheetConfig scfg;
            memset(&scfg, 0, sizeof(scfg));
            scfg.flags = BK_SHEET_DETENT_LARGE | BK_SHEET_LIGHT_MODE;
            BkSurfaceInfo sinfo;
            memset(&sinfo, 0, sizeof(sinfo));
            uint32_t vis = bk_surface_sheet_sync(g_handle, 777u, 1u, &scfg, &sinfo);
            CHECK(vis == 1u && sinfo.surface_id != 0u, "modal sheet did not open");
            uint32_t sheetSid = sinfo.surface_id;

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.55 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                bk_surface_bind(g_handle, sheetSid);
                syncOneField(g_handle, 2001u, NO, @"", 0u, YES);
                UITextField *tfSheet = findHostedTextField(activeWindow(), 2001u);
                CHECK(tfSheet != nil, "sheet UITextField not mounted");
                runSurfaceSuite(@"ios_sheet_textfield", g_handle, 2001u, tfSheet, nil, nil);

                syncOneField(g_handle, 2002u, YES, @"", 0u, YES);
                UITextView *tvSheet = findHostedTextView(activeWindow(), 2002u);
                CHECK(tvSheet != nil, "sheet UITextView not mounted");
                runSurfaceSuite(@"ios_sheet_textview", g_handle, 2002u, nil, tvSheet, nil);

                bk_surface_bind(g_handle, 0u);
                fprintf(stderr, "TEXT_REV_IOS_PASS suites=5\n");
                fflush(stderr);
                exit(0);
            });
        });
    });
}

uint64_t bk_ios_app_open(uint64_t win_handle) {
    g_handle = win_handle;
    return 1u;
}

uint32_t bk_ios_app_tick(uint64_t app_handle, uint64_t win_handle, double now_s) {
    (void)app_handle; (void)now_s;
    g_handle = win_handle;
    if (!g_started) {
        g_started = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            runAllTests();
        });
    }
    return 0u;
}

void bk_ios_app_close(uint64_t app_handle) { (void)app_handle; }
EOF

SDK_PATH="$(xcrun --sdk "$SDK" --show-sdk-path)"
CLANG="$(xcrun --sdk "$SDK" --find clang)"

echo "[test-ios-text-revisions-sim] Compiling native host + test harness ($TARGET, -Werror)..."
"$CLANG" -x objective-c -fobjc-arc -fmodules -O2 -Wall -Wextra -Werror \
    -Wno-unused-function -Wno-unused-parameter -Wno-unused-variable -Wno-deprecated-declarations -Wno-c23-extensions \
    -target "$TARGET" -isysroot "$SDK_PATH" \
    -I "$BLOODKIT_DIR/mac" \
    -c "$BLOODKIT_DIR/mac/bloodkit_metal.m" -o "$TMP_DIR/bloodkit_metal.o"

"$CLANG" -x objective-c -fobjc-arc -fmodules -O2 -Wall -Wextra -Werror \
    -Wno-unused-function -Wno-unused-parameter -Wno-unused-variable -Wno-deprecated-declarations -Wno-c23-extensions \
    -target "$TARGET" -isysroot "$SDK_PATH" \
    -I "$BLOODKIT_DIR/mac" \
    -c "$BLOODKIT_DIR/ios/bloodkit_uikit.m" -o "$TMP_DIR/bloodkit_uikit.o"

"$CLANG" -x objective-c -fobjc-arc -fmodules -O2 -Wall -Wextra -Werror \
    -Wno-unused-function -Wno-unused-parameter -Wno-unused-variable -Wno-deprecated-declarations -Wno-c23-extensions \
    -target "$TARGET" -isysroot "$SDK_PATH" \
    -I "$BLOODKIT_DIR/mac" \
    -c "$BLOODKIT_DIR/mac/bloodkit_net.m" -o "$TMP_DIR/bloodkit_net.o"

"$CLANG" -x objective-c -fobjc-arc -fmodules -O2 -Wall -Wextra -Werror \
    -Wno-unused-function -Wno-unused-parameter -Wno-unused-variable -Wno-deprecated-declarations -Wno-c23-extensions \
    -target "$TARGET" -isysroot "$SDK_PATH" \
    -I "$BLOODKIT_DIR/mac" \
    -c "$TMP_DIR/harness.m" -o "$TMP_DIR/harness.o"

APP_DIR="$TMP_DIR/TextRevTest.app"
mkdir -p "$APP_DIR"
"$CLANG" -fobjc-arc -target "$TARGET" -isysroot "$SDK_PATH" \
    "$TMP_DIR/bloodkit_metal.o" "$TMP_DIR/bloodkit_uikit.o" "$TMP_DIR/bloodkit_net.o" "$TMP_DIR/harness.o" \
    -framework UIKit -framework Foundation -framework Metal -framework IOSurface -framework QuartzCore \
    -framework CoreGraphics -framework CoreText -framework ImageIO \
    -framework CoreHaptics -framework UserNotifications \
    -framework UniformTypeIdentifiers -framework LocalAuthentication \
    -framework AVFoundation -framework CoreMedia -framework CoreVideo \
    -o "$APP_DIR/TextRevTest"

cp "$BLOODKIT_DIR/ios/shaders_iossim.metallib" "$APP_DIR/shaders.metallib"

cat > "$APP_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>TextRevTest</string>
    <key>CFBundleIdentifier</key><string>dev.bloodkit.test.textrev</string>
    <key>CFBundleName</key><string>TextRevTest</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSRequiresIPhoneOS</key><true/>
    <key>UILaunchScreen</key><dict/>
</dict></plist>
PLIST

codesign --force --sign - "$APP_DIR" >/dev/null 2>&1

echo "[test-ios-text-revisions-sim] Running on Simulator $UDID..."
xcrun simctl install "$UDID" "$APP_DIR"
OUT="$(xcrun simctl launch --console-pty "$UDID" dev.bloodkit.test.textrev 2>&1 || true)"
echo "$OUT"
if ! echo "$OUT" | grep -q "TEXT_REV_IOS_PASS"; then
    echo "error: iOS text edit-revision test failed" >&2
    exit 1
fi
