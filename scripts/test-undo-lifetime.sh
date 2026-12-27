#!/usr/bin/env bash
# Real window slots and NSUndoManager, without creating a window, renderer or simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d /tmp/bk_undo.XXXXXX)"
trap 'rm -rf "$dir"' EXIT
cat > "$dir/undo.m" <<'OBJC'
#import <TargetConditionals.h>
#include <assert.h>
#if TARGET_OS_MACCATALYST
#define BK_IOS_NO_MAIN
#import "ios/bloodkit_uikit.m"
uint64_t bk_ios_app_open(uint64_t) { abort(); }
uint32_t bk_ios_app_tick(uint64_t, uint64_t, double) { abort(); }
void bk_ios_app_close(uint64_t) { abort(); }
#else
#import "mac/bloodkit_appkit.m"
#endif

static uint64_t newWindow(void) {
    BkWindowSlot *slot = bk_slot_alloc();
    assert(slot);
    slot->is_headless = YES;
    return slot->handle;
}

static void edit(uint64_t h, uint32_t aid) {
    assert(bk_undo_register_tracked(h, aid, (const uint8_t *)"Edit", 4));
}

static void checkEvent(uint64_t h, uint32_t aid, bool redo) {
    BkEvent e;
    assert(bk_poll_events(h, &e, 1, 0) == 1);
    assert(e.kind == BK_EV_UNDO && e.d == h && e.a == aid && e.b == redo);
}

static void checkLimit(uint64_t h) {
    bk_undo_set_levels_limit(h, 2);
    for (uint32_t i = 1; i <= 256; ++i) {
        edit(h, i);
        if (i > 2) assert(bk_undo_take_retired(h) == i - 2);
        assert(!bk_undo_take_retired(h));
    }
    assert(bk_undo_can_undo(h) && !bk_undo_can_redo(h));
    bk_undo_perform(h);
    bk_undo_perform(h);
    checkEvent(h, 256, false);
    checkEvent(h, 255, false);
    assert(!bk_undo_can_undo(h) && bk_undo_can_redo(h));
    bk_redo_perform(h);
    bk_redo_perform(h);
    checkEvent(h, 255, true);
    checkEvent(h, 256, true);
    assert(!bk_undo_take_retired(h));
    bk_undo_clear(h);
    assert(!bk_undo_can_undo(h) && !bk_undo_can_redo(h));
    uint32_t a = bk_undo_take_retired(h), b = bk_undo_take_retired(h);
    assert((a == 255 && b == 256) || (a == 256 && b == 255));
    assert(!bk_undo_take_retired(h));
}

static void checkBranch(uint64_t h) {
    bk_undo_set_levels_limit(h, 0);
    edit(h, 1);
    edit(h, 2);
    edit(h, 3);
    bk_undo_perform(h);
    bk_undo_perform(h);
    edit(h, 4);
    assert(!bk_undo_can_redo(h) && !bk_undo_take_retired(h));
    checkEvent(h, 3, false);
    assert(bk_undo_take_retired(h) == 3 && !bk_undo_take_retired(h));
    checkEvent(h, 2, false);
    assert(bk_undo_take_retired(h) == 2 && !bk_undo_take_retired(h));
    bk_undo_perform(h);
    bk_undo_perform(h);
    bk_undo_clear(h);
    assert(!bk_undo_take_retired(h));
    checkEvent(h, 4, false);
    assert(bk_undo_take_retired(h) == 4 && !bk_undo_take_retired(h));
    checkEvent(h, 1, false);
    assert(bk_undo_take_retired(h) == 1 && !bk_undo_take_retired(h));
}

int main(void) {
    @autoreleasepool {
        uint64_t h = newWindow(), sibling = newWindow();
        edit(sibling, 1);
        checkLimit(h);
        checkBranch(h);
        NSUndoManager *manager = bk_slot_get(h)->undo_mgr;
        [manager disableUndoRegistration];
        assert(!bk_undo_register_tracked(h, 1, NULL, 0));
        [manager enableUndoRegistration];
        bk_undo_register(h, 1, NULL, 0); // raw callers have no Blood payload to retire
        bk_undo_clear(h);
        assert(!bk_undo_take_retired(h));
        __weak NSUndoManager *weakManager = manager;
        manager = nil;
        edit(h, 1);
        bk_window_destroy(h);
        assert(!weakManager && !bk_slot_get(h));
        assert(!bk_undo_register_tracked(h, 2, NULL, 0));
        for (int i = 0; i < 12; ++i) {
            bk_undo_perform(sibling);
            checkEvent(sibling, 1, false);
            assert(!bk_undo_take_retired(sibling));
            bk_redo_perform(sibling);
            checkEvent(sibling, 1, true);
            assert(!bk_undo_take_retired(sibling));
        }
        bk_undo_perform(sibling);
        bk_redo_perform(sibling);
        [bk_slot_get(sibling)->undo_mgr removeAllActions];
        checkEvent(sibling, 1, false);
        assert(!bk_undo_take_retired(sibling));
        checkEvent(sibling, 1, true);
        assert(bk_undo_take_retired(sibling) == 1 && !bk_undo_take_retired(sibling));
        bk_window_destroy(sibling);
        puts(TARGET_OS_MACCATALYST ? "PASS UIKit (Mac Catalyst)" : "PASS AppKit");
    }
}
OBJC

sdk="$(xcrun --sdk macosx --show-sdk-path)"
flags=(-std=c23 -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions -Ibloodkit/mac -Ibloodkit
       "$dir/undo.m" bloodkit/mac/bloodkit_{metal,audio}.m)
for fw in Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVFAudio \
          UniformTypeIdentifiers UserNotifications ImageIO CoreMedia CoreVideo Security LocalAuthentication; do
    flags+=(-framework "$fw")
done
xcrun --sdk macosx clang "${flags[@]}" -framework AppKit -o "$dir/mac"
"$dir/mac"
xcrun --sdk macosx clang "${flags[@]}" -target arm64-apple-ios17.4-macabi \
    -isystem "$sdk/System/iOSSupport/usr/include" -iframework "$sdk/System/iOSSupport/System/Library/Frameworks" \
    -L"$sdk/System/iOSSupport/usr/lib" -framework UIKit -o "$dir/catalyst"
"$dir/catalyst"
