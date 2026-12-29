// Main-thread queue shared by the native hosts.
#pragma once
#include "bloodkit_internal.h"
#include <stdlib.h>
#include <string.h>

// Leave one slot empty to distinguish a full ring from an empty one.
#define BK_EVENT_RING_MAX_CAP (16384u + 1u)
// Keep delivered text available for repeated reads unless under pressure.
#define BK_EVENT_TEXT_POLL_TTL 12u
#ifndef BK_NATIVE_TEXT_MAX_BYTES
#define BK_NATIVE_TEXT_MAX_BYTES (16u * 1024u * 1024u)
#endif
#ifndef BK_EVENT_TEXT_MAX_BYTES
#define BK_EVENT_TEXT_MAX_BYTES (32u * 1024u * 1024u)
#endif

static uint32_t bk_utf8_trim_len(const uint8_t *bytes, uint32_t len) {
    uint32_t orig = len;
    uint32_t cont = 0;
    while (len > 0 && (bytes[len - 1] & 0xC0) == 0x80) {
        len--;
        cont++;
    }
    if (len > 0) {
        uint8_t lead = bytes[len - 1];
        uint32_t need = (lead < 0x80) ? 1u : ((lead & 0xE0) == 0xC0 ? 2u : ((lead & 0xF0) == 0xE0 ? 3u : 4u));
        if (cont + 1u == need) {
            return orig; // Complete UTF-8 character lands exactly at cap!
        }
        len--; // Drop incomplete multi-byte sequence at end
    }
    return len;
}

// text_off is an opaque, window-local ID. Every producer queues its event
// immediately after storing the bytes. Allow one insertion before eviction.
static uint32_t bk_ring_store_text(BkEventText *text, const uint8_t *bytes, uint32_t len, uint32_t *out_len) {
    if (!text->payloads) text->payloads = [NSMutableDictionary new];
    if (text->payloads.count >= BK_EVENT_RING_MAX_CAP + BK_EVENT_TEXT_RECENT) return 0;
    do {
        ++text->next_id;
    } while (!text->next_id || text->payloads[@(text->next_id)]);
    text->payloads[@(text->next_id)] = [[NSData alloc] initWithBytes:bytes length:len];
    text->total_bytes += len;
    if (out_len) *out_len = len;
    return text->next_id;
}

uint32_t bk_slot_push_text(BkWindowSlot *slot, const uint8_t *bytes, uint32_t len, uint32_t *out_len) {
    if (out_len) *out_len = 0;
    if (!slot || !bytes || !len) return 0;
    // Preserve the existing host limits, including UIKit's longer text areas.
    const uint32_t limit = TARGET_OS_IPHONE ? 65535u : 4096u;
    if (len > limit) len = bk_utf8_trim_len(bytes, limit);
    if (!len) return 0;
    return bk_ring_store_text(&slot->ev_text, bytes, len, out_len);
}

static uint32_t bk_ring_copy_text(BkWindowSlot *slot, uint32_t off, uint32_t len, uint8_t *out, size_t cap) {
    if (!slot || !len || !out || !cap) return 0;
    uint32_t n = len < cap ? len : (uint32_t)cap;
    // Offset zero read from the old 64 KiB arena was zero-filled on a
    // fresh slot. Once actual text exists only issued IDs are valid.
    if (!off && !slot->ev_text.payloads && len <= 64u * 1024u) {
        memset(out, 0, n);
        return n;
    }
    NSData *data = slot->ev_text.payloads[@(off)];
    if (len > data.length) return 0;
    memcpy(out, data.bytes, n);
    // A prefix read leaves the snapshot protected. Only the latest poll
    // needs tracking since older batches are already reclaimable.
    if (n == data.length) {
        BkEventText *text = &slot->ev_text;
        for (uint32_t k = text->recent_count; k > 0; --k) {
            uint32_t i = (text->recent_head + k - 1) % BK_EVENT_TEXT_RECENT;
            if (text->recent_gen[i] != text->poll_gen) break;
            if (text->recent[i] == off) {
                text->recent_copied[i] = true;
                break;
            }
        }
    }
    return n;
}

static bool bk_ring_has_text(BkEvent e) {
    // Reorder packs section and row hashes into the two text fields.
    return e.text_len && e.text_off && e.kind != BK_EV_ROW_REORDERED;
}

// A render between batches must not move a field's latest edit ahead of a
// queued action. Look from the newest end, where that revision usually is.
static bool bk_ring_has_unread_field_rev(const BkWindowSlot *slot, uint32_t field_id, uint32_t rev) {
    if (!slot) return false;
    for (uint32_t i = slot->ev_head; i != slot->ev_tail;) {
        i = i ? i - 1 : slot->ev_cap - 1;
        const BkEvent *ev = &slot->ev_ring[i];
        if ((ev->kind == BK_EV_NATIVE_TEXT_CHANGED || ev->kind == BK_EV_NATIVE_TEXT_SUBMITTED) &&
            ev->a == field_id && ev->c == rev) return true;
    }
    return false;
}

// Only a successful enqueue replaces the one-shot poll for declarative forms.
static inline bool bk_push_control_change(BkWindowSlot *slot, BkEvent ev, bool event_driven) {
    uint64_t before = slot->ev_pushed;
    bk_slot_push_event(slot, ev);
    return event_driven && before != slot->ev_pushed;
}

// Keep the live value until the last edit leaves the ring, even if a later
// change has returned to exactly the same value as the one just delivered.
static inline bool bk_ring_has_unread_control(const BkWindowSlot *slot, uint32_t surface, const BkNativeControl *c) {
    if (!slot) return false;
    for (uint32_t i = slot->ev_head; i != slot->ev_tail;) {
        i = i ? i - 1 : slot->ev_cap - 1;
        const BkEvent *ev = &slot->ev_ring[i];
        if (ev->kind == BK_EV_NATIVE_CONTROL_CHANGED && ev->d == surface &&
            ev->a == c->control_id && ev->b == c->kind) return true;
    }
    return false;
}

static void bk_ring_remove_text(BkEventText *text, uint32_t off) {
    text->total_bytes -= text->payloads[@(off)].length;
    [text->payloads removeObjectForKey:@(off)];
}

// Only delivered IDs enter this FIFO, in poll order. Queued text never ages.
static void bk_ring_retire_text(BkEventText *text) {
    uint32_t i = text->recent_head;
    bk_ring_remove_text(text, text->recent[i]);
    text->recent[i] = 0;
    text->recent_gen[i] = 0;
    text->recent_copied[i] = false;
    text->recent_head = (i + 1) % BK_EVENT_TEXT_RECENT;
    --text->recent_count;
}

static void bk_ring_reclaim_text(BkEventText *text, size_t target) {
    while (text->total_bytes > target && text->recent_count &&
           text->recent_gen[text->recent_head] < text->poll_gen) {
        bk_ring_retire_text(text);
    }
    if (text->total_bytes <= target) return;

    // Only this poll remains. Copies can arrive out of order, so compact
    // survivors in FIFO order even when the oldest payload is still in use.
    uint32_t kept = 0;
    for (uint32_t k = 0; k < text->recent_count; ++k) {
        uint32_t i = (text->recent_head + k) % BK_EVENT_TEXT_RECENT;
        if (text->total_bytes > target && text->recent_copied[i]) {
            bk_ring_remove_text(text, text->recent[i]);
            continue;
        }
        uint32_t dest = (text->recent_head + kept++) % BK_EVENT_TEXT_RECENT;
        text->recent[dest] = text->recent[i];
        text->recent_copied[dest] = text->recent_copied[i];
    }
    text->recent_count = kept;
}

uint32_t bk_slot_push_native_text(BkWindowSlot *slot, const uint8_t *bytes, size_t len, uint32_t *out_len) {
    if (out_len) *out_len = 0;
    if (!slot || !bytes || !len || len > UINT32_MAX || len > BK_NATIVE_TEXT_MAX_BYTES ||
        len > BK_EVENT_TEXT_MAX_BYTES) return 0;
    BkEventText *text = &slot->ev_text;
    size_t target = BK_EVENT_TEXT_MAX_BYTES - len;
    if (text->total_bytes > target) bk_ring_reclaim_text(text, target);
    if (text->total_bytes > target) return 0;
    return bk_ring_store_text(text, bytes, (uint32_t)len, out_len);
}

// A failed snapshot must retire the request without reporting a successful empty answer.
static void bk_slot_push_prompt_result(BkWindowSlot *slot, uint32_t request_id, bool confirmed, NSString *value) {
    BkEvent ev = {0};
    ev.kind = BK_EV_ALERT_RESULT;
    ev.a = confirmed ? 1u : 0u;
    ev.b = request_id;
    ev.d = (uint32_t)slot->handle;
    if (confirmed && value.length > 0) {
        NSData *utf8 = [value dataUsingEncoding:NSUTF8StringEncoding];
        ev.text_off = bk_slot_push_native_text(slot, utf8.bytes, utf8.length, &ev.text_len);
        if (!ev.text_off) {
            NSLog(@"[BloodKit] Could not retain prompt answer for request %u (%zu UTF-8 bytes, %zu retained)",
                  request_id, (size_t)utf8.length, slot->ev_text.total_bytes);
            ev.a = 0u;
            ev.text_len = 0u;
        }
    }
    bk_slot_push_event(slot, ev);
    if (slot->canvas) [slot->canvas requestDisplayLinkWake:YES];
}

/// A URL that came with a notification, shortcut or activity, unless it is a file's.
static NSURL *bk_inbound_url(id value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSURL *url = [NSURL URLWithString:value];
    return url.scheme.length && !url.isFileURL ? url : nil;
}

// Deliver a URL whole or not at all. It can carry OAuth tokens, so log only its size.
static void bk_slot_push_open_url(BkWindowSlot *slot, NSString *url_str) {
    if (!slot || !url_str.length) return;
    NSData *utf8 = [url_str dataUsingEncoding:NSUTF8StringEncoding];
    BkEvent ev = {0};
    ev.kind = BK_EV_OPEN_URL;
    ev.d = (uint32_t)slot->handle;
    ev.text_off = bk_slot_push_native_text(slot, utf8.bytes, utf8.length, &ev.text_len);
    if (!ev.text_off) {
        NSLog(@"[BloodKit] Dropped an incoming URL that could not be encoded or retained (%zu UTF-8 bytes, %zu retained)",
              (size_t)utf8.length, slot->ev_text.total_bytes);
        return;
    }
    bk_slot_push_event(slot, ev);
    if (slot->canvas) [slot->canvas requestDisplayLinkWake:YES];
}

// Empty edits are meaningful. Never turn a failed snapshot into a clear.
static bool bk_ring_set_field_text(BkWindowSlot *slot, BkEvent *ev, NSString *value) {
    if (!value.length) return true;
    NSData *utf8 = [value dataUsingEncoding:NSUTF8StringEncoding];
    if (ev->kind == BK_EV_NATIVE_TEXT_CHANGED || ev->kind == BK_EV_NATIVE_TEXT_SUBMITTED) {
        ev->text_off = bk_slot_push_native_text(slot, utf8.bytes, utf8.length, &ev->text_len);
        if (!ev->text_off) {
            NSLog(@"[BloodKit] Could not retain native text event %u for field %u (%zu UTF-8 bytes, %zu retained)",
                  ev->kind, ev->a, (size_t)utf8.length, slot->ev_text.total_bytes);
            return false;
        }
    } else {
        ev->text_off = bk_slot_push_text(slot, utf8.bytes, (uint32_t)utf8.length, &ev->text_len);
    }
    return true;
}

static BkEvent bk_ring_pop(BkWindowSlot *s) {
    BkEvent e = s->ev_ring[s->ev_tail];
    s->ev_tail = (s->ev_tail + 1) % s->ev_cap;
    if (bk_ring_has_text(e)) {
        BkEventText *text = &s->ev_text;
        if (text->recent_count == BK_EVENT_TEXT_RECENT) bk_ring_retire_text(text);
        uint32_t i = (text->recent_head + text->recent_count) % BK_EVENT_TEXT_RECENT;
        text->recent[i] = e.text_off;
        text->recent_gen[i] = text->poll_gen;
        text->recent_copied[i] = false;
        ++text->recent_count;
    }
    return e;
}

static uint32_t bk_ring_poll(BkWindowSlot *s, BkEvent *out, size_t max) {
    if (!max) return 0;
    BkEventText *text = &s->ev_text;
    ++text->poll_gen;
    while (text->recent_count && text->poll_gen - text->recent_gen[text->recent_head] >= BK_EVENT_TEXT_POLL_TTL) {
        bk_ring_retire_text(text);
    }

    uint32_t n = 0, texts = 0;
    while (n < max && s->ev_tail != s->ev_head) {
        // A large C poll must not expire its own first payload. Stop at
        // the next text event so intervening non-text events still drain.
        if (bk_ring_has_text(s->ev_ring[s->ev_tail])) {
            if (texts == BK_EVENT_TEXT_RECENT) break;
            ++texts;
        }
        BkEvent e = bk_ring_pop(s);
#if !TARGET_OS_IPHONE
        if (e.d == 0) e.d = (uint32_t)s->handle;
#endif
        out[n++] = e;
    }
    s->ev_polled += n;
    return n;
}

static void bk_ring_init(BkWindowSlot *s) {
    s->accessory_events = (BkAccessoryEvents){.generation = 1};
    s->ev_ring = s->ev_ring_inline;
    s->ev_cap = BK_EVENT_RING_CAP;
    s->ev_head = s->ev_tail = 0;
    s->ev_pushed = s->ev_polled = 0;
#if TARGET_OS_IPHONE
    s->ev_seq = s->ev_seq_inline;
#endif
}

static void bk_ring_release(BkWindowSlot *s) {
    s->ev_text = (BkEventText){0};
    if (s->ev_ring != s->ev_ring_inline) {
        free(s->ev_ring);
        bk_ring_init(s);
    }
}

// Only these samples can be replaced under pressure. New event kinds default to durable.
static bool bk_ring_droppable(const BkEvent *ev) {
    switch (ev->kind) {
        case BK_EV_WAKE:
            return ev->b == 0; // tile fills carry a dirty band
        case BK_EV_SCROLL:
            // NSEventPhaseEnded and NSEventPhaseCancelled release the gesture.
            return ((ev->a | ev->b) & (8u | 16u)) == 0;
        case BK_EV_FRAME_TICK:
        case BK_EV_MOUSE_MOVE:
        case BK_EV_TOUCH_MOVED:
        case BK_EV_MAGNIFY:
        case BK_EV_NET_PROGRESS:
            return true;
        default:
            return false;
    }
}

static bool bk_ring_frame_event(BkEvent e) {
    // AppKit tile-fill wakes carry a scroll ID and dirty band. Keep each one.
    return e.kind == BK_EV_FRAME_TICK || e.kind == BK_EV_RESIZE ||
           (!TARGET_OS_IPHONE && e.kind == BK_EV_WAKE && e.b == 0);
}

static bool bk_ring_coalesce(BkWindowSlot *s, BkEvent ev) {
    bool progress = ev.kind == BK_EV_NET_PROGRESS;
    if (!progress && !bk_ring_frame_event(ev)) return false;
    for (uint32_t i = s->ev_head; i != s->ev_tail;) {
        i = i ? i - 1 : s->ev_cap - 1;
        BkEvent *pending = &s->ev_ring[i];
        // Frame events coalesce only in the trailing run. Progress keeps its
        // original FIFO position even when actions separate updates.
        if (!progress && !bk_ring_frame_event(*pending)) break;
        if (pending->kind == ev.kind && (!progress || pending->a == ev.a)) {
            *pending = ev;
            return true;
        }
    }
    return false;
}

// Called only for a full ring of durable events.
static bool bk_ring_grow(BkWindowSlot *s) {
    if (s->ev_cap == BK_EVENT_RING_MAX_CAP) return false;
    uint32_t cap = s->ev_cap * 2;
    if (cap >= BK_EVENT_RING_MAX_CAP - 1) cap = BK_EVENT_RING_MAX_CAP;
    size_t bytes = cap * sizeof(BkEvent);
#if TARGET_OS_IPHONE
    bytes += cap * sizeof(uint64_t);
#endif
    BkEvent *ring = malloc(bytes);
    if (!ring) return false;
#if TARGET_OS_IPHONE
    uint64_t *seq = (uint64_t *)(ring + cap);
#endif
    uint32_t n = 0;
    for (uint32_t i = s->ev_tail; i != s->ev_head; i = (i + 1) % s->ev_cap) {
        ring[n] = s->ev_ring[i];
#if TARGET_OS_IPHONE
        seq[n] = s->ev_seq[i];
#endif
        ++n;
    }
    if (s->ev_ring != s->ev_ring_inline) free(s->ev_ring);
    s->ev_ring = ring;
#if TARGET_OS_IPHONE
    s->ev_seq = seq;
#endif
    s->ev_cap = cap;
    s->ev_tail = 0;
    s->ev_head = n;
    return true;
}

static bool bk_ring_make_room(BkWindowSlot *s, const BkEvent *ev) {
    uint32_t i = s->ev_tail;
    while (i != s->ev_head && !bk_ring_droppable(&s->ev_ring[i])) {
        i = (i + 1) % s->ev_cap;
    }
    if (i == s->ev_head) {
        if (bk_ring_droppable(ev)) return false;
        if (bk_ring_grow(s)) return true;
        // Hard limit or allocation failure. The oldest event won't be polled.
        i = s->ev_tail;
    }
    BkEvent dropped = s->ev_ring[i];
    if (bk_ring_has_text(dropped)) bk_ring_remove_text(&s->ev_text, dropped.text_off);
    if (i != s->ev_tail) {
        // Shift the older durable prefix into the hole, then advance the tail.
        // A flood of samples at the tail costs no copies.
        while (i != s->ev_tail) {
            uint32_t prev = i ? i - 1 : s->ev_cap - 1;
            s->ev_ring[i] = s->ev_ring[prev];
#if TARGET_OS_IPHONE
            s->ev_seq[i] = s->ev_seq[prev];
#endif
            i = prev;
        }
    }
    s->ev_tail = (s->ev_tail + 1) % s->ev_cap;
    return true;
}

static bool bk_ring_bar_press(BkEvent ev) {
    return ev.kind == BK_EV_HOSTED_ACCESSORY_TAP && ev.a != 3u;
}

// Only a bar that was actually synchronized can replace the visible binding.
// Reuse the generation across draws until a tap needs it. Zero is reserved for untagged input.
static void bk_ring_bar_synced(BkWindowSlot *s) {
    if (!s) return;
    BkAccessoryEvents *bar = &s->accessory_events;
    if (bar->pressed) {
        ++bar->generation;
        if (!bar->generation) ++bar->generation;
    }
    bar->pressed = false;
    bar->synced = true;
}

// High half: synchronized generation. Low half: oldest unread tap after any polls or overflow.
uint64_t bk_accessory_generations(uint64_t handle) {
    BkWindowSlot *s = bk_slot_get(handle);
    if (!s || !s->accessory_events.synced) return 0;
    BkAccessoryEvents *bar = &s->accessory_events;
    bar->synced = false;
    uint64_t current = (uint64_t)bar->generation << 32;
    if (bar->pending) {
        for (uint32_t i = s->ev_tail; i != s->ev_head; i = (i + 1) % s->ev_cap) {
            if (bk_ring_bar_press(s->ev_ring[i])) return current | s->ev_ring[i].c;
        }
        bar->pending = false;
    }
    return current;
}

static void bk_ring_push(BkWindowSlot *s, BkEvent ev) {
    if (bk_ring_coalesce(s, ev)) return;
    if ((s->ev_head + 1) % s->ev_cap == s->ev_tail && !bk_ring_make_room(s, &ev)) return;
    if (bk_ring_bar_press(ev)) {
        ev.c = s->accessory_events.generation;
        s->accessory_events.pressed = true;
        s->accessory_events.pending = true;
    }
    s->ev_ring[s->ev_head] = ev;
    ++s->ev_pushed;
#if TARGET_OS_IPHONE
    s->ev_seq[s->ev_head] = s->ev_pushed;
#endif
    s->ev_head = (s->ev_head + 1) % s->ev_cap;
}
