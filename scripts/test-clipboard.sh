#!/usr/bin/env bash
# Exercise the actual clipboard hosts and editor commands with only in-memory pasteboards.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d /tmp/bk_clipboard.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT
export BLOOD_CACHE_DIR="$tmp/blood-cache" # Blood rejects a cache inside the workspace
export BK_TEST_CLIPBOARD=0 # without a window BloodKit would not ask for the pasteboard, which is a fake one here
dir="$tmp/ws"
mkdir "$dir"
cp -R bloodkit "$dir/"
sed 's/members: .*/members: ["bloodkit"]/' workspace.blood > "$dir/workspace.blood"
cd "$dir"

# Substitute the class in the service includes, after the SDK headers are imported.
cat > bloodkit/mac/fake_pasteboard.h <<'OBJC'
static unsigned reads;
static NSString *contents;
@interface FakePasteboard : NSObject
@property(copy) NSString *string;
@end
@implementation FakePasteboard
+ (instancetype)generalPasteboard {
    static FakePasteboard *board;
    if (!board) board = [FakePasteboard new];
    return board;
}
- (NSString *)string {
    ++reads;
    NSString *snapshot = contents;
    contents = @"changed";
    return snapshot;
}
- (void)setString:(NSString *)s { contents = [s copy]; }
- (void)clearContents { self.string = nil; }
- (BOOL)setString:(NSString *)s forType:(NSString *)type { (void)type; self.string = s; return YES; }
- (NSString *)stringForType:(NSString *)type { (void)type; return self.string; }
@end

void bk_test_clipboard_reset(uint32_t empty) {
    contents = empty ? @"" : nil;
    reads = 0;
}
uint32_t bk_test_clipboard_reads(void) { return reads; }
OBJC
for file in bloodkit/mac/appkit/services_and_menus.inc bloodkit/ios/private/24_haptics_menus_and_panels.inc; do
    {
        echo '#include "fake_pasteboard.h"'
        echo '#define NSPasteboard FakePasteboard'
        echo '#define UIPasteboard FakePasteboard'
        cat "$file"
        echo '#undef UIPasteboard'
        echo '#undef NSPasteboard'
    } > fake.inc
    mv fake.inc "$file"
done

cat > clipboard.m <<'OBJC'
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

static uint64_t begin(NSString *text, uint32_t expected) {
    contents = text;
    reads = 0;
    uint32_t length = UINT32_MAX;
    uint64_t token = bk_clipboard_read_begin(&length);
    assert(reads == 1 && length == expected);
    assert((token != 0) == (expected != 0));
    return token;
}

static void roundTrip(size_t n) {
    @autoreleasepool {
        uint8_t *bytes = malloc(n), *out = malloc(n);
        memset(bytes, 'a', n);
        if (n == 8202) memcpy(bytes + 8191, "€", 3);
        if (n == 3) memcpy(bytes, "a\0b", 3);
        bk_clipboard_set_text(bytes, n);
        NSString *text = contents;
        assert(bk_clipboard_get_text(out, n) == n && !memcmp(out, bytes, n));
        memset(out, 0, n);
        uint64_t token = begin(text, (uint32_t)n);
        contents = @"changed";
        assert(bk_clipboard_read_finish(token, out, n) == n && !memcmp(out, bytes, n));
        assert(!bk_clipboard_read_finish(token, out, n) && reads == 1);
        free(bytes);
        free(out);
    }
}

int main(void) {
    @autoreleasepool {
        uint8_t out[8];
        for (unsigned empty = 0; empty <= 1; ++empty) {
            bk_test_clipboard_reset(empty);
            assert(!bk_clipboard_get_text(out, sizeof out));
            begin(empty ? @"" : nil, 0);
        }
        contents = @"short";
        assert(!bk_clipboard_get_text(NULL, sizeof out) && !bk_clipboard_get_text(out, 0));
        assert(bk_clipboard_get_text(out, 2) == 2 && !memcmp(out, "sh", 2));
        roundTrip(8192);
        roundTrip(8193);
        roundTrip(8202);
        roundTrip(65537);
        roundTrip(3);
        roundTrip(16 * 1024 * 1024);
        begin([@"" stringByPaddingToLength:16 * 1024 * 1024 + 1 withString:@"x" startingAtIndex:0], 0);

        uint64_t first = begin(@"first", 5);
        uint64_t second = begin(@"second", 6);
        assert(first != second);
        assert(bk_clipboard_read_finish(second, out, sizeof out) == 6 && !memcmp(out, "second", 6));
        assert(bk_clipboard_read_finish(first, out, sizeof out) == 5 && !memcmp(out, "first", 5));
        assert(!bk_clipboard_snapshots.count && reads == 1);

        contents = @"discard";
        reads = 0;
        uint64_t token = bk_clipboard_read_begin(NULL);
        assert(token && reads == 1);
        assert(!bk_clipboard_read_finish(token, NULL, 0));
        assert(!bk_clipboard_read_finish(token, out, sizeof out));
        token = begin(@"drop", 4);
        assert(!bk_clipboard_read_finish(token, NULL, 4));
        assert(!bk_clipboard_read_finish(token, out, sizeof out));
        token = begin(@"drop", 4);
        assert(!bk_clipboard_read_finish(token, out, 0));
        assert(!bk_clipboard_read_finish(token, out, sizeof out));
        token = begin(@"short", 5);
        memset(out, 0, sizeof out);
        assert(bk_clipboard_read_finish(token, out, 2) == 2 && !memcmp(out, "sh", 2) && !out[2]);
        assert(!bk_clipboard_read_finish(token, out, sizeof out));
        assert(!bk_clipboard_read_finish(0, out, sizeof out));
        assert(!bk_clipboard_read_finish(999999, out, sizeof out));
        assert(!bk_clipboard_snapshots.count && reads == 1);
        puts(TARGET_OS_MACCATALYST ? "CLIPBOARD_CATALYST_PASS" : "CLIPBOARD_MAC_PASS");
    }
}
OBJC
sdk="$(xcrun --sdk macosx --show-sdk-path)"
flags=(-std=c23 -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions -Ibloodkit/mac -Ibloodkit
       clipboard.m bloodkit/mac/bloodkit_{metal,audio}.m)
for fw in Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVFAudio \
          UniformTypeIdentifiers UserNotifications ImageIO CoreMedia CoreVideo Security LocalAuthentication; do
    flags+=(-framework "$fw")
done
xcrun --sdk macosx clang "${flags[@]}" -framework AppKit -o mac
./mac
xcrun --sdk macosx clang "${flags[@]}" -target "$(uname -m)-apple-ios17.4-macabi" \
    -isystem "$sdk/System/iOSSupport/usr/include" -iframework "$sdk/System/iOSSupport/System/Library/Frameworks" \
    -L"$sdk/System/iOSSupport/usr/lib" -framework UIKit -o catalyst
./catalyst

cat > bloodkit/src/clipboard_tests.blood <<'BLOOD'
namespace bloodkit

priv extern service ClipboardTest {
    fn reset(empty: u32) = "bk_test_clipboard_reset"
    fn reads() -> u32 = "bk_test_clipboard_reads"
}

test "clipboard_round_trip" {
    provide { BkHost, ClipboardTest } {
        for n in [8192u64, 8193u64, 8202u64, 65537u64, 3u64] {
            let bytes = Vec.zeroed_u8(n)
            for i in 0..n { bytes[i] = 97u8 }
            if n == 8202u64 {
                bytes[8191] = 0xE2u8
                bytes[8192] = 0x82u8
                bytes[8193] = 0xACu8
            }
            if n == 3u64 { bytes[1] = 0u8; bytes[2] = 98u8 }
            let original = bytes_to_str_lossy(bytes.view_of(), n)
            assert(original.len() == n)
            ClipboardTest.reset(0u32)
            let ed = TextEditorState.new(original, "", true)
            let _ = text_handle_cmd(mut ed, IME_CMD_SELECT_ALL, "")
            let cut = text_handle_cmd(mut ed, IME_CMD_CUT, "")
            assert(cut.changed && ed.text == "")
            if cut.copy_text is .Some(ct) { host_clipboard_set(ct) }
            let pasted = text_handle_cmd(mut ed, IME_CMD_PASTE, host_clipboard_get())
            assert(ClipboardTest.reads() == 1u32)
            assert(pasted.changed && ed.text == original)
            for cmd in [IME_CMD_UNDO, IME_CMD_REDO] {
                assert(text_handle_cmd(mut ed, cmd, "").changed && ed.text == "")
                assert(text_handle_cmd(mut ed, cmd, "").changed && ed.text == original)
            }
        }
    }
}

test "clipboard_empty_or_nontext" {
    provide { BkHost, ClipboardTest } {
        for empty in [0u32, 1u32] {
            ClipboardTest.reset(empty)
            let ed = TextEditorState.new("keep", "", false)
            let _ = text_handle_cmd(mut ed, IME_CMD_SELECT_ALL, "")
            let pasted = text_handle_cmd(mut ed, IME_CMD_PASTE, host_clipboard_get())
            assert(!pasted.changed && ed.text == "keep" && ClipboardTest.reads() == 1u32)
        }
    }
}
BLOOD
blood test bloodkit -k clipboard_
