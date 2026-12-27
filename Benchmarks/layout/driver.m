// Linked only in the temporary benchmark workspace. Everything runs on the main thread.
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#include <pthread/qos.h>
#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

static FILE *logFile;
static uint32_t platform = BK_PLATFORM_MACOS;
static unsigned frameNumber;
static struct {
    double start, encodeMs, gpuMs, waitMs;
    float width;
    unsigned presents;
    size_t glyphs;
    bool open;
} frame;

static _Noreturn void fail(const char *reason) {
    fprintf(stderr, "LAYOUT_FAIL %s frame=%u\n", reason, frameNumber);
    fflush(NULL);
    _Exit(1);
}

void bk_layout_fail(const uint8_t *reason, size_t length) {
    fail([[NSString alloc] initWithBytes:reason length:length encoding:NSUTF8StringEncoding].UTF8String);
}

uint32_t bk_layout_platform(void) { return platform; }

void bk_layout_open(uint32_t kind) {
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [args indexOfObject:@"--test-out"];
    if (i == NSNotFound || i + 1 >= args.count) fail("missing --test-out");
    logFile = fopen(args[i + 1].fileSystemRepresentation, "w");
    if (!logFile) fail("cannot write the log");
    // As an app's main thread has. Keeps a background shell's work off the efficiency cores.
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    platform = kind;
    fprintf(logFile, "frame,phase,width,offset,first_row,end_row,content_h,passes,owes_frame,presents,drawn_width,glyphs,"
            "encode_ms,gpu_ms,wait_ms,frame_ms\n");
}

void bk_layout_begin(void) {
    if (frame.open) fail("nested frame");
    memset(&frame, 0, sizeof(frame));
    frame.open = true;
    frame.start = CACurrentMediaTime();
}

// In place of a drawable, which a window without a screen does not have, a texture of the same size gets the same commands.
uint32_t bk_layout_present(BkMetalEngine *eng, const BkFrameHeader *hdr,
                           const BkUIInstance *ui, size_t uiCount, const BkCardInstance *cards, size_t cardCount,
                           const BkGlyphInstance *glyphs, size_t glyphCount, const BkCutoutUniforms *cutouts, size_t cutoutCount) {
    double start = CACurrentMediaTime();
    if (!frame.open) fail("present outside a frame");
    if (!bk_metal_render_bench(eng, hdr, ui, uiCount, cards, cardCount, glyphs, glyphCount, cutouts, cutoutCount))
        fail("Metal did not draw");
    BkFrameMetrics m;
    bk_metal_get_metrics(eng, 0, 0, &m);
    if (!m.gpu_timing_valid) fail("no GPU time");
    frame.presents++;
    frame.width += hdr->width_pt;
    frame.glyphs += glyphCount;
    frame.encodeMs += m.cpu_encode_ms;
    frame.gpuMs += m.gpu_exec_ms;
    // An app never waits for the GPU here, nor makes this texture.
    frame.waitMs += (CACurrentMediaTime() - start) * 1000 - m.cpu_encode_ms;
    return 1;
}

void bk_layout_end(uint32_t phase, float width, double offset, uint64_t firstRow, uint64_t endRow,
                   double contentHeight, uint64_t passes, uint32_t owesFrame) {
    double total = (CACurrentMediaTime() - frame.start) * 1000;
    if (!frame.open) fail("end without a frame");
    frame.open = false;
    fprintf(logFile, "%u,%u,%.0f,%.2f,%llu,%llu,%.2f,%llu,%u,%u,%.0f,%zu,%.4f,%.4f,%.4f,%.4f\n",
            frameNumber++, phase, width, offset, firstRow, endRow, contentHeight, passes, owesFrame,
            frame.presents, frame.width, frame.glyphs,
            frame.encodeMs, frame.gpuMs, frame.waitMs, total - frame.waitMs);
}

void bk_layout_close(void) {
    fprintf(logFile, "LAYOUT_PASS\n");
    if (fclose(logFile)) fail("cannot finish the log");
}
