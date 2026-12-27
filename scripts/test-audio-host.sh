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
static BOOL playOK = YES;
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
- (BOOL)play { if (NSThread.isMainThread) plays++; self.isPlaying = playOK; return playOK; }
- (void)pause { self.isPlaying = NO; }
- (void)stop { self.isPlaying = NO; }
@end

#if TARGET_OS_IPHONE
static int categories, activations;
static BOOL categoryOK = YES, activeOK = YES;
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
    if (NSThread.isMainThread) categories++;
    if (atomic_exchange(&slowCategory, NO)) beSlow();
    return categoryOK;
}
- (BOOL)setActive:(BOOL)active error:(NSError **)error {
    if (active && NSThread.isMainThread) activations++;
    if (active && atomic_exchange(&slowActivation, NO)) beSlow();
    return activeOK;
}
@end
#endif

typedef NSInteger (^Handler)(id);
@interface Command : NSObject
@property (copy) Handler handler;
@property (getter=isEnabled) BOOL enabled;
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
@property double positionTime;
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
static Class mediaClass(NSString *name) {
    if ([name isEqual:@"MPMediaItemArtwork"]) { // asked for right before the picture loads
        if (atomic_exchange(&slowArtwork, NO)) beSlow();
        return nil;
    }
    CHECK([name isEqual:@"MPRemoteCommandCenter"] || [name isEqual:@"MPNowPlayingInfoCenter"]);
    return Center.class;
}
#define AVAudioPlayer Player
#define AVAudioPlayerDelegate PlayerDelegate
#define AVAudioSession Session
#define dlopen openMedia
#define dlsym(handle, key) ((void)(handle), (void)(key), NULL)
#define NSClassFromString mediaClass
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
        bk_audio_play(pid);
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
    bk_audio_play(pid);
    id<PlayerDelegate> old = player.delegate;
    bk_audio_play(pid);
    [old audioPlayerDidFinishPlaying:player successfully:YES];
    CHECK(wakes == 1 && bk_audio_status(pid, NULL, NULL) == (BK_AUDIO_STATUS_VALID | BK_AUDIO_STATUS_PLAYING));
    old = player.delegate;
    bk_audio_stop(pid);
    [old audioPlayerDidFinishPlaying:player successfully:YES];
    CHECK(wakes == 1 && bk_audio_status(pid, NULL, NULL) == BK_AUDIO_STATUS_VALID);
    bk_audio_play(pid);
    old = player.delegate;
    bk_audio_close(pid);
    [old audioPlayerDidFinishPlaying:player successfully:YES];
    CHECK(wakes == 1 && !bk_audio_status(pid, NULL, NULL));
}

static void seekBeforeDelivery(void) {
    uint32_t pid = openPlayer();
    Player *player = latest;
    wakes = 0;
    bk_audio_play(pid);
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
}
static void sessionTests(void) {
    categoryOK = NO;
    uint32_t pid = openPlayer();
    Player *playing = latest;
    bk_audio_play(pid);
    CHECK(categories > 0 && !activations && !plays && wakes == 1 && !bk_audio_status(pid, NULL, NULL));
    int before = categories;
    categoryOK = YES;
    activeOK = NO;
    bk_audio_play(pid);
    CHECK(categories == before + 1 && activations == 1 && !plays && wakes == 2);
    bk_audio_close(openPlayer());
    activeOK = YES;
    bk_audio_play(pid);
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
    bk_audio_play(pid);
    CHECK(plays == 1 && activations == 2 && categories == before && events == 3 && wakes == 3);
    pid = openPlayer();
    CHECK(plays == 1 && activations == 2 && categories == before);
    bk_audio_play(pid);
    CHECK(categories == before + 1 && activations == 3 && plays == 2);
    bk_audio_close(pid);
}
#endif

static void destroyOwner(void) {
    window = 71;
    uint32_t pid = openPlayer();
    bk_audio_play(pid);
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
    bk_audio_play(pid);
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
    bk_audio_play(pid);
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

static _Atomic uint32_t lost, opened;
static uint32_t openAny(void) { return bk_audio_open_file((const uint8_t *)"/song", 5); }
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
    CHECK(center.nowPlayingInfo && center.playbackState == BK_MP_PLAYBACK_PAUSED);
    duringSlow(&slowArtwork, ^{ nowPlaying("/slow", 1); }, ^{ bk_now_playing_clear(); });
    CHECK(!center.nowPlayingInfo && center.playbackState == BK_MP_PLAYBACK_STOPPED);
    duringSlow(&slowArtwork, ^{ nowPlaying("/slow", 1); }, ^{ bk_now_playing_clear(); }); // nothing to clear yet
    CHECK(!center.nowPlayingInfo && center.playbackState == BK_MP_PLAYBACK_STOPPED);
    duringSlow(&slowArtwork, ^{ nowPlaying("/slow", 1); }, nil);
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
        bk_audio_play(song);
        CHECK(silent.isPlaying == (i > 0));
        bk_audio_close(song);
    }
    uint32_t sought = openPlayer();
    duringSlow(&slowActivation, ^{ bk_audio_play(sought); }, ^{ bk_audio_seek(sought, 3); });
    CHECK(latest.isPlaying && latest.currentTime == 3);
    bk_audio_close(sought);
    // Media services restart while the session starts: the player is gone, and the next Play sets the category again
    uint32_t reset = openPlayer();
    g_iosSessionConfigured = NO;
    duringSlow(&slowCategory, ^{ bk_audio_play(reset); }, ^{
        notify(AVAudioSessionMediaServicesWereResetNotification, nil);
        probe = openPlayer();
    });
    CHECK(!bk_audio_status(reset, NULL, NULL) && !g_iosSessionConfigured);
#endif

    // Callbacks run app code, so the players must be free then
    uint32_t pid = openPlayer();
    playOK = NO;
    wakes = 0;
    bk_audio_play(pid);
    CHECK(wakes == 1);
    playOK = YES;
    bk_audio_play(pid);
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
        g_remote = (BKRemoteState){owner, BK_MEDIA_CMD_NEXT, 41};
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
        flags=(-target "$(uname -m)-apple-ios17.0-macabi" -isystem "$IOS/usr/include"
               -iframework "$IOS/System/Library/Frameworks" -L"$IOS/usr/lib" -framework UIKit)
    fi
    echo "Testing audio host on $platform"
    xcrun --sdk macosx clang -std=c23 -fobjc-arc -Wall -Wextra -Werror -I"$ROOT/bloodkit/mac" \
        "${flags[@]}" -framework Foundation -framework AVFAudio "$TMP/test.m" -o "$TMP/test"
    "$TMP/test" disable || status=1
    "$TMP/test" || status=1
    "$TMP/test" threads 3000 || { echo "FAIL: players used from several threads on $platform"; status=1; }
    xcrun --sdk macosx clang -std=c23 -fobjc-arc -g -fsanitize=thread -I"$ROOT/bloodkit/mac" \
        "${flags[@]}" -framework Foundation -framework AVFAudio "$TMP/test.m" -o "$TMP/test-tsan"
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
