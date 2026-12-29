
// ----------------------------------------------------------------------------
// Zero-Copy Hardware Video Pool (AVPlayer + CVMetalTextureCache -> YCbCr)
// ----------------------------------------------------------------------------

/// Whether the video in that slot may run now. A clip that repeats without end is only something to look at, so it stops
/// with the window. One that plays through once can have sound that somebody listens to.
static BOOL bk_video_runs(BkMetalEngine *eng, uint32_t idx) {
    BkEngineProbe *p = bk_probe(eng); // never looks into `eng`, which can be gone
    return p && p->videoWanted[idx] && !(p->videosSuspended && p->videoLoops[idx]);
}

void bk_metal_suspend_videos(BkMetalEngine *eng, BOOL suspended) {
    BkEngineProbe *p = bk_probe(eng);
    if (!p || p->videosSuspended == suspended) return;
    p->videosSuspended = suspended;
    for (uint32_t i = 0; i < BK_MAX_VIDEOS; i++) {
        if (!eng->videos[i].in_use || !p->videoWanted[i] || !p->videoLoops[i]) continue;
        if (suspended) [eng->videos[i].player pause];
        else [eng->videos[i].player play];
    }
}

uint32_t bk_metal_video_open(BkMetalEngine *eng, const uint8_t *path_or_url, size_t len, uint32_t loop, uint32_t muted) {
    if (!eng || !path_or_url || len == 0) return 0;
    int slotIdx = -1;
    for (int i = 0; i < BK_MAX_VIDEOS; i++) {
        if (!eng->videos[i].in_use) { slotIdx = i; break; }
    }
    if (slotIdx < 0) return 0;

    if (!eng->videoTexCache) {
        CVMetalTextureCacheCreate(kCFAllocatorDefault, NULL, eng->device, NULL, &eng->videoTexCache);
    }
    if (!eng->videoTexCache) return 0;

    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:path_or_url length:len encoding:NSUTF8StringEncoding];
        if (!s || s.length == 0) return 0;
        NSURL *url = ([s hasPrefix:@"http://"] || [s hasPrefix:@"https://"] || [s hasPrefix:@"file://"])
            ? [NSURL URLWithString:s]
            : [NSURL fileURLWithPath:s];
        if (!url) return 0;

        NSDictionary *pbAttrs = @{
            (NSString *)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            (NSString *)kCVPixelBufferMetalCompatibilityKey: @YES,
        };
        AVPlayerItemVideoOutput *output = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:pbAttrs];
        AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
        [item addOutput:output];
        AVPlayer *player = [AVPlayer playerWithPlayerItem:item];
        player.muted = (muted != 0u);
        player.actionAtItemEnd = AVPlayerActionAtItemEndNone;

        id<NSObject> obs = nil;
        if (loop != 0u) {
            __weak AVPlayer *weakPlayer = player;
            obs = [[NSNotificationCenter defaultCenter]
                addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                            object:item
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(NSNotification *note) {
                            (void)note;
                            [weakPlayer seekToTime:kCMTimeZero];
                            if (bk_video_runs(eng, (uint32_t)slotIdx)) [weakPlayer play];
                        }];
        }

        BkVideoSlot *vs = &eng->videos[slotIdx];
        vs->in_use = YES;
        vs->player = player;
        vs->output = output;
        vs->loopObserver = obs;
        vs->texY = nil;
        vs->texCbCr = nil;
        BkEngineProbe *probe = bk_probe(eng);
        if (probe) {
            probe->videoWanted[slotIdx] = YES;
            probe->videoLoops[slotIdx] = loop != 0u;
        }
        if (!probe || bk_video_runs(eng, (uint32_t)slotIdx)) [player play];
        return (uint32_t)(slotIdx + 1);
    }
}

void bk_metal_video_set_playing(BkMetalEngine *eng, uint32_t video_id, uint32_t playing) {
    if (!eng || video_id < 1u || video_id > BK_MAX_VIDEOS) return;
    BkVideoSlot *vs = &eng->videos[video_id - 1u];
    if (!vs->in_use || !vs->player) return;
    BkEngineProbe *probe = bk_probe(eng);
    if (probe) probe->videoWanted[video_id - 1u] = playing != 0u;
    if (!playing) [vs->player pause];
    else if (!probe || bk_video_runs(eng, video_id - 1u)) [vs->player play];
}

void bk_metal_video_close(BkMetalEngine *eng, uint32_t video_id) {
    if (!eng || video_id < 1u || video_id > BK_MAX_VIDEOS) return;
    BkVideoSlot *vs = &eng->videos[video_id - 1u];
    if (!vs->in_use) return;
    if (vs->loopObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:vs->loopObserver];
        vs->loopObserver = nil;
    }
    BkEngineProbe *probe = bk_probe(eng);
    if (probe) probe->videoWanted[video_id - 1u] = NO;
    if (vs->player) [vs->player pause];
    vs->player = nil;
    vs->output = nil;
    vs->texY = nil;
    vs->texCbCr = nil;
    uint32_t curSlot = (eng->ringIdx > 0 ? eng->ringIdx - 1u : 0u) % BK_RING_SLOTS;
    bk_defer_release_cv(eng, curSlot, vs->cvTexY);
    bk_defer_release_cv(eng, curSlot, vs->cvTexCbCr);
    bk_defer_release_cv(eng, curSlot, vs->pixelBuf);
    vs->cvTexY = NULL;
    vs->cvTexCbCr = NULL;
    vs->pixelBuf = NULL;
    vs->in_use = NO;
}
