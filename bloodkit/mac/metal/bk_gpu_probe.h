// What the renderer did lately and why: a ring of the last 120 frames of each window with the reasons a cached Liquid Glass
// scene was drawn anew, and process-wide counts. Written by the CPU while it encodes: no GPU counters, no GPU work, and
// nothing in `BkFrameMetrics`, whose 72 bytes Blood mirrors.
//
// `bloodkit_metal.m` defines BK_GPU_PROBE_IMPLEMENTATION and holds the state. Main thread only, as the engine itself.
#ifndef BK_GPU_PROBE_H
#define BK_GPU_PROBE_H

#include "../bloodkit_internal.h"

/// Why a frame could not use the scene and blur of the one before. A frame can have several reasons.
typedef enum {
    BK_SCENE_REUSED          = 0u,
    // Seen by comparing the parts of the scene's key
    BK_SCENE_FIRST           = 1u << 0,  // nothing was cached yet
    BK_SCENE_SURFACE         = 1u << 1,  // another layer of the window: a sheet or a popover
    BK_SCENE_SIZE            = 1u << 2,
    BK_SCENE_BLUR_MIPS       = 1u << 3,  // this one needs a wider blur
    BK_SCENE_BACKGROUND_VIDEO = 1u << 4,
    BK_SCENE_ATLAS_RESET     = 1u << 5,
    BK_SCENE_APPEARANCE      = 1u << 6,  // light or dark, scale, era
    BK_SCENE_STAGE_3D        = 1u << 7,
    BK_SCENE_LIQUID_FIELD    = 1u << 8,
    BK_SCENE_BACKDROP        = 1u << 9,
    BK_SCENE_LAYER_0         = 1u << 10, // shapes, cards or glyphs of that layer
    BK_SCENE_LAYER_1         = 1u << 11,
    BK_SCENE_LAYER_2         = 1u << 12,
    // The places that throw the scene away
    BK_SCENE_TARGETS         = 1u << 16, // 02: the offscreen targets are new
    BK_SCENE_GPU_ERROR       = 1u << 17, // 03: a frame failed on the GPU
    BK_SCENE_VOLATILE        = 1u << 18, // 03: the window rested or was hidden, so macOS could take the memory
    BK_SCENE_RECLAIMED       = 1u << 19, // 03: memory pressure
    BK_SCENE_PNG_ERROR       = 1u << 20, // 06: a picture of the window failed on the GPU
    BK_SCENE_BENCH_ERROR     = 1u << 21, // 06: a benchmark frame failed on the GPU
    BK_SCENE_TEXTURE_ADDED   = 1u << 22, // 09
    BK_SCENE_TEXTURE_REMOVED = 1u << 23, // 10
} BkSceneCause;

/// How a frame was drawn.
typedef enum {
    BK_PROBE_FLAT = 0,    // one solid colour, no drawable
    BK_PROBE_SINGLE_PASS, // no glass, nothing to cache
    BK_PROBE_SCENE_HIT,   // glass over the cached scene
    BK_PROBE_SCENE_MISS,  // glass, and the scene and its blur were drawn anew
} BkProbePath;

/// The parts of the scene's hash, to tell which of them changed.
typedef struct {
    uint64_t surface;
    uint64_t texture_version;
    uint64_t stage_3d;
    uint64_t liquid_field;
    uint64_t backdrop;
    uint64_t layer[3];
    uint32_t px_w, px_h;
    uint32_t atlas_resets;
    uint32_t appearance;
    uint32_t blur_mips;
    uint32_t has_background_video;
} BkSceneKey;

typedef struct {
    uint64_t seq;     // 1 for the first frame of the window
    double time;      // CACurrentMediaTime
    uint32_t causes;  // BkSceneCause, 0 unless `path` is BK_PROBE_SCENE_MISS
    uint32_t path;    // BkProbePath
    uint32_t draws;
    float cpu_ms;
    float gpu_ms;     // 0 until the GPU is done and the frame's buffers are used again
} BkProbeFrame;

enum { BK_PROBE_FRAMES = 120 };

/// Counts since the process began, over all windows.
typedef struct {
    uint64_t frames;           // shown on a layer. Tiles and offscreen pictures aren't frames.
    uint64_t gpu_submissions;  // command buffers of all kinds
    uint64_t wakes;            // calls that make a window's GPU memory permanent again
    uint64_t wakes_refused;    // of a window that nobody sees
    uint64_t presents_refused;
} BkProbeTotals;

/// Copies the last frames of a window, the oldest first, and returns how many.
uint32_t bk_gpu_probe_copy_frames(BkMetalEngine *eng, BkProbeFrame *out, uint32_t cap);
void bk_gpu_probe_totals(BkProbeTotals *out);
/// Lets the host say that nothing of the window shows: covered, in the Dock, hidden with the app, or the display sleeps.
/// While `hidden` answers YES the engine keeps its memory up for grabs and gives the GPU nothing to do.
void bk_metal_watch_visibility(BkMetalEngine *eng, BOOL (*hidden)(uint64_t handle), uint64_t handle);
/// Stops the clips that repeat in a window that nobody sees, and starts those again that the app still wants to play.
void bk_metal_suspend_videos(BkMetalEngine *eng, BOOL suspended);

#ifdef BK_GPU_PROBE_IMPLEMENTATION

typedef struct {
    const BkMetalEngine *eng;
    BOOL (*hidden)(uint64_t handle);
    uint64_t handle;
    BkProbeFrame frames[BK_PROBE_FRAMES];
    uint64_t seq;
    uint64_t slotSeq[BK_RING_SLOTS]; // the frame whose command buffer lies in that slot
    BkSceneKey key;                  // of the cached scene
    BOOL hasKey;
    uint32_t pending;                // causes that no part of the key shows
    uint64_t texturesAdded;          // since the cached scene
    uint32_t causes;                 // of the frame that is being encoded
    uint32_t path;
    BOOL videosSuspended;
    BOOL videoWanted[BK_MAX_VIDEOS]; // by the app
    BOOL videoLoops[BK_MAX_VIDEOS];
} BkEngineProbe;

static BkEngineProbe *g_probes[64];
static BkProbeTotals g_probeTotals;

static BkEngineProbe *bk_probe(const BkMetalEngine *eng) {
    for (int i = 0; eng && i < 64; i++) {
        if (g_probes[i] && g_probes[i]->eng == eng) return g_probes[i];
    }
    return NULL;
}

static void bk_probe_open(const BkMetalEngine *eng) {
    for (int i = 0; i < 64; i++) {
        if (g_probes[i]) continue;
        g_probes[i] = calloc(1, sizeof(BkEngineProbe));
        if (g_probes[i]) g_probes[i]->eng = eng;
        return;
    }
}

static void bk_probe_close(const BkMetalEngine *eng) {
    for (int i = 0; i < 64; i++) {
        if (!g_probes[i] || g_probes[i]->eng != eng) continue;
        free(g_probes[i]);
        g_probes[i] = NULL;
    }
}

static BOOL bk_engine_is_hidden(const BkMetalEngine *eng) {
    BkEngineProbe *p = bk_probe(eng);
    return p && p->hidden && p->hidden(p->handle);
}

/// Next to each `sceneCacheValid = NO`.
static void bk_probe_scene_lost(const BkMetalEngine *eng, BkSceneCause cause) {
    BkEngineProbe *p = bk_probe(eng);
    if (!p) return;
    p->pending |= (uint32_t)cause;
    if (cause == BK_SCENE_TEXTURE_ADDED) p->texturesAdded++;
}

/// A frame with glass draws its scene anew: what is different from the cached one?
static uint32_t bk_probe_scene_causes(BkEngineProbe *p, const BkSceneKey *k) {
    uint32_t c = p->pending;
    if (!p->hasKey) c |= BK_SCENE_FIRST;
    else {
        const BkSceneKey *o = &p->key;
        if (k->surface != o->surface) c |= BK_SCENE_SURFACE;
        if (k->px_w != o->px_w || k->px_h != o->px_h) c |= BK_SCENE_SIZE;
        if (k->blur_mips > o->blur_mips) c |= BK_SCENE_BLUR_MIPS;
        if (k->atlas_resets != o->atlas_resets) c |= BK_SCENE_ATLAS_RESET;
        if (k->appearance != o->appearance) c |= BK_SCENE_APPEARANCE;
        if (k->stage_3d != o->stage_3d) c |= BK_SCENE_STAGE_3D;
        if (k->liquid_field != o->liquid_field) c |= BK_SCENE_LIQUID_FIELD;
        if (k->backdrop != o->backdrop) c |= BK_SCENE_BACKDROP;
        for (int l = 0; l < 3; l++) {
            if (k->layer[l] != o->layer[l]) c |= BK_SCENE_LAYER_0 << l;
        }
        // Each texture that comes or goes is a version, and those that came were counted.
        if (k->texture_version - o->texture_version > p->texturesAdded) c |= BK_SCENE_TEXTURE_REMOVED;
    }
    if (k->has_background_video) c |= BK_SCENE_BACKGROUND_VIDEO;
    return c;
}

static void bk_probe_note_scene(const BkMetalEngine *eng, const BkSceneKey *key, BOOL reused) {
    BkEngineProbe *p = bk_probe(eng);
    if (!p) return;
    p->path = reused ? BK_PROBE_SCENE_HIT : BK_PROBE_SCENE_MISS;
    p->causes = reused ? BK_SCENE_REUSED : bk_probe_scene_causes(p, key);
    if (reused) return;
    p->key = *key;
    p->hasKey = YES;
    p->pending = 0u;
    p->texturesAdded = 0u;
}

/// `slot` is that of the command buffer, or -1 for a frame without one.
static void bk_probe_note_frame(const BkMetalEngine *eng, int slot, uint32_t draws, double cpu_ms) {
    g_probeTotals.frames++;
    BkEngineProbe *p = bk_probe(eng);
    if (!p) return;
    BkProbeFrame *f = &p->frames[p->seq % BK_PROBE_FRAMES];
    *f = (BkProbeFrame){.seq = ++p->seq, .time = CACurrentMediaTime(), .causes = p->causes,
                        .path = slot < 0 ? BK_PROBE_FLAT : p->path, .draws = draws, .cpu_ms = (float)cpu_ms};
    if (slot < 0) f->causes = BK_SCENE_REUSED;
    else p->slotSeq[slot] = f->seq;
}

static void bk_probe_note_gpu(const BkMetalEngine *eng, uint32_t slot, double gpu_ms) {
    BkEngineProbe *p = bk_probe(eng);
    if (!p || p->slotSeq[slot] == 0u) return;
    BkProbeFrame *f = &p->frames[(p->slotSeq[slot] - 1u) % BK_PROBE_FRAMES];
    if (f->seq == p->slotSeq[slot]) f->gpu_ms = (float)gpu_ms;
    p->slotSeq[slot] = 0u;
}

uint32_t bk_gpu_probe_copy_frames(BkMetalEngine *eng, BkProbeFrame *out, uint32_t cap) {
    BkEngineProbe *p = bk_probe(eng);
    if (!p || !out) return 0u;
    uint64_t n = p->seq < BK_PROBE_FRAMES ? p->seq : BK_PROBE_FRAMES;
    if (n > cap) n = cap;
    for (uint64_t i = 0; i < n; i++) out[i] = p->frames[(p->seq - n + i) % BK_PROBE_FRAMES];
    return (uint32_t)n;
}

void bk_gpu_probe_totals(BkProbeTotals *out) {
    if (out) *out = g_probeTotals;
}

void bk_metal_watch_visibility(BkMetalEngine *eng, BOOL (*hidden)(uint64_t handle), uint64_t handle) {
    BkEngineProbe *p = bk_probe(eng);
    if (!p) return;
    p->hidden = hidden;
    p->handle = handle;
}

#endif
#endif
