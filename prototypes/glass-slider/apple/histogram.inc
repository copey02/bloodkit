#import <objc/runtime.h>

// Keep 80 source-luminance bins with the original texture. Sampling the decoded
// pixels once also handles a file drop without reading anything back from Metal.
static char bkSliderBins;

static void bk_slider_measure(id<MTLTexture> tex, const uint8_t *rgba, uint32_t w, uint32_t h) {
    float bins[80] = {0}, peak = 1;
    for (uint32_t y = 0; y < 192; ++y) {
        const uint8_t *row = rgba + ((2 * y + 1) * h / 384) * w * 4;
        for (uint32_t x = 0; x < 192; ++x) {
            const uint8_t *p = row + ((2 * x + 1) * w / 384) * 4;
            if (p[3] < 32) continue;
            unsigned luma = (54 * p[0] + 183 * p[1] + 19 * p[2]) >> 8;
            peak = fmaxf(peak, ++bins[(luma * 80) >> 8]);
        }
    }
    for (size_t i = 0; i < 80; ++i) bins[i] = sqrtf(bins[i] / peak);
    NSData *data = [NSData dataWithBytes:bins length:sizeof bins];
    objc_setAssociatedObject(tex, &bkSliderBins, data, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void bk_metal_slider_histogram(BkMetalEngine *eng, uint32_t id, float *out, size_t count) {
    if (!eng || !id || id > BK_MAX_TEXTURES || !out || count < 80) return;
    NSData *data = objc_getAssociatedObject(eng->textures[id - 1], &bkSliderBins);
    if (data.length == 80 * sizeof(float)) memcpy(out, data.bytes, data.length);
}
