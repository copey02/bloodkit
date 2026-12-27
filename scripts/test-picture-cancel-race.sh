#!/usr/bin/env bash
# Cancel pictures while other threads finish them: missing files, real files and HTTP from a server in the test itself.
#   --ref REV  test that revision's native code instead (fc55d479 crashes)
#   --tsan     build with ThreadSanitizer, macOS only
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d /tmp/bk-picture-cancel.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

KIT="$ROOT/bloodkit" platforms=(macOS Catalyst) build=(-O2)
while [[ $# -gt 0 ]]; do
    case "$1" in
        --ref) git -C "$ROOT" archive "${2:?--ref needs a revision}" bloodkit/mac bloodkit/ios | tar -x -C "$TMP"; KIT="$TMP/bloodkit"; shift 2 ;;
        --tsan) platforms=(macOS); build=(-O1 -g -fsanitize=thread); shift ;;
        *) echo "usage: $0 [--ref REV] [--tsan]" >&2; exit 2 ;;
    esac
done

cat > "$TMP/test.m" <<'EOF'
#import "bloodkit_metal.m"
#include <arpa/inet.h>
#include <netinet/in.h>
#include <objc/runtime.h>
#include <sys/socket.h>

// The parts of the hosts that bloodkit_metal.m calls. No window here.
void bk_app_wake_window(uint64_t handle) { (void)handle; }
uint64_t bk_default_window_handle(void) { return 0; }
BkWindowSlot *bk_slot_get(uint64_t handle) { (void)handle; return NULL; }
void bk_scroll_log_record_tile_draw(double ms) { (void)ms; }
void bk_scroll_log_record_tile_miss(uint32_t missing) { (void)missing; }

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #test); _exit(1); } } while (0)
enum { Batch = 8, Width = 24, Height = 16 };

static BkMetalEngine *engine;
static NSOperationQueue *manager; // the loader's own serial queue
static NSString *source;
static BOOL missing;
static uint64_t window = 1;
static long settledRound = -1;    // main thread only, like the next
static long delivered, keptAsked, keptDelivered;
static _Atomic long made, freed;

// Only the completion block holds it, so it goes when the block does.
@interface Request : NSObject {
@public
    long round;
    int calls;
    BOOL kept;
}
@end
@implementation Request
- (instancetype)init { atomic_fetch_add(&made, 1); return [super init]; }
- (void)dealloc { atomic_fetch_add(&freed, 1); }
@end

static long live(void) { return atomic_load(&made) - atomic_load(&freed); }

static void load(uint32_t req, long round, BOOL kept) {
    Request *r = [Request new];
    r->round = round;
    r->kept = kept;
    if (kept) keptAsked++;
    bk_metal_texture_load_source_async(window, req, engine, source, 64, ^(id<MTLTexture> tex, uint32_t w, uint32_t h, uint32_t rgb, uint32_t status) {
        (void)rgb;
        CHECK(NSThread.isMainThread);
        CHECK(++r->calls == 1);
        CHECK(r->kept || r->round > settledRound); // cancelled, and everything already on its way has arrived
        if (missing) CHECK(!tex && !w && !h && status == 2);
        else CHECK(tex && w == Width && h == Height && tex.width == Width && tex.height == Height && status == 1);
        delivered++;
        if (r->kept) keptDelivered++;
    });
}

static void drainMain(void) {
    __block BOOL done = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ done = YES; });
    while (!done) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1, true);
}

#define waitFor(condition) waitUntil(^BOOL{ return (condition); }, #condition)
static void waitUntil(BOOL (^ready)(void), const char *what) {
    for (CFTimeInterval end = CACurrentMediaTime() + 20; !ready(); usleep(10)) {
        if (CACurrentMediaTime() > end) { fprintf(stderr, "FAIL timeout waiting for %s\n", what); _exit(1); }
        drainMain();
    }
}

// Cancelling is queued too. A callback that went to the main queue before the cancel ran may still come. After this none may.
static void settle(long round) {
    [manager waitUntilAllOperationsAreFinished];
    drainMain();
    settledRound = round;
}

// Without a cancel every request calls back exactly once. Returns how long a batch takes, in microseconds.
static uint32_t control(void) {
    CFTimeInterval start = 0;
    for (int i = 0; i < 4; i++) @autoreleasepool {
        start = CACurrentMediaTime(); // the first ones also set up the decoder or the connections
        window++;
        for (uint32_t req = 1; req <= Batch; req++) load(req, 0, YES);
        waitFor(keptDelivered == keptAsked);
    }
    uint32_t us = (uint32_t)((CACurrentMediaTime() - start) * 1e6);
    waitFor(live() == 0);
    CHECK(delivered == 4 * Batch);
    return MIN(us, 20000u); // keeps the test short on a busy Mac
}

// Hold a batch just before its decode until the cancel is on the queue. The decodes then finish behind it, so none may call back.
static void cancelFirst(BOOL whole) {
    long before = delivered;
    BKImageHTTPManager *loader = BKImageHTTPManager.shared;
    dispatch_semaphore_t decoders = bk_metal_decode_sem();
    for (int i = 0; i < 4; i++) dispatch_semaphore_wait(decoders, DISPATCH_TIME_FOREVER);
    window++;
    for (uint32_t req = 1; req <= Batch; req++) load(req, 0, NO);
    __block BOOL loaded = NO;
    waitFor(({
        [manager addOperationWithBlock:^{ // everything in, and the downloads done
            loaded = [[loader valueForKey:@"allOps"] count] == Batch && [[loader valueForKey:@"byTask"] count] == 0;
        }];
        [manager waitUntilAllOperationsAreFinished];
        loaded;
    }));
    manager.suspended = YES;
    if (whole) bk_metal_texture_cancel_window(window);
    else for (uint32_t req = 1; req <= Batch; req++) bk_metal_texture_cancel_request(window, req);
    for (int i = 0; i < 4; i++) dispatch_semaphore_signal(decoders);
    waitFor(manager.operationCount >= (NSUInteger)(Batch + (whole ? 1 : Batch)));
    drainMain();
    CHECK(delivered == before);
    manager.suspended = NO;
    waitFor(live() == 0);
    CHECK(delivered == before);
}

// Cancel a batch at any moment between its start and its end: the whole window, or half of its requests one by one.
static void churn(BOOL whole, int rounds, uint32_t us) {
    settledRound = -1;
    for (int round = 0; round < rounds; round++) @autoreleasepool {
        window++;
        for (uint32_t req = 1; req <= Batch; req++) load(req, round, !whole && req % 2 == 0);
        usleep(arc4random_uniform(round % 2 ? us : 60)); // a missing file is done almost at once
        if (whole) bk_metal_texture_cancel_window(window);
        else for (uint32_t req = 1; req <= Batch; req += 2) bk_metal_texture_cancel_request(window, req);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, true);
        if (round % 64 == 63) settle(round);
    }
    settle(rounds);
    waitFor(keptDelivered == keptAsked && live() == 0); // decodes still at work finish here, and none may call back
}

static void *serveConnection(void *arg) {
    int fd = (int)(intptr_t)arg;
    @autoreleasepool {
        NSData *picture = [NSData dataWithContentsOfFile:NSProcessInfo.processInfo.arguments[1]];
        NSMutableData *reply = [[[NSString stringWithFormat:@"HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: %zu\r\n"
            "Cache-Control: no-store\r\n\r\n", (size_t)picture.length] dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
        [reply appendData:picture];
        char buf[8192];
        size_t have = 0;
        for (;;) {
            ssize_t n = recv(fd, buf + have, sizeof buf - 1 - have, 0);
            if (n <= 0) break; // cancelled
            have += (size_t)n;
            buf[have] = 0;
            if (!strstr(buf, "\r\n\r\n")) continue;
            have = 0;
            if (send(fd, reply.bytes, reply.length, 0) != (ssize_t)reply.length) break;
        }
    }
    close(fd);
    return NULL;
}

static void *serve(void *arg) {
    for (;;) {
        int fd = accept((int)(intptr_t)arg, NULL, NULL), on = 1;
        if (fd < 0) continue;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
        pthread_t t;
        CHECK(pthread_create(&t, NULL, serveConnection, (void *)(intptr_t)fd) == 0);
        pthread_detach(t);
    }
}

static NSString *startServer(void) {
    struct sockaddr_in addr = { .sin_len = sizeof addr, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    socklen_t len = sizeof addr;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    CHECK(fd >= 0 && !bind(fd, (struct sockaddr *)&addr, len) && !listen(fd, 128) && !getsockname(fd, (struct sockaddr *)&addr, &len));
    pthread_t t;
    CHECK(pthread_create(&t, NULL, serve, (void *)(intptr_t)fd) == 0);
    pthread_detach(t);
    return [NSString stringWithFormat:@"http://127.0.0.1:%d/picture.png", ntohs(addr.sin_port)];
}

static void writePicture(NSString *path) {
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, Width, Height, 8, 0, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(ctx, 1, 0.5, 0, 1);
    CGContextFillRect(ctx, CGRectMake(0, 0, Width, Height));
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    CGImageDestinationRef out = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    CGImageDestinationAddImage(out, image, NULL);
    CHECK(CGImageDestinationFinalize(out));
    CFRelease(out);
    CGImageRelease(image);
    CGContextRelease(ctx);
    CGColorSpaceRelease(space);
}

// What holds blocks and buffers may change on the loader's queue only, apart from the first store before the request is queued.
static void guard(SEL get, SEL set) {
    Method getter = class_getInstanceMethod(BKImageLoadOp.class, get), setter = class_getInstanceMethod(BKImageLoadOp.class, set);
    id (*oldGet)(id, SEL) = (id (*)(id, SEL))method_getImplementation(getter);
    void (*oldSet)(id, SEL, id) = (void (*)(id, SEL, id))method_getImplementation(setter);
    method_setImplementation(getter, imp_implementationWithBlock(^id(id op) {
        CHECK(NSOperationQueue.currentQueue == manager);
        return oldGet(op, get);
    }));
    method_setImplementation(setter, imp_implementationWithBlock(^(id op, id value) {
        CHECK(NSOperationQueue.currentQueue == manager || (NSThread.isMainThread && value));
        oldSet(op, set, value);
    }));
}

// test PICTURE missing|file|http ROUNDS
int main(int argc, char **argv) {
    @autoreleasepool {
        CHECK(argc == 4);
        alarm(120); // instead of hanging
        NSString *path = @(argv[1]), *kind = @(argv[2]);
        int rounds = atoi(argv[3]);
        writePicture(path);
        missing = [kind isEqual:@"missing"];
        source = missing ? [path stringByAppendingString:@".missing"] : [kind isEqual:@"http"] ? startServer() : path;
        engine = calloc(1, sizeof *engine);
        engine->device = MTLCreateSystemDefaultDevice();
        engine->queue = [engine->device newCommandQueue];
        CHECK(engine->device && engine->queue);
        manager = [BKImageHTTPManager.shared valueForKey:@"mgrQueue"];

        uint32_t us = control();
        long before = delivered;
        churn(YES, rounds, us);
        long late = delivered - before;
        churn(NO, rounds, us);
        cancelFirst(YES);
        cancelFirst(NO);
        guard(@selector(completion), @selector(setCompletion:));
        guard(@selector(buffer), @selector(setBuffer:));
        guard(@selector(task), @selector(setTask:));
        churn(YES, 32, us);
        churn(NO, 32, us);
        CHECK(live() == 0);
        printf("%d window + %d request rounds, %ld blocks made, %ld freed, %ld called back (%ld before a window's cancel), batch %u us\n",
               rounds, rounds, atomic_load(&made), atomic_load(&freed), delivered, late, us);
    }
    return 0;
}
EOF

IOS="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
export CFFIXED_USER_HOME="$TMP/home" # the loader's HTTP cache goes here
export TSAN_OPTIONS="halt_on_error=1"
compile() {
    local platform="$1" f flags=(-framework AppKit)
    if [[ "$platform" == Catalyst ]]; then
        flags=(-target "$(uname -m)-apple-ios17.4-macabi" -isystem "$IOS/usr/include"
               -iframework "$IOS/System/Library/Frameworks" -L"$IOS/usr/lib" -framework UIKit)
    fi
    for f in Foundation Metal QuartzCore CoreText CoreGraphics ImageIO UniformTypeIdentifiers AVFoundation CoreVideo CoreMedia IOSurface; do
        flags+=(-framework "$f")
    done
    xcrun --sdk macosx clang -std=c23 -fobjc-arc "${build[@]}" -Wall -Wextra -Werror -Wno-c23-extensions -I"$KIT/mac" \
        "${flags[@]}" "$TMP/test.m" -o "$TMP/$platform"
}

pids=()
for platform in "${platforms[@]}"; do compile "$platform" & pids+=($!); done
for pid in "${pids[@]}"; do wait "$pid"; done

# The three kinds don't depend on each other, so they run side by side.
bad=0 kinds=(missing file http) rounds=(6000 1500 400)
for platform in "${platforms[@]}"; do
    pids=()
    for i in 0 1 2; do
        name="$platform-${kinds[i]}"
        "$TMP/$platform" "$TMP/$name.png" "${kinds[i]}" "${rounds[i]}" > "$TMP/$name.log" 2>&1 & pids+=($!)
    done
    for i in 0 1 2; do
        name="$platform-${kinds[i]}" rc=0
        wait "${pids[i]}" 2>/dev/null || rc=$?
        cat "$TMP/$name.log"
        if [[ "$rc" -eq 0 ]]; then
            echo "PASS: picture cancel race on $platform, ${kinds[i]}"
        else
            echo "FAIL: picture cancel race on $platform, ${kinds[i]} (exit $rc)" >&2
            bad=1
        fi
    done
done
exit "$bad"
