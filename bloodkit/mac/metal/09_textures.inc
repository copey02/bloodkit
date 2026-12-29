
// ----------------------------------------------------------------------------
// Image Texture Pool (PNG/JPEG/HEIC/WebP & Raw RGBA -> Mipmapped MTLTexture)
// ----------------------------------------------------------------------------

static uint64_t bk_metal_texture_byte_size(id<MTLTexture> tex) {
    if (!tex) return 0;
    uint64_t total = 0;
    NSUInteger mw = tex.width;
    NSUInteger mh = tex.height;
    NSUInteger levels = tex.mipmapLevelCount;
    if (levels == 0) levels = 1;
    for (NSUInteger l = 0; l < levels; l++) {
        total += (uint64_t)mw * (uint64_t)mh * 4ULL;
        if (mw > 1) mw >>= 1;
        if (mh > 1) mh >>= 1;
    }
    return total;
}

static uint32_t bk_metal_alloc_texture_slot(BkMetalEngine *eng, id<MTLTexture> tex) {
    if (!eng || !tex) return 0;
    uint32_t start = eng->textureAllocCursor % BK_MAX_TEXTURES;
    for (uint32_t step = 0; step < BK_MAX_TEXTURES; step++) {
        uint32_t idx = (start + step) % BK_MAX_TEXTURES;
        if (!eng->textures[idx]) {
            uint64_t bytes = bk_metal_texture_byte_size(tex);
            eng->textures[idx] = tex;
            eng->textureBytes[idx] = bytes;
            eng->textureCount++;
            eng->textureBytesTotal += bytes;
            eng->textureAllocCursor = (idx + 1u) % BK_MAX_TEXTURES;
            eng->textureVersion++;
            eng->sceneCacheValid = NO;
            bk_probe_scene_lost(eng, BK_SCENE_TEXTURE_ADDED);
            return idx + 1u;
        }
    }
    return 0;
}

/// The pictures that came in while the app was in the background, with the queue for their smaller sizes.
static NSMapTable<id<MTLTexture>, id<MTLCommandQueue>> *g_mipsOwed;
static BOOL g_gpuForbidden;

static void bk_metal_generate_mipmaps(id<MTLCommandQueue> queue, id<MTLTexture> tex, void (^done)(void)) {
    if (!queue || !tex || tex.mipmapLevelCount <= 1) {
        if (done) done();
        return;
    }
    BOOL owed;
    @synchronized (MTLTextureDescriptor.class) {
        owed = g_gpuForbidden;
        if (owed) [g_mipsOwed setObject:queue forKey:tex];
    }
    if (owed) {
        if (done) done();
        return;
    }
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    if (!cb) {
        if (done) done();
        return;
    }
    cb.label = @"BloodKit.GenMipmaps";
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    [blit generateMipmapsForTexture:tex];
    [blit endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> b) {
        if (b.error) { // the app left the screen in between
            @synchronized (MTLTextureDescriptor.class) { [g_mipsOwed setObject:queue forKey:tex]; }
        }
        if (done) done();
    }];
    [cb commit];
}

void bk_metal_allow_gpu(BOOL allowed) {
    NSMapTable<id<MTLTexture>, id<MTLCommandQueue>> *owed = nil;
    @synchronized (MTLTextureDescriptor.class) {
        if (allowed) {
            owed = g_mipsOwed;
            g_mipsOwed = nil;
        } else if (!g_mipsOwed) {
            g_mipsOwed = [NSMapTable weakToStrongObjectsMapTable]; // a picture that was let go needs nothing
        }
        g_gpuForbidden = !allowed;
    }
    for (id<MTLTexture> tex in owed) bk_metal_generate_mipmaps([owed objectForKey:tex], tex, nil);
}

static id<MTLTexture> bk_metal_upload_rgba_texture(id<MTLDevice> dev, const uint8_t *rgba, uint32_t w, uint32_t h) {
    if (!dev || !rgba || w == 0 || h == 0 || w > 8192 || h > 8192) return nil;
    BOOL useMips = (w > 1u || h > 1u);
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                    width:w
                                                                                   height:h
                                                                                mipmapped:useMips];
    desc.storageMode = MTLStorageModeShared;
    desc.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> tex = [dev newTextureWithDescriptor:desc];
    if (!tex) return nil;
    tex.label = @"BloodKit.ImageTexture";
    [tex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:rgba bytesPerRow:(NSUInteger)w * 4];
    return tex;
}

static uint32_t bk_compute_dominant_rgb(const uint8_t *rgba, uint32_t w, uint32_t h) {
    if (!rgba || w == 0 || h == 0) return 0u;
    uint32_t stepX = (w > 48u) ? (w / 48u) : 1u;
    uint32_t stepY = (h > 48u) ? (h / 48u) : 1u;

    // 24-bucket HSV hue histogram (15 deg/bucket) avoids muddy averages on multi-color covers
    // (e.g. blue sky + peach ground, or red + blue) by returning the strongest hue bucket's own color.
    double bW[24] = {0};
    double bR[24] = {0};
    double bG[24] = {0};
    double bB[24] = {0};
    double chromW = 0.0;
    double rawR = 0.0, rawG = 0.0, rawB = 0.0, rawCnt = 0.0;

    for (uint32_t y = 0; y < h; y += stepY) {
        const uint8_t *row = rgba + (size_t)y * (size_t)w * 4;
        for (uint32_t x = 0; x < w; x += stepX) {
            const uint8_t *p = row + (size_t)x * 4;
            uint32_t a = p[3];
            if (a < 32u) continue;
            double invA = 255.0 / (double)a;
            double r = fmin(255.0, (double)p[0] * invA);
            double g = fmin(255.0, (double)p[1] * invA);
            double b = fmin(255.0, (double)p[2] * invA);
            rawR += r; rawG += g; rawB += b; rawCnt += 1.0;

            double mx = fmax(r, fmax(g, b));
            double mn = fmin(r, fmin(g, b));
            double delta = mx - mn;
            double val = mx / 255.0;
            double sat = (mx > 1.0) ? (delta / mx) : 0.0;

            // Exclude near-black, near-white, and near-gray pixels from chromatic hue buckets
            if (sat < 0.14 || val < 0.10 || (val > 0.96 && sat < 0.22) || delta < 1.0) continue;

            double hue = 0.0;
            if (mx == r) {
                hue = 60.0 * fmod((g - b) / delta, 6.0);
            } else if (mx == g) {
                hue = 60.0 * (((b - r) / delta) + 2.0);
            } else {
                hue = 60.0 * (((r - g) / delta) + 4.0);
            }
            if (hue < 0.0) hue += 360.0;
            int bucket = (int)floor(hue / 15.0) % 24;
            if (bucket < 0) bucket += 24;

            // Favor vivid mid-tone hues over dark shadows or washed-out highlights
            double midTone = 1.0 - fabs(val - 0.62) * 0.75;
            if (midTone < 0.35) midTone = 0.35;
            double wt = (0.35 + sat * sat * 2.0) * midTone;

            bW[bucket] += wt;
            bR[bucket] += r * wt;
            bG[bucket] += g * wt;
            bB[bucket] += b * wt;
            chromW += wt;
        }
    }
    if (rawCnt <= 0.0) return 0u;

    double fr = rawR / rawCnt;
    double fg = rawG / rawCnt;
    double fb = rawB / rawCnt;

    if (chromW > rawCnt * 0.03) {
        int best = -1;
        double bestScore = -1.0;
        for (int i = 0; i < 24; i++) {
            if (bW[i] <= 0.0) continue;
            int prev = (i + 23) % 24;
            int next = (i + 1) % 24;
            double score = bW[i] + 0.25 * (bW[prev] + bW[next]);
            if (score > bestScore) {
                bestScore = score;
                best = i;
            }
        }
        if (best >= 0 && bW[best] > 0.001) {
            fr = bR[best] / bW[best];
            fg = bG[best] / bW[best];
            fb = bB[best] / bW[best];
        }
    }

    uint32_t ur = (uint32_t)fmax(0.0, fmin(255.0, round(fr)));
    uint32_t ug = (uint32_t)fmax(0.0, fmin(255.0, round(fg)));
    uint32_t ub = (uint32_t)fmax(0.0, fmin(255.0, round(fb)));
    return 0xFF000000u | (ur << 16) | (ug << 8) | ub;
}

/// The longest side to decode a picture to. `max_px` is that side, or with a width in its upper half the box the picture is to
/// fill: a wide or tall one then needs a longer side, as only a part of it shows.
static uint32_t bk_decode_long_side(CGImageSourceRef src, uint32_t max_px) {
    if (max_px == 0) return 8192u;
    uint32_t boxW = max_px >> 16, boxH = max_px & 0xFFFFu;
    if (boxW == 0) return max_px > 8192u ? 8192u : max_px;
    if (boxH == 0) boxH = boxW;
    NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    double w = [p[(__bridge id)kCGImagePropertyPixelWidth] doubleValue], h = [p[(__bridge id)kCGImagePropertyPixelHeight] doubleValue];
    if (w < 1.0 || h < 1.0) return boxW > boxH ? boxW : boxH;
    if ([p[(__bridge id)kCGImagePropertyOrientation] intValue] >= 5) { double t = w; w = h; h = t; } // lies on its side
    double side = ceil(fmax(w, h) * fmax(boxW / w, boxH / h));
    return side > 4096.0 ? 4096u : (uint32_t)side; // a mere strip stays soft rather than fill the memory
}

static id<MTLTexture> bk_metal_decode_cgimagesource_to_texture(id<MTLDevice> dev, CGImageSourceRef src, uint32_t max_px, uint32_t *out_w, uint32_t *out_h, uint32_t *out_avg_rgb) {
    if (!dev || !src) return nil;
    // Reject truncated/incomplete JPEGs & corrupt image payloads cleanly instead of half-grey garbage (#18)
    CGImageSourceStatus srcStatus = CGImageSourceGetStatus(src);
    if (srcStatus != kCGImageStatusComplete || CGImageSourceGetCount(src) == 0) return nil;
    CGImageSourceStatus imgStatus = CGImageSourceGetStatusAtIndex(src, 0);
    if (imgStatus != kCGImageStatusComplete) return nil;

    uint32_t effMax = bk_decode_long_side(src, max_px);
    // Apply EXIF orientation automatically and downsample directly inside ImageIO
    NSDictionary *thumbOpts = @{
        (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @(effMax),
        (__bridge id)kCGImageSourceShouldCacheImmediately: @YES, // here, on the decode queue
    };
    CGImageRef img = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)thumbOpts);
    if (!img) return nil; // never the whole picture instead: one photo takes 50 to 200 MB

    uint32_t w = (uint32_t)CGImageGetWidth(img);
    uint32_t h = (uint32_t)CGImageGetHeight(img);
    if (w == 0 || h == 0 || w > 8192u || h > 8192u) {
        CGImageRelease(img);
        return nil;
    }

    size_t bytes = (size_t)w * (size_t)h * 4;
    uint8_t *rgba = (uint8_t *)calloc(1, bytes);
    if (!rgba) {
        CGImageRelease(img);
        return nil;
    }
    // The layers we draw to are sRGB, so convert here. Values kept in Display P3 would be read as sRGB and look duller.
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!cs) cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef cg = CGBitmapContextCreate(rgba, w, h, 8, (size_t)w * 4, cs,
                                            kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (cg) {
        CGContextDrawImage(cg, CGRectMake(0, 0, w, h), img);
        CGContextRelease(cg);
    }
    CGImageRelease(img);

    uint32_t avgRgb = out_avg_rgb ? bk_compute_dominant_rgb(rgba, w, h) : 0u;
    id<MTLTexture> tex = bk_metal_upload_rgba_texture(dev, rgba, w, h);
    free(rgba);
    if (tex) {
        if (out_w) *out_w = w;
        if (out_h) *out_h = h;
        if (out_avg_rgb) *out_avg_rgb = avgRgb;
    }
    return tex;
}

typedef enum { BK_JPEG_BAD = 0, BK_JPEG_NO_END, BK_JPEG_OK } BkJpegState;

/// Whether a JPEG runs to its end mark, stops inside its picture data, or is broken. Any other format is left to ImageIO.
static BkJpegState bk_jpeg_state(const uint8_t *bytes, size_t len) {
    if (!bytes || len < 4) return BK_JPEG_BAD;
    // Only validate JPEG SOI streams; non-JPEG formats (PNG/HEIC/WebP/GIF) pass through to ImageIO
    if (bytes[0] != 0xFF || bytes[1] != 0xD8) return BK_JPEG_OK;
    size_t pos = 2;
    while (pos < len) {
        if (bytes[pos] != 0xFF) return BK_JPEG_BAD;
        while (pos < len && bytes[pos] == 0xFF) pos++;
        if (pos >= len) return BK_JPEG_BAD;
        uint8_t marker = bytes[pos++];
        if (marker == 0xD9) return BK_JPEG_OK; // EOI
        if (marker == 0x00 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) {
            continue;
        }
        if (pos + 2 > len) return BK_JPEG_BAD;
        uint16_t segLen = (uint16_t)(((uint16_t)bytes[pos] << 8) | (uint16_t)bytes[pos + 1]);
        if (segLen < 2 || pos + (size_t)segLen > len) return BK_JPEG_BAD;
        pos += (size_t)segLen;
        if (marker == 0xDA) {
            // Entropy-coded scan data: scan until next marker (skipping stuffed 0xFF 0x00 and RST0..RST7)
            BOOL resumedMarker = NO;
            while (pos < len) {
                if (bytes[pos] != 0xFF) {
                    pos++;
                    continue;
                }
                size_t ffPos = pos;
                while (pos < len && bytes[pos] == 0xFF) pos++;
                if (pos >= len) return BK_JPEG_NO_END;
                uint8_t next = bytes[pos];
                if (next == 0x00 || (next >= 0xD0 && next <= 0xD7)) {
                    pos++;
                    continue;
                }
                if (next == 0xD9) return BK_JPEG_OK; // EOI
                // Valid markers that may follow an entropy scan (progressive JPEG / DHT / DQT / DNL / DRI / APPn / COM)
                if (next == 0xC4 || next == 0xDA || next == 0xDB || next == 0xDC || next == 0xDD ||
                    next == 0xFE || (next >= 0xE0 && next <= 0xEF)) {
                    pos = ffPos;
                    resumedMarker = YES;
                    break;
                }
                // Illegal marker byte inside scan -> corrupt / garbage payload (#18)
                return BK_JPEG_BAD;
            }
            if (!resumedMarker) return BK_JPEG_NO_END;
        }
    }
    return BK_JPEG_BAD;
}

/// The bytes stay ours: ImageIO keeps no decoded copy of a picture that becomes a texture anyway.
static CGImageSourceRef bk_image_source(NSData *data) {
    NSDictionary *opts = @{(__bridge id)kCGImageSourceShouldCache: @NO};
    return CGImageSourceCreateWithData((__bridge CFDataRef)data, (__bridge CFDictionaryRef)opts);
}

/// Whether a JPEG ends in the plain grey that ImageIO puts where data is missing. An eighth of the size gives each 8 x 8
/// block one pixel, which the decoder reads straight from the file: a photo of 12 MP takes under 1 MB, not 48.
static BOOL bk_jpeg_lacks_its_end(NSData *data) {
    CGImageSourceRef src = bk_image_source(data);
    if (!src) return YES;
    NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    double side = fmax([p[(__bridge id)kCGImagePropertyPixelWidth] doubleValue], [p[(__bridge id)kCGImagePropertyPixelHeight] doubleValue]);
    NSDictionary *opts = @{
        (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @(fmax(8.0, ceil(side / 8.0))),
        (__bridge id)kCGImageSourceShouldCacheImmediately: @YES,
    };
    CGImageRef img = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (!img) return YES;
    // The last 2 x 2 blocks: what one unit of a photo with halved colour holds. A single grey one can be the picture itself.
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    size_t bw = w < 2 ? w : 2, bh = h < 2 ? h : 2;
    uint8_t px[2 * 2 * 4] = {0};
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cg = CGBitmapContextCreate(px, bw, bh, 8, 2 * 4, cs, kCGBitmapByteOrder32Big | (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(cs);
    BOOL grey = cg != NULL;
    if (cg) {
        CGContextDrawImage(cg, CGRectMake(-(CGFloat)(w - bw), 0.0, (CGFloat)w, (CGFloat)h), img);
        CGContextRelease(cg);
    }
    CGImageRelease(img);
    for (size_t y = 0; y < bh; y++) {
        for (size_t i = 0; i < bw * 4; i++) {
            if (i % 4 != 3 && abs((int)px[y * 8 + i] - 128) > 2) grey = NO;
        }
    }
    return grey;
}

/// The data to decode, or nil for a broken picture. Some cameras and encoders leave out the end mark of a JPEG. So does
/// a download that broke off, but that one lacks its last block too.
static NSData *bk_complete_image_data(NSData *data) {
    BkJpegState state = bk_jpeg_state((const uint8_t *)data.bytes, data.length);
    if (state == BK_JPEG_OK) return data;
    if (state == BK_JPEG_BAD) return nil;
    NSMutableData *ended = [NSMutableData dataWithData:data];
    if (((const uint8_t *)data.bytes)[data.length - 1] == 0xFF) ended.length -= 1;
    const uint8_t end[2] = { 0xFF, 0xD9 };
    [ended appendBytes:end length:2];
    return bk_jpeg_lacks_its_end(ended) ? nil : ended;
}

static id<MTLTexture> bk_metal_decode_file_to_texture(id<MTLDevice> dev, NSString *nsPath, uint32_t max_px, uint32_t *out_w, uint32_t *out_h, uint32_t *out_avg_rgb) {
    if (out_w) *out_w = 0;
    if (out_h) *out_h = 0;
    if (out_avg_rgb) *out_avg_rgb = 0;
    if (!dev || !nsPath || nsPath.length == 0) return nil;
    @autoreleasepool {
        // Look at a JPEG's own marks first: ImageIO fills what is missing with grey (#18)
        // A file somebody still writes to is copied: one that gets shorter under a mapping ends the app
        struct stat st;
        BOOL settled = stat(nsPath.fileSystemRepresentation, &st) == 0 && fabs(difftime(time(NULL), st.st_mtimespec.tv_sec)) > 10.0;
        NSData *mapped = [NSData dataWithContentsOfFile:nsPath options:settled ? NSDataReadingMappedIfSafe : 0 error:nil];
        if (!mapped || mapped.length < 4) return nil;
        mapped = bk_complete_image_data(mapped);
        if (!mapped) return nil;
        CGImageSourceRef src = bk_image_source(mapped);
        if (!src) return nil;
        id<MTLTexture> tex = bk_metal_decode_cgimagesource_to_texture(dev, src, max_px, out_w, out_h, out_avg_rgb);
        CFRelease(src);
        return tex;
    }
}

static id<MTLTexture> bk_metal_decode_data_to_texture(id<MTLDevice> dev, NSData *data, uint32_t max_px, uint32_t *out_w, uint32_t *out_h, uint32_t *out_avg_rgb) {
    if (out_w) *out_w = 0;
    if (out_h) *out_h = 0;
    if (out_avg_rgb) *out_avg_rgb = 0;
    if (!dev || !data || data.length < 4) return nil;
    @autoreleasepool {
        data = bk_complete_image_data(data);
        if (!data) return nil;
        CGImageSourceRef src = bk_image_source(data);
        if (!src) return nil;
        id<MTLTexture> tex = bk_metal_decode_cgimagesource_to_texture(dev, src, max_px, out_w, out_h, out_avg_rgb);
        CFRelease(src);
        return tex;
    }
}

uint32_t bk_metal_texture_register(BkMetalEngine *eng, id<MTLTexture> tex) {
    return bk_metal_alloc_texture_slot(eng, tex);
}

uint32_t bk_metal_texture_load_rgba(BkMetalEngine *eng, const uint8_t *rgba, size_t rgba_len, uint32_t w, uint32_t h) {
    if (!eng || !eng->device || !rgba || w == 0 || h == 0 || w > 8192 || h > 8192) return 0;
    size_t needed = (size_t)w * (size_t)h * 4;
    if (rgba_len < needed) return 0;

    id<MTLTexture> tex = bk_metal_upload_rgba_texture(eng->device, rgba, w, h);
    if (!tex) return 0;
    bk_metal_generate_mipmaps(eng->queue, tex, nil);
    return bk_metal_alloc_texture_slot(eng, tex);
}

uint32_t bk_metal_texture_load_file_sized(BkMetalEngine *eng, const uint8_t *path, size_t path_len, uint32_t max_px, uint32_t *out_w, uint32_t *out_h) {
    if (out_w) *out_w = 0;
    if (out_h) *out_h = 0;
    if (!eng || !eng->device || !path || path_len == 0) return 0;

    @autoreleasepool {
        NSString *nsPath = [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding];
        if (!nsPath || nsPath.length == 0) return 0;
        uint32_t w = 0, h = 0;
        id<MTLTexture> tex = bk_metal_decode_file_to_texture(eng->device, nsPath, max_px, &w, &h, NULL);
        if (!tex) return 0;
        bk_metal_generate_mipmaps(eng->queue, tex, nil);
        uint32_t texId = bk_metal_alloc_texture_slot(eng, tex);
        if (texId != 0) {
            if (out_w) *out_w = w;
            if (out_h) *out_h = h;
        }
        return texId;
    }
}

uint32_t bk_metal_texture_load_file(BkMetalEngine *eng, const uint8_t *path, size_t path_len, uint32_t *out_w, uint32_t *out_h) {
    return bk_metal_texture_load_file_sized(eng, path, path_len, 8192u, out_w, out_h);
}

static dispatch_queue_t bk_metal_decode_queue(void) {
    static dispatch_queue_t q = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_USER_INITIATED, 0);
        q = dispatch_queue_create("com.bloodkit.texture.decode", attr);
    });
    return q;
}

static dispatch_semaphore_t bk_metal_decode_sem(void) {
    static dispatch_semaphore_t sem = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sem = dispatch_semaphore_create(4);
    });
    return sem;
}

#import <stdatomic.h>

static const uint64_t BK_IMAGE_HTTP_MAX_BYTES = 20ULL * 1024ULL * 1024ULL;
static const NSUInteger BK_IMAGE_HTTP_MAX_CONCURRENT = 6;

NSURLCache *bk_shared_image_url_cache(void) {
    static NSURLCache *cache = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray<NSURL *> *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory
                                                                          inDomains:NSUserDomainMask];
        // Without a sandbox every app has the same caches folder, so go into this app's own
        NSString *app = NSBundle.mainBundle.bundleIdentifier ?: NSProcessInfo.processInfo.processName;
        NSURL *dir = [[caches.firstObject URLByAppendingPathComponent:app isDirectory:YES]
                      URLByAppendingPathComponent:@"BloodKitImages" isDirectory:YES];
        if (dir) {
            [[NSFileManager defaultManager] createDirectoryAtURL:dir
                                     withIntermediateDirectories:YES
                                                      attributes:nil
                                                           error:nil];
        }
        // 32 MB RAM + 512 MB disk cache (5% single-entry limit = 25.6 MB > 20 MB cap) (#10)
        cache = [[NSURLCache alloc] initWithMemoryCapacity:(32 * 1024 * 1024)
                                              diskCapacity:(512 * 1024 * 1024)
                                              directoryURL:dir];
    });
    return cache;
}
