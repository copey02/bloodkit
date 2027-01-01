// Demo backend only. Both recordings are 44.1 kHz stereo. The decoder
// works off the UI thread, and the render callback never waits on it.
#include <stdatomic.h>
#define CADENCE_HZ 44100u

typedef struct {
    _Atomic(uint64_t) cue, head; // high word is the seek serial, low word is a sample offset
    _Atomic(float) level; // positive for A, negative for B, zero for mute
    _Atomic(bool) stopped, paused, failed;
    float *pcm[2][2], levelNow[2], target;
    uint32_t ramp;
    uint32_t frames;
    uint64_t applied;
} CadenceBus;

// Only the render thread touches applied and levelNow. A new position
// applies once at a buffer boundary. Changing mixes never moves that clock.
static void cadence_render(CadenceBus *s, float *left, float *right, uint32_t count) {
    uint64_t cue = s->cue;
    uint32_t at = (uint32_t)(s->applied == cue ? s->head : cue);
    s->applied = cue;
    uint32_t n = s->stopped || s->paused || at >= s->frames ? 0 : MIN(count, s->frames - at);
    float a = s->levelNow[0], b = s->levelNow[1];
    float level = s->level;
    float first = fmaxf(0.0f, level), second = fmaxf(0.0f, -level);
    if (level != s->target) {
        s->target = level;
        s->ramp = (18 * CADENCE_HZ + 500) / 1000;
    }
    for (uint32_t i = 0; i < n; i++, at++) {
        if (s->ramp) {
            a += (first - a) / s->ramp;
            b += (second - b) / s->ramp;
            s->ramp--;
        }
        left[i] = a * s->pcm[0][0][at] + b * s->pcm[1][0][at];
        right[i] = a * s->pcm[0][1][at] + b * s->pcm[1][1][at];
    }
    s->levelNow[0] = a;
    s->levelNow[1] = b;
    memset(left + n, 0, sizeof(float) * (count - n));
    memset(right + n, 0, sizeof(float) * (count - n));
    s->head = (cue & 0xffffffff00000000ull) | at;
}

@interface BKCadenceSamples : NSObject {
@public
    CadenceBus bus;
    AVAudioPCMBuffer *clips[2];
}
@end
@implementation BKCadenceSamples
@end

@interface BKCadenceOutput : NSObject {
@public
    uint64_t owner;
    BOOL offline, sessionActive;
    BKCadenceSamples *samples;
    AVAudioEngine *engine;
    dispatch_source_t sink;
}
@end
@implementation BKCadenceOutput
@end

static dispatch_queue_t cadence_queue(BOOL offline) {
    static dispatch_queue_t output, preview;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        output = dispatch_queue_create("dev.bloodkit.cadence.output", DISPATCH_QUEUE_SERIAL);
        preview = dispatch_queue_create("dev.bloodkit.cadence.preview", DISPATCH_QUEUE_SERIAL);
    });
    return offline ? preview : output;
}

// A stuck hardware route can block even a new engine's manual mode.
// Explicitly muted playback runs the same sample mixer directly. Tests
// can also drive an entire AVAudioEngine here without an output device.
static void cadence_preview(BKCadenceOutput *out, AVAudioFormat *format) {
    BKCadenceSamples *samples = out->samples;
    AVAudioEngine *graph = out->engine;
    AVAudioPCMBuffer *scratch = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:882];
    out->sink = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, cadence_queue(YES));
    dispatch_source_set_timer(out->sink, DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC, NSEC_PER_MSEC);
    dispatch_source_set_event_handler(out->sink, ^{
        if (samples->bus.stopped) return;
        if (!graph) {
            cadence_render(&samples->bus, scratch.floatChannelData[0], scratch.floatChannelData[1], 882);
        } else if ([graph renderOffline:882 toBuffer:scratch error:NULL] == AVAudioEngineManualRenderingStatusError) {
            samples->bus.failed = true;
        }
    });
    dispatch_resume(out->sink);
}

static bool cadence_start(BKCadenceOutput *out, NSString *folder, bool muted) {
    BKCadenceSamples *samples = out->samples;
    CadenceBus *bus = &samples->bus;
    AVAudioFormat *format = nil;
    for (int i = 0; i < 2; i++) {
        NSString *name = i ? @"Air.mp3" : @"Original.mp3";
        NSURL *url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]];
        AVAudioFile *file = [[AVAudioFile alloc] initForReading:url error:NULL];
        if (!file || file.length <= 0 || file.length > 96 * CADENCE_HZ || bus->stopped) return false;
        format = file.processingFormat;
        if (format.sampleRate != CADENCE_HZ || format.channelCount != 2 || format.interleaved ||
            format.commonFormat != AVAudioPCMFormatFloat32) return false;
        AVAudioPCMBuffer *clip = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:(uint32_t)file.length];
        if (!clip || ![file readIntoBuffer:clip error:NULL] || clip.frameLength != 96 * CADENCE_HZ) return false;
        samples->clips[i] = clip;
        bus->frames = clip.frameLength;
        for (int c = 0; c < 2; c++) bus->pcm[i][c] = clip.floatChannelData[c];
    }
    if (bus->stopped) return false;
    if (muted) {
        cadence_preview(out, format);
        return true;
    }
    BOOL offline = out->offline;
#if TARGET_OS_IPHONE
    if (!offline) {
        AVAudioSession *session = AVAudioSession.sharedInstance;
        if (![session setCategory:AVAudioSessionCategoryPlayback error:NULL] ||
            ![session setActive:YES error:NULL]) return false;
        out->sessionActive = YES;
    }
#endif
    AVAudioEngine *graph = [AVAudioEngine new];
    out->engine = graph;
    if (offline && ![graph enableManualRenderingMode:AVAudioEngineManualRenderingModeOffline
                    format:format maximumFrameCount:882 error:NULL]) return false;
    AVAudioSourceNode *node = [[AVAudioSourceNode alloc] initWithFormat:format renderBlock:
        ^OSStatus(BOOL *silent, const AudioTimeStamp *stamp, AVAudioFrameCount n, AudioBufferList *buffers) {
            (void)stamp;
            *silent = NO;
            cadence_render(&samples->bus, buffers->mBuffers[0].mData, buffers->mBuffers[1].mData, n);
            return 0;
        }];
    [graph attachNode:node];
    if (bus->stopped) return false;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270000 || __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
    if (@available(macOS 27.0, iOS 27.0, *)) {
        if (![graph connect:node to:graph.mainMixerNode format:format error:NULL]) return false;
    } else
#endif
    {
        [graph connect:node to:graph.mainMixerNode format:format];
    }
    if (bus->stopped || ![graph startAndReturnError:NULL]) return false;
    if (offline) cadence_preview(out, format);
    return true;
}

// The registry belongs to the main thread. Stale window handles are inert.
static NSMutableDictionary<NSNumber *, BKCadenceOutput *> *cadence_outputs;
uint32_t bk_cadence_open(const uint8_t *dir, size_t size, uint32_t muted) {
    static uint32_t serial;
    NSString *folder = bk_utf8(dir, size);
    if (!folder.length) return 0;
    if (!cadence_outputs) cadence_outputs = [NSMutableDictionary dictionary];
    BKCadenceOutput *out = [BKCadenceOutput new];
    out->owner = bk_default_window_handle();
    out->offline = muted || [NSProcessInfo.processInfo.environment[@"BK_CADENCE_OFFLINE"] isEqual:@"1"];
    out->samples = [BKCadenceSamples new];
    out->samples->bus.paused = true;
    serial++;
    cadence_outputs[@(serial)] = out;
#if TARGET_OS_SIMULATOR
    if (!out->offline && [[NSBundle.mainBundle objectForInfoDictionaryKey:@"CadenceOutputUnavailable"] boolValue]) {
        out->samples->bus.failed = true;
        return serial;
    }
#endif
    dispatch_async(cadence_queue(out->offline), ^{ @autoreleasepool {
        if (!out->samples->bus.stopped && !cadence_start(out, folder, muted != 0)) out->samples->bus.failed = true;
    } });
    return serial;
}

void bk_cadence_set(uint32_t key, double seconds, float gain, uint32_t second, uint32_t running) {
    BKCadenceOutput *out = cadence_outputs[@(key)];
    if (!out) return;
    CadenceBus *bus = &out->samples->bus;
    if (seconds >= 0) {
        uint32_t at = (uint32_t)llround(fmin(seconds, 96.0) * CADENCE_HZ);
        bus->cue = ((bus->cue >> 32) + 1) << 32 | at;
    }
    bus->level = second ? -gain : gain;
    bus->paused = !running;
}

double bk_cadence_time(uint32_t key) {
    BKCadenceOutput *out = cadence_outputs[@(key)];
    if (!out || out->samples->bus.failed) return -2.0;
    uint64_t head = out->samples->bus.head;
    if ((head >> 32) != (out->samples->bus.cue >> 32)) return -1.0;
    return (double)(uint32_t)head / CADENCE_HZ;
}

void bk_cadence_close(uint32_t key) {
    BKCadenceOutput *out = cadence_outputs[@(key)];
    if (!out) return;
    out->samples->bus.stopped = true;
    [cadence_outputs removeObjectForKey:@(key)];
    dispatch_async(cadence_queue(out->offline), ^{
        if (out->sink) dispatch_source_cancel(out->sink);
        [out->engine stop];
#if TARGET_OS_IPHONE
        if (out->sessionActive)
            [AVAudioSession.sharedInstance setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:NULL];
#endif
    });
}

static void cadence_window_closed(uint64_t handle) {
    for (NSNumber *key in cadence_outputs.allKeys)
        if (cadence_outputs[key]->owner == handle) bk_cadence_close(key.unsignedIntValue);
}
