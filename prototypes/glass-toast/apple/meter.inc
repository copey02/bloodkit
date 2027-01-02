#import <objc/runtime.h>

// Keep the reading with the decoded photo. Replacing or evicting the
// texture also discards the meter. No render-target reads during a drag.
static char bk_toast_meter_key;
enum { BK_TOAST_CELLS = 128 };

static void bk_toast_meter(id<MTLTexture> tex, const uint8_t *rgba, uint32_t w, uint32_t h) {
    if (!tex || !rgba || !w || !h) return;
    const uint32_t side = BK_TOAST_CELLS;
    NSMutableData *table = [NSMutableData dataWithLength:side * side];
    uint8_t *cells = table.mutableBytes;
    if (!cells) return;
    // Four by four stratified samples per cell, in premultiplied sRGB.
    for (uint32_t y = 0; y < side; y++) {
        for (uint32_t x = 0; x < side; x++) {
            uint32_t sum = 0;
            for (uint32_t j = 1; j < 8; j += 2) {
                size_t row = (size_t)(y * 8 + j) * h / (side * 8);
                for (uint32_t i = 1; i < 8; i += 2) {
                    size_t col = (size_t)(x * 8 + i) * w / (side * 8);
                    const uint8_t *p = rgba + 4 * (row * w + col);
                    sum += 54 * p[0] + 183 * p[1] + 19 * p[2];
                }
            }
            cells[y * side + x] = (sum + 2048) / 4096;
        }
    }
    objc_setAssociatedObject(tex, &bk_toast_meter_key, table, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static int bk_toast_cell(float uv) {
    return (int)fminf(BK_TOAST_CELLS - 1, fmaxf(0, uv * BK_TOAST_CELLS));
}

float bk_metal_toast_luma(BkMetalEngine *eng, uint32_t tex_id, float u, float v, float du, float dv) {
    if (!eng || !tex_id || tex_id > BK_MAX_TEXTURES) return -1;
    id<MTLTexture> texture = eng->textures[tex_id - 1];
    if (!texture) return -1;
    NSData *table = objc_getAssociatedObject(texture, &bk_toast_meter_key);
    const uint8_t *cells = table.bytes;
    if (!cells) return -1;
    uint32_t total = 0;
    for (int j = -1; j <= 1; j++) {
        int y = bk_toast_cell(v + j * 0.17f * dv);
        for (int i = -4; i <= 4; i++) {
            int x = bk_toast_cell(u + i * 0.095f * du);
            total += cells[y * BK_TOAST_CELLS + x];
        }
    }
    return total / (27.0f * 255.0f);
}
