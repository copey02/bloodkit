// BloodKit Shared Native Audio, Lock Screen / Control Center Now Playing & Hardware Media Keys
// Compiled on both macOS (AppKit) and iOS / iPadOS (UIKit) with zero duplication.

#import <TargetConditionals.h>
#import <Foundation/Foundation.h>
#import <AVFAudio/AVFAudio.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#else
#import <AppKit/AppKit.h>
#endif

#include "bloodkit_abi.h"
#include <dlfcn.h>
#include <math.h>
#include <string.h>

// Implemented by bloodkit_appkit.m (macOS) and bloodkit_uikit.m (iOS)
extern uint64_t bk_default_window_handle(void);
#if !TARGET_OS_IPHONE
extern uint64_t bk_audio_sibling_window(uint64_t handle);
#endif
extern void bk_app_wake_window(uint64_t handle);
extern void bk_host_push_media_event(uint64_t handle, uint32_t cmd, float value);

#define BK_MAX_AUDIO_PLAYERS 64

// A new delegate invalidates pending callbacks on every Play and Seek.
@interface BKAudioPlayback : NSObject <AVAudioPlayerDelegate>
@property (nonatomic) uint64_t ownerHandle;
@property (nonatomic) BOOL ownerDetached;
@property (nonatomic) BOOL finished;
@property (nonatomic) BOOL failed;
@end

// Any thread may call `bk_audio_*`, `bk_now_playing_*` and `bk_media_commands_enable`. This one lock guards all state of this
// file: the players and their slots, the audio session's flags, the published song and its picture, and the command owner.
// Main takes it every frame. So load files, set up the audio session, look up windows, and wake or push events outside it,
// and never wait for main inside it.
#define BK_AUDIO_LOCK @synchronized (BKAudioPlayback.class)

@implementation BKAudioPlayback
- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)flag {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self audioPlayerDidFinishPlaying:player successfully:flag];
        });
        return;
    }
    uint64_t owner;
    BK_AUDIO_LOCK {
        if (player.delegate != self || self.finished || self.failed) return;
        self.finished = flag;
        self.failed = !flag;
        if (!flag) [player stop];
        // A zero wake selects the default window. Only initially unbound players may do that.
        if (self.ownerDetached) return;
        owner = self.ownerHandle;
    }
    bk_app_wake_window(owner);
}

- (void)audioPlayerDecodeErrorDidOccur:(AVAudioPlayer *)player error:(NSError *)error {
    (void)error;
    [self audioPlayerDidFinishPlaying:player successfully:NO];
}
@end

@interface BKAudioPlayerSlot : NSObject
@property (nonatomic, strong) AVAudioPlayer *player;
@property (nonatomic, strong) BKAudioPlayback *playback;
@property (nonatomic) BOOL ownerDetached;
@property (nonatomic) uint64_t ownerHandle;
@property (nonatomic) uint32_t halts; // counts Pause and Stop, for a Play that is still starting the audio session
@end

@implementation BKAudioPlayerSlot
- (void)resetDelegate {
    self.playback = [BKAudioPlayback new];
    self.playback.ownerHandle = self.ownerHandle;
    self.playback.ownerDetached = self.ownerDetached;
    self.player.delegate = self.playback;
}
@end

static NSMutableDictionary<NSNumber *, BKAudioPlayerSlot *> *g_audioSlots = nil;
static uint32_t g_nextAudioId = 1u;

#if TARGET_OS_IPHONE
static BOOL g_iosSessionConfigured = NO;
static uint32_t g_iosSessionResets = 0u;

static void bk_audio_session_event(uint32_t command, float value) {
    // A window can have several players. Snapshot owners before pushing events, which may run app code.
    NSMutableSet<NSNumber *> *owners = [NSMutableSet set];
    uint64_t window = bk_default_window_handle();
    BK_AUDIO_LOCK {
        for (BKAudioPlayerSlot *slot in g_audioSlots.allValues) {
            if (!slot.ownerHandle && !slot.ownerDetached) {
                slot.ownerHandle = window;
                slot.playback.ownerHandle = window;
            }
            if (slot.ownerHandle) [owners addObject:@(slot.ownerHandle)];
        }
    }
    for (NSNumber *owner in owners) bk_host_push_media_event(owner.unsignedLongLongValue, command, value);
}

static void bk_ios_observe_audio_session(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        NSOperationQueue *main = NSOperationQueue.mainQueue;
        [center addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:main
                        usingBlock:^(NSNotification *note) {
            NSNumber *type = note.userInfo[AVAudioSessionInterruptionTypeKey];
            NSNumber *options = note.userInfo[AVAudioSessionInterruptionOptionKey];
            if (type.unsignedIntegerValue == AVAudioSessionInterruptionTypeBegan) {
                bk_audio_session_event(BK_MEDIA_EV_INTERRUPTION_BEGAN, 0.0f);
            } else if (type.unsignedIntegerValue == AVAudioSessionInterruptionTypeEnded &&
                       (options.unsignedIntegerValue & AVAudioSessionInterruptionOptionShouldResume)) {
                bk_audio_session_event(BK_MEDIA_EV_INTERRUPTION_ENDED, 1.0f);
            }
        }];
        [center addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:main
                        usingBlock:^(NSNotification *note) {
            NSNumber *reason = note.userInfo[AVAudioSessionRouteChangeReasonKey];
            if (reason.unsignedIntegerValue == AVAudioSessionRouteChangeReasonOldDeviceUnavailable) {
                bk_audio_session_event(BK_MEDIA_EV_ROUTE_UNPLUGGED, 0.0f);
            }
        }];
        [center addObserverForName:AVAudioSessionMediaServicesWereResetNotification object:nil queue:main
                        usingBlock:^(NSNotification *note) {
            (void)note;
            BK_AUDIO_LOCK {
                g_iosSessionConfigured = NO;
                g_iosSessionResets++;
                if (!g_audioSlots.count) return;
                for (NSNumber *key in g_audioSlots.allKeys) bk_audio_close(key.unsignedIntValue);
            }
            bk_app_wake();
        }];
    });
}

// Both activation and prepareToPlay can interrupt other apps. Wait for an explicit Play.
static BOOL bk_ios_activate_audio_session(void) {
    AVAudioSession *session = AVAudioSession.sharedInstance;
    BOOL configured;
    uint32_t resets;
    BK_AUDIO_LOCK {
        configured = g_iosSessionConfigured;
        resets = g_iosSessionResets;
    }
    if (!configured) {
        if (![session setCategory:AVAudioSessionCategoryPlayback error:NULL]) return NO;
        // A reset since then has dropped the category again.
        BK_AUDIO_LOCK { g_iosSessionConfigured = resets == g_iosSessionResets; }
    }
    return [session setActive:YES error:NULL];
}
#endif

static NSString *bk_audio_nsstring(const uint8_t *bytes, size_t len) {
    if (!bytes || len == 0) return @"";
    return [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding] ?: @"";
}

uint32_t bk_audio_open_file(const uint8_t *path, size_t path_len) {
    if (!path || path_len == 0) return 0u;
    @autoreleasepool {
        BK_AUDIO_LOCK { if (g_audioSlots.count >= BK_MAX_AUDIO_PLAYERS) return 0u; }

        NSString *pStr = bk_audio_nsstring(path, path_len);
        if (pStr.length == 0) return 0u;
        NSURL *url = [NSURL fileURLWithPath:pStr];
        NSError *err = nil;
        AVAudioPlayer *ap = [[AVAudioPlayer alloc] initWithContentsOfURL:url error:&err];
        if (!ap || err) return 0u;
        ap.enableRate = YES;
#if TARGET_OS_IPHONE
        bk_ios_observe_audio_session();
#else
        [ap prepareToPlay];
#endif

        BKAudioPlayerSlot *slot = [[BKAudioPlayerSlot alloc] init];
        // The open ABI has no handle. Bind to the key window, or defer lookup until one exists.
        if (NSThread.isMainThread) slot.ownerHandle = bk_default_window_handle();
        slot.player = ap;
        [slot resetDelegate];
        BK_AUDIO_LOCK {
            if (g_audioSlots.count >= BK_MAX_AUDIO_PLAYERS) return 0u; // another thread took the last place
            if (!g_audioSlots) g_audioSlots = [NSMutableDictionary dictionary];
            uint32_t pid = g_nextAudioId++;
            if (pid == 0u) pid = g_nextAudioId++;
            g_audioSlots[@(pid)] = slot;
            return pid;
        }
    }
}

void bk_audio_play(uint32_t player_id) {
    @autoreleasepool {
        BOOL onMain = NSThread.isMainThread;
        uint64_t window = onMain ? bk_default_window_handle() : 0u;
        BKAudioPlayerSlot *slot;
        uint32_t halts;
        BK_AUDIO_LOCK {
            slot = g_audioSlots[@(player_id)];
            if (!slot || !slot.player) return;
            if (!slot.ownerHandle && onMain) {
                slot.ownerHandle = window;
                slot.ownerDetached = NO;
            }
            [slot resetDelegate];
            halts = slot.halts;
        }
        BOOL ready = YES;
#if TARGET_OS_IPHONE
        ready = bk_ios_activate_audio_session();
#endif
        AVAudioPlayer *player;
        BKAudioPlayback *failed = nil;
        BK_AUDIO_LOCK {
            // Another thread may have closed, paused or stopped it meanwhile. Then it stays silent.
            player = slot.player;
            if (!player || slot.halts != halts) return;
            if (!ready || ![player play]) failed = slot.playback;
        }
        [failed audioPlayerDidFinishPlaying:player successfully:NO];
    }
}

void bk_audio_pause(uint32_t player_id) {
    @autoreleasepool { BK_AUDIO_LOCK {
        BKAudioPlayerSlot *slot = g_audioSlots[@(player_id)];
        if (!slot || !slot.player) return;
        slot.halts++;
        [slot.player pause];
    } }
}

void bk_audio_stop(uint32_t player_id) {
    @autoreleasepool { BK_AUDIO_LOCK {
        BKAudioPlayerSlot *slot = g_audioSlots[@(player_id)];
        if (!slot || !slot.player) return;
        slot.halts++;
        slot.player.delegate = nil;
        if (!slot.playback.failed) slot.playback = nil;
        [slot.player stop];
        slot.player.currentTime = 0.0;
    } }
}

void bk_audio_close(uint32_t player_id) {
    @autoreleasepool { BK_AUDIO_LOCK {
        NSNumber *key = @(player_id);
        BKAudioPlayerSlot *slot = g_audioSlots[key];
        if (!slot) return;
        if (slot.player) {
            slot.player.delegate = nil;
            [slot.player stop];
            slot.player = nil;
        }
        [g_audioSlots removeObjectForKey:key];
    } }
}

void bk_audio_seek(uint32_t player_id, double time_s) {
    @autoreleasepool { BK_AUDIO_LOCK {
        BKAudioPlayerSlot *slot = g_audioSlots[@(player_id)];
        if (!slot || !slot.player) return;
        double dur = slot.player.duration;
        double clamped = fmax(0.0, (dur > 0.0) ? fmin(time_s, dur) : time_s);
        // EOF or a decode error may already be waiting on the main queue for the old position.
        if (!slot.playback.failed) [slot resetDelegate];
        slot.player.currentTime = clamped;
    } }
}

void bk_audio_set_volume(uint32_t player_id, float volume_01) {
    @autoreleasepool { BK_AUDIO_LOCK {
        BKAudioPlayerSlot *slot = g_audioSlots[@(player_id)];
        if (!slot || !slot.player) return;
        slot.player.volume = fmaxf(0.0f, fminf(1.0f, volume_01));
    } }
}

void bk_audio_set_rate(uint32_t player_id, float rate) {
    @autoreleasepool { BK_AUDIO_LOCK {
        BKAudioPlayerSlot *slot = g_audioSlots[@(player_id)];
        if (!slot || !slot.player) return;
        slot.player.enableRate = YES;
        slot.player.rate = fmaxf(0.5f, fminf(2.0f, rate));
    } }
}

void bk_audio_set_loops(uint32_t player_id, int32_t loops) {
    @autoreleasepool { BK_AUDIO_LOCK {
        BKAudioPlayerSlot *slot = g_audioSlots[@(player_id)];
        if (!slot || !slot.player) return;
        slot.player.numberOfLoops = (NSInteger)loops;
    } }
}

uint32_t bk_audio_status(uint32_t player_id, double *out_elapsed, double *out_duration) {
    @autoreleasepool { BK_AUDIO_LOCK {
        BKAudioPlayerSlot *slot = g_audioSlots[@(player_id)];
        // The ABI reserves FINISHED for clean EOF. A failed attempt is invalid until retried.
        if (!slot || !slot.player || slot.playback.failed) {
            if (out_elapsed) *out_elapsed = 0.0;
            if (out_duration) *out_duration = 0.0;
            return 0u;
        }
        if (out_elapsed) *out_elapsed = slot.player.currentTime;
        if (out_duration) *out_duration = slot.player.duration;
        uint32_t flags = BK_AUDIO_STATUS_VALID;
        if (slot.player.isPlaying) flags |= BK_AUDIO_STATUS_PLAYING;
        if (slot.playback.finished) flags |= BK_AUDIO_STATUS_FINISHED;
        return flags;
    } }
}

// ----------------------------------------------------------------------------
// System Now Playing (MPNowPlayingInfoCenter) & Hardware Media Keys (MPRemoteCommandCenter)
// Loaded lazily via dlopen() + NSClassFromString() so non-audio apps never load MediaPlayer at launch.
// ----------------------------------------------------------------------------

// Exact Apple SDK enum values (MPNowPlayingInfoCenter.h / MPRemoteCommand.h)
enum {
    BK_MP_PLAYBACK_PLAYING = 1,
    BK_MP_PLAYBACK_PAUSED  = 2,
    BK_MP_PLAYBACK_STOPPED = 3,
};
enum {
    BK_MP_CMD_STATUS_SUCCESS       = 0,
    BK_MP_CMD_STATUS_FAILED        = 200,
};

@protocol BKMPNowPlayingCenterProto <NSObject>
+ (id<BKMPNowPlayingCenterProto>)defaultCenter;
@property (nonatomic, copy) NSDictionary<NSString *, id> *nowPlayingInfo;
@property (nonatomic, assign) NSUInteger playbackState;
@end

@protocol BKMPArtworkProto <NSObject>
#if TARGET_OS_IPHONE
- (instancetype)initWithBoundsSize:(CGSize)boundsSize requestHandler:(UIImage *(^)(CGSize size))requestHandler;
#else
- (instancetype)initWithBoundsSize:(NSSize)boundsSize requestHandler:(NSImage *(^)(NSSize size))requestHandler;
#endif
@end

@protocol BKMPRemoteCommandEventProto <NSObject>
@property (nonatomic, readonly) NSTimeInterval positionTime;
@end

@protocol BKMPRemoteCommandProto <NSObject>
@property (nonatomic, assign, getter=isEnabled) BOOL enabled;
- (id)addTargetWithHandler:(NSInteger (^)(id event))handler;
@end

@protocol BKMPRemoteCommandCenterProto <NSObject>
+ (id<BKMPRemoteCommandCenterProto>)sharedCommandCenter;
@property (nonatomic, readonly) id<BKMPRemoteCommandProto> playCommand;
@property (nonatomic, readonly) id<BKMPRemoteCommandProto> pauseCommand;
@property (nonatomic, readonly) id<BKMPRemoteCommandProto> togglePlayPauseCommand;
@property (nonatomic, readonly) id<BKMPRemoteCommandProto> nextTrackCommand;
@property (nonatomic, readonly) id<BKMPRemoteCommandProto> previousTrackCommand;
@property (nonatomic, readonly) id<BKMPRemoteCommandProto> changePlaybackPositionCommand;
@end

static void *bk_lazy_media_player_handle(void) {
    static void *h = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        h = dlopen("/System/Library/Frameworks/MediaPlayer.framework/MediaPlayer", RTLD_LAZY);
    });
    return h;
}

static NSString *bk_mp_const_str(const char *symName) {
    void *h = bk_lazy_media_player_handle();
    if (!h) return nil;
    NSString * __unsafe_unretained const *p = (NSString * __unsafe_unretained const *)dlsym(h, symName);
    return (p && *p) ? *p : nil;
}

static id<BKMPNowPlayingCenterProto> g_publishedCenter;
static NSString *g_cachedArtworkPath = nil;
static id g_cachedArtwork = nil;
// The picture loads outside the lock, so a later call can finish first. It must not be undone by the earlier one.
static uint64_t g_nowPlayingCalls, g_nowPlayingPublished;

static id bk_load_artwork(NSString *path) {
    Class artCls = NSClassFromString(@"MPMediaItemArtwork");
    if (!artCls) return nil;
#if TARGET_OS_IPHONE
    UIImage *img = [UIImage imageWithContentsOfFile:path];
    if (!img) return nil;
    return [(id<BKMPArtworkProto>)[artCls alloc] initWithBoundsSize:img.size requestHandler:^UIImage *(CGSize s) {
        (void)s;
        return img;
    }];
#else
    NSImage *img = [[NSImage alloc] initWithContentsOfFile:path];
    if (!img || img.size.width <= 0.5 || img.size.height <= 0.5) return nil;
    return [(id<BKMPArtworkProto>)[artCls alloc] initWithBoundsSize:img.size requestHandler:^NSImage *(NSSize s) {
        (void)s;
        return img;
    }];
#endif
}

void bk_now_playing_set(const uint8_t *title, size_t title_len,
                        const uint8_t *artist, size_t artist_len,
                        const uint8_t *album, size_t album_len,
                        const uint8_t *artwork_path, size_t artwork_len,
                        double duration_s, double elapsed_s,
                        float rate, uint32_t is_playing) {
    @autoreleasepool {
        uint64_t call;
        BK_AUDIO_LOCK { call = ++g_nowPlayingCalls; }
        if (!bk_lazy_media_player_handle()) return;
        Class centerCls = NSClassFromString(@"MPNowPlayingInfoCenter");
        if (!centerCls) return;
        id<BKMPNowPlayingCenterProto> center = [(Class<BKMPNowPlayingCenterProto>)centerCls defaultCenter];
        if (!center) return;

        NSMutableDictionary<NSString *, id> *info = [NSMutableDictionary dictionary];
        NSString *t = bk_audio_nsstring(title, title_len);
        NSString *ar = bk_audio_nsstring(artist, artist_len);
        NSString *al = bk_audio_nsstring(album, album_len);
        NSString *kTitle = bk_mp_const_str("MPMediaItemPropertyTitle");
        NSString *kArtist = bk_mp_const_str("MPMediaItemPropertyArtist");
        NSString *kAlbum = bk_mp_const_str("MPMediaItemPropertyAlbumTitle");
        NSString *kDur = bk_mp_const_str("MPMediaItemPropertyPlaybackDuration");
        NSString *kElapsed = bk_mp_const_str("MPNowPlayingInfoPropertyElapsedPlaybackTime");
        NSString *kRate = bk_mp_const_str("MPNowPlayingInfoPropertyPlaybackRate");
        NSString *kDefRate = bk_mp_const_str("MPNowPlayingInfoPropertyDefaultPlaybackRate");
        NSString *kArtwork = bk_mp_const_str("MPMediaItemPropertyArtwork");

        if (t.length > 0 && kTitle) info[kTitle] = t;
        if (ar.length > 0 && kArtist) info[kArtist] = ar;
        if (al.length > 0 && kAlbum) info[kAlbum] = al;
        if (duration_s > 0.0 && kDur) info[kDur] = @(duration_s);
        if (kElapsed) info[kElapsed] = @(fmax(0.0, elapsed_s));
        if (kRate) info[kRate] = @(is_playing ? (double)fmaxf(0.0f, rate) : 0.0);
        if (kDefRate) info[kDefRate] = @1.0;

        NSString *artPath = bk_audio_nsstring(artwork_path, artwork_len);
        id artwork = nil;
        if (artPath.length > 0) {
            BK_AUDIO_LOCK { if ([artPath isEqualToString:g_cachedArtworkPath]) artwork = g_cachedArtwork; }
            if (!artwork) artwork = bk_load_artwork(artPath);
            if (artwork && kArtwork) info[kArtwork] = artwork;
        }

        BK_AUDIO_LOCK {
            if (call < g_nowPlayingPublished) return;
            g_nowPlayingPublished = call;
            g_cachedArtworkPath = artwork ? artPath : nil;
            g_cachedArtwork = artwork;
            center.nowPlayingInfo = info;
            g_publishedCenter = center;
            center.playbackState = is_playing ? BK_MP_PLAYBACK_PLAYING : BK_MP_PLAYBACK_PAUSED;
        }
    }
}

void bk_now_playing_clear(void) {
    @autoreleasepool { BK_AUDIO_LOCK {
        g_nowPlayingPublished = ++g_nowPlayingCalls; // also ends a call that is still loading its picture
        if (!g_publishedCenter) return;
        g_cachedArtworkPath = nil;
        g_cachedArtwork = nil;
        g_publishedCenter.nowPlayingInfo = nil;
        g_publishedCenter.playbackState = BK_MP_PLAYBACK_STOPPED;
        g_publishedCenter = nil;
    } }
}

// Any thread can change the command owner or accept a command. Only main touches the center and host ring.
typedef struct {
    uint64_t ownerHandle;
    uint32_t mask;
    uint64_t epoch;
} BKRemoteState;

static BKRemoteState g_remote;
static NSUInteger g_remotePending;
static id<BKMPRemoteCommandCenterProto> g_remoteCenter;

static void bk_remote_install(id<BKMPRemoteCommandProto> command, uint32_t bit, uint32_t event) {
    [command addTargetWithHandler:^NSInteger(id ev) {
        float value = event == BK_MEDIA_EV_SEEK ? (float)[(id<BKMPRemoteCommandEventProto>)ev positionTime] : 0.0f;
        BKRemoteState state;
        BK_AUDIO_LOCK {
            state = g_remote;
            if (!state.ownerHandle || !(state.mask & bit)) return BK_MP_CMD_STATUS_FAILED;
            // Submit under the same lock that accepts commands. Main can deliver inline only
            // when it won't overtake an earlier callback already queued by a worker.
            if (!NSThread.isMainThread || g_remotePending) {
                g_remotePending++;
                dispatch_async(dispatch_get_main_queue(), ^{
                    BK_AUDIO_LOCK {
                        g_remotePending--;
                        if (g_remote.epoch != state.epoch || g_remote.ownerHandle != state.ownerHandle ||
                            !(g_remote.mask & bit)) return;
                    }
                    bk_host_push_media_event(state.ownerHandle, event, value);
                });
                return BK_MP_CMD_STATUS_SUCCESS;
            }
        }
        bk_host_push_media_event(state.ownerHandle, event, value);
        return BK_MP_CMD_STATUS_SUCCESS;
    }];
}

static void bk_remote_update_center(void) {
    // A newer registration may already have run while this update waited for main.
    uint32_t mask;
    BK_AUDIO_LOCK {
        mask = g_remote.mask;
    }
    @autoreleasepool {
        id<BKMPRemoteCommandCenterProto> rcc = g_remoteCenter;
        if (!rcc) {
            if (!mask || !bk_lazy_media_player_handle()) return;
            Class rccCls = NSClassFromString(@"MPRemoteCommandCenter");
            rcc = [(Class<BKMPRemoteCommandCenterProto>)rccCls sharedCommandCenter];
            if (!rcc) return;
            g_remoteCenter = rcc;
            bk_remote_install(rcc.playCommand, BK_MEDIA_CMD_PLAY, BK_MEDIA_EV_PLAY);
            bk_remote_install(rcc.pauseCommand, BK_MEDIA_CMD_PAUSE, BK_MEDIA_EV_PAUSE);
            bk_remote_install(rcc.togglePlayPauseCommand, BK_MEDIA_CMD_TOGGLE, BK_MEDIA_EV_TOGGLE_PLAY_PAUSE);
            bk_remote_install(rcc.nextTrackCommand, BK_MEDIA_CMD_NEXT, BK_MEDIA_EV_NEXT);
            bk_remote_install(rcc.previousTrackCommand, BK_MEDIA_CMD_PREV, BK_MEDIA_EV_PREV);
            bk_remote_install(rcc.changePlaybackPositionCommand, BK_MEDIA_CMD_SEEK, BK_MEDIA_EV_SEEK);
        }
        rcc.playCommand.enabled = (mask & BK_MEDIA_CMD_PLAY) != 0u;
        rcc.pauseCommand.enabled = (mask & BK_MEDIA_CMD_PAUSE) != 0u;
        rcc.togglePlayPauseCommand.enabled = (mask & BK_MEDIA_CMD_TOGGLE) != 0u;
        rcc.nextTrackCommand.enabled = (mask & BK_MEDIA_CMD_NEXT) != 0u;
        rcc.previousTrackCommand.enabled = (mask & BK_MEDIA_CMD_PREV) != 0u;
        rcc.changePlaybackPositionCommand.enabled = (mask & BK_MEDIA_CMD_SEEK) != 0u;
    }
}

void bk_media_commands_enable(uint64_t handle, uint32_t mask) {
    mask &= BK_MEDIA_CMD_ALL;
    BK_AUDIO_LOCK {
        if (!handle || (!mask && g_remote.ownerHandle != handle)) return;
        if (g_remote.ownerHandle == handle && g_remote.mask == mask) return;
        g_remote = (BKRemoteState){mask ? handle : 0, mask, g_remote.epoch + 1};
    }
    if (NSThread.isMainThread) bk_remote_update_center();
    else dispatch_async(dispatch_get_main_queue(), ^{ bk_remote_update_center(); });
}

// Main thread, after detaching the canvas and before the host releases the slot.
void bk_audio_window_destroyed(uint64_t handle) {
    if (!handle) return;
    bk_media_commands_enable(handle, 0u);
    BK_AUDIO_LOCK { if (!g_audioSlots.count) return; }
    uint64_t replacement = bk_default_window_handle();
#if !TARGET_OS_IPHONE
    if (replacement == handle) replacement = bk_audio_sibling_window(handle);
#else
    if (replacement == handle) replacement = 0;
#endif
    BK_AUDIO_LOCK {
        for (BKAudioPlayerSlot *slot in g_audioSlots.allValues) {
            if (slot.ownerHandle != handle) continue;
            slot.ownerHandle = replacement;
            slot.playback.ownerHandle = replacement;
            // Only a new Play may rebind a player that lost its last window.
            slot.ownerDetached = !replacement;
            slot.playback.ownerDetached = slot.ownerDetached;
        }
    }
}
