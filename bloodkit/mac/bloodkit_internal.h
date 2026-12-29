// Internal ObjC/Metal header shared between bloodkit_metal.m and platform host (AppKit on macOS, UIKit on iOS).
#ifndef BLOODKIT_INTERNAL_H
#define BLOODKIT_INTERNAL_H

#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#else
#import <AppKit/AppKit.h>
#endif
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreText/CoreText.h>
#import <CoreGraphics/CoreGraphics.h>
#include "bloodkit_abi.h"

// UTF-8 bytes as an NSString; empty or invalid input becomes @"".
static inline NSString *bk_utf8(const uint8_t *bytes, uint32_t len) {
    if (!bytes || len == 0u) return @"";
    return [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding] ?: @"";
}

static inline NSString *bk_utf8_slice(const uint8_t *bytes, size_t len, uint32_t off, uint32_t slen) {
    if (!bytes || slen == 0u || (size_t)off + (size_t)slen > len) return @"";
    return bk_utf8(bytes + off, slen);
}

#define BK_EVENT_RING_CAP 512
#define BK_EVENT_TEXT_RECENT 1024
#define BK_MAX_WINDOWS    16
#define BK_RING_SLOTS     6

static inline void bk_set_control_value(BkEvent *ev, double value) {
    ev->x = (float)value;
    if (ev->b != BK_NCTL_KIND_DATE_PICKER && ev->b != BK_NCTL_KIND_STEPPER) return;
    // Retain the legacy float value and send its rounding error in two parts.
    double residual = value - (double)ev->x;
    ev->dx = (float)residual;
    ev->dy = (float)(residual - (double)ev->dx);
}

typedef struct BkMetalEngine BkMetalEngine;

typedef struct {
    uint32_t generation;
    bool pressed;
    bool synced;
    bool pending;
} BkAccessoryEvents;

typedef struct {
    __strong NSMutableDictionary<NSNumber *, NSData *> *payloads;
    size_t total_bytes;
    uint64_t poll_gen;
    uint32_t next_id;
    uint32_t recent_head, recent_count;
    uint32_t recent[BK_EVENT_TEXT_RECENT];
    uint64_t recent_gen[BK_EVENT_TEXT_RECENT];
    bool recent_copied[BK_EVENT_TEXT_RECENT];
} BkEventText;

#if TARGET_OS_IPHONE

@interface BKIOSCanvasView : UIView
@property (nonatomic, assign) uint64_t bkHandle;
@property (nonatomic, assign) uint32_t bkSurfaceId;
@property (nonatomic, readonly) CAMetalLayer *metalLayer;
@property (nonatomic, assign) CGRect imeRectPt;
- (void)syncGlassRegions:(const BkGlassRegion *)regions count:(size_t)count;
- (void)setGlassRegionTint:(uint32_t)regionId r:(float)r g:(float)g b:(float)b a:(float)a interactive:(BOOL)interactive;
- (void)setBehindWindowMode:(uint32_t)mode;
- (void)updateA11yNodes:(const BkAxNode *)nodes count:(size_t)count strings:(const uint8_t *)strings len:(size_t)len;
- (uint32_t)axBuildCount;
- (void)requestDisplayLinkWake:(BOOL)immediate;
- (void)setDisplayLinkPaused:(BOOL)paused;
- (BOOL)isDisplayLinkPaused;
- (void)setKeyboardVisible:(BOOL)visible keyboardType:(uint32_t)kbType returnKeyType:(uint32_t)retType;
- (void)syncNativeTextFields:(const BkNativeTextField *)fields count:(size_t)fieldCount
                   occluders:(const BkTextOccluder *)occluders occluderCount:(size_t)occCount
                     strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
- (uint32_t)pollNativeTextField:(uint32_t)fieldId outFlags:(uint32_t *)outFlags outBuf:(uint8_t *)outBuf cap:(size_t)cap;
- (void)setNativeTextFocus:(uint32_t)fieldId focused:(BOOL)focused;
- (BOOL)isNativeTextFocused:(uint32_t)fieldId;
- (BOOL)hasFocusedHostedTextInput;
- (void)syncNativeScrollRegions:(const BkNativeScrollRegion *)regions count:(size_t)regionCount
                      occluders:(const BkTextOccluder *)occluders occluderCount:(size_t)occCount;
- (uint32_t)peekNativeScrollRegion:(uint32_t)scrollId outOffsetY:(double *)outOffsetY
                       outTopY:(double *)outTopY outVelY:(float *)outVelY;
- (uint32_t)pollNativeScrollRegion:(uint32_t)scrollId
                        outOffsetX:(double *)outOffsetX
                        outOffsetY:(double *)outOffsetY
                       outContentY:(double *)outContentY
                           outVelY:(float *)outVelY;
- (void)setNativeScrollOffset:(uint32_t)scrollId offsetX:(double)ox offsetY:(double)oy animated:(BOOL)animated;
- (void)syncHostedBars:(const BkHostedBarsConfig *)cfg
                levels:(const BkHostedNavLevel *)levels levelCount:(size_t)levelCount
               buttons:(const BkHostedBarButton *)buttons buttonCount:(size_t)buttonCount
             menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
                  tabs:(const BkHostedTabItem *)tabs tabCount:(size_t)tabCount
               strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
- (void)getHostedBarsLayout:(BkHostedBarsLayout *)outLayout;
- (void)renderSynchronousLaunchFrame;
- (void)renderSynchronousResumeFrame;
- (void)shutdown;
@end

typedef struct BkWindowSlot {
    BOOL in_use;
    uint64_t handle;
    uint32_t style_mode;
    uint32_t behind_window_mode;
    __strong UIWindow *window;
    __strong BKIOSCanvasView *canvas;
    uint32_t active_photo_req_id;
    __weak NSString *queued_photo_path; // the exact object retained by an unclaimed picker answer
    __strong UIColor *tint;  // app.tint; nil = the accent colour
    __strong NSUndoManager *undo_mgr;
    BkMetalEngine *metal;

    // Event ring + owned text (accessed on main thread)
    BkEvent ev_ring_inline[BK_EVENT_RING_CAP];
    BkEvent *ev_ring;
    uint32_t ev_cap;
    uint32_t ev_head;
    uint32_t ev_tail;
    uint64_t ev_pushed;
    uint64_t ev_polled; // actual deliveries, excluding overflow evictions
    BkAccessoryEvents accessory_events;
    uint64_t ev_seq_inline[BK_EVENT_RING_CAP];
    uint64_t *ev_seq; // push numbers follow their events through interior evictions
    BkEventText ev_text;

    // Viewport dimensions, scale, safe area & keyboard
    float width_pt;
    float height_pt;
    float backing_scale;
    BkEdgeInsets safe_area;
    float keyboard_height_pt;
    uint32_t status_bar_style;
    uint32_t inferred_status_bar_style;
    uint32_t pending_appearance; // 0=unset/auto, 1=dark, 2=light
    BOOL is_headless;
    BOOL force_sync_present;
    BOOL background_tick_active;
    unsigned background_turns_pending; // zero when no continuation is scheduled
    BOOL has_dynamic_glass_motion;
    uint32_t static_glass_frames;
    uint64_t last_glass_hash;
} BkWindowSlot;

#else

@interface BKFlippedView : NSView
@end

static inline NSString *bk_timer_key(uint64_t handle, uint32_t timer_id) {
    return [NSString stringWithFormat:@"%llu:%u", (unsigned long long)handle, timer_id];
}

@interface BKMaterialHostView : BKFlippedView
@end

@interface BKMacScrollHostView : BKFlippedView
@end

@interface BKMacControlHostView : BKFlippedView
@end

@interface BKMacTextHostView : BKFlippedView
@end

@interface BKCanvasView : BKFlippedView <NSTextInputClient>
@property (nonatomic, assign) uint64_t bkHandle;
@property (nonatomic, assign) uint32_t bkSurfaceId;
@property (nonatomic, strong) CALayer *rootLayer;
@property (nonatomic, strong) CAMetalLayer *metalLayer;
@property (nonatomic, strong) BKMaterialHostView *materialHost;
@property (nonatomic, strong) BKMacScrollHostView *scrollHost;
@property (nonatomic, strong) BKMacControlHostView *controlHost;
@property (nonatomic, strong) BKMacTextHostView *textHost;
@property (nonatomic, assign) BOOL bkInLiveResize;
@property (nonatomic, assign) uint32_t currentCursor;
/// What this window's app greyed (1) and checked (2) in the menu bar, by item. All windows share one menu bar.
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSNumber *> *menuFlags;
@property (nonatomic, assign) CGRect imeRectPt;
@property (nonatomic, strong) NSEvent *lastMouseDownEvent;
- (void)syncGlassRegions:(const BkGlassRegion *)regions count:(size_t)count;
- (void)setGlassRegionTint:(uint32_t)regionId r:(float)r g:(float)g b:(float)b a:(float)a interactive:(BOOL)interactive;
- (void)setBehindWindowMode:(uint32_t)mode;
- (void)syncNativeScrollRegions:(const BkNativeScrollRegion *)regions count:(size_t)regionCount
                      occluders:(const BkTextOccluder *)occluders occluderCount:(size_t)occCount;
- (uint32_t)peekNativeScrollRegion:(uint32_t)scrollId outOffsetY:(double *)outOffsetY
                       outTopY:(double *)outTopY outVelY:(float *)outVelY;
- (uint32_t)pollNativeScrollRegion:(uint32_t)scrollId
                        outOffsetX:(double *)outOffsetX
                        outOffsetY:(double *)outOffsetY
                       outContentY:(double *)outContentY
                           outVelY:(float *)outVelY;
- (void)setNativeScrollOffset:(uint32_t)scrollId offsetX:(double)ox offsetY:(double)oy animated:(BOOL)animated;
- (void)syncNativeControls:(const BkNativeControl *)controls count:(size_t)controlCount
                 occluders:(const BkTextOccluder *)occluders occluderCount:(size_t)occCount
                   strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
- (uint32_t)pollNativeControl:(uint32_t)controlId outValue:(double *)outValue;
- (void)syncNativeTextFields:(const BkNativeTextField *)fields count:(size_t)fieldCount
                   occluders:(const BkTextOccluder *)occluders occluderCount:(size_t)occCount
                     strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
- (uint32_t)pollNativeTextField:(uint32_t)fieldId outFlags:(uint32_t *)outFlags outBuf:(uint8_t *)outBuf cap:(size_t)cap;
- (void)setNativeTextFocus:(uint32_t)fieldId focused:(BOOL)focused;
- (BOOL)isNativeTextFocused:(uint32_t)fieldId;
- (void)linkKeyViews;
- (void)revealControlWithKeys;
- (NSView *)keyViewBefore:(NSView *)view;
- (uint32_t)syncPopover:(uint32_t)popoverId open:(BOOL)open
             anchorRect:(CGRect)anchorRect contentSize:(CGSize)contentSize
          preferredEdge:(uint32_t)preferredEdge flags:(uint32_t)flags
                outInfo:(BkSurfaceInfo *)outInfo;
- (void)syncMacToolbar:(const BkMacToolbarConfig *)cfg
                 items:(const BkMacToolbarItem *)items itemCount:(size_t)itemCount
             menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
               strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
- (void)getMacToolbarLayout:(BkMacToolbarLayout *)outLayout;
- (uint32_t)pollMacToolbarItem:(uint32_t)itemId outValue:(double *)outValue;
- (uint32_t)pollMacToolbarSearch:(uint32_t)itemId outFlags:(uint32_t *)outFlags outBuf:(uint8_t *)outBuf cap:(size_t)cap;
- (void)setMacToolbarSearchFocus:(uint32_t)itemId focused:(BOOL)focused;
- (void)syncMacSplit:(const BkMacSplitConfig *)cfg strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
- (void)getMacSplitLayout:(BkMacSplitLayout *)outLayout;
- (void)toggleMacSplitSidebar;
- (void)toggleMacSplitInspector;
- (void)setMacSplitOpenSidebar:(int32_t)sidebarOpen inspector:(int32_t)inspectorOpen animated:(BOOL)animated;
- (BOOL)isSplitViewMoving;
- (void)syncMacSidebar:(const BkMacSidebarConfig *)cfg
                 items:(const BkMacSidebarItem *)items itemCount:(size_t)itemCount
             menuItems:(const BkContextMenuItem *)menuItems menuItemCount:(size_t)menuItemCount
               strings:(const uint8_t *)strings stringsLen:(size_t)stringsLen;
- (void)pollMacSidebar:(BkMacSidebarPoll *)outPoll;
- (void)setPageKeyScrollId:(uint32_t)scrollId;
- (void)moveKeys:(uint32_t)to;
- (void)takeFirstKeys;
- (void)keepKeysOnFocus;
- (void)bindSurface:(uint32_t)surfaceId;
- (BKCanvasView *)activeSurfaceCanvas;
- (void)flushSyncTransaction;
/// AppKit is stepping an animation and each step draws our content itself.
- (BOOL)isStepping;
- (void)updateA11yNodes:(const BkAxNode *)nodes count:(size_t)count strings:(const uint8_t *)strings len:(size_t)len;
- (uint32_t)axBuildCount;
/// The tint, the accent colour, the display or the key window changed: colour the hosted controls again.
- (void)tintChanged;
- (void)requestDisplayLinkWake:(BOOL)immediate;
- (void)setDisplayLinkPaused:(BOOL)paused;
- (void)drawQueuedInNestedLoop;
- (BOOL)isDisplayLinkPaused;
- (BOOL)isPacingHeld;
- (BOOL)waitsForRefresh;
- (BOOL)shouldPaceInputAt:(double)now;
- (void)armPacingHoldAt:(double)now;
- (void)releasePacingHold;
- (void)noteScreenChanged;
- (void)shutdown;
@end

@interface BKWindow : NSWindow
@property (nonatomic, assign) uint64_t bkHandle;
@property (nonatomic, assign) BOOL bkGoesBack; // Shift+Tab is moving the keyboard
@end

typedef struct BkWindowSlot {
    BOOL in_use;
    uint64_t handle;
    uint32_t style_mode;
    uint32_t behind_window_mode;
    __strong BKWindow *window;
    __strong BKCanvasView *canvas;
    __strong NSColor *tint;  // app.tint; nil = the accent colour, which AppKit applies by itself
    __strong NSUndoManager *undo_mgr;
    __strong NSMutableArray<NSString *> *pending_drops; // files dropped on the window or a sidebar row, that the app has not read
    BkMetalEngine *metal;

    // Event ring + owned text (accessed on main thread)
    BkEvent ev_ring_inline[BK_EVENT_RING_CAP];
    BkEvent *ev_ring;
    uint32_t ev_cap;
    uint32_t ev_head;
    uint32_t ev_tail;
    uint64_t ev_pushed;
    uint64_t ev_polled; // actual deliveries, excluding overflow evictions
    BkAccessoryEvents accessory_events;
    BkEventText ev_text;

    // Window dimensions & scale
    float width_pt;
    float height_pt;
    float backing_scale;
    float dpi_reported; // the scale the app last heard of: AppKit's view and window callbacks come in either order
    uint64_t live_app_handle;
    BOOL is_headless;
    BOOL test_background_tick;
    struct BkTestSurfaces *test_surfaces; // headless only: see `bk_test_surface`
    BOOL warned_no_live_tick;
    BOOL awaiting_first_present;
    BOOL no_activate;  // shown without taking focus from the app in front
    BOOL force_sync_present;
    BOOL has_dynamic_glass_motion;
    uint32_t static_glass_frames;
    uint64_t last_glass_hash;
} BkWindowSlot;

/// What the renderer says about a part of the page that its accessibility node (`BkAxNode`, 48 bytes) has no room for.
/// It comes through `bk_context_menu_show_from` with a negative width, as items with these flags.
typedef struct {
    uint32_t id;           // of the node
    uint32_t first, count; // its actions among the note's items
    uint32_t kinds;        // BK_AX_NOTE_*
} BkAxNote;
enum {
    BK_AX_NOTE_ROW   = 1u << 16, // the actions that follow are this row's
    BK_AX_NOTE_LINK  = 1u << 17, // it leads to another page
    BK_AX_NOTE_ERROR = 1u << 18, // the text that says what is wrong with a field
    BK_AX_NOTE_FILE  = 1u << 19, // a selected row's file, for Quick Look
};
_Static_assert(sizeof(BkAxNote) == 16 && sizeof(BkAxNode) == 48, "sizes the accessibility snapshot is built on");

#endif

// Slot lookup & event posting (implemented in bloodkit_appkit.m)
void bk_network_changed(void);
BkWindowSlot *bk_slot_get(uint64_t handle);
void bk_slot_push_event(BkWindowSlot *slot, BkEvent ev);
uint32_t bk_slot_push_text(BkWindowSlot *slot, const uint8_t *bytes, uint32_t len, uint32_t *out_len);
uint32_t bk_slot_push_native_text(BkWindowSlot *slot, const uint8_t *bytes, size_t len, uint32_t *out_len);

// Metal engine lifecycle (implemented in bloodkit_metal.m)
void bk_metal_prepare(void); // starts the pipelines while the app itself still starts
BkMetalEngine *bk_metal_create(CAMetalLayer *layer, BOOL headless);
void bk_metal_destroy(BkMetalEngine *eng);
void bk_metal_set_volatile(BkMetalEngine *eng, BOOL make_volatile);
BOOL     bk_metal_rest_buffers(BkMetalEngine *eng);
void bk_metal_reclaim_memory(BkMetalEngine *eng);
/// iOS refuses all GPU work of an app in the background. What has to be done then waits until the GPU is allowed again.
void bk_metal_allow_gpu(BOOL allowed);
/// Is tiled scroll on in an app whose lists know nothing of it?
BOOL bk_tiled_scroll_is_ignored(void);
void bk_metal_configure_layer(BkMetalEngine *eng, CAMetalLayer *layer);
void bk_metal_update_drawable_size(BkMetalEngine *eng, float w_pt, float h_pt, float scale, BOOL live_resize);
void bk_metal_update_layer_size(BkMetalEngine *eng, CAMetalLayer *layer, float w_pt, float h_pt, float scale, BOOL live_resize);
uint32_t bk_metal_present(BkMetalEngine *eng,
                          BOOL sync_tx,
                          const BkFrameHeader *hdr,
                          const BkUIInstance *ui, size_t ui_count,
                          const BkCardInstance *cards, size_t card_count,
                          const BkGlyphInstance *glyphs, size_t glyph_count,
                          const BkCutoutUniforms *cutouts, size_t cutout_count);
/// Gives back the memory of a Metal layer that has nothing to show but `color`. The next frame shows as usual.
void bk_metal_rest_layer(BkMetalEngine *eng, CAMetalLayer *layer, CGColorRef color);
/// Frees what a finished split view slide or live resize no longer shows.
void bk_metal_trim_step(BkMetalEngine *eng);
#if !TARGET_OS_IPHONE
/// The last successful presentation on this window, including its sheets and popovers.
typedef enum { BK_PRESENT_DRAWABLE, BK_PRESENT_STEP, BK_PRESENT_FLAT } BkPresentPath;
BkPresentPath bk_metal_present_path(BkMetalEngine *eng);
/// Lays a Metal layer over its view. While step surfaces show in its place it stays out of sight.
void bk_metal_fit_layer(BkMetalEngine *eng, CAMetalLayer *layer, CGRect bounds);
/// The layer's sheet or popover is gone. Its last frame stays on screen until the view goes.
void bk_metal_forget_layer(BkMetalEngine *eng, CAMetalLayer *layer);
#endif
uint32_t bk_metal_present_layer(BkMetalEngine *eng,
                                CAMetalLayer *layer,
                                BOOL sync_tx,
                                const BkFrameHeader *hdr,
                                const BkUIInstance *ui, size_t ui_count,
                                const BkCardInstance *cards, size_t card_count,
                                const BkGlyphInstance *glyphs, size_t glyph_count,
                                const BkCutoutUniforms *cutouts, size_t cutout_count);

// Optional per-frame Metal presentation telemetry hook (used only when BKScrollLog is enabled; NULL = zero overhead)
typedef void (*BkMetalPresentHookFn)(uint64_t frame_token, double presented_time, double gpu_ms);
void bk_metal_set_present_hook(BkMetalEngine *eng, BkMetalPresentHookFn fn, uint64_t frame_token, CAMetalLayer *target_layer);
double bk_metal_take_last_wait_ms(BkMetalEngine *eng);

// Scroll frame log sample & summary computation (shared across Metal + UIKit + tile scroll mode)
typedef struct {
    uint32_t seq;
    uint32_t scroll_id;
    double link_timestamp;
    double link_target_timestamp;
    double sample_time;
    double content_offset_y;
    double tick_start_time;
    double cpu_ms;
    double wait_ms;
    double gpu_ms;
    double tile_ms;          // the part of cpu_ms that drew tiles; the rest is the app and its layout
    double presented_time;
    uint8_t has_sample;
    uint8_t has_presented;
    uint8_t has_gpu;
    uint8_t dragging;
    uint8_t decelerating;
} BkScrollFrameSample;

typedef struct {
    uint32_t tile_mode;
    uint32_t tiles_drawn;
    double worst_tile_draw_ms;
    uint32_t tile_missing_frames;
} BkScrollTileStats;

typedef struct {
    uint32_t total_frames;
    uint32_t presented_frames;
    double refresh_hz;
    double refresh_s;
    double duration_s;
    double distance_pt;
    int32_t ref_min;
    int32_t ref_med;
    int32_t ref_max;
    uint32_t ref_changes;
    uint32_t late_frames;
    uint32_t repeated_frames;
    uint32_t dropped_frames;
    double rms_pt;
    double max_err_pt;
    double cpu_med_ms;
    double cpu_max_ms;
    double work_med_ms;
    double work_max_ms;
    double wait_med_ms;
    double wait_max_ms;
    double gpu_med_ms;
    double gpu_max_ms;
    uint32_t over_frames;    // ticks that worked longer than a frame lasts
    double longest_app_ms;   // the longest of all ticks: the app's part and the tiles' part
    double longest_tile_ms;
    uint32_t tile_mode;
    uint32_t tiles_drawn;
    double worst_tile_draw_ms;
    uint32_t tile_missing_frames;
} BkScrollLogSummary;

void bk_scroll_log_compute_stats(const BkScrollFrameSample *samples,
                                 uint32_t count,
                                 double fallback_refresh_s,
                                 const BkScrollTileStats *tiles,
                                 BkScrollLogSummary *out);
/// With tiles there is no drawable that says when it was seen. Core Animation shows what is committed before the link's
/// target at that target, and later commits at the refresh after; of two for the same refresh only the last is seen.
void bk_scroll_log_mark_shown(BkScrollFrameSample *samples, uint32_t count, double fallback_refresh_s);
void bk_scroll_log_record_tile_draw(double draw_ms);
void bk_scroll_log_record_tile_miss(uint32_t missing_or_stale);

// Shared IOSurface Metal Strip-Tile Scroll Pool (implemented in bloodkit_metal.m, used by both AppKit & UIKit)
@interface BKTiledScrollPool : NSObject
@property (nonatomic, assign, readonly) uint64_t lastContentGen;
/// A pass draws the tiles on screen, or else the next row of tiles ahead of the scroll, never both: what is ahead can wait
/// for the next tick, and the tick that has to draw what is on screen has no time for more.
@property (nonatomic, assign) BOOL spreadsPrefetch;
@property (nonatomic, assign, readonly) float tileWidthPt;
@property (nonatomic, assign, readonly) float tileHeightPt;
@property (nonatomic, assign, readonly) uint32_t activeTileCount;
@property (nonatomic, assign, readonly) uint64_t surfaceBytesTotal;
- (instancetype)initWithContainerLayer:(CALayer *)containerLayer;
- (void)setContainerLayer:(CALayer *)containerLayer;
/// Returns bit0 = needsAnyFill, bit1 = hasMissingVisibleTile.
/// Optionally writes the content-Y span `[outDirtyY0, outDirtyY1)` covering all missing/dirty tiles.
- (uint32_t)checkNeedsFillForVisibleRect:(CGRect)visRect
                             contentSize:(CGSize)contentSize
                                   scale:(CGFloat)scale
                                    velX:(float)velX
                                    velY:(float)velY
                              outDirtyY0:(float *)outDirtyY0
                              outDirtyY1:(float *)outDirtyY1;
- (uint32_t)beginPassForVisibleRect:(CGRect)visRect
                        contentSize:(CGSize)contentSize
                              scale:(CGFloat)scale
                               velX:(float)velX
                               velY:(float)velY
                         contentGen:(uint64_t)contentGen
                           tileWPt:(float)tileWPt
                           tileHPt:(float)tileHPt
                             flags:(uint32_t)flags
                           outReqs:(BkScrollTileRequest *)outReqs
                           maxReqs:(uint32_t)maxReqs;
- (uint32_t)commitTileWithEngine:(BkMetalEngine *)eng
                           tileX:(int32_t)tileX
                           tileY:(int32_t)tileY
                      contentGen:(uint64_t)contentGen
                          header:(const BkFrameHeader *)hdr
                              ui:(const BkUIInstance *)ui uiCount:(size_t)uiCount
                           cards:(const BkCardInstance *)cards cardCount:(size_t)cardCount
                          glyphs:(const BkGlyphInstance *)glyphs glyphCount:(size_t)glyphCount
                         cutouts:(const BkCutoutUniforms *)cutouts cutoutCount:(size_t)cutoutCount;
- (void)invalidateRangeY0:(float)y0 y1:(float)y1;
- (void)invalidateAll;
- (void)endPass;
- (void)trimIdleForVisibleRect:(CGRect)visRect contentSize:(CGSize)contentSize;
- (void)clearAll;
- (CGImageRef)copySnapshotCGImageForContentRect:(CGRect)contentRectPt clearBottomPx:(uint32_t)clearBottomPx CF_RETURNS_RETAINED;
@end
uint32_t bk_metal_render_png(BkMetalEngine *eng,
                             const BkFrameHeader *hdr,
                             const BkUIInstance *ui, size_t ui_count,
                             const BkCardInstance *cards, size_t card_count,
                             const BkGlyphInstance *glyphs, size_t glyph_count,
                             const BkCutoutUniforms *cutouts, size_t cutout_count,
                             const char *png_path);
uint32_t bk_metal_render_bench(BkMetalEngine *eng,
                               const BkFrameHeader *hdr,
                               const BkUIInstance *ui, size_t ui_count,
                               const BkCardInstance *cards, size_t card_count,
                               const BkGlyphInstance *glyphs, size_t glyph_count,
                               const BkCutoutUniforms *cutouts, size_t cutout_count);
CGImageRef bk_metal_snapshot_rect_cgimage(BkMetalEngine *eng,
                                          const BkFrameHeader *hdr,
                                          const BkUIInstance *ui, size_t ui_count,
                                          const BkCardInstance *cards, size_t card_count,
                                          const BkGlyphInstance *glyphs, size_t glyph_count,
                                          const BkCutoutUniforms *cutouts, size_t cutout_count,
                                          CGRect crop_rect_pt);
CGImageRef bk_metal_snapshot_row_cgimage(BkMetalEngine *eng,
                                         const BkFrameHeader *hdr,
                                         const BkUIInstance *ui, size_t ui_count,
                                         const BkCardInstance *cards, size_t card_count,
                                         const BkGlyphInstance *glyphs, size_t glyph_count,
                                         CGRect crop_rect_pt,
                                         BOOL keep_bottom_separator);
void bk_metal_get_metrics(BkMetalEngine *eng, uint32_t idle_paused, uint32_t ax_builds, BkFrameMetrics *out);
uint32_t bk_metal_device_name(BkMetalEngine *eng, uint8_t *out_buf, size_t cap);

// CoreText & SF Symbols Atlas (implemented in bloodkit_metal.m)
void bk_metal_atlas_begin_frame(BkMetalEngine *eng);
void bk_metal_atlas_set_scale(BkMetalEngine *eng, float scale);
void bk_metal_text_measure(BkMetalEngine *eng,
                           const uint8_t *text, size_t text_len,
                           float font_size_pt, uint32_t weight, uint32_t mono,
                           float *out_w_pt, float *out_h_pt);
uint32_t bk_metal_text_shape_line(BkMetalEngine *eng,
                                  const uint8_t *text, size_t text_len,
                                  float x_pt, float y_pt,
                                  float font_size_pt, uint32_t weight, uint32_t mono,
                                  float r, float g, float b, float a,
                                  uint32_t vibrancy_mode,
                                  float clip_x, float clip_y, float clip_w, float clip_h,
                                  BkGlyphInstance *out_glyphs, size_t max_glyphs,
                                  float *out_w_pt, float *out_h_pt);
uint32_t bk_metal_symbol_emit(BkMetalEngine *eng,
                              const uint8_t *sym_name, size_t sym_len,
                              float x_pt, float y_pt, float size_pt, uint32_t weight,
                              float r, float g, float b, float a,
                              uint32_t vibrancy_mode,
                              float clip_x, float clip_y, float clip_w, float clip_h,
                              BkGlyphInstance *out_glyph);
uint32_t bk_metal_text_wrap_lines(BkMetalEngine *eng,
                                  const uint8_t *text, size_t text_len,
                                  float max_w_pt, float font_size_pt, uint32_t weight, uint32_t mono,
                                  uint32_t *out_starts, uint32_t *out_ends, size_t max_lines);
uint32_t bk_metal_text_truncate_bytes(BkMetalEngine *eng,
                                      const uint8_t *text, size_t text_len,
                                      float max_w_pt, float font_size_pt, uint32_t weight, uint32_t mono);
uint32_t bk_metal_texture_load_file(BkMetalEngine *eng, const uint8_t *path, size_t path_len, uint32_t *out_w, uint32_t *out_h);
uint32_t bk_metal_texture_load_file_sized(BkMetalEngine *eng, const uint8_t *path, size_t path_len, uint32_t max_px, uint32_t *out_w, uint32_t *out_h);
void     bk_metal_texture_load_file_async(BkMetalEngine *eng, NSString *nsPath, uint32_t max_px,
                                          void (^completion)(id<MTLTexture> tex, uint32_t w, uint32_t h, uint32_t avg_rgb));
void     bk_metal_texture_load_source_async(uint64_t win_handle, uint32_t req_id, BkMetalEngine *eng,
                                            NSString *source, uint32_t max_px,
                                            void (^completion)(id<MTLTexture> tex, uint32_t w, uint32_t h, uint32_t avg_rgb, uint32_t status_code));
void     bk_metal_texture_cancel_request(uint64_t win_handle, uint32_t req_id);
void     bk_metal_texture_cancel_window(uint64_t win_handle);
NSURLCache *bk_shared_image_url_cache(void);
uint32_t bk_metal_texture_register(BkMetalEngine *eng, id<MTLTexture> tex);
uint32_t bk_metal_texture_load_rgba(BkMetalEngine *eng, const uint8_t *rgba, size_t rgba_len, uint32_t w, uint32_t h);
void     bk_metal_texture_release(BkMetalEngine *eng, uint32_t tex_id);
#if TARGET_OS_IPHONE
/// What the full player draws itself with, and the queue all windows share. nil without Metal.
id<MTLRenderPipelineState> bk_metal_now_playing_pipeline(id<MTLCommandQueue> *queue);
#endif
id<MTLTexture> bk_metal_texture(BkMetalEngine *eng, uint32_t tex_id);
CGImageRef bk_texture_copy_cgimage(id<MTLTexture> tex, uint32_t max_px);
CGImageRef bk_metal_texture_copy_cgimage(BkMetalEngine *eng, uint32_t tex_id, uint32_t max_px);
uint32_t bk_metal_texture_version(BkMetalEngine *eng);
void     bk_metal_texture_pool_stats(BkMetalEngine *eng, uint32_t *out_count, uint32_t *out_capacity, uint64_t *out_bytes);
uint32_t bk_metal_video_open(BkMetalEngine *eng, const uint8_t *path_or_url, size_t len, uint32_t loop, uint32_t muted);
void     bk_metal_video_set_playing(BkMetalEngine *eng, uint32_t video_id, uint32_t playing);
void     bk_metal_video_close(BkMetalEngine *eng, uint32_t video_id);

// Shared unbounded growing async queue (implemented in bloodkit_metal.m, used by AppKit & UIKit hosts)
void bk_app_wake_window(uint64_t handle);
void bk_audio_window_destroyed(uint64_t handle);
void bk_async_enqueue_timer(uint64_t handle, uint32_t timer_id);
void bk_async_enqueue_wake(uint64_t handle, uint32_t tag, uint32_t arg, const uint8_t *payload, size_t payload_len);
void bk_async_enqueue_picture(uint64_t handle, NSString *path);
void bk_async_enqueue_panel_paths(uint64_t handle, uint32_t request_id, uint32_t confirmed, NSArray<NSString *> *paths);
#if TARGET_OS_IPHONE
void bk_async_discard_photo(BkWindowSlot *slot);
#endif
void bk_async_purge_window(uint64_t handle);
uint64_t bk_default_window_handle(void); // the key window, or else the first; 0 without one. Main thread only.

#endif // BLOODKIT_INTERNAL_H
