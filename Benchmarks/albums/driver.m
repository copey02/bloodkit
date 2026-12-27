// Linked only in the temporary benchmark workspace. All probes run on the UI thread.
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <TargetConditionals.h>
#if !TARGET_OS_IPHONE
#import <AppKit/AppKit.h>
#endif
#include "bloodkit_abi.h"

enum { Albums = 320, RetainAll = 0 };
static struct {
    uint32_t request, texture;
    unsigned loads;
    bool seen;
} library[Albums];
static struct {
    unsigned frames, requests, replies, canceled, late, evictions, peakPending, hits, misses;
    double start, hitTime, missTime, replyTime;
} step;
static struct {
    unsigned count, entries, index[Albums];
    uint64_t residentBytes;
    uint32_t bindings[Albums];
    unsigned bound;
    bool waiting;
} grid;
static FILE *logFile;
static NSMutableSet<NSNumber *> *canceled;
static uint64_t window;
static unsigned target, side, pending, visited, lateInGap;
static enum { Forward, Warm, Return } phase;
static bool betweenSteps;

static NSString *argument(NSString *key) {
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    NSUInteger i = [args indexOfObject:key];
    return i != NSNotFound && i + 1 < args.count ? args[i + 1] : nil;
}

static _Noreturn void fail(const char *reason) {
    fprintf(logFile ?: stderr, "ALBUM_FAIL %s target=%u visited=%u pending=%u entries=%u\n",
            reason, target, visited, pending, grid.entries);
    fflush(NULL);
    _Exit(1);
}

void bk_albums_begin(uint64_t handle) {
    if (!logFile) {
        NSString *file = argument(@"--test-out");
        logFile = file ? fopen(file.fileSystemRepresentation, "w") : NULL;
        if (!logFile) fail("missing output");
        side = (unsigned)argument(@"--pics").lastPathComponent.intValue;
        if (side != 128 && side != 256) fail("unexpected image size");
        window = handle;
        step.start = CACurrentMediaTime();
        fprintf(logFile, "phase,target,width,height,scale,frames,visible,visited,requests,replies,canceled,late,evicted,peak_pending,"
                "entries,first_loads,base_pixels,pool_bytes,elapsed_ms,hits,hit_us,misses,miss_us,reply_us\n");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 90 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            fail("timeout");
        });
    }
    if (window != handle || !NSThread.isMainThread) fail("unexpected window or thread");
#if !TARGET_OS_IPHONE
    if (NSApp.isActive) fail("app came to the front");
#endif
    grid.count = 0;
    grid.bound = 0;
    grid.waiting = false;
    step.frames++;
}

void bk_albums_request(uint32_t req, const uint8_t *path, size_t length) {
    if (betweenSteps) fail("new request between steps");
    if (length < 6 || memcmp(path + length - 4, ".png", 4)) fail("unrecognized file");
    unsigned i = 0;
    size_t first = length - 4;
    while (first && path[first - 1] != '/') first--;
    if (first >= length - 4 || length - 4 - first > 3) fail("missing cover number");
    for (size_t j = first; j < length - 4; j++) {
        if (path[j] < '0' || path[j] > '9') fail("unrecognized cover");
        i = i * 10 + path[j] - '0';
    }
    if (i >= Albums) fail("unknown cover number");
    if (!req || library[i].request) fail("duplicate active request");
    library[i].request = req;
    pending++;
    step.peakPending = MAX(step.peakPending, pending);
    step.requests++;
}

static unsigned indexForRequest(uint32_t req) {
    for (unsigned i = 0; i < Albums; i++) if (library[i].request == req) return i;
    fail("unmatched request");
}

void bk_albums_received(uint32_t req, uint32_t texture, float w, float h, double seconds) {
    // A completion already in the event queue can arrive after its request was canceled.
    if (canceled && [canceled containsObject:@(req)]) {
        [canceled removeObject:@(req)];
        if (betweenSteps) lateInGap++;
        else step.late++;
        return;
    }
    unsigned i = indexForRequest(req);
    if (!texture || !pending || library[i].texture || w != side || h != side) fail("bad decode or repeated reply");
    library[i].texture = texture;
    library[i].loads++;
    pending--;
    step.replies++;
    step.replyTime += seconds;
}

void bk_albums_forget(uint32_t req, uint32_t texture) {
    if (betweenSteps) fail("cache change between steps");
    unsigned i = indexForRequest(req);
    if (library[i].texture != texture) fail("wrong texture evicted");
    if (texture) {
        step.evictions++;
    } else {
        // Catalyst can stop asking for an overscan row before the decode finishes.
        if (!pending) fail("unexpected cancellation");
        if (!canceled) canceled = [NSMutableSet new];
        [canceled addObject:@(req)];
        pending--;
        step.canceled++;
    }
    library[i].request = library[i].texture = 0;
}

void bk_albums_lookup(uint64_t index, uint32_t texture, uint64_t entries, uint64_t residentBytes, double seconds) {
    if (index >= Albums || grid.count >= Albums || texture != library[index].texture)
        fail("wrong image returned");
    grid.index[grid.count++] = (unsigned)index;
    grid.entries = (unsigned)entries;
    grid.residentBytes = residentBytes;
    if (texture) {
        step.hits++;
        step.hitTime += seconds;
    } else {
        grid.waiting = true;
        step.misses++;
        step.missTime += seconds;
    }
}

static CGRect rect(BkVec4 v) { return CGRectMake(v.x, v.y, v.z, v.w); }

void bk_albums_bound(uint32_t texture, bool actual) {
    if (!actual) fail("dummy texture bound");
    if (grid.bound >= Albums) fail("too many texture bindings");
    grid.bindings[grid.bound++] = texture;
}

static void advance(unsigned next) {
    betweenSteps = true;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (pending) fail("request between steps");
        target = next;
        memset(&step, 0, sizeof step);
        step.late = lateInGap;
        lateInGap = 0;
        step.start = CACurrentMediaTime();
        betweenSteps = false;
        bk_post_user_message(window, 900, target, (const uint8_t *)"show", 4);
    });
}

// After initial load, a step starts at the wake. It ends at the first Metal submission with
// the target visible, all lookups resolved and each artwork bound to its texture.
void bk_albums_submit(const BkFrameHeader *h, const BkCardInstance *cards, size_t count) {
    double now = CACurrentMediaTime();
    if (betweenSteps || !grid.count || grid.waiting || pending || !count) return;
    CGRect view = CGRectMake(0, 0, h->width_pt * h->backing_scale, h->height_pt * h->backing_scale);
    unsigned found = 0, visible = 0;
    bool showing[Albums] = {false};
    for (size_t n = 0; n < count; n++) {
        const BkCardInstance *c = cards + n;
        if (c->params2.x != 1) continue;
        if (found == grid.count) fail("unexpected artwork");
        unsigned i = grid.index[found++];
        if (!library[i].texture || (uint32_t)lroundf(c->params2.z) != library[i].texture ||
            found > grid.bound || grid.bindings[found - 1] != library[i].texture)
            fail("wrong texture submitted");
        CGRect clip = c->clip_rect.z > 0 ? CGRectIntersection(view, rect(c->clip_rect)) : view;
        CGRect shown = CGRectIntersection(clip, rect(c->rect));
        if (!CGRectIsEmpty(shown) && shown.size.width >= 1 && shown.size.height >= 1) {
            showing[i] = true;
            visible++;
        }
    }
    if (!showing[target]) return;
    if (found != grid.count) fail("missing artwork");
    uint32_t live = 0, resident = 0;
    uint64_t bytes = 0;
    bk_texture_pool_stats(window, &resident, NULL, &bytes);
    for (unsigned i = 0; i < Albums; i++) {
        if (library[i].texture) live++;
        if (showing[i] && !library[i].seen) {
            library[i].seen = true;
            visited++;
        }
    }
    unsigned pixels = live * side * side;
    if (live != grid.entries || resident != live || !bytes || bytes != grid.residentBytes) fail("cache and Metal pool disagree");
    const bool fits = RetainAll || side == 128;
    const unsigned limit = fits ? Albums : 192u;
    if (live > limit || (fits && step.evictions)) fail("cache limit or eviction mismatch");
    const char *name = phase == Forward ? "forward" : phase == Warm ? "warm" : "return";
    fprintf(logFile, "%s,%u,%.1f,%.1f,%.2f,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%llu,%.4f,%u,%.3f,%u,%.3f,%.3f\n",
            name, target, h->width_pt, h->height_pt, h->backing_scale, step.frames, visible, visited,
            step.requests, step.replies, step.canceled, step.late, step.evictions, step.peakPending,
            live, library[0].loads, pixels, (unsigned long long)bytes,
            (now - step.start) * 1e3, step.hits, step.hitTime * 1e6, step.misses, step.missTime * 1e6, step.replyTime * 1e6);
    fflush(logFile);
    if (phase == Forward) {
        for (unsigned i = 0; i < Albums; i++) {
            if (!library[i].seen) { advance(i); return; }
        }
        if (!!library[0].texture != fits || live != limit) fail("wrong limit or eviction order");
        if (showing[240]) fail("window too large for a distinct warm jump");
        phase = Warm;
        advance(240);
    } else if (phase == Warm) {
        if (step.requests || library[240].loads != 1 || showing[0]) fail("invalid warm jump");
        phase = Return;
        advance(0);
    } else {
        if (library[0].loads != (fits ? 1u : 2u) || visited != Albums)
            fail("unexpected first cover load count");
        for (unsigned i = 0; i < Albums; i++) {
            if (showing[i] && library[i].loads != (fits ? 1u : 2u))
                fail("unexpected visible cover load count");
        }
        fprintf(logFile, "ALBUM_PASS\n");
        fflush(logFile);
        _Exit(0);
    }
}
