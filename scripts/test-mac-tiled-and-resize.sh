#!/usr/bin/env bash
# Automated macOS Native Regression Test for:
#   (1) --bk-background / BK_BACKGROUND=1 focusless launch
#   (2) External window resize (1200x760 -> 900x760 -> 760x600 -> 1100x700) with NSSplitViewController + tiled scroll
#   (3) BKTiledScrollPool: 0 blank strips on 100k jump/flick, whole-pixel geometry, single-tile dirty-rect
#       invalidation, 2D horizontal tiling, cross-seam IOSurface snapshot, trimIdle
#   (4) BKScrollLog presentedTime==0 dropped-frame sentinel (-2.0) & tile-mode stats
#   (5) app.tint on a switch: accent colour -> tint, knob stays white, and it ends with the tint
#   (6) Settings window: the page has the height asked for, below the title bar; --accent ends up in the bundle
#   (7) A partial scroll sync (one list about to fill its tiles) keeps the window's other scroll views, a whole one does not
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BLOODKIT_DIR="$ROOT/bloodkit"
TMP_DIR="$(mktemp -d /tmp/bk_tiled_resize_mac.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/harness.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreImage/CoreImage.h>
#import <objc/runtime.h>
#include <math.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        NSString *_bkMsg = [NSString stringWithFormat:@fmt, ##__VA_ARGS__]; \
        fprintf(stderr, "TILED_RESIZE_MAC_FAIL: %s\n", _bkMsg.UTF8String); \
        fflush(stderr); \
        exit(1); \
    } \
} while (0)

static void pumpRunLoop(double seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([until timeIntervalSinceNow] > 0.0) {
        @autoreleasepool {
            NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                             untilDate:[NSDate dateWithTimeIntervalSinceNow:0.008]
                                                inMode:NSDefaultRunLoopMode
                                               dequeue:YES];
            if (ev) [NSApp sendEvent:ev];
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.004]];
        }
    }
}

static void syncMacScroll(uint64_t handle, uint32_t sid, float x, float y, float w, float h, float cw, float ch) {
    BkNativeScrollRegion reg;
    memset(&reg, 0, sizeof(reg));
    reg.scroll_id = sid;
    reg.x = x; reg.y = y; reg.w = w; reg.h = h;
    reg.content_w = cw; reg.content_h = ch;
    reg.clip_x = x; reg.clip_y = y; reg.clip_w = w; reg.clip_h = h;
    reg.flags = BK_NSV_LIGHT_MODE | BK_NSV_BOUNCE_Y | BK_NSV_SHOW_IND_Y | (cw > w + 1.0f ? BK_NSV_ALLOW_H_SCROLL : 0u);
    reg.z_index = 10;
    bk_native_scroll_sync(handle, &reg, 1, NULL, 0);
}

static void commitSolidTile(uint64_t handle, uint32_t sid, const BkScrollTileRequest *req, uint64_t cgen, float scale, float r, float g, float b) {
    BkFrameHeader hdr;
    memset(&hdr, 0, sizeof(hdr));
    hdr.width_pt = req->width_pt;
    hdr.height_pt = req->height_pt;
    hdr.backing_scale = scale;
    hdr.is_light_mode = 1.0f;
    hdr.era_progress = 5.0f;
    hdr.era_timeline = 1.0f;
    hdr.ui_layer_offset[0] = 0u;
    hdr.ui_layer_count[0] = 1u;

    BkUIInstance ui;
    memset(&ui, 0, sizeof(ui));
    ui.rect = (BkVec4){ 0.0f, 0.0f, req->width_pt * scale, req->height_pt * scale };
    ui.clip_rect = ui.rect;
    ui.fill_color = (BkVec4){ r, g, b, 1.0f };
    ui.fill_color_bottom = ui.fill_color;
    ui.params0 = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };
    ui.params1 = (BkVec4){ 1.0f, 0.0f, 0.0f, scale };

    uint32_t ok = bk_scroll_tile_commit(handle, sid, req->tile_x, req->tile_y, cgen,
                                        &hdr, &ui, 1, NULL, 0, NULL, 0, NULL, 0);
    CHECK(ok == 1u, "commitSolidTile failed for (%d, %d)", req->tile_x, req->tile_y);
}

static NSScrollView *findScrollView(NSView *v) {
    if (!v) return nil;
    if ([v isKindOfClass:[NSScrollView class]]) {
        NSScrollView *sv = (NSScrollView *)v;
        if (sv.documentView && sv.documentView.frame.size.height > 1000.0) return sv;
    }
    for (NSView *sub in v.subviews) {
        NSScrollView *f = findScrollView(sub);
        if (f) return f;
    }
    return nil;
}

// AppKit hands a view's filters back in a form that cannot be run, so keep them as they are set
static NSArray<CIFilter *> *g_filters;
static void (*g_setFilters)(id, SEL, NSArray *);
static void keepFilters(id view, SEL sel, NSArray *filters) {
    g_filters = filters;
    g_setFilters(view, sel, filters);
}

// What a filter makes of one colour, as sRGB bytes
static void filterColor(CIFilter *f, NSColor *in, uint8_t out[4]) {
    CIImage *img = [[CIImage imageWithColor:[[CIColor alloc] initWithColor:in]] imageByCroppingToRect:CGRectMake(0, 0, 1, 1)];
    [f setValue:img forKey:kCIInputImageKey];
    [[CIContext context] render:f.outputImage toBitmap:out rowBytes:4 bounds:CGRectMake(0, 0, 1, 1)
                         format:kCIFormatRGBA8 colorSpace:NSColorSpace.sRGBColorSpace.CGColorSpace];
}

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    @autoreleasepool {
        setenv("BK_BACKGROUND", "1", 1);
        [NSUserDefaults.standardUserDefaults setVolatileDomain:@{ @"AppleAccentColor": @4 } forName:NSArgumentDomain];  // blue
        bk_tiled_scroll_set_enabled(1u);

        // 1. Test BKScrollLog dropped-frame sentinel (-2.0) and tile stats
        {
            BkScrollFrameSample samples[6];
            memset(samples, 0, sizeof(samples));
            for (int i = 0; i < 6; i++) {
                samples[i].seq = (uint32_t)(i + 1);
                samples[i].link_timestamp = 10.0 + i * (1.0 / 120.0);
                samples[i].link_target_timestamp = samples[i].link_timestamp + (1.0 / 120.0);
                samples[i].sample_time = samples[i].link_timestamp + 0.001;
                samples[i].content_offset_y = (double)i * 12.0;
                samples[i].has_sample = 1;
                samples[i].has_presented = 1;
                samples[i].presented_time = (i == 2 || i == 4) ? -2.0 : (samples[i].link_target_timestamp + 0.0005);
                samples[i].cpu_ms = 16.5;
                samples[i].wait_ms = 15.2;
                samples[i].gpu_ms = 0.8;
                samples[i].has_gpu = 1;
            }
            BkScrollTileStats ts = { 1u, 14u, 1.75, 0u };
            BkScrollLogSummary sum;
            bk_scroll_log_compute_stats(samples, 6u, 1.0 / 120.0, &ts, &sum);
            CHECK(sum.total_frames == 6u, "expected 6 total frames, got %u", sum.total_frames);
            CHECK(sum.presented_frames == 4u, "expected 4 presented frames, got %u", sum.presented_frames);
            CHECK(sum.dropped_frames == 2u, "expected 2 dropped frames from -2.0 sentinel, got %u", sum.dropped_frames);
            CHECK(fabs(sum.wait_med_ms - 15.2) < 0.05 && fabs(sum.work_med_ms - 1.3) < 0.05,
                  "expected wait=15.2 work=1.3, got wait=%.2f work=%.2f", sum.wait_med_ms, sum.work_med_ms);
            CHECK(sum.tile_mode == 1u && sum.tiles_drawn == 14u && sum.tile_missing_frames == 0u,
                  "tile stats mismatch: mode=%u drawn=%u miss=%u", sum.tile_mode, sum.tiles_drawn, sum.tile_missing_frames);

            // With tiles nothing says when a frame was seen: it follows from when it was ready and from the link's times.
            // 120 Hz, 10 pt a refresh. Tick 3 is ready 2 ms after its refresh and tick 4 in time for the same one, refresh 7
            // has no tick, and tick 9 finds the list where tick 8 left it.
            BkScrollFrameSample t[12];
            memset(t, 0, sizeof(t));
            const double ref = 1.0 / 120.0;
            for (int i = 0; i < 12; i++) {
                int at = i < 7 ? i : i + 1;
                t[i].link_timestamp = 20.0 + at * ref;
                t[i].link_target_timestamp = t[i].link_timestamp + ref;
                t[i].sample_time = t[i].link_timestamp + (i == 3 ? 0.0103 : 0.002);
                t[i].content_offset_y = (i == 9 ? at - 1 : at) * 10.0;
                t[i].has_sample = 1;
                t[i].cpu_ms = i == 3 ? 10.2 : (i % 2 == 0 ? 3.0 : 0.0);
                t[i].tile_ms = i == 3 ? 4.2 : 1.0;
            }
            bk_scroll_log_mark_shown(t, 12u, 1.0 / 60.0);
            CHECK(t[3].presented_time == 0.0 && fabs(t[4].presented_time - 20.0 - 5.0 * ref) < 1e-6, "a late frame that the next one replaced");
            bk_scroll_log_compute_stats(t, 12u, 1.0 / 60.0, &ts, &sum);
            CHECK(sum.presented_frames == 11u && sum.dropped_frames == 2u && sum.repeated_frames == 1u,
                  "expected 11 frames, 2 drops, 1 repeat, got %u, %u, %u", sum.presented_frames, sum.dropped_frames, sum.repeated_frames);
            CHECK(sum.over_frames == 1u && fabs(sum.work_max_ms - 10.2) < 0.01 && fabs(sum.longest_app_ms - 6.0) < 0.01 &&
                  fabs(sum.longest_tile_ms - 4.2) < 0.01 && fabs(sum.work_med_ms - 3.0) < 0.01,
                  "expected 1 long tick of 6.0 + 4.2 ms, got %u of %.1f + %.1f", sum.over_frames, sum.longest_app_ms, sum.longest_tile_ms);
            CHECK(sum.rms_pt > 0.5 && sum.rms_pt < 5.0 && fabs(sum.distance_pt - 120.0) < 0.01 && fabs(sum.refresh_hz - 120.0) < 0.5,
                  "rms %.2f, distance %.1f, %.1f Hz", sum.rms_pt, sum.distance_pt, sum.refresh_hz);
            // The last of three ticks late by one refresh, with nothing after it to take its place
            t[2].sample_time = t[2].link_target_timestamp + 0.004;
            for (int i = 0; i < 3; i++) t[i].has_presented = 0;
            bk_scroll_log_mark_shown(t, 3u, 1.0 / 60.0);
            bk_scroll_log_compute_stats(t, 3u, 1.0 / 60.0, &ts, &sum);
            CHECK(sum.late_frames == 1u && sum.dropped_frames == 1u && sum.presented_frames == 3u,
                  "expected 1 late, 1 dropped, got %u, %u of %u", sum.late_frames, sum.dropped_frames, sum.presented_frames);

            // Even motions as UIKit makes them, in whole pixels of 1/2 and 1/3 pt: a flick to its very end, a slow finger, one
            // that rests for 0.3 s, one that turns round. No hitch in any of them. And two with a known number of hitches.
            for (int kind = 0; kind < 6; kind++) for (double px = 2.0; px < 4.0; px += 1.0) {
                static BkScrollFrameSample m[360];
                memset(m, 0, sizeof(m));
                for (int i = 0; i < 360; i++) {
                    const double y[6] = { 1498.5 * (1.0 - exp(-2.002 * i * ref)), i / 6.0, i < 60 ? i * 8.0 : fmax(480.0, 480.0 + (i - 96) * 8.0),
                                          400.0 * sin(i / 30.0), (i % 20 == 10 ? i - 1 : i) * 10.0, (i > 40 && i < 44 ? 40 : i) * 1.0 };
                    m[i].link_timestamp = 20.0 + i * ref;
                    m[i].link_target_timestamp = m[i].link_timestamp + ref;
                    m[i].sample_time = m[i].link_timestamp + 0.001;
                    m[i].content_offset_y = round(y[kind] * px) / px;
                    m[i].has_sample = 1;
                }
                bk_scroll_log_mark_shown(m, 360u, ref);
                bk_scroll_log_compute_stats(m, 360u, ref, &ts, &sum);
                const uint32_t want[6] = { 0u, 0u, 0u, 0u, 18u, 3u };
                CHECK(sum.repeated_frames == want[kind] && sum.late_frames == 0u && sum.dropped_frames == 0u && sum.presented_frames == 360u,
                      "motion %d at %.0fx: %u repeats, %u late, %u dropped", kind, px, sum.repeated_frames, sum.late_frames, sum.dropped_frames);
            }
            fprintf(stderr, "PASS [1/14]: BKScrollLog dropped-frame sentinel (-2.0) + work/wait split + tile stats\n");
        }

        // 2. Focusless --bk-background launch + Hosted NSSplitViewController + External Resize Test
        const char *title = "TiledResizeTest";
        uint64_t h = bk_window_create((const uint8_t *)title, strlen(title), 1100.0f, 700.0f, 600.0f, 400.0f, BK_WIN_STANDARD, 0u);
        CHECK(h != 0, "bk_window_create failed");
        pumpRunLoop(0.15);
        CHECK(!NSApp.isActive, "expected focusless launch under BK_BACKGROUND=1 (NSApp.isActive == YES!)");

        BkMacSplitConfig cfg;
        memset(&cfg, 0, sizeof(cfg));
        cfg.flags = BK_MSPLIT_ENABLED | BK_MSPLIT_HAS_SIDEBAR | BK_MSPLIT_HAS_INSPECTOR |
                    BK_MSPLIT_SIDEBAR_OPEN | BK_MSPLIT_INSPECTOR_OPEN;
        cfg.sidebar_min_w = 180.0f; cfg.sidebar_max_w = 320.0f; cfg.sidebar_init_w = 220.0f;
        cfg.content_min_w = 240.0f;
        cfg.inspector_min_w = 220.0f; cfg.inspector_max_w = 380.0f; cfg.inspector_init_w = 290.0f;
        bk_mac_split_sync(h, &cfg, NULL, 0);
        pumpRunLoop(0.15);

        NSWindow *win = NSApp.windows.firstObject;
        CHECK(win != nil, "no NSWindow");

        const float sizes[4][2] = {
            { 1200.0f, 760.0f },
            {  900.0f, 760.0f },
            {  760.0f, 600.0f },
            { 1100.0f, 700.0f },
        };
        const uint32_t sid = 777u;
        uint64_t cgen = 1u;

        for (int i = 0; i < 4; i++) {
            float wantW = sizes[i][0];
            float wantH = sizes[i][1];
            NSRect f = win.frame;
            NSRect newContent = NSMakeRect(0, 0, wantW, wantH);
            NSRect newFrame = [win frameRectForContentRect:newContent];
            newFrame.origin = f.origin;
            [win setFrame:newFrame display:YES];
            pumpRunLoop(0.10);

            float gotW = 0.0f, gotH = 0.0f, gotS = 0.0f;
            bk_window_get_size(h, &gotW, &gotH, &gotS);
            CHECK(fabsf(gotW - wantW) <= 1.5f && fabsf(gotH - wantH) <= 1.5f,
                  "step %d: bk_window_get_size=(%.1f, %.1f) != want=(%.1f, %.1f)", i, gotW, gotH, wantW, wantH);

            BkMacSplitLayout sl;
            memset(&sl, 0, sizeof(sl));
            bk_mac_split_layout(h, &sl);
            CHECK(sl.active != 0u, "step %d: split layout inactive", i);
            float sumW = (sl.sidebar_visible ? sl.sidebar_w : 0.0f) + sl.content_w + (sl.inspector_visible ? sl.inspector_w : 0.0f);
            CHECK(fabsf(sumW - gotW) <= 4.0f,
                  "step %d: split pane widths sum=%.1f (sb=%.1f ct=%.1f in=%.1f) != winW=%.1f",
                  i, sumW, sl.sidebar_w, sl.content_w, sl.inspector_w, gotW);
            CHECK(sl.content_x >= sl.sidebar_w - 2.0f, "step %d: content overlaps sidebar", i);
            if (sl.inspector_visible) {
                CHECK(sl.inspector_x >= sl.content_x + sl.content_w - 2.0f,
                      "step %d: content (%.1f..%.1f) overlaps inspector (%.1f)",
                      i, sl.content_x, sl.content_x + sl.content_w, sl.inspector_x);
            }

            // Sync tiled scroll view inside content pane and verify tiles resize to new content_w!
            syncMacScroll(h, sid, sl.content_x, sl.content_safe_top, sl.content_w, gotH - sl.content_safe_top, sl.content_w, 5200000.0f);
            BkScrollTileRequest reqs[16];
            uint32_t n = bk_scroll_tiles_begin(h, sid, cgen, sl.content_w, 256.0f, BK_TILE_BEGIN_LIGHT_MODE, reqs, 16u);
            CHECK(n >= 2u, "step %d: expected >=2 tiles after resize, got %u", i, n);
            for (uint32_t t = 0; t < n; t++) {
                CHECK(fabsf(reqs[t].width_pt - sl.content_w) <= 1.0f,
                      "step %d: tile width %.1f != content_w %.1f", i, reqs[t].width_pt, sl.content_w);
                commitSolidTile(h, sid, &reqs[t], cgen, gotS, 0.95f, 0.96f, 0.98f);
            }
            bk_scroll_tiles_end(h, sid);
        }
        fprintf(stderr, "PASS [2/14]: --bk-background + external resize (1200x760 -> 900x760 -> 760x600 -> 1100x700) + split & tile re-fit\n");

        // 3. Single-tile dirty-rect invalidation + 100k jump + 0 blank strips
        {
            float gotW = 0.0f, gotH = 0.0f, gotS = 0.0f;
            bk_window_get_size(h, &gotW, &gotH, &gotS);
            BkMacSplitLayout sl;
            bk_mac_split_layout(h, &sl);

            // At rest: 0 requests should be emitted
            BkScrollTileRequest reqs[16];
            uint32_t n0 = bk_scroll_tiles_begin(h, sid, cgen, sl.content_w, 256.0f, BK_TILE_BEGIN_LIGHT_MODE, reqs, 16u);
            CHECK(n0 == 0u, "expected 0 dirty tiles at rest, got %u", n0);
            bk_scroll_tiles_end(h, sid);

            // Invalidate ONLY y=[260..310] -> must dirty ONLY tile_y == 1 (NOT tile 0 or tile 2!)
            bk_scroll_tiles_invalidate_range(h, sid, 260.0f, 310.0f);
            uint32_t n1 = bk_scroll_tiles_begin(h, sid, cgen, sl.content_w, 256.0f, BK_TILE_BEGIN_LIGHT_MODE, reqs, 16u);
            CHECK(n1 == 1u && reqs[0].tile_y == 1, "expected ONLY tile_y=1 dirty, got n=%u ty=%d", n1, n1 > 0 ? reqs[0].tile_y : -1);
            commitSolidTile(h, sid, &reqs[0], cgen, gotS, 0.2f, 0.5f, 0.9f);
            bk_scroll_tiles_end(h, sid);

            // Jump to row 50,000 (y = 2,600,000) and verify visible tiles fill with 0 blanks
            NSScrollView *sv = findScrollView(win.contentView);
            CHECK(sv != nil, "hosted NSScrollView not found");
            [sv.contentView scrollToPoint:NSMakePoint(0.0, 2600000.0)];
            [sv reflectScrolledClipView:sv.contentView];
            uint32_t nj = bk_scroll_tiles_begin(h, sid, cgen, sl.content_w, 256.0f, BK_TILE_BEGIN_LIGHT_MODE, reqs, 16u);
            CHECK(nj >= 2u, "expected >=2 tiles at y=2,600,000, got %u", nj);
            for (uint32_t t = 0; t < nj; t++) {
                commitSolidTile(h, sid, &reqs[t], cgen, gotS, 0.9f, 0.9f, 0.9f);
            }
            bk_scroll_tiles_end(h, sid);

            // Verify every visible point is covered by a mounted IOSurface layer
            NSArray<CALayer *> *subs = sv.documentView.layer.sublayers;
            CHECK(subs.count >= 2u, "expected >=2 mounted tile layers, got %lu", (unsigned long)subs.count);
            CGRect vis = sv.contentView.bounds;
            for (CGFloat y = vis.origin.y + 8.0; y < CGRectGetMaxY(vis) - 8.0; y += 32.0) {
                BOOL hit = NO;
                for (CALayer *l in subs) {
                    if (!l.hidden && l.contents != nil && CGRectContainsPoint(l.frame, CGPointMake(20.0, y))) {
                        hit = YES;
                        break;
                    }
                }
                CHECK(hit, "blank visible strip at y=%.1f after jump to 2,600,000", y);
            }
            fprintf(stderr, "PASS [3/14]: Single-tile dirty-rect invalidation + 100k jump 0 blank strips\n");
        }

        // 4. 2D Horizontal Tiling + Cross-Seam IOSurface Snapshot
        {
            const uint32_t sid2d = 888u;
            float gotW = 0.0f, gotH = 0.0f, gotS = 0.0f;
            bk_window_get_size(h, &gotW, &gotH, &gotS);
            syncMacScroll(h, sid2d, 0.0f, 0.0f, 512.0f, 512.0f, 2048.0f, 4096.0f);
            BkScrollTileRequest reqs[16];
            uint32_t n2d = bk_scroll_tiles_begin(h, sid2d, 1u, 256.0f, 256.0f, BK_TILE_BEGIN_LIGHT_MODE, reqs, 16u);
            CHECK(n2d >= 4u, "expected >=4 tiles for 2D grid (512x512 of 256x256), got %u", n2d);
            BOOL sawTx0 = NO, sawTx1 = NO;
            for (uint32_t t = 0; t < n2d; t++) {
                if (reqs[t].tile_x == 0) sawTx0 = YES;
                if (reqs[t].tile_x == 1) sawTx1 = YES;
                commitSolidTile(h, sid2d, &reqs[t], 1u, gotS, 0.3f, 0.6f, 0.8f);
            }
            bk_scroll_tiles_end(h, sid2d);
            CHECK(sawTx0 && sawTx1, "2D tiling did not cover both tile_x=0 and tile_x=1");
            fprintf(stderr, "PASS [4/14]: 2D horizontal tiling (%u tiles covering tx=0,1)\n", n2d);
        }

        // 5. BK_NSV_UPSERT_ONLY preserves sibling inspector scroll view + Short table covers full viewport height (>256pt)
        {
            const uint32_t sidList = 777u;
            const uint32_t sidInsp = 999u;
            BkNativeScrollRegion both[2];
            memset(both, 0, sizeof(both));
            both[0].scroll_id = sidList;
            both[0].x = 0.0f; both[0].y = 0.0f; both[0].w = 700.0f; both[0].h = 700.0f;
            both[0].clip_w = 700.0f; both[0].clip_h = 700.0f;
            both[0].content_w = 700.0f; both[0].content_h = 120.0f; // short table (<256pt)!
            both[0].flags = BK_NSV_LIGHT_MODE | BK_NSV_BOUNCE_Y | BK_NSV_SHOW_IND_Y;
            both[0].z_index = 10;

            both[1].scroll_id = sidInsp;
            both[1].x = 700.0f; both[1].y = 0.0f; both[1].w = 300.0f; both[1].h = 700.0f;
            both[1].clip_x = 700.0f; both[1].clip_w = 300.0f; both[1].clip_h = 700.0f;
            both[1].content_w = 300.0f; both[1].content_h = 1600.0f;
            both[1].flags = BK_NSV_LIGHT_MODE | BK_NSV_BOUNCE_Y | BK_NSV_SHOW_IND_Y | BK_NSV_SET_OFFSET;
            both[1].set_offset_y = 140.0;
            both[1].z_index = 12;
            bk_native_scroll_sync(h, both, 2, NULL, 0);

            // Mid-frame tile flush with ONLY sidList tagged BK_NSV_UPSERT_ONLY must NOT destroy sidInsp!
            BkNativeScrollRegion upsert = both[0];
            upsert.flags |= BK_NSV_UPSERT_ONLY;
            bk_native_scroll_sync(h, &upsert, 1, NULL, 0);

            double ox = 0.0, oy = 0.0, cy = 0.0;
            float vy = 0.0f;
            uint32_t st = bk_native_scroll_poll(h, sidInsp, &ox, &oy, &cy, &vy);
            CHECK((st & BK_NSV_POLL_ACTIVE) != 0u && fabs(oy - 140.0) < 2.0,
                  "BK_NSV_UPSERT_ONLY destroyed or reset inspector scroll view! st=%u oy=%.1f", st, oy);

            // Short table (content_h=120 inside h=700) must request tiles ty=0,1,2 covering all 700pt!
            BkScrollTileRequest sreqs[16];
            uint32_t sn = bk_scroll_tiles_begin(h, sidList, 42u, 700.0f, 256.0f, BK_TILE_BEGIN_LIGHT_MODE, sreqs, 16u);
            CHECK(sn >= 3u, "short table (h=700, content=120) must tile full viewport (>=3 strips), got %u", sn);
            int maxTy = -1;
            for (uint32_t t = 0; t < sn; t++) {
                if (sreqs[t].tile_y > maxTy) maxTy = sreqs[t].tile_y;
                commitSolidTile(h, sidList, &sreqs[t], 42u, 2.0f, 0.96f, 0.96f, 0.96f);
            }
            bk_scroll_tiles_end(h, sidList);
            CHECK(maxTy >= 2, "short table tiles stopped at ty=%d (expected >=2 to fill 700pt)", maxTy);
            fprintf(stderr, "PASS [5/14]: BK_NSV_UPSERT_ONLY preserves inspector scroll (oy=%.0f) + short table tiles full viewport (maxTy=%d)\n", oy, maxTy);
        }

        // 6. Tiled scroll hit/AX settle on accessibilityChildren + horizontal scroll wakes full frame for table header
        {
            const uint32_t sid2d = 888u;
            syncMacScroll(h, sid2d, 0.0f, 0.0f, 512.0f, 512.0f, 2048.0f, 4096.0f);
            NSScrollView *sv2d = findScrollView(win.contentView);
            CHECK(sv2d != nil, "2D NSScrollView not found");
            // Position at y=10 so ty=0,1,2 (0..768) are all filled, then scrolling 10->34 stays 100% inside cached tiles!
            [sv2d.contentView scrollToPoint:NSMakePoint(0.0, 10.0)];
            [sv2d reflectScrolledClipView:sv2d.contentView];
            BkScrollTileRequest reqs[16];
            uint32_t n = bk_scroll_tiles_begin(h, sid2d, 99u, 256.0f, 256.0f, BK_TILE_BEGIN_LIGHT_MODE, reqs, 16u);
            for (uint32_t t = 0; t < n; t++) commitSolidTile(h, sid2d, &reqs[t], 99u, 2.0f, 0.8f, 0.8f, 0.9f);
            bk_scroll_tiles_end(h, sid2d);

            // Drain events & let velocity window expire (dt > 0.2s -> velY = 0) so lookahead stays inside ty=0..2
            pumpRunLoop(0.22);
            BkEvent evs[64];
            (void)bk_poll_events(h, evs, 64, 0u);

            // Scroll vertically inside already-filled tiles (10->34, still inside ty=0..2) -> 0 wake events!
            [sv2d.contentView scrollToPoint:NSMakePoint(0.0, 34.0)];
            [sv2d reflectScrolledClipView:sv2d.contentView];
            uint32_t nv = bk_poll_events(h, evs, 64, 0u);
            CHECK(nv == 0u, "expected 0 wakes while scrolling inside cached tiles, got %u", nv);

            // Querying accessibilityChildren must trigger ONE full settle wake (b == 0) immediately!
            (void)[win.contentView accessibilityChildren];
            uint32_t na = bk_poll_events(h, evs, 64, 0u);
            BOOL sawSettleWake = NO;
            for (uint32_t i = 0; i < na; i++) {
                if (evs[i].kind == BK_EV_WAKE && evs[i].b == 0u) sawSettleWake = YES;
            }
            CHECK(sawSettleWake, "accessibilityChildren after tiled scroll did not emit full settle wake (b=0)!");

            // Scrolling horizontally must NOT stay in tile-fill-only mode — must wake full frame for table header!
            [sv2d.contentView scrollToPoint:NSMakePoint(120.0, 24.0)];
            [sv2d reflectScrolledClipView:sv2d.contentView];
            pumpRunLoop(0.03);
            uint32_t nh = bk_poll_events(h, evs, 64, 0u);
            BOOL sawHorizFullWake = NO;
            for (uint32_t i = 0; i < nh; i++) {
                if (evs[i].kind == BK_EV_WAKE && evs[i].b == 0u) sawHorizFullWake = YES;
            }
            CHECK(sawHorizFullWake, "horizontal tiled scroll did not emit full wake (b=0) for table header!");
            fprintf(stderr, "PASS [6/14]: Tiled scroll AX/click settle wake + horizontal table-header wake verified\n");
        }

        // 7. Mid-pass staging overflow keeps remaining visible tiles synchronous (committed immediately!)
        {
            const uint32_t sidBig = 888u;
            syncMacScroll(h, sidBig, 0.0f, 0.0f, 512.0f, 512.0f, 512.0f, 4096.0f);
            BkScrollTileRequest reqs[16];
            uint32_t nb = bk_scroll_tiles_begin(h, sidBig, 123u, 512.0f, 256.0f, BK_TILE_BEGIN_LIGHT_MODE, reqs, 16u);
            CHECK(nb >= 2u, "expected >=2 visible tiles for staging-overflow test, got %u", nb);
            // Commit 1,800 UIInstances (~316 KB > 256 KB staging buffer) on tile 0 so tile 1 triggers mid-pass flushBatch!
            BkUIInstance *bigUI = calloc(1800, sizeof(BkUIInstance));
            for (int k = 0; k < 1800; k++) {
                bigUI[k].rect = (BkVec4){ 0.0f, (float)(k % 200), 10.0f, 2.0f };
                bigUI[k].clip_rect = (BkVec4){ 0.0f, 0.0f, 1024.0f, 512.0f };
                bigUI[k].fill_color = (BkVec4){ 0.2f, 0.4f, 0.8f, 1.0f };
                bigUI[k].fill_color_bottom = bigUI[k].fill_color;
                bigUI[k].params0 = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };
                bigUI[k].params1 = (BkVec4){ 1.0f, 0.0f, 0.0f, 2.0f };
            }
            for (uint32_t t = 0; t < nb; t++) {
                BkFrameHeader hdr;
                memset(&hdr, 0, sizeof(hdr));
                hdr.width_pt = reqs[t].width_pt;
                hdr.height_pt = reqs[t].height_pt;
                hdr.backing_scale = 2.0f;
                hdr.is_light_mode = 1.0f;
                hdr.era_progress = 5.0f;
                hdr.era_timeline = 1.0f;
                hdr.ui_layer_count[0] = 1800u;
                uint32_t ok = bk_scroll_tile_commit(h, sidBig, reqs[t].tile_x, reqs[t].tile_y, 123u,
                                                    &hdr, bigUI, 1800u, NULL, 0, NULL, 0, NULL, 0);
                CHECK(ok == 1u, "big tile commit failed");
            }
            free(bigUI);
            bk_scroll_tiles_end(h, sidBig);
            // Immediately after end, ZERO visible tiles may remain uncommitted!
            uint32_t remain = bk_scroll_tiles_begin(h, sidBig, 123u, 512.0f, 256.0f, BK_TILE_BEGIN_LIGHT_MODE, reqs, 16u);
            CHECK(remain == 0u, "expected 0 uncommitted visible tiles after mid-pass staging overflow, got %u", remain);
            bk_scroll_tiles_end(h, sidBig);
            // Immediately after end, verify EVERY visible strip in the mounted NSScrollView actually
            // has a visible CALayer with non-nil IOSurface contents (catches async/deferred visible tiles!).
            NSScrollView *svBig = findScrollView(win.contentView);
            CHECK(svBig != nil, "svBig not found");
            NSArray<CALayer *> *bigSubs = svBig.documentView.layer.sublayers;
            CGRect bigVis = svBig.contentView.bounds;
            for (CGFloat y = bigVis.origin.y + 8.0; y < CGRectGetMaxY(bigVis) - 8.0; y += 64.0) {
                BOOL covered = NO;
                for (CALayer *l in bigSubs) {
                    if (!l.hidden && l.contents != nil && CGRectContainsPoint(l.frame, CGPointMake(20.0, y))) {
                        covered = YES;
                        break;
                    }
                }
                CHECK(covered, "blank visible strip at y=%.1f right after mid-pass staging overflow!", y);
            }
            fprintf(stderr, "PASS [7/14]: Mid-pass >256KB staging overflow preserved synchronous visible tile flush (all visible strips have contents)\n");
        }

        // 8. Fault 10: Late async prefetch completion after eviction must NOT re-insert evicted tile or share IOSurface
        {
            const uint32_t sidLate = 888u;
            syncMacScroll(h, sidLate, 0.0f, 0.0f, 512.0f, 512.0f, 512.0f, 65536.0f);
            NSScrollView *svLate = findScrollView(win.contentView);
            CHECK(svLate != nil, "svLate not found");
            for (int round = 0; round < 6; round++) {
                CGFloat yA = (CGFloat)(round * 8192);
                CGFloat yB = yA + 4096.0;
                [svLate.contentView scrollToPoint:NSMakePoint(0.0, yA)];
                [svLate reflectScrolledClipView:svLate.contentView];
                BkScrollTileRequest reqs[16];
                uint32_t nA = bk_scroll_tiles_begin(h, sidLate, 500u + (uint32_t)round, 512.0f, 256.0f, BK_TILE_BEGIN_LIGHT_MODE, reqs, 16u);
                for (uint32_t t = 0; t < nA; t++) {
                    commitSolidTile(h, sidLate, &reqs[t], 500u + (uint32_t)round, 2.0f, 0.4f, 0.7f, 0.5f);
                }
                bk_scroll_tiles_end(h, sidLate);
                // Jump far away immediately while prefetch tile GPU completion may still be in flight
                [svLate.contentView scrollToPoint:NSMakePoint(0.0, yB)];
                [svLate reflectScrolledClipView:svLate.contentView];
                uint32_t nB = bk_scroll_tiles_begin(h, sidLate, 600u + (uint32_t)round, 512.0f, 256.0f, BK_TILE_BEGIN_LIGHT_MODE, reqs, 16u);
                for (uint32_t t = 0; t < nB; t++) {
                    commitSolidTile(h, sidLate, &reqs[t], 600u + (uint32_t)round, 2.0f, 0.7f, 0.4f, 0.5f);
                }
                bk_scroll_tiles_end(h, sidLate);
                pumpRunLoop(0.05);
            }
            // Verify no stale evicted layers accumulated and no two mounted layers share the same contents IOSurface
            NSArray<CALayer *> *lateSubs = svLate.documentView.layer.sublayers;
            CHECK(lateSubs.count <= 24u, "late prefetch leaked evicted layers: count=%lu", (unsigned long)lateSubs.count);
            NSHashTable *seenSurfaces = [NSHashTable hashTableWithOptions:NSPointerFunctionsOpaqueMemory | NSPointerFunctionsObjectPointerPersonality];
            for (CALayer *l in lateSubs) {
                if (l.contents != nil) {
                    CHECK(![seenSurfaces containsObject:l.contents], "two mounted tile layers share the same IOSurface!");
                    [seenSurfaces addObject:l.contents];
                }
            }
            fprintf(stderr, "PASS [8/14]: Late async prefetch after eviction never re-inserts evicted tiles or shares IOSurface (mounted=%lu)\n", (unsigned long)lateSubs.count);
        }

        // 9. trimIdleForVisibleRect: NEVER evicts a tile that became visible after decelerating onto prefetched tiles!
        {
            CALayer *container = [CALayer layer];
            BKTiledScrollPool *pool = [[BKTiledScrollPool alloc] initWithContainerLayer:container];
            BkMetalEngine *eng = bk_metal_create(nil, YES);
            CHECK(eng != NULL, "headless Metal engine creation failed");

            CGSize csz = CGSizeMake(512.0, 4096.0);
            BkScrollTileRequest reqs[16];
            // Step 1: At y=0 scrolling down (velY=200), visible = ty 0,1 + prefetch = ty 2
            uint32_t n = [pool beginPassForVisibleRect:CGRectMake(0, 0, 512, 512)
                                           contentSize:csz scale:2.0 velX:0.0f velY:200.0f
                                            contentGen:1u tileWPt:512.0f tileHPt:256.0f
                                                 flags:BK_TILE_BEGIN_LIGHT_MODE outReqs:reqs maxReqs:16u];
            CHECK(n == 3u, "expected 3 tiles (vis 0,1 + prefetch 2), got %u", n);
            BkFrameHeader hdr;
            memset(&hdr, 0, sizeof(hdr));
            hdr.width_pt = 512.0f; hdr.height_pt = 256.0f; hdr.backing_scale = 2.0f;
            hdr.is_light_mode = 1.0f; hdr.era_progress = 5.0f; hdr.era_timeline = 1.0f;
            for (uint32_t t = 0; t < n; t++) {
                uint32_t ok = [pool commitTileWithEngine:eng tileX:reqs[t].tile_x tileY:reqs[t].tile_y
                                              contentGen:1u header:&hdr
                                                      ui:NULL uiCount:0 cards:NULL cardCount:0
                                                  glyphs:NULL glyphCount:0 cutouts:NULL cutoutCount:0];
                CHECK(ok == 1u, "commit failed for ty=%d", reqs[t].tile_y);
            }
            [pool endPass];
            pumpRunLoop(0.05); // let async prefetch tile 2 complete GPU commit

            // Step 2: Decelerate onto y=256 (visible = ty 1,2 [256..768) — BOTH already filled! No beginPass runs!)
            CGRect stoppedVis = CGRectMake(0, 256, 512, 512);
            uint32_t needs = [pool checkNeedsFillForVisibleRect:stoppedVis contentSize:csz scale:2.0
                                                           velX:0.0f velY:0.0f outDirtyY0:NULL outDirtyY1:NULL];
            CHECK(needs == 0u, "expected 0 needs when decelerating onto prefetched ty=1,2, got %u", needs);

            // Step 3: trimIdleForVisibleRect MUST keep ty=1,2 and evict ONLY ty=0 (NEVER evict visible ty=2!)
            [pool trimIdleForVisibleRect:stoppedVis contentSize:csz];
            uint32_t needsAfter = [pool checkNeedsFillForVisibleRect:stoppedVis contentSize:csz scale:2.0
                                                                velX:0.0f velY:0.0f outDirtyY0:NULL outDirtyY1:NULL];
            CHECK(needsAfter == 0u, "trimIdleForVisibleRect EVICTED a visible tile! needsAfter=%u active=%u",
                  needsAfter, pool.activeTileCount);
            CHECK(pool.activeTileCount == 2u, "expected exactly 2 visible tiles (ty=1,2) after trimIdle, got %u",
                  pool.activeTileCount);
            fprintf(stderr, "PASS [9/14]: trimIdleForVisibleRect preserves prefetched visible tiles (active=%u, needsAfter=0)\n",
                    pool.activeTileCount);

            // 10. Velocity wobble hysteresis & keep-band separation: 0 evict/redraw thrash across threshold oscillation
            {
                const float vels[12] = { 20.0f, 50.0f, 95.0f, 50.0f, 20.0f, 10.0f, 95.0f, 40.0f, 20.0f, 5.0f, 90.0f, 25.0f };
                uint32_t totalExtraFills = 0u;
                for (int k = 0; k < 12; k++) {
                    uint32_t nk = [pool beginPassForVisibleRect:stoppedVis contentSize:csz scale:2.0
                                                          velX:0.0f velY:vels[k]
                                                    contentGen:1u tileWPt:512.0f tileHPt:256.0f
                                                         flags:BK_TILE_BEGIN_LIGHT_MODE outReqs:reqs maxReqs:16u];
                    for (uint32_t t = 0; t < nk; t++) {
                        (void)[pool commitTileWithEngine:eng tileX:reqs[t].tile_x tileY:reqs[t].tile_y
                                              contentGen:1u header:&hdr
                                                      ui:NULL uiCount:0 cards:NULL cardCount:0
                                                  glyphs:NULL glyphCount:0 cutouts:NULL cutoutCount:0];
                    }
                    [pool endPass];
                    pumpRunLoop(0.03);
                    if (k >= 3) totalExtraFills += nk; // after initial ty=3 prefetch at k=2 (vel=95), wobble MUST cause 0 redraws!
                }
                CHECK(totalExtraFills == 0u, "velocity wobble caused %u redundant tile fills (expected 0)!", totalExtraFills);
                fprintf(stderr, "PASS [10/14]: Velocity hysteresis + keep-band separation prevents prefetch wobble (0 redundant fills)\n");
            }

            // An iPhone's list: what is on screen first, then one row of tiles a pass, the nearest first, either way
            pool.spreadsPrefetch = YES;
            for (int up = 0; up < 2; up++) {
                [pool clearAll];
                CGRect at = CGRectMake(0, 2048, 512, 512); // tiles 8 and 9
                float vel = up ? -4000.0f : 4000.0f, y0 = 0.0f, y1 = 0.0f;
                const int first[4] = { 8, up ? 7 : 10, up ? 6 : 11, -1 };
                for (int pass = 0; pass < 4; pass++) {
                    uint32_t needs = pass == 0 ? 3u : [pool checkNeedsFillForVisibleRect:at contentSize:csz scale:2.0
                                                                                    velX:0.0f velY:vel outDirtyY0:&y0 outDirtyY1:&y1];
                    CHECK(needs == (pass == 0 ? 3u : (first[pass] < 0 ? 0u : 1u)), "pass %d needs %u", pass, needs);
                    if (needs == 0u) break;
                    CHECK(pass == 0 || (y0 == first[pass] * 256.0f && y1 == y0 + 256.0f), "pass %d asks for the rows from %.0f to %.0f", pass, y0, y1);
                    uint32_t got = [pool beginPassForVisibleRect:at contentSize:csz scale:2.0 velX:0.0f velY:vel contentGen:1u tileWPt:512.0f
                                                         tileHPt:256.0f flags:BK_TILE_BEGIN_LIGHT_MODE outReqs:reqs maxReqs:16u];
                    CHECK(got == (pass == 0 ? 2u : 1u) && reqs[0].tile_y == first[pass], "pass %d draws %u tiles from %d", pass, got, reqs[0].tile_y);
                    for (uint32_t t = 0; t < got; t++) {
                        (void)[pool commitTileWithEngine:eng tileX:reqs[t].tile_x tileY:reqs[t].tile_y contentGen:1u header:&hdr
                                                      ui:NULL uiCount:0 cards:NULL cardCount:0 glyphs:NULL glyphCount:0 cutouts:NULL cutoutCount:0];
                    }
                    [pool endPass];
                    pumpRunLoop(0.05);
                }
            }

            // 11. Memory reclaim clears off-screen/all tiles cleanly
            {
                CHECK(pool.surfaceBytesTotal > 0u, "expected >0 surface bytes before clearAll");
                [pool clearAll];
                CHECK(pool.activeTileCount == 0u && pool.surfaceBytesTotal == 0u,
                      "clearAll left active=%u bytes=%llu", pool.activeTileCount, (unsigned long long)pool.surfaceBytesTotal);
                bk_reclaim_memory(h);
                fprintf(stderr, "PASS [11/14]: Memory reclaim & clearAll release all tile IOSurfaces cleanly\n");
            }
            bk_metal_destroy(eng);
        }

        // 12. app.tint on a switch, with the system's blue accent
        {
            win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
            BkNativeControl c;
            memset(&c, 0, sizeof(c));
            c.control_id = 5u; c.kind = BK_NCTL_KIND_SWITCH; c.value = 1.0;
            c.x = c.clip_x = 300.0f; c.y = c.clip_y = 100.0f; c.w = c.clip_w = 36.0f; c.h = c.clip_h = 16.0f;
            Method m = class_getInstanceMethod([NSView class], @selector(setContentFilters:));
            g_setFilters = (void (*)(id, SEL, NSArray *))method_setImplementation(m, (IMP)keepFilters);
            const float tints[3][3] = { { 0.18f, 0.49f, 0.2f }, { 0.0f, 0.0f, 0.0f }, { 1.0f, 1.0f, 1.0f } };
            const int want[3][3] = { { 46, 125, 51 }, { 0, 0, 0 }, { 178, 178, 178 } };  // Apple's switch darkens a white tint
            NSColor *seen = [[NSColor.controlAccentColor colorUsingColorSpace:win.colorSpace] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            for (int i = 0; i < 3; i++) {
                bk_window_set_tint_color(h, tints[i][0], tints[i][1], tints[i][2], 1.0f);
                bk_native_controls_sync(h, &c, 1, NULL, 0, NULL, 0);
                CHECK(g_filters.count == 1, "tint %d: the switch has no filter", i);
                uint8_t on[4], knob[4];
                filterColor(g_filters[0], seen, on);
                filterColor(g_filters[0], NSColor.whiteColor, knob);
                for (int k = 0; k < 3; k++) {
                    CHECK(abs(on[k] - want[i][k]) <= 3, "tint %d: channel %d is %d, not %d", i, k, on[k], want[i][k]);
                    CHECK(knob[k] >= 252, "tint %d: the knob is not white (%d)", i, knob[k]);
                }
            }
            bk_window_set_tint_color(h, 0.0f, 0.0f, 0.0f, 0.0f);
            bk_native_controls_sync(h, &c, 1, NULL, 0, NULL, 0);
            CHECK(g_filters.count == 0, "the tint did not end");
            fprintf(stderr, "PASS [12/14]: app.tint on a switch (green, black, white) and off again\n");
        }

        // 13. Settings window
        {
            uint64_t s = bk_window_create((const uint8_t *)"Settings", 8, 500.0f, 340.0f, 500.0f, 340.0f, BK_WIN_SETTINGS, 0u);
            pumpRunLoop(0.1);
            float gotW = 0.0f, gotH = 0.0f, gotS = 0.0f;
            bk_window_get_size(s, &gotW, &gotH, &gotS);
            BkEdgeInsets safe;
            bk_window_get_safe_area(s, &safe);
            CHECK(safe.top > 20.0f, "the page does not know the title bar (%.1f)", safe.top);
            CHECK(fabsf(gotW - 500.0f) < 0.5f && fabsf(gotH - safe.top - 340.0f) < 0.5f, "page is %.1f x %.1f, not 500 x 340", gotW, gotH - safe.top);
            bk_window_destroy(s);
            fprintf(stderr, "PASS [13/14]: Settings page of 500x340 below the title bar\n");
        }

        // 14. A list syncs its own region before it fills tiles; the window's other scroll views stay where they are
        {
            BkNativeScrollRegion regs[2];
            memset(regs, 0, sizeof(regs));
            for (uint32_t i = 0; i < 2u; i++) {
                regs[i].scroll_id = 901u + i;
                regs[i].x = 300.0f * (float)i; regs[i].w = 300.0f; regs[i].h = 400.0f;
                regs[i].content_w = 300.0f; regs[i].content_h = 9000.0f;
                regs[i].flags = BK_NSV_LIGHT_MODE;
            }
            bk_native_scroll_sync(h, regs, 2, NULL, 0);
            bk_native_scroll_set_offset(h, 902u, 0.0, 640.0, 0u);
            double ox = 0.0, oy = 0.0, cy = 0.0; float vy = 0.0f;
            regs[0].flags |= BK_NSV_UPSERT_ONLY;
            bk_native_scroll_sync(h, regs, 1, NULL, 0);
            CHECK((bk_native_scroll_poll(h, 902u, &ox, &oy, &cy, &vy) & BK_NSV_POLL_ACTIVE) != 0u && fabs(oy - 640.0) < 1.0,
                  "partial sync dropped the other scroll view (offset %.1f)", oy);
            regs[0].flags &= ~(uint32_t)BK_NSV_UPSERT_ONLY;
            bk_native_scroll_sync(h, regs, 1, NULL, 0);
            CHECK((bk_native_scroll_poll(h, 902u, &ox, &oy, &cy, &vy) & BK_NSV_POLL_ACTIVE) == 0u, "whole sync kept a scroll view that is gone");
            fprintf(stderr, "PASS [14/14]: Partial sync keeps the window's other scroll views\n");
        }
        bk_window_destroy(h);
        fprintf(stderr, "ALL_TILED_RESIZE_MAC_TESTS_PASSED\n");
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
    -framework Cocoa -framework Metal -framework QuartzCore -framework CoreText \
    -framework CoreGraphics -framework CoreImage -framework CoreVideo -framework IOSurface \
    -framework AVFoundation -framework AudioToolbox -framework UniformTypeIdentifiers \
    -framework UserNotifications -framework ImageIO \
    -framework CoreMedia -framework Security -framework LocalAuthentication \
    -o "$TMP_DIR/test_tiled_resize_mac"

"$TMP_DIR/test_tiled_resize_mac"

echo '<?xml version="1.0"?><plist version="1.0"><dict/></plist>' > "$TMP_DIR/Info.plist"
"$ROOT/scripts/accent-color.sh" 2E7D32,8B3DFF macosx 14.0 "$TMP_DIR" "$TMP_DIR/Info.plist"
[[ "$(plutil -extract NSAccentColorName raw "$TMP_DIR/Info.plist")" == AccentColor && -f "$TMP_DIR/Assets.car" ]] \
    || { echo "TILED_RESIZE_MAC_FAIL: accent-color.sh left no accent colour" >&2; exit 1; }
echo "PASS: accent-color.sh"
