#!/usr/bin/env bash
# Check that keychain secrets and incoming URLs arrive whole. All SecItem calls go to an in-memory
# fake, so the real keychain is never touched.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d /tmp/bk_keychain_url.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT
export BLOOD_CACHE_DIR="$tmp/blood-cache" # Blood rejects a cache inside the workspace
dir="$tmp/ws"
mkdir "$dir"
cp -R bloodkit "$dir/"
sed 's/members: .*/members: ["bloodkit"]/' workspace.blood > "$dir/workspace.blood"
cd "$dir"

# Substitute the four calls in the service includes, after the SDK headers are imported.
cat > bloodkit/mac/fake_keychain.h <<'OBJC'
static NSMutableDictionary<NSString *, NSData *> *fakeItems;
static uint32_t fakeReads;
static NSString *fakeKey(CFDictionaryRef query) {
    NSDictionary *q = (__bridge NSDictionary *)query;
    return [NSString stringWithFormat:@"%@|%@", q[(__bridge id)kSecAttrService], q[(__bridge id)kSecAttrAccount]];
}
static NSData *fakeValue(CFDictionaryRef attrs) {
    return ((__bridge NSDictionary *)attrs)[(__bridge id)kSecValueData];
}
static OSStatus fakeSecItemUpdate(CFDictionaryRef query, CFDictionaryRef attrs) {
    if (!fakeItems[fakeKey(query)]) return errSecItemNotFound;
    fakeItems[fakeKey(query)] = fakeValue(attrs);
    return errSecSuccess;
}
static OSStatus fakeSecItemAdd(CFDictionaryRef attrs, CFTypeRef *result) {
    (void)result;
    if (!fakeItems) fakeItems = [NSMutableDictionary new];
    fakeItems[fakeKey(attrs)] = fakeValue(attrs);
    return errSecSuccess;
}
static OSStatus fakeSecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    ++fakeReads;
    NSData *value = fakeItems[fakeKey(query)];
    if (!value) return errSecItemNotFound;
    *result = CFBridgingRetain(value);
    return errSecSuccess;
}
static OSStatus fakeSecItemDelete(CFDictionaryRef query) {
    if (!fakeItems[fakeKey(query)]) return errSecItemNotFound;
    [fakeItems removeObjectForKey:fakeKey(query)];
    return errSecSuccess;
}

// Only the fake defines these, so the Blood tests cannot link against the real keychain.
uint32_t bk_test_keychain_reads(void) {
    uint32_t n = fakeReads;
    fakeReads = 0;
    return n;
}
uint32_t bk_test_keychain_holds(const uint8_t *bytes, size_t len) {
    return [fakeItems[@"service|account"] isEqualToData:[NSData dataWithBytes:bytes length:len]];
}
OBJC
for file in bloodkit/mac/appkit/system_services.inc bloodkit/ios/private/26_notifications_keychain_and_system.inc; do
    {
        echo '#include "fake_keychain.h"'
        for call in Add Update CopyMatching Delete; do echo "#define SecItem$call fakeSecItem$call"; done
        cat "$file"
        for call in Add Update CopyMatching Delete; do echo "#undef SecItem$call"; done
    } > fake.inc
    mv fake.inc "$file"
done

# NSURL percent-encodes non-ASCII text and cannot hold a lone surrogate, so hand the delegate a stand-in.
cat > bloodkit/mac/fake_url.h <<'OBJC'
@interface FakeURL : NSObject
@property(copy) NSString *absoluteString;
@end
@implementation FakeURL
@end
static id fakeURL(NSString *text) {
    FakeURL *url = [FakeURL new];
    url.absoluteString = text;
    return url;
}
OBJC

cat > host.m <<'OBJC'
#import <TargetConditionals.h>
#if TARGET_OS_MACCATALYST
#define HOST "catalyst"
#define BK_IOS_NO_MAIN
#import "ios/bloodkit_uikit.m"
uint64_t bk_ios_app_open(uint64_t) { abort(); }
uint32_t bk_ios_app_tick(uint64_t, uint64_t, double) { abort(); }
void bk_ios_app_close(uint64_t) { abort(); }
#else
#define HOST "mac"
#import "mac/bloodkit_appkit.m"
#endif
#include "fake_url.h"

static int failures;
// Say what differs, never the secret or the URL itself.
#define CHECK(ok, ...) do { \
    if (!(ok)) { ++failures; printf("FAIL " HOST " " __VA_ARGS__); putchar('\n'); } \
} while (0)

// ASCII filler of n UTF-8 bytes, with a three-byte euro sign starting one byte before `split`.
static NSString *filled(NSString *head, NSString *tail, size_t n, size_t split) {
    NSString *s = head;
    if (split) {
        s = [s stringByPaddingToLength:split - 1 withString:@"t" startingAtIndex:0];
        s = [s stringByAppendingString:@"€"];
    }
    s = [s stringByPaddingToLength:n - tail.length - (split ? 2 : 0) withString:@"t" startingAtIndex:0];
    s = [s stringByAppendingString:tail];
    if ([s lengthOfBytesUsingEncoding:NSUTF8StringEncoding] != n) abort();
    return s;
}

static uint32_t getSecret(const char *account, void *out, size_t cap) {
    return bk_keychain_get((const uint8_t *)"service", 7, (const uint8_t *)account, strlen(account), out, cap);
}

static uint32_t setSecret(const void *bytes, size_t n) {
    return bk_keychain_set((const uint8_t *)"service", 7, (const uint8_t *)"account", 7, bytes, n);
}

// host_keychain_get grows its buffer until the copied count is below the capacity.
static void keychain(size_t n, size_t split) {
    NSData *secret = [filled(@"", @"TAIL", n, split) dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *out = [NSMutableData dataWithLength:n + 1];
    CHECK(setSecret(secret.bytes, n), "keychain %zu: not stored", n);
    CHECK(getSecret("account", out.mutableBytes, n - 1) == n - 1, "keychain %zu: short buffer not filled", n);
    CHECK(getSecret("account", out.mutableBytes, n) == n, "keychain %zu: exact buffer not filled", n);
    uint32_t got = getSecret("account", out.mutableBytes, n + 1);
    CHECK(got == n && !memcmp(out.bytes, secret.bytes, n), "keychain %zu: received %u", n, got);
    CHECK(setSecret(out.bytes, got) && [fakeItems[@"service|account"] isEqualToData:secret],
          "keychain %zu: load then save changed the secret", n);
}

static void keychainEmpty(void) {
    uint8_t out[] = "keep";
    CHECK(!getSecret("missing", out, sizeof out), "keychain: missing secret");
    CHECK(setSecret("", 0), "keychain: empty secret not stored");
    CHECK(!getSecret("account", out, sizeof out) && !memcmp(out, "keep", 4), "keychain: empty secret");
    CHECK(!getSecret("account", NULL, 4) && !getSecret("account", out, 0), "keychain: no buffer");
    CHECK(bk_keychain_delete((const uint8_t *)"service", 7, (const uint8_t *)"account", 7) && !fakeItems.count,
          "keychain: delete");
}

#if TARGET_OS_MACCATALYST
@interface CountingCanvas : BKIOSCanvasView
#else
@interface CountingCanvas : BKCanvasView
#endif
@property unsigned wakes;
@end
@implementation CountingCanvas
- (void)requestDisplayLinkWake:(BOOL)immediate { (void)immediate; ++_wakes; }
@end

#if TARGET_OS_MACCATALYST
@interface FakeContext : NSObject
@property(strong) id URL;
@end
@implementation FakeContext
@end
#endif

// Through the delegate that receives URLs from the system. Returns how often it woke the canvas.
static unsigned deliver(BkWindowSlot *s, NSArray *urls) {
    CountingCanvas *canvas = s ? [CountingCanvas new] : nil;
    if (s) s->canvas = canvas;
#if TARGET_OS_MACCATALYST
    NSMutableSet *contexts = [NSMutableSet new];
    for (id url in urls) {
        FakeContext *context = [FakeContext new];
        context.URL = url;
        [contexts addObject:context];
    }
    [[BKIOSSceneDelegate new] bkDeliverURLContexts:contexts];
#else
    if (s) s->is_headless = NO;
    [[BKAppDelegate new] application:(id)[NSNull null] openURLs:urls];
    if (s) s->is_headless = YES;
#endif
    if (s) s->canvas = nil;
    return canvas.wakes;
}

static void expectNone(const char *what) {
    BkEvent e;
    CHECK(!bk_app_drain_events(&e, 1), "url %s: delivered an event", what);
}

static void expectURL(BkWindowSlot *s, NSString *url, const char *what) {
    NSData *utf8 = [url dataUsingEncoding:NSUTF8StringEncoding];
    BkEvent e = {0};
    if (bk_app_drain_events(&e, 1) != 1) {
        CHECK(false, "url %s: no event for %zu bytes", what, (size_t)utf8.length);
        return;
    }
    uint64_t handle = s ? s->handle : 0;
    CHECK(e.kind == BK_EV_OPEN_URL && e.d == handle, "url %s: kind %u for window %u", what, e.kind, e.d);
    NSMutableData *out = [NSMutableData dataWithLength:utf8.length + 1];
    uint32_t got = bk_event_text_copy(handle, e.text_off, e.text_len, out.mutableBytes, out.length);
    CHECK(got == utf8.length && !memcmp(out.bytes, utf8.bytes, utf8.length),
          "url %s: sent %zu bytes, received %u", what, (size_t)utf8.length, got);
}

static NSString *callback(size_t n, size_t split) {
    return filled(@"myapp://callback?code=OAUTH_SECRET", @"&state=ok", n, split);
}

static void urls(BkWindowSlot *s) {
    const size_t cases[][2] = {{4096, 0}, {4097, 0}, {6000, 0}, {65537, 0},
                               {4107, 4096}, {6000, 4096}, {65546, 65535}, {70000, 65535}};
    for (unsigned i = 0; i < sizeof cases / sizeof *cases; ++i) {
        NSString *url = callback(cases[i][0], cases[i][1]);
        unsigned wakes = deliver(s, @[cases[i][1] ? fakeURL(url) : [NSURL URLWithString:url]]);
        CHECK(!s || wakes, "url %zu: the window was not woken", cases[i][0]);
        expectURL(s, url, cases[i][1] ? "with a split character" : "in ASCII");
        expectNone("after the only one");
    }
}

static void refusedURLs(BkWindowSlot *s) {
    unichar surrogate = 0xd800;
    CHECK(!deliver(s, @[fakeURL(nil), fakeURL(@"")]), "url empty: woke the window");
    expectNone("empty");
    CHECK(!deliver(s, @[fakeURL([NSString stringWithCharacters:&surrogate length:1])]), "url invalid: woke the window");
    expectNone("that is not Unicode");

    NSString *normal = callback(4097, 0);
    NSString *largest = callback(BK_NATIVE_TEXT_MAX_BYTES, 0);
    NSString *oversized = callback(BK_NATIVE_TEXT_MAX_BYTES + 1, 0);
    CHECK(!deliver(s, @[fakeURL(oversized)]), "url oversized: woke the window");
    expectNone("over 16 MiB");
    // One refused URL does not take the others with it.
    CHECK(deliver(s, @[fakeURL(oversized), fakeURL(normal)]), "url mixed: the window was not woken");
    expectURL(s, normal, "beside an oversized one");
    expectNone("over 16 MiB beside a normal one");
    BkEvent idle;
    for (unsigned i = 0; i < BK_EVENT_TEXT_POLL_TTL; ++i) bk_ring_poll(s, &idle, 1);
    CHECK(!s->ev_text.total_bytes, "url: %zu bytes still retained", s->ev_text.total_bytes);

    deliver(s, @[fakeURL(largest)]);
    deliver(s, @[fakeURL(largest)]);
    CHECK(s->ev_text.total_bytes == BK_EVENT_TEXT_MAX_BYTES, "url: %zu bytes retained", s->ev_text.total_bytes);
    CHECK(!deliver(s, @[fakeURL(normal)]), "url over the budget: woke the window");
    expectURL(s, largest, "of 16 MiB");
    expectURL(s, largest, "of 16 MiB again");
    expectNone("over the 32 MiB budget");
    deliver(s, @[fakeURL(normal)]);
    expectURL(s, normal, "after draining");
    expectNone("after recovery");
}

int main(void) {
    @autoreleasepool {
        const size_t MiB16 = 16 * 1024 * 1024;
        const size_t sizes[] = {4095, 4096, 4097, 65537, MiB16 - 1, MiB16, MiB16 + 1};
        for (unsigned i = 0; i < sizeof sizes / sizeof *sizes; ++i) keychain(sizes[i], 0);
        keychain(4107, 4096);
        keychainEmpty();
#if !TARGET_OS_MACCATALYST
        urls(NULL); // a URL that opens the app arrives before its first window
#endif
        BkWindowSlot *s = bk_slot_alloc();
        urls(s);
        refusedURLs(s);
        printf("%s\n", failures ? "KEYCHAIN_AND_URL_FAIL " HOST : "KEYCHAIN_AND_URL_PASS " HOST);
        return failures != 0;
    }
}
OBJC
sdk="$(xcrun --sdk macosx --show-sdk-path)"
flags=(-std=c23 -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions -Ibloodkit/mac -Ibloodkit
       host.m bloodkit/mac/bloodkit_{metal,audio}.m)
for fw in Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVFAudio \
          UniformTypeIdentifiers UserNotifications ImageIO CoreMedia CoreVideo Security LocalAuthentication; do
    flags+=(-framework "$fw")
done

# The arguments are the host's name and what its clang command adds.
test_host() {
    local host="$1" status=0 drops
    shift
    xcrun --sdk macosx clang "${flags[@]}" "$@" -o "$host" || return 1
    # Not even linked: a call added to the hosts later must be faked here first.
    nm -u "$host" > "$host.imports" || return 1
    if grep SecItem "$host.imports"; then echo "FAIL $host: would call the real keychain"; return 1; fi
    "./$host" 2> "$host.log" || status=1
    # A lone surrogate, two oversized URLs and one over the retained budget
    drops="$(grep -c 'Dropped an incoming URL' "$host.log" || true)"
    if [[ "$drops" != 4 ]]; then echo "FAIL $host: logged $drops dropped URLs instead of 4"; status=1; fi
    if grep -qE 'myapp|OAUTH_SECRET|tttt|state=ok' "$host.log"; then echo "FAIL $host: a URL is in the log"; status=1; fi
    return "$status"
}

# The two hosts and the Blood tests, which have their own workspace, do not depend on each other.
mkdir blood
cp -R bloodkit workspace.blood blood/
test_host mac -framework AppKit > mac.out 2>&1 &
mac_job=$!
test_host catalyst -target "$(uname -m)-apple-ios17.4-macabi" \
    -isystem "$sdk/System/iOSSupport/usr/include" -iframework "$sdk/System/iOSSupport/System/Library/Frameworks" \
    -L"$sdk/System/iOSSupport/usr/lib" -framework UIKit > catalyst.out 2>&1 &
catalyst_job=$!

cd blood
cat >> bloodkit/mac/bloodkit_appkit.m <<'OBJC'

#include "fake_url.h"
void bk_test_open_url(uint64_t handle, const uint8_t *bytes, size_t len) {
    BkWindowSlot *slot = bk_slot_get(handle);
    slot->is_headless = NO; // the delegate looks for a real window
    NSString *text = [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding];
    [[BKAppDelegate new] application:(id)[NSNull null] openURLs:@[fakeURL(text)]];
    slot->is_headless = YES;
}
OBJC
cat > bloodkit/src/keychain_and_url_tests.blood <<'BLOOD'
namespace bloodkit

priv extern service KeychainUrlTest {
    fn reads() -> u32 = "bk_test_keychain_reads"
    fn holds(secret: [u8]) -> u32 = "bk_test_keychain_holds"
    fn open_url(handle: u64, url: [u8]) = "bk_test_open_url"
}

/// `n` bytes that end in `tail`, with a three-byte euro sign at `euro_at` unless it is 0.
priv fn kc_text(n: u64, euro_at: u64, tail: str) -> str {
    let bytes = Vec.zeroed_u8(n)
    for i in 0..n { bytes[i] = 97u8 }
    if euro_at > 0u64 {
        bytes[euro_at] = 0xE2u8
        bytes[euro_at + 1u64] = 0x82u8
        bytes[euro_at + 2u64] = 0xACu8
    }
    let t = std.bytes.of_str(tail)
    for i in 0..t.len() { bytes[n - t.len() + i] = t[i] }
    bytes_to_str_lossy(bytes.view_of(), n)
}

test "keychain_load_then_save_keeps_the_whole_secret" {
    provide { BkHost, KeychainUrlTest } {
        for (n, euro_at, reads) in [(4095u64, 0u64, 1u32), (4096u64, 0u64, 2u32), (4097u64, 0u64, 2u32),
                                    (4107u64, 4095u64, 2u32), (65537u64, 0u64, 6u32)] {
            let secret = kc_text(n, euro_at, "TAIL")
            assert(secret.len() == n)
            assert(host_keychain_set("service", "account", secret))
            let _ = KeychainUrlTest.reads()
            let loaded = host_keychain_get("service", "account") ?? ""
            assert(loaded == secret)
            assert(KeychainUrlTest.reads() == reads)
            assert(host_keychain_set("service", "account", loaded))
            assert(KeychainUrlTest.holds(std.bytes.of_str(secret).view_of()) == 1u32)
        }
    }
}

test "keychain_missing_or_empty_is_none" {
    provide { BkHost, KeychainUrlTest } {
        assert(host_keychain_get("service", "missing") is .None)
        assert(KeychainUrlTest.reads() == 1u32)
        assert(host_keychain_set("service", "account", ""))
        assert(host_keychain_get("service", "account") is .None)
        assert(host_keychain_delete("service", "account"))
        assert(host_keychain_get("service", "account") is .None)
    }
}

test "keychain_never_returns_a_prefix_at_the_limit" {
    provide { BkHost, KeychainUrlTest } {
        let limit = 16u64 * 1024u64 * 1024u64
        for n in [limit - 1u64, limit, limit + 1u64] {
            let secret = kc_text(n, 0u64, "TAIL")
            assert(host_keychain_set("service", "account", secret))
            let _ = KeychainUrlTest.reads()
            let loaded = host_keychain_get("service", "account")
            assert(KeychainUrlTest.reads() == 13u32)
            if n < limit { assert(loaded is .Some(got) && got == secret) } else { assert(loaded is .None) }
        }
    }
}

test "open_url_action_has_the_whole_url" {
    provide { BkHost, KeychainUrlTest } {
        let app = AppController.create(WindowConfig.headless("URLs", 200.0, 200.0))
        defer { window_destroy(app.win) }
        for (n, euro_at) in [(4096u64, 0u64), (4097u64, 0u64), (6000u64, 4095u64), (65546u64, 65534u64)] {
            let url = kc_text(n, euro_at, "&state=ok")
            KeychainUrlTest.open_url(app.win.handle, std.bytes.of_str(url).view_of())
            let opened: u32 = 0u32
            for ev in app_poll_events(0u32) {
                if ev.kind != EV_OPEN_URL { continue }
                opened = opened + 1u32
                let action = app_route_event(mut app, ev)
                assert(action.kind == ACTION_OPEN_URL)
                assert(action.text == url)
            }
            assert(opened == 1u32)
        }
    }
}
BLOOD
status=0
blood test bloodkit -k keychain_ -k open_url_action_ || status=1
wait "$mac_job" || status=1
wait "$catalyst_job" || status=1
cat ../mac.out ../catalyst.out
exit "$status"
