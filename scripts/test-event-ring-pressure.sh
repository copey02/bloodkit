#!/usr/bin/env bash
# Exercise both native queues with real window slots, without launching a simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d /tmp/bk_ring.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT
export BLOOD_CACHE_DIR="$tmp/blood-cache" # Blood rejects a cache inside the workspace
dir="$tmp/ws"
mkdir "$dir"
cat > "$dir/ring.m" <<'OBJC'
#import <TargetConditionals.h>
#include <assert.h>
#include "mac/bloodkit_internal.h"

// Count only ring allocations, including the replacement buffers during growth.
static int liveBuffers;
static void *ringAlloc(size_t bytes) {
    void *p = malloc(bytes);
    if (p) ++liveBuffers;
    return p;
}
static void ringFree(void *p) {
    if (p) --liveBuffers;
    free(p);
}
#define malloc ringAlloc
#define free ringFree
#include "mac/bloodkit_event_ring.h"
#undef free
#undef malloc

#if TARGET_OS_MACCATALYST
#define BK_IOS_NO_MAIN
#import "ios/bloodkit_uikit.m"
uint64_t bk_ios_app_open(uint64_t) { abort(); }
uint32_t bk_ios_app_tick(uint64_t, uint64_t, double) { abort(); }
void bk_ios_app_close(uint64_t) { abort(); }
#else
#import "mac/bloodkit_appkit.m"
#endif

static BkWindowSlot *openSlot(void) {
    BkWindowSlot *s = bk_slot_alloc();
    assert(s && !liveBuffers && s->ev_ring == s->ev_ring_inline && s->ev_cap == 512);
    assert(!s->ev_pushed && !s->ev_polled && s->ev_head == s->ev_tail);
    s->is_headless = YES;
    return s;
}

static BkEvent take(BkWindowSlot *s, uint32_t kind, uint32_t a) {
    BkEvent e;
    assert(bk_poll_events(s->handle, &e, 1, 0) == 1);
    assert(e.kind == kind && e.a == a);
    return e;
}

static void push(BkWindowSlot *s, uint32_t kind, uint32_t a) {
    bk_slot_push_event(s, (BkEvent){.kind = kind, .a = a});
}

static const BkEvent back = {.kind = BK_EV_HOSTED_NAV_ACTION, .b = 2, .mods = 71};

static void callbacks(BkWindowSlot *s, bool downloads) {
    BkEvent first[] = {back, {.kind = BK_EV_TEXTURE_LOADED, .a = 11}, {.kind = BK_EV_PANEL_RESULT, .b = 12},
                       {.kind = BK_EV_NET_DONE, .a = 13}, {.kind = BK_EV_MEDIA_COMMAND, .a = 14}};
    for (unsigned i = 0; i < 5; ++i) bk_slot_push_event(s, first[i]);
    for (unsigned i = 0; i < 511; ++i) {
        if (downloads) push(s, BK_EV_NET_DONE, 900 + i);
        else bk_slot_push_event(s, (BkEvent){.kind = BK_EV_NET_PROGRESS, .a = 900, .dx = i});
    }
#if TARGET_OS_MACCATALYST
    assert(!s->ev_polled && bk_event_is_unread(s, 1));
#endif
    unsigned total = downloads ? 516 : 6;
    for (unsigned start = 0; start < total; start += 64) {
        BkEvent events[64];
        unsigned n = bk_poll_events(s->handle, events, 64, 0);
        assert(n == (total - start < 64 ? total - start : 64));
        for (unsigned j = 0; j < n; ++j) {
            unsigned i = start + j;
            BkEvent e = events[j];
            if (i < 5) assert(e.kind == first[i].kind && e.a == first[i].a && e.b == first[i].b);
            else if (downloads) assert(e.kind == BK_EV_NET_DONE && e.a == 900 + i - 5);
            else assert(e.kind == BK_EV_NET_PROGRESS && e.a == 900 && e.dx == 510);
        }
#if TARGET_OS_MACCATALYST
        assert(!bk_event_is_unread(s, 1) && s->ev_polled == start + n);
#endif
    }
    assert(s->ev_head == s->ev_tail);
}

static void progress(BkWindowSlot *s) {
    for (unsigned i = 0; i < 1000; ++i) {
        bk_slot_push_event(s, (BkEvent){.kind = BK_EV_NET_PROGRESS, .a = i % 2, .dx = i, .dy = 1000});
        if (i == 0) bk_slot_push_event(s, back);
        if (i == 500) push(s, BK_EV_NET_DONE, 3);
    }
    assert(take(s, BK_EV_NET_PROGRESS, 0).dx == 998);
    assert(take(s, BK_EV_HOSTED_NAV_ACTION, 0).mods == 71);
    assert(take(s, BK_EV_NET_PROGRESS, 1).dx == 999);
    take(s, BK_EV_NET_DONE, 3);
    assert(s->ev_head == s->ev_tail);
}

static void frameEvents(BkWindowSlot *s) {
    push(s, BK_EV_FRAME_TICK, 1);
    push(s, BK_EV_RESIZE, 2);
    push(s, BK_EV_FRAME_TICK, 3);
    push(s, BK_EV_RESIZE, 4);
    push(s, BK_EV_KEY_DOWN, 5);
    push(s, BK_EV_FRAME_TICK, 6);
    take(s, BK_EV_FRAME_TICK, 3);
    take(s, BK_EV_RESIZE, 4);
    take(s, BK_EV_KEY_DOWN, 5);
    take(s, BK_EV_FRAME_TICK, 6);
    assert(s->ev_head == s->ev_tail);
}

static void interior(BkWindowSlot *s) {
    // Put two Back tokens on opposite sides of the oldest sample, across the wrap.
    for (unsigned i = 0; i < 511; ++i) push(s, BK_EV_SCROLL, i);
    BkEvent discard[511];
    assert(bk_poll_events(s->handle, discard, 511, 0) == 511);
    bk_slot_push_event(s, back);
    push(s, BK_EV_MAGNIFY, 1);
    bk_slot_push_event(s, back);
    push(s, BK_EV_SCROLL, 2);
    for (unsigned i = 0; i < 508; ++i) push(s, BK_EV_HOSTED_TAB_SELECTED, i);
    assert(s->ev_cap == 512 && s->ev_polled == 511);
#if TARGET_OS_MACCATALYST
    assert(bk_event_is_unread(s, 512) && !bk_event_is_unread(s, 513) && bk_event_is_unread(s, 514));
#endif
    take(s, BK_EV_HOSTED_NAV_ACTION, 0);
#if TARGET_OS_MACCATALYST
    assert(!bk_event_is_unread(s, 512) && bk_event_is_unread(s, 514));
#endif
    take(s, BK_EV_HOSTED_NAV_ACTION, 0);
    take(s, BK_EV_SCROLL, 2);
    for (unsigned i = 0; i < 508; ++i) take(s, BK_EV_HOSTED_TAB_SELECTED, i);
    assert(s->ev_head == s->ev_tail);
}

static void mixed(BkWindowSlot *s) {
    bk_slot_push_event(s, back);
#if TARGET_OS_MACCATALYST
    uint64_t token = s->ev_pushed;
#endif
    uint32_t durable[] = {BK_EV_NET_DONE, BK_EV_TEXTURE_LOADED, BK_EV_MEDIA_COMMAND, BK_EV_UNDO};
    for (unsigned i = 0; i < 4; ++i) {
        push(s, BK_EV_SCROLL, i);
        push(s, durable[i], i);
    }
    for (unsigned i = 0; i < 1000; ++i) {
        push(s, BK_EV_WAKE, i);
        push(s, TARGET_OS_MACCATALYST ? BK_EV_TOUCH_MOVED : BK_EV_MOUSE_MOVE, i);
        push(s, BK_EV_NET_PROGRESS, 1);
    }
#if TARGET_OS_MACCATALYST
    assert(!s->ev_polled && bk_event_is_unread(s, token));
#endif
    assert(!liveBuffers && s->ev_cap == 512);
    assert(take(s, BK_EV_HOSTED_NAV_ACTION, 0).b == 2);
#if TARGET_OS_MACCATALYST
    assert(!bk_event_is_unread(s, token));
#endif
    for (unsigned i = 0; i < 4; ++i) take(s, durable[i], i);
    BkEvent noise[512];
    assert(bk_poll_events(s->handle, noise, 512, 0) == 506);
}

static void wakes(BkWindowSlot *s) {
    for (unsigned i = 0; i < 511; ++i) push(s, BK_EV_WAKE, i);
    push(s, BK_EV_MEDIA_COMMAND, 7);
    bk_slot_push_event(s, back);
    // AppKit coalesces adjacent ordinary wakes. UIKit evicts just the first two.
    for (unsigned i = TARGET_OS_MACCATALYST ? 2 : 510; i < 511; ++i) take(s, BK_EV_WAKE, i);
    take(s, BK_EV_MEDIA_COMMAND, 7);
    assert(take(s, BK_EV_HOSTED_NAV_ACTION, 0).b == 2);
    assert(s->ev_head == s->ev_tail);
}

#if !TARGET_OS_MACCATALYST
// A fresh real tile pool requests a full fill with a zero band until its first Metal pass.
@interface PressurePool : BKTiledScrollPool
@end
@implementation PressurePool
- (uint32_t)checkNeedsFillForVisibleRect:(CGRect)rect contentSize:(CGSize)size scale:(CGFloat)scale
                                    velX:(float)vx velY:(float)vy outDirtyY0:(float *)lo outDirtyY1:(float *)hi {
    (void)rect; (void)size; (void)scale; (void)vx; (void)vy;
    *lo = 100; *hi = 300;
    return 1;
}
@end

@implementation BKCanvasView (PressureTest)
- (void)exerciseScrollWakes {
    BKMacHostedScrollEntry *entry = [BKMacHostedScrollEntry new];
    entry.scrollId = 42;
    entry.scrollView = [[BKMacHostedScrollView alloc] initWithFrame:NSMakeRect(0, 0, 200, 200)];
    entry.docView = [[BKMacHostedDocView alloc] initWithFrame:NSMakeRect(0, 0, 200, 2000)];
    entry.tilePool = [[PressurePool alloc] initWithContainerLayer:[CALayer layer]];
    entry.offsetY = -100;
    _hostedScrolls = [@{@42: entry} mutableCopy];
    [self onHostedScrollBoundsChanged:[NSNotification notificationWithName:NSViewBoundsDidChangeNotification
                                                                  object:entry.scrollView.contentView]];
    [self settleTileHitAxIfNeeded];
}
@end

static void scroll(BkWindowSlot *s) {
    bk_slot_push_event(s, back);
    for (unsigned i = 0; i < 510; ++i) push(s, BK_EV_SCROLL, i);
    BKCanvasView *view = [BKCanvasView new];
    view.bkHandle = s->handle;
    [view exerciseScrollWakes];
    take(s, BK_EV_HOSTED_NAV_ACTION, 0);
    for (unsigned i = 2; i < 510; ++i) take(s, BK_EV_SCROLL, i);
    BkEvent fill = take(s, BK_EV_WAKE, 42);
    assert(fill.b == 1 && fill.dx == 100 && fill.dy == 300);
    assert(take(s, BK_EV_WAKE, 0).b == 0);
    bk_slot_push_event(s, fill);
    push(s, BK_EV_WAKE, 9);
    assert(take(s, BK_EV_WAKE, 42).b == 1);
    assert(take(s, BK_EV_WAKE, 9).b == 0);
    assert(s->ev_head == s->ev_tail);
}
#endif

static void burst(BkWindowSlot *s) {
    // Force the first growth to copy across the inline wrap.
    for (unsigned i = 0; i < 100; ++i) push(s, BK_EV_SCROLL, i);
    BkEvent events[100];
    assert(bk_poll_events(s->handle, events, 100, 0) == 100);
    uint64_t h = s->handle;
    for (unsigned i = 0; i < 1199; ++i) {
        push(s, i % 2 ? BK_EV_TEXTURE_LOADED : BK_EV_NET_DONE, i);
        if (i == 510) push(s, BK_EV_SCROLL, 99); // all durable, must discard incoming noise
    }
    assert(liveBuffers == 1 && s->ev_cap == 2048);
    assert(bk_undo_register_tracked(h, 1200, NULL, 0));
    bk_undo_perform(h);
    bk_undo_clear(h);
    for (unsigned start = 0; start < 1200; start += 64) {
        assert(!bk_undo_take_retired(h));
#if !TARGET_OS_MACCATALYST
        assert(bk_slot_has_ready_events(s));
#endif
        unsigned n = bk_poll_events(h, events, 64, 0);
        assert(n == (start + 64 <= 1200 ? 64 : 1200 - start));
        for (unsigned j = 0; j < n; ++j) {
            unsigned i = start + j;
            if (i == 1199) assert(events[j].kind == BK_EV_UNDO && events[j].a == 1200);
            else assert(events[j].a == i && events[j].kind == (i % 2 ? BK_EV_TEXTURE_LOADED : BK_EV_NET_DONE));
        }
#if TARGET_OS_MACCATALYST
        assert(s->ev_polled == 100 + start + n);
#endif
    }
    assert(bk_undo_take_retired(h) == 1200 && s->ev_tail == s->ev_head);
    bk_slot_push_event(s, back); // destroy with unread work, then reuse the slot
}

static void limit(BkWindowSlot *s) {
    for (unsigned i = 0; i < 17000; ++i) push(s, BK_EV_TEXTURE_LOADED, i);
    push(s, BK_EV_MOUSE_MOVE, 0);
    assert(liveBuffers == 1 && s->ev_cap == BK_EVENT_RING_MAX_CAP);
    BkEvent batch[64];
    for (unsigned i = 17000 - 16384; i < 17000; i += 64) {
        assert(bk_poll_events(s->handle, batch, 64, 0) == 64);
        for (unsigned j = 0; j < 64; ++j) assert(batch[j].kind == BK_EV_TEXTURE_LOADED && batch[j].a == i + j);
    }
    assert(s->ev_head == s->ev_tail);
}

static void accessoryGenerations(BkWindowSlot *s) {
    uint64_t h = s->handle;
    assert(s->accessory_events.generation == 1 && !bk_accessory_generations(h));
    s->accessory_events.generation = UINT32_MAX;
    push(s, BK_EV_HOSTED_ACCESSORY_TAP, 1);
    bk_ring_bar_synced(s);
    assert(bk_accessory_generations(h) == ((1ull << 32) | UINT32_MAX));
    push(s, BK_EV_HOSTED_ACCESSORY_TAP, 2);
    bk_ring_bar_synced(s);
    // Overflow evicts the old press. Its binding can be retired even without a matching poll.
    for (unsigned i = 0; i < BK_EVENT_RING_MAX_CAP - 2; ++i) push(s, BK_EV_KEY_UP, i);
    assert(bk_accessory_generations(h) == ((2ull << 32) | 1u));
    assert(take(s, BK_EV_HOSTED_ACCESSORY_TAP, 2).c == 1);
    bk_ring_bar_synced(s);
    assert(bk_accessory_generations(h) == (2ull << 32));
    assert(!bk_accessory_generations(h));
}

static void durableState(void) {
    BkEvent states[] = {
        {.kind = BK_EV_RESIZE, .x = 852, .y = 393},
        {.kind = BK_EV_WAKE, .a = 42, .b = 1, .dx = 100, .dy = 300},
        {.kind = BK_EV_SCROLL, .a = 8}, {.kind = BK_EV_SCROLL, .a = 16},
        {.kind = BK_EV_SCROLL, .b = 8}, {.kind = BK_EV_SCROLL, .b = 16},
    };
    for (unsigned i = 0; i < sizeof states / sizeof *states; ++i) {
        BkEvent state = states[i];
        // Test eviction at the front and admission at both sides of the growth boundary.
        const unsigned prefixes[] = {0, 510, 511};
        for (unsigned k = 0; k < sizeof prefixes / sizeof *prefixes; ++k) {
            BkWindowSlot *s = openSlot();
            unsigned prefix = prefixes[k], downloads = prefix ? prefix : 511;
            if (!prefix) bk_slot_push_event(s, state);
            for (unsigned j = 0; j < downloads; ++j) push(s, BK_EV_NET_DONE, j);
            if (prefix) bk_slot_push_event(s, state);
            if (state.kind == BK_EV_SCROLL) push(s, BK_EV_FRAME_TICK, 0);
            BkEvent events[513];
            assert(bk_poll_events(s->handle, events, downloads + 1, 0) == downloads + 1);
            BkEvent e = events[prefix];
            assert(e.kind == state.kind && e.a == state.a && e.b == state.b);
            assert(e.x == state.x && e.y == state.y && e.dx == state.dx && e.dy == state.dy);
            for (unsigned j = 0; j < downloads; ++j) {
                e = events[j + (prefix == 0)];
                assert(e.kind == BK_EV_NET_DONE && e.a == j);
            }
            bk_window_destroy(s->handle);
        }
    }
}

static void pushText(BkWindowSlot *s, uint32_t kind, const void *bytes, uint32_t len) {
    BkEvent e = {.kind = kind, .b = 21};
    e.text_off = bk_slot_push_text(s, bytes, len, &e.text_len);
    assert(e.text_off && e.text_len == len);
    bk_slot_push_event(s, e);
}

static void checkText(uint64_t handle, BkEvent e, const void *expected, uint32_t len) {
    uint8_t buf[4096];
    assert(e.text_len == len && len <= sizeof buf);
    for (unsigned i = 0; i < 2; ++i) {
        assert(bk_event_text_copy(handle, e.text_off, len, buf, sizeof buf) == len);
        assert(!memcmp(buf, expected, len));
    }
}

static void textBurst(BkWindowSlot *s) {
    uint8_t a[128], b[128];
    memset(a, 'A', sizeof a);
    memset(b, 'B', sizeof b);
    pushText(s, BK_EV_ALERT_RESULT, a, sizeof a);
    for (unsigned i = 0; i < 600; ++i) pushText(s, BK_EV_NATIVE_TEXT_CHANGED, b, sizeof b);
    BkEvent events[64];
    assert(bk_poll_events(s->handle, events, 64, 0) == 64);
    assert(events[0].kind == BK_EV_ALERT_RESULT && events[0].b == 21);
    checkText(s->handle, events[0], a, sizeof a);
    checkText(s->handle, events[1], b, sizeof b);
}

static void urls(BkWindowSlot *s) {
    uint8_t url[128] = {0};
    for (unsigned i = 1; i <= 513; ++i) {
        snprintf((char *)url, sizeof url, "example://%03u", i);
        pushText(s, BK_EV_OPEN_URL, url, sizeof url);
    }
    for (unsigned i = 1; i <= 513; ++i) {
        snprintf((char *)url, sizeof url, "example://%03u", i);
        checkText(s->handle, take(s, BK_EV_OPEN_URL, 0), url, sizeof url);
    }
}

static void mergedPolls(BkWindowSlot *s) {
    uint8_t x[4096];
    memset(x, 'x', sizeof x);
    BkEvent first = {0}, batch[64];
    for (unsigned chunk = 0; chunk < 9; ++chunk) {
        if (!chunk) pushText(s, BK_EV_ALERT_RESULT, "SAVE", 4);
        else for (unsigned i = 0; i < 2; ++i) pushText(s, BK_EV_NATIVE_TEXT_CHANGED, x, sizeof x);
        for (unsigned i = chunk ? 2 : 1; i < 64; ++i) push(s, BK_EV_NET_DONE, i);
        assert(bk_app_poll_events(batch, 64, 0) == 64);
        if (!chunk) first = batch[0];
    }
    assert(first.kind == BK_EV_ALERT_RESULT && first.b == 21);
    checkText(s->handle, first, "SAVE", 4);
}

static void largeTextPoll(bool appPoll) {
    BkWindowSlot *s = openSlot();
    uint64_t h = s->handle;
    pushText(s, BK_EV_ALERT_RESULT, "SAVE", 4);
    for (unsigned i = 0; i < 1023; ++i) pushText(s, BK_EV_NATIVE_TEXT_CHANGED, "x", 1);
    pushText(s, BK_EV_NATIVE_TEXT_CHANGED, "z", 1);

    BkEvent out[1025];
    unsigned n = appPoll ? bk_app_poll_events(out, 1025, 0) : bk_poll_events(h, out, 1025, 0);
    assert(n && out[0].kind == BK_EV_ALERT_RESULT);
    checkText(h, out[0], "SAVE", 4);
    assert(n == 1024 && s->ev_polled == 1024);
    checkText(h, out[1023], "x", 1);

    n = appPoll ? bk_app_poll_events(out, 1025, 0) : bk_poll_events(h, out, 1025, 0);
    assert(n == 1 && s->ev_polled == 1025 && s->ev_head == s->ev_tail);
    checkText(h, out[0], "z", 1);
    // The second poll displaced SAVE. The rest of the first batch ages out together.
    BkEvent empty;
    for (unsigned i = 1; i < BK_EVENT_TEXT_POLL_TTL; ++i) {
        assert(s->ev_text.payloads.count == 1024);
        assert(!bk_poll_events(h, &empty, 1, 0));
    }
    assert(s->ev_text.payloads.count == 1);
    checkText(h, out[0], "z", 1);
    bk_window_destroy(h);
}

static void mixedTextPoll(void) {
    BkWindowSlot *s = openSlot(), *other = openSlot();
    for (unsigned i = 0; i < 1024; ++i) pushText(s, BK_EV_NATIVE_TEXT_CHANGED, "x", 1);
    push(s, BK_EV_NET_DONE, 42);
    pushText(s, BK_EV_NATIVE_TEXT_CHANGED, "y", 1);
    pushText(other, BK_EV_ALERT_RESULT, "SAVE", 4);

    // The text limit leaves room for a completion and another window's text.
    BkEvent out[1026];
    assert(bk_app_poll_events(out, 1026, 0) == 1026);
    assert(s->ev_polled == 1025 && other->ev_polled == 1);
    assert(out[1024].kind == BK_EV_NET_DONE && out[1024].a == 42);
    checkText(s->handle, out[0], "x", 1);
    checkText(other->handle, out[1025], "SAVE", 4);
    checkText(s->handle, take(s, BK_EV_NATIVE_TEXT_CHANGED, 0), "y", 1);
    bk_window_destroy(other->handle);
    bk_window_destroy(s->handle);
}

static void textLifetime(BkWindowSlot *s) {
    uint8_t byte = 1;
    uint64_t h = s->handle;
    assert(!bk_event_text_copy(h, 0, 65537, &byte, 1));
    assert(bk_event_text_copy(h, 0, 8, &byte, 1) == 1 && byte == 0);
    pushText(s, BK_EV_ALERT_RESULT, "A", 1);
    BkEvent first = take(s, BK_EV_ALERT_RESULT, 0);
    assert(!bk_event_text_copy(h, 0, 1, &byte, 1));
    // Hash fields must not consume the text history or alias an actual ID.
    bk_slot_push_event(s, (BkEvent){.kind = BK_EV_ROW_REORDERED, .text_off = first.text_off, .text_len = 1});
    take(s, BK_EV_ROW_REORDERED, 0);
    // Fill the history in one poll so only the capacity limit can evict A.
    BkEvent batch[1023];
    for (unsigned i = 0; i < 1023; ++i) pushText(s, BK_EV_NATIVE_TEXT_CHANGED, "B", 1);
    assert(bk_poll_events(h, batch, 1023, 0) == 1023);
    // A full queue and an eviction cannot age a previously delivered payload.
    for (unsigned i = 0; i < 16385; ++i) pushText(s, BK_EV_NATIVE_TEXT_CHANGED, "C", 1);
    assert(s->ev_text.payloads.count == 1024 + 16384);
    assert(s->ev_text.total_bytes == 1024 + 16384);
    checkText(h, first, "A", 1);
    checkText(h, take(s, BK_EV_NATIVE_TEXT_CHANGED, 0), "C", 1);
    assert(!bk_event_text_copy(h, first.text_off, 1, &byte, 1));
}

static void textAging(BkWindowSlot *s) {
    uint8_t edit[TARGET_OS_MACCATALYST ? 64000 : 4000];
    memset(edit, 'x', sizeof edit);
    for (unsigned i = 0; i < 1024; ++i) {
        pushText(s, BK_EV_NATIVE_TEXT_CHANGED, edit, sizeof edit);
        take(s, BK_EV_NATIVE_TEXT_CHANGED, 0);
        assert(s->ev_text.payloads.count <= BK_EVENT_TEXT_POLL_TTL);
    }
    assert(s->ev_text.payloads.count == BK_EVENT_TEXT_POLL_TTL);
    for (unsigned i = 0; i < BK_EVENT_TEXT_POLL_TTL; ++i) {
        if (i % 2) {
            push(s, BK_EV_FRAME_TICK, i);
            take(s, BK_EV_FRAME_TICK, i);
        } else {
            BkEvent empty;
            assert(!bk_poll_events(s->handle, &empty, 1, 0));
        }
        assert(s->ev_text.payloads.count == BK_EVENT_TEXT_POLL_TTL - i - 1);
    }
    assert(s->ev_text.payloads.count == 0);
}

static void textIsolation(BkWindowSlot *s) {
    BkWindowSlot *other = openSlot();
    pushText(s, BK_EV_ALERT_RESULT, "SAVE", 4);
    BkEvent first = take(s, BK_EV_ALERT_RESULT, 0);
    for (unsigned i = 0; i < BK_EVENT_TEXT_POLL_TTL; ++i) push(s, BK_EV_NET_DONE, i);
    pushText(s, BK_EV_NATIVE_TEXT_CHANGED, "queued", 6);
    for (unsigned i = 0; i < 2000; ++i) {
        BkEvent empty;
        assert(!bk_ring_poll(s, &empty, 0));
        assert(!bk_ring_poll(other, &empty, 1));
    }
    checkText(s->handle, first, "SAVE", 4);
    for (unsigned i = 0; i < BK_EVENT_TEXT_POLL_TTL; ++i) take(s, BK_EV_NET_DONE, i);
    assert(s->ev_text.payloads.count == 1);
    checkText(s->handle, take(s, BK_EV_NATIVE_TEXT_CHANGED, 0), "queued", 6);
    bk_window_destroy(other->handle);
}

static void textLimit(BkWindowSlot *s) {
    unsigned limit = TARGET_OS_MACCATALYST ? 65535 : 4096;
    uint8_t bytes[65536];
    memset(bytes, 'x', limit - 1);
    bytes[limit - 1] = 0xc3;
    bytes[limit] = 0xa9;
    BkEvent e = {.kind = BK_EV_NATIVE_TEXT_CHANGED};
    e.text_off = bk_slot_push_text(s, bytes, limit + 1, &e.text_len);
    assert(e.text_len == limit - 1);
    bk_slot_push_event(s, e);
    e = take(s, e.kind, 0);
    assert(bk_event_text_copy(s->handle, e.text_off, e.text_len, bytes, sizeof bytes) == limit - 1);
}

#if TARGET_OS_MACCATALYST
@implementation BKIOSCanvasView (PressureTest)
- (void)exerciseText:(NSString *)value {
    BKIOSHostedTextEntry *entry = [BKIOSHostedTextEntry new];
    entry.fieldId = 42;
    entry.textField = [BKIOSHostedTextField new];
    entry.textField.bkFieldId = entry.fieldId;
    entry.textField.text = value;
    _hostedTextFields = [@{@42: entry} mutableCopy];
    [self onHostedTextFieldChanged:entry.textField];
    assert(![self textFieldShouldReturn:entry.textField]);
}
@end
#else
@implementation BKCanvasView (PressureTextTest)
- (BKCanvasView *)replaceTextSheet {
    _sheet = [BKMacHostedSheet new];
    _sheet.subCanvas = [[BKCanvasView alloc] initSubSurfaceWithFrame:NSMakeRect(0, 0, 400, 180)
                                                             master:self surfaceId:(uint32_t)g_next_handle++];
    _sheet.subCanvas->_inSheet = YES;
    return _sheet.subCanvas;
}
- (void)exerciseText:(NSString *)value {
    BKMacHostedTextEntry *entry = [BKMacHostedTextEntry new];
    entry.fieldId = 42;
    entry.field = [NSTextField textFieldWithString:value];
    _hostedTexts = [@{@42: entry} mutableCopy];
    [self controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:entry.field]];
    assert([self control:entry.field textView:[NSTextView new] doCommandBySelector:@selector(insertNewline:)]);
}
- (void)exerciseTextPoll:(BKMacHostedTextEntry *)entry {
    _hostedTexts = [@{@(entry.fieldId): entry} mutableCopy];
    entry.dirtyChanged = YES;
    NSData *expected = [entry.liveText dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t flags;
    assert([self pollNativeTextField:entry.fieldId outFlags:&flags outBuf:NULL cap:0] == expected.length);
    assert(flags & 1u);
    if (expected.length) {
        NSMutableData *buf = [NSMutableData dataWithLength:expected.length];
        assert([self pollNativeTextField:entry.fieldId outFlags:&flags outBuf:buf.mutableBytes cap:buf.length] == buf.length);
        assert((flags & 1u) && [buf isEqualToData:expected]);
    }
    assert(!entry.dirtyChanged);
}
@end
#endif

// Both fields use 42. Replace the editor before draining its edit and Return.
// The active poll belongs to the replacement even while the first is queued.
static void replacedTextOwner(BkWindowSlot *s) {
#if TARGET_OS_MACCATALYST
    BKIOSCanvasView *root = [[BKIOSCanvasView alloc] initWithFrame:CGRectMake(0, 0, 390, 800) handle:s->handle];
    UIViewController *first = [UIViewController new], *second = [UIViewController new];
#else
    BKCanvasView *root = [BKCanvasView new];
    root.bkHandle = s->handle;
#endif
    s->canvas = root;
    s->is_headless = NO;
    uint32_t ids[2], rev = 0;
    for (unsigned i = 0; i < 2; ++i) {
#if TARGET_OS_MACCATALYST
        if (i) [root unregisterSubSurface:ids[0]];
        BKIOSCanvasView *editor = [root createSubSurfaceForOwnerVC:i ? second : first];
#else
        BKCanvasView *editor = [root replaceTextSheet];
#endif
        ids[i] = editor.bkSurfaceId;
        assert(ids[i] && (!i || ids[0] != ids[1]));
        bk_surface_bind(s->handle, ids[i]);
        assert([root activeSurfaceCanvas] == editor);
        [editor exerciseText:i ? @"second" : @"first"];
    }
    uint8_t buf[8] = {0};
    uint32_t flags = 0;
    for (unsigned seen = 0; seen < 4;) {
        assert(!bk_native_text_poll(s->handle, 42, &flags, buf, sizeof buf) && !(flags & 3u));
        BkEvent e = {0};
        assert(bk_ring_poll(s, &e, 1) == 1);
        if (e.kind == BK_EV_WAKE || e.kind == BK_EV_FRAME_TICK) continue;
        assert(e.kind == (seen % 2 ? BK_EV_NATIVE_TEXT_SUBMITTED : BK_EV_NATIVE_TEXT_CHANGED));
        assert(e.a == 42 && e.d == ids[seen / 2] && e.c);
        if (seen % 2) assert(e.c == rev);
        else { assert(e.c != rev); rev = e.c; }
        checkText(s->handle, e, seen < 2 ? "first" : "second", seen < 2 ? 5 : 6);
        ++seen;
    }
    assert(bk_native_text_poll(s->handle, 42, &flags, buf, sizeof buf) == 6);
    assert((flags & 3u) == 3u && (flags >> BK_NTF_POLL_REV_SHIFT) == rev && !memcmp(buf, "second", 6));
    bk_surface_bind(s->handle, 0);
    assert(!bk_native_text_poll(s->handle, 42, &flags, buf, sizeof buf) && !flags);
    printf("PASS field 42 on surfaces %u and %u, both edits and Returns, active poll reads second\n", ids[0], ids[1]);
    [root shutdown];
    s->canvas = nil;
    s->is_headless = YES;
}

static void emitFields(BkWindowSlot *s, NSString *value) {
#if TARGET_OS_MACCATALYST
    BKIOSCanvasView *view = [BKIOSCanvasView new];
    view.bkHandle = s->handle;
    [view exerciseText:value];
#else
    BKCanvasView *view = [BKCanvasView new];
    view.bkHandle = s->handle;
    BKMacHostedTextEntry *entry = [BKMacHostedTextEntry new];
    entry.fieldId = 42;
    entry.liveText = value;
    [view exerciseTextPoll:entry];
    [view pushTextFieldEvent:BK_EV_NATIVE_TEXT_CHANGED entry:entry b:0];
    [view pushTextFieldEvent:BK_EV_NATIVE_TEXT_SUBMITTED entry:entry b:1];
    BKMacHostedToolbarManager *bar = [[BKMacHostedToolbarManager alloc] initWithHandle:s->handle canvas:view];
    [bar pushEvent:BK_EV_NATIVE_TEXT_CHANGED a:43 b:0 c:1 x:0 text:value];
    [bar pushEvent:BK_EV_NATIVE_TEXT_SUBMITTED a:43 b:1 c:1 x:0 text:value];
#endif
}

static void fieldEvents(BkWindowSlot *s, const void *bytes, size_t len) {
    NSString *value = [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding];
    assert(value);
    emitFields(s, value);
    BkEvent batch[16];
    unsigned count = bk_poll_events(s->handle, batch, 16, 0), seen = 0;
    uint8_t copied[70000];
    for (unsigned i = 0; i < count; ++i) {
        BkEvent e = batch[i];
        if (e.kind == BK_EV_WAKE || e.kind == BK_EV_FRAME_TICK) continue;
        assert(e.a == 42 + seen / 2);
        assert(e.kind == (seen % 2 ? BK_EV_NATIVE_TEXT_SUBMITTED : BK_EV_NATIVE_TEXT_CHANGED));
        assert(e.d == (TARGET_OS_MACCATALYST ? 0u : (uint32_t)s->handle));
        assert(e.text_len == len);
        if (len) {
            assert(bk_event_text_copy(s->handle, e.text_off, e.text_len, copied, sizeof copied) == len);
            assert(!memcmp(copied, bytes, len));
        } else assert(!e.text_off);
        ++seen;
    }
    assert(seen == (TARGET_OS_MACCATALYST ? 2 : 4));
}

static void nativeFields(BkWindowSlot *s) {
    fieldEvents(s, "", 0);
    fieldEvents(s, "head\0tail", 9);
    uint8_t bytes[70000];
    unsigned sizes[] = {4000, 4096, 4097, 65535, 65536, 70000};
    for (unsigned i = 0; i < sizeof sizes / sizeof *sizes; ++i) {
        unsigned n = sizes[i];
        memset(bytes, 'x', n);
        if (n == 70000) {
            bytes[4] = 0;
            memcpy(bytes + 4095, "€", 3);
            memcpy(bytes + 65534, "€", 3);
        }
        bytes[n - 1] = 'A' + i;
        fieldEvents(s, bytes, n);
    }
}

static void checkPrompt(BkWindowSlot *s, BkEvent e, uint32_t request, NSString *expected) {
    assert(e.kind == BK_EV_ALERT_RESULT && e.b == request && e.d == (uint32_t)s->handle);
    assert(e.a == (expected != nil));
    if (!expected.length) {
        assert(!e.text_off && !e.text_len);
        return;
    }
    NSData *bytes = [expected dataUsingEncoding:NSUTF8StringEncoding];
    assert(e.text_off && e.text_len == bytes.length);
    NSMutableData *copy = [NSMutableData dataWithLength:bytes.length];
    assert(bk_event_text_copy(s->handle, e.text_off, e.text_len, copy.mutableBytes, copy.length) == copy.length);
    assert([copy isEqualToData:bytes]);
}

static void promptAnswers(BkWindowSlot *s) {
    NSString *values[] = {
        [@"" stringByPaddingToLength:4097 withString:@"a" startingAtIndex:0],
        [[@"" stringByPaddingToLength:4095 withString:@"a" startingAtIndex:0] stringByAppendingString:@"€12345678"],
        [@"" stringByPaddingToLength:65536 withString:@"b" startingAtIndex:0],
        [[@"" stringByPaddingToLength:65534 withString:@"b" startingAtIndex:0] stringByAppendingString:@"€12345678"],
        [@"" stringByPaddingToLength:1024 * 1024 withString:@"c" startingAtIndex:0],
        @"", nil
    };
    for (unsigned i = 0; i < sizeof values / sizeof *values; ++i) {
        bk_slot_push_prompt_result(s, 10 + i, true, values[i]);
        checkPrompt(s, take(s, BK_EV_ALERT_RESULT, 1), 10 + i, values[i] ?: @"");
    }
    bk_slot_push_prompt_result(s, 20, false, @"discard");
    checkPrompt(s, take(s, BK_EV_ALERT_RESULT, 0), 20, nil);
    unichar surrogate = 0xd800;
    NSString *invalid = [NSString stringWithCharacters:&surrogate length:1];
    assert(invalid.length && ![invalid dataUsingEncoding:NSUTF8StringEncoding]);
    bk_slot_push_prompt_result(s, 21, true, invalid);
    checkPrompt(s, take(s, BK_EV_ALERT_RESULT, 0), 21, nil);
}

static void promptBudget(BkWindowSlot *s) {
    NSString *a = [@"" stringByPaddingToLength:BK_NATIVE_TEXT_MAX_BYTES withString:@"a" startingAtIndex:0];
    NSString *b = [@"" stringByPaddingToLength:BK_NATIVE_TEXT_MAX_BYTES withString:@"b" startingAtIndex:0];
    bk_slot_push_prompt_result(s, 30, true, [a stringByAppendingString:@"!"]);
    checkPrompt(s, take(s, BK_EV_ALERT_RESULT, 0), 30, nil);
    assert(!s->ev_text.total_bytes);

    bk_slot_push_prompt_result(s, 31, true, a);
    bk_slot_push_prompt_result(s, 32, true, b);
    bk_slot_push_prompt_result(s, 33, true, @"overflow");
    bk_slot_push_prompt_result(s, 34, true, @"");
    assert(s->ev_text.total_bytes == BK_EVENT_TEXT_MAX_BYTES);
    BkEvent batch[4];
    assert(bk_poll_events(s->handle, batch, 4, 0) == 4);
    checkPrompt(s, batch[0], 31, a);
    checkPrompt(s, batch[1], 32, b);
    checkPrompt(s, batch[2], 33, nil);
    checkPrompt(s, batch[3], 34, @"");

    // Reuse the oldest copied payload before another poll ages the batch.
    bk_slot_push_prompt_result(s, 35, true, a);
    assert(!s->ev_text.payloads[@(batch[0].text_off)] && s->ev_text.payloads[@(batch[1].text_off)]);
    checkPrompt(s, take(s, BK_EV_ALERT_RESULT, 1), 35, a);
    for (unsigned i = 0; i < BK_EVENT_TEXT_POLL_TTL; ++i) assert(!bk_ring_poll(s, batch, 1));
    assert(!s->ev_text.total_bytes && !s->ev_text.payloads.count);
}

static void nativeBudget(BkWindowSlot *s) {
    const size_t n = BK_NATIVE_TEXT_MAX_BYTES;
    NSMutableData *data = [NSMutableData dataWithLength:n];
    uint8_t *bytes = data.mutableBytes;
    memset(bytes, 'x', n);
    uint32_t written = 1;
    assert(!bk_slot_push_native_text(s, bytes, 0, &written) && !written);
    written = 1;
    assert(!bk_slot_push_native_text(s, bytes, n + 1, &written) && !written);
    written = 1;
    assert(!bk_slot_push_native_text(s, bytes, SIZE_MAX, &written) && !written);

    // General-purpose text counts against native admission too.
    pushText(s, BK_EV_ALERT_RESULT, "SAVE", 4);
    assert(s->ev_text.total_bytes == 4);
    take(s, BK_EV_ALERT_RESULT, 0);
    BkEvent idle;
    assert(!bk_ring_poll(s, &idle, 1));

    // Neither unread events nor this poll's results can be reclaimed.
    for (unsigned i = 0; i < 2; ++i) {
        BkEvent e = {.kind = BK_EV_NATIVE_TEXT_CHANGED, .a = i};
        e.text_off = bk_slot_push_native_text(s, bytes, n, &e.text_len);
        assert(e.text_off && e.text_len == n);
        bk_slot_push_event(s, e);
    }
    assert(s->ev_text.total_bytes == BK_EVENT_TEXT_MAX_BYTES);
    written = 1;
    assert(!bk_slot_push_native_text(s, bytes, 1, &written) && !written);
    BkEvent first = take(s, BK_EV_NATIVE_TEXT_CHANGED, 0);
    written = 1;
    assert(!bk_slot_push_native_text(s, bytes, 1, &written) && !written);
    uint64_t pushed = s->ev_pushed;
    emitFields(s, @"reject");
    assert(s->ev_pushed == pushed);
    assert(s->ev_text.total_bytes == BK_EVENT_TEXT_MAX_BYTES);
    BkEvent current = take(s, BK_EV_NATIVE_TEXT_CHANGED, 1);
    for (unsigned i = 2; i < 6; ++i) {
        BkEvent e = {.kind = BK_EV_NATIVE_TEXT_CHANGED, .a = i};
        e.text_off = bk_slot_push_native_text(s, bytes, n, &e.text_len);
        assert(e.text_off && e.text_len == n);
        assert(!s->ev_text.payloads[@(first.text_off)] && s->ev_text.payloads[@(current.text_off)]);
        assert(s->ev_text.total_bytes == BK_EVENT_TEXT_MAX_BYTES);
        bk_slot_push_event(s, e);
        first = current;
        current = take(s, e.kind, i);
    }
    BkEvent e;
    for (unsigned i = 0; i < BK_EVENT_TEXT_POLL_TTL; ++i) assert(!bk_ring_poll(s, &e, 1));
    assert(!s->ev_text.total_bytes && !s->ev_text.payloads.count);
}

#if !TARGET_OS_MACCATALYST
@interface PressureConfirm : NSButton
@property (nonatomic) unsigned clicks;
@end
@implementation PressureConfirm
- (void)performClick:(id)sender { (void)sender; ++_clicks; }
@end

@implementation BKCanvasView (PressureReturnTest)
- (void)exerciseSheetReturn:(BOOL)accepted {
    BKCanvasView *master = [BKCanvasView new];
    master->_sheet = [BKMacHostedSheet new];
    master->_sheet.subCanvas = self;
    PressureConfirm *confirm = [PressureConfirm new];
    master->_sheet.confirm = confirm;
    _masterCanvas = master;
    _inSheet = YES;
    BKMacHostedTextEntry *entry = [BKMacHostedTextEntry new];
    entry.fieldId = 42;
    entry.field = [NSTextField textFieldWithString:@"xxxxxx"];
    _hostedTexts = [@{@42: entry} mutableCopy];
    assert([self control:entry.field textView:[NSTextView new] doCommandBySelector:@selector(insertNewline:)]);
    assert(master->_sheet.confirm == confirm && confirm.clicks == (unsigned)accepted);
    assert(entry.dirtySubmitted == accepted);
    if (!accepted) assert(![self pushTextFieldEvent:BK_EV_NATIVE_TEXT_SUBMITTED entry:entry b:1]);
}
@end
#endif

static void pushSnapshot(BkWindowSlot *s, NSData *data) {
    BkEvent e = {.kind = BK_EV_NATIVE_TEXT_CHANGED};
    e.text_off = bk_slot_push_native_text(s, data.bytes, data.length, &e.text_len);
    assert(e.text_off && e.text_len == data.length);
    bk_slot_push_event(s, e);
}

static void stockPollChunks(BkWindowSlot *s) {
    NSData *data = [NSMutableData dataWithLength:BK_NATIVE_TEXT_MAX_BYTES];
    for (unsigned chunk = 0; chunk < 3; ++chunk) {
        if (!chunk) pushText(s, BK_EV_ALERT_RESULT, "SAVE", 4);
        else pushSnapshot(s, data);
        for (unsigned i = 1; i < 64; ++i) push(s, BK_EV_NET_DONE, i);
        BkEvent batch[64];
        assert(bk_app_poll_events(batch, 64, 0) == 64);
        if (!chunk) checkText(s->handle, batch[0], "SAVE", 4);
        else assert(batch[0].text_len == data.length);
    }
    assert(s->ev_text.total_bytes == BK_EVENT_TEXT_MAX_BYTES);
}

static void copyFullBatch(BkWindowSlot *s) {
    NSMutableData *data = [NSMutableData dataWithLength:BK_NATIVE_TEXT_MAX_BYTES];
    for (unsigned i = 0; i < 2; ++i) pushSnapshot(s, data);
    BkEvent pair[2];
    assert(bk_poll_events(s->handle, pair, 2, 0) == 2);
    assert(s->ev_text.total_bytes == BK_EVENT_TEXT_MAX_BYTES);
    for (unsigned i = 0; i < 2; ++i) {
        assert(bk_event_text_copy(s->handle, pair[i].text_off, pair[i].text_len,
                                  data.mutableBytes, data.length) == data.length);
    }
    assert(s->ev_text.payloads.count == 2);
}

static void copiedDirectConfirm(BkWindowSlot *s) {
    copyFullBatch(s);
    pushSnapshot(s, [@"xxxxxx" dataUsingEncoding:NSUTF8StringEncoding]);
    push(s, BK_EV_AX_PRESS, 99);
    BkEvent batch[2];
    assert(bk_poll_events(s->handle, batch, 2, 0) == 2);
    assert(batch[0].kind == BK_EV_NATIVE_TEXT_CHANGED && batch[1].kind == BK_EV_AX_PRESS);
    checkText(s->handle, batch[0], "xxxxxx", 6);
}

static void copiedSnapshots(BkWindowSlot *s) {
    copyFullBatch(s);
    emitFields(s, @"xxxxxx");
    push(s, BK_EV_AX_PRESS, 99);
    BkEvent batch[16];
    unsigned n = bk_poll_events(s->handle, batch, 16, 0), seen = 0;
    assert(n && batch[n - 1].kind == BK_EV_AX_PRESS && batch[n - 1].a == 99);
    for (unsigned i = 0; i < n - 1; ++i) {
        if (batch[i].kind == BK_EV_WAKE || batch[i].kind == BK_EV_FRAME_TICK) continue;
        assert(batch[i].kind == (seen % 2 ? BK_EV_NATIVE_TEXT_SUBMITTED : BK_EV_NATIVE_TEXT_CHANGED));
        checkText(s->handle, batch[i], "xxxxxx", 6);
        ++seen;
    }
    assert(seen == (TARGET_OS_MACCATALYST ? 2 : 4));
    assert(s->ev_text.total_bytes == BK_NATIVE_TEXT_MAX_BYTES + seen * 6);
}

static void partialSnapshots(BkWindowSlot *s) {
    NSMutableData *data = [NSMutableData dataWithLength:BK_NATIVE_TEXT_MAX_BYTES];
    pushSnapshot(s, data);
    pushSnapshot(s, data);
    BkEvent pair[2];
    assert(bk_poll_events(s->handle, pair, 2, 0) == 2);
    // Neither a short buffer nor an explicitly requested prefix is a full copy.
    assert(bk_event_text_copy(s->handle, pair[0].text_off, pair[0].text_len, data.mutableBytes, 1) == 1);
    assert(bk_event_text_copy(s->handle, pair[1].text_off, 1, data.mutableBytes, 1) == 1);
    uint32_t written = 1;
    assert(!bk_slot_push_native_text(s, data.bytes, 6, &written) && !written);
#if !TARGET_OS_MACCATALYST
    BKCanvasView *view = [BKCanvasView new];
    view.bkHandle = s->handle;
    [view exerciseSheetReturn:NO];
    assert(s->ev_head == s->ev_tail);
#endif
    // Read the second payload first. Reclaim it without losing the first.
    assert(bk_event_text_copy(s->handle, pair[1].text_off, pair[1].text_len,
                              data.mutableBytes, data.length) == data.length);
#if !TARGET_OS_MACCATALYST
    [view exerciseSheetReturn:YES];
#else
    emitFields(s, @"xxxxxx");
#endif
    assert(!s->ev_text.payloads[@(pair[1].text_off)] && s->ev_text.recent_count == 1);
    assert(bk_event_text_copy(s->handle, pair[0].text_off, pair[0].text_len,
                              data.mutableBytes, data.length) == data.length);
    BkEvent batch[8];
    assert(bk_poll_events(s->handle, batch, 8, 0) > 0);
    checkText(s->handle, batch[0], "xxxxxx", 6);
    for (unsigned i = 0; i < BK_EVENT_TEXT_POLL_TTL; ++i) assert(!bk_ring_poll(s, batch, 1));
    assert(!s->ev_text.total_bytes && !s->ev_text.payloads.count);
}

#if TARGET_OS_MACCATALYST
@implementation BKIOSCanvasView (UnreadTest)
- (void)checkUnreadField {
    _textFieldHost = [BKIOSPassThroughView new];
    BKIOSHostedTextEntry *entry = [BKIOSHostedTextEntry new];
    entry.textField = [BKIOSHostedTextField new];
    entry.textField.text = @"later";
    _hostedTextFields = [@{@42: entry} mutableCopy];
    uint32_t focus = 0;
#else
@implementation BKCanvasView (UnreadTest)
- (void)checkUnreadField {
    self.textHost = [BKMacTextHostView new];
    BKMacHostedTextEntry *entry = [BKMacHostedTextEntry new];
    entry.field = [NSTextField textFieldWithString:@"later"];
    entry.liveText = entry.field.stringValue;
    entry.isFocused = YES;
    _hostedTexts = [@{@42: entry} mutableCopy];
    uint32_t focus = 4;
#endif
    entry.fieldId = 42;
    entry.nativeRev = 32;
    entry.dirtySubmitted = YES;
    uint8_t buf[5] = {0};
    uint32_t flags = UINT32_MAX;
    assert(![self pollNativeTextField:42 outFlags:&flags outBuf:buf cap:sizeof buf]);
    assert(flags == focus && entry.dirtySubmitted);
    entry.dirtyChanged = YES;
    assert(![self pollNativeTextField:42 outFlags:&flags outBuf:buf cap:sizeof buf]);
    assert(flags == focus && entry.dirtyChanged && entry.dirtySubmitted && !buf[0]);

    // A first draw or app modification can force a write with no revision.
    entry.isFocused = NO;
    BkNativeTextField field = {.field_id = 42, .flags = BK_NTF_FORCE_TEXT, .font_size_pt = 16, .text_len = 5};
    [self syncNativeTextFields:&field count:1 occluders:NULL occluderCount:0 strings:(const uint8_t *)"first" stringsLen:5];
    assert([entry.currentText isEqualToString:@"later"] && entry.dirtyChanged && entry.dirtySubmitted);
    BkWindowSlot *s = bk_slot_get(self.bkHandle);
    take(s, BK_EV_NATIVE_TEXT_SUBMITTED, 42);
    assert([self pollNativeTextField:42 outFlags:&flags outBuf:buf cap:sizeof buf] == 5);
    assert((flags & 3u) == 3u && (flags >> BK_NTF_POLL_REV_SHIFT) == 32 && !memcmp(buf, "later", 5));
    assert(!entry.dirtyChanged && !entry.dirtySubmitted);
}
@end

#if !TARGET_OS_MACCATALYST
@implementation BKMacHostedToolbarManager (UnreadTest)
- (void)checkUnreadSearch {
    BKMacToolbarEntry *entry = [BKMacToolbarEntry new];
    entry.searchItem = [[NSSearchToolbarItem alloc] initWithItemIdentifier:@"search"];
    entry.itemId = 42;
    entry.nativeRev = 32;
    entry.liveText = @"later";
    entry.isFocused = entry.dirtyChanged = entry.dirtySubmitted = YES;
    _entriesById[@42] = entry;
    uint8_t buf[5] = {0};
    uint32_t flags = 0;
    assert(![self pollSearch:42 outFlags:&flags outBuf:buf cap:sizeof buf]);
    assert(flags == (BK_MTB_POLL_ACTIVE | BK_MTB_POLL_FOCUSED));
    assert(entry.dirtyChanged && entry.dirtySubmitted && !buf[0]);
}
@end
#endif

static void unreadRevision(BkWindowSlot *s) {
    // Scan across the ring wrap. Neither a different field nor another
    // revision of the same field can keep this one hidden after delivery.
    s->ev_head = s->ev_tail = s->ev_cap - 1;
    bk_slot_push_event(s, (BkEvent){.kind = BK_EV_NATIVE_TEXT_SUBMITTED, .a = 42, .c = 32});
    bk_slot_push_event(s, (BkEvent){.kind = BK_EV_NATIVE_TEXT_CHANGED, .a = 42, .c = 31});
    bk_slot_push_event(s, (BkEvent){.kind = BK_EV_NATIVE_TEXT_CHANGED, .a = 43, .c = 32});
#if TARGET_OS_MACCATALYST
    BKIOSCanvasView *view = [BKIOSCanvasView new];
#else
    BKCanvasView *view = [BKCanvasView new];
    BKMacHostedToolbarManager *bar = [[BKMacHostedToolbarManager alloc] initWithHandle:s->handle canvas:view];
    [bar checkUnreadSearch];
#endif
    view.bkHandle = s->handle;
    [view checkUnreadField];
}

int main(void) {
    @autoreleasepool {
        largeTextPoll(false);
        largeTextPoll(true);
        mixedTextPoll();
        durableState();
        for (int i = 0; i < 2; ++i) {
            BkWindowSlot *s = openSlot();
            callbacks(s, i == 1);
            bk_window_destroy(s->handle);
        }
        void (*cases[])(BkWindowSlot *) = {progress, frameEvents, interior, mixed, wakes,
#if !TARGET_OS_MACCATALYST
            scroll,
#endif
            burst, limit, accessoryGenerations, textBurst, urls, mergedPolls, textAging, textIsolation, textLifetime, textLimit, nativeFields, nativeBudget,
            promptAnswers, promptBudget, stockPollChunks, copiedDirectConfirm, copiedSnapshots, partialSnapshots, unreadRevision, replacedTextOwner};
        for (unsigned i = 0; i < sizeof cases / sizeof *cases; ++i) {
            BkWindowSlot *s = openSlot();
            cases[i](s);
            uint64_t h = s->handle;
            __weak NSDictionary *payloads = s->ev_text.payloads;
            bk_window_destroy(h);
            assert(!payloads && !s->ev_text.payloads && !s->ev_text.total_bytes);
            assert(!bk_slot_get(h) && openSlot() == s && s->handle != h && s->ev_head == s->ev_tail);
            bk_window_destroy(s->handle);
        }
        assert(!liveBuffers);
        puts(TARGET_OS_MACCATALYST ? "PASS UIKit (Mac Catalyst)" : "PASS AppKit");
    }
}
OBJC
sdk="$(xcrun --sdk macosx --show-sdk-path)"
flags=(-std=c23 -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions -Ibloodkit/mac -Ibloodkit
       "$dir/ring.m" bloodkit/mac/bloodkit_{metal,audio}.m)
for fw in Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVFAudio \
          UniformTypeIdentifiers UserNotifications ImageIO CoreMedia CoreVideo Security LocalAuthentication; do
    flags+=(-framework "$fw")
done
xcrun --sdk macosx clang "${flags[@]}" -framework AppKit -o "$dir/mac"
status=0
"$dir/mac" || status=1
xcrun --sdk macosx clang "${flags[@]}" -target "$(uname -m)-apple-ios17.4-macabi" \
    -isystem "$sdk/System/iOSSupport/usr/include" -iframework "$sdk/System/iOSSupport/System/Library/Frameworks" \
    -L"$sdk/System/iOSSupport/usr/lib" -framework UIKit -o "$dir/catalyst"
"$dir/catalyst" || status=1
if ((status)); then exit "$status"; fi

# Give a headless Blood test a real AppKit field without shipping the test bridge.
cp -R bloodkit "$dir/"
sed 's/members: .*/members: ["bloodkit"]/' workspace.blood > "$dir/workspace.blood"
mv "$dir/bloodkit/mac/bloodkit_appkit.m" "$dir/bloodkit/mac/pressure_host.inc"
cat > "$dir/bloodkit/mac/bloodkit_appkit.m" <<'OBJC'
#define bk_app_poll_events bk_test_pumping_poll
#define bk_alert_prompt bk_test_headless_prompt
#import "pressure_host.inc"
#undef bk_app_poll_events
#undef bk_alert_prompt

// Replace only presentation. Modal prompts queue their answer before returning,
// while sheet prompts wait for the test to deliver it after registration.
static void (^pendingReply)(void);
void bk_test_reply(void) {
    pendingReply();
    pendingReply = nil;
}
uint32_t bk_alert_prompt(uint64_t handle, uint32_t request_id,
                         const uint8_t *title, size_t title_len, const uint8_t *msg, size_t msg_len,
                         const uint8_t *placeholder, size_t ph_len, const uint8_t *initial, size_t init_len,
                         const uint8_t *ok, size_t ok_len, const uint8_t *cancel, size_t cancel_len, uint32_t flags) {
    NSString *mode = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
    if (![mode isEqual:@"modal"] && ![mode isEqual:@"sheet"]) {
        return bk_test_headless_prompt(handle, request_id, title, title_len, msg, msg_len, placeholder, ph_len,
                                       initial, init_len, ok, ok_len, cancel, cancel_len, flags);
    }
    NSString *action = [[NSString alloc] initWithBytes:msg length:msg_len encoding:NSUTF8StringEncoding];
    NSString *value = [[NSString alloc] initWithBytes:initial length:init_len encoding:NSUTF8StringEncoding];
    if ([action isEqual:@"overflow"]) {
        value = [@"" stringByPaddingToLength:BK_NATIVE_TEXT_MAX_BYTES + 1 withString:@"x" startingAtIndex:0];
    }
    pendingReply = ^{
        bk_slot_push_prompt_result(bk_slot_get(handle), request_id, ![action isEqual:@"cancel"], value);
    };
    if ([mode isEqual:@"sheet"]) return 2u;
    bk_test_reply();
    return 1u;
}

// A second AppKit pump can enter a live tick before the app has ingested
// the first batch. Count those calls without requiring a timing race.
static uint32_t pumps;
uint32_t bk_app_poll_events(BkEvent *events, size_t cap, uint32_t wait_ms) {
    ++pumps;
    return bk_test_pumping_poll(events, cap, wait_ms);
}
uint32_t bk_test_pumps(void) { return pumps; }

@implementation BKCanvasView (BoundaryTest)
- (void)installDraft:(uint32_t)fid {
    self.textHost = [BKMacTextHostView new];
    BKMacHostedTextEntry *e = [BKMacHostedTextEntry new];
    e.fieldId = fid;
    e.field = [NSTextField textFieldWithString:@"later"];
    e.liveText = e.field.stringValue;
    e.nativeRev = 32;
    e.dirtyChanged = YES;
    _hostedTexts = [@{@(fid): e} mutableCopy];
}
- (BOOL)draftIsPending:(uint32_t)fid {
    BKMacHostedTextEntry *e = _hostedTexts[@(fid)];
    return e.dirtyChanged && e.nativeRev == 32 && [e.currentText isEqualToString:@"later"];
}
@end

void bk_test_mount_draft(uint64_t handle, uint32_t fid) {
    BkWindowSlot *s = bk_slot_get(handle);
    s->canvas = [BKCanvasView new];
    s->canvas.bkHandle = handle;
    [s->canvas installDraft:fid];
    s->is_headless = NO; // Route native_text_poll and native_text_sync to the canvas.
}
uint32_t bk_test_pending_draft(uint64_t handle, uint32_t fid) {
    return [bk_slot_get(handle)->canvas draftIsPending:fid];
}
OBJC
cat >> "$dir/bloodkit/src/ui_ios_tests.blood" <<'BLOOD'

priv extern service DraftTestHost {
    fn reply() = "bk_test_reply"
    fn pumps() -> u32 = "bk_test_pumps"
    fn mount(h: u64, fid: u32) = "bk_test_mount_draft"
    fn pending(h: u64, fid: u32) -> u32 = "bk_test_pending_draft"
}

test "accepted_prompt_answers_retire_after_poll" {
    provide { BkHost, DraftTestHost } {
        let mac = AppController.create(WindowConfig.headless("Prompt", 600.0, 600.0))
        defer { window_destroy(mac.win) }
        let ios = IOSHostState.from_window(window_create(WindowConfig.headless("Prompt", 402.0, 874.0)))
        defer { window_destroy(ios.win) }
        for (platform, mode) in [(PLATFORM_MACOS, "modal"), (PLATFORM_MACOS, "sheet"), (PLATFORM_IOS, "sheet")] {
            let rt = UiWindowRuntime.new("Prompt", "dev.bloodkit.test.prompt")
            rt.platform = platform
            let q = UiMsgQueue.new<str>()
            let timers = UiAppTimers.new<str>()
            let win = if platform == PLATFORM_IOS { ios.win } else { mac.win }
            for (action, value) in [("save", ""), ("cancel", "discard"), ("overflow", ""),
                                    ("save", compose_long_text(4106u64, 65u8)), ("save", compose_long_text(65545u64, 66u8))] {
                let fx = Effects.new<str>()
                fx.prompt("name", mode, action, "", value, "Save")
                ui_exec_effects(mut rt, mut q, mut timers, win, move fx)
                assert(rt.pending_prompts.len() == 1u64)
                if mode == "sheet" { DraftTestHost.reply() }
                let events = window_poll(mut win, 0u32)
                let inp = if platform == PLATFORM_IOS {
                    ui_ingest_events_ios(mut rt, mut q, ios, events.view_of())
                } else {
                    ui_ingest_events(mut rt, mut q, mut mac, events.view_of(), false)
                }
                assert(rt.pending_prompts.len() == 0u64)
                let app = App.new<str>(move inp)
                if action == "save" {
                    assert(app.prompt_done("name") is .Some(got) && got == value)
                } else {
                    assert(app.prompt_done("name") is .None)
                }
            }
        }
    }
}

test "mac_confirm_precedes_a_second_appkit_pump" {
    provide { BkHost, TextTestHost, DraftTestHost } {
        let host = AppController.create(WindowConfig.headless("Pump", 700.0, 600.0))
        defer { window_destroy(host.win) }
        let slot = TextTestHost.slot(host.win.handle)
        fill_text_chunk(slot)
        TextTestHost.push(slot, sheet_change("mark", UI_CTRL_SWITCH, NCTL_KIND_SWITCH, 1u32))
        TextTestHost.push(slot, mac_sheet_action(SURFACE_CONFIRMED))
        fill_text_chunk(slot)
        TextTestHost.push(slot, sheet_change("mark", UI_CTRL_SWITCH, NCTL_KIND_SWITCH, 0u32))
        let before = DraftTestHost.pumps()
        let batch = app_poll_events(0u32)
        assert(batch.len() == 129u64)
        assert(batch[63].kind == EV_NATIVE_CONTROL_CHANGED && batch[63].c == 1u32)
        assert(batch[64].kind == EV_SHEET_ACTION && batch[128].c == 0u32)
        assert(DraftTestHost.pumps() == before + 1u32)
    }
}

test "mac_confirm_precedes_unread_edit_across_poll_boundary" {
    provide { BkHost, TextTestHost, DraftTestHost } {
        let host = AppController.create(WindowConfig.headless("Compose", 700.0, 600.0))
        defer { window_destroy(host.win) }
        let h = host.win.handle
        let slot = TextTestHost.slot(h)
        let rt = UiWindowRuntime.new("Compose", "dev.bloodkit.test.compose")
        let q = UiMsgQueue.new<str>()
        let win = compose_win()
        let history = ""
        let button = ui_pane_key("p/compose", UI_CTRL_BUTTON, "confirm")
        let fid = fnv1a_u32(ui_pane_key("p/compose", UI_CTRL_TEXT_FIELD, "draft"))
        let filler = Event.zero()
        filler.kind = EV_NET_DONE
        for _ in 0..62 { TextTestHost.push(slot, filler) }
        let wake = Event.zero()
        wake.kind = EV_WAKE
        send_text(h, "draft", "first", false, 31u32)
        TextTestHost.push(slot, wake)
        compose_events(h, [("confirm", "", false)])
        send_text(h, "draft", "later", false, 32u32)
        TextTestHost.push(slot, wake)
        DraftTestHost.mount(h, fid)
        let protected = false
        for frame in 0..2 {
            let batch = app_poll_events(0u32)
            if frame == 0 { assert(batch.len() == 64u64) } else { assert(batch[0].kind == EV_AX_PRESS) }
            ctx_add_hit(mut host.ctx, HitRegion.new(button, Rect.zero(), 24, AX_ROLE_BUTTON, "Confirm"))
            let inp = ui_ingest_events(mut rt, mut q, mut host, batch.view_of(), false)
            loop {
                let app = ui_app_for_press(mut q, inp)
                compose_draw(mut history, mut win, mut app)
                for msg in move app.emitted {
                    let fx = Effects.new<str>()
                    compose_on(mut history, mut win, move msg, mut fx)
                }
                if ui_pop_waiting_press(mut rt) is .Some(p) {
                    inp = ui_next_press_inputs(inp, mut rt, p)
                    continue
                }
                ctx_begin_frame(mut host.ctx, h, 700.0, 600.0, 2.0, true, 0.0, host.win.prefs)
                host.ctx.use_native_mac_controls = true
                let field = app.plan.destinations[0].root_page.form_sections[0].controls[1].clone()
                ui_mac_form_text(mut rt, mut host.ctx, LAYER_BASE_CHROME, field, Rect.new(12.0, 32.0, 360.0, 44.0))
                ctx_sync_native_text(mut host.ctx)
                break
            }
            if frame == 0 {
                protected = win.draft == "first" && host.ctx.native_text_pending[0].edit_rev == 31u32
                    && DraftTestHost.pending(h, fid) == 1u32
            }
        }
        assert(history == "/confirm(first)" && win.draft == "later")
        assert(protected)
    }
}
BLOOD
(cd "$dir" && blood test bloodkit -k mac_confirm_precedes_ -k refused_headless_prompts -k accepted_prompt_answers)
