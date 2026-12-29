#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d /tmp/bk-ios-row-polish-XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

echo "=== iPhone Row Polish Regression Suite ==="

cat > "$TMP/test_snapshot_unclipped.m" << 'OBJCEOF'
#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void bk_scroll_log_record_tile_draw(double draw_ms) { (void)draw_ms; }
void bk_scroll_log_record_tile_miss(uint32_t missing_or_stale) { (void)missing_or_stale; }
void bk_app_wake_window(uint64_t handle) { (void)handle; }
uint64_t bk_default_window_handle(void) { return 0; }

static void sample_pixel(CGImageRef img, size_t px, size_t py, uint8_t outRGBA[4]) {
    memset(outRGBA, 0, 4);
    size_t w = CGImageGetWidth(img);
    size_t h = CGImageGetHeight(img);
    if (px >= w || py >= h) return;
    uint8_t buf[4] = {0};
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(buf, 1, 1, 8, 4, cs,
                                             kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (ctx) {
        // CoreGraphics origin is bottom-left; flip to top-left
        CGContextDrawImage(ctx, CGRectMake(-(CGFloat)px, -(CGFloat)(h - 1 - py), (CGFloat)w, (CGFloat)h), img);
        CGContextRelease(ctx);
    }
    memcpy(outRGBA, buf, 4);
}

int main(void) {
    @autoreleasepool {
        BkMetalEngine *eng = bk_metal_create(nil, YES);
        if (!eng) { fprintf(stderr, "FAIL: bk_metal_create\n"); return 1; }

        // Simulated iPhone 17/18 Pro landscape viewport: 874 x 402 pt @ 3x
        const float scale = 3.0f;
        const float winW = 874.0f;
        const float winH = 402.0f;

        BkFrameHeader hdr;
        memset(&hdr, 0, sizeof(hdr));
        hdr.width_pt = winW;
        hdr.height_pt = winH;
        hdr.backing_scale = scale;
        hdr.is_light_mode = 1.0f;
        hdr.era_progress = 5.0f;
        hdr.era_timeline = 0.0f;
        hdr.ui_layer_offset[0] = 0u;
        hdr.ui_layer_count[0] = 4u;

        BkUIInstance ui[4];
        memset(ui, 0, sizeof(ui));

        // 0: White row card spanning Row 5 (y=374..444, extends 42pt BELOW 402pt viewport!)
        ui[0].rect = (BkVec4){ 78.0f * scale, 374.0f * scale, 718.0f * scale, 70.0f * scale };
        ui[0].clip_rect = (BkVec4){ 0.0f, 0.0f, winW * scale, winH * scale }; // full-screen viewport clip!
        ui[0].fill_color = (BkVec4){ 1.0f, 1.0f, 1.0f, 1.0f };
        ui[0].fill_color_bottom = (BkVec4){ 0.0f, 0.0f, 0.0f, -1.0f };
        ui[0].params0 = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };
        ui[0].params1 = (BkVec4){ 1.0f, 0.0f, 0.0f, scale };
        ui[0].xform = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };

        // 1: Red pill inside bottom half of Row 5 (y=414..434, COMPLETELY BELOW 402pt!)
        ui[1].rect = (BkVec4){ 120.0f * scale, 414.0f * scale, 100.0f * scale, 20.0f * scale };
        ui[1].clip_rect = (BkVec4){ 0.0f, 0.0f, winW * scale, winH * scale };
        ui[1].fill_color = (BkVec4){ 0.92f, 0.15f, 0.15f, 1.0f };
        ui[1].fill_color_bottom = (BkVec4){ 0.0f, 0.0f, 0.0f, -1.0f };
        ui[1].params0 = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };
        ui[1].params1 = (BkVec4){ 1.0f, 0.0f, 0.0f, scale };
        ui[1].xform = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };

        // 2: White row card spanning Row 0 (y=-25..45, extends 25pt ABOVE 0pt viewport!)
        ui[2].rect = (BkVec4){ 78.0f * scale, -25.0f * scale, 718.0f * scale, 70.0f * scale };
        ui[2].clip_rect = (BkVec4){ 0.0f, 0.0f, winW * scale, winH * scale };
        ui[2].fill_color = (BkVec4){ 1.0f, 1.0f, 1.0f, 1.0f };
        ui[2].fill_color_bottom = (BkVec4){ 0.0f, 0.0f, 0.0f, -1.0f };
        ui[2].params0 = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };
        ui[2].params1 = (BkVec4){ 1.0f, 0.0f, 0.0f, scale };
        ui[2].xform = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };

        // 3: Blue pill inside top half of Row 0 (y=-18..-4, COMPLETELY ABOVE 0pt!)
        ui[3].rect = (BkVec4){ 120.0f * scale, -18.0f * scale, 100.0f * scale, 14.0f * scale };
        ui[3].clip_rect = (BkVec4){ 0.0f, 0.0f, winW * scale, winH * scale };
        ui[3].fill_color = (BkVec4){ 0.10f, 0.45f, 0.95f, 1.0f };
        ui[3].fill_color_bottom = (BkVec4){ 0.0f, 0.0f, 0.0f, -1.0f };
        ui[3].params0 = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };
        ui[3].params1 = (BkVec4){ 1.0f, 0.0f, 0.0f, scale };
        ui[3].xform = (BkVec4){ 0.0f, 0.0f, 0.0f, 1.0f };

        // Test 1: Bottom-edge off-screen row (Row 5: y=374..444 on 402pt screen)
        CGImageRef botImg = bk_metal_snapshot_rect_cgimage(eng, &hdr, ui, 4, NULL, 0, NULL, 0, NULL, 0,
                                                           CGRectMake(78.0, 374.0, 718.0, 70.0));
        if (!botImg) { fprintf(stderr, "FAIL: botImg is NULL\n"); return 1; }
        size_t bw = CGImageGetWidth(botImg);
        size_t bh = CGImageGetHeight(botImg);
        if (bw != (size_t)(718 * 3) || bh != (size_t)(70 * 3)) {
            fprintf(stderr, "FAIL: botImg size=%zux%zu expected %dx%d (would squash!)\n", bw, bh, 718*3, 70*3);
            CGImageRelease(botImg);
            return 1;
        }
        uint8_t pxBot[4] = {0};
        // Sample inside red pill: x_local = 120-78+50 = 92pt, y_local = 424-374 = 50pt (screen y=424 > 402!)
        sample_pixel(botImg, (size_t)(92 * 3), (size_t)(50 * 3), pxBot);
        CGImageRelease(botImg);
        if (pxBot[0] < 200 || pxBot[1] > 60 || pxBot[2] > 60) {
            fprintf(stderr, "FAIL: bottom off-screen pixel was clipped! rgba=(%u,%u,%u,%u)\n", pxBot[0], pxBot[1], pxBot[2], pxBot[3]);
            return 1;
        }
        printf("  PASS [1/2] Bottom off-screen landscape row snapshot is exact %zux%zu with unclipped content (rgba=%u,%u,%u)\n",
               bw, bh, pxBot[0], pxBot[1], pxBot[2]);

        // Test 2: Top-edge off-screen row (Row 0: y=-25..45)
        CGImageRef topImg = bk_metal_snapshot_rect_cgimage(eng, &hdr, ui, 4, NULL, 0, NULL, 0, NULL, 0,
                                                           CGRectMake(78.0, -25.0, 718.0, 70.0));
        if (!topImg) { fprintf(stderr, "FAIL: topImg is NULL\n"); return 1; }
        size_t tw = CGImageGetWidth(topImg);
        size_t th = CGImageGetHeight(topImg);
        if (tw != (size_t)(718 * 3) || th != (size_t)(70 * 3)) {
            fprintf(stderr, "FAIL: topImg size=%zux%zu expected %dx%d\n", tw, th, 718*3, 70*3);
            CGImageRelease(topImg);
            return 1;
        }
        uint8_t pxTop[4] = {0};
        // Sample inside blue pill: x_local = 92pt, y_local = -11 - (-25) = 14pt (screen y=-11 < 0!)
        sample_pixel(topImg, (size_t)(92 * 3), (size_t)(14 * 3), pxTop);
        CGImageRelease(topImg);
        if (pxTop[2] < 200 || pxTop[0] > 60) {
            fprintf(stderr, "FAIL: top off-screen pixel was clipped! rgba=(%u,%u,%u,%u)\n", pxTop[0], pxTop[1], pxTop[2], pxTop[3]);
            return 1;
        }
        printf("  PASS [2/2] Top off-screen row snapshot is exact %zux%zu with unclipped content (rgba=%u,%u,%u)\n",
               tw, th, pxTop[0], pxTop[1], pxTop[2]);

        bk_metal_destroy(eng);
        printf("ALL SNAPSHOT UNCLIPPED CHECKS PASSED!\n");
        return 0;
    }
}
OBJCEOF

MAC_SDK=$(xcrun --sdk macosx --show-sdk-path)
clang -fobjc-arc -fmodules -Wno-c23-extensions -isysroot "$MAC_SDK" -I "$ROOT/bloodkit/mac" \
    "$TMP/test_snapshot_unclipped.m" \
    "$ROOT/bloodkit/mac/bloodkit_metal.m" \
    -framework Cocoa -framework Carbon -framework Metal -framework QuartzCore -framework IOSurface \
    -framework CoreText -framework ImageIO -framework AVFoundation -framework CoreMedia \
    -framework CoreVideo \
    -o "$TMP/test_snapshot_unclipped"

"$TMP/test_snapshot_unclipped"
echo "=== iPhone Row Polish Regression Suite: ALL PASSED ==="
