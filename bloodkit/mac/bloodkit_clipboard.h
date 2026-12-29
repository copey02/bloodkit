// The clipboard of both hosts. Each defines the string in it and how to replace it.
#pragma once
#import <Foundation/Foundation.h>
#import <os/lock.h>
#include <stdatomic.h>
#include <stdlib.h>

static NSString *bk_clipboard_string(void);
static void bk_clipboard_put(NSString *s);

// The clipboard is the person's. A process that never had a window, such as `blood test` and `bk audit`, keeps what it copies
// to itself. `BK_TEST_CLIPBOARD=1` does that in an app with windows too, and `0` always takes the system's.
static _Atomic(BOOL) bk_clipboard_had_window;
static os_unfair_lock bk_own_clipboard_lock = OS_UNFAIR_LOCK_INIT;
static NSString *bk_own_clipboard;

static BOOL bk_clipboard_is_own(void) {
    static int forced;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *v = getenv("BK_TEST_CLIPBOARD");
        forced = !v || !*v ? 0 : (strcmp(v, "0") == 0 ? -1 : 1);
    });
    return forced ? forced > 0 : !bk_clipboard_had_window;
}

static void bk_own_clipboard_put(NSString *s) {
    os_unfair_lock_lock(&bk_own_clipboard_lock);
    bk_own_clipboard = [s copy];
    os_unfair_lock_unlock(&bk_own_clipboard_lock);
}

static NSString *bk_own_clipboard_string(void) {
    os_unfair_lock_lock(&bk_own_clipboard_lock);
    NSString *s = bk_own_clipboard;
    os_unfair_lock_unlock(&bk_own_clipboard_lock);
    return s;
}

static uint32_t bk_clipboard_copy(NSData *data, uint8_t *out_buf, size_t cap) {
    size_t n = out_buf ? MIN(data.length, MIN(cap, UINT32_MAX)) : 0;
    if (n > 0) memcpy(out_buf, data.bytes, n);
    return (uint32_t)n;
}

uint32_t bk_clipboard_get_text(uint8_t *out_buf, size_t cap) {
    if (!out_buf || !cap) return 0;
    @autoreleasepool {
        return bk_clipboard_copy([bk_clipboard_string() dataUsingEncoding:NSUTF8StringEncoding], out_buf, cap);
    }
}

// Keep paste permission prompts, encoding and large copies outside the lock.
static os_unfair_lock bk_clipboard_lock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSNumber *, NSData *> *bk_clipboard_snapshots;
static uint64_t bk_clipboard_token;

uint64_t bk_clipboard_read_begin(uint32_t *out_len) {
    @autoreleasepool {
        if (out_len) *out_len = 0;
        NSString *s = bk_clipboard_string();
        NSUInteger length = [s lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (!length || length > BK_CLIPBOARD_MAX_BYTES) return 0;
        NSData *data = [s dataUsingEncoding:NSUTF8StringEncoding];
        if (data.length != length) return 0;

        os_unfair_lock_lock(&bk_clipboard_lock);
        if (!bk_clipboard_snapshots) bk_clipboard_snapshots = [NSMutableDictionary new];
        do { ++bk_clipboard_token; } while (!bk_clipboard_token || bk_clipboard_snapshots[@(bk_clipboard_token)]);
        uint64_t token = bk_clipboard_token;
        bk_clipboard_snapshots[@(token)] = data;
        os_unfair_lock_unlock(&bk_clipboard_lock);
        if (out_len) *out_len = (uint32_t)length;
        return token;
    }
}

uint32_t bk_clipboard_read_finish(uint64_t token, uint8_t *out_buf, size_t cap) {
    if (!token) return 0;
    @autoreleasepool {
        os_unfair_lock_lock(&bk_clipboard_lock);
        NSData *data = bk_clipboard_snapshots[@(token)];
        [bk_clipboard_snapshots removeObjectForKey:@(token)];
        os_unfair_lock_unlock(&bk_clipboard_lock);
        return bk_clipboard_copy(data, out_buf, cap);
    }
}
