// BloodKit Native iOS / iPadOS UIKit + Metal 3.1 Host Bridge
// Implements the complete bk_* C ABI (bloodkit_abi.h) natively on UIKit:
// - Edge-to-edge CAMetalLayer (Display P3, 3 drawables, ProMotion 120Hz / Low Power 60Hz CADisplayLink)
// - 0 Hz idle suspension (0.45s), volatile purge (1.2s), and background 1x1 drawable reclamation
// - Behind-canvas native UIGlassEffect (iOS 26+) / UIVisualEffectView pool
// - Multi-touch, pinch, iPadOS hover, deferred hidden UITextField IME + hardware keyboard
// - Safe Area insets, software keyboard frame tracking, status-bar scroll-to-top sentinel
// - Lazy actionable VoiceOver UIAccessibilityElement projection
// - Native haptics, alerts, share sheet, color picker, clipboard, Keychain, UserDefaults, notifications

#import "../mac/bloodkit_event_ring.h"
#import "../mac/bloodkit_secret.h"
#import "../mac/bloodkit_typing.h"
#import "../mac/bloodkit_clipboard.h"
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <Security/Security.h>
#import <UserNotifications/UserNotifications.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <QuartzCore/QuartzCore.h>
#import <os/lock.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#import <CoreHaptics/CoreHaptics.h>
static void bk_ios_tick(float intensity, float sharpness);
#import <math.h>
#import <string.h>
#import <stdlib.h>

// Blood iOS application hooks exported via @export("bk_ios_app_*")
__attribute__((weak)) extern uint64_t bk_ios_app_open(uint64_t win_handle);
__attribute__((weak)) extern uint32_t bk_ios_app_tick(uint64_t app_handle, uint64_t win_handle, double now_s);
__attribute__((weak)) extern void     bk_ios_app_close(uint64_t app_handle);

/// Removes every entry of `dict` whose key is not in `seen`. `onUnseen` runs before each removal; returning NO keeps the
/// entry. Returns whether any entry was unseen.
static BOOL bk_reconcile_dict(NSMutableDictionary *dict, NSSet *seen, BOOL (^onUnseen)(id key, id value)) {
    BOOL any = NO;
    for (id key in [dict.allKeys copy]) {
        if ([seen containsObject:key]) continue;
        any = YES;
        id value = dict[key];
        if (!onUnseen || onUnseen(key, value)) [dict removeObjectForKey:key];
    }
    return any;
}

// ----------------------------------------------------------------------------
// Opt-In iOS Scroll Frame Log & Shareable Post-Scroll HUD (BKScrollLog)
// Zero overhead when off. Never mutates or redraws the HUD during a scroll.
// ----------------------------------------------------------------------------

enum { BK_SCROLL_LOG_CAP = 1024u };

@interface BKScrollLogHUDView : UIView
@property (nonatomic, strong) UILabel *textLabel;
@property (nonatomic, strong) UIButton *btnCopy;
@property (nonatomic, strong) UIButton *btnShare;
@property (nonatomic, strong) UIButton *btnClose;
@property (nonatomic, copy) NSString *fullReport;
@end

@implementation BKScrollLogHUDView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.86];
    self.layer.cornerRadius = 14.0;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 0.5;
    self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    self.clipsToBounds = YES;
    self.accessibilityIdentifier = @"bk_scroll_log_hud";

    _textLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _textLabel.numberOfLines = 4;
    _textLabel.font = [UIFont monospacedSystemFontOfSize:10.5 weight:UIFontWeightMedium];
    _textLabel.textColor = [UIColor colorWithWhite:0.97 alpha:1.0];
    _textLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_textLabel];

    _btnCopy = [UIButton buttonWithType:UIButtonTypeSystem];
    [_btnCopy setTitle:@"Copy" forState:UIControlStateNormal];
    _btnCopy.titleLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
    [_btnCopy setTitleColor:[UIColor systemCyanColor] forState:UIControlStateNormal];
    [_btnCopy addTarget:self action:@selector(onCopy) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_btnCopy];

    _btnShare = [UIButton buttonWithType:UIButtonTypeSystem];
    [_btnShare setTitle:@"Share" forState:UIControlStateNormal];
    _btnShare.titleLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
    [_btnShare setTitleColor:[UIColor systemCyanColor] forState:UIControlStateNormal];
    [_btnShare addTarget:self action:@selector(onShare) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_btnShare];

    _btnClose = [UIButton buttonWithType:UIButtonTypeSystem];
    [_btnClose setTitle:@"×" forState:UIControlStateNormal];
    _btnClose.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightBold];
    [_btnClose setTitleColor:[UIColor colorWithWhite:0.7 alpha:1.0] forState:UIControlStateNormal];
    [_btnClose addTarget:self action:@selector(onClose) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_btnClose];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat btnColW = 54.0;
    _textLabel.frame = CGRectMake(12.0, 6.0, fmax(40.0, w - btnColW - 22.0), fmax(20.0, h - 12.0));
    CGFloat bx = w - btnColW - 6.0;
    _btnClose.frame = CGRectMake(w - 26.0, 2.0, 22.0, 20.0);
    _btnCopy.frame  = CGRectMake(bx, 22.0, btnColW, 20.0);
    _btnShare.frame = CGRectMake(bx, 42.0, btnColW, 20.0);
}

- (void)onCopy {
    if (_fullReport.length > 0) {
        [UIPasteboard generalPasteboard].string = _fullReport;
        [_btnCopy setTitle:@"Copied" forState:UIControlStateNormal];
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf.btnCopy setTitle:@"Copy" forState:UIControlStateNormal];
        });
    }
}

- (void)onShare {
    if (_fullReport.length == 0) return;
    UIViewController *root = self.window.rootViewController;
    while (root.presentedViewController) root = root.presentedViewController;
    if (!root) return;
    UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[_fullReport] applicationActivities:nil];
    if (avc.popoverPresentationController) {
        avc.popoverPresentationController.sourceView = _btnShare;
        avc.popoverPresentationController.sourceRect = _btnShare.bounds;
    }
    [root presentViewController:avc animated:YES completion:nil];
}

- (void)onClose {
    self.hidden = YES;
}

@end

typedef struct {
    os_unfair_lock lock;
    int enabled_cache; // -1 = uninitialized, 0 = off, 1 = on
    BOOL active;
    uint32_t session_gen;
    uint32_t scroll_count;
    uint32_t active_scroll_id;
    uint32_t frame_count;
    int32_t current_frame_idx;
    double last_link_ts;
    double last_link_target_ts;
    BkScrollFrameSample frames[BK_SCROLL_LOG_CAP];
    BkScrollTileStats tile_stats;
} BkScrollLogState;

static BkScrollLogState g_scroll_log = {
    .lock = OS_UNFAIR_LOCK_INIT,
    .enabled_cache = -1,
    .current_frame_idx = -1,
};
static __weak CAMetalLayer *g_scroll_log_layer = nil;
static __weak UIWindow *g_scroll_log_window = nil;
static BKScrollLogHUDView *g_scroll_log_hud = nil;
static NSString *g_scroll_log_last_summary_str = nil;

static BOOL bk_scroll_log_is_enabled(void) {
    if (g_scroll_log.enabled_cache >= 0) return g_scroll_log.enabled_cache != 0;
    BOOL on = NO;
    id plistVal = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"BKScrollLog"];
    if ([plistVal respondsToSelector:@selector(boolValue)] && [plistVal boolValue]) {
        on = YES;
    }
    if (!on) {
        const char *env = getenv("BK_SCROLL_LOG");
        if (env && env[0] != '\0' && env[0] != '0') on = YES;
    }
    if (!on) {
        for (NSString *arg in [[NSProcessInfo processInfo] arguments]) {
            if ([arg isEqualToString:@"--bk-scroll-log"]) {
                on = YES;
                break;
            }
        }
    }
    g_scroll_log.enabled_cache = on ? 1 : 0;
    return on;
}

static void bk_scroll_log_metal_cb(uint64_t frame_token, double presented_time, double gpu_ms) {
    uint32_t gen = (uint32_t)(frame_token >> 16);
    uint32_t idx = (uint32_t)(frame_token & 0xFFFFu);
    if (idx >= BK_SCROLL_LOG_CAP) return;
    os_unfair_lock_lock(&g_scroll_log.lock);
    if (g_scroll_log.session_gen == gen && idx < g_scroll_log.frame_count) {
        if (presented_time > 0.0) {
            g_scroll_log.frames[idx].presented_time = presented_time;
            g_scroll_log.frames[idx].has_presented = 1u;
        } else if (presented_time <= -1.5) {
            // Sentinel from addPresentedHandler when drawable.presentedTime == 0.0 (never shown on screen -> dropped)
            g_scroll_log.frames[idx].presented_time = 0.0;
            g_scroll_log.frames[idx].has_presented = 1u;
        }
        if (gpu_ms >= 0.0) {
            g_scroll_log.frames[idx].gpu_ms = gpu_ms;
            g_scroll_log.frames[idx].has_gpu = 1u;
        }
    }
    os_unfair_lock_unlock(&g_scroll_log.lock);
}

/// Follows a tiled scroll while the log is on. UIKit moves the tiles by itself and the app's own display link sleeps, so
/// this one asks for every refresh, and once the run loop has nothing left to do for it, writes down where the list stands
/// and what the app did in between.
@interface BKScrollLogTicker : NSObject {
    @public
    __weak UIScrollView *_scrollView;
    CADisplayLink *_link;
    CFRunLoopObserverRef _atEnd;
    BkScrollFrameSample _now;
    BOOL _open;
    double _workStart, _workMs, _tileMs, _waitMs;
    double _movedAt;    // when the list last stood somewhere else than before
    uint32_t _moving;   // samples up to then
}
@end
static BKScrollLogTicker *g_scroll_log_ticker = nil;
static void bk_scroll_log_follow(UIScrollView *tiled);
static void bk_scroll_log_schedule_finish(uint32_t scroll_id, UIWindow *win);

@implementation BKScrollLogTicker
- (void)start {
    _movedAt = CACurrentMediaTime();
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(onRefresh:)];
    if (![NSProcessInfo processInfo].isLowPowerModeEnabled) _link.preferredFrameRateRange = CAFrameRateRangeMake(80.0f, 120.0f, 120.0f);
    [_link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    __weak typeof(self) weakSelf = self;
    // Core Animation commits at 2,000,000
    _atEnd = CFRunLoopObserverCreateWithHandler(NULL, kCFRunLoopBeforeWaiting, true, 3000000, ^(CFRunLoopObserverRef o, CFRunLoopActivity a) {
        (void)o; (void)a;
        [weakSelf close];
    });
    CFRunLoopAddObserver(CFRunLoopGetMain(), _atEnd, kCFRunLoopCommonModes);
}
- (void)stop {
    [_link invalidate];
    _link = nil;
    if (!_atEnd) return;
    CFRunLoopObserverInvalidate(_atEnd);
    CFRelease(_atEnd);
    _atEnd = NULL;
}
- (void)onRefresh:(CADisplayLink *)link {
    [self close];
    // A list that went away in the middle of a scroll, or was told to go where it stands, never says that it ended
    BOOL gone = !_scrollView;
    if (gone || (!_scrollView.isTracking && link.timestamp - _movedAt > 1.0)) {
        if (!gone && _moving > 1u) {
            bk_scroll_log_schedule_finish(g_scroll_log.active_scroll_id, nil);
        } else {
            os_unfair_lock_lock(&g_scroll_log.lock);
            g_scroll_log.active = NO;
            os_unfair_lock_unlock(&g_scroll_log.lock);
            bk_scroll_log_follow(nil);
        }
        return;
    }
    _now = (BkScrollFrameSample){ .link_timestamp = link.timestamp, .link_target_timestamp = link.targetTimestamp,
                                  .tick_start_time = CACurrentMediaTime() };
    _open = YES;
}
- (void)close {
    UIScrollView *sv = _scrollView;
    if (!_open || !sv) return;
    _open = NO;
    _now.sample_time = CACurrentMediaTime();
    _now.content_offset_y = (double)sv.contentOffset.y;
    _now.has_sample = 1u;
    _now.dragging = sv.isDragging ? 1u : 0u;
    _now.decelerating = sv.isDecelerating ? 1u : 0u;
    _now.cpu_ms = _workMs;
    _now.tile_ms = _tileMs;
    _now.wait_ms = _waitMs;
    _workMs = _tileMs = _waitMs = 0.0;
    os_unfair_lock_lock(&g_scroll_log.lock);
    if (g_scroll_log.active && g_scroll_log.frame_count < BK_SCROLL_LOG_CAP) {
        uint32_t n = g_scroll_log.frame_count;
        if (n > 0u && fabs(g_scroll_log.frames[n - 1u].content_offset_y - _now.content_offset_y) > 0.01) {
            _movedAt = _now.sample_time;
            _moving = n + 1u;
        }
        _now.seq = g_scroll_log.frame_count;
        _now.scroll_id = g_scroll_log.active_scroll_id;
        g_scroll_log.frames[g_scroll_log.frame_count++] = _now;
    } else {
        _movedAt = _now.sample_time;
    }
    os_unfair_lock_unlock(&g_scroll_log.lock);
}
@end

static void bk_scroll_log_follow(UIScrollView *tiled) {
    if (g_scroll_log_ticker && g_scroll_log_ticker->_scrollView == tiled) return;
    [g_scroll_log_ticker stop];
    g_scroll_log_ticker = nil;
    if (!tiled) return;
    g_scroll_log_ticker = [BKScrollLogTicker new];
    g_scroll_log_ticker->_scrollView = tiled;
    [g_scroll_log_ticker start];
}

/// Around everything that draws tiles.
static double bk_scroll_log_tiles_from(void) { return g_scroll_log_ticker ? CACurrentMediaTime() : 0.0; }
static void bk_scroll_log_tiles_to(double from) {
    if (g_scroll_log_ticker && from > 0.0) g_scroll_log_ticker->_tileMs += (CACurrentMediaTime() - from) * 1000.0;
}

/// `tiled` is the scroll view if the list is drawn in tiles.
static void bk_scroll_log_begin(uint32_t scroll_id, CAMetalLayer *layer, UIWindow *win, UIScrollView *tiled) {
    if (!bk_scroll_log_is_enabled()) return;
    bk_scroll_log_follow(tiled);
    os_unfair_lock_lock(&g_scroll_log.lock);
    if (g_scroll_log.active && g_scroll_log.active_scroll_id == scroll_id) {
        // User caught an active deceleration; extend the same session and cancel any pending finish timer.
        g_scroll_log.session_gen++;
        os_unfair_lock_unlock(&g_scroll_log.lock);
        return;
    }
    g_scroll_log.session_gen++;
    g_scroll_log.active = YES;
    g_scroll_log.active_scroll_id = scroll_id;
    g_scroll_log.frame_count = 0u;
    g_scroll_log.current_frame_idx = -1;
    memset(&g_scroll_log.tile_stats, 0, sizeof(g_scroll_log.tile_stats));
    os_unfair_lock_unlock(&g_scroll_log.lock);
    g_scroll_log_layer = layer;
    if (win) g_scroll_log_window = win;
}

static void bk_scroll_log_note_display_link(double ts, double target_ts) {
    if (!bk_scroll_log_is_enabled()) return;
    g_scroll_log.last_link_ts = ts;
    g_scroll_log.last_link_target_ts = target_ts;
}

static void bk_scroll_log_begin_tick(BkMetalEngine *metal, double tick_start) {
    if (!bk_scroll_log_is_enabled() || !g_scroll_log.active) return;
    if (g_scroll_log_ticker) {
        if (metal) (void)bk_metal_take_last_wait_ms(metal);
        g_scroll_log_ticker->_workStart = tick_start;
        return;
    }
    uint64_t tok = 0u;
    os_unfair_lock_lock(&g_scroll_log.lock);
    if (g_scroll_log.active && g_scroll_log.frame_count < BK_SCROLL_LOG_CAP) {
        uint32_t idx = g_scroll_log.frame_count++;
        BkScrollFrameSample *s = &g_scroll_log.frames[idx];
        memset(s, 0, sizeof(*s));
        s->seq = idx;
        s->scroll_id = g_scroll_log.active_scroll_id;
        s->link_timestamp = g_scroll_log.last_link_ts;
        s->link_target_timestamp = g_scroll_log.last_link_target_ts;
        s->tick_start_time = tick_start;
        g_scroll_log.current_frame_idx = (int32_t)idx;
        tok = (((uint64_t)g_scroll_log.session_gen) << 16) | (uint64_t)idx;
    } else {
        g_scroll_log.current_frame_idx = -1;
    }
    os_unfair_lock_unlock(&g_scroll_log.lock);
    if (metal && tok != 0u) {
        (void)bk_metal_take_last_wait_ms(metal);
        bk_metal_set_present_hook(metal, bk_scroll_log_metal_cb, tok, g_scroll_log_layer);
    }
}

static void bk_scroll_log_record_sample(uint32_t scroll_id, double offset_y, BOOL dragging, BOOL decelerating) {
    if (!bk_scroll_log_is_enabled() || !g_scroll_log.active) return;
    int32_t idx = g_scroll_log.current_frame_idx;
    if (idx < 0 || (uint32_t)idx >= BK_SCROLL_LOG_CAP) return;
    if (g_scroll_log.active_scroll_id != 0u && scroll_id != g_scroll_log.active_scroll_id) return;
    double now = CACurrentMediaTime();
    os_unfair_lock_lock(&g_scroll_log.lock);
    if (g_scroll_log.active && (uint32_t)idx < g_scroll_log.frame_count) {
        BkScrollFrameSample *s = &g_scroll_log.frames[idx];
        s->sample_time = now;
        s->content_offset_y = offset_y;
        s->has_sample = 1u;
        s->dragging = dragging ? 1u : 0u;
        s->decelerating = decelerating ? 1u : 0u;
    }
    os_unfair_lock_unlock(&g_scroll_log.lock);
}

static void bk_scroll_log_end_tick(BkMetalEngine *metal, double tick_end) {
    if (!bk_scroll_log_is_enabled()) return;
    double waitMs = metal ? bk_metal_take_last_wait_ms(metal) : 0.0;
    if (metal) bk_metal_set_present_hook(metal, NULL, 0u, nil);
    if (g_scroll_log_ticker) {
        if (g_scroll_log_ticker->_workStart > 0.0) {
            g_scroll_log_ticker->_workMs += (tick_end - g_scroll_log_ticker->_workStart) * 1000.0;
            g_scroll_log_ticker->_waitMs += waitMs;
        }
        g_scroll_log_ticker->_workStart = 0.0;
        return;
    }
    int32_t idx = g_scroll_log.current_frame_idx;
    g_scroll_log.current_frame_idx = -1;
    if (idx < 0 || (uint32_t)idx >= BK_SCROLL_LOG_CAP) return;
    os_unfair_lock_lock(&g_scroll_log.lock);
    if ((uint32_t)idx < g_scroll_log.frame_count) {
        double dtMs = (tick_end - g_scroll_log.frames[idx].tick_start_time) * 1000.0;
        if (dtMs >= 0.0) g_scroll_log.frames[idx].cpu_ms = dtMs;
        if (waitMs >= 0.0) g_scroll_log.frames[idx].wait_ms = waitMs;
    }
    os_unfair_lock_unlock(&g_scroll_log.lock);
}

static void bk_scroll_log_update_hud(UIWindow *win, NSString *hudText, NSString *fullReport) {
    if (!win) return;
    if (!g_scroll_log_hud) {
        g_scroll_log_hud = [[BKScrollLogHUDView alloc] initWithFrame:CGRectZero];
    }
    if (g_scroll_log_hud.superview != win) {
        [win addSubview:g_scroll_log_hud];
    }
    UIEdgeInsets safe = win.safeAreaInsets;
    CGFloat w = fmin(win.bounds.size.width - 24.0, 400.0);
    CGFloat h = 66.0;
    CGFloat x = floor((win.bounds.size.width - w) * 0.5);
    CGFloat y = fmax(safe.top + 8.0, win.bounds.size.height - safe.bottom - 122.0);
    g_scroll_log_hud.frame = CGRectMake(x, y, w, h);
    g_scroll_log_hud.layer.zPosition = 9999.0;
    g_scroll_log_hud.textLabel.text = hudText;
    g_scroll_log_hud.fullReport = fullReport;
    g_scroll_log_hud.hidden = NO;
    [win bringSubviewToFront:g_scroll_log_hud];
}

static void bk_scroll_log_schedule_finish(uint32_t scroll_id, UIWindow *win) {
    if (!bk_scroll_log_is_enabled()) return;
    if (win) g_scroll_log_window = win;
    uint32_t gen = 0u;
    os_unfair_lock_lock(&g_scroll_log.lock);
    if (!g_scroll_log.active || (g_scroll_log.active_scroll_id != 0u && scroll_id != g_scroll_log.active_scroll_id)) {
        os_unfair_lock_unlock(&g_scroll_log.lock);
        return;
    }
    gen = g_scroll_log.session_gen;
    // A tiled scroll ends where the list moved last. What the app does at rest after that is not part of it
    uint32_t atMost = g_scroll_log_ticker ? g_scroll_log_ticker->_moving : BK_SCROLL_LOG_CAP;
    os_unfair_lock_unlock(&g_scroll_log.lock);

    // Wait 90 ms so the last frame's addPresentedHandler / addCompletedHandler settle before summarizing.
    // If a new scroll starts in that window, session_gen increments and this block cleanly no-ops.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(90 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        BkScrollFrameSample copy[BK_SCROLL_LOG_CAP];
        BkScrollTileStats tiles;
        uint32_t count = 0u;
        uint32_t scrollNum = 0u;
        os_unfair_lock_lock(&g_scroll_log.lock);
        if (!g_scroll_log.active || g_scroll_log.session_gen != gen) {
            os_unfair_lock_unlock(&g_scroll_log.lock);
            return;
        }
        g_scroll_log.active = NO;
        g_scroll_log.current_frame_idx = -1;
        count = MIN(g_scroll_log.frame_count, atMost);
        if (count > 0u) memcpy(copy, g_scroll_log.frames, count * sizeof(BkScrollFrameSample));
        tiles = g_scroll_log.tile_stats;
        if (count > 0u || tiles.tile_mode) {
            scrollNum = ++g_scroll_log.scroll_count;
        }
        os_unfair_lock_unlock(&g_scroll_log.lock);
        BOOL followed = g_scroll_log_ticker != nil;
        bk_scroll_log_follow(nil);

        if (count == 0u && (followed || !tiles.tile_mode)) return;

        UIWindow *targetWin = g_scroll_log_window;
        NSInteger maxFps = targetWin.screen ? targetWin.screen.maximumFramesPerSecond : 60;
        double fallbackRef = (maxFps >= 60) ? (1.0 / (double)maxFps) : (1.0 / 60.0);
        BkScrollLogSummary sum;
        if (followed) {
            tiles.tile_mode = 1u;
            bk_scroll_log_mark_shown(copy, count, fallbackRef);
        }
        bk_scroll_log_compute_stats(copy, count, fallbackRef, &tiles, &sum);

        NSString *line1 = [NSString stringWithFormat:@"Scroll #%u · %.0fHz · %u/%uf · %.0fpt (%.2fs)",
                           scrollNum, sum.refresh_hz, sum.presented_frames,
                           sum.tile_mode ? sum.presented_frames + sum.dropped_frames : sum.total_frames, sum.distance_pt, sum.duration_s];
        NSString *line2 = sum.tile_mode
            ? [NSString stringWithFormat:@"work %.1f/%.1fms (app %.1f tiles %.1f) · %u over",
               sum.work_med_ms, sum.work_max_ms, sum.longest_app_ms, sum.longest_tile_ms, sum.over_frames]
            : [NSString stringWithFormat:@"lat %d/%d/%dref (chg %u) · rms %.2fpt (max %.1f)",
               sum.ref_min, sum.ref_med, sum.ref_max, sum.ref_changes, sum.rms_pt, sum.max_err_pt];
        NSString *line3 = sum.tile_mode
            ? [NSString stringWithFormat:@"late %u rep %u drop %u · rms %.2f · miss %u/%u",
               sum.late_frames, sum.repeated_frames, sum.dropped_frames, sum.rms_pt, sum.tile_missing_frames, sum.tiles_drawn]
            : [NSString stringWithFormat:@"late %u rep %u drop %u · work %.2f/%.2f wait %.2f/%.2f gpu %.2f/%.2fms",
               sum.late_frames, sum.repeated_frames, sum.dropped_frames,
               sum.work_med_ms, sum.work_max_ms, sum.wait_med_ms, sum.wait_max_ms,
               sum.gpu_med_ms, sum.gpu_max_ms];
        NSString *hudText = [NSString stringWithFormat:@"%@\n%@\n%@", line1, line2, line3];

        NSMutableString *full = [NSMutableString stringWithFormat:@"%@\n", hudText];
        if (sum.tile_mode) {
            [full appendString:@"f: frames shown/due. work: median and longest tick that drew tiles, the longest split into app and tiles; "
                                "over: ticks longer than a frame. late: ready after their refresh; rep: the list stood still while it moved; "
                                "drop: refreshes with nothing new. rms: points off an even motion. miss: ticks with a tile missing/tiles drawn.\n"];
        }
        [full appendString:@"seq,link_ts,link_target,sample_t,offset_y,cpu_ms,wait_ms,work_ms,gpu_ms,presented_t,drag,decel,tile_ms\n"];
        double t0 = (count > 0u && copy[0].tick_start_time > 0.0) ? copy[0].tick_start_time : 0.0;
        for (uint32_t i = 0u; i < count; i++) {
            const BkScrollFrameSample *f = &copy[i];
            if (!f->has_sample && !f->has_presented) continue;
            double wt = (f->wait_ms > 0.0) ? fmin(f->wait_ms, f->cpu_ms) : 0.0;
            double wk = fmax(0.0, f->cpu_ms - wt);
            [full appendFormat:@"%u,%.6f,%.6f,%.6f,%.2f,%.3f,%.3f,%.3f,%.3f,%.6f,%u,%u,%.3f\n",
             f->seq,
             (f->link_timestamp > 0.0) ? (f->link_timestamp - t0) : 0.0,
             (f->link_target_timestamp > 0.0) ? (f->link_target_timestamp - t0) : 0.0,
             (f->sample_time > 0.0) ? (f->sample_time - t0) : 0.0,
             f->content_offset_y,
             f->cpu_ms,
             wt,
             wk,
             f->has_gpu ? f->gpu_ms : -1.0,
             (f->has_presented && f->presented_time > 0.0) ? (f->presented_time - t0) : (f->has_presented ? 0.0 : -1.0),
             (unsigned)f->dragging,
             (unsigned)f->decelerating,
             f->tile_ms];
        }
        g_scroll_log_last_summary_str = [hudText copy];
        NSLog(@"[BKScrollLog] %@ | %@ | %@", line1, line2, line3);
        bk_scroll_log_update_hud(targetWin, hudText, full);
    });
}

void bk_scroll_log_record_tile_draw(double draw_ms) {
    if (!bk_scroll_log_is_enabled()) return;
    os_unfair_lock_lock(&g_scroll_log.lock);
    if (g_scroll_log.active) {
        g_scroll_log.tile_stats.tile_mode = 1u;
        g_scroll_log.tile_stats.tiles_drawn++;
        if (draw_ms > g_scroll_log.tile_stats.worst_tile_draw_ms) {
            g_scroll_log.tile_stats.worst_tile_draw_ms = draw_ms;
        }
    }
    os_unfair_lock_unlock(&g_scroll_log.lock);
}

void bk_scroll_log_record_tile_miss(uint32_t missing_or_stale) {
    if (!bk_scroll_log_is_enabled()) return;
    os_unfair_lock_lock(&g_scroll_log.lock);
    if (g_scroll_log.active) {
        g_scroll_log.tile_stats.tile_mode = 1u;
        if (missing_or_stale != 0u) g_scroll_log.tile_stats.tile_missing_frames++;
    }
    os_unfair_lock_unlock(&g_scroll_log.lock);
}

// ----------------------------------------------------------------------------
// Global Window Slot Table (shared with bloodkit_metal.m)
// ----------------------------------------------------------------------------

static BkWindowSlot g_slots[BK_MAX_WINDOWS];
static uint64_t g_next_handle = 1;
static uint64_t g_primary_handle = 0;

BkWindowSlot *bk_slot_get(uint64_t handle) {
    if (handle == 0) return NULL;
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (g_slots[i].in_use && g_slots[i].handle == handle) {
            return &g_slots[i];
        }
    }
    return NULL;
}

static BkWindowSlot *bk_slot_alloc(void) {
    for (int i = 0; i < BK_MAX_WINDOWS; i++) {
        if (!g_slots[i].in_use) {
            g_slots[i] = (BkWindowSlot){0};
            bk_ring_init(&g_slots[i]);
            g_slots[i].in_use = YES;
            g_slots[i].handle = g_next_handle++;
            if (g_primary_handle == 0) g_primary_handle = g_slots[i].handle;
            return &g_slots[i];
        }
    }
    return NULL;
}

void bk_slot_push_event(BkWindowSlot *slot, BkEvent ev) {
    if (!slot) return;
    bk_ring_push(slot, ev);
}

// A discarded sample can leave a gap after a still-pending Back. Check the
// actual push numbers, which remain sorted even when the ring wraps.
static BOOL bk_event_is_unread(BkWindowSlot *slot, uint64_t number) {
    if (!slot || !number) return NO;
    for (uint32_t i = slot->ev_tail; i != slot->ev_head; i = (i + 1) % slot->ev_cap) {
        if (slot->ev_seq[i] >= number) return slot->ev_seq[i] == number;
    }
    return NO;
}

static UIViewController *bk_top_view_controller(BkWindowSlot *slot) {
    UIWindow *win = slot ? slot->window : nil;
    if (!win) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (w.isKeyWindow) { win = w; break; }
                }
                if (!win && ws.windows.count > 0) win = ws.windows.firstObject;
                if (win) break;
            }
        }
    }
    UIViewController *vc = win.rootViewController;
    while (vc.presentedViewController) {
        vc = vc.presentedViewController;
    }
    return vc;
}

/// The view controller to present on: the topmost one that is not on its way out.
static UIViewController *bk_top_staying_view_controller(BkWindowSlot *slot) {
    UIViewController *vc = bk_top_view_controller(slot);
    while (vc.presentingViewController && vc.isBeingDismissed) vc = vc.presentingViewController;
    return vc;
}

/// Keeps a visible notice on the topmost sheet or cover, or on the window, and clear of the bars there.
static void bk_notice_sync(BkWindowSlot *slot);

// ----------------------------------------------------------------------------
// Lazy Actionable iOS VoiceOver Accessibility Element
// ----------------------------------------------------------------------------

@interface BKIOSCanvasView (VoiceOverScroll)
- (BOOL)scrollForVoiceOverAt:(CGPoint)pt direction:(UIAccessibilityScrollDirection)direction;
@end

@interface BKIOSA11yElement : UIAccessibilityElement
@property (nonatomic, assign) uint32_t bkNodeId;
@property (nonatomic, assign) uint32_t bkFlags;
@property (nonatomic, assign) int32_t bkZ;
@property (nonatomic, assign) NSUInteger bkOrder;
@property (nonatomic, weak) BKIOSCanvasView *bkOwner;
@property (nonatomic, weak) UIButton *bkProxyButton;
@property (nonatomic, assign) BOOL bkStandsIn; // for a hosted control that is scrolled out of sight
@end
@interface BKIOSCanvasView (AxScroll)
- (BOOL)scrollToA11yElement:(BKIOSA11yElement *)el;
@end

@implementation BKIOSA11yElement
- (BOOL)accessibilityActivate {
    UIButton *btn = self.bkProxyButton;
    if (btn) {
        if (!btn.enabled) return NO;
        [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
        BKIOSCanvasView *owner = self.bkOwner;
        if (owner) [owner requestDisplayLinkWake:YES];
        return YES;
    }
    BKIOSCanvasView *owner = self.bkOwner;
    if (!owner || (self.bkFlags & 1u) != 0) return NO;
    if (self.bkStandsIn) return [owner scrollToA11yElement:self];
    BkWindowSlot *slot = bk_slot_get(owner.bkHandle);
    if (!slot) return NO;
    BkEvent ev = {0};
    ev.kind = BK_EV_AX_PRESS;
    ev.a = self.bkNodeId;
    ev.d = owner.bkSurfaceId;
    bk_slot_push_event(slot, ev);
    [owner requestDisplayLinkWake:YES];
    return YES;
}
- (void)accessibilityElementDidBecomeFocused {
    [super accessibilityElementDidBecomeFocused];
    (void)[self.bkOwner scrollToA11yElement:self];
}
- (void)accessibilityIncrement {
    BKIOSCanvasView *owner = self.bkOwner;
    if (!owner || self.bkStandsIn || (self.bkFlags & 1u) != 0) return;
    BkWindowSlot *slot = bk_slot_get(owner.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_AX_INCREMENT;
    ev.a = self.bkNodeId;
    bk_slot_push_event(slot, ev);
    [owner requestDisplayLinkWake:YES];
}
- (void)accessibilityDecrement {
    BKIOSCanvasView *owner = self.bkOwner;
    if (!owner || self.bkStandsIn || (self.bkFlags & 1u) != 0) return;
    BkWindowSlot *slot = bk_slot_get(owner.bkHandle);
    if (!slot) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_AX_DECREMENT;
    ev.a = self.bkNodeId;
    bk_slot_push_event(slot, ev);
    [owner requestDisplayLinkWake:YES];
}
- (BOOL)accessibilityScroll:(UIAccessibilityScrollDirection)direction {
    CGRect r = self.accessibilityFrameInContainerSpace;
    return [self.bkOwner scrollForVoiceOverAt:CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)) direction:direction];
}
@end

// ----------------------------------------------------------------------------
// Active Touch Tracking Entry
// ----------------------------------------------------------------------------

typedef struct {
    void *touch_ptr;
    uint32_t touch_id;
    CGPoint down_pt;
    CGPoint last_pt;
} BkTrackedTouch;

#define BK_MAX_TOUCHES 12
#define BK_MAX_TEXT_OCCLUDERS 16
