// Included by each host after its platform-specific bk_clipboard_string().
#import <os/lock.h>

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
