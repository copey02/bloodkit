#!/usr/bin/env bash
# Run the shared host on macOS and Mac Catalyst without a device, sound output or media keys.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d /tmp/bk-audio.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/test.m" <<'EOF'
#import <Foundation/Foundation.h>
#import <AVFAudio/AVFAudio.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#else
#import <AppKit/AppKit.h>
#endif
#include <dlfcn.h>
#include <stdatomic.h>
#include "bloodkit_abi.h"

static _Atomic int failures;
static int opens, wakes, events, offMain, prepares, plays;
static uint64_t window = 11, target, woken;
static uint32_t command, previousCommand;
static float value;
#define CHECK(test) do { if (!(test)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #test); failures++; } } while (0)

uint64_t bk_default_window_handle(void) { CHECK(NSThread.isMainThread); return window; }
#if !TARGET_OS_IPHONE
uint64_t bk_audio_sibling_window(uint64_t handle) { CHECK(handle == window); return 0; }
#endif
static uint32_t probe; // a player to ask for from another thread during a callback
static void playersAreFree(void);
void bk_app_wake(void) { wakes++; playersAreFree(); }
void bk_app_wake_window(uint64_t handle) { wakes++; woken = handle; playersAreFree(); }
void bk_host_push_media_event(uint64_t handle, uint32_t cmd, float x) {
    if (!NSThread.isMainThread) offMain++;
    events++;
    target = handle;
    previousCommand = command;
    command = cmd;
    value = x;
    playersAreFree();
}

@class Player;
@protocol PlayerDelegate <NSObject>
@optional
- (void)audioPlayerDidFinishPlaying:(Player *)player successfully:(BOOL)ok;
- (void)audioPlayerDecodeErrorDidOccur:(Player *)player error:(NSError *)error;
@end

@interface Player : NSObject
@property (weak) id<PlayerDelegate> delegate;
@property BOOL enableRate, isPlaying;
@property double currentTime, duration;
@property float rate, volume;
@property NSInteger numberOfLoops;
@end
static Player *latest;
#if TARGET_OS_IPHONE
static _Atomic BOOL live; // whether the session is active in the end
#endif
static BOOL playOK = YES;
static _Atomic BOOL mainPlays; // main waits in `play` for a Play that ends on another thread
static BOOL counts(void) { return NSThread.isMainThread || mainPlays; }
// A slow step waits here until main has used the players.
static dispatch_semaphore_t slowStarted, slowMayEnd;
static _Atomic BOOL slowLoad, slowArtwork;
#if TARGET_OS_IPHONE
static _Atomic BOOL slowCategory, slowActivation;
#endif
static void beSlow(void) {
    dispatch_semaphore_signal(slowStarted);
    CHECK(!dispatch_semaphore_wait(slowMayEnd, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)));
}
@implementation Player
- (instancetype)initWithContentsOfURL:(NSURL *)url error:(NSError **)error {
    if ((self = [super init]) && NSThread.isMainThread) latest = self;
    if (atomic_exchange(&slowLoad, NO)) beSlow();
    return self;
}
- (BOOL)prepareToPlay { if (NSThread.isMainThread) prepares++; return YES; }
- (BOOL)play {
    if (counts()) plays++;
#if TARGET_OS_IPHONE
    if (playOK) live = YES; // the real one activates the session if it isn't active
#endif
    return self.isPlaying = playOK;
}
- (void)pause { self.isPlaying = NO; }
- (void)stop { self.isPlaying = NO; }
@end

#if TARGET_OS_IPHONE
static _Atomic int categories, activations, deactivations;
static _Atomic int asked;       // activations from any thread
static _Atomic int endRefusals; // how many of the next deactivations fail
static NSString *chosen;
static BOOL categoryOK = YES, activeOK = YES, endOK = YES;
static _Atomic BOOL newsWhileActivating;
static _Atomic int inside; // threads in the session at once
static void enter(void) { CHECK(atomic_fetch_add(&inside, 1) == 0); }
static void leave(void) { inside--; }
@interface Session : NSObject
@end
@implementation Session
+ (instancetype)sharedInstance {
    static Session *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ session = [Session new]; });
    return session;
}
- (BOOL)setCategory:(NSString *)category error:(NSError **)error {
    CHECK([category isEqual:AVAudioSessionCategoryPlayback]);
    enter();
    if (counts()) categories++;
    if (atomic_exchange(&slowCategory, NO)) beSlow();
    leave();
    return categoryOK;
}
- (BOOL)setCategory:(NSString *)category mode:(NSString *)mode routeSharingPolicy:(AVAudioSessionRouteSharingPolicy)policy
            options:(AVAudioSessionCategoryOptions)options error:(NSError **)error {
    CHECK(!options);
    chosen = [NSString stringWithFormat:@"%@ %@ %d", category, mode, policy == AVAudioSessionRouteSharingPolicyLongFormAudio];
    enter();
    categories++;
    if (atomic_exchange(&slowCategory, NO)) beSlow();
    leave();
    return categoryOK;
}
- (BOOL)setActive:(BOOL)active withOptions:(AVAudioSessionSetActiveOptions)options error:(NSError **)error {
    CHECK(!active && options == AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation);
    enter();
    deactivations++;
    BOOL ok = endOK;
    if (endRefusals > 0) { endRefusals--; ok = NO; }
    if (ok) live = NO;
    leave();
    return ok;
}
- (BOOL)setActive:(BOOL)active error:(NSError **)error {
    CHECK(active);
    enter();
    asked++;
    if (counts()) activations++;
    if (atomic_exchange(&slowActivation, NO)) beSlow();
    if (atomic_exchange(&newsWhileActivating, NO))
        [NSNotificationCenter.defaultCenter postNotificationName:AVAudioSessionInterruptionNotification object:self
            userInfo:@{AVAudioSessionInterruptionTypeKey:@(AVAudioSessionInterruptionTypeBegan)}];
    if (activeOK) live = YES;
    leave();
    return activeOK;
}
@end
#endif

typedef NSInteger (^Handler)(id);
@interface Command : NSObject
@property (copy) Handler handler;
@property (getter=isEnabled) BOOL enabled;
@property (copy) NSArray<NSNumber *> *preferredIntervals;
@end
@implementation Command
- (id)addTargetWithHandler:(Handler)handler {
    CHECK(!self.handler);
    self.handler = handler;
    return self.handler;
}
@end
@interface Center : NSObject
@property (copy) NSDictionary *nowPlayingInfo;
@property NSUInteger playbackState;
@property (strong) Command *playCommand, *pauseCommand, *togglePlayPauseCommand;
@property (strong) Command *nextTrackCommand, *previousTrackCommand, *changePlaybackPositionCommand;
@property (strong) Command *skipForwardCommand, *skipBackwardCommand;
@property double positionTime, interval;
@end
@implementation Center
+ (instancetype)sharedCommandCenter {
    static Center *center;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        center = [Center new];
        center.playCommand = [Command new];
        center.pauseCommand = [Command new];
        center.togglePlayPauseCommand = [Command new];
        center.nextTrackCommand = [Command new];
        center.previousTrackCommand = [Command new];
        center.changePlaybackPositionCommand = [Command new];
        center.skipForwardCommand = [Command new];
        center.skipBackwardCommand = [Command new];
    });
    return center;
}
+ (instancetype)defaultCenter { return [self sharedCommandCenter]; }
@end

static void *openMedia(const char *path, int mode) {
    CHECK(strstr(path, "MediaPlayer.framework") && mode == RTLD_LAZY);
    opens++;
    return &opens;
}
// Each constant is a string with its own name.
static void *mediaSymbol(const char *name) {
    static NSMutableDictionary<NSString *, NSValue *> *all;
    @synchronized (Center.class) {
        if (!all) all = [NSMutableDictionary dictionary];
        NSString *key = @(name);
        if (!all[key]) {
            void **constant = malloc(sizeof *constant);
            *constant = (void *)CFBridgingRetain(key);
            all[key] = [NSValue valueWithPointer:constant];
        }
        return all[key].pointerValue;
    }
}
static _Atomic BOOL artworkOK;
@interface Artwork : NSObject
@property CGSize size;
@end
@implementation Artwork
- (instancetype)initWithBoundsSize:(CGSize)size requestHandler:(id (^)(CGSize))handler {
    if ((self = [super init])) {
        self.size = size;
        CHECK([handler(size) size].width == size.width && size.width <= 1024 && size.height <= 1024);
    }
    return self;
}
@end
// Answers https://bk.test/<name> without a network.
static _Atomic int requests, webNow, webMost, bytesSent;
static dispatch_semaphore_t webMayAnswer; // holds /slow answers back
@interface Web : NSURLProtocol
@property (atomic) BOOL stopped, counted;
@end
@interface NSURLSessionConfiguration (Test)
@end
@implementation NSURLSessionConfiguration (Test)
+ (NSURLSessionConfiguration *)testSessionConfiguration {
    NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    cfg.protocolClasses = @[Web.class];
    return cfg;
}
@end
static NSData *drawn(size_t w, size_t h) {
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, 0, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    NSMutableData *png = [NSMutableData data];
    CGImageDestinationRef to = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)png, CFSTR("public.png"), 1, NULL);
    CGImageDestinationAddImage(to, image, NULL);
    CHECK(CGImageDestinationFinalize(to));
    CFRelease(to);
    CGImageRelease(image);
    CGContextRelease(ctx);
    CGColorSpaceRelease(rgb);
    return png;
}
static NSString *secret; // a picture on this device that no redirect may reach
static NSData *picture(void) {
    return [[NSData alloc] initWithBase64EncodedString:@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==" options:0];
}
@implementation Web
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return [request.URL.host isEqual:@"bk.test"]; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    requests++;
    self.counted = YES;
    int now = ++webNow;
    if (now > webMost) webMost = now;
    NSString *path = self.request.URL.path;
    NSURL *to = [path isEqual:@"/to-file"] ? [NSURL fileURLWithPath:secret] :
        [path isEqual:@"/to-web"] ? [NSURL URLWithString:@"https://bk.test/cover.png"] : nil;
    if (to) {
        NSHTTPURLResponse *moved = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:302 HTTPVersion:@"HTTP/1.1"
                                                             headerFields:@{@"Location":to.absoluteString}];
        [self.client URLProtocol:self wasRedirectedToRequest:[NSURLRequest requestWithURL:to] redirectResponse:moved];
        return;
    }
    if ([path hasPrefix:@"/slow"]) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            dispatch_semaphore_wait(webMayAnswer, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
            if (!self.stopped) [self answer:200 headers:nil body:drawn(5, 5)];
        });
        return;
    }
    if ([path isEqual:@"/declared"]) { // says it is too long, and would be a fine picture
        [self answer:200 headers:@{@"Content-Length":@"20971521"} body:picture()];
        return;
    }
    if ([path isEqual:@"/chunked"]) { // never says how long it is: a picture and then 64 MiB more
        [self.client URLProtocol:self didReceiveResponse:[self response:200 headers:@{@"Transfer-Encoding":@"chunked"}]
              cacheStoragePolicy:NSURLCacheStorageNotAllowed];
        [self.client URLProtocol:self didLoadData:picture()];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            for (int i = 0; i < 64 && !self.stopped; i++) {
                [self.client URLProtocol:self didLoadData:[NSMutableData dataWithLength:1 << 20]];
                bytesSent += 1 << 20;
                usleep(2000);
            }
            if (!self.stopped) [self.client URLProtocolDidFinishLoading:self];
        });
        return;
    }
    NSDictionary<NSString *, NSData *> *bodies = @{@"/cover.png":picture(), @"/large.png":drawn(3000, 1500),
                                                  @"/broken.png":[drawn(300, 300) subdataWithRange:NSMakeRange(0, 60)]};
    [self answer:bodies[path] ? 200 : 404 headers:nil body:bodies[path] ?: picture()];
}
- (NSHTTPURLResponse *)response:(NSInteger)status headers:(NSDictionary *)headers {
    return [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:headers];
}
- (void)answer:(NSInteger)status headers:(NSDictionary *)headers body:(NSData *)body {
    [self.client URLProtocol:self didReceiveResponse:[self response:status headers:headers]
          cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:body];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {
    self.stopped = YES;
    if (self.counted) webNow--;
    self.counted = NO;
}
@end
static Class mediaClass(NSString *name) {
    if ([name isEqual:@"MPMediaItemArtwork"]) { // asked for right before the picture loads
        CHECK(!NSThread.isMainThread); // a picture never keeps main waiting
        if (atomic_exchange(&slowArtwork, NO)) beSlow();
        return artworkOK ? Artwork.class : nil;
    }
    CHECK([name isEqual:@"MPRemoteCommandCenter"] || [name isEqual:@"MPNowPlayingInfoCenter"]);
    return Center.class;
}
#define AVAudioPlayer Player
#define AVAudioPlayerDelegate PlayerDelegate
#define AVAudioSession Session
#define dlopen openMedia
#define dlsym(handle, key) ((void)(handle), mediaSymbol(key))
#define NSClassFromString mediaClass
#define defaultSessionConfiguration testSessionConfiguration
#include "bloodkit_audio.m"

// Keep main occupied until a real worker has returned, without running any queued callbacks.
static void onWorker(dispatch_block_t work) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        CHECK(!NSThread.isMainThread);
        work();
        dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC))) abort();
}
static void worker(Handler handler) {
    onWorker(^{ CHECK(handler(nil) == 0); });
}
static void drain(void) {
    __block BOOL done = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ done = YES; });
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:2];
    while (!done && until.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:until];
    CHECK(done);
}

#if TARGET_OS_IPHONE
// Until the changes of the session that were asked for are done, and main has heard of them
static void turnsEnd(void) {
    dispatch_sync(bk_ios_session_queue(), ^{});
    drain();
}
#endif

// A Play from main, and what comes of it. On iOS it ends on the queue of the session.
static void play(uint32_t pid) {
#if TARGET_OS_IPHONE
    mainPlays = YES;
    bk_audio_play(pid);
    turnsEnd();
    mainPlays = NO;
#else
    bk_audio_play(pid);
#endif
}

// Until no picture is on its way
static void artworkDone(void) {
    for (int i = 0; i < 400; i++) {
        dispatch_sync(bk_artwork_queue(), ^{}); // also what nobody waits for any more
        BK_AUDIO_LOCK { if (!g_artworkLoading) return; }
        usleep(5000);
    }
    CHECK(0 && "a picture never finished loading");
}
static void show(const char *art, double elapsed, float rate, uint32_t playing) {
    bk_now_playing_set((const uint8_t *)"t", 1, NULL, 0, NULL, 0, (const uint8_t *)art, strlen(art), 100, elapsed, rate, playing);
}
static id shown(NSString *key) { return Center.defaultCenter.nowPlayingInfo[key]; }

static CGSize shownSize(void) { return [(Artwork *)shown(@"MPMediaItemPropertyArtwork") size]; }
static void waitFor(_Atomic int *count, int value) {
    for (int i = 0; i < 400 && *count < value; i++) usleep(5000);
    CHECK(*count >= value);
}
static void webArtwork(void) {
    webMayAnswer = dispatch_semaphore_create(0);
    show("https://bk.test/large.png", 0, 1.0f, 1);
    artworkDone();
    CHECK(shownSize().width == 1024 && shownSize().height == 512);
    show("HTTPS://bk.test/to-web", 0, 1.0f, 1);
    artworkDone();
    CHECK(shownSize().width == 1);

    // What gives no picture, or must not: one request each, and nothing of the last picture stays
    secret = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    CHECK([picture() writeToFile:secret atomically:YES]);
    const char *bad[] = {"https://bk.test/to-file", "https://bk.test/declared", "https://bk.test/chunked",
                         "https://bk.test/broken.png", "https:///no-host.png", "http://"};
    for (int i = 0; i < 6; i++) {
        int before = requests;
        for (int again = 0; again < 2; again++) {
            show(bad[i], 0, 1.0f, 1);
            artworkDone();
            if (shown(@"MPMediaItemPropertyArtwork") || !g_artworkRefused) { fprintf(stderr, "FAIL: %s\n", bad[i]); failures++; }
        }
        CHECK(requests == before + (i < 4));
    }
    CHECK(bytesSent >= 19 << 20 && bytesSent < 64 << 20); // given up on the way
    [NSFileManager.defaultManager removeItemAtPath:secret error:nil];

    // A, B and A again, while the first A is still on its way: only the last one counts
    int before = requests;
    show("https://bk.test/slow-a", 0, 1.0f, 1);
    waitFor(&requests, before + 1);
    uint64_t first = g_artworkGeneration;
    show("https://bk.test/slow-b", 0, 1.0f, 1);
    show("https://bk.test/slow-a", 0, 1.0f, 1);
    CHECK(g_artworkGeneration == first + 2);
    bk_artwork_loaded(first, YES, [Artwork new]); // the first A comes late, with a picture and without
    bk_artwork_loaded(first, YES, nil);
    CHECK(!shown(@"MPMediaItemPropertyArtwork") && g_artworkLoading && !g_artworkRefused);
    for (int i = 0; i < 3; i++) dispatch_semaphore_signal(webMayAnswer);
    artworkDone();
    CHECK(shownSize().width == 5 && !g_artworkRefused);

    // Cleared, and the same picture asked for again
    webMayAnswer = dispatch_semaphore_create(0);
    before = requests;
    show("https://bk.test/slow-c", 0, 1.0f, 1);
    waitFor(&requests, before + 1);
    first = g_artworkGeneration;
    bk_now_playing_clear();
    CHECK(g_artworkGeneration == first + 1 && !g_artworkLoading);
    show("https://bk.test/slow-c", 0, 1.0f, 1);
    CHECK(g_artworkGeneration == first + 2 && g_artworkLoading);
    bk_artwork_loaded(first, YES, nil);
    CHECK(g_artworkLoading && !g_artworkRefused);
    waitFor(&requests, before + 2); // the old request is given up without an answer
    for (int i = 0; i < 2; i++) dispatch_semaphore_signal(webMayAnswer);
    artworkDone();
    CHECK(shownSize().width == 5);

    // Many songs in a row do not pile up requests. The system ends a cancelled one a little after it says so.
    for (int i = 0; i < 40; i++) {
        char url[64];
        snprintf(url, sizeof url, "https://bk.test/slow-%d", i);
        show(url, 0, 1.0f, 1);
        if (i % 4 == 0) usleep(3000);
    }
    show("https://bk.test/cover.png", 0, 1.0f, 1);
    artworkDone();
    CHECK(shownSize().width == 1 && webMost <= 4);
    for (int i = 0; i < 40; i++) dispatch_semaphore_signal(webMayAnswer);
}

static void artwork(void) {
    NSString *kArt = @"MPMediaItemPropertyArtwork", *kRate = @"MPNowPlayingInfoPropertyPlaybackRate";
    NSString *kElapsed = @"MPNowPlayingInfoPropertyElapsedPlaybackTime";
    NSString *file = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    CHECK([picture() writeToFile:file atomically:YES]);
    artworkOK = YES;

    // The words are there at once, the picture joins them, and the position goes on from where the song is by then
    slowStarted = dispatch_semaphore_create(0);
    slowMayEnd = dispatch_semaphore_create(0);
    slowArtwork = YES;
    show(file.UTF8String, 10, 2.0f, 1);
    CHECK([shown(@"MPMediaItemPropertyTitle") isEqual:@"t"] && !shown(kArt) && [shown(kRate) isEqual:@2.0] && [shown(kElapsed) isEqual:@10.0]);
    CHECK(!dispatch_semaphore_wait(slowStarted, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)));
    usleep(50000);
    dispatch_semaphore_signal(slowMayEnd);
    artworkDone();
    Artwork *first = shown(kArt);
    CHECK([first isKindOfClass:Artwork.class] && first.size.width == 1);
    CHECK([shown(kElapsed) doubleValue] >= 10.1 && [shown(kElapsed) doubleValue] < 20 && [shown(kRate) isEqual:@2.0]);
    // The same picture is kept, also while paused, where the rate is 0
    show(file.UTF8String, 30, 2.0f, 0);
    CHECK(shown(kArt) == first && [shown(kRate) isEqual:@0.0] && [shown(kElapsed) isEqual:@30.0]);
    show("", 0, 1.0f, 1);
    CHECK(!shown(kArt) && !g_artwork);
    // A file that isn't there yet is tried again
    [NSFileManager.defaultManager removeItemAtPath:file error:nil];
    show(file.UTF8String, 0, 1.0f, 1);
    artworkDone();
    CHECK(!shown(kArt));
    [picture() writeToFile:file atomically:YES];
    show(file.UTF8String, 0, 1.0f, 1);
    artworkDone();
    CHECK(shown(kArt));
    // A large one is made small, a broken one is refused, and a pipe is not waited for
    NSData *large = drawn(1500, 3000);
    [large writeToFile:file atomically:YES];
    show("", 0, 1.0f, 1);
    show(file.UTF8String, 0, 1.0f, 1);
    artworkDone();
    CHECK(shownSize().width == 512 && shownSize().height == 1024);
    [[large subdataWithRange:NSMakeRange(0, 60)] writeToFile:file atomically:YES];
    show("", 0, 1.0f, 1);
    show(file.UTF8String, 0, 1.0f, 1);
    artworkDone();
    CHECK(!shown(kArt));
    [NSFileManager.defaultManager removeItemAtPath:file error:nil];
    CHECK(!mkfifo(file.fileSystemRepresentation, 0600));
    show("", 0, 1.0f, 1);
    show(file.UTF8String, 0, 1.0f, 1);
    artworkDone();
    CHECK(!shown(kArt));
    [NSFileManager.defaultManager removeItemAtPath:file error:nil];

    // Web addresses: one request each, also for one that fails
    for (int i = 0; i < 3; i++) { show("https://bk.test/cover.png", i, 1.0f, 1); artworkDone(); }
    CHECK(requests == 1 && shown(kArt));
    for (int i = 0; i < 3; i++) { show("https://bk.test/missing.png", i, 1.0f, 1); artworkDone(); }
    CHECK(requests == 2 && !shown(kArt) && shown(kElapsed));
    webArtwork();
    bk_now_playing_clear();
    CHECK(!g_artwork && !g_artworkPath && !g_publishedInfo);
    artworkOK = NO;
}

static void skips(void) {
    Center *center = Center.defaultCenter;
    bk_media_commands_enable_skip(11, BK_MEDIA_CMD_PLAY, 30, 15);
    CHECK(center.skipForwardCommand.enabled && [center.skipForwardCommand.preferredIntervals isEqual:@[@30.0]]);
    CHECK(center.skipBackwardCommand.enabled && [center.skipBackwardCommand.preferredIntervals isEqual:@[@15.0]]);
    CHECK(center.playCommand.enabled && !center.nextTrackCommand.enabled);
    center.interval = 30;
    CHECK(center.skipForwardCommand.handler(center) == 0 && command == BK_MEDIA_EV_SKIP_FORWARD && value == 30 && target == 11);
    center.interval = 15;
    CHECK(center.skipBackwardCommand.handler(center) == 0 && command == BK_MEDIA_EV_SKIP_BACKWARD && value == 15);
    bk_media_commands_enable_skip(11, BK_MEDIA_CMD_PLAY, 45, 0); // only an interval changes, or one goes
    CHECK([center.skipForwardCommand.preferredIntervals isEqual:@[@45.0]]);
    CHECK(!center.skipBackwardCommand.enabled && center.skipBackwardCommand.handler(center) == 200);
    bk_media_commands_enable_skip(11, 0, NAN, -5); // nothing left to claim
    CHECK(!g_remote.ownerHandle && !center.playCommand.enabled && !center.skipForwardCommand.enabled);
    bk_media_commands_enable_skip(11, 0, 10, 0); // skips alone are a claim too
    CHECK(center.skipForwardCommand.enabled && g_remote.ownerHandle == 11);
    // The plain call knows no skips, whatever bits it gets
    bk_media_commands_enable(11, ~0u);
    CHECK(center.nextTrackCommand.enabled && !center.skipForwardCommand.enabled && !center.skipBackwardCommand.enabled);
    bk_media_commands_enable(11, 0);
}

static void commands(void) {
    Center *center = Center.defaultCenter;
    bk_now_playing_set(NULL, 0, NULL, 0, NULL, 0, NULL, 0, 10, 0, 1, 1);
    CHECK(opens == 1 && center.nowPlayingInfo);
    bk_now_playing_clear();
    CHECK(!center.nowPlayingInfo && center.playbackState == 3);
    bk_media_commands_enable(11, BK_MEDIA_CMD_ALL);
    Handler next = center.nextTrackCommand.handler;
    Handler play = center.playCommand.handler;
    CHECK(next(nil) == 0 && command == BK_MEDIA_EV_NEXT && target == 11);
    CHECK(center.pauseCommand.handler(nil) == 0 && command == BK_MEDIA_EV_PAUSE);
    CHECK(center.togglePlayPauseCommand.handler(nil) == 0 && command == BK_MEDIA_EV_TOGGLE_PLAY_PAUSE);
    CHECK(center.previousTrackCommand.handler(nil) == 0 && command == BK_MEDIA_EV_PREV);
    center.positionTime = 2.5;
    CHECK(center.changePlaybackPositionCommand.handler(center) == 0 && command == BK_MEDIA_EV_SEEK && value == 2.5f);
    events = 0;
    worker(play);
    CHECK(center.pauseCommand.handler(nil) == 0);
    drain();
    CHECK(events == 2 && previousCommand == BK_MEDIA_EV_PLAY && command == BK_MEDIA_EV_PAUSE && !offMain);

    events = 0;
    onWorker(^{ bk_media_commands_enable(83, BK_MEDIA_CMD_NEXT); });
    CHECK(play(nil) == 200 && !events); // the worker's mask already applies before main updates the controls
    bk_media_commands_enable(99, BK_MEDIA_CMD_PLAY);
    drain();
    CHECK(center.playCommand.enabled && !center.nextTrackCommand.enabled);
    CHECK(play(nil) == 0 && target == 99 && events == 1);

    // A worker disable must invalidate already queued commands before the controls update.
    events = 0;
    worker(play);
    onWorker(^{ bk_media_commands_enable(99, 0); });
    drain();
    CHECK(!events && !center.playCommand.enabled && play(nil) == 200);

    events = 0;
    bk_media_commands_enable(11, BK_MEDIA_CMD_PLAY);
    CHECK(next(nil) == 200 && events == 0);
    bk_media_commands_enable(22, BK_MEDIA_CMD_PLAY);
    bk_media_commands_enable(11, 0);
    CHECK(center.playCommand.enabled && play(nil) == 0 && target == 22 && events == 1);

    bk_media_commands_enable(22, BK_MEDIA_CMD_PLAY);
    events = 0;
    worker(play);
    CHECK(events == 0);
    bk_media_commands_enable(22, BK_MEDIA_CMD_PLAY); // unchanged, so the queued Play is still valid
    drain();
    CHECK(events == 1 && target == 22 && command == BK_MEDIA_EV_PLAY && !offMain);
    events = 0;
    worker(play);
    bk_media_commands_enable(11, BK_MEDIA_CMD_PLAY);
    drain();
    CHECK(events == 0);
    worker(play);
    bk_media_commands_enable(11, BK_MEDIA_CMD_NEXT);
    bk_media_commands_enable(11, BK_MEDIA_CMD_PLAY);
    drain();
    CHECK(events == 0 && !offMain);
    worker(play);
    bk_media_commands_enable(11, 0);
    drain();
    CHECK(!center.playCommand.enabled && play(nil) == 200 && events == 0);
    CHECK(opens == 1);
}

static uint32_t openPlayer(void) {
    uint32_t pid = bk_audio_open_file((const uint8_t *)"/song", 5);
    CHECK(pid && bk_audio_status(pid, NULL, NULL) == BK_AUDIO_STATUS_VALID);
#if TARGET_OS_IPHONE
    CHECK(!prepares);
#endif
    return pid;
}

static void playback(void) {
    uint32_t pid = openPlayer();
    Player *player = latest;
    uint64_t owner = window++;
    for (int mode = 0; mode < 4; mode++) {
        wakes = 0;
        woken = 0;
        playOK = mode != 0;
        play(pid);
        id<PlayerDelegate> delegate = player.delegate;
        player.isPlaying = NO;
        if (mode == 2) {
            if ([delegate respondsToSelector:@selector(audioPlayerDecodeErrorDidOccur:error:)])
                [delegate audioPlayerDecodeErrorDidOccur:player error:nil];
            else CHECK(0 && "decode error callback missing");
        } else if (mode != 0) {
            [delegate audioPlayerDidFinishPlaying:player successfully:mode == 3];
        }
        uint32_t expected = mode == 3 ? BK_AUDIO_STATUS_VALID | BK_AUDIO_STATUS_FINISHED : 0;
        CHECK(wakes == 1 && woken == owner && bk_audio_status(pid, NULL, NULL) == expected);
        [delegate audioPlayerDidFinishPlaying:player successfully:mode != 3];
        CHECK(wakes == 1 && woken == owner && bk_audio_status(pid, NULL, NULL) == expected);
        if (mode != 3) {
            bk_audio_seek(pid, 12);
            CHECK(!bk_audio_status(pid, NULL, NULL));
            bk_audio_stop(pid);
            CHECK(wakes == 1 && !bk_audio_status(pid, NULL, NULL));
        }
        if (mode == 0) bk_audio_close(openPlayer());
    }
    play(pid);
    id<PlayerDelegate> old = player.delegate;
    play(pid);
    [old audioPlayerDidFinishPlaying:player successfully:YES];
    CHECK(wakes == 1 && bk_audio_status(pid, NULL, NULL) == (BK_AUDIO_STATUS_VALID | BK_AUDIO_STATUS_PLAYING));
    old = player.delegate;
    bk_audio_stop(pid);
    [old audioPlayerDidFinishPlaying:player successfully:YES];
    CHECK(wakes == 1 && bk_audio_status(pid, NULL, NULL) == BK_AUDIO_STATUS_VALID);
    play(pid);
    old = player.delegate;
    bk_audio_close(pid);
    [old audioPlayerDidFinishPlaying:player successfully:YES];
    CHECK(wakes == 1 && !bk_audio_status(pid, NULL, NULL));
}

static void seekBeforeDelivery(void) {
    uint32_t pid = openPlayer();
    Player *player = latest;
    wakes = 0;
    play(pid);
    for (int i = 0; i < 2; i++) {
        id<PlayerDelegate> delegate = player.delegate;
        CHECK(delegate != nil);
        onWorker(^{
            if (i == 0) [delegate audioPlayerDidFinishPlaying:player successfully:YES];
            else [delegate audioPlayerDecodeErrorDidOccur:player error:nil];
        });
        CHECK(!wakes);
        bk_audio_seek(pid, 32 + i);
        drain();
        double elapsed = 0;
        CHECK(bk_audio_status(pid, &elapsed, NULL) == (BK_AUDIO_STATUS_VALID | BK_AUDIO_STATUS_PLAYING));
        CHECK(!wakes && elapsed == 32 + i);
    }
    player.isPlaying = NO;
    [player.delegate audioPlayerDidFinishPlaying:player successfully:YES];
    CHECK(wakes == 1 && bk_audio_status(pid, NULL, NULL) == (BK_AUDIO_STATUS_VALID | BK_AUDIO_STATUS_FINISHED));
    bk_audio_close(pid);
}

#if TARGET_OS_IPHONE
static void notify(NSNotificationName name, NSDictionary *info) {
    [NSNotificationCenter.defaultCenter postNotificationName:name object:Session.sharedInstance userInfo:info];
    drain();
}
static void sessionTests(void) {
    categoryOK = NO;
    uint32_t pid = openPlayer();
    Player *playing = latest;
    play(pid);
    CHECK(categories > 0 && !activations && !plays && wakes == 1 && !bk_audio_status(pid, NULL, NULL));
    int before = categories;
    categoryOK = YES;
    activeOK = NO;
    play(pid);
    CHECK(categories == before + 1 && activations == 1 && !plays && wakes == 2);
    bk_audio_close(openPlayer());
    activeOK = YES;
    play(pid);
    CHECK(categories == before + 1 && activations == 2 && plays == 1);
    id<PlayerDelegate> delegate = playing.delegate;
    uint32_t other = openPlayer();
    window = 33;
    events = 0;
    notify(AVAudioSessionInterruptionNotification, @{AVAudioSessionInterruptionTypeKey:@(AVAudioSessionInterruptionTypeBegan)});
    CHECK(events == 1 && command == BK_MEDIA_EV_INTERRUPTION_BEGAN && target == 11);
    notify(AVAudioSessionInterruptionNotification, @{AVAudioSessionInterruptionTypeKey:@(AVAudioSessionInterruptionTypeEnded)});
    CHECK(events == 1);
    notify(AVAudioSessionInterruptionNotification, @{AVAudioSessionInterruptionTypeKey:@(AVAudioSessionInterruptionTypeEnded),
           AVAudioSessionInterruptionOptionKey:@(AVAudioSessionInterruptionOptionShouldResume)});
    CHECK(events == 2 && command == 8 && value == 1 && target == 11);
    notify(AVAudioSessionRouteChangeNotification, @{AVAudioSessionRouteChangeReasonKey:@(AVAudioSessionRouteChangeReasonOldDeviceUnavailable)});
    CHECK(events == 3 && command == BK_MEDIA_EV_ROUTE_UNPLUGGED && target == 11);
    before = categories;
    CHECK(playing.isPlaying && delegate && playing.delegate == delegate);
    notify(AVAudioSessionMediaServicesWereResetNotification, nil);
    CHECK(!bk_audio_status(pid, NULL, NULL) && !bk_audio_status(other, NULL, NULL));
    CHECK(!playing.isPlaying && !playing.delegate && !latest.delegate);
    [delegate audioPlayerDidFinishPlaying:playing successfully:YES];
    play(pid);
    CHECK(plays == 1 && activations == 2 && categories == before && events == 3 && wakes == 3);
    pid = openPlayer();
    CHECK(plays == 1 && activations == 2 && categories == before);
    play(pid);
    CHECK(categories == before + 1 && activations == 3 && plays == 2);
    bk_audio_close(pid);
}
#endif

// An app with an audio engine of its own, and no player
static void ownSession(void) {
#if TARGET_OS_IPHONE
    CHECK(!g_audioSlots.count);
    bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE); // as the players left it
    categories = activations = deactivations = events = 0;
    window = 44;
    categoryOK = activeOK = YES;
    NSDictionary *began = @{AVAudioSessionInterruptionTypeKey:@(AVAudioSessionInterruptionTypeBegan)};
    NSDictionary *ended = @{AVAudioSessionInterruptionTypeKey:@(AVAudioSessionInterruptionTypeEnded)};
    NSDictionary *resume = @{AVAudioSessionInterruptionTypeKey:@(AVAudioSessionInterruptionTypeEnded),
                             AVAudioSessionInterruptionOptionKey:@(AVAudioSessionInterruptionOptionShouldResume)};
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1 && !categories && !deactivations); // nothing to give back
    notify(AVAudioSessionInterruptionNotification, began);
    CHECK(!events);

    struct { uint32_t mode; NSString *category, *kind; int longForm; } modes[] = {
        {BK_AUDIO_SESSION_PLAYBACK, AVAudioSessionCategoryPlayback, AVAudioSessionModeDefault, 1},
        {BK_AUDIO_SESSION_AMBIENT, AVAudioSessionCategoryAmbient, AVAudioSessionModeDefault, 0},
        {BK_AUDIO_SESSION_SPOKEN_AUDIO, AVAudioSessionCategoryPlayback, AVAudioSessionModeSpokenAudio, 1},
    };
    for (int i = 0; i < 3; i++) {
        CHECK(bk_audio_session_set(modes[i].mode) == 1 && categories == i + 1 && activations == i + 1);
        NSString *want = [NSString stringWithFormat:@"%@ %@ %d", modes[i].category, modes[i].kind, modes[i].longForm];
        CHECK([chosen isEqual:want]);
    }
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_SPOKEN_AUDIO) == 1 && categories == 3 && activations == 4); // after an interruption
    CHECK(bk_audio_session_set(9) == 0 && activations == 4);

    notify(AVAudioSessionInterruptionNotification, began);
    CHECK(events == 1 && command == BK_MEDIA_EV_INTERRUPTION_BEGAN && target == 44);
    notify(AVAudioSessionInterruptionNotification, ended);
    CHECK(events == 2 && command == BK_MEDIA_EV_INTERRUPTION_ENDED && value == 0);
    notify(AVAudioSessionInterruptionNotification, resume);
    CHECK(events == 3 && command == BK_MEDIA_EV_INTERRUPTION_ENDED && value == 1);
    notify(AVAudioSessionRouteChangeNotification, @{AVAudioSessionRouteChangeReasonKey:@(AVAudioSessionRouteChangeReasonNewDeviceAvailable)});
    CHECK(events == 3);
    notify(AVAudioSessionRouteChangeNotification, @{AVAudioSessionRouteChangeReasonKey:@(AVAudioSessionRouteChangeReasonOldDeviceUnavailable)});
    CHECK(events == 4 && command == BK_MEDIA_EV_ROUTE_UNPLUGGED);

    // A player beside it keeps the app's mode, and one window hears each thing once
    uint32_t pid = openPlayer();
    play(pid);
    CHECK(categories == 3 && activations == 5);
    notify(AVAudioSessionInterruptionNotification, began);
    CHECK(events == 5);
    notify(AVAudioSessionMediaServicesWereResetNotification, nil);
    CHECK(events == 6 && command == BK_MEDIA_EV_SESSION_LOST && target == 44 && !g_audioSlots.count);
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_SPOKEN_AUDIO) == 1 && categories == 4 && activations == 6);

    categoryOK = NO;
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_AMBIENT) == 0 && activations == 6);
    categoryOK = YES;
    activeOK = NO;
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_AMBIENT) == 0 && categories == 6 && activations == 7);
    activeOK = YES;
    onWorker(^{ CHECK(bk_audio_session_set(BK_AUDIO_SESSION_PLAYBACK) == 1); });
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1 && deactivations == 1);
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1 && deactivations == 1);
    CHECK(!live);

    // A refusal leaves things as they were. A refused end is asked for again, and the app still hears the news.
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_PLAYBACK) == 1);
    activeOK = NO;
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_AMBIENT) == 0);
    CHECK(g_iosSessionMode == BK_AUDIO_SESSION_PLAYBACK && g_iosSessionUsed && g_iosSessionAsked == BK_AUDIO_SESSION_INACTIVE);
    activeOK = YES;
    endOK = NO;
    deactivations = 0;
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 0 && deactivations == 1 && live);
    CHECK(g_iosSessionMode == BK_AUDIO_SESSION_PLAYBACK && g_iosSessionUsed);
    events = 0;
    notify(AVAudioSessionInterruptionNotification, began);
    CHECK(events == 1);
    endOK = YES;
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1 && deactivations == 2 && !live);
    // The first activation of all is refused: there is no session to give back, and no news of one
    activeOK = NO;
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_PLAYBACK) == 0 && g_iosSessionMode == BK_AUDIO_SESSION_INACTIVE);
    activeOK = YES;
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1 && deactivations == 2);

    events = 0;
    notify(AVAudioSessionInterruptionNotification, began);
    CHECK(!events);
    // Players alone have their own default again
    int before = categories;
    chosen = nil;
    pid = openPlayer();
    play(pid);
    CHECK(categories == before + 1 && !chosen);
    notify(AVAudioSessionInterruptionNotification, ended);
    CHECK(!events);
    bk_audio_close(pid);
#else
    events = 0;
    for (uint32_t mode = 0; mode < 4; mode++) CHECK(bk_audio_session_set(mode) == 1);
    CHECK(!bk_audio_session_set(4) && !events);
    for (uint32_t mode = 0; mode < 4; mode++) bk_audio_session_request(11, mode);
    CHECK(!events);
    bk_audio_session_request(11, 4);
    CHECK(events == 1 && command == BK_MEDIA_EV_SESSION_LOST && target == 11);
#endif
}

static void destroyOwner(void) {
    window = 71;
    uint32_t pid = openPlayer();
    play(pid);
    BKAudioPlayerSlot *slot = g_audioSlots[@(pid)];
    Player *player = latest;
    bk_media_commands_enable(window, BK_MEDIA_CMD_ALL);
    Center *center = Center.defaultCenter;
    Handler next = center.nextTrackCommand.handler;
    uint64_t epoch = g_remote.epoch;
    bk_audio_window_destroyed(72);
    CHECK(g_remote.epoch == epoch && slot.ownerHandle == 71 && slot.playback.ownerHandle == 71);
    events = wakes = 0;
    worker(next);
    onWorker(^{ [player.delegate audioPlayerDidFinishPlaying:player successfully:YES]; });
    window = 72;
    bk_audio_window_destroyed(71);
    CHECK(!g_remote.ownerHandle && !g_remote.mask && g_remote.epoch == epoch + 1);
    CHECK(!center.playCommand.enabled && !center.pauseCommand.enabled && !center.togglePlayPauseCommand.enabled);
    CHECK(!center.nextTrackCommand.enabled && !center.previousTrackCommand.enabled && !center.changePlaybackPositionCommand.enabled);
    CHECK(next(nil) == 200 && slot.ownerHandle == 72 && slot.playback.ownerHandle == 72);
    bk_media_commands_enable(71, BK_MEDIA_CMD_ALL); // Even the same handle cannot inherit a queued command.
    drain();
    CHECK(!events && wakes == 1 && woken == 72);
    bk_audio_window_destroyed(71);
#if TARGET_OS_IPHONE
    bk_audio_session_event(BK_MEDIA_EV_INTERRUPTION_BEGAN, 0);
    CHECK(events == 1 && target == 72);
#endif
    play(pid);
    events = wakes = 0;
#if TARGET_OS_IPHONE
    window = 0; // UIKit has already detached its canvas.
#endif
    bk_audio_window_destroyed(72);
    CHECK(!slot.ownerHandle && !slot.playback.ownerHandle);
    window = 72;
    [player.delegate audioPlayerDidFinishPlaying:player successfully:YES];
#if TARGET_OS_IPHONE
    bk_audio_session_event(BK_MEDIA_EV_INTERRUPTION_BEGAN, 0);
    bk_audio_session_event(BK_MEDIA_EV_ROUTE_UNPLUGGED, 0);
#endif
    CHECK(!events && !wakes);
    // Play rebinds it even before the next window is up. The end then wakes the default window.
    window = 0;
    play(pid);
    window = 73;
    [player.delegate audioPlayerDidFinishPlaying:player successfully:YES];
    CHECK(wakes == 1 && !woken);
    bk_audio_close(pid);
}

static void playersAreFree(void) {
    if (!probe) return;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    uint32_t pid = probe;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        bk_audio_status(pid, NULL, NULL);
        dispatch_semaphore_signal(done);
    });
    BOOL free = !dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    CHECK(free && "a callback ran inside the players' lock");
    if (!free) exit(1); // every later callback would wait as long
}

static uint32_t openAny(void) { return bk_audio_open_file((const uint8_t *)"/song", 5); }

// Loading a song or a picture and starting the audio session can take long. Main must not wait for any of them.
static void duringSlow(_Atomic BOOL *step, dispatch_block_t work, dispatch_block_t onMain) {
    slowStarted = dispatch_semaphore_create(0);
    slowMayEnd = dispatch_semaphore_create(0);
    dispatch_group_t group = dispatch_group_create();
    *step = YES;
    dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), work);
    CHECK(!dispatch_semaphore_wait(slowStarted, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)));
    CHECK(bk_audio_status(probe, NULL, NULL) & BK_AUDIO_STATUS_VALID);
    if (onMain) onMain();
    dispatch_semaphore_signal(slowMayEnd);
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
}

#if TARGET_OS_IPHONE
// The system's restart ends the session and closes every player, the probe too
static void servicesRestart(void) {
    live = NO;
    notify(AVAudioSessionMediaServicesWereResetNotification, nil);
    probe = openPlayer();
}
// Returns once another thread has asked for INACTIVE and waits for its turn
static void endsMeanwhile(dispatch_group_t group) {
    uint32_t before;
    BK_AUDIO_LOCK { before = g_iosSessionEnds; }
    dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1);
    });
    for (int i = 0; i < 400; i++) {
        BK_AUDIO_LOCK { if (g_iosSessionEnds != before) return; }
        usleep(5000);
    }
    CHECK(0 && "INACTIVE never asked");
}
static void sessionOrder(void) {
    dispatch_group_t group = dispatch_group_create();
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1);
    // INACTIVE comes while an activation is held inside the system, by an app's engine, a player, and one after the other
    uint32_t song = openPlayer();
    Player *player = latest;
    _Atomic BOOL *steps[] = {&slowCategory, &slowActivation};
    for (int i = 0; i < 4; i++) {
        BOOL byPlayer = i & 1;
        g_iosSessionCategory = BK_IOS_SESSION_NONE;
        duringSlow(steps[i / 2], ^{
            if (byPlayer) bk_audio_play(song);
            else CHECK(bk_audio_session_set(BK_AUDIO_SESSION_SPOKEN_AUDIO) == 0);
        }, ^{ endsMeanwhile(group); });
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        drain();
        CHECK(bk_audio_status(song, NULL, NULL) == BK_AUDIO_STATUS_VALID); // silent as after a Pause, not failed
        CHECK(!live && !player.isPlaying && !g_iosSessionUsed && g_iosSessionMode == BK_AUDIO_SESSION_INACTIVE);
    }
    // One that still waits for its turn behind a held one never starts
    __block uint32_t late = 1;
    duringSlow(&slowActivation, ^{ bk_audio_session_set(BK_AUDIO_SESSION_PLAYBACK); }, ^{
        dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            late = bk_audio_session_set(BK_AUDIO_SESSION_AMBIENT);
        });
        usleep(50000);
        endsMeanwhile(group);
    });
    bk_audio_close(song);
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    CHECK(!late && !live && !g_iosSessionUsed && g_iosSessionMode == BK_AUDIO_SESSION_INACTIVE);
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_SPOKEN_AUDIO) == 1 && live); // and a new one works

    // INACTIVE comes meanwhile, and iOS refuses to end the late activation at first: the waiting INACTIVE asks again
    deactivations = 0;
    endRefusals = 1;
    duringSlow(&slowActivation, ^{ CHECK(bk_audio_session_set(BK_AUDIO_SESSION_PLAYBACK) == 0); }, ^{ endsMeanwhile(group); });
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    CHECK(deactivations == 2 && !live && !g_iosSessionUsed && g_iosSessionMode == BK_AUDIO_SESSION_INACTIVE);

    // The media services restart while the category is set or the session activated, for an engine and for a player, with an
    // earlier session or without: that was for nothing. Nothing stays live, and INACTIVE is right at once, before any new try.
    for (int i = 0; i < 8; i++) {
        BOOL activating = i & 1, byPlayer = i & 2, earlier = i & 4;
        uint32_t left = earlier ? BK_AUDIO_SESSION_SPOKEN_AUDIO : BK_AUDIO_SESSION_INACTIVE;
        CHECK(bk_audio_session_set(left) == 1);
        song = openPlayer();
        player = latest;
        g_iosSessionCategory = BK_IOS_SESSION_NONE;
        asked = deactivations = 0;
        duringSlow(steps[activating], ^{
            if (byPlayer) bk_audio_play(song);
            else CHECK(bk_audio_session_set(BK_AUDIO_SESSION_PLAYBACK) == 0);
        }, ^{
            servicesRestart();
        });
        CHECK(!live && asked == activating && deactivations == activating); // never activated, or ended at once
        CHECK(!player.isPlaying && !bk_audio_status(song, NULL, NULL));
        CHECK(!g_iosSessionUsed && g_iosSessionCategory == BK_IOS_SESSION_NONE && g_iosSessionMode == left);
        CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1 && !live && deactivations == activating);
        CHECK(g_iosSessionMode == BK_AUDIO_SESSION_INACTIVE);
        CHECK(bk_audio_session_set(BK_AUDIO_SESSION_PLAYBACK) == 1 && live && g_iosSessionUsed); // and a new one works
        CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1 && !live);
    }
    // iOS refuses to end the late activation: it stays known as live, and each INACTIVE asks again until it has ended
    for (int i = 0; i < 2; i++) {
        deactivations = 0;
        endRefusals = 2;
        duringSlow(&slowActivation, ^{ CHECK(bk_audio_session_set(BK_AUDIO_SESSION_PLAYBACK) == 0); }, ^{
            servicesRestart();
        });
        CHECK(live && g_iosSessionUsed && deactivations == 1);
        if (i) { // or a new activation takes it over
            endRefusals = 0;
            CHECK(bk_audio_session_set(BK_AUDIO_SESSION_SPOKEN_AUDIO) == 1 && live && g_iosSessionUsed);
        } else {
            CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 0 && live && g_iosSessionUsed && deactivations == 2);
        }
        CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1 && !live && !g_iosSessionUsed && deactivations == 3 - i);
    }
    // Both at once: a restart, and an INACTIVE that waits for its turn
    for (int i = 0; i < 2; i++) {
        g_iosSessionCategory = BK_IOS_SESSION_NONE;
        duringSlow(steps[i], ^{ CHECK(bk_audio_session_set(BK_AUDIO_SESSION_PLAYBACK) == 0); }, ^{
            servicesRestart();
            endsMeanwhile(group);
        });
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        CHECK(!live && !g_iosSessionUsed && g_iosSessionMode == BK_AUDIO_SESSION_INACTIVE);
    }
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_PLAYBACK) == 1);

    // News that the system posts from inside setActive, while main waits for its turn, must not lock up
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1);
    events = 0;
    newsWhileActivating = YES;
    slowStarted = dispatch_semaphore_create(0);
    slowMayEnd = dispatch_semaphore_create(0);
    slowActivation = YES;
    dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        CHECK(bk_audio_session_set(BK_AUDIO_SESSION_PLAYBACK) == 1);
    });
    dispatch_semaphore_wait(slowStarted, DISPATCH_TIME_FOREVER);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0),
                   ^{ dispatch_semaphore_signal(slowMayEnd); });
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_SPOKEN_AUDIO) == 1); // main, second in line
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    drain();
    CHECK(events == 1 && command == BK_MEDIA_EV_INTERRUPTION_BEGAN);

    // Play on main comes back too. The player counts as playing until iOS has answered, or something else came first.
    for (int i = 0; i < 6; i++) {
        CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1);
        song = openPlayer();
        player = latest;
        wakes = 0;
        activeOK = i != 1;
        slowActivation = YES;
        slowStarted = dispatch_semaphore_create(0);
        slowMayEnd = dispatch_semaphore_create(0);
        bk_audio_play(song);
        CHECK(!dispatch_semaphore_wait(slowStarted, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) && !player.isPlaying);
        CHECK(bk_audio_status(song, NULL, NULL) == (BK_AUDIO_STATUS_VALID | BK_AUDIO_STATUS_PLAYING));
        if (i == 2) bk_audio_pause(song);
        if (i == 3) bk_audio_stop(song);
        if (i == 4) bk_audio_close(song);
        if (i == 5) bk_audio_session_request(77, BK_AUDIO_SESSION_INACTIVE);
        if (i == 2 || i == 3) CHECK(bk_audio_status(song, NULL, NULL) == BK_AUDIO_STATUS_VALID);
        dispatch_semaphore_signal(slowMayEnd);
        turnsEnd();
        CHECK(player.isPlaying == (i == 0) && wakes == (i == 1)); // a refusal wakes the app
        uint32_t then[] = {BK_AUDIO_STATUS_VALID | BK_AUDIO_STATUS_PLAYING, 0, BK_AUDIO_STATUS_VALID, BK_AUDIO_STATUS_VALID, 0, BK_AUDIO_STATUS_VALID};
        CHECK(bk_audio_status(song, NULL, NULL) == then[i] && live == (i != 1 && i != 5));
        activeOK = YES;
        bk_audio_close(song);
    }
    // Pause and Play again before iOS has answered: one song, and it plays
    song = openPlayer();
    player = latest;
    bk_audio_play(song);
    bk_audio_pause(song);
    bk_audio_play(song);
    CHECK(bk_audio_status(song, NULL, NULL) & BK_AUDIO_STATUS_PLAYING);
    turnsEnd();
    CHECK(player.isPlaying && bk_audio_status(song, NULL, NULL) == (BK_AUDIO_STATUS_VALID | BK_AUDIO_STATUS_PLAYING));
    bk_audio_close(song);

    // A request comes back while iOS is still busy with it, and only a refusal is told
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1);
    events = 0;
    slowActivation = YES;
    slowStarted = dispatch_semaphore_create(0);
    slowMayEnd = dispatch_semaphore_create(0);
    bk_audio_session_request(77, BK_AUDIO_SESSION_PLAYBACK);
    CHECK(!dispatch_semaphore_wait(slowStarted, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) && !g_iosSessionUsed);
    bk_audio_session_request(77, BK_AUDIO_SESSION_SPOKEN_AUDIO); // behind it, and it stays
    dispatch_semaphore_signal(slowMayEnd);
    turnsEnd();
    CHECK(live && g_iosSessionMode == BK_AUDIO_SESSION_SPOKEN_AUDIO && !events);
    activeOK = NO;
    bk_audio_session_request(77, BK_AUDIO_SESSION_PLAYBACK);
    turnsEnd();
    CHECK(events == 1 && command == BK_MEDIA_EV_SESSION_LOST && target == 77 && g_iosSessionMode == BK_AUDIO_SESSION_SPOKEN_AUDIO);
    activeOK = YES;
    endRefusals = 1;
    bk_audio_session_request(77, BK_AUDIO_SESSION_INACTIVE);
    turnsEnd();
    CHECK(events == 1 && g_iosSessionUsed && live); // the session is still the app's
    bk_audio_session_request(77, BK_AUDIO_SESSION_INACTIVE);
    turnsEnd();
    CHECK(events == 1 && !g_iosSessionUsed && !live);
    // The app gave it up again before iOS had answered. The other way round the activation stays.
    for (int i = 0; i < 2; i++) {
        bk_audio_session_request(77, i ? BK_AUDIO_SESSION_INACTIVE : BK_AUDIO_SESSION_PLAYBACK);
        bk_audio_session_request(77, i ? BK_AUDIO_SESSION_PLAYBACK : BK_AUDIO_SESSION_INACTIVE);
        turnsEnd();
        CHECK(events == 1 && live == i && g_iosSessionUsed == i);
    }
    // One that waits takes its turn before a call that comes later
    bk_audio_session_request(77, BK_AUDIO_SESSION_AMBIENT);
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_SPOKEN_AUDIO) == 1 && g_iosSessionMode == BK_AUDIO_SESSION_SPOKEN_AUDIO);
    bk_audio_session_request(77, BK_AUDIO_SESSION_PLAYBACK);
    CHECK(bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE) == 1 && !live);
    turnsEnd();
    CHECK(events == 1 && !live);

    // All at once: whatever the order, the last INACTIVE leaves nothing active
    for (int round = 0; round < 50; round++) {
        for (int t = 0; t < 3; t++)
            dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                uint32_t pid = openAny();
                bk_audio_session_set(BK_AUDIO_SESSION_PLAYBACK + (uint32_t)t);
                bk_audio_play(pid);
                bk_audio_session_set(BK_AUDIO_SESSION_INACTIVE);
                bk_audio_close(pid);
            });
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        CHECK(!live && !g_iosSessionUsed && g_iosSessionMode == BK_AUDIO_SESSION_INACTIVE);
    }
    drain();
}
#endif

static _Atomic uint32_t lost, opened;
static void useEverything(void) {
    uint32_t pid = openAny();
    double elapsed, duration;
    if (!(bk_audio_status(pid, &elapsed, &duration) & BK_AUDIO_STATUS_VALID)) lost++;
    bk_audio_set_volume(pid, 0.5f);
    bk_audio_set_rate(pid, 1.5f);
    bk_audio_set_loops(pid, 1);
    bk_audio_play(pid);
    bk_audio_seek(pid, 0);
    bk_audio_pause(pid);
    bk_audio_stop(pid);
    bk_audio_status(probe, NULL, NULL);
    bk_audio_close(pid);
    if (bk_audio_status(pid, NULL, NULL)) lost++;
}
static void nowPlaying(const char *art, uint32_t playing) {
    bk_now_playing_set((const uint8_t *)"t", 1, NULL, 0, NULL, 0, (const uint8_t *)art, strlen(art), 10, 0, 1, playing);
}
static void useNowPlaying(int i) {
    nowPlaying(i % 2 ? "/no-art-a" : "/no-art-b", 1);
    if (i % 3 == 0) bk_now_playing_clear();
}

static void threads(int rounds) {
    alarm(50); // a damaged table can also hang
    probe = openPlayer();
    duringSlow(&slowLoad, ^{ bk_audio_close(openAny()); }, nil);

    // A song whose picture loads slowly must not replace what main set or cleared after it
    Center *center = Center.defaultCenter;
    duringSlow(&slowArtwork, ^{ nowPlaying("/slow", 1); }, ^{ nowPlaying("", 0); });
    artworkDone();
    CHECK(center.nowPlayingInfo && center.playbackState == BK_MP_PLAYBACK_PAUSED);
    duringSlow(&slowArtwork, ^{ nowPlaying("/slow", 1); }, ^{ bk_now_playing_clear(); });
    artworkDone();
    CHECK(!center.nowPlayingInfo && center.playbackState == BK_MP_PLAYBACK_STOPPED);
    duringSlow(&slowArtwork, ^{ nowPlaying("/slow", 1); }, ^{ bk_now_playing_clear(); });
    artworkDone();
    CHECK(!center.nowPlayingInfo && center.playbackState == BK_MP_PLAYBACK_STOPPED);
    duringSlow(&slowArtwork, ^{ nowPlaying("/slow", 1); }, nil);
    artworkDone();
    CHECK(center.nowPlayingInfo && center.playbackState == BK_MP_PLAYBACK_PLAYING);

#if TARGET_OS_IPHONE
    // Closed, stopped or paused while the session starts: Play must neither crash nor bring it back
    void (*halt[])(uint32_t) = {bk_audio_close, bk_audio_stop, bk_audio_pause};
    for (int i = 0; i < 3; i++) {
        uint32_t song = openPlayer();
        Player *silent = latest;
        void (*end)(uint32_t) = halt[i];
        duringSlow(&slowActivation, ^{ bk_audio_play(song); }, ^{ end(song); });
        CHECK(!silent.isPlaying && bk_audio_status(song, NULL, NULL) == (i ? BK_AUDIO_STATUS_VALID : 0u));
        play(song);
        CHECK(silent.isPlaying == (i > 0));
        bk_audio_close(song);
    }
    uint32_t sought = openPlayer();
    duringSlow(&slowActivation, ^{ bk_audio_play(sought); }, ^{ bk_audio_seek(sought, 3); });
    CHECK(latest.isPlaying && latest.currentTime == 3);
    bk_audio_close(sought);
    // Media services restart while the session starts: the player is gone, and the next Play sets the category again
    uint32_t reset = openPlayer();
    g_iosSessionCategory = BK_IOS_SESSION_NONE;
    duringSlow(&slowCategory, ^{ bk_audio_play(reset); }, ^{
        servicesRestart();
    });
    CHECK(!bk_audio_status(reset, NULL, NULL) && g_iosSessionCategory == BK_IOS_SESSION_NONE);
    sessionOrder();
#endif

    // Callbacks run app code, so the players must be free then
    uint32_t pid = openPlayer();
    playOK = NO;
    wakes = 0;
    play(pid);
    CHECK(wakes == 1);
    playOK = YES;
    play(pid);
    [latest.delegate audioPlayerDidFinishPlaying:latest successfully:YES];
    CHECK(wakes == 2);
#if TARGET_OS_IPHONE
    events = 0;
    bk_audio_session_event(BK_MEDIA_EV_INTERRUPTION_BEGAN, 0);
    CHECK(events == 1);
#endif
    bk_audio_close(pid);

    // Two workers and main do everything at once, while windows come and go
    lost = 0;
    dispatch_group_t all = dispatch_group_create();
    for (int t = 0; t < 2; t++)
        dispatch_group_async(all, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            for (int i = 0; i < rounds; i++) @autoreleasepool { useEverything(); useNowPlaying(i); }
        });
    for (int i = 0; i < rounds; i++) @autoreleasepool {
        useEverything();
        useNowPlaying(i);
        if (i % 16 == 0) { uint64_t old = window++; bk_audio_window_destroyed(old); }
#if TARGET_OS_IPHONE
        if (i % 16 == 8) bk_audio_session_event(BK_MEDIA_EV_ROUTE_UNPLUGGED, 0);
#endif
    }
    dispatch_group_wait(all, DISPATCH_TIME_FOREVER);
    artworkDone();
    if (lost) fprintf(stderr, "%u of %d players were lost or stayed after Close\n", lost, rounds * 3);
    CHECK(!lost && g_audioSlots.count == 1);
    CHECK(bk_audio_status(probe, NULL, NULL) & BK_AUDIO_STATUS_VALID);

    // The limit holds however many threads open players
    opened = 0;
    static uint32_t ids[BK_MAX_AUDIO_PLAYERS];
    for (int t = 0; t < 4; t++)
        dispatch_group_async(all, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            for (int i = 0; i < BK_MAX_AUDIO_PLAYERS; i++) {
                uint32_t id = openAny();
                uint32_t n = id ? opened++ : BK_MAX_AUDIO_PLAYERS;
                if (n < BK_MAX_AUDIO_PLAYERS) ids[n] = id;
            }
        });
    dispatch_group_wait(all, DISPATCH_TIME_FOREVER);
    CHECK(opened == BK_MAX_AUDIO_PLAYERS - 1 && g_audioSlots.count == BK_MAX_AUDIO_PLAYERS);
    for (uint32_t i = 0; i < opened && i < BK_MAX_AUDIO_PLAYERS; i++) bk_audio_close(ids[i]);
    CHECK(g_audioSlots.count == 1); // every id was its own
    bk_audio_close(probe);
    probe = 0;
    drain();
}

int main(int argc, char **argv) {
    @autoreleasepool {
        // Each cold path needs its own process because the loader uses dispatch_once.
        if (argc > 2) {
            threads(atoi(argv[2]));
        } else if (argc > 1) {
            bk_audio_window_destroyed(window);
            CHECK(!opens && !g_remote.epoch);
            bk_media_commands_enable(window, 0);
            CHECK(!opens);
        } else {
            bk_now_playing_clear();
            CHECK(!opens);
#if TARGET_OS_IPHONE
            sessionTests();
#endif
            playback();
            seekBeforeDelivery();
            commands();
            skips();
            artwork();
            ownSession();
            destroyOwner();
        }
    }
    return failures != 0;
}
EOF

# Exercise the link used by a real host. Keep window teardown, Metal's weak
# fallback and the audio implementation in separate translation units.
cat > "$TMP/window.m" <<'EOF'
#import <TargetConditionals.h>
#include <assert.h>
#if TARGET_OS_MACCATALYST
#define BK_IOS_NO_MAIN
#import "ios/bloodkit_uikit.m"
uint64_t bk_ios_app_open(uint64_t) { abort(); }
uint32_t bk_ios_app_tick(uint64_t, uint64_t, double) { abort(); }
void bk_ios_app_close(uint64_t) { abort(); }
#else
#import "mac/bloodkit_appkit.m"
#endif

uint64_t newWindow(void) {
    BkWindowSlot *slot = bk_slot_alloc();
    assert(slot);
    slot->is_headless = YES;
    return slot->handle;
}
EOF
cat > "$TMP/destroy.m" <<'EOF'
#import "bloodkit_audio.m"
#include <assert.h>
uint64_t newWindow(void);

int main(void) {
    @autoreleasepool {
        uint64_t owner = newWindow(), sibling = newWindow();
        // Seed an owner without installing handlers on the machine's command center.
        g_remote = (BKRemoteState){.ownerHandle = owner, .mask = BK_MEDIA_CMD_NEXT, .epoch = 41};
        bk_window_destroy(sibling);
        assert(g_remote.ownerHandle == owner && g_remote.mask == BK_MEDIA_CMD_NEXT && g_remote.epoch == 41);
        bk_window_destroy(owner);
        assert(!g_remote.ownerHandle && !g_remote.mask && g_remote.epoch == 42);
    }
}
EOF

IOS="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
status=0
for platform in macOS Catalyst; do
    flags=(-framework AppKit)
    if [[ "$platform" == Catalyst ]]; then
        flags=(-target "$(uname -m)-apple-ios17.4-macabi" -isystem "$IOS/usr/include"
               -iframework "$IOS/System/Library/Frameworks" -L"$IOS/usr/lib" -framework UIKit)
    fi
    echo "Testing audio host on $platform"
    xcrun --sdk macosx clang -std=c23 -fobjc-arc -Wall -Wextra -Werror -I"$ROOT/bloodkit/mac" \
        "${flags[@]}" -framework Foundation -framework AVFAudio -framework ImageIO -framework CoreGraphics -framework QuartzCore "$TMP/test.m" -o "$TMP/test"
    "$TMP/test" disable || status=1
    "$TMP/test" || status=1
    "$TMP/test" threads 3000 || { echo "FAIL: players used from several threads on $platform"; status=1; }
    xcrun --sdk macosx clang -std=c23 -fobjc-arc -g -fsanitize=thread -I"$ROOT/bloodkit/mac" \
        "${flags[@]}" -framework Foundation -framework AVFAudio -framework ImageIO -framework CoreGraphics -framework QuartzCore "$TMP/test.m" -o "$TMP/test-tsan"
    "$TMP/test-tsan" threads 150 > "$TMP/tsan.txt" 2>&1 || { echo "FAIL: ThreadSanitizer on $platform"; grep -E 'SUMMARY|FAIL|lost' "$TMP/tsan.txt" | sort | uniq -c | head -8; status=1; }
    xcrun --sdk macosx clang -std=c23 -fobjc-arc -O2 -Wall -Wextra -Werror -Wno-c23-extensions \
        -I"$ROOT/bloodkit" -I"$ROOT/bloodkit/mac" "${flags[@]}" \
        "$TMP/window.m" "$ROOT/bloodkit/mac/bloodkit_metal.m" "$TMP/destroy.m" \
        -framework Foundation -framework Metal -framework QuartzCore -framework CoreText -framework CoreGraphics \
        -framework CoreImage -framework IOSurface -framework AVFoundation -framework AVFAudio -framework ImageIO \
        -framework UniformTypeIdentifiers -framework UserNotifications -framework Security -framework LocalAuthentication \
        -framework CoreMedia -framework CoreVideo -o "$TMP/destroy"
    "$TMP/destroy" || status=1
done
if [[ "$status" == 0 ]]; then echo "PASS: audio host on macOS and Catalyst"; fi
exit "$status"
