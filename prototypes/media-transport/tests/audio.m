// Standalone Apple test. No Core Audio output or system route changes.
#import <AVFAudio/AVFAudio.h>
#import <Foundation/Foundation.h>
#include <assert.h>
#include <math.h>

static NSString *bk_utf8(const uint8_t *bytes, size_t count) {
    return [[NSString alloc] initWithBytes:bytes length:count encoding:NSUTF8StringEncoding];
}
static uint64_t bk_default_window_handle(void) { return 71; }

#include "../apple/audio.inc"

static void render(BKCadenceOutput *out, AVAudioPCMBuffer *buffer) {
    NSError *error = nil;
    AVAudioEngineManualRenderingStatus status = [out->engine renderOffline:882 toBuffer:buffer error:&error];
    assert(!error && status == AVAudioEngineManualRenderingStatusSuccess && buffer.frameLength == 882);
}

static void check_audio(const char *root) {
    uint32_t key = bk_cadence_open((const uint8_t *)root, strlen(root), 0);
    assert(key);
    bk_cadence_set(key, 32, 1, 0, 1);
    // The same serial queue owns the decoder and offline driver. Hold
    // the driver here to advance the actual engine one buffer at a time.
    dispatch_sync(cadence_queue(YES), ^{
        BKCadenceOutput *out = cadence_outputs[@(key)];
        assert(out && !out->samples->bus.failed && out->engine.isInManualRenderingMode);
        CadenceBus *bus = &out->samples->bus;
        AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc]
            initWithPCMFormat:out->engine.manualRenderingFormat frameCapacity:882];
        render(out, buffer);
        uint32_t start = (uint32_t)bus->head;
        assert(start >= 32 * CADENCE_HZ && start < 33 * CADENCE_HZ);
        render(out, buffer);
        float energy = 0, difference = 0;
        for (int i = 0; i < 882; i++) {
            energy += fabsf(buffer.floatChannelData[0][i]);
            difference += fabsf(bus->pcm[0][0][start+i] - bus->pcm[1][0][start+i]);
            assert(fabsf(buffer.floatChannelData[0][i] - bus->pcm[0][0][start+i]) < 0.0001f);
        }
        assert(energy > 1 && difference > 1);
        bk_cadence_set(key, -1, 1, 1, 1);
        render(out, buffer);
        assert((uint32_t)bus->head == start + 1764);
        for (int i = 0; i < 882; i++) {
            float blend = fminf(1, (i+1) / roundf(0.018f * CADENCE_HZ));
            float expected = bus->pcm[0][0][start+882+i] * (1-blend) + bus->pcm[1][0][start+882+i] * blend;
            assert(fabsf(buffer.floatChannelData[0][i] - expected) < 0.0001f);
        }
        bk_cadence_set(key, -1, 0, 1, 1);
        render(out, buffer);
        render(out, buffer);
        for (int i = 0; i < 882; i++) assert(buffer.floatChannelData[1][i] == 0);
        bk_cadence_set(key, -1, 1, 1, 0);
        double last = bk_cadence_time(key);
        render(out, buffer);
        assert(bk_cadence_time(key) == last);
        bk_cadence_set(key, 95.995, 1, 1, 1);
        assert(bk_cadence_time(key) < 0);
        render(out, buffer);
        assert(bk_cadence_time(key) == 96);
        for (int i = 222; i < 882; i++) assert(buffer.floatChannelData[0][i] == 0);
    });
    cadence_window_closed(71);
    assert(bk_cadence_time(key) == -2);
    bk_cadence_close(key);
    dispatch_sync(cadence_queue(YES), ^{});
    puts("Apple offline graph passed both mixes, 18 ms crossfade, mute, pause, seek, end and window close");
}

static void check_muted_start(const char *root) {
    uint32_t key = bk_cadence_open((const uint8_t *)root, strlen(root), 1);
    assert(key);
    bk_cadence_set(key, 95.94, 0, 1, 1);
    dispatch_sync(cadence_queue(YES), ^{
        BKCadenceOutput *out = cadence_outputs[@(key)];
        assert(out && !out->samples->bus.failed && out->sink && !out->engine);
    });
    // A stalled output may also block another engine's manual mode.
    // Verify that Play muted reaches the last sample without one.
    for (int i = 0; i < 200 && bk_cadence_time(key) < 96; i++)
        [NSThread sleepForTimeInterval:0.01];
    assert(bk_cadence_time(key) == 96);
    bk_cadence_close(key);
    dispatch_sync(cadence_queue(YES), ^{});
    puts("Apple muted preview reached the end without a hardware or manual audio engine");
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    @autoreleasepool {
        assert([NSProcessInfo.processInfo.environment[@"BK_CADENCE_OFFLINE"] isEqual:@"1"]);
        check_audio(argv[1]);
        check_muted_start(argv[1]);
    }
    return 0;
}
