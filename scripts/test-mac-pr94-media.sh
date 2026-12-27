#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d /tmp/bk-pr94-XXXXXX)"
SRV_PID=""
cleanup() {
    if [ -n "$SRV_PID" ]; then kill "$SRV_PID" 2>/dev/null || true; fi
    rm -rf "$TMP" "$HOME/Library/Caches/test_pr94_native"
}
trap cleanup EXIT

echo "=== PR #94 Media Layer Regression Suite ==="

# 1. Start local Python HTTP server covering #4, #9, #10, #11, #14, #18
cat > "$TMP/server.py" << 'PYEOF'
import http.server, socketserver, sys, time, struct, zlib, json, os, threading
from urllib.parse import urlparse

PORT_FILE = sys.argv[1]
ASSETS_DIR = sys.argv[2]
STATS_FILE = sys.argv[3]

counts = {}
lock = threading.Lock()
outage_seen = {}

def record(path):
    with lock:
        counts[path] = counts.get(path, 0) + 1
        with open(STATS_FILE, "w") as f:
            json.dump(counts, f)

def make_png(w, h, rgba_fn, iccp=None):
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        for x in range(w):
            raw.extend(rgba_fn(x, y))
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)
    out = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr)
    if iccp is not None:
        out += chunk(b"iCCP", b"Display P3\x00\x00" + zlib.compress(iccp))
    out += chunk(b"IDAT", zlib.compress(bytes(raw), 1))
    out += chunk(b"IEND", b"")
    return out

# Load real macOS Display P3 ICC profile if available
p3_icc = None
for cand in ["/System/Library/ColorSync/Profiles/Display P3.icc"]:
    if os.path.exists(cand):
        with open(cand, "rb") as f:
            p3_icc = f.read()
        break

GOOD_PNG = make_png(64, 64, lambda x, y: (40, 120, 220, 255))
ALPHA_PNG = make_png(64, 64, lambda x, y: (0, 0, 0, 0) if (x < 8 or y < 8 or (24 <= x < 40 and 24 <= y < 40)) else (220, 40, 80, 255))
# Display P3 PNG: outer Display P3 red (255,0,0), inner square sRGB red in P3 (234,51,35)
P3_PNG = make_png(64, 64, lambda x, y: (234, 51, 35, 255) if (16 <= x < 48 and 16 <= y < 48) else (255, 0, 0, 255), iccp=p3_icc)

# Generate a real JPEG via sips, then make truncated & garbage variants
with open(os.path.join(ASSETS_DIR, "base.png"), "wb") as f:
    f.write(GOOD_PNG)
os.system(f'sips -s format jpeg -s formatOptions 90 "{ASSETS_DIR}/base.png" --out "{ASSETS_DIR}/good.jpg" >/dev/null 2>&1')
with open(os.path.join(ASSETS_DIR, "good.jpg"), "rb") as f:
    GOOD_JPG = f.read()
# A picture with detail everywhere, whole but for the end mark, and with 2% and half of its data missing
with open(os.path.join(ASSETS_DIR, "detail.png"), "wb") as f:
    f.write(make_png(320, 320, lambda x, y: ((x * 7 ^ y * 5) & 255, (x * y) & 255, (x * 3 + y * 11) & 255, 255)))
os.system(f'sips -s format jpeg -s formatOptions 80 "{ASSETS_DIR}/detail.png" --out "{ASSETS_DIR}/detail.jpg" >/dev/null 2>&1')
with open(os.path.join(ASSETS_DIR, "detail.jpg"), "rb") as f:
    DETAIL = f.read()
assert DETAIL[-2:] == b"\xff\xd9"
for name, data in (("noend", DETAIL[:-2]), ("noend1", DETAIL[:-1]), ("cut98", DETAIL[:len(DETAIL) * 98 // 100]), ("cut50", DETAIL[:len(DETAIL) // 2])):
    with open(os.path.join(ASSETS_DIR, name + ".jpg"), "wb") as f:
        f.write(data)
# Truncate right before EOI (cut off last 200 bytes)
TRUNC_JPG = GOOD_JPG[:max(100, len(GOOD_JPG) - 200)]
# Corrupt JPEG with garbage inside entropy scan (overwrite tail with invalid 0xFF 0x3A markers)
GARBAGE_JPG = GOOD_JPG[:max(100, len(GOOD_JPG) - 180)] + (b"\xff\x3a\x77\x99" * 60)

with open(os.path.join(ASSETS_DIR, "alpha.png"), "wb") as f:
    f.write(ALPHA_PNG)
with open(os.path.join(ASSETS_DIR, "wide.png"), "wb") as f:
    f.write(make_png(1600, 400, lambda x, y: (40, 90, 200, 255)))
with open(os.path.join(ASSETS_DIR, "p3.png"), "wb") as f:
    f.write(P3_PNG)
with open(os.path.join(ASSETS_DIR, "trunc.jpg"), "wb") as f:
    f.write(TRUNC_JPG)
with open(os.path.join(ASSETS_DIR, "garbage.jpg"), "wb") as f:
    f.write(GARBAGE_JPG)

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, fmt, *args):
        pass
    def do_GET(self):
        p = urlparse(self.path).path
        record(p)
        if p.startswith("/good/"):
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Cache-Control", "public, max-age=3600")
            self.send_header("Content-Length", str(len(GOOD_PNG)))
            self.end_headers()
            self.wfile.write(GOOD_PNG)
        elif p == "/alpha.png":
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(ALPHA_PNG)))
            self.end_headers()
            self.wfile.write(ALPHA_PNG)
        elif p == "/p3.png":
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(P3_PNG)))
            self.end_headers()
            self.wfile.write(P3_PNG)
        elif p == "/trunc.jpg":
            self.send_response(200)
            self.send_header("Content-Type", "image/jpeg")
            self.send_header("Content-Length", str(len(TRUNC_JPG)))
            self.end_headers()
            self.wfile.write(TRUNC_JPG)
        elif p == "/garbage.jpg":
            self.send_response(200)
            self.send_header("Content-Type", "image/jpeg")
            self.send_header("Content-Length", str(len(GARBAGE_JPG)))
            self.end_headers()
            self.wfile.write(GARBAGE_JPG)
        elif p == "/404.png":
            body = b"not found"
            self.send_response(404)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif p == "/outage.png":
            with lock:
                n = outage_seen.get(p, 0)
                outage_seen[p] = n + 1
            if n == 0:
                body = b"service unavailable"
                self.send_response(503)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            else:
                self.send_response(200)
                self.send_header("Content-Type", "image/png")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(GOOD_PNG)))
                self.end_headers()
                self.wfile.write(GOOD_PNG)
        elif p == "/huge_cl.jpg":
            self.send_response(200)
            self.send_header("Content-Type", "image/jpeg")
            self.send_header("Content-Length", str(45 * 1024 * 1024))
            self.end_headers()
            try:
                self.wfile.write(b"\x00" * 65536)
            except Exception:
                pass
        elif p == "/infinite.bin":
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            chunk = b"A" * (512 * 1024)
            hdr = f"{len(chunk):x}\r\n".encode()
            try:
                for _ in range(120): # up to 60 MB if uncapped
                    self.wfile.write(hdr + chunk + b"\r\n")
                    self.wfile.flush()
                    time.sleep(0.005)
                self.wfile.write(b"0\r\n\r\n")
            except Exception:
                pass
        elif p.startswith("/slow/"):
            time.sleep(0.6)
            try:
                self.send_response(200)
                self.send_header("Content-Type", "image/png")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(GOOD_PNG)))
                self.end_headers()
                self.wfile.write(GOOD_PNG)
            except Exception:
                pass
        else:
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()

class ThreadedTCPServer(socketserver.ThreadingMixIn, socketserver.TCPServer):
    allow_reuse_address = True
    daemon_threads = True

srv = ThreadedTCPServer(("127.0.0.1", 0), Handler)
port = srv.server_address[1]
with open(PORT_FILE, "w") as f:
    f.write(str(port))
srv.serve_forever()
PYEOF

python3 "$TMP/server.py" "$TMP/port.txt" "$TMP" "$TMP/stats.json" 2>/dev/null &
SRV_PID=$!
for _ in $(seq 1 50); do
    [ -f "$TMP/port.txt" ] && break
    sleep 0.05
done
PORT=$(cat "$TMP/port.txt")
echo "[1/3] Local test HTTP server listening on 127.0.0.1:$PORT"

# 2. Native ObjC E2E probe testing HTTP streaming cap (#9), 512MB disk cache (#10), window-close cancel (#11),
#    transient 503 vs permanent 404 (#4), truncated/garbage JPEG rejection (#18), Display P3 colours (#18),
#    real AppKit Liquid Glass player bar (#7/#8), real AppKit Cover header + toolbar/split hide (Blocker 3/#12),
#    and native repeating timer (#17)!
cat > "$TMP/test_pr94_native.m" << 'OBJCEOF'
#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void pump_ms(int ms) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:(double)ms / 1000.0];
    while ([until timeIntervalSinceNow] > 0) {
        @autoreleasepool {
            NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                             untilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]
                                                inMode:NSDefaultRunLoopMode
                                               dequeue:YES];
            if (ev) [NSApp sendEvent:ev];
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
    }
}

static BOOL wait_tex_event(uint64_t h, uint32_t reqId, BkEvent *outEv, int maxMs) {
    int waited = 0;
    BkEvent buf[64];
    while (waited < maxMs) {
        pump_ms(20);
        waited += 20;
        uint32_t n = bk_poll_events(h, buf, 64, 0);
        for (uint32_t i = 0; i < n; i++) {
            if (buf[i].kind == BK_EV_TEXTURE_LOADED && buf[i].b == reqId) {
                if (outEv) *outEv = buf[i];
                return YES;
            }
        }
    }
    return NO;
}

/// What is drawn in front of what: subviews of the canvas by their layer's zPosition, and its Metal layer.
static BOOL is_in_front(NSView *canvas, NSString *cls) {
    CGFloat mine = -1.0, others = 0.0;
    for (CALayer *l in canvas.layer.sublayers) {
        NSView *v = [l.delegate isKindOfClass:[NSView class]] ? (NSView *)l.delegate : nil;
        if ([NSStringFromClass(v.class) isEqualToString:cls]) mine = l.zPosition;
        else if (!v.hidden) others = fmax(others, l.zPosition);
    }
    return mine > others;
}

static NSView *find_view(NSView *in, NSString *cls) {
    if ([NSStringFromClass(in.class) isEqualToString:cls]) return in;
    for (NSView *v in in.subviews) { NSView *f = find_view(v, cls); if (f) return f; }
    return nil;
}

static NSArray *all_elements(id e) {
    NSMutableArray *out = [NSMutableArray array];
    for (id c in NSAccessibilityUnignoredChildren([e accessibilityChildren] ?: @[])) {
        [out addObject:c];
        [out addObjectsFromArray:all_elements(c)];
    }
    return out;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 3) { fprintf(stderr, "usage: test_pr94_native <port> <tmp_dir>\n"); return 2; }
        int port = atoi(argv[1]);
        NSString *tmpDir = [NSString stringWithUTF8String:argv[2]];
        bk_app_init();
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

        // Clear disk cache before test so cache-hit assertion is deterministic
        [bk_shared_image_url_cache() removeAllCachedResponses];

        uint64_t h = bk_window_create((const uint8_t *)"PR94Probe", 9, 900.0f, 640.0f, 400.0f, 300.0f, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
        if (!h) { fprintf(stderr, "FAIL: bk_window_create\n"); return 1; }
        bk_window_set_visible(h, 1u);
        pump_ms(80);

        BkEvent ev = {0};
        char url[512];

        // (A) Good HTTP PNG + 512MB disk cache hit (#10)
        snprintf(url, sizeof(url), "http://127.0.0.1:%d/good/cache_test.png", port);
        bk_texture_load_file_async(h, 101u, (const uint8_t *)url, strlen(url), 256u);
        if (!wait_tex_event(h, 101u, &ev, 3000) || ev.a == 0u || ev.c != 1u) {
            fprintf(stderr, "FAIL: good HTTP PNG load failed (a=%u c=%u)\n", ev.a, ev.c);
            return 1;
        }
        bk_texture_release(h, ev.a);
        // Second load of same URL should hit disk/mem cache (server count stays 1!)
        bk_texture_load_file_async(h, 102u, (const uint8_t *)url, strlen(url), 128u);
        if (!wait_tex_event(h, 102u, &ev, 3000) || ev.a == 0u || ev.c != 1u) {
            fprintf(stderr, "FAIL: cached HTTP PNG load failed\n");
            return 1;
        }
        bk_texture_release(h, ev.a);
        NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        NSString *own = [caches URLByAppendingPathComponent:@"test_pr94_native/BloodKitImages"].path;
        BOOL isDir = NO;
        if (![NSFileManager.defaultManager fileExistsAtPath:own isDirectory:&isDir] || !isDir) {
            fprintf(stderr, "FAIL: the picture cache is not in the app's own folder\n");
            return 1;
        }
        printf("  PASS [A] HTTP load + disk cache\n");

        // (B) Streaming 20 MB cap on infinite chunked stream & 45 MB Content-Length (#9)
        snprintf(url, sizeof(url), "http://127.0.0.1:%d/huge_cl.jpg", port);
        bk_texture_load_file_async(h, 103u, (const uint8_t *)url, strlen(url), 256u);
        if (!wait_tex_event(h, 103u, &ev, 3000) || ev.a != 0u || ev.c != 0u) {
            fprintf(stderr, "FAIL: 45MB Content-Length was not rejected permanently (a=%u c=%u)\n", ev.a, ev.c);
            return 1;
        }
        snprintf(url, sizeof(url), "http://127.0.0.1:%d/infinite.bin", port);
        bk_texture_load_file_async(h, 104u, (const uint8_t *)url, strlen(url), 256u);
        if (!wait_tex_event(h, 104u, &ev, 5000) || ev.a != 0u || ev.c != 0u) {
            fprintf(stderr, "FAIL: infinite chunked stream was not aborted at 20MB cap (a=%u c=%u)\n", ev.a, ev.c);
            return 1;
        }
        printf("  PASS [B] Streaming 20 MB cap aborts huge Content-Length & infinite chunked stream\n");

        // (C) Truncated JPEG & garbage-tail JPEG rejected cleanly (#18)
        snprintf(url, sizeof(url), "http://127.0.0.1:%d/trunc.jpg", port);
        bk_texture_load_file_async(h, 105u, (const uint8_t *)url, strlen(url), 256u);
        if (!wait_tex_event(h, 105u, &ev, 3000) || ev.a != 0u || ev.c != 0u) {
            fprintf(stderr, "FAIL: truncated JPEG was accepted (a=%u c=%u)\n", ev.a, ev.c);
            return 1;
        }
        snprintf(url, sizeof(url), "http://127.0.0.1:%d/garbage.jpg", port);
        bk_texture_load_file_async(h, 106u, (const uint8_t *)url, strlen(url), 256u);
        if (!wait_tex_event(h, 106u, &ev, 3000) || ev.a != 0u || ev.c != 0u) {
            fprintf(stderr, "FAIL: garbage-tail JPEG was accepted (a=%u c=%u)\n", ev.a, ev.c);
            return 1;
        }
        const char *cuts[] = { "noend", "noend1", "cut98", "cut50" };
        for (int i = 0; i < 4; i++) {
            const char *path = [tmpDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%s.jpg", cuts[i]]].UTF8String;
            uint32_t cw = 0, ch = 0;
            uint32_t t = bk_texture_load_file_sized(h, (const uint8_t *)path, strlen(path), 256u, &cw, &ch);
            if ((t != 0u) != (i < 2)) {
                fprintf(stderr, "FAIL: %s.jpg was %s\n", cuts[i], t ? "accepted" : "refused");
                return 1;
            }
            if (t) bk_texture_release(h, t);
        }
        printf("  PASS [C] Truncated & corrupt JPEGs rejected cleanly, one that only lacks its end mark is shown\n");

        // (D) Display P3 picture shows its true colours
        NSString *p3Path = [tmpDir stringByAppendingPathComponent:@"p3.png"];
        const char *p3C = p3Path.UTF8String;
        uint32_t pw = 0, ph = 0;
        uint32_t p3Tex = bk_texture_load_file_sized(h, (const uint8_t *)p3C, strlen(p3C), 256u, &pw, &ph);
        if (p3Tex == 0u || pw != 64u || ph != 64u) {
            fprintf(stderr, "FAIL: Display P3 PNG failed to load (tex=%u %ux%u)\n", p3Tex, pw, ph);
            return 1;
        }
        // Its red and the sRGB red inside it both show as the reddest the sRGB layer has, not as (234, 51, 35)
        CGImageRef p3Img = bk_metal_texture_copy_cgimage(bk_slot_get(h)->metal, p3Tex, 0u);
        CFDataRef p3Px = p3Img ? CGDataProviderCopyData(CGImageGetDataProvider(p3Img)) : NULL;
        size_t p3Row = p3Img ? CGImageGetBytesPerRow(p3Img) : 0;
        for (int at = 4; at <= 32; at += 28) {
            const uint8_t *px = p3Px ? CFDataGetBytePtr(p3Px) + (size_t)at * p3Row + (size_t)at * 4 : NULL;
            if (!px || px[0] < 252 || px[1] > 3 || px[2] > 3) {
                fprintf(stderr, "FAIL: Display P3 red at %d decoded to (%d, %d, %d)\n", at, px ? px[0] : -1, px ? px[1] : -1, px ? px[2] : -1);
                return 1;
            }
        }
        CFRelease(p3Px);
        CGImageRelease(p3Img);
        bk_texture_release(h, p3Tex);
        // A picture that fills a box keeps enough pixels on its short side, also when it is far from square
        NSString *widePath = [tmpDir stringByAppendingPathComponent:@"wide.png"];
        const struct { uint32_t ask, w, h; } sizes[] = {
            { 256u, 256u, 64u }, { (256u << 16) | 256u, 1024u, 256u }, { (256u << 16) | 64u, 256u, 64u }, { (1024u << 16) | 1024u, 1600u, 400u },
        };
        for (int i = 0; i < 4; i++) {
            uint32_t ww = 0, wh = 0;
            uint32_t wt = bk_texture_load_file_sized(h, (const uint8_t *)widePath.UTF8String, strlen(widePath.UTF8String), sizes[i].ask, &ww, &wh);
            if (!wt || ww != sizes[i].w || wh != sizes[i].h) {
                fprintf(stderr, "FAIL: a 1600x400 picture asked for as %x came as %ux%u\n", sizes[i].ask, ww, wh);
                return 1;
            }
            bk_texture_release(h, wt);
        }
        printf("  PASS [D] Display P3 PNG converted to the layer's sRGB (%ux%u)\n", pw, ph);

        // (E) Transient 503 -> ev.c==2 (retryable), retry succeeds -> ev.c==1; Permanent 404 -> ev.c==0 (#4)
        snprintf(url, sizeof(url), "http://127.0.0.1:%d/404.png", port);
        bk_texture_load_file_async(h, 107u, (const uint8_t *)url, strlen(url), 256u);
        if (!wait_tex_event(h, 107u, &ev, 3000) || ev.a != 0u || ev.c != 0u) {
            fprintf(stderr, "FAIL: 404 should be permanent failure c=0 (a=%u c=%u)\n", ev.a, ev.c);
            return 1;
        }
        snprintf(url, sizeof(url), "http://127.0.0.1:%d/outage.png", port);
        bk_texture_load_file_async(h, 108u, (const uint8_t *)url, strlen(url), 256u);
        if (!wait_tex_event(h, 108u, &ev, 3000) || ev.a != 0u || ev.c != 2u) {
            fprintf(stderr, "FAIL: 503 outage should be transient failure c=2 (a=%u c=%u)\n", ev.a, ev.c);
            return 1;
        }
        bk_texture_load_file_async(h, 109u, (const uint8_t *)url, strlen(url), 256u);
        if (!wait_tex_event(h, 109u, &ev, 3000) || ev.a == 0u || ev.c != 1u) {
            fprintf(stderr, "FAIL: retry after outage did not succeed (a=%u c=%u)\n", ev.a, ev.c);
            return 1;
        }
        bk_texture_release(h, ev.a);
        printf("  PASS [E] Permanent 404 vs transient 503 retry recovery\n");

        // (F) Window close cancels queued & active slow downloads (#11)
        uint64_t h2 = bk_window_create((const uint8_t *)"TempWin", 7, 600.0f, 400.0f, 300.0f, 200.0f, BK_WIN_STANDARD, BK_WINF_NO_ACTIVATE);
        for (int i = 0; i < 16; i++) {
            snprintf(url, sizeof(url), "http://127.0.0.1:%d/slow/cancel_%d.png", port, i);
            bk_texture_load_file_async(h2, (uint32_t)(200 + i), (const uint8_t *)url, strlen(url), 256u);
        }
        pump_ms(40);
        bk_window_destroy(h2);
        pump_ms(800);
        // Verify server received <= 8 of the 16 requests (at most the 6 initial slots, NEVER all 16!)
        NSData *stData = [NSData dataWithContentsOfFile:[tmpDir stringByAppendingPathComponent:@"stats.json"]];
        NSDictionary *stats = stData ? [NSJSONSerialization JSONObjectWithData:stData options:0 error:nil] : @{};
        int slowHits = 0;
        for (NSString *k in stats) {
            if ([k hasPrefix:@"/slow/cancel_"]) slowHits += [stats[k] intValue];
        }
        if (slowHits > 8) {
            fprintf(stderr, "FAIL: window close did not cancel queued downloads (slowHits=%d)\n", slowHits);
            return 1;
        }
        int cacheHits = [stats[@"/good/cache_test.png"] intValue];
        if (cacheHits != 1) {
            fprintf(stderr, "FAIL: disk cache missed second request (server hits=%d)\n", cacheHits);
            return 1;
        }
        printf("  PASS [F] Window close cancelled queued slow downloads (slowHits=%d/16) & disk cache hit verified (serverHits=%d)\n", slowHits, cacheHits);

        // (G) Real AppKit Liquid Glass Player Bar (#7, #8) + Modal Cover Header + Toolbar Hide (Blocker 3, #12)
        const char *strs = "Everything In Its Right Place0:42 / 4:11music.noteplay.fillPlayforward.fillNextNow Playing";
        BkMacAccessoryConfig acfg = {0};
        acfg.visible = 1u;
        acfg.flags = 1u | 2u | 4u;
        acfg.content_x = 0.0f;
        acfg.content_w = 900.0f;
        acfg.progress_01 = 0.25f;
        acfg.title_off = 0u; acfg.title_len = 29u;
        acfg.subtitle_off = 29u; acfg.subtitle_len = 11u;
        acfg.placeholder_off = 40u; acfg.placeholder_len = 10u;
        acfg.btn1_sym_off = 50u; acfg.btn1_sym_len = 9u;
        acfg.btn1_lbl_off = 59u; acfg.btn1_lbl_len = 4u;
        acfg.btn2_sym_off = 63u; acfg.btn2_sym_len = 12u;
        acfg.btn2_lbl_off = 75u; acfg.btn2_lbl_len = 4u;
        bk_mac_accessory_sync(h, &acfg, (const uint8_t *)strs, strlen(strs));
        pump_ms(40);

        NSWindow *nsWin = NSApp.windows.firstObject;
        if (!nsWin) { fprintf(stderr, "FAIL: no NSWindow\n"); return 1; }
        NSView *canvas = nsWin.contentView;
        while (canvas && ![NSStringFromClass(canvas.class) isEqualToString:@"BKCanvasView"]) canvas = canvas.subviews.lastObject;
        if (!canvas || !is_in_front(canvas, @"BKMacAccessoryBarView")) {
            fprintf(stderr, "FAIL: the page is drawn over the player bar\n");
            return 1;
        }
        NSView *bar = find_view(canvas, @"BKMacAccessoryBarView");
        bk_mac_accessory_sync(h, NULL, NULL, 0);
        if (!bar.hidden) {
            fprintf(stderr, "FAIL: a null config left the player bar visible\n");
            return 1;
        }
        bk_mac_accessory_sync(h, &acfg, (const uint8_t *)strs, strlen(strs));
        if (bar.hidden || !is_in_front(canvas, @"BKMacAccessoryBarView")) {
            fprintf(stderr, "FAIL: the player bar did not return after hiding\n");
            return 1;
        }
        // The artwork is a texture of the page, loaded with the same limits as every picture. A wide one fills the square.
        uint8_t wide[64 * 16 * 4];
        for (int i = 0; i < 64 * 16; i++) {
            BOOL middle = (i % 64) >= 24 && (i % 64) < 40;
            wide[i * 4] = middle ? 0 : 255; wide[i * 4 + 1] = middle ? 255 : 0; wide[i * 4 + 2] = 0; wide[i * 4 + 3] = 255;
        }
        acfg.artwork_tex = bk_texture_load_rgba(h, wide, sizeof wide, 64, 16);
        bk_mac_accessory_sync(h, &acfg, (const uint8_t *)strs, strlen(strs));
        NSImageView *art = (NSImageView *)find_view(canvas, @"NSImageView");
        CGImageRef artCg = [art.image CGImageForProposedRect:NULL context:nil hints:nil];
        if (!artCg || CGImageGetWidth(artCg) != 16 || CGImageGetHeight(artCg) != 16) {
            fprintf(stderr, "FAIL: the bar does not show the middle of its artwork\n");
            return 1;
        }

        // VoiceOver reads the song once, in the button, and how far it has played
        int texts = 0, progress = 0;
        for (id e in all_elements(bar)) {
            if ([[e accessibilityRole] isEqualToString:NSAccessibilityStaticTextRole]) texts++;
            if ([[e accessibilityRole] isEqualToString:NSAccessibilityProgressIndicatorRole]
                && fabs([[e accessibilityValue] doubleValue] - 0.25) < 0.01) progress++;
        }
        if (texts != 0 || progress != 1) {
            fprintf(stderr, "FAIL: the bar has %d loose texts and %d progress indicators for VoiceOver\n", texts, progress);
            return 1;
        }

        // A click beside the bar's buttons stays in the bar: the page behind it must not hear of it
        BkEvent cbuf[64];
        (void)bk_poll_events(h, cbuf, 64, 0);
        NSPoint edge = [bar convertPoint:NSMakePoint(bar.bounds.size.width - 4.0, 27.0) toView:nil];
        NSView *under = [canvas hitTest:[canvas.superview convertPoint:edge fromView:nil]];
        for (int i = 0; i < 4; i++) {
            NSEventType types[] = { NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp, NSEventTypeRightMouseDown, NSEventTypeRightMouseUp };
            NSEvent *ce = [NSEvent mouseEventWithType:types[i] location:edge modifierFlags:0 timestamp:0 windowNumber:nsWin.windowNumber
                                              context:nil eventNumber:0 clickCount:1 pressure:1.0f];
            if (i == 0) [under mouseDown:ce]; else if (i == 1) [under mouseUp:ce]; else if (i == 2) [under rightMouseDown:ce]; else [under rightMouseUp:ce];
        }
        uint32_t cn = bk_poll_events(h, cbuf, 64, 0);
        for (uint32_t i = 0; i < cn; i++) {
            if (cbuf[i].kind == BK_EV_MOUSE_DOWN || cbuf[i].kind == BK_EV_MOUSE_UP || cbuf[i].kind == BK_EV_RIGHT_MOUSE_DOWN) {
                fprintf(stderr, "FAIL: a click on the player bar went through to the page\n");
                return 1;
            }
        }

        // Attach a real NSToolbar to prove bk_mac_cover_sync hides it and restores it!
        NSToolbar *tb = [[NSToolbar alloc] initWithIdentifier:@"ProbeTB"];
        nsWin.toolbar = tb;
        nsWin.toolbar.visible = YES;
        nsWin.titleVisibility = NSWindowTitleVisible;

        BkMacCoverConfig ccfg = {0};
        ccfg.open = 1u;
        ccfg.flags = 1u;
        ccfg.title_off = 79u; ccfg.title_len = 11u;
        bk_mac_cover_sync(h, &ccfg, (const uint8_t *)strs, strlen(strs));
        pump_ms(40);
        if (nsWin.toolbar.visible || nsWin.titleVisibility != NSWindowTitleHidden) {
            fprintf(stderr, "FAIL: the window's toolbar or title stayed visible while a cover is open\n");
            return 1;
        }
        if (!is_in_front(canvas, @"BKMacCoverHeaderView")) {
            fprintf(stderr, "FAIL: the cover is drawn over its title and Close button\n");
            return 1;
        }
        // A bar first shown while a cover is open stays behind it, and is in front of the page once it closes
        bk_mac_accessory_sync(h, &acfg, (const uint8_t *)strs, strlen(strs));
        if (!is_in_front(canvas, @"BKMacCoverHeaderView")) {
            fprintf(stderr, "FAIL: the player bar came in front of the cover\n");
            return 1;
        }
        // A sheet hangs from the window, above the cover: the cover keeps its title and Close button, and Escape is for the sheet
        BkEvent ebuf[64];
        NSWindow *sheetWin = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 300, 200) styleMask:NSWindowStyleMaskTitled
                                                           backing:NSBackingStoreBuffered defer:NO];
        sheetWin.releasedWhenClosed = NO;
        for (int sheet = 1; sheet >= 0; sheet--) {
            if (sheet) [nsWin beginSheet:sheetWin completionHandler:nil]; else [nsWin endSheet:sheetWin];
            for (int k = 0; k < 100 && (nsWin.attachedSheet != nil) != (BOOL)sheet; k++) pump_ms(20);
            bk_mac_cover_sync(h, &ccfg, (const uint8_t *)strs, strlen(strs));
            if (find_view(canvas, @"BKMacCoverHeaderView").hidden || (nsWin.attachedSheet != nil) != (BOOL)sheet) {
                fprintf(stderr, "FAIL: the cover's Close button is away %s a sheet\n", sheet ? "under" : "after");
                return 1;
            }
            (void)bk_poll_events(h, ebuf, 64, 0);
            [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:nsWin.windowNumber
                                               context:nil characters:@"\x1b" charactersIgnoringModifiers:@"\x1b" isARepeat:NO keyCode:53] atStart:NO];
            int dismissed = 0;
            for (int k = 0; k < 10; k++) {
                uint32_t en = bk_poll_events(h, ebuf, 64, 10);
                for (uint32_t i = 0; i < en; i++) if (ebuf[i].kind == BK_EV_COVER_DISMISSED) dismissed++;
            }
            if (dismissed != (sheet ? 0 : 1)) {
                fprintf(stderr, "FAIL: Escape closed the cover %d times with%s a sheet over it\n", dismissed, sheet ? "" : "out");
                return 1;
            }
        }
        // Close cover -> toolbar must restore cleanly!
        ccfg.open = 0u;
        bk_mac_cover_sync(h, &ccfg, (const uint8_t *)strs, strlen(strs));
        pump_ms(40);
        if (!nsWin.toolbar.visible || nsWin.titleVisibility != NSWindowTitleVisible) {
            fprintf(stderr, "FAIL: the window's toolbar or title did not come back after the cover\n");
            return 1;
        }
        if (!is_in_front(canvas, @"BKMacAccessoryBarView")) {
            fprintf(stderr, "FAIL: after the cover the page is drawn over the player bar\n");
            return 1;
        }
        printf("  PASS [G] Hosted AppKit Liquid Glass player bar & Cover toolbar hide/restore verified\n");

        // (H) Native repeating timer (#17)
        bk_repeat_timer_start(h, 42u, 40u);
        int ticks = 0;
        BkEvent tbuf[64];
        for (int s = 0; s < 12; s++) {
            pump_ms(25);
            uint32_t n = bk_poll_events(h, tbuf, 64, 0);
            for (uint32_t i = 0; i < n; i++) {
                if (tbuf[i].kind == BK_EV_REPEAT_TICK && tbuf[i].a == 42u) ticks++;
            }
        }
        bk_repeat_timer_stop(h, 42u);
        pump_ms(60);
        // Drain any pending and ensure 0 more ticks arrive after stop
        (void)bk_poll_events(h, tbuf, 64, 0);
        pump_ms(120);
        int afterStop = 0;
        uint32_t n2 = bk_poll_events(h, tbuf, 64, 0);
        for (uint32_t i = 0; i < n2; i++) {
            if (tbuf[i].kind == BK_EV_REPEAT_TICK && tbuf[i].a == 42u) afterStop++;
        }
        if (ticks < 3 || afterStop != 0) {
            fprintf(stderr, "FAIL: repeat timer ticks=%d afterStop=%d\n", ticks, afterStop);
            return 1;
        }
        printf("  PASS [H] Native repeating timer delivered %d ticks and stopped cleanly\n", ticks);

        bk_window_destroy(h);
        printf("ALL NATIVE PR #94 CHECKS PASSED!\n");
        return 0;
    }
}
OBJCEOF

MAC_SDK=$(xcrun --sdk macosx --show-sdk-path)
echo "[2/3] Compiling & running native PR #94 ObjC/HTTP/AppKit probe..."
clang -fobjc-arc -fmodules -Wno-c23-extensions -isysroot "$MAC_SDK" -I "$ROOT/bloodkit/mac" \
    "$TMP/test_pr94_native.m" \
    "$ROOT/bloodkit/mac/bloodkit_metal.m" \
    "$ROOT/bloodkit/mac/bloodkit_appkit.m" \
    "$ROOT/bloodkit/mac/bloodkit_net.m" \
    -framework Cocoa -framework Metal -framework QuartzCore -framework IOSurface \
    -framework CoreText -framework ImageIO -framework AVFoundation -framework CoreMedia \
    -framework CoreVideo -framework UniformTypeIdentifiers -framework UserNotifications \
    -o "$TMP/test_pr94_native"

"$TMP/test_pr94_native" "$PORT" "$TMP"

echo "[3/3] Checking 3-SDK -Werror compilation..."
SIM_SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
IOS_SDK=$(xcrun --sdk iphoneos --show-sdk-path)
clang -fobjc-arc -fmodules -isysroot "$MAC_SDK" -I "$ROOT/bloodkit/mac" -Wall -Wextra -Werror -Wno-c23-extensions -c "$ROOT/bloodkit/mac/bloodkit_metal.m" -o "$TMP/m_mac.o"
clang -fobjc-arc -fmodules -isysroot "$MAC_SDK" -I "$ROOT/bloodkit/mac" -Wall -Wextra -Werror -Wno-c23-extensions -c "$ROOT/bloodkit/mac/bloodkit_appkit.m" -o "$TMP/a_mac.o"
clang -fobjc-arc -fmodules -target arm64-apple-ios17.4-simulator -isysroot "$SIM_SDK" -I "$ROOT/bloodkit/mac" -Wall -Wextra -Werror -Wno-c23-extensions -c "$ROOT/bloodkit/mac/bloodkit_metal.m" -o "$TMP/m_sim.o"
clang -fobjc-arc -fmodules -target arm64-apple-ios17.4-simulator -isysroot "$SIM_SDK" -I "$ROOT/bloodkit/mac" -Wall -Wextra -Werror -Wno-c23-extensions -c "$ROOT/bloodkit/ios/bloodkit_uikit.m" -o "$TMP/u_sim.o"
clang -fobjc-arc -fmodules -target arm64-apple-ios17.4 -isysroot "$IOS_SDK" -I "$ROOT/bloodkit/mac" -Wall -Wextra -Werror -Wno-c23-extensions -c "$ROOT/bloodkit/mac/bloodkit_metal.m" -o "$TMP/m_ios.o"
clang -fobjc-arc -fmodules -target arm64-apple-ios17.4 -isysroot "$IOS_SDK" -I "$ROOT/bloodkit/mac" -Wall -Wextra -Werror -Wno-c23-extensions -c "$ROOT/bloodkit/ios/bloodkit_uikit.m" -o "$TMP/u_ios.o"
echo "=== PR #94 MEDIA LAYER REGRESSION SUITE: ALL PASSED ==="
