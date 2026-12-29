#!/usr/bin/env bash
# Media layer and Mac host control regressions: HTTP picture loading and caching, streaming caps, JPEG validation,
# Display P3, retries, window-close cancel, the AppKit player bar and cover, repeating timers, timer/wake floods,
# panel paths, drag images and drop targets, and a real draw/on app for sibling timer cancellation and fx.post_wake.
# Formerly scripts/test-mac-pr94-media.sh and scripts/test-mac-pr95-regressions.sh.
set -euo pipefail
export BK_SIGN_ADHOC=1  # no certificate, and no question from the keychain
. "$(dirname "$0")/lib-test-harness.sh"
test_harness_init bk_media_controls
BASE="$TMP_DIR"
TMP="$BASE/media"
TMP_DIR="$BASE/controls"
mkdir -p "$TMP" "$TMP_DIR"
SRV_PID=""
cleanup() {
    if [ -n "$SRV_PID" ]; then kill "$SRV_PID" 2>/dev/null || true; fi
    rm -rf "$BASE" "$HOME/Library/Caches/test_pr94_native"
}
trap cleanup EXIT

echo "=== Media layer regressions ==="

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
#include "mac_harness.h"

static void pump_ms(int ms) { bkPumpRunLoop((double)ms / 1000.0, 0.01); }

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
static BOOL is_in_front(NSView *canvas, NSString *cls) { return bkViewInFront(canvas, cls); }

static NSView *find_view(NSView *in, NSString *cls) { return bkFindViewNamed(in, cls); }

static NSArray<NSView *> *views_in(NSView *v) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSView *c in v.subviews) { [out addObject:c]; [out addObjectsFromArray:views_in(c)]; }
    return out;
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

        // The bar with everything: a button on each side of the main one, the times, a menu and a button at its end
        const char *ps = "backward.fillPreviousforward.fillNext0:423:29speedometer2xSpeed";
        BkMacAccessoryPlayer pc = { .back_sym_off = 0, .back_sym_len = 13, .back_label_off = 13, .back_label_len = 8,
            .forward_sym_off = 21, .forward_sym_len = 12, .forward_label_off = 33, .forward_label_len = 4,
            .gone_off = 37, .gone_len = 4, .left_off = 41, .left_len = 4 };
        BkNowPlayingItem pi[2] = {
            { .kind = BK_NOW_KIND_MENU, .text_off = 56, .text_len = 2, .label_off = 58, .label_len = 5, .option_count = 1 },
            { .kind = BK_NOW_KIND_BUTTON, .symbol_off = 45, .symbol_len = 11, .label_off = 58, .label_len = 5 } };
        BkNowPlayingOption po[1] = { { .flags = 1, .text_off = 56, .text_len = 2 } };
        float pm[4] = { 0.1f, 0.2f, 0.5f, 0.5f };
        bk_mac_accessory_player(h, &pc, pi, 2, po, 1, pm, 4, (const uint8_t *)ps, strlen(ps));
        acfg.flags &= ~4u; // the forward button stands in the secondary one's place
        bk_mac_accessory_sync(h, &acfg, (const uint8_t *)strs, strlen(strs));
        if (fabs(bar.frame.size.height - 66.0) > 0.5) { fprintf(stderr, "FAIL: the player bar is %g high\n", bar.frame.size.height); return 1; }
        BkEvent pbuf[64];
        (void)bk_poll_events(h, pbuf, 64, 0);
        CGFloat before = -1.0;
        int shown = 0;
        for (NSString *name in @[@"Previous", @"Play", @"Next", @"Speed, 2x", @"Speed"]) {
            for (id e in all_elements(bar)) {
                if (![e isKindOfClass:NSButtonCell.class] && ![e isKindOfClass:NSButton.class]) continue;
                NSButton *b = [e isKindOfClass:NSButton.class] ? e : (NSButton *)[(NSButtonCell *)e controlView];
                if (b.hidden || ![b.accessibilityLabel isEqualToString:name]) continue;
                if (NSMinX(b.frame) <= before) { fprintf(stderr, "FAIL: %s is out of its place in the bar\n", name.UTF8String); return 1; }
                before = NSMinX(b.frame);
                shown++;
                if (![name isEqualToString:@"Speed, 2x"]) [b performClick:nil];
                break;
            }
        }
        uint32_t pn = bk_poll_events(h, pbuf, 64, 0), said[8] = {0}, sn = 0;
        for (uint32_t i = 0; i < pn && sn < 8; i++) if (pbuf[i].kind == BK_EV_HOSTED_ACCESSORY_TAP) said[sn++] = pbuf[i].a;
        if (shown != 5 || sn != 4 || said[0] != 4u || said[1] != 1u || said[2] != 5u || said[3] != 512u) {
            fprintf(stderr, "FAIL: the bar shows %d buttons, and %u presses said %u %u %u %u\n", shown, sn, said[0], said[1], said[2], said[3]);
            return 1;
        }
        // A menu that is open while the app draws: its line is found again by name where it moved to, and one that is gone does nothing
        NSButton *speed = nil;
        for (NSView *v in views_in(bar)) if ([v.accessibilityLabel isEqualToString:@"Speed, 2x"]) speed = (NSButton *)v;
        if (![speed.accessibilityRole isEqualToString:NSAccessibilityMenuButtonRole]) { fprintf(stderr, "FAIL: the bar's menu is no menu button for VoiceOver\n"); return 1; }
        BkNowPlayingOption moved[2] = { { .text_off = 37, .text_len = 4 }, { .flags = 1, .text_off = 56, .text_len = 2 } };
        pi[0].option_count = 2;
        pi[1].flags = 1u;
        bk_mac_accessory_player(h, &pc, pi, 2, moved, 2, pm, 4, (const uint8_t *)ps, strlen(ps));
        for (NSString *name in @[@"2x", @"Gone"]) {
            NSMenuItem *line = [[NSMenuItem alloc] initWithTitle:name action:NSSelectorFromString(@"onBarLine:") keyEquivalent:@""];
            line.representedObject = speed;
            [NSApp sendAction:line.action to:bar from:line];
        }
        pn = bk_poll_events(h, pbuf, 64, 0); sn = 0;
        for (uint32_t i = 0; i < pn && sn < 8; i++) if (pbuf[i].kind == BK_EV_HOSTED_ACCESSORY_TAP) said[sn++] = pbuf[i].a;
        if (sn != 1 || said[0] != 257u) { fprintf(stderr, "FAIL: an open menu whose lines moved sent %u presses, the first %u\n", sn, said[0]); return 1; }
        BOOL lit = NO;
        for (NSView *v in views_in(bar)) if ([v.accessibilityLabel isEqualToString:@"Speed"]) lit = v.accessibilitySelected;
        if (!lit) { fprintf(stderr, "FAIL: VoiceOver does not hear that a button of the bar is on\n"); return 1; }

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
echo "[2/3] Compiling & running native media/HTTP/AppKit probe..."
clang -fobjc-arc -fmodules -Wno-c23-extensions -isysroot "$MAC_SDK" -I "$ROOT/bloodkit/mac" -I "$ROOT/scripts" \
    "$TMP/test_pr94_native.m" \
    "$ROOT/bloodkit/mac/bloodkit_metal.m" \
    "$ROOT/bloodkit/mac/bloodkit_appkit.m" \
    "$ROOT/bloodkit/mac/bloodkit_net.m" \
    -framework Cocoa -framework Carbon -framework Metal -framework QuartzCore -framework IOSurface \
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

echo "=== Control regressions (formerly PR #95) ==="
cat > "$TMP_DIR/harness.m" <<'EOF'
#import <objc/runtime.h>
#import <pthread.h>
#define BK_HARNESS_FAIL_PREFIX "PR95_REG_FAIL"
#include "mac_harness.h"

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
    return bkFindViewNamed(v, @"BKCanvasView");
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

mac_host_compile "$TMP_DIR/pr95_reg" "$TMP_DIR/harness.m"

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

echo "=== MEDIA AND CONTROL REGRESSIONS: ALL PASSED ==="
