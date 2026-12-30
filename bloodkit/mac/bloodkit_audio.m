// BloodKit Shared Native Audio, Lock Screen / Control Center Now Playing & Hardware Media Keys
// Compiled on both macOS (AppKit) and iOS / iPadOS (UIKit) with zero duplication.

#import <TargetConditionals.h>
#import <Foundation/Foundation.h>
#import <AVFAudio/AVFAudio.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#else
#import <AppKit/AppKit.h>
#endif

#include "bloodkit_internal.h"
#include <dlfcn.h>
#include <math.h>
#include <string.h>
#include <sys/stat.h>

// Implemented by bloodkit_appkit.m (macOS) and bloodkit_uikit.m (iOS)
extern uint64_t bk_default_window_handle(void);
#if !TARGET_OS_IPHONE
extern uint64_t bk_audio_sibling_window(uint64_t handle);
#endif
extern void bk_app_wake_window(uint64_t handle);

#define BK_MAX_AUDIO_PLAYERS 64

// A new delegate invalidates pending callbacks on every Play and Seek.
@interface BKAudioPlayback : NSObject <AVAudioPlayerDelegate>
@property (nonatomic) uint64_t ownerHandle;
@property (nonatomic) BOOL ownerDetached;
@property (nonatomic) BOOL finished;
@property (nonatomic) BOOL failed;
@end

// Any thread may call `bk_audio_*`, `bk_now_playing_*` and `bk_media_commands_enable*`. This one lock guards all state of this
// file: the players and their slots, the audio session's mode and flags, the published song and its picture, and the command owner.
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
@property (nonatomic) BOOL starting;  // main asked for a Play that waits for the audio session. The app sees it as playing.
#if !TARGET_OS_IPHONE
@property (nonatomic) BOOL silentPlaying; // headless Mac fallback when no visible window is open and CoreAudio output is unavailable
@property (nonatomic) double silentBase;
@property (nonatomic) double silentAnchor;
@property (nonatomic) double silentRate;
#endif
@end

#if !TARGET_OS_IPHONE
static _Atomic(BOOL) g_audioSawVisibleWindow;

static BOOL bk_audio_has_visible_window(void) {
    if (NSThread.isMainThread && NSApp) {
        for (NSWindow *w in NSApp.windows) {
            if (w.isVisible) {
                g_audioSawVisibleWindow = YES;
                return YES;
            }
        }
        return g_audioSawVisibleWindow;
    }
    return g_audioSawVisibleWindow;
}

static double bk_audio_silent_elapsed(BKAudioPlayerSlot *slot, BOOL *outFinished) {
    double dur = slot.player ? slot.player.duration : 0.0;
    double dt = fmax(0.0, CACurrentMediaTime() - slot.silentAnchor);
    double rate = (slot.silentRate > 0.0) ? slot.silentRate : 1.0;
    double pos = slot.silentBase + dt * rate;
    if (dur > 0.0 && pos >= dur) {
        if (slot.player && slot.player.numberOfLoops < 0) {
            pos = fmod(pos, dur);
        } else {
            pos = dur;
            if (outFinished) *outFinished = YES;
        }
    }
    return pos;
}
#endif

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
// Changes of the session run one after the other on this queue, in the order they were asked for, and never inside BK_AUDIO_LOCK.
static dispatch_queue_t bk_ios_session_queue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("bloodkit.audio-session", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

#define BK_IOS_SESSION_NONE UINT32_MAX
static uint32_t g_iosSessionMode = BK_AUDIO_SESSION_INACTIVE; // what iOS granted the app, or INACTIVE if only players use it
static uint32_t g_iosSessionAsked = BK_AUDIO_SESSION_INACTIVE; // what the app is asking iOS for right now
static uint32_t g_iosSessionCategory = BK_IOS_SESSION_NONE;   // the mode whose category the session has
static BOOL g_iosSessionUsed = NO;     // activated, and not given back since. Also one that nobody wants but iOS wouldn't end
static uint32_t g_iosSessionResets;    // restarts of the media services, for a change that is still running
static uint32_t g_iosSessionEnds;      // requests for INACTIVE, for an activation that is still waiting or running

static void bk_audio_session_event(uint32_t command, float value) {
    // A window can have several players. Snapshot owners before pushing events, which may run app code.
    NSMutableSet<NSNumber *> *owners = [NSMutableSet set];
    uint64_t window = bk_default_window_handle();
    BK_AUDIO_LOCK {
        // Players only hear of an end that lets them resume, and never of a lost session: it closes them.
        BOOL toPlayers = command != BK_MEDIA_EV_SESSION_LOST && (command != BK_MEDIA_EV_INTERRUPTION_ENDED || value > 0.5f);
        BOOL toApp = g_iosSessionMode != BK_AUDIO_SESSION_INACTIVE || g_iosSessionAsked != BK_AUDIO_SESSION_INACTIVE;
        if (toApp && window) [owners addObject:@(window)];
        for (BKAudioPlayerSlot *slot in toPlayers ? g_audioSlots.allValues : @[]) {
            if (!slot.ownerHandle && !slot.ownerDetached) {
                slot.ownerHandle = window;
                slot.playback.ownerHandle = window;
            }
            if (slot.ownerHandle) [owners addObject:@(slot.ownerHandle)];
        }
    }
    for (NSNumber *owner in owners) bk_host_push_media_event(owner.unsignedLongLongValue, command, value);
}

// Main may be waiting for the session queue while the system posts this from inside setActive, so the poster never waits for main.
static void bk_ios_session_news(uint32_t command, float value) {
    dispatch_async(dispatch_get_main_queue(), ^{ bk_audio_session_event(command, value); });
}

static void bk_ios_observe_audio_session(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:nil
                        usingBlock:^(NSNotification *note) {
            NSNumber *type = note.userInfo[AVAudioSessionInterruptionTypeKey];
            NSNumber *options = note.userInfo[AVAudioSessionInterruptionOptionKey];
            if (type.unsignedIntegerValue == AVAudioSessionInterruptionTypeBegan) {
                bk_ios_session_news(BK_MEDIA_EV_INTERRUPTION_BEGAN, 0.0f);
            } else if (type.unsignedIntegerValue == AVAudioSessionInterruptionTypeEnded) {
                BOOL resume = (options.unsignedIntegerValue & AVAudioSessionInterruptionOptionShouldResume) != 0;
                bk_ios_session_news(BK_MEDIA_EV_INTERRUPTION_ENDED, resume ? 1.0f : 0.0f);
            }
        }];
        [center addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:nil
                        usingBlock:^(NSNotification *note) {
            NSNumber *reason = note.userInfo[AVAudioSessionRouteChangeReasonKey];
            if (reason.unsignedIntegerValue == AVAudioSessionRouteChangeReasonOldDeviceUnavailable) {
                bk_ios_session_news(BK_MEDIA_EV_ROUTE_UNPLUGGED, 0.0f);
            }
        }];
        [center addObserverForName:AVAudioSessionMediaServicesWereResetNotification object:nil queue:nil
                        usingBlock:^(NSNotification *note) {
            (void)note;
            BOOL hadPlayers;
            BK_AUDIO_LOCK {
                // At once: a change that is running must not count as done.
                g_iosSessionCategory = BK_IOS_SESSION_NONE;
                g_iosSessionUsed = NO;
                g_iosSessionResets++;
                hadPlayers = g_audioSlots.count > 0;
                for (NSNumber *key in g_audioSlots.allKeys) bk_audio_close(key.unsignedIntValue);
            }
            if (hadPlayers) dispatch_async(dispatch_get_main_queue(), ^{ bk_app_wake(); });
            bk_ios_session_news(BK_MEDIA_EV_SESSION_LOST, 0.0f);
        }];
    });
}

static BOOL bk_ios_set_category(AVAudioSession *session, uint32_t mode) {
    // The default of an app that only uses players
    if (mode == BK_AUDIO_SESSION_INACTIVE) return [session setCategory:AVAudioSessionCategoryPlayback error:NULL];
    BOOL ambient = mode == BK_AUDIO_SESSION_AMBIENT;
    return [session setCategory:ambient ? AVAudioSessionCategoryAmbient : AVAudioSessionCategoryPlayback
                           mode:mode == BK_AUDIO_SESSION_SPOKEN_AUDIO ? AVAudioSessionModeSpokenAudio : AVAudioSessionModeDefault
             routeSharingPolicy:ambient ? AVAudioSessionRouteSharingPolicyDefault : AVAudioSessionRouteSharingPolicyLongFormAudio
                        options:0
                          error:NULL];
}

static BOOL bk_ios_deactivate(void) {
    return [AVAudioSession.sharedInstance setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:NULL];
}

// Both activation and prepareToPlay can interrupt other apps. Wait for an explicit Play.
// `asked` is the app's new mode, or BK_IOS_SESSION_NONE for a player, which takes the mode that is there. `ends` is
// g_iosSessionEnds from when the caller began: a later INACTIVE wins, however long this has waited or takes. So does a restart of
// the media services. What iOS still activated then is given back here, before the next change has its turn.
static BOOL bk_ios_activate_in_turn(uint32_t asked, uint32_t ends) {
    BOOL granted;
    AVAudioSession *session = AVAudioSession.sharedInstance;
    BOOL chosen = asked != BK_IOS_SESSION_NONE, ready;
    uint32_t mode, resets;
    BK_AUDIO_LOCK {
        if (ends != g_iosSessionEnds) return NO;
        mode = chosen ? asked : g_iosSessionMode;
        if (chosen) g_iosSessionAsked = mode;
        resets = g_iosSessionResets;
        ready = g_iosSessionCategory == mode;
    }
    if (!ready) ready = bk_ios_set_category(session, mode);
    BK_AUDIO_LOCK {
        // A reset since then has dropped the category again.
        if (resets != g_iosSessionResets) ready = NO;
        if (ready) g_iosSessionCategory = mode;
        if (ends != g_iosSessionEnds) ready = NO;
    }
    BOOL active = ready && [session setActive:YES error:NULL];
    BK_AUDIO_LOCK {
        granted = active && resets == g_iosSessionResets && ends == g_iosSessionEnds;
        if (granted) {
            g_iosSessionUsed = YES;
            g_iosSessionMode = mode;
        }
        if (granted || !active) {
            if (chosen) g_iosSessionAsked = BK_AUDIO_SESSION_INACTIVE;
            return granted;
        }
    }
    BOOL unwound = bk_ios_deactivate();
    BK_AUDIO_LOCK {
        if (chosen) g_iosSessionAsked = BK_AUDIO_SESSION_INACTIVE;
        g_iosSessionUsed = !unwound; // if it is still live, the next INACTIVE asks again
        if (!unwound) g_iosSessionMode = mode;
    }
    return granted;
}

static BOOL bk_ios_end_in_turn(void) {
    BOOL ended;
    uint32_t resets;
    BK_AUDIO_LOCK {
        ended = !g_iosSessionUsed; // then other apps have nothing to come back from
        resets = g_iosSessionResets;
    }
    if (!ended) ended = bk_ios_deactivate();
    BK_AUDIO_LOCK {
        ended = ended || resets != g_iosSessionResets; // a restart of the media services has ended it too
        if (!ended) return NO; // still ours, so the next INACTIVE asks again
        g_iosSessionUsed = NO;
        g_iosSessionMode = BK_AUDIO_SESSION_INACTIVE;
    }
    return ended;
}

static BOOL bk_ios_activate_audio_session(uint32_t asked, uint32_t ends) {
    __block BOOL granted;
    dispatch_sync(bk_ios_session_queue(), ^{ granted = bk_ios_activate_in_turn(asked, ends); });
    return granted;
}

static BOOL bk_ios_end_audio_session(void) {
    BK_AUDIO_LOCK { g_iosSessionEnds++; }
    __block BOOL ended;
    dispatch_sync(bk_ios_session_queue(), ^{ ended = bk_ios_end_in_turn(); });
    return ended;
}
#endif

uint32_t bk_audio_session_set(uint32_t mode) {
    if (mode > BK_AUDIO_SESSION_AMBIENT) return 0u;
#if TARGET_OS_IPHONE
    @autoreleasepool {
        if (mode == BK_AUDIO_SESSION_INACTIVE) return bk_ios_end_audio_session() ? 1u : 0u;
        uint32_t ends;
        BK_AUDIO_LOCK { ends = g_iosSessionEnds; }
        bk_ios_observe_audio_session();
        return bk_ios_activate_audio_session(mode, ends) ? 1u : 0u;
    }
#else
    return 1u;
#endif
}

// The change takes its turn behind those that were asked for before, and the caller doesn't wait: iOS can take long to answer.
void bk_audio_session_request(uint64_t handle, uint32_t mode) {
    if (mode > BK_AUDIO_SESSION_AMBIENT) {
        bk_host_push_media_event(handle, BK_MEDIA_EV_SESSION_LOST, 0.0f);
        return;
    }
#if TARGET_OS_IPHONE
    @autoreleasepool {
        if (mode == BK_AUDIO_SESSION_INACTIVE) {
            BK_AUDIO_LOCK { g_iosSessionEnds++; }
            dispatch_async(bk_ios_session_queue(), ^{ @autoreleasepool { (void)bk_ios_end_in_turn(); } });
            return;
        }
        uint32_t ends;
        BK_AUDIO_LOCK { ends = g_iosSessionEnds; }
        bk_ios_observe_audio_session();
        dispatch_async(bk_ios_session_queue(), ^{ @autoreleasepool {
            if (bk_ios_activate_in_turn(mode, ends)) return;
            // An app that gave the session up meanwhile has lost nothing.
            BK_AUDIO_LOCK { if (ends != g_iosSessionEnds) return; }
            dispatch_async(dispatch_get_main_queue(), ^{ bk_host_push_media_event(handle, BK_MEDIA_EV_SESSION_LOST, 0.0f); });
        } });
    }
#endif
}

uint32_t bk_audio_open_file(const uint8_t *path, size_t path_len) {
    if (!path || path_len == 0) return 0u;
    @autoreleasepool {
        BK_AUDIO_LOCK { if (g_audioSlots.count >= BK_MAX_AUDIO_PLAYERS) return 0u; }

        NSString *pStr = bk_utf8(path, path_len);
        if (pStr.length == 0) return 0u;
        NSURL *url = [NSURL fileURLWithPath:pStr];
        NSError *err = nil;
        AVAudioPlayer *ap = [[AVAudioPlayer alloc] initWithContentsOfURL:url error:&err];
        if (!ap || err) return 0u;
        ap.enableRate = YES;
#if TARGET_OS_IPHONE
        bk_ios_observe_audio_session();
#else
        if (bk_audio_has_visible_window()) [ap prepareToPlay];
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

// The end of a Play, once the audio session is `ready` or refused. `halts` and `ends` are from when it began.
static void bk_audio_start(BKAudioPlayerSlot *slot, uint32_t halts, uint32_t ends, BOOL ready) {
    AVAudioPlayer *player;
    BKAudioPlayback *failed = nil;
    BK_AUDIO_LOCK {
        // Another thread may have closed, paused or stopped it meanwhile. Then it stays silent.
        player = slot.player;
        if (!player || slot.halts != halts) return;
        slot.starting = NO;
#if TARGET_OS_IPHONE
        if (ends != g_iosSessionEnds) return; // `play` would activate a session that was given up meanwhile
        if (!ready || ![player play]) failed = slot.playback;
#else
        (void)ends;
        slot.silentPlaying = NO;
        if (!ready) {
            failed = slot.playback;
        } else if (!bk_audio_has_visible_window()) {
            // Windowless tests (blood test / CI) never touch CoreAudio output or hang on virtual/unavailable audio devices.
            slot.silentPlaying = YES;
            slot.silentBase = player.currentTime;
            slot.silentAnchor = CACurrentMediaTime();
            slot.silentRate = (player.rate > 0.0f) ? (double)player.rate : 1.0;
        } else if (![player play]) {
            failed = slot.playback;
        }
#endif
    }
    [failed audioPlayerDidFinishPlaying:player successfully:NO];
}

void bk_audio_play(uint32_t player_id) {
    @autoreleasepool {
        BOOL onMain = NSThread.isMainThread;
        uint64_t window = onMain ? bk_default_window_handle() : 0u;
        BKAudioPlayerSlot *slot;
        uint32_t halts;
#if TARGET_OS_IPHONE
        uint32_t ends;
#endif
        BK_AUDIO_LOCK {
            slot = g_audioSlots[@(player_id)];
            if (!slot || !slot.player) return;
            if (!slot.ownerHandle && onMain) {
                slot.ownerHandle = window;
                slot.ownerDetached = NO;
            }
            [slot resetDelegate];
            halts = slot.halts;
#if TARGET_OS_IPHONE
            slot.starting = onMain;
            ends = g_iosSessionEnds;
#endif
        }
#if TARGET_OS_IPHONE
        if (onMain) {
            // iOS can take long to activate the session. Main goes on, and the player starts when its turn comes.
            dispatch_async(bk_ios_session_queue(), ^{ @autoreleasepool {
                bk_audio_start(slot, halts, ends, bk_ios_activate_in_turn(BK_IOS_SESSION_NONE, ends));
            } });
            return;
        }
        bk_audio_start(slot, halts, ends, bk_ios_activate_audio_session(BK_IOS_SESSION_NONE, ends));
#else
        bk_audio_start(slot, halts, 0u, YES);
#endif
    }
}

void bk_audio_pause(uint32_t player_id) {
    @autoreleasepool { BK_AUDIO_LOCK {
        BKAudioPlayerSlot *slot = g_audioSlots[@(player_id)];
        if (!slot || !slot.player) return;
        slot.halts++;
        slot.starting = NO;
#if !TARGET_OS_IPHONE
        if (slot.silentPlaying) {
            double pos = bk_audio_silent_elapsed(slot, NULL);
            slot.silentPlaying = NO;
            slot.player.currentTime = pos;
            return;
        }
        if (!bk_audio_has_visible_window()) return;
#endif
        [slot.player pause];
    } }
}

void bk_audio_stop(uint32_t player_id) {
    @autoreleasepool { BK_AUDIO_LOCK {
        BKAudioPlayerSlot *slot = g_audioSlots[@(player_id)];
        if (!slot || !slot.player) return;
        slot.halts++;
        slot.starting = NO;
#if !TARGET_OS_IPHONE
        slot.silentPlaying = NO;
        slot.player.delegate = nil;
        if (!slot.playback.failed) slot.playback = nil;
        if (bk_audio_has_visible_window()) [slot.player stop];
        slot.player.currentTime = 0.0;
        return;
#endif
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
#if !TARGET_OS_IPHONE
        slot.silentPlaying = NO;
#endif
        if (slot.player) {
            slot.player.delegate = nil;
#if !TARGET_OS_IPHONE
            if (bk_audio_has_visible_window()) [slot.player stop];
#else
            [slot.player stop];
#endif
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
#if !TARGET_OS_IPHONE
        if (slot.silentPlaying) {
            slot.silentBase = clamped;
            slot.silentAnchor = CACurrentMediaTime();
        }
#endif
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
        float clamped = fmaxf(0.5f, fminf(2.0f, rate));
#if !TARGET_OS_IPHONE
        if (slot.silentPlaying) {
            slot.silentBase = bk_audio_silent_elapsed(slot, NULL);
            slot.silentAnchor = CACurrentMediaTime();
            slot.silentRate = (double)clamped;
        }
#endif
        slot.player.enableRate = YES;
        slot.player.rate = clamped;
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
#if !TARGET_OS_IPHONE
        if (slot.silentPlaying) {
            BOOL done = NO;
            double pos = bk_audio_silent_elapsed(slot, &done);
            if (out_elapsed) *out_elapsed = pos;
            if (out_duration) *out_duration = slot.player.duration;
            if (done) {
                slot.silentPlaying = NO;
                slot.player.currentTime = pos;
                slot.playback.finished = YES;
                return BK_AUDIO_STATUS_VALID | BK_AUDIO_STATUS_FINISHED;
            }
            return BK_AUDIO_STATUS_VALID | BK_AUDIO_STATUS_PLAYING;
        }
#endif
        if (out_elapsed) *out_elapsed = slot.player.currentTime;
        if (out_duration) *out_duration = slot.player.duration;
        uint32_t flags = BK_AUDIO_STATUS_VALID;
        if (slot.player.isPlaying || slot.starting) flags |= BK_AUDIO_STATUS_PLAYING;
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
@property (nonatomic, readonly) NSTimeInterval positionTime; // MPChangePlaybackPositionCommandEvent
@property (nonatomic, readonly) NSTimeInterval interval;     // MPSkipIntervalCommandEvent
@end

@protocol BKMPRemoteCommandProto <NSObject>
@property (nonatomic, assign, getter=isEnabled) BOOL enabled;
- (id)addTargetWithHandler:(NSInteger (^)(id event))handler;
@end

@protocol BKMPSkipIntervalCommandProto <BKMPRemoteCommandProto>
@property (nonatomic, copy) NSArray<NSNumber *> *preferredIntervals;
@end

@protocol BKMPRemoteCommandCenterProto <NSObject>
+ (id<BKMPRemoteCommandCenterProto>)sharedCommandCenter;
@property (nonatomic, readonly) id<BKMPRemoteCommandProto> playCommand;
@property (nonatomic, readonly) id<BKMPRemoteCommandProto> pauseCommand;
@property (nonatomic, readonly) id<BKMPRemoteCommandProto> togglePlayPauseCommand;
@property (nonatomic, readonly) id<BKMPRemoteCommandProto> nextTrackCommand;
@property (nonatomic, readonly) id<BKMPRemoteCommandProto> previousTrackCommand;
@property (nonatomic, readonly) id<BKMPRemoteCommandProto> changePlaybackPositionCommand;
@property (nonatomic, readonly) id<BKMPSkipIntervalCommandProto> skipForwardCommand;
@property (nonatomic, readonly) id<BKMPSkipIntervalCommandProto> skipBackwardCommand;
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
// What the center shows, when it was published, and the picture that belongs to it. A picture that comes later joins it only
// while `g_artworkGeneration` is still the one it was asked for in.
static NSDictionary<NSString *, id> *g_publishedInfo;
static NSTimeInterval g_publishedAt;
static NSString *g_artworkPath;
static id g_artwork;
static uint64_t g_artworkGeneration; // counts every change of the picture and every clear
static BOOL g_artworkLoading; // the picture of this generation is on its way
static BOOL g_artworkRefused; // its address gave no picture, and is not asked again until the picture changes
static uint64_t g_nowPlayingCalls, g_nowPlayingPublished; // a call on another thread must not undo a later one

#define BK_ARTWORK_MAX_BYTES (20u * 1024u * 1024u) // as for every other picture from the web
#define BK_ARTWORK_MAX_PIXELS 1024 // the lock screen needs no more, and the picture stays in memory while the song plays

// Everything below that loads or decodes a picture runs here, one at a time and never on main.
static dispatch_queue_t bk_artwork_queue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("bloodkit.artwork",
                                      dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    });
    return queue;
}

static BOOL bk_artwork_current(uint64_t generation) {
    BK_AUDIO_LOCK { return generation == g_artworkGeneration; }
}

// Takes `source`. A picture that can't be made small is refused, not kept at full size.
static id bk_make_artwork(CGImageSourceRef source) {
    Class artCls = NSClassFromString(@"MPMediaItemArtwork");
    if (!source) return nil;
    CGImageRef small = NULL;
    if (artCls && CGImageSourceGetStatus(source) == kCGImageStatusComplete) {
        small = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)@{
            (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (__bridge id)kCGImageSourceShouldCacheImmediately: @YES,
            (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @(BK_ARTWORK_MAX_PIXELS),
        });
    }
    CFRelease(source);
    if (!small) return nil;
    CGSize size = CGSizeMake(CGImageGetWidth(small), CGImageGetHeight(small));
    id artwork = nil;
    if (size.width >= 1.0 && size.height >= 1.0 && fmax(size.width, size.height) <= BK_ARTWORK_MAX_PIXELS) {
#if TARGET_OS_IPHONE
        UIImage *img = [UIImage imageWithCGImage:small];
        artwork = [(id<BKMPArtworkProto>)[artCls alloc] initWithBoundsSize:size requestHandler:^UIImage *(CGSize s) {
#else
        NSImage *img = [[NSImage alloc] initWithCGImage:small size:size];
        artwork = [(id<BKMPArtworkProto>)[artCls alloc] initWithBoundsSize:size requestHandler:^NSImage *(NSSize s) {
#endif
            (void)s;
            return img;
        }];
    }
    CGImageRelease(small);
    return artwork;
}

static void bk_artwork_loaded(uint64_t generation, BOOL remote, id artwork) {
    NSString *key = bk_mp_const_str("MPMediaItemPropertyArtwork");
    NSString *kElapsed = bk_mp_const_str("MPNowPlayingInfoPropertyElapsedPlaybackTime");
    NSString *kRate = bk_mp_const_str("MPNowPlayingInfoPropertyPlaybackRate");
    NSString *kDur = bk_mp_const_str("MPMediaItemPropertyPlaybackDuration");
    BK_AUDIO_LOCK {
        if (generation != g_artworkGeneration) return; // the same path may be loading again for a newer one
        g_artworkLoading = NO;
        if (!g_publishedCenter) return;
        if (!artwork) {
            g_artworkRefused = remote;
            return;
        }
        g_artwork = artwork;
        if (!key) return;
        NSMutableDictionary<NSString *, id> *info = [g_publishedInfo mutableCopy];
        info[key] = artwork;
        // The center counts on from the moment it is told, so tell it where the song is by now.
        NSTimeInterval now = CACurrentMediaTime();
        if (kElapsed && kRate) {
            double elapsed = [info[kElapsed] doubleValue] + (now - g_publishedAt) * [info[kRate] doubleValue];
            double duration = kDur ? [info[kDur] doubleValue] : 0.0;
            info[kElapsed] = @(duration > 0.0 ? fmin(elapsed, duration) : elapsed);
        }
        g_publishedInfo = info;
        g_publishedAt = now;
        g_publishedCenter.nowPlayingInfo = info;
    }
}

static BOOL bk_is_web_url(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    return url.host.length && ([scheme isEqual:@"http"] || [scheme isEqual:@"https"]);
}

// Loads pictures from the web. Used only on bk_artwork_queue, which is also where the session calls back.
@interface BKArtworkFetcher : NSObject <NSURLSessionDataDelegate>
@end

@implementation BKArtworkFetcher {
    NSURLSession *_session;
    // One request at a time. A newer one cancels it and waits for its end.
    NSURLSessionDataTask *_task;
    uint64_t _generation;
    NSMutableData *_body; // nil once the answer is refused
    NSURL *_nextURL;
    uint64_t _nextGeneration;
}

+ (instancetype)shared {
    static BKArtworkFetcher *fetcher;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ fetcher = [BKArtworkFetcher new]; });
    return fetcher;
}

- (void)fetch:(NSURL *)url generation:(uint64_t)generation {
    _nextURL = url;
    _nextGeneration = generation;
    if (_task) [_task cancel];
    else [self startNext];
}

- (void)cancelStale {
    if (_task && !bk_artwork_current(_generation)) [_task cancel];
}

- (void)startNext {
    NSURL *url = _nextURL;
    _nextURL = nil;
    if (!url || !bk_artwork_current(_nextGeneration)) return;
    if (!_session) {
        NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.defaultSessionConfiguration;
        cfg.timeoutIntervalForRequest = 15.0;
        cfg.timeoutIntervalForResource = 30.0;
        NSOperationQueue *queue = [NSOperationQueue new];
        queue.maxConcurrentOperationCount = 1;
        queue.underlyingQueue = bk_artwork_queue();
        _session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:queue];
    }
    _generation = _nextGeneration;
    _body = [NSMutableData data];
    _task = [_session dataTaskWithURL:url];
    [_task resume];
}

- (void)refuse {
    _body = nil;
    [_task cancel];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completionHandler {
    (void)session; (void)task; (void)response;
    // An answer from the web must not name a file of this device.
    if (bk_is_web_url(request.URL)) { completionHandler(request); return; }
    completionHandler(nil);
    [self refuse];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    (void)session; (void)task;
    NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
    BOOL ok = _body && bk_is_web_url(response.URL) && status >= 200 && status < 300 &&
        response.expectedContentLength <= (long long)BK_ARTWORK_MAX_BYTES;
    if (!ok) _body = nil;
    completionHandler(ok ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    (void)session; (void)task;
    // The length may be missing or wrong, so count what really comes.
    if (data.length > BK_ARTWORK_MAX_BYTES - _body.length) { [self refuse]; return; }
    [_body appendData:data];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    (void)session; (void)task;
    NSData *body = error ? nil : _body;
    uint64_t generation = _generation;
    _task = nil;
    _body = nil;
    [self startNext];
    if (!bk_artwork_current(generation)) return;
    CGImageSourceRef source = body.length ? CGImageSourceCreateWithData((__bridge CFDataRef)body, NULL) : NULL;
    bk_artwork_loaded(generation, YES, bk_make_artwork(source));
}
@end

static void bk_load_artwork(NSString *path, uint64_t generation) {
    NSString *lower = path.lowercaseString;
    BOOL remote = [lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"];
    dispatch_async(bk_artwork_queue(), ^{
        @autoreleasepool {
            if (!bk_artwork_current(generation)) return;
            if (remote) {
                NSURL *url = [NSURL URLWithString:path];
                if (bk_is_web_url(url)) [BKArtworkFetcher.shared fetch:url generation:generation];
                else bk_artwork_loaded(generation, YES, nil);
                return;
            }
            // Reading anything but an ordinary file, such as a pipe, could wait forever.
            struct stat st;
            CGImageSourceRef source = NULL;
            if (!stat(path.fileSystemRepresentation, &st) && S_ISREG(st.st_mode))
                source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
            bk_artwork_loaded(generation, NO, bk_make_artwork(source));
        }
    });
}

// Inside BK_AUDIO_LOCK. Whatever was on its way has nothing to join any more.
static void bk_artwork_change(NSString *path) {
    BOOL wasLoading = g_artworkLoading;
    g_artworkGeneration++;
    g_artworkPath = path;
    g_artwork = nil;
    g_artworkLoading = g_artworkRefused = NO;
    if (wasLoading) dispatch_async(bk_artwork_queue(), ^{ [BKArtworkFetcher.shared cancelStale]; });
}

void bk_now_playing_set(const uint8_t *title, size_t title_len,
                        const uint8_t *artist, size_t artist_len,
                        const uint8_t *album, size_t album_len,
                        const uint8_t *artwork, size_t artwork_len,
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
        NSString *t = bk_utf8(title, title_len);
        NSString *ar = bk_utf8(artist, artist_len);
        NSString *al = bk_utf8(album, album_len);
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

        NSString *artPath = bk_utf8(artwork, artwork_len);
        BOOL load = NO;
        uint64_t generation;
        BK_AUDIO_LOCK {
            if (call < g_nowPlayingPublished) return;
            g_nowPlayingPublished = call;
            if (![artPath isEqualToString:g_artworkPath]) bk_artwork_change(artPath);
            if (g_artwork && kArtwork) info[kArtwork] = g_artwork;
            g_publishedInfo = info;
            g_publishedAt = CACurrentMediaTime();
            center.nowPlayingInfo = info;
            g_publishedCenter = center;
            center.playbackState = is_playing ? BK_MP_PLAYBACK_PLAYING : BK_MP_PLAYBACK_PAUSED;
            load = artPath.length > 0 && !g_artwork && !g_artworkRefused && !g_artworkLoading;
            if (load) g_artworkLoading = YES;
            generation = g_artworkGeneration;
        }
        if (load) bk_load_artwork(artPath, generation);
    }
}

void bk_now_playing_clear(void) {
    @autoreleasepool { BK_AUDIO_LOCK {
        g_nowPlayingPublished = ++g_nowPlayingCalls;
        if (!g_publishedCenter) return;
        bk_artwork_change(nil);
        g_publishedInfo = nil;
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
    double skipForward, skipBackward; // seconds
} BKRemoteState;

static BKRemoteState g_remote;
static NSUInteger g_remotePending;
static id<BKMPRemoteCommandCenterProto> g_remoteCenter;

static void bk_remote_install(id<BKMPRemoteCommandProto> command, uint32_t bit, uint32_t event) {
    [command addTargetWithHandler:^NSInteger(id ev) {
        float value = 0.0f;
        if (event == BK_MEDIA_EV_SEEK) value = (float)[(id<BKMPRemoteCommandEventProto>)ev positionTime];
        if (event == BK_MEDIA_EV_SKIP_FORWARD || event == BK_MEDIA_EV_SKIP_BACKWARD)
            value = (float)[(id<BKMPRemoteCommandEventProto>)ev interval];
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
    BKRemoteState state;
    BK_AUDIO_LOCK { state = g_remote; }
    uint32_t mask = state.mask;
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
            bk_remote_install(rcc.skipForwardCommand, BK_MEDIA_CMD_SKIP_FORWARD, BK_MEDIA_EV_SKIP_FORWARD);
            bk_remote_install(rcc.skipBackwardCommand, BK_MEDIA_CMD_SKIP_BACKWARD, BK_MEDIA_EV_SKIP_BACKWARD);
        }
        rcc.playCommand.enabled = (mask & BK_MEDIA_CMD_PLAY) != 0u;
        rcc.pauseCommand.enabled = (mask & BK_MEDIA_CMD_PAUSE) != 0u;
        rcc.togglePlayPauseCommand.enabled = (mask & BK_MEDIA_CMD_TOGGLE) != 0u;
        rcc.nextTrackCommand.enabled = (mask & BK_MEDIA_CMD_NEXT) != 0u;
        rcc.previousTrackCommand.enabled = (mask & BK_MEDIA_CMD_PREV) != 0u;
        rcc.changePlaybackPositionCommand.enabled = (mask & BK_MEDIA_CMD_SEEK) != 0u;
        if (state.skipForward > 0.0) rcc.skipForwardCommand.preferredIntervals = @[@(state.skipForward)];
        if (state.skipBackward > 0.0) rcc.skipBackwardCommand.preferredIntervals = @[@(state.skipBackward)];
        rcc.skipForwardCommand.enabled = (mask & BK_MEDIA_CMD_SKIP_FORWARD) != 0u;
        rcc.skipBackwardCommand.enabled = (mask & BK_MEDIA_CMD_SKIP_BACKWARD) != 0u;
    }
}

void bk_media_commands_enable(uint64_t handle, uint32_t mask) {
    bk_media_commands_enable_skip(handle, mask, 0.0, 0.0);
}

void bk_media_commands_enable_skip(uint64_t handle, uint32_t mask, double forward_s, double backward_s) {
    if (!isfinite(forward_s) || forward_s < 0.0) forward_s = 0.0;
    if (!isfinite(backward_s) || backward_s < 0.0) backward_s = 0.0;
    mask &= BK_MEDIA_CMD_ALL;
    if (forward_s > 0.0) mask |= BK_MEDIA_CMD_SKIP_FORWARD;
    if (backward_s > 0.0) mask |= BK_MEDIA_CMD_SKIP_BACKWARD;
    BK_AUDIO_LOCK {
        if (!handle || (!mask && g_remote.ownerHandle != handle)) return;
        if (g_remote.ownerHandle == handle && g_remote.mask == mask &&
            g_remote.skipForward == forward_s && g_remote.skipBackward == backward_s) return;
        g_remote = (BKRemoteState){mask ? handle : 0, mask, g_remote.epoch + 1, forward_s, backward_s};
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
