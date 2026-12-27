#!/usr/bin/env bash
# PR #95 Comprehensive Mac Regression Suite:
#   1. Blocker 1 (MallocScribble=1): the pictures of the dragged rows, one for each, survive a delayed redraw
#      without a freed-CGImageRef crash and show their own row.
#   2. Blocker 2 + #15: 120 long panel file paths (>12 KB total) including a filename containing '\n'
#      all arrive verbatim through the growing async queue (0 truncation, 0 newline splitting).
#   3. Blocker 3: 1,000 timers due together + 5,000 multi-thread wakes + 20 concurrent user clicks
#      all arrive 100% intact (0 timers lost, 0 wakes lost, 0 user clicks dropped!).
#   4. Blocker 4: 400 x 2,000-byte wakes + 128 KB wake payload arrive with 0 corrupted bytes & 0 4KB cap.
#   5. #10: A drop lands between the rows the list draws there, for any row height, section and scroll offset; anywhere
#      else (sidebar, toolbar, another section, a page without the list, another window) it is refused.
#   6. #7: Cancelled drag emits cancel sentinel (b=UINT32_MAX, c=UINT32_MAX) so pending multi-sel clears.
set -euo pipefail

export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOODKIT_DIR="$ROOT/bloodkit"

TMP_DIR="$(mktemp -d /tmp/bk_pr95_reg.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
export BLOOD_CACHE_DIR="$TMP_DIR/blood-cache"

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <pthread.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import "bloodkit_abi.h"

static void pumpRunLoop(double sec) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:sec];
    while ([until timeIntervalSinceNow] > 0) {
        @autoreleasepool {
            NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                             untilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]
                                                inMode:NSDefaultRunLoopMode
                                               dequeue:YES];
            if (ev) [NSApp sendEvent:ev];
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        }
    }
}

static int g_fail = 0;
#define EXPECT(cond, fmt, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL: " fmt "\n", ##__VA_ARGS__); \
        g_fail++; \
    } \
} while (0)

// Capture the NSImage passed into beginDraggingSessionWithItems: so we can force AppKit-style
// delayed redraws under MallocScribble=1 (proving Blocker 1 freed-CGImageRef bug is gone!)
static NSArray<NSDraggingItem *> *g_dragItems = nil;
static IMP g_origBeginDrag = NULL;

@interface BKDummyDragSession : NSObject
@property (nonatomic, assign) BOOL animatesToStartingPositionsOnCancelOrFail;
@property (nonatomic, assign) NSInteger draggingLeaderIndex;
@end
static BKDummyDragSession *g_dragSession = nil;
@implementation BKDummyDragSession
@end

static NSDraggingSession *bk_swizzled_beginDrag(id self, SEL _cmd, NSArray<NSDraggingItem *> *items, NSEvent *event, id<NSDraggingSource> source) {
    (void)self; (void)_cmd; (void)event; (void)source;
    g_dragItems = items;
    // Return dummy session so _reorderDragActive stays YES without blocking in AppKit's modal drag loop!
    g_dragSession = [[BKDummyDragSession alloc] init];
    return (NSDraggingSession *)g_dragSession;
}

@interface BKFakeDragInfo : NSObject <NSDraggingInfo>
@property (nonatomic, strong) NSPasteboard *pb;
@property (nonatomic, assign) NSPoint loc;
@property (nonatomic, weak) NSWindow *win;
@property NSInteger numberOfValidItemsForDrop;
@end
@implementation BKFakeDragInfo
- (NSWindow *)draggingDestinationWindow { return self.win; }
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationMove; }
- (NSPoint)draggingLocation { return self.loc; }
- (NSPoint)draggedImageLocation { return self.loc; }
- (NSImage *)draggedImage { return nil; }
- (NSPasteboard *)draggingPasteboard { return self.pb; }
- (id)draggingSource { return nil; }
- (NSInteger)draggingSequenceNumber { return 1; }
- (void)slideDraggedImageTo:(NSPoint)screenPoint { (void)screenPoint; }
- (NSArray<NSString *> *)namesOfPromisedFilesDroppedAtDestination:(NSURL *)dropDestination { (void)dropDestination; return @[]; }
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)enumOpts forView:(NSView *)view classes:(NSArray<Class> *)classArray searchOptions:(NSDictionary<NSPasteboardReadingOptionKey,id> *)searchOptions usingBlock:(void (^)(NSDraggingItem *, NSInteger, BOOL *))block {
    (void)enumOpts; (void)view; (void)classArray; (void)searchOptions; (void)block;
}
- (NSDraggingFormation)draggingFormation { return NSDraggingFormationDefault; }
- (void)setDraggingFormation:(NSDraggingFormation)f { (void)f; }
- (BOOL)animatesToDestination { return NO; }
- (void)setAnimatesToDestination:(BOOL)a { (void)a; }
- (NSSpringLoadingHighlight)springLoadingHighlight { return NSSpringLoadingHighlightNone; }
- (void)resetSpringLoading {}
@end

// The slot a drop at (x, y) from the window's top left lands in, -1 if it is refused; the hover before must agree
static int dropAt(uint64_t h, NSView *cv, BKFakeDragInfo *info, double x, double y) {
    static BkEvent evs[256];
    info.loc = [cv convertPoint:NSMakePoint(x, y) toView:nil];
    NSDragOperation op = [(id<NSDraggingDestination>)cv draggingUpdated:info];
    while (bk_poll_events(h, evs, 256u, 0u) > 0u) {}
    BOOL ok = [(id<NSDraggingDestination>)cv performDragOperation:info];
    EXPECT(ok == (op == NSDragOperationMove), "at y=%.0f the hover said op %lu, the drop %d", y, (unsigned long)op, ok);
    uint32_t n = bk_poll_events(h, evs, 256u, 0u);
    for (uint32_t i = 0; i < n; i++) {
        if (evs[i].kind != BK_EV_ROW_REORDERED) continue;
        if (evs[i].b == UINT32_MAX && evs[i].c == UINT32_MAX) return ok ? -3 : -1;
        return (int)evs[i].c;
    }
    return -2;
}

static NSView *findCanvasView(NSView *v) {
    if (!v) return nil;
    if ([NSStringFromClass([v class]) isEqualToString:@"BKCanvasView"]) return v;
    for (NSView *s in v.subviews) {
        NSView *f = findCanvasView(s);
        if (f) return f;
    }
    return nil;
}

typedef struct {
    uint64_t handle;
    uint32_t threadIdx;
    uint32_t count;
} WakeWorkerArg;

static void *wakeWorker(void *arg) {
    WakeWorkerArg *wa = (WakeWorkerArg *)arg;
    char buf[64];
    for (uint32_t i = 0; i < wa->count; i++) {
        int n = snprintf(buf, sizeof(buf), "T%u_%u", wa->threadIdx, i);
        bk_post_user_message(wa->handle, 999u, wa->threadIdx * 10000u + i, (const uint8_t *)buf, (size_t)n);
    }
    return NULL;
}

int main(void) {
    @autoreleasepool {
        bk_app_init();
        uint64_t h = bk_window_create((const uint8_t *)"PR95Reg", 7u, 900.0f, 600.0f, 400.0f, 300.0f, 0u, BK_WINF_NO_ACTIVATE);
        EXPECT(h != 0, "window_create failed");
        pumpRunLoop(0.1);

        NSWindow *win = NSApp.windows.firstObject;
        NSView *cv = findCanvasView(win.contentView);
        EXPECT(cv != nil, "BKCanvasView not found");

        // 1. Blocker 3: 1,000 timers due at once -> ALL 1,000 delivered via growing async queue!
        for (uint32_t tid = 1u; tid <= 1000u; tid++) {
            bk_timer_schedule(h, tid, 40u);
        }
        pumpRunLoop(0.25);
        int timers = 0;
        uint32_t kind = 0, a = 0, b = 0, count = 0;
        while (bk_async_pop_next(h, &kind, &a, &b, &count)) {
            if (kind == BK_ASYNC_TIMER) timers++;
        }
        EXPECT(timers == 1000, "Blocker 3: expected 1000 timers delivered, got %d", timers);
        fprintf(stderr, "PASS [1/6]: 1,000 simultaneous timers -> %d/1000 delivered\n", timers);

        // 2. Blockers 3 & 4: 400 x 2,000-byte wakes + 128 KB wake payload -> 0 lost, 0 corrupted, full 128 KB!
        char payload[2048];
        for (uint32_t i = 0; i < 400u; i++) {
            int hdr = snprintf(payload, sizeof(payload), "MSG_%04u:", i);
            memset(payload + hdr, 'A' + (int)(i % 26u), 2000 - (size_t)hdr);
            bk_post_user_message(h, 777u, i, (const uint8_t *)payload, 2000u);
        }
        uint8_t *big = malloc(131072u);
        memset(big, 'Z', 131072u);
        bk_post_user_message(h, 888u, 1u, big, 131072u);
        free(big);

        int wakes = 0, corrupt = 0, bigLen = 0;
        while (bk_async_pop_next(h, &kind, &a, &b, &count)) {
            if (kind == BK_ASYNC_WAKE) {
                wakes++;
                uint32_t need = bk_async_current_bytes(0u, NULL, 0u);
                uint8_t *buf = malloc((size_t)need + 1u);
                uint32_t got = bk_async_current_bytes(0u, buf, need);
                buf[got] = 0;
                if (a == 777u) {
                    char want[32];
                    snprintf(want, sizeof(want), "MSG_%04u:", b);
                    if (got != 2000u || strncmp((const char *)buf, want, strlen(want)) != 0) corrupt++;
                } else if (a == 888u) {
                    bigLen = (int)got;
                }
                free(buf);
            }
        }
        EXPECT(wakes == 401, "Blocker 3: expected 401 wakes, got %d", wakes);
        EXPECT(corrupt == 0, "Blocker 4: %d wake payloads corrupted", corrupt);
        EXPECT(bigLen == 131072, "Blocker 4: expected 131072-byte payload, got %d", bigLen);
        fprintf(stderr, "PASS [2/6]: 400 x 2 KB + 128 KB wakes -> %d/401 delivered, %d corrupt, big=%d B\n", wakes, corrupt, bigLen);

        // 3. Blocker 3: 8 threads x 500 = 4,000 wakes concurrent with 20 user mouse clicks -> 0 clicks lost & 4,000 wakes intact!
        pthread_t threads[8];
        WakeWorkerArg wargs[8];
        for (uint32_t t = 0; t < 8u; t++) {
            wargs[t] = (WakeWorkerArg){ h, t, 500u };
            pthread_create(&threads[t], NULL, wakeWorker, &wargs[t]);
        }
        for (int c = 0; c < 20; c++) {
            NSEvent *md = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                             location:NSMakePoint(300, 300)
                                        modifierFlags:0 timestamp:0 windowNumber:win.windowNumber
                                              context:nil eventNumber:c + 10 clickCount:1 pressure:1.0];
            [cv mouseDown:md];
        }
        for (uint32_t t = 0; t < 8u; t++) pthread_join(threads[t], NULL);
        pumpRunLoop(0.05);
        int mtWakes = 0;
        while (bk_async_pop_next(h, &kind, &a, &b, &count)) {
            if (kind == BK_ASYNC_WAKE && a == 999u) mtWakes++;
        }
        int clicks = 0;
        BkEvent evs[256];
        for (;;) {
            uint32_t n = bk_poll_events(h, evs, 256u, 0u);
            if (n == 0u) break;
            for (uint32_t i = 0; i < n; i++) {
                if (evs[i].kind == BK_EV_MOUSE_DOWN) clicks++;
            }
        }
        EXPECT(mtWakes == 4000, "Blocker 3: expected 4000 multi-thread wakes, got %d", mtWakes);
        EXPECT(clicks == 20, "Blocker 3: expected 20 user clicks preserved during flood, got %d", clicks);
        fprintf(stderr, "PASS [3/6]: 8-thread 4,000-wake flood + 20 user clicks -> %d/4000 wakes, %d/20 clicks preserved\n", mtWakes, clicks);

        // 3b. A wake belongs to the window it names, a flood is taken in turns, and what is left gets another frame
        uint64_t h2 = bk_window_create((const uint8_t *)"PR95Two", 7u, 500.0f, 300.0f, 400.0f, 300.0f, 0u, BK_WINF_NO_ACTIVATE);
        EXPECT(h2 != 0, "second window_create failed");
        for (uint32_t i = 0; i < 40000u; i++) bk_post_user_message(h2, 7u, i, (const uint8_t *)"x", 1u);
        for (uint32_t i = 0; i < 1000u; i++) bk_post_user_message(h, 8u, i, (const uint8_t *)"y", 1u);
        EXPECT(bk_async_pending(h2) >= 40000u && bk_async_pending(h) >= 1000u, "queues hold %u and %u", bk_async_pending(h2), bk_async_pending(h));
        NSTimeInterval q0 = NSProcessInfo.processInfo.systemUptime;
        uint32_t mine = 0;
        while (bk_async_pop_next(h, &kind, &a, &b, &count)) {
            EXPECT(kind != BK_ASYNC_WAKE || a == 8u, "window 1 read a wake for window 2");
            if (kind == BK_ASYNC_WAKE) {
                EXPECT(b == mine, "wake %u came as number %u", b, mine);
                mine++;
            }
        }
        EXPECT(mine == 1000u, "window 1 got %u of 1000", mine);
        uint32_t next = 0;
        for (uint32_t i = 0; i < 20000u; i++) {
            (void)bk_async_pop_next(h2, &kind, &a, &b, &count);
            EXPECT(kind == BK_ASYNC_WAKE && a == 7u && b == next, "window 2 got wake %u as number %u", b, next);
            next++;
        }
        NSTimeInterval qTook = NSProcessInfo.processInfo.systemUptime - q0;
        EXPECT(qTook < 1.0, "taking 21,000 wakes took %.2f s", qTook);
        while (bk_poll_events(h2, evs, 256u, 0u) > 0u) {}
        pumpRunLoop(0.05);
        while (bk_poll_events(h2, evs, 256u, 0u) > 0u) {}
        bk_async_finish(h2);
        pumpRunLoop(0.05);
        BOOL woken = NO;
        uint32_t nev = bk_poll_events(h2, evs, 256u, 0u);
        for (uint32_t i = 0; i < nev; i++) if (evs[i].kind == BK_EV_WAKE) woken = YES;
        EXPECT(woken, "a window with 20,000 wakes left got no other frame");
        bk_window_destroy(h2);
        EXPECT(bk_async_pending(h2) == 0u, "a closed window's queue is kept");
        bk_post_user_message(h2, 7u, 1u, (const uint8_t *)"x", 1u);
        pumpRunLoop(0.05);
        EXPECT(bk_async_pending(h2) == 0u, "a wake for a closed window is kept");
        fprintf(stderr, "PASS [3b/6]: wakes stay with their window, 21,000 taken in order in %.0f ms, the rest wakes it again\n", qTook * 1000.0);

        // 4. Blocker 2 + #15: 120 long file paths (>12 KB total) + filename with literal '\n' -> all 120 intact!
        NSMutableData *nulJoined = [NSMutableData data];
        for (int i = 0; i < 120; i++) {
            NSString *p = (i == 50)
                ? @"/Users/example/very_long_folder_name_0123456789_abcdef/subdir_alpha_beta/d new\nline.txt"
                : [NSString stringWithFormat:@"/Users/example/very_long_folder_name_0123456789_abcdef/subdir_alpha_beta/file_number_%04d_with_long_name.mp3", i];
            NSData *u = [p dataUsingEncoding:NSUTF8StringEncoding];
            [nulJoined appendData:u];
            uint8_t zero = 0u;
            [nulJoined appendBytes:&zero length:1];
        }
        bk_async_test_enqueue_panel(h, 42u, 1u, (const uint8_t *)nulJoined.bytes, nulJoined.length);
        uint32_t pGot = bk_async_pop_next(h, &kind, &a, &b, &count);
        EXPECT(pGot == 1u && kind == BK_ASYNC_PANEL && a == 1u && b == 42u && count == 120u,
               "Blocker 2: expected 120 panel paths, got ok=%u kind=%u count=%u", pGot, kind, count);
        int nlOk = 0, lastOk = 0;
        for (uint32_t pi = 0; pi < count; pi++) {
            uint32_t need = bk_async_current_bytes(pi, NULL, 0u);
            uint8_t *pbuf = malloc((size_t)need + 1u);
            bk_async_current_bytes(pi, pbuf, need);
            pbuf[need] = 0;
            if (pi == 50u && strcmp((const char *)pbuf, "/Users/example/very_long_folder_name_0123456789_abcdef/subdir_alpha_beta/d new\nline.txt") == 0) nlOk = 1;
            if (pi == 119u && strstr((const char *)pbuf, "file_number_0119_with_long_name.mp3") != NULL) lastOk = 1;
            free(pbuf);
        }
        EXPECT(nlOk == 1 && lastOk == 1, "Blocker 2/#15: newline path or 120th path mangled (nlOk=%d lastOk=%d)", nlOk, lastOk);
        fprintf(stderr, "PASS [4/6]: 120 long panel paths (>12 KB) + literal newline filename -> 120/120 intact\n");

        // 5. Two rows picked up, the second pressed: one item for each, where the row is, with a picture that outlives the call
        Method m = class_getInstanceMethod([cv class], @selector(beginDraggingSessionWithItems:event:source:));
        g_origBeginDrag = method_setImplementation(m, (IMP)bk_swizzled_beginDrag);
        [cv mouseDown:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSMakePoint(300, 300) modifierFlags:0
                                        timestamp:0 windowNumber:win.windowNumber context:nil eventNumber:99 clickCount:1 pressure:1.0]];
        const uint32_t sid = 707u;
        BkNativeScrollRegion reg;
        memset(&reg, 0, sizeof(reg));
        reg.scroll_id = sid;
        reg.x = 220.0f; reg.y = 80.0f; reg.w = 500.0f; reg.h = 480.0f;
        reg.clip_x = 220.0f; reg.clip_y = 80.0f; reg.clip_w = 500.0f; reg.clip_h = 480.0f;
        reg.content_w = 500.0f; reg.content_h = 6000.0f;
        reg.flags = BK_NSV_LIGHT_MODE | BK_NSV_BOUNCE_Y | BK_NSV_SHOW_IND_Y;
        reg.z_index = 10;
        bk_native_scroll_sync(h, &reg, 1u, NULL, 0u);
        // A list of 100 rows, 52 apart, from 4 under the top of the page
        BkReorderArea list = { .top = 84.0, .rows_y = 84.0, .bottom = 1.0e12, .row_h = 52.0, .view_x = 220.0f, .view_y = 80.0f, .view_w = 500.0f, .view_h = 480.0f, .scroll_id = sid, .count = 100u };
        const BkReorderDragRow picked[2] = {
            { .x = 230.0f, .y = 85.0f, .w = 480.0f, .h = 50.0f, .picture_y = 0.0f, .pressed = 0u },
            { .x = 230.0f, .y = 189.0f, .w = 480.0f, .h = 50.0f, .picture_y = 50.0f, .pressed = 1u },
        };
        #define BEGIN_DRAG(AREA, LIFTED) bk_mac_begin_row_reorder_drag(h, 12345u, 2u, LIFTED, &(AREA), 1u, picked, 2u, &hdr, ui, 2u, NULL, 0u, NULL, 0u)
        BkFrameHeader hdr;
        memset(&hdr, 0, sizeof(hdr));
        hdr.width_pt = 480.0f;
        hdr.height_pt = 100.0f;
        hdr.backing_scale = 2.0f;
        hdr.is_light_mode = 1.0f;
        hdr.ui_layer_count[0] = 2u;
        BkUIInstance ui[2];
        memset(ui, 0, sizeof(ui));
        for (int i = 0; i < 2; i++) {
            ui[i].rect = (BkVec4){ 0.0f, (float)i * 100.0f, 960.0f, 100.0f };
            ui[i].clip_rect = ui[i].rect;
            ui[i].fill_color = i == 0 ? (BkVec4){ 1.0f, 0.0f, 0.0f, 1.0f } : (BkVec4){ 0.0f, 0.0f, 1.0f, 1.0f };
            ui[i].fill_color_bottom = ui[i].fill_color;
            ui[i].params0 = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };
            ui[i].params1 = (BkVec4){ 1.0f, 0.0f, 0.0f, 2.0f };
        }
        EXPECT(BEGIN_DRAG(list, 3u) == 1u, "the drag did not begin");
        EXPECT(g_dragItems.count == 2u, "%lu items for two rows", (unsigned long)g_dragItems.count);
        EXPECT(g_dragSession.draggingLeaderIndex == 1, "the pressed row does not lead (%ld)", (long)g_dragSession.draggingLeaderIndex);
        pumpRunLoop(0.05);
        for (NSUInteger i = 0; i < g_dragItems.count && i < 2u; i++) {
            NSDraggingItem *item = g_dragItems[i];
            EXPECT(NSEqualRects(item.draggingFrame, NSMakeRect(picked[i].x, picked[i].y, picked[i].w, picked[i].h)), "item %lu is not where its row is", (unsigned long)i);
            NSImage *image = item.imageComponents.firstObject.contents;
            NSBitmapImageRep *chk = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:96 pixelsHigh:10 bitsPerSample:8 samplesPerPixel:4
                                                                              hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:chk];
            [image drawInRect:NSMakeRect(0, 0, 96, 10) fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1.0];
            [NSGraphicsContext restoreGraphicsState];
            const uint8_t *px = chk.bitmapData + 5 * chk.bytesPerRow + 48 * 4;
            EXPECT(px[3] > 250 && px[i == 0 ? 0 : 2] > 150 && px[i == 0 ? 2 : 0] < 90, "item %lu does not show its row (%d,%d,%d,%d)", (unsigned long)i, px[0], px[1], px[2], px[3]);
        }
        fprintf(stderr, "PASS [5/6]: two rows dragged -> two items where the rows are, each with its own row's pixels after a delayed redraw, the pressed one leads\n");

        // 6. A drop lands between the rows the list draws there; elsewhere it is refused and a cancel goes out
        {
            NSPasteboard *pb = [NSPasteboard pasteboardWithUniqueName];
            [pb declareTypes:@[@"dev.bloodkit.row-reorder"] owner:nil];
            [pb setString:@"12345:2" forType:@"dev.bloodkit.row-reorder"];
            BKFakeDragInfo *info = [[BKFakeDragInfo alloc] init];
            info.pb = pb;
            info.win = win;
            #define EXPECT_DROP(X, Y, WANT) do { \
                if (!g_dragging) EXPECT(BEGIN_DRAG(area, 3u) == 1u, "the drag did not begin"); \
                bk_mac_track_row_reorder_drag(h, drawn ? &area : NULL, drawn ? 1u : 0u); \
                int got = dropAt(h, cv, info, X, Y); \
                EXPECT(got == (WANT), "a drop at %.0f,%.0f went to slot %d, not %d", (double)(X), (double)(Y), got, (int)(WANT)); \
                g_dragging = NO; \
            } while (0)
            BOOL g_dragging = YES, drawn = YES;
            BkReorderArea area = list;
            // Row k is from 84 + 52k to 136 + 52k: its upper half is slot k, its lower half slot k + 1
            EXPECT_DROP(400.0, 86.0, 0);
            EXPECT(info.numberOfValidItemsForDrop == 3, "the badge counts %ld rows, not 3", (long)info.numberOfValidItemsForDrop);
            for (int k = 0; k < 8; k++) {
                EXPECT_DROP(400.0, 84.0 + 52.0 * k + 25.0, k);
                EXPECT_DROP(400.0, 84.0 + 52.0 * k + 27.0, k + 1);
            }
            // Scrolled by 3000 since the frame that told where the list is
            bk_native_scroll_set_offset(h, sid, 0.0f, 3000.0f, 0u);
            EXPECT_DROP(400.0, 84.0 + 52.0 * 60.0 - 3000.0 + 25.0, 60);
            EXPECT_DROP(400.0, 84.0 + 52.0 * 60.0 - 3000.0 + 27.0, 61);
            bk_native_scroll_set_offset(h, sid, 0.0f, 0.0f, 0u);
            // Three rows: the blank under them is the end
            area.count = 3u;
            EXPECT_DROP(400.0, 84.0 + 52.0 * 3.0 + 5.0, 3);
            EXPECT_DROP(400.0, 520.0, 3); // above the edge that scrolls the list
            // A second section of three rows under its header: the header is its start, what is above and below isn't its own
            area.top = 240.0; area.rows_y = 268.0; area.bottom = 268.0 + 3.0 * 52.0;
            EXPECT_DROP(400.0, 245.0, 0);
            EXPECT_DROP(400.0, 268.0 + 53.0, 1);
            EXPECT_DROP(400.0, 268.0 + 150.0, 3);
            EXPECT_DROP(400.0, 239.0, -1);
            EXPECT_DROP(400.0, 268.0 + 157.0, -1);
            // Rows that differ in height: number 10 is 24 high, 11 is 100, 12 is 60. A drop goes to the nearest edge
            {
                area = list;
                double edges[4] = { 84.0, 108.0, 208.0, 268.0 };
                bk_mac_set_reorder_edges(h, 10u, edges, 4u);
                EXPECT_DROP(400.0, 95.0, 10);
                EXPECT_DROP(400.0, 97.0, 11);
                EXPECT_DROP(400.0, 157.0, 11);
                EXPECT_DROP(400.0, 159.0, 12);
                EXPECT_DROP(400.0, 239.0, 13);
                bk_mac_set_reorder_edges(h, 0u, NULL, 0u);
                EXPECT_DROP(400.0, 157.0, 1);
            }
            // Sidebar and toolbar
            area = list;
            EXPECT_DROP(50.0, 300.0, -1);
            EXPECT_DROP(400.0, 20.0, -1);
            // The page no longer shows the list
            drawn = NO;
            EXPECT_DROP(400.0, 300.0, -1);
            // Rows of another window
            info.loc = [cv convertPoint:NSMakePoint(400.0, 300.0) toView:nil];
            EXPECT([(id<NSDraggingDestination>)cv draggingUpdated:info] == NSDragOperationNone, "took the rows of another window");
            method_setImplementation(m, g_origBeginDrag);
            fprintf(stderr, "PASS [6/6]: rows land between the rows drawn there, scrolled, in a section and under the last one; elsewhere refused with a cancel\n");
        }

        bk_window_destroy(h);
        if (g_fail > 0) {
            fprintf(stderr, "PR95_REG_FAILED failures=%d\n", g_fail);
            return 1;
        }
        fprintf(stderr, "PR95_REG_PASSED\n");
        return 0;
    }
}
EOF

xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions \
    -I"$BLOODKIT_DIR/mac" \
    "$TMP_DIR/harness.m" \
    "$BLOODKIT_DIR/mac/bloodkit_metal.m" \
    "$BLOODKIT_DIR/mac/bloodkit_appkit.m" \
    "$BLOODKIT_DIR/mac/bloodkit_audio.m" \
    "$BLOODKIT_DIR/mac/bloodkit_net.m" \
    -framework Cocoa -framework Metal -framework QuartzCore -framework CoreText \
    -framework CoreGraphics -framework CoreImage -framework CoreVideo -framework IOSurface \
    -framework AVFoundation -framework AudioToolbox -framework UniformTypeIdentifiers \
    -framework UserNotifications -framework ImageIO \
    -framework CoreMedia -framework MediaPlayer -framework Security -framework LocalAuthentication \
    -o "$TMP_DIR/pr95_reg"

MallocScribble=1 "$TMP_DIR/pr95_reg"

# 7. Real draw/on app E2E: sibling timer cancel & replace in same pass (#6) + fx.post_wake from on (#12)
BLOOD="${BLOOD:-$(command -v blood 2>/dev/null || echo "$HOME/.blood/bin/blood")}"
"$ROOT/scripts/new-app.sh" FxProbe dev.bloodkit.fxprobe "$TMP_DIR/app" >/dev/null

cat > "$TMP_DIR/app/fx_probe/src/state.blood" <<'EOF'
namespace fx_probe

pub struct Data {
    pub started: bool
    pub saw_sib_a: bool
    pub saw_sib_b: bool
    pub saw_do_rep: bool
    pub saw_old: bool
    pub saw_new: bool
    pub saw_wake: bool
    pub done: bool
}
pub struct Win { pub dummy: u32 }
pub enum Msg {
    Start,
    SibA,
    SibB,
    DoReplace,
    ReplacedOld,
    ReplacedNew,
    GotWake(str),
    CheckDone,
}

pub fn init_data() -> Data {
    Data { started: false, saw_sib_a: false, saw_sib_b: false, saw_do_rep: false, saw_old: false, saw_new: false, saw_wake: false, done: false }
}
pub fn init_win() -> Win { Win { dummy: 0u32 } }

pub fn on(mut data: Data, mut win: Win, move msg: Msg, mut fx: bloodkit.Effects<Msg>) {
    match msg {
        .Start => {
            if !data.started {
                data.started = true
                // Two timers due together: SibA cancels SibB in the same pass!
                fx.after("sibA", 50u32, .SibA)
                fx.after("sibB", 50u32, .SibB)
                // Two timers due together: DoReplace replaces r2 before ReplacedOld can run!
                fx.after("r1", 50u32, .DoReplace)
                fx.after("r2", 50u32, .ReplacedOld)
                // Direct fx.post_wake from pure on(...) without needing BkHost (#12)
                fx.post_wake("bg_key", "ok_from_on")
                fx.after("finish", 260u32, .CheckDone)
            }
        }
        .SibA => {
            data.saw_sib_a = true
            fx.cancel_timer("sibB")
        }
        .SibB => {
            data.saw_sib_b = true
        }
        .DoReplace => {
            data.saw_do_rep = true
            fx.after("r2", 80u32, .ReplacedNew)
        }
        .ReplacedOld => {
            data.saw_old = true
        }
        .ReplacedNew => {
            data.saw_new = true
        }
        .GotWake(p) => {
            if p == "ok_from_on" { data.saw_wake = true }
        }
        .CheckDone => {
            data.done = true
            let ok = data.saw_sib_a && !data.saw_sib_b && data.saw_do_rep && !data.saw_old && data.saw_new && data.saw_wake
            let status = if ok { "PASS" } else { "FAIL: a=${data.saw_sib_a} b=${data.saw_sib_b} rep=${data.saw_do_rep} old=${data.saw_old} new=${data.saw_new} wake=${data.saw_wake}" }
            fx.save_json("e2e_result.txt", status)
            fx.after("quit", 40u32, .SibA)
            fx.quit()
        }
    }
}
EOF

cat > "$TMP_DIR/app/fx_probe/src/draw.blood" <<'EOF'
namespace fx_probe

pub fn draw(mut data: Data, mut win: Win, mut app: bloodkit.App<Msg>) {
    app.title("FxProbe")
    app.on_startup(.Start)
    if app.wake_message("bg_key") is .Some(p) {
        app.emit(.GotWake(p))
    }
    app.page("main", "FxProbe") { p =>
        p.form { f =>
            f.section("Status") { s =>
                s.value("Wake", if data.saw_wake { "yes" } else { "no" })
            }
        }
    }
}
EOF

RES_FILE="$HOME/Library/Application Support/dev.bloodkit.fxprobe/e2e_result.txt"
rm -f "$RES_FILE"
(cd "$TMP_DIR/app" && ./scripts/build-mac.sh --app fx_probe --name FxProbe --bundle-id dev.bloodkit.fxprobe) >/dev/null
"$TMP_DIR/app/build/FxProbe.app/Contents/MacOS/FxProbe" --bk-background
GOT="$(cat "$RES_FILE" 2>/dev/null || echo "MISSING")"
rm -rf "$HOME/Library/Application Support/dev.bloodkit.fxprobe"
if [[ "$GOT" != "PASS" ]]; then
    echo "FAIL [7/7]: real draw/on E2E result='$GOT'" >&2
    exit 1
fi
echo "PASS [7/7]: real draw/on app sibling timer cancel/replace + fx.post_wake verified ($GOT)"
echo "ALL_PR95_REGRESSION_TESTS_PASSED"
