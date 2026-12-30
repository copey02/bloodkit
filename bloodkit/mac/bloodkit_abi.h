// BloodKit C23 / Objective-C / Metal 3.1 Host ABI
// Every GPU struct is 16-byte aligned and matches bloodkit/shaders/liquid_glass.metal
// and bloodkit/src/gpu.blood bit-for-bit.

#ifndef BLOODKIT_ABI_H
#define BLOODKIT_ABI_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// ----------------------------------------------------------------------------
// GPU POD Structs (exact 1:1 layout with shaders/liquid_glass.metal)
// ----------------------------------------------------------------------------

typedef struct { float x, y; } BkVec2;
typedef struct { float x, y, z, w; } BkVec4;

typedef struct {
    BkVec2 resolution;
    float time;
    float light_mode;
    float style;       // 0=Solid, 1=Contours, 2=Aurora, 3=VividPrism
    float intensity;
    float pad0;
    float pad1;
    BkVec4 base_color;
    BkVec4 accent_a;
    BkVec4 accent_b;
} BkBackdropUniforms;
_Static_assert(sizeof(BkBackdropUniforms) == 80, "BkBackdropUniforms must be 80 bytes");

// The edge a scroll pocket blurs. Only BK_POCKET_EDGE_TOP is encoded until the shader reads `edge` and `area`.
enum {
    BK_POCKET_EDGE_TOP    = 0,
    BK_POCKET_EDGE_BOTTOM = 1,
    BK_POCKET_EDGE_LEFT   = 2,
    BK_POCKET_EDGE_RIGHT  = 3,
    BK_POCKET_EDGE_HALO   = 4, // a soft ring around `area`, for glass that floats over content
    BK_POCKET_MAX         = 4, // pockets in one frame
};

// The first 64 bytes are what the shader has always read. A top pocket needs nothing after them.
typedef struct {
    BkVec2 resolution;
    BkVec2 uv_scale;
    BkVec2 bounds_x;
    float cutoff_pt;
    float mask_sigma_pt;
    float backing_scale;
    float intensity;
    float is_light_mode;
    float edge;        // BK_POCKET_EDGE_*
    BkVec4 tint_color;
    BkVec4 area;       // x, y, w, h in points: the band of a side or bottom pocket, or the glass a halo surrounds
    float radius_pt;   // corner radius of a halo's glass
    float pad0;
    float pad1;
    float pad2;
} BkScrollEdgePocketUniforms;
_Static_assert(sizeof(BkScrollEdgePocketUniforms) == 96, "BkScrollEdgePocketUniforms must be 96 bytes");

typedef struct {
    BkVec4 rect;       // x, y, w, h in px
    BkVec2 resolution; // viewport px
    float radius_px;
    float opacity;
} BkCutoutUniforms;
_Static_assert(sizeof(BkCutoutUniforms) == 32, "BkCutoutUniforms must be 32 bytes");

typedef struct {
    BkVec4 meta;        // x: count (0..10), y: smoothKPt, z: frost (0..1), w: rippleCount (0..3)
    BkVec4 shapes[10];  // cx, cy, halfW, halfH (pt)
    BkVec4 radii[10];   // radiusPt, sinA, cosA, jiggleScale
    BkVec4 ripples[3];  // xy: centerPt, z: age, w: amplitude
    BkVec4 style;       // x: lightMode, y: time, z: chromaStrength, w: shadowStrength
} BkLiquidFieldUniforms;
_Static_assert(sizeof(BkLiquidFieldUniforms) == 400, "BkLiquidFieldUniforms must be 400 bytes");

typedef struct {
    BkVec4 rect;
    BkVec4 clip_rect;
    BkVec4 fill_color;
    BkVec4 fill_color_bottom;
    BkVec4 border_color;
    BkVec4 params0; // radiusPx, borderWidthPx, mode (0..10), opacity
    BkVec4 params1; // lightMode, glassStrength/gradAxis/sigma, time, backingScale
    BkVec4 params2;
    BkVec4 params3;
    BkVec4 params4;
    BkVec4 xform;   // pivotPx.xy, sinA, cosA
} BkUIInstance;
_Static_assert(sizeof(BkUIInstance) == 176, "BkUIInstance must be 176 bytes");

typedef struct {
    BkVec4 rect;
    BkVec4 clip_rect;
    BkVec4 uv_rect;
    BkVec4 border_color;
    BkVec4 tint_color;
    BkVec4 params0; // cornerRadiusPx, borderWidthPx, hoverAmount, opacity
    BkVec4 params1; // tiltNormX, tiltNormY, liftScale, shadowStrength
    BkVec4 params2; // mediaMode (0=shimmer, 1=rgba, 2=ycbcr, 3=proceduralArt), mediaFade, artSeed, time
    BkVec4 params3; // captionBlurHeightPx, scrimStrength, shimmerActive, backingScale
    BkVec4 params4; // videoFade, selectionRingWidthPx, dimAmount, maxTiltRad
    BkVec4 xform;   // pivotPx.xy, sinA, cosA
} BkCardInstance;
_Static_assert(sizeof(BkCardInstance) == 176, "BkCardInstance must be 176 bytes");

typedef struct {
    BkVec4 rect;      // x, y, w, h in px
    BkVec4 uv_rect;   // u0, v0, u1, v1
    BkVec4 color;     // straight RGBA
    BkVec4 clip_rect; // x, y, w, h in px (w <= 0 disables)
    BkVec4 flags;     // x=isColorGlyph, y=isR8Mono, z=vibrancyMode (0=alpha, 1=plusLighter, 2=plusDarker), w=pageIndex
    BkVec4 xform;     // pivotPx.xy, sinA, cosA
} BkGlyphInstance;
_Static_assert(sizeof(BkGlyphInstance) == 96, "BkGlyphInstance must be 96 bytes");

// ----------------------------------------------------------------------------
// Per-Region Behind-Window NSGlassEffectView / NSVisualEffectView Sync
// ----------------------------------------------------------------------------

typedef struct {
    float x;
    float y;
    float w;
    float h;
    float radius_pt;
    float alpha;
    uint32_t style; // 0=Regular NSGlassEffectView, 1=Clear NSGlassEffectView, 2=Sidebar VE, 3=HUD VE
    uint32_t id;
} BkGlassRegion;
_Static_assert(sizeof(BkGlassRegion) == 32, "BkGlassRegion must be 32 bytes");

// ----------------------------------------------------------------------------
// Lazy Accessibility Node Projection
// ----------------------------------------------------------------------------

enum {
    BK_AX_FLAG_DISABLED      = 1u << 0,
    BK_AX_FLAG_SELECTED      = 1u << 1,
    BK_AX_FLAG_FOCUSED       = 1u << 2,
    BK_AX_FLAG_NATIVE_HOSTED = 1u << 3,
    BK_AX_FLAG_ROW           = 1u << 4, // the frame is the row's, not the control's, and the control may be scrolled out of sight
    BK_AX_FLAG_HAS_MENU      = 1u << 5, // VoiceOver can open the row's menu
    BK_AX_FLAG_PRESS_ROW     = 1u << 6, // iOS: a whole row that is pressed as one, so it turns grey under the finger
    BK_AX_FLAG_ROW_ABOVE     = 1u << 7, // its card goes on above it, also when no node says so
    BK_AX_FLAG_ROW_BELOW     = 1u << 8,
    BK_AX_FLAG_ERROR         = 1u << 9,
    BK_AX_FLAG_SELECTABLE    = 1u << 10, // iOS: text that a long press selects
    BK_AX_FLAG_DRAGS         = 1u << 11, // iOS: a finger moves something here, so no gesture of the system's begins on it
    BK_AX_ROLE_LINK          = 17,
};

typedef struct {
    float x;
    float y;
    float w;
    float h;
    uint32_t id;
    uint32_t role;      // 0=Group, 1=Button, 2=CheckBox, 3=Switch, 4=Radio, 5=Slider, 6=TextField, 7=TextArea, 8=Tab, 9=PopUp, 10=Stepper, 11=Progress, 12=List, 13=StaticText, 14=Toolbar, 15=Row, 16=Heading
    uint32_t flags;     // bit0=disabled, bit1=selected/checked, bit2=focused, bit3=native_hosted (UIKit UITextField/UITextView), bit4=has a context menu
    uint32_t label_off;
    uint32_t label_len;
    uint32_t val_off;
    uint32_t val_len;
    int32_t  z_index;   // Effective hit-test z_order (matches ctx_hit_test for accessibilityHitTest:)
} BkAxNode;
_Static_assert(sizeof(BkAxNode) == 48, "BkAxNode must be 48 bytes");

// ----------------------------------------------------------------------------
// Frame Submission & Telemetry
// ----------------------------------------------------------------------------

enum {
    BK_LAYER_BASE_CHROME   = 0,
    BK_LAYER_CARDS         = 1,
    BK_LAYER_CARD_OVERLAYS = 2,
    BK_LAYER_GLASS_CHROME  = 3,
    BK_LAYER_PROMOTED_CARD = 4,
    BK_LAYER_OVERLAY       = 5,
    BK_LAYER_COUNT         = 6,
};

enum {
    BK_FRAME_NEEDS_BLUR    = 1u << 0,
    BK_FRAME_SCROLL_POCKET = 1u << 1,
    BK_FRAME_SYNC_TX       = 1u << 2,
    BK_FRAME_OFFSCREEN     = 1u << 3,
    BK_FRAME_DRAW_BACKDROP = 1u << 4,
    BK_FRAME_STAGE_3D      = 1u << 5,
    BK_FRAME_BLUR_MIPS_SHIFT = 8u,   // 3 bits (0 = all 6 mips, 1..6 = exact mip count)
    BK_FRAME_BLUR_MIPS_MASK  = 7u << 8u,
};

typedef struct {
    float width_pt;
    float height_pt;
    float backing_scale;
    float time;
    float is_light_mode;
    float era_progress; // 5.0 = 2026/27 Liquid Glass .. 0.0 = 1984 System 1
    float era_timeline; // 1.0 = macOS, 0.0 = iOS
    uint32_t flags;

    BkBackdropUniforms backdrop;
    BkScrollEdgePocketUniforms pockets[BK_POCKET_MAX]; // `pocket_count` of them, with BK_FRAME_SCROLL_POCKET set
    BkLiquidFieldUniforms liquid_field;
    BkVec4 stage_3d[3];

    uint32_t ui_layer_offset[6];
    uint32_t ui_layer_count[6];
    uint32_t card_layer_offset[6];
    uint32_t card_layer_count[6];
    uint32_t glyph_layer_offset[6];
    uint32_t glyph_layer_count[6];
    uint32_t cutout_count;
    uint32_t glass_region_count;
    uint32_t pocket_count;
} BkFrameHeader;
_Static_assert(sizeof(BkFrameHeader) == 1100, "BkFrameHeader must be 1100 bytes");

typedef struct {
    double cpu_encode_ms;
    double gpu_exec_ms;
    double fps;
    double rss_mb;
    double footprint_mb;
    uint32_t draw_calls;
    uint32_t cached_glyphs;
    uint32_t target_allocs;
    uint32_t idle_suspended;
    uint32_t gpu_timing_valid;
    uint32_t ax_build_count;
    uint32_t pad;
    uint32_t pad2;
} BkFrameMetrics;
_Static_assert(sizeof(BkFrameMetrics) == 72, "BkFrameMetrics must be 72 bytes");

// ----------------------------------------------------------------------------
// Events, System Preferences & Native Menus
// ----------------------------------------------------------------------------

enum {
    BK_EV_NONE               = 0,
    BK_EV_MOUSE_MOVE         = 1,
    BK_EV_MOUSE_DOWN         = 2,
    BK_EV_MOUSE_UP           = 3,
    BK_EV_MOUSE_DRAGGED      = 4,
    BK_EV_RIGHT_MOUSE_DOWN   = 5,
    BK_EV_RIGHT_MOUSE_UP     = 6,
    BK_EV_MOUSE_EXITED       = 7,
    BK_EV_SCROLL             = 8,
    BK_EV_MAGNIFY            = 9,
    BK_EV_ROTATE             = 10,
    BK_EV_KEY_DOWN           = 11,
    BK_EV_KEY_UP             = 12,
    BK_EV_IME_INSERT         = 13,
    BK_EV_IME_MARKED         = 14,
    BK_EV_IME_COMMAND        = 15,
    BK_EV_RESIZE             = 16,
    BK_EV_FOCUS_CHANGED      = 17,
    BK_EV_APPEARANCE_CHANGED = 18,
    BK_EV_MENU_ACTION        = 19,
    BK_EV_CLOSE_REQUESTED    = 20,
    BK_EV_FRAME_TICK         = 21,
    BK_EV_FILE_DROP          = 22,
    BK_EV_AX_PRESS           = 23,
    BK_EV_OPEN_URL           = 24,
    BK_EV_REOPEN             = 25,
    BK_EV_DPI_CHANGED        = 26,
    BK_EV_WAKE               = 27,
    BK_EV_COLOR_CHANGED      = 28,
    // iOS / iPadOS / Touch / Mobile Lifecycle events
    BK_EV_TOUCH_BEGAN        = 29,
    BK_EV_TOUCH_MOVED        = 30,
    BK_EV_TOUCH_ENDED        = 31,
    BK_EV_TOUCH_CANCELLED    = 32,
    BK_EV_SAFE_AREA_CHANGED  = 33,
    BK_EV_KEYBOARD_CHANGED   = 34,
    BK_EV_STATUS_BAR_TAP     = 35,
    BK_EV_MEMORY_WARNING     = 36,
    BK_EV_LIFECYCLE          = 37, // a: 0=active, 1=resignActive, 2=background, 3=foreground. macOS: only 2=hidden, 3=unhidden
    BK_EV_PINCH              = 38, // x/y=centerPt, dx=normDelta, dy=scale, a: 0=began, 1=changed, 2=ended
    BK_EV_BIOMETRIC_RESULT   = 39, // a: 1=authenticated, 0=failed/cancelled
    BK_EV_ALERT_RESULT       = 40, // a: 1=confirmed/OK, 0=cancelled; b: request_id
    BK_EV_AX_INCREMENT       = 41, // a: ax_id (VoiceOver slider increment)
    BK_EV_AX_DECREMENT       = 42, // a: ax_id (VoiceOver slider decrement)
    BK_EV_PANEL_RESULT       = 43, // a: 1=confirmed, 0=cancelled; b: request_id; text_off/len: chosen path(s) separated by '\n'
    BK_EV_TEXTURE_LOADED     = 44, // a: tex_id (0=failed), b: request_id, x: width_px, y: height_px, c: 1=ok/0=failed, d: window_id
    BK_EV_LAYOUT_REGIONS_CHANGED = 45, // a: vertical_bar_edge (0=unspecified, 1=leading, 2=trailing), b: occlusion_count, c: division_count
    // Native text events carry the field hash in a, revision in c, source surface in d and full UTF-8 text in text_off/len.
    BK_EV_NATIVE_TEXT_CHANGED   = 46, // b: flags (bit0=multiline)
    BK_EV_NATIVE_TEXT_SUBMITTED = 47, // b: return_key_type
    BK_EV_NATIVE_TEXT_FOCUSED   = 48, // a: field_id_hash, b: 1=focused / 0=blurred
    BK_EV_HOSTED_TAB_SELECTED     = 49, // a: tab_index, b: bit0=search_tab, bit1=reselected
    BK_EV_HOSTED_NAV_ACTION       = 50, // a: action_id (or new_depth on back pop), b: 0=bar_button, 1=menu_item, 2=back_pop
    BK_EV_HOSTED_ACCESSORY_TAP    = 51, // a: button_id (0=body, 1=btn1, 2=btn2; more on the Mac, see BkMacAccessoryPlayer), c: button generation. Mac a=3 drags to x (0..1), b: 1=let go
    // a: control ID hash, b: BK_NCTL_KIND_*, d: surface, y: tracking.
    // c: switch 0/1, segmented/menu index, or color 0xAARRGGBB (including clear).
    // For steppers c is the rounded nonnegative value on UIKit, increment flag on AppKit.
    // x: slider/stepper value and legacy float value for other controls.
    // Date/time: add x + dx + dy in double precision for Unix epoch seconds.
    BK_EV_NATIVE_CONTROL_CHANGED  = 52,
    BK_EV_HOSTED_SEARCH_CHANGED   = 53, // a: nav_level, b: is_active (0/1), text_off/len: live UTF-8 search query
    BK_EV_HOSTED_SEARCH_SUBMITTED = 54, // a: nav_level, text_off/len: submitted UTF-8 search query
    BK_EV_SWIPE_ACTION            = 55, // a: row_id_hash, b: action_id_hash, c: combined_id_hash, d: surface_id, text_off/len: "${row_id}_${action_id}"
    BK_EV_MEDIA_COMMAND           = 56, // a: BK_MEDIA_EV_*, x: seek position in seconds (when a==BK_MEDIA_EV_SEEK)
    BK_EV_SMART_MAGNIFY           = 57, // macOS trackpad two-finger double-tap smart zoom at (x, y)
    BK_EV_TRACKPAD_SWIPE          = 58, // macOS trackpad 3-finger swipe with (dx, dy) direction
    BK_EV_NET_PROGRESS            = 59, // NSURLSession progress (a=req_id, b=http_status, x=progress_01, dx=rx, dy=expected)
    BK_EV_NET_DONE                = 60, // NSURLSession finished (a=req_id, b=http_status, c=BK_NET_DONE/FAILED/CANCELLED)
    BK_EV_UNDO                    = 61, // NSUndoManager triggered undo/redo (a=action_id, b=0 undo / 1 redo, d=window_handle)
    BK_EV_SIGNIFICANT_TIME_CHANGE = 62, // Local calendar day, clock, or time zone changed
    BK_EV_SHEET_DISMISS_ATTEMPT   = 63, // User tried to swipe-dismiss a sheet with BK_SHEET_DISMISS_DISABLED (a=sheet_id, d=surface_id)
    BK_EV_NOTIFY_AUTH             = 64, // UNUserNotificationCenter permission result (a=1 authorized / 0 refused, b=request_id)
    BK_EV_KEYS_MOVED              = 68, // The page got the keyboard (a=1) or lost it (a=0) to the sidebar or a field; b=0 direct, 1 by Tab, 2 by Shift+Tab
    BK_EV_AX_SHOW_MENU            = 65, // a: ax_id (VoiceOver's Show Menu, on a node with a context menu)
    BK_EV_COVER_DISMISSED         = 71, // Hosted full-window Now Playing cover closed via Close button or Escape
    BK_EV_SHEET_ACTION            = 72, // Mac form button or Escape (a=sheet_id, b=BK_SURFACE_*, d=surface)
    BK_EV_NOW_PLAYING             = 73, // The iPhone's full player (a=BK_NOW_*, b=item id, c=option index, x=seconds, d=surface, mods=generation, or track for a seek)
    BK_EV_TEXT_SELECT             = 74, // iOS: a long press on selectable text (a=1 began, 2 moved, 3 lifted, x, y, d=surface)
    BK_EV_REPEAT_TICK             = 69, // Native repeating timer fired (a=timer_id, d=window_handle)
    BK_EV_TIMER_FIRED             = 70, // One-shot cancellable timer fired (a=timer_id, d=window_handle)
    BK_EV_USER_MSG                = 66, // Thread-safe background wake message (a=tag_or_key_hash, b=arg, d=window_handle, text=UTF-8 payload)
    BK_EV_SETTINGS_PANE           = 75, // macOS: a pane of the Settings window's toolbar was clicked (a=index, d=window_handle)
    BK_EV_ROW_REORDERED           = 67, // Native drag-to-reorder or VoiceOver move (a=col_id_hash, b=from_idx, c=to_idx, d=window_handle/surface_id)
};

enum {
    BK_MOD_SHIFT = 1u << 0,
    BK_MOD_CTRL  = 1u << 1,
    BK_MOD_ALT   = 1u << 2,
    BK_MOD_CMD   = 1u << 3,
};

enum {
    BK_IME_CMD_NONE            = 0,
    BK_IME_CMD_LEFT            = 1,
    BK_IME_CMD_RIGHT           = 2,
    BK_IME_CMD_UP              = 3,
    BK_IME_CMD_DOWN            = 4,
    BK_IME_CMD_LEFT_SELECT     = 5,
    BK_IME_CMD_RIGHT_SELECT    = 6,
    BK_IME_CMD_UP_SELECT       = 7,
    BK_IME_CMD_DOWN_SELECT     = 8,
    BK_IME_CMD_LINE_START      = 9,
    BK_IME_CMD_LINE_END        = 10,
    BK_IME_CMD_DOC_START       = 11,
    BK_IME_CMD_DOC_END         = 12,
    BK_IME_CMD_DELETE_BACKWARD = 13,
    BK_IME_CMD_DELETE_FORWARD  = 14,
    BK_IME_CMD_NEWLINE         = 15,
    BK_IME_CMD_TAB             = 16,
    BK_IME_CMD_BACKTAB         = 17,
    BK_IME_CMD_ESCAPE          = 18,
    BK_IME_CMD_SELECT_ALL      = 19,
    BK_IME_CMD_COPY            = 20,
    BK_IME_CMD_CUT             = 21,
    BK_IME_CMD_PASTE           = 22,
    BK_IME_CMD_UNDO            = 23,
    BK_IME_CMD_REDO            = 24,
    BK_IME_CMD_WORD_LEFT       = 25,
    BK_IME_CMD_WORD_RIGHT      = 26,
    BK_IME_CMD_DELETE_WORD     = 27,
};

typedef struct {
    uint32_t kind;
    // BK_EV_HOSTED_TAB_SELECTED and BK_EV_HOSTED_NAV_ACTION with b == 2 carry owner_token.
    // Zero retains positional selection (a) and legacy untagged Back.
    uint32_t mods;
    uint32_t a;       // keycode / clickCount / menu_item_id / ime_cmd / phase
    uint32_t b;       // repeat / momentum_phase / text_slot / is_dark
    float x;          // pt X (or width_pt on resize)
    float y;          // pt Y (or height_pt on resize)
    float dx;         // scroll dx / backing_scale / dt
    float dy;         // scroll dy / magnification / time_s
    uint32_t c;       // precise_scroll / reduce_transparency / is_primary_touch
    uint32_t d;       // increase_contrast / window_id
    uint32_t text_off;
    uint32_t text_len;
    double timestamp_s; // Exact 64-bit monotonic event timestamp (CACurrentMediaTime / NSEvent / UITouch)
} BkEvent;
_Static_assert(sizeof(BkEvent) == 56, "BkEvent must be 56 bytes");

typedef struct {
    uint32_t is_dark;
    uint32_t reduce_transparency;
    uint32_t increase_contrast;
    uint32_t reduce_motion;
    uint32_t diff_without_color;
    uint32_t is_active;
    float accent_r;
    float accent_g;
    float accent_b;
    float backing_scale;
    uint32_t layout_rtl;
} BkSystemPrefs;
_Static_assert(sizeof(BkSystemPrefs) == 44, "BkSystemPrefs must be 44 bytes");

typedef struct {
    uint32_t item_id;
    uint32_t flags;   // bit0=separator, bit1=disabled, bit2=checked, bit3=destructive, bit4=tab-separated "title\tsymbol", bit5=submenu_begin, bit6=submenu_end
    uint32_t title_off;
    uint32_t title_len;
} BkContextMenuItem;

enum {
    BK_EDITMENU_LIGHT_MODE = 1, BK_EDITMENU_OCCLUDED = 2, BK_EDITMENU_SHOW_SYSTEM = 4,
    BK_EDITMENU_EDITABLE = 8, BK_EDITMENU_CAN_COPY = 16, BK_EDITMENU_CAN_SELECT_ALL = 32
};
typedef struct {
    uint32_t region_id, flags;
    float x, y, w, h, source_x, source_y;
    uint32_t arrow;
    int32_t z_index;
    uint32_t item_off, item_count, reserved[4];
} BkEditMenuRegion;
_Static_assert(sizeof(BkEditMenuRegion) == 64, "BkEditMenuRegion");
void bk_edit_menu_regions_sync(uint64_t handle, const BkEditMenuRegion *regions, size_t count,
    const BkContextMenuItem *items, size_t item_count, const uint8_t *strings, size_t len);
uint32_t bk_edit_menu_presented_id(uint64_t handle);

typedef struct {
    float x, y, w, h;
    uint32_t row_id, file, payload_off, payload_len;
} BkIOSDragRegion;
void bk_ios_drag_sync(uint64_t handle, const BkIOSDragRegion *regions, size_t count, const uint8_t *strings, size_t len);

enum { BK_CMD_DISABLED = 1, BK_CMD_CHECKED = 2, BK_CMD_NOT_TYPING = 4, BK_CMD_TAB = 8, BK_CMD_BACK = 16 };
typedef struct {
    uint32_t action_id, mods, flags, owner;
    uint32_t title_off, title_len, key_off, key_len, group_off, group_len;
} BkIOSCommand;
void bk_ios_commands_sync(uint64_t handle, const BkIOSCommand *commands, size_t count,
                          const uint8_t *strings, size_t len);
_Static_assert(sizeof(BkContextMenuItem) == 16, "BkContextMenuItem must be 16 bytes");

typedef struct {
    float x;
    float y;
    float w;
    float h;
} BkRect;

typedef struct {
    float top;
    float left;
    float bottom;
    float right;
} BkEdgeInsets;
_Static_assert(sizeof(BkEdgeInsets) == 16, "BkEdgeInsets must be 16 bytes");

// Platform kind returned by bk_platform_kind()
enum {
    BK_PLATFORM_MACOS   = 0,
    BK_PLATFORM_IOS     = 1,
    BK_PLATFORM_IPADOS  = 2,
};

// iOS / Mobile Haptic patterns (also maps cleanly to NSHapticFeedbackPattern on macOS)
enum {
    BK_HAPTIC_ALIGNMENT = 0, // iOS: UIImpactFeedbackStyleLight
    BK_HAPTIC_LEVEL     = 1, // iOS: UISelectionFeedbackGenerator
    BK_HAPTIC_GENERIC   = 2, // iOS: UIImpactFeedbackStyleMedium
    BK_HAPTIC_HEAVY     = 3, // iOS: UIImpactFeedbackStyleHeavy
    BK_HAPTIC_RIGID     = 4, // iOS: UIImpactFeedbackStyleRigid
    BK_HAPTIC_SOFT      = 5, // iOS: UIImpactFeedbackStyleSoft
    BK_HAPTIC_SUCCESS   = 6, // iOS: UINotificationFeedbackTypeSuccess
    BK_HAPTIC_WARNING   = 7, // iOS: UINotificationFeedbackTypeWarning
    BK_HAPTIC_ERROR     = 8, // iOS: UINotificationFeedbackTypeError
};

// Window behind-window backdrop modes
enum {
    BK_BACKDROP_OPAQUE              = 0,
    BK_BACKDROP_SYSTEM_DESKTOP_GLASS = 1,
    BK_BACKDROP_TRANSPARENT_OVERLAY = 2,
};

// Window style modes
enum {
    BK_WIN_STANDARD       = 0,
    BK_WIN_FLOATING_PANEL = 1,
    BK_WIN_OVERLAY_HUD    = 2,
    BK_WIN_HEADLESS       = 3,
    BK_WIN_SETTINGS       = 4,
};

// `flags` of bk_window_create
enum {
    BK_WINF_NO_ACTIVATE   = 1u << 0,  // show the window without taking focus from the app in front
};

// Cursor kinds
enum {
    BK_CURSOR_ARROW     = 0,
    BK_CURSOR_POINTER   = 1,
    BK_CURSOR_IBEAM     = 2,
    BK_CURSOR_RESIZE_EW = 3,
    BK_CURSOR_RESIZE_NS = 4,
    BK_CURSOR_OPEN_HAND = 5,
    BK_CURSOR_CLOSED_HAND = 6,
};

// ----------------------------------------------------------------------------
// Host C API (called by Blood via `extern service BkHost`)
// ----------------------------------------------------------------------------

// App & Window lifecycle
void     bk_app_init(void);
uint64_t bk_window_create(const uint8_t *title, size_t title_len,
                          float w_pt, float h_pt,
                          float min_w_pt, float min_h_pt,
                          uint32_t style_mode, uint32_t flags);
void     bk_window_destroy(uint64_t handle);
void     bk_window_set_title(uint64_t handle, const uint8_t *title, size_t title_len);
// macOS window chrome of a document (no-ops on iOS). An empty path or text clears it.
void     bk_window_set_represented_url(uint64_t handle, const uint8_t *path, size_t len);
void     bk_window_set_document_edited(uint64_t handle, uint32_t edited);
void     bk_window_set_subtitle(uint64_t handle, const uint8_t *text, size_t len);
// Resizes a Settings window for its pane, its top left corner in place (no-op on iOS)
void     bk_window_settings_resize(uint64_t handle, float width, float height, uint32_t animated);
void     bk_window_set_size(uint64_t handle, float w_pt, float h_pt);
void     bk_window_set_visible(uint64_t handle, uint32_t visible);
void     bk_window_focus(uint64_t handle);
uint32_t bk_ios_request_new_scene(const uint8_t *act_type, size_t act_len, const uint8_t *info, size_t info_len);
void     bk_window_set_behind_window_mode(uint64_t handle, uint32_t mode);
void     bk_window_set_appearance(uint64_t handle, uint32_t mode); // 0=system, 1=dark, 2=light
void     bk_window_start_drag(uint64_t handle);
void     bk_window_titlebar_double_click(uint64_t handle);
void     bk_window_toggle_fullscreen(uint64_t handle);
void     bk_window_set_autosave_name(uint64_t handle, const uint8_t *name, size_t name_len);
void     bk_window_get_size(uint64_t handle, float *out_w, float *out_h, float *out_scale);
void     bk_window_stoplight_bounds(uint64_t handle, BkRect *out_rect);

// Event loop & DisplayLink pacing
// A poll may return fewer than max_events to keep all returned text readable.
// Copy text before polling again. Pass text_off unchanged to bk_event_text_copy.
uint32_t bk_poll_events(uint64_t handle, BkEvent *out_events, size_t max_events, uint32_t wait_ms);
uint64_t bk_accessory_generations(uint64_t handle);
uint32_t bk_app_poll_events(BkEvent *out_events, size_t max_events, uint32_t wait_ms);
// Continue a full poll without pumping the run loop or dispatching a nested live tick.
uint32_t bk_app_drain_events(BkEvent *out_events, size_t max_events);
uint32_t bk_event_text_copy(uint64_t handle, uint32_t off, uint32_t len, uint8_t *out_buf, size_t cap);
void     bk_request_frame(uint64_t handle, uint32_t immediate_wake);
void     bk_set_idle_paused(uint64_t handle, uint32_t paused);
double   bk_time_seconds(void);
void     bk_get_system_prefs(uint64_t handle, BkSystemPrefs *out_prefs);

// Metal Rendering & Offscreen PNG capture
uint32_t bk_present_frame(uint64_t handle,
                          const BkFrameHeader *hdr,
                          const BkUIInstance *ui, size_t ui_count,
                          const BkCardInstance *cards, size_t card_count,
                          const BkGlyphInstance *glyphs, size_t glyph_count,
                          const BkCutoutUniforms *cutouts, size_t cutout_count,
                          const BkGlassRegion *glass_regions, size_t glass_region_count);

uint32_t bk_render_offscreen_png(uint64_t handle,
                                 const BkFrameHeader *hdr,
                                 const BkUIInstance *ui, size_t ui_count,
                                 const BkCardInstance *cards, size_t card_count,
                                 const BkGlyphInstance *glyphs, size_t glyph_count,
                                 const BkCutoutUniforms *cutouts, size_t cutout_count,
                                 const uint8_t *png_path, size_t png_path_len);

uint32_t bk_render_offscreen_bench(uint64_t handle,
                                   const BkFrameHeader *hdr,
                                   const BkUIInstance *ui, size_t ui_count,
                                   const BkCardInstance *cards, size_t card_count,
                                   const BkGlyphInstance *glyphs, size_t glyph_count,
                                   const BkCutoutUniforms *cutouts, size_t cutout_count);

void     bk_get_metrics(uint64_t handle, BkFrameMetrics *out_metrics);
uint32_t bk_get_device_name(uint64_t handle, uint8_t *out_buf, size_t cap);

// CoreText Typography & SF Symbols (packed directly into shared Metal GlyphAtlas)
void     bk_atlas_begin_frame(uint64_t handle);
void     bk_atlas_set_scale(uint64_t handle, float scale);
void     bk_text_measure(uint64_t handle,
                         const uint8_t *text, size_t text_len,
                         float font_size_pt, uint32_t weight, uint32_t mono,
                         float *out_w_pt, float *out_h_pt);
uint32_t bk_text_shape_line(uint64_t handle,
                            const uint8_t *text, size_t text_len,
                            float x_pt, float y_pt,
                            float font_size_pt, uint32_t weight, uint32_t mono,
                            float r, float g, float b, float a,
                            uint32_t vibrancy_mode,
                            float clip_x, float clip_y, float clip_w, float clip_h,
                            BkGlyphInstance *out_glyphs, size_t max_glyphs,
                            float *out_w_pt, float *out_h_pt);
uint32_t bk_symbol_emit(uint64_t handle,
                        const uint8_t *sym_name, size_t sym_len,
                        float x_pt, float y_pt, float size_pt, uint32_t weight,
                        float r, float g, float b, float a,
                        uint32_t vibrancy_mode,
                        float clip_x, float clip_y, float clip_w, float clip_h,
                        BkGlyphInstance *out_glyph);
uint32_t bk_text_wrap_lines(uint64_t handle,
                            const uint8_t *text, size_t text_len,
                            float max_w_pt, float font_size_pt, uint32_t weight, uint32_t mono,
                            uint32_t *out_starts, uint32_t *out_ends, size_t max_lines);
uint32_t bk_text_truncate_bytes(uint64_t handle,
                                const uint8_t *text, size_t text_len,
                                float max_w_pt, float font_size_pt, uint32_t weight, uint32_t mono);

// Image Texture Pool (PNG/JPEG/HEIC/WebP & raw RGBA -> mipmapped MTLTexture handles for CardInstance)
uint32_t bk_texture_load_file(uint64_t handle, const uint8_t *path, size_t path_len, uint32_t *out_w, uint32_t *out_h);
uint32_t bk_texture_load_file_sized(uint64_t handle, const uint8_t *path, size_t path_len, uint32_t max_px, uint32_t *out_w, uint32_t *out_h);
// `max_px`: the longest side, or a box the picture is to fill, as (width << 16) | height
uint32_t bk_texture_load_file_async(uint64_t handle, uint32_t request_id, const uint8_t *path, size_t path_len, uint32_t max_px);
void     bk_texture_cancel_request(uint64_t handle, uint32_t request_id);
// From the next load of the file at `path` on, the window hears through the async queue (BK_ASYNC_PICTURE) when it appears or
// changes, until the window forgets it. Costs nothing while nothing happens.
void     bk_picture_watch(uint64_t handle, const uint8_t *path, size_t path_len);
void     bk_picture_forget(uint64_t handle, const uint8_t *path, size_t path_len);
uint32_t bk_texture_load_rgba(uint64_t handle, const uint8_t *rgba, size_t rgba_len, uint32_t w, uint32_t h);
void     bk_texture_release(uint64_t handle, uint32_t tex_id);

// Native repeating timer for lightweight playback/clock ticks (delivers BK_EV_REPEAT_TICK with a=timer_id)
void     bk_repeat_timer_start(uint64_t handle, uint32_t timer_id, uint32_t interval_ms);
void     bk_repeat_timer_stop(uint64_t handle, uint32_t timer_id);

// Real AppKit Hosted Liquid Glass Player Bar (macOS): zero Metal redraws on ticking subtitle/progress!
typedef struct BkMacAccessoryConfig {
    uint32_t visible;
    uint32_t flags;             // bit0=light_mode, bit1=has_primary, bit2=has_secondary, bit3=has_tint, bit4=progress can be dragged
    float    content_x;
    float    content_w;
    float    progress_01;
    uint32_t tint_argb;
    uint32_t title_off, title_len;
    uint32_t subtitle_off, subtitle_len;
    uint32_t artwork_off, artwork_len;
    uint32_t placeholder_off, placeholder_len;
    uint32_t btn1_sym_off, btn1_sym_len;
    uint32_t btn1_lbl_off, btn1_lbl_len;
    uint32_t btn2_sym_off, btn2_sym_len;
    uint32_t btn2_lbl_off, btn2_lbl_len;
    uint32_t artwork_tex;       // the artwork's texture; 0 while there is none, which shows the placeholder symbol
    float    bottom_inset;      // points between the window's bottom edge and the bar's usual place, for a status or path bar
} BkMacAccessoryConfig;
_Static_assert(sizeof(BkMacAccessoryConfig) == 96, "BkMacAccessoryConfig must be 96 bytes");
void     bk_mac_accessory_sync(uint64_t handle, const BkMacAccessoryConfig *cfg, const uint8_t *strings, size_t strings_len);

// Real AppKit Hosted Modal Now Playing Cover header + toolbar/split-view accessibility isolation
typedef struct BkMacCoverConfig {
    uint32_t open;
    uint32_t flags;             // bit0=light_mode, bit1=a sheet is open over the cover, so its header and Escape rest
    uint32_t title_off, title_len;
} BkMacCoverConfig;
void     bk_mac_cover_sync(uint64_t handle, const BkMacCoverConfig *cfg, const uint8_t *strings, size_t strings_len);

// The iPhone's full player: native controls over a Metal layer that turns the player bar into it.
enum { BK_NOW_PLAY = 0, BK_NOW_BACK = 1, BK_NOW_FORWARD = 2, BK_NOW_SUBTITLE = 3, BK_NOW_NOTE = 4, BK_NOW_SEEK = 5, BK_NOW_ITEM = 6, BK_NOW_CLOSE = 7 };
enum { BK_NOW_IS_PLAYING = 1u, BK_NOW_SUBTITLE_TAPS = 2u, BK_NOW_VOLUME = 4u, BK_NOW_CAN_PULL = 8u, BK_NOW_CAN_SEEK = 16u };
enum { BK_NOW_KIND_BUTTON = 0, BK_NOW_KIND_MENU = 1, BK_NOW_KIND_ROUTE = 2, BK_NOW_KIND_MORE = 3 };
typedef struct BkNowPlayingConfig {
    uint32_t flags;             // BK_NOW_IS_PLAYING...
    uint32_t art_tex;           // 0 while there is none
    uint32_t generation;        // goes back with every press, for what the buttons said when it was made
    uint32_t track;             // goes back with a seek
    float    at_s, length_s;
    uint32_t title_off, title_len;
    uint32_t subtitle_off, subtitle_len;
    uint32_t detail_off, detail_len;        // between the times, such as a chapter
    uint32_t placeholder_off, placeholder_len;
    uint32_t note_off, note_len;            // a notice over the artwork, and its button
    uint32_t note_button_off, note_button_len;
    uint32_t back_sym_off, back_sym_len, back_label_off, back_label_len;
    uint32_t forward_sym_off, forward_sym_len, forward_label_off, forward_label_len;
} BkNowPlayingConfig;
typedef struct BkNowPlayingItem {
    uint32_t kind;              // BK_NOW_KIND_*
    uint32_t flags;             // bit0=on, bit1=disabled
    uint32_t id;
    uint32_t symbol_off, symbol_len, text_off, text_len, label_off, label_len;
    uint32_t first_option, option_count;
} BkNowPlayingItem;
typedef struct BkNowPlayingOption {
    uint32_t flags;             // bit0=checked, bit1=destructive, bit2=starts a group
    uint32_t symbol_off, symbol_len, text_off, text_len;
} BkNowPlayingOption;
// The rest of the Mac's bar: a button on each side of the main one, the times beside the progress, and buttons and menus at its
// end. Call it right before bk_mac_accessory_sync, which lays the bar out.
// A press is BK_EV_HOSTED_ACCESSORY_TAP with a=4 (back), 5 (forward), or 256 * (item + 1) + option.
typedef struct BkMacAccessoryPlayer {
    uint32_t back_sym_off, back_sym_len, back_label_off, back_label_len;
    uint32_t forward_sym_off, forward_sym_len, forward_label_off, forward_label_len;
    uint32_t gone_off, gone_len, left_off, left_len;
} BkMacAccessoryPlayer;
// `marks` are pairs from 0 to 1: a stretch that will be skipped, or a gap where both are the same.
void     bk_mac_accessory_player(uint64_t handle, const BkMacAccessoryPlayer *player,
                                 const BkNowPlayingItem *items, size_t item_count,
                                 const BkNowPlayingOption *options, size_t option_count,
                                 const float *marks, size_t mark_count, const uint8_t *strings, size_t strings_len);
// `marks` are pairs of seconds, each a stretch the slider shows cut out.
void     bk_now_playing_sync(uint64_t handle, uint32_t surface_id, const BkNowPlayingConfig *cfg,
                             const BkNowPlayingItem *items, size_t item_count,
                             const BkNowPlayingOption *options, size_t option_count,
                             const float *marks, size_t mark_count,
                             const uint8_t *strings, size_t strings_len);
void     bk_texture_pool_stats(uint64_t handle, uint32_t *out_count, uint32_t *out_capacity, uint64_t *out_bytes);

// Zero-Copy Hardware Video Pool (AVPlayer + CVPixelBuffer -> YCbCr MTLTexture for mediaMode==2 CardInstance)
uint32_t bk_video_open(uint64_t handle, const uint8_t *path_or_url, size_t len, uint32_t loop, uint32_t muted);
void     bk_video_set_playing(uint64_t handle, uint32_t video_id, uint32_t playing);
void     bk_video_close(uint64_t handle, uint32_t video_id);

// AppKit Native Services
void     bk_set_cursor(uint64_t handle, uint32_t cursor_kind);
void     bk_haptic(uint64_t handle, uint32_t pattern); // 0=alignment, 1=level, 2=generic, 3..8=iOS impact/notification
void     bk_haptic_prepare(uint64_t handle, uint32_t pattern); // Pre-warms iOS Taptic Engine (no-op on macOS)
void     bk_clipboard_set_text(const uint8_t *text, size_t text_len);
// Mac: the text selected in what the surface draws, for Edit > Copy and the Services menu. It counts before the selected rows
// of a list. No text: nothing is selected. UIKit asks for the text only when it is copied, so iOS does nothing here.
void     bk_canvas_selection(uint64_t handle, const uint8_t *text, size_t text_len);
uint32_t bk_clipboard_get_text(uint8_t *out_buf, size_t cap);
// One pasteboard read. Returns 0 and length 0 for missing, empty, unencodable or oversized text.
// Finish every nonzero token once, even to discard it. Finish consumes the token and copies up to
// cap UTF-8 bytes. A null buffer, zero capacity or unknown token returns 0.
#define BK_CLIPBOARD_MAX_BYTES (16u * 1024u * 1024u)
uint64_t bk_clipboard_read_begin(uint32_t *out_len);
uint32_t bk_clipboard_read_finish(uint64_t token, uint8_t *out_buf, size_t cap);
// Caret of a text field the app draws itself. While it isn't empty the Mac's Undo goes to that field (BK_IME_CMD_UNDO), not to bk_undo_register's steps
void     bk_set_ime_rect(uint64_t handle, float x_pt, float y_pt, float w_pt, float h_pt);
void     bk_set_a11y_nodes(uint64_t handle,
                           const BkAxNode *nodes, size_t node_count,
                           const uint8_t *strings, size_t strings_len);

// Native AppKit Menus & Dialogs & Status Item
void     bk_menu_bar_begin(void);
uint32_t bk_menu_bar_add_menu(const uint8_t *title, size_t title_len);
void     bk_menu_bar_add_item(uint32_t menu_idx, uint32_t item_id,
                              const uint8_t *title, size_t title_len,
                              const uint8_t *key_equiv, size_t key_len,
                              uint32_t mods);
void     bk_menu_bar_add_separator(uint32_t menu_idx);
uint32_t bk_menu_bar_add_standard_app_menu(const uint8_t *app_name, size_t app_name_len,
                                           uint32_t has_settings, uint32_t settings_id, uint32_t quit_id);
uint32_t bk_menu_bar_add_standard_edit_menu(void);
uint32_t bk_menu_bar_add_standard_window_menu(void);
uint32_t bk_menu_bar_add_standard_help_menu(const uint8_t *app_name, size_t app_name_len);
uint32_t bk_menu_bar_add_submenu(uint32_t parent_menu_idx, const uint8_t *title, size_t title_len);
void     bk_menu_bar_add_item_ex(uint32_t menu_idx, uint32_t item_id,
                                 const uint8_t *title, size_t title_len,
                                 const uint8_t *key_equiv, size_t key_len,
                                 uint32_t mods,
                                 const uint8_t *symbol, size_t sym_len,
                                 uint32_t flags); // bit0=disabled, bit1=checked, bit2=BK_MENU_FLAG_ALTERNATE
// NSMenuItem.alternate: takes the place of the item above it, which has the same key, while Option is held
#define BK_MENU_FLAG_ALTERNATE 4u
void     bk_menu_bar_finish(uint64_t handle);

void     bk_context_menu_show(uint64_t handle, float x_pt, float y_pt,
                              const BkContextMenuItem *items, size_t item_count,
                              const uint8_t *strings, size_t strings_len);
// The same from a button's rect: opens under it, or over it when it is in the window's lower half.
void     bk_context_menu_show_from(uint64_t handle, float x_pt, float y_pt, float w_pt, float h_pt,
                                   const BkContextMenuItem *items, size_t item_count,
                                   const uint8_t *strings, size_t strings_len);
// Picture viewer / lightbox: length-prefixed binary path list `[u32 count][u32 len][utf8]...` little-endian.
// Handle 0 is the key window of the app, else its main or front one.
void     bk_lightbox_show(uint64_t handle, const uint8_t *paths_buf, size_t paths_len, uint32_t index);
// Dropped paths queued by native paste (iOS): NUL-separated UTF-8 buffer.
uint32_t bk_dropped_paths_count(uint64_t handle);
uint32_t bk_take_dropped_paths(uint64_t handle, uint8_t *out_buf, size_t cap);

uint32_t bk_open_panel(uint64_t handle,
                       const uint8_t *title, size_t title_len,
                       uint32_t allow_dirs,
                       uint8_t *out_path, size_t cap);
uint32_t bk_open_panel_multi(uint64_t handle,
                             const uint8_t *title, size_t title_len,
                             uint32_t allow_dirs,
                             uint8_t *out_paths, size_t cap);
uint32_t bk_save_panel(uint64_t handle,
                       const uint8_t *title, size_t title_len,
                       const uint8_t *default_name, size_t default_len,
                       uint8_t *out_path, size_t cap);
// Non-blocking window-sheet file panels (answer via BK_EV_PANEL_RESULT with a=1/0, b=request_id, text=path(s))
uint32_t bk_open_panel_async(uint64_t handle,
                             uint32_t request_id,
                             const uint8_t *title, size_t title_len,
                             uint32_t allow_dirs,
                             uint32_t allow_multi);
uint32_t bk_open_panel_types_async(uint64_t handle,
                                   uint32_t request_id,
                                   const uint8_t *title, size_t title_len,
                                   const uint8_t *exts_csv, size_t exts_len,
                                   uint32_t allow_dirs,
                                   uint32_t allow_multi);
uint32_t bk_save_panel_async(uint64_t handle,
                             uint32_t request_id,
                             const uint8_t *title, size_t title_len,
                             const uint8_t *default_name, size_t default_len);
// Native 0 Hz idle cancellable GCD timers (deliver BK_EV_TIMER_FIRED with a=timer_id)
void     bk_timer_schedule(uint64_t handle, uint32_t timer_id, uint32_t delay_ms);
void     bk_timer_cancel(uint64_t handle, uint32_t timer_id);
// Thread-safe background-to-UI wake with message (safe from ANY OS/audio/worker thread;
// pass handle=0 to target the key/active window; delivered via the unbounded growing async queue).
void     bk_post_user_message(uint64_t handle, uint32_t tag, uint32_t arg,
                              const uint8_t *payload, size_t payload_len);

// Timers, background wakes and panel answers, one growing queue for each window, taken in the order they came.
// Never shares the 512-slot input event ring or 64 KB text arena.
enum BkAsyncKind : uint32_t {
    BK_ASYNC_NONE  = 0u,
    BK_ASYNC_TIMER = 1u, // a = timer_id, b = 0, count = 0
    BK_ASYNC_WAKE  = 2u, // a = tag, b = arg, count = 1 (item 0 = full UTF-8 payload)
    BK_ASYNC_PANEL = 3u, // a = confirmed (0/1), b = request_id, count = num paths (item i = full UTF-8 path)
    BK_ASYNC_PICTURE = 4u, // a picture's file came or changed: count = 1 (item 0 = its path)
};
uint32_t bk_async_pop_next(uint64_t handle, uint32_t *out_kind, uint32_t *out_a, uint32_t *out_b, uint32_t *out_count);
uint32_t bk_async_pending(uint64_t handle);  // how many a window can take now
void     bk_async_finish(uint64_t handle);   // a window took all it wants in this frame: wakes it again if more is waiting
uint32_t bk_async_current_bytes(uint32_t index, uint8_t *out_buf, size_t cap);
void     bk_async_cancel_timer(uint64_t handle, uint32_t timer_id);
void     bk_async_test_enqueue_panel(uint64_t handle, uint32_t request_id, uint32_t confirmed,
                                     const uint8_t *nul_sep_paths, size_t total_len);
// The app's own worker threads (`pub fn work(w)`, exported as bk_app_work), one for each lane. The boxes are Blood's: the main thread's end
// of the two queues and the worker's. Only bk_work_wake may be called from another thread.
void     bk_app_work(uint64_t worker_box);
uint32_t bk_work_started(void);
void     bk_work_start(uint64_t main_box, uint64_t worker_box);
void     bk_work_lane(uint64_t worker_box);  // one more run of bk_app_work, on its own thread
uint64_t bk_work_box(void);            // the main thread's end, or 0
void     bk_work_wake(void);           // the worker sent something: a window takes it soon
uint64_t bk_work_news(uint64_t other); // the main thread's end if something came in since the last call; with a window in
                                       // `other`, that one is woken to take it instead
uint64_t bk_work_stop(void);           // gives the main thread's end back: nothing is taken any more
void     bk_work_wait(uint32_t ms);    // waits for all workers to return, for that long at most
// Opt-in live redraw callback handle for macOS live resizing & open NSMenu tracking (calls @export("bk_macos_live_tick"))
void     bk_window_set_live_tick_handle(uint64_t handle, uint64_t app_handle);

void     bk_status_item_set(uint64_t handle,
                            const uint8_t *title, size_t title_len,
                            uint32_t menu_item_id);

// Native macOS/iOS System Services (Alerts, Workspace URLs, Finder Reveal, NSUserDefaults)
// Bits 0/1/2: satisfied, cellular, expensive.
uint32_t bk_network_flags(uint64_t handle);
uint32_t bk_notice_show(uint64_t handle, uint32_t request_id, const uint8_t *message, size_t message_len,
                        const uint8_t *action, size_t action_len);
// With this bit in the request_id, the notice's button undoes the latest step and BK_EV_UNDO answers for it. The notice
// goes away without an event once that step is undone, or when bk_notice_undo_stale says that a newer one follows.
#define BK_NOTICE_UNDO 0x80000000u
void     bk_notice_undo_stale(uint64_t handle);
enum {
    BK_NOTICE_FLAG_STICKY  = 1u << 0, // stays until it is answered or dismissed
    BK_NOTICE_FLAG_ERROR   = 1u << 1, // red symbol, and VoiceOver reads it at once
    BK_NOTICE_FLAG_SPINNER = 1u << 2, // a spinner in the symbol's place
};
// bk_notice_show with a key, a symbol and a duration. A notice with the key of the one on screen replaces it in place.
// `duration_s` of 0 keeps the usual time. Returns what bk_notice_show does.
uint32_t bk_notice_show_ex(uint64_t handle, uint32_t request_id, const uint8_t *message, size_t message_len,
                           const uint8_t *action, size_t action_len, const uint8_t *key, size_t key_len,
                           const uint8_t *symbol, size_t symbol_len, float duration_s, uint32_t flags);
// Takes the notice with this key away, or any notice when the key is empty.
void     bk_notice_dismiss(uint64_t handle, const uint8_t *key, size_t key_len);
// Points a notice keeps free above the bottom of the page, for a player, composer or status bar.
void     bk_notice_set_clearance(uint64_t handle, float bottom_pt);
// Speaks `text` through VoiceOver without showing anything. Does nothing when VoiceOver is off.
void     bk_announce(uint64_t handle, const uint8_t *text, size_t text_len);
uint32_t bk_alert_show_id(uint64_t handle,
                          uint32_t request_id,
                          const uint8_t *title, size_t title_len,
                          const uint8_t *msg, size_t msg_len,
                          const uint8_t *ok_label, size_t ok_len,
                          const uint8_t *cancel_label, size_t cancel_len,
                          uint32_t style);
uint32_t bk_alert_show(uint64_t handle,
                       const uint8_t *title, size_t title_len,
                       const uint8_t *msg, size_t msg_len,
                       const uint8_t *ok_label, size_t ok_len,
                       const uint8_t *cancel_label, size_t cancel_len,
                       uint32_t style);
// Multi-action confirmation dialog (UIAlertControllerStyleActionSheet on iOS, NSAlert sheet on macOS).
// Delivers BK_EV_ALERT_RESULT with a = chosen item_id (0 = cancelled), b = request_id.
uint32_t bk_action_sheet_show(uint64_t handle,
                              uint32_t request_id,
                              float anchor_x, float anchor_y,
                              const uint8_t *title, size_t title_len,
                              const uint8_t *msg, size_t msg_len,
                              const uint8_t *cancel_label, size_t cancel_len,
                              const BkContextMenuItem *items, size_t item_count,
                              const uint8_t *strings, size_t strings_len);
// Native alert with single-line text input (UIAlertController textField on iOS, NSAlert accessory NSTextField on macOS).
// Delivers BK_EV_ALERT_RESULT with a = 1 (confirmed) / 0 (cancelled), b = request_id, text_off/text_len = UTF-8 text.
enum {
    BK_PROMPT_SECURE        = 1u << 0,
    BK_PROMPT_DESTRUCTIVE   = 1u << 1,
    BK_PROMPT_CAP_NONE      = 1u << 2,
    BK_PROMPT_CAP_WORDS     = 1u << 3,
    BK_PROMPT_CAP_SENTENCES = 1u << 4,
    BK_PROMPT_CAP_ALL       = 1u << 5,
};
uint32_t bk_alert_prompt(uint64_t handle,
                         uint32_t request_id,
                         const uint8_t *title, size_t title_len,
                         const uint8_t *msg, size_t msg_len,
                         const uint8_t *placeholder, size_t ph_len,
                         const uint8_t *initial_text, size_t init_len,
                         const uint8_t *ok_label, size_t ok_len,
                         const uint8_t *cancel_label, size_t cancel_len,
                         uint32_t flags);
uint32_t bk_open_url(const uint8_t *url, size_t url_len);
uint32_t bk_exclude_from_backup(const uint8_t *path, size_t path_len);
uint32_t bk_reveal_in_finder(const uint8_t *path, size_t path_len);
void     bk_defaults_set(const uint8_t *key, size_t key_len, const uint8_t *val, size_t val_len);
// Copies up to cap bytes and reports the full UTF-8 length, or UINT64_MAX for a missing key.
uint64_t bk_defaults_read(const uint8_t *key, size_t key_len, uint8_t *out_buf, size_t cap);
uint32_t bk_defaults_get(const uint8_t *key, size_t key_len, uint8_t *out_buf, size_t cap);

// Thread-safe Wakeup, Dock Badge, Color Panel, Share Sheet, Notifications, Keychain & Custom Fonts
// How large the system makes a button in a form's row of buttons (NCTL button with a third item) that shows this.
// prominent: 1 = filled, + 2 = narrow, for a row with little room (iPhone; a control's fourth item says the same)
void     bk_row_button_size(const uint8_t *label, size_t label_len, const uint8_t *symbol, size_t symbol_len, uint32_t prominent,
                            float *out_w, float *out_h);
void     bk_app_wake(void);
uint32_t bk_window_in_background_tick(uint64_t handle); // UIKit background audio callback for this window
uint32_t bk_window_is_suspended(uint64_t handle); // an iPhone app in the background: nothing may be drawn
void     bk_dock_set_badge(const uint8_t *label, size_t label_len);
void     bk_color_panel_show(uint64_t handle, float r, float g, float b, float a);
void     bk_share_show(uint64_t handle, float x_pt, float y_pt,
                       const uint8_t *text_or_path, size_t len, uint32_t is_file_path);
uint32_t bk_notify(const uint8_t *title, size_t title_len, const uint8_t *body, size_t body_len);
// Scheduled local notifications (UNUserNotificationCenter): ask permission, schedule at exact Unix epoch
// or daily (hour, minute) keyed by `key` (replacing existing), cancel by `key` (or all if empty).
// Emits BK_EV_NOTIFY_AUTH (a=1 authorized / 0 refused) when permission is answered or found denied.
uint32_t bk_notify_request_auth(uint64_t handle, uint32_t request_id);
uint32_t bk_notify_schedule(uint64_t handle, uint32_t request_id,
                            const uint8_t *key, size_t key_len,
                            const uint8_t *title, size_t title_len,
                            const uint8_t *body, size_t body_len,
                            double fire_epoch_s, uint32_t daily_mode,
                            int32_t hour, int32_t minute);
void     bk_notify_cancel(const uint8_t *key, size_t key_len);
// A notification that opens `url` in the app (BK_EV_OPEN_URL), `after_s` seconds from now or at once with 0, with buttons that
// open URLs of their own. What is typed into a reply is the last query item of its URL, `reply`. The same `key` replaces the
// one before. Asks for permission as bk_notify_schedule does.
enum { BK_NOTIFY_IS_QUIET = 1 }; // not shown while the app is in front
enum { BK_NOTIFY_ACTION_REPLY = 1, BK_NOTIFY_ACTION_DESTRUCTIVE = 2, BK_NOTIFY_ACTION_OPENS_APP = 4 };
typedef struct {
    uint32_t flags;
    uint32_t title_off, title_len, url_off, url_len;
    uint32_t hint_off, hint_len; // the placeholder of a reply
} BkNotifyAction;
uint32_t bk_notify_open(uint64_t handle, uint32_t request_id, const uint8_t *key, size_t key_len,
                        const uint8_t *title, size_t title_len, const uint8_t *body, size_t body_len,
                        const uint8_t *url, size_t url_len, double after_s, uint32_t flags,
                        const BkNotifyAction *actions, size_t action_count, const uint8_t *strings, size_t strings_len);
uint32_t bk_open_notification_settings(void); // the app's own page in System Settings
double   bk_wall_clock_seconds(void);
// The user's region as data, so Blood can format dates and numbers in pure code. The order of the fields is in ui.blood (UiClock).
uint32_t bk_clock_text(uint8_t *out_buf, size_t cap);
uint32_t bk_clock_currency(const uint8_t *code, size_t code_len,
                           const uint8_t *locale_id, size_t locale_len,
                           uint8_t *out_buf, size_t cap);
uint32_t bk_clock_zone(int64_t *out_pairs, size_t cap); // (from epoch, offset from UTC) for each change of the local time zone, oldest first
uint32_t bk_launch_args_copy(uint8_t *out_buf, size_t cap);
uint32_t bk_keychain_set(const uint8_t *service, size_t service_len,
                         const uint8_t *account, size_t account_len,
                         const uint8_t *secret, size_t secret_len);
uint32_t bk_keychain_get(const uint8_t *service, size_t service_len,
                         const uint8_t *account, size_t account_len,
                         uint8_t *out_buf, size_t cap);
uint32_t bk_keychain_delete(const uint8_t *service, size_t service_len,
                            const uint8_t *account, size_t account_len);
uint32_t bk_font_register_file(const uint8_t *path, size_t path_len);
uint32_t bk_macos_major_version(void);
uint32_t bk_os_major_version(void);
uint32_t bk_platform_kind(void);

// iOS / iPadOS Native Services (safe no-ops / defaults on macOS)
void     bk_window_get_safe_area(uint64_t handle, BkEdgeInsets *out_insets);
void     bk_ios_set_keyboard_visible(uint64_t handle, uint32_t visible, uint32_t keyboard_type, uint32_t return_key_type);
void     bk_ios_set_status_bar_style(uint64_t handle, uint32_t style); // 0=auto, 1=light, 2=dark
void     bk_reclaim_memory(uint64_t handle);
float    bk_dynamic_type_scale(void);
uint32_t bk_biometric_auth(uint64_t handle, const uint8_t *reason, size_t reason_len);
uint32_t bk_safari_open(uint64_t handle, const uint8_t *url, size_t url_len);
// A nonzero request ID receives a panel answer (empty on cancel). Returns that ID or zero on rejection.
uint32_t bk_photo_picker_async(uint64_t handle, uint32_t request_id);
uint32_t bk_photo_picker_show(uint64_t handle); // legacy raw picker delivers BK_EV_FILE_DROP on success

// Native macOS Window Tabs, Drag-OUT, Dock Progress, Handoff & Native Glass Tinting
void     bk_window_set_tabbing_mode(uint64_t handle, uint32_t mode); // 0=auto, 1=preferred, 2=disallowed
void     bk_window_merge_all_tabs(uint64_t handle);
uint32_t bk_drag_out_file(uint64_t handle, const uint8_t *path, size_t path_len);
void     bk_dock_set_progress(float progress_01); // <0 clears progress bar
void     bk_handoff_set_activity(const uint8_t *type, size_t type_len,
                                 const uint8_t *title, size_t title_len,
                                 const uint8_t *url, size_t url_len);
void     bk_glass_region_set_tint(uint64_t handle, uint32_t region_id,
                                  float r, float g, float b, float a, uint32_t interactive);

// Cross-platform NSProcessInfo launch argument lookup (works on macOS + iOS Simulator `simctl launch`)
uint32_t bk_launch_arg_get(const uint8_t *flag, size_t flag_len, uint8_t *out_buf, size_t cap);

// Horizontal / Vertical size classes: 0=unspecified, 1=compact, 2=regular
uint32_t bk_horizontal_size_class(uint64_t handle);
uint32_t bk_vertical_size_class(uint64_t handle);

// iOS 27.1+ Vertical Bar Edge (0=unspecified, 1=leading, 2=trailing) & Reserved Regions (0=occlusion, 1=division)
enum {
    BK_VERTICAL_BAR_UNSPECIFIED  = 0,
    BK_VERTICAL_BAR_LEADING      = 1,
    BK_VERTICAL_BAR_TRAILING     = 2,
};
enum {
    BK_RESERVED_REGION_OCCLUSION = 0,
    BK_RESERVED_REGION_DIVISION  = 1,
};
uint32_t bk_vertical_bar_edge(uint64_t handle);
uint32_t bk_reserved_regions(uint64_t handle, uint32_t kind, BkRect *out_rects, size_t max_rects);

// Hosted Native iOS Text Input (UITextField / UITextView)
enum {
    BK_NTF_MULTILINE  = 1u << 0, // 0=UITextField, 1=UITextView
    BK_NTF_SECURE     = 1u << 1, // secureTextEntry. With MULTILINE: dots and an eye button
    BK_NTF_DISABLED   = 1u << 2, // non-editable / disabled
    BK_NTF_LIGHT_MODE = 1u << 3, // 1=light appearance, 0=dark appearance
    BK_NTF_FORCE_TEXT = 1u << 4, // Blood-side programmatic text change / recycled row reset
    BK_NTF_OCCLUDED   = 1u << 5, // covered by higher modal/sheet/alert/menu or clipped out
    BK_NTF_SEARCH     = 1u << 6, // search field styling hints
    BK_NTF_PLAIN      = 1u << 7, // macOS: borderless / no-bezel NSTextField for grouped form rows & inspectors
    BK_NTF_FIND_BAR   = 1u << 8, // NSTextView: usesFindBar + incrementalSearchingEnabled
    BK_NTF_SPELL      = 1u << 9, // prose spell checking (code/plain mode disables it)
    BK_NTF_CODE       = 1u << 10, // plain/code mode: disable smart quotes/dashes/replacement/autocorrect
    BK_NTF_RETURN_SENDS = 1u << 11, // Return submits instead of inserting a newline
    BK_NTF_ALTERNATE_RETURN = 1u << 12, // Option+Return (Mac) / Shift+Return (iOS) alternate submit
    BK_NTF_ACCEPTS_FILES = 1u << 13, // paste/drop files and images as file-drop events
    BK_NTF_SMALL = 1u << 14, // macOS: a small control, for an inspector's rows
    BK_NTF_ESCAPES = 1u << 20, // Escape goes on to the page: BK_EV_IME_COMMAND with BK_IME_CMD_ESCAPE and b = 1
    BK_NTF_REVEALED = 1u << 22, // with MULTILINE | SECURE: the app wants the text shown. The eye button has its own say after that
    BK_NTF_LISTS = 1u << 24, // Up, Down, Return, Tab and Escape go to the page: BK_EV_IME_COMMAND with b = 2 and the field in c
    BK_NTF_DOCKED = 1u << 23, // macOS: hosted outside the scroll view, even when overlaid
};

// Dedicated high bit on BkEvent.b for BK_EV_NATIVE_TEXT_SUBMITTED: alternate submit.
// Return-key-type values (BK_RETURN_GOOGLE = 2, etc.) never set this bit.
enum {
    BK_EVTEXT_FLAG_ALTERNATE = 1u << 20,
};

typedef struct {
    uint32_t field_id;
    uint32_t flags;
    float x;
    float y;
    float w;
    float h;
    float clip_x;
    float clip_y;
    float clip_w;
    float clip_h;
    float font_size_pt;
    uint32_t font_weight;
    uint32_t text_align;      // 0=leading, 1=center, 2=trailing
    uint32_t keyboard_type;   // 0..9
    uint32_t return_key_type; // 0..10
    uint32_t content_type;    // 0..16
    uint32_t autocorrect;     // 0=default, 1=no, 2=yes
    uint32_t autocap;         // 0=none, 1=words, 2=sentences, 3=all
    uint32_t clear_mode;      // 0=never, 1=while_editing, 2=unless_editing, 3=always
    int32_t  z_index;
    float text_r;
    float text_g;
    float text_b;
    float text_a;
    float ph_r;
    float ph_g;
    float ph_b;
    float ph_a;
    float tint_r;
    float tint_g;
    float tint_b;
    float tint_a;
    uint32_t text_off;
    uint32_t text_len;
    uint32_t ph_off;
    uint32_t ph_len;
    uint32_t label_off;
    uint32_t label_len;
    uint32_t occ_off;
    uint32_t occ_count;
    uint32_t edit_rev;        // latest native edit revision observed by app (0 = none/legacy)
    uint32_t marks_off;       // words to show in the tint colour, one on a line
    uint32_t marks_len;
    float touch_above;        // iOS: points above the field that are for it too, as its name in a form row
} BkNativeTextField;
_Static_assert(sizeof(BkNativeTextField) == 176, "BkNativeTextField must be 176 bytes");

// Poll flag bit packing: bits 0..7 are status flags; bits 8..31 carry the 24-bit monotonic native edit_rev.
enum {
    BK_NTF_POLL_REV_SHIFT = 8u,
    BK_NTF_POLL_REV_MASK  = 0x00FFFFFFu,
};

typedef struct {
    float x;
    float y;
    float w;
    float h;
    float radius_pt;
} BkTextOccluder;
_Static_assert(sizeof(BkTextOccluder) == 20, "BkTextOccluder must be 20 bytes");

void     bk_native_text_sync(uint64_t handle,
                             const BkNativeTextField *fields, size_t field_count,
                             const BkTextOccluder *occluders, size_t occluder_count,
                             const uint8_t *strings, size_t strings_len);
// Font-style truncation cache diagnostics (tests).
uint32_t bk_text_truncation_cache_count(void);
void     bk_text_truncation_cache_clear(void);
uint32_t bk_native_text_poll(uint64_t handle, uint32_t field_id,
                             uint32_t *out_flags, uint8_t *out_buf, size_t cap);
void     bk_native_text_set_focus(uint64_t handle, uint32_t field_id, uint32_t focused);
uint32_t bk_native_text_is_focused(uint64_t handle, uint32_t field_id);
// Bytes before the caret, plus 1. 0 if the field isn't there. Text events carry the same number in `mods`.
uint32_t bk_native_text_caret(uint64_t handle, uint32_t field_id);
// Puts `text` in place of the bytes from `from` up to `to`, as if typed: Undo takes it back and the app gets the event. 1 if it did.
uint32_t bk_native_text_replace(uint64_t handle, uint32_t field_id, uint64_t from, uint64_t to, const uint8_t *text, size_t len);

// Hosted Native iOS UIScrollView Regions (real UIKit momentum, rubber-band, bounce, indicators,
// UIRefreshControl, keyboard dismiss, paging, status-bar scroll-to-top & iOS 26/27 UIScrollEdgeEffect)
enum {
    BK_NSV_BOUNCE_Y       = 1u << 0,
    BK_NSV_BOUNCE_X       = 1u << 1,
    BK_NSV_SHOW_IND_Y     = 1u << 2,
    BK_NSV_SHOW_IND_X     = 1u << 3,
    BK_NSV_PAGING         = 1u << 4,
    BK_NSV_REFRESH_CTRL   = 1u << 5,
    BK_NSV_REFRESHING     = 1u << 6,
    BK_NSV_SCROLLS_TO_TOP = 1u << 7,
    BK_NSV_LIGHT_MODE     = 1u << 8,
    BK_NSV_OCCLUDED       = 1u << 9,
    BK_NSV_SET_OFFSET     = 1u << 10,
    BK_NSV_SET_ANIMATED   = 1u << 11,
    BK_NSV_ALLOW_H_SCROLL = 1u << 12,
    BK_NSV_SHIFT_OFFSET   = 1u << 13,
    BK_NSV_UPSERT_ONLY    = 1u << 14, // more regions may follow later in the frame, so remove none that is missing
    BK_NSV_UNTILED        = 1u << 15, // drop tiles this region had while its page was drawn with them
};

enum {
    BK_NSV_KB_DISMISS_NONE        = 0,
    BK_NSV_KB_DISMISS_ON_DRAG     = 1,
    BK_NSV_KB_DISMISS_INTERACTIVE = 2,
};

enum {
    BK_NSV_EDGE_NONE = 0,
    BK_NSV_EDGE_AUTO = 1,
    BK_NSV_EDGE_SOFT = 2,
    BK_NSV_EDGE_HARD = 3,
};

enum {
    BK_NSV_POLL_ACTIVE            = 1u << 0,
    BK_NSV_POLL_DRAGGING          = 1u << 1,
    BK_NSV_POLL_DECELERATING      = 1u << 2,
    BK_NSV_POLL_TRACKING          = 1u << 3,
    BK_NSV_POLL_REFRESH_TRIGGERED = 1u << 4,
    BK_NSV_POLL_REFRESHING        = 1u << 5,
    BK_NSV_POLL_SCROLLED_TO_TOP   = 1u << 6,
    // On its way to the top or the end because the user asked for that (Home, End, a tap on the status bar)
    BK_NSV_POLL_TO_TOP            = 1u << 7,
    BK_NSV_POLL_TO_END            = 1u << 8,
    // UIKit holds a row (swiped, or being dragged), or AppKit animates the list by a page: rows must stay where they are in the scroll view
    BK_NSV_POLL_HELD              = 1u << 9,
};

typedef struct {
    uint32_t scroll_id;
    uint32_t flags;
    float x;
    float y;
    float w;
    float h;
    float clip_x;
    float clip_y;
    float clip_w;
    float clip_h;
    double content_w;
    double content_h;
    float inset_top;
    float inset_left;
    float inset_bottom;
    float inset_right;
    double set_offset_x;
    double set_offset_y;
    uint32_t kb_dismiss_mode;
    uint32_t top_edge_style;
    uint32_t left_edge_style;
    uint32_t bottom_edge_style;
    uint32_t right_edge_style;
    int32_t  z_index;
    uint32_t occ_off;
    uint32_t occ_count;
    int32_t  nav_level;          // -1 = active/front nav level; >= 0 = pinned to specific nav stack level
    float    extra_inset_bottom; // extra bottom inset added ON TOP of automatic/explicit insets (e.g. keyboard)
    float    line_scroll_y;      // macOS NSScrollView verticalLineScroll (pt); <= 0 uses 28pt default
    uint32_t _pad_ls;
} BkNativeScrollRegion;
_Static_assert(sizeof(BkNativeScrollRegion) == 136, "BkNativeScrollRegion must be 136 bytes");

void     bk_native_scroll_sync(uint64_t handle,
                               const BkNativeScrollRegion *regions, size_t region_count,
                               const BkTextOccluder *occluders, size_t occluder_count);
uint32_t bk_native_scroll_poll(uint64_t handle, uint32_t scroll_id,
                               double *out_offset_x, double *out_offset_y,
                               double *out_content_y, float *out_vel_y);
// Where a scroll view on a given surface stands, without touching it: unlike bk_native_scroll_poll this keeps
// the one-shot flags (refresh pulled, scrolled to top) for the poll that acts on them, writes no scroll log
// sample, and needs no bound surface. out_top_y = the top edge of the screen in the content's own coordinates.
// Returns BK_NSV_POLL_ACTIVE with _DRAGGING, _DECELERATING, _TO_TOP, _TO_END and _HELD, or 0 when that surface has no such
// scroll view.
uint32_t bk_native_scroll_peek(uint64_t handle, uint32_t surface_id, uint32_t scroll_id,
                               double *out_offset_y, double *out_top_y, float *out_vel_y);
// How much lower the navigation bar above a scroll view gets once the page is scrolled down: the height of a large title
// that still shows. 0 on the Mac.
float    bk_native_scroll_bar_slack(uint64_t handle, uint32_t surface_id, uint32_t scroll_id);
void     bk_native_scroll_set_offset(uint64_t handle, uint32_t scroll_id,
                                     double offset_x, double offset_y, uint32_t animated);
uint32_t bk_window_consume_tap(uint64_t handle, float *out_x, float *out_y);

// Hosted Native iOS UINavigationBar & UITabBarController (iOS 26/27 Liquid Glass bars,
// collapsing large title, edge effects, bar button menus, back history, draggable tab lens,
// minimize-on-scroll, UITabAccessory mini player, and automatic iPhone Duo side/top placement)
enum {
    BK_HNAV_ENABLED         = 1u << 0,
    BK_HNAV_PREFERS_LARGE   = 1u << 1,
    BK_HNAV_HIDDEN          = 1u << 2,
    BK_HNAV_LIGHT_MODE      = 1u << 3,
    BK_HNAV_HAS_TINT        = 1u << 4,
    BK_HNAV_INTERACTIVE_POP       = 1u << 5,
    BK_HNAV_INTERACTIVE_FIN       = 1u << 6,
    BK_HNAV_INTERACTIVE_CAN       = 1u << 7,
    BK_HNAV_HAS_SEARCH            = 1u << 8,
    BK_HNAV_SEARCH_HIDES_ON_SCROLL = 1u << 9,
    BK_HNAV_SEARCH_FORCE_TEXT     = 1u << 10,
    BK_HNAV_SEARCH_ACTIVE         = 1u << 11,
    BK_HNAV_MULTI_SURFACE         = 1u << 12,
};

enum {
    BK_HNAV_LV_SEARCHABLE    = 1u << 0,
    BK_HNAV_LV_ZOOM          = 1u << 1,
    BK_HNAV_LV_ZOOM_ALIGN    = 1u << 2,
    BK_HNAV_LV_ZOOM_DIM_BLUR = 1u << 3,
};

enum {
    BK_HNAV_LARGE_AUTO   = 0,
    BK_HNAV_LARGE_ALWAYS = 1,
    BK_HNAV_LARGE_NEVER  = 2,
};

enum {
    BK_HNAV_BTN_TRAILING  = 1u << 0,
    BK_HNAV_BTN_PROMINENT = 1u << 1,
    BK_HNAV_BTN_DISABLED  = 1u << 2,
    BK_HNAV_BTN_HAS_TINT  = 1u << 3,
    BK_HNAV_BTN_HAS_MENU  = 1u << 4,
    BK_HNAV_BTN_TABS      = 1u << 5, // the menu's items are the segments of a control in the title's place
};

enum {
    BK_HTAB_ENABLED       = 1u << 0,
    BK_HTAB_HIDDEN        = 1u << 1,
    BK_HTAB_LIGHT_MODE    = 1u << 2,
    BK_HTAB_HAS_TINT      = 1u << 3,
    BK_HTAB_HAS_ACCESSORY = 1u << 4,
    BK_HTAB_HAS_ACC_TINT  = 1u << 5,
};

enum {
    BK_HTAB_MIN_AUTO           = 0,
    BK_HTAB_MIN_NEVER          = 1,
    BK_HTAB_MIN_ON_SCROLL_DOWN = 2,
    BK_HTAB_MIN_ON_SCROLL_UP   = 3,
};

enum {
    BK_HTAB_ITEM_SEARCH = 1u << 0,
};

enum {
    BK_HTAB_EV_IS_SEARCH  = 1u << 0,
    BK_HTAB_EV_RESELECTED = 1u << 1,
};

typedef struct {
    uint32_t title_off;
    uint32_t title_len;
    uint32_t subtitle_off;
    uint32_t subtitle_len;
    uint32_t back_title_off;
    uint32_t back_title_len;
    uint32_t large_title_mode;
    uint32_t btn_off;
    uint32_t btn_count;
    uint32_t pad;               // BK_HNAV_LV_* flags (SEARCHABLE, ZOOM, ZOOM_ALIGN, ZOOM_DIM_BLUR)
    uint32_t zoom_source_id;    // fnv1a(source_id), 0 = auto from level index
    float    zoom_x;            // source rect in source page points
    float    zoom_y;
    float    zoom_w;
    float    zoom_h;
    float    zoom_corner_radius;
    float    align_x;           // optional hero alignment rect in destination page points
    float    align_y;
    float    align_w;
    float    align_h;
} BkHostedNavLevel;
_Static_assert(sizeof(BkHostedNavLevel) == 80, "BkHostedNavLevel must be 80 bytes");

typedef struct {
    uint32_t action_id;
    uint32_t flags;
    uint32_t title_off;
    uint32_t title_len;
    uint32_t symbol_off;
    uint32_t symbol_len;
    uint32_t menu_off;
    uint32_t menu_count;
    float tint_r;
    float tint_g;
    float tint_b;
    float tint_a;
} BkHostedBarButton;
_Static_assert(sizeof(BkHostedBarButton) == 48, "BkHostedBarButton must be 48 bytes");

typedef struct {
    uint32_t tab_index;
    uint32_t flags;
    uint32_t title_off;
    uint32_t title_len;
    uint32_t symbol_off;
    uint32_t symbol_len;
    uint32_t badge_off;
    uint32_t badge_len;
    uint32_t owner_token; // Stable per-window destination identity, independent of tab_index. Zero for legacy callers.
} BkHostedTabItem;
_Static_assert(sizeof(BkHostedTabItem) == 36, "BkHostedTabItem must be 36 bytes");

typedef struct {
    uint32_t nav_flags;
    uint32_t tab_flags;
    uint32_t selected_tab;
    uint32_t tab_minimize_behavior;
    float nav_tint_r;
    float nav_tint_g;
    float nav_tint_b;
    float nav_tint_a;
    float tab_tint_r;
    float tab_tint_g;
    float tab_tint_b;
    float tab_tint_a;
    float swipe_back_progress;
    uint32_t acc_title_off;
    uint32_t acc_title_len;
    uint32_t acc_sub_off;
    uint32_t acc_sub_len;
    uint32_t acc_sym1_off;
    uint32_t acc_sym1_len;
    uint32_t acc_sym2_off;
    uint32_t acc_sym2_len;
    uint32_t acc_btn1_id;
    uint32_t acc_btn2_id;
    uint32_t acc_tex_id;
    uint32_t search_ph_off;
    uint32_t search_ph_len;
    uint32_t search_text_off;
    uint32_t search_text_len;
    float acc_tint_r;
    float acc_tint_g;
    float acc_tint_b;
    float acc_tint_a;
    uint32_t search_rev;      // latest native search edit revision observed by app (0 = none/legacy)
    uint32_t acc_ph_off;      // SF Symbol shown while the accessory has no artwork texture ("" = no room for artwork)
    uint32_t acc_ph_len;
} BkHostedBarsConfig;
_Static_assert(sizeof(BkHostedBarsConfig) == 140, "BkHostedBarsConfig must be 140 bytes");

typedef struct {
    uint32_t hosted_nav_active;
    uint32_t hosted_tab_active;
    uint32_t selected_tab;
    uint32_t nav_depth;
    float safe_top;
    float safe_left;
    float safe_bottom;
    float safe_right;
    float nav_bar_bottom_y;
    float nav_resting_top_y;
    float acc_x;
    float acc_y;
    float acc_w;
    float acc_h;
    uint32_t acc_inline;
    uint32_t tab_minimized;
    float nav_level_resting_top[4]; // per-nav-level resting top inset (levels 0..3) so both pages stay aligned during push/pop
} BkHostedBarsLayout;
_Static_assert(sizeof(BkHostedBarsLayout) == 80, "BkHostedBarsLayout must be 80 bytes");

void bk_hosted_bars_sync(uint64_t handle,
                         const BkHostedBarsConfig *cfg,
                         const BkHostedNavLevel *levels, size_t level_count,
                         const BkHostedBarButton *buttons, size_t button_count,
                         const BkContextMenuItem *menu_items, size_t menu_item_count,
                         const BkHostedTabItem *tabs, size_t tab_count,
                         const uint8_t *strings, size_t strings_len);
void bk_hosted_bars_layout(uint64_t handle, BkHostedBarsLayout *out_layout);

// Hosted Native Controls (iOS: UISwitch, UISlider, UISegmentedControl, UIStepper, UIButton Menu Picker, UIDatePicker, UIColorWell;
// macOS: NSSwitch, NSSlider, NSSegmentedControl, NSStepper, NSPopUpButton, NSButton Glass/Push, NSGlassEffectContainerView, NSDatePicker, NSColorWell)
enum {
    BK_NCTL_KIND_SWITCH      = 1,
    BK_NCTL_KIND_SLIDER      = 2,
    BK_NCTL_KIND_SEGMENTED   = 3,
    BK_NCTL_KIND_STEPPER     = 4,
    BK_NCTL_KIND_MENU_BUTTON = 5,
    BK_NCTL_KIND_BUTTON      = 6,
    BK_NCTL_KIND_GLASS_GROUP = 8,
    BK_NCTL_KIND_DATE_PICKER = 9,
    BK_NCTL_KIND_COLOR_WELL  = 10,
    BK_NCTL_KIND_SPINNER     = 11, // UIActivityIndicatorView / NSProgressIndicator: the system turns it, the app draws no frame
    BK_NCTL_KIND_PULSE_GRID  = 12, // BKPulseGridView / BKIOSPulseGridView: explicit 12-dot shimmering working grid
};

enum {
    BK_NCTL_DISABLED          = 1u << 0,
    BK_NCTL_LIGHT_MODE        = 1u << 1,
    BK_NCTL_OCCLUDED          = 1u << 2,
    BK_NCTL_HAS_TINT          = 1u << 3,
    BK_NCTL_FORCE_VALUE       = 1u << 4,
    BK_NCTL_SYNTH_CLICK       = 1u << 5,
    BK_NCTL_CONTINUOUS        = 1u << 6,
    BK_NCTL_WRAP              = 1u << 7,
    BK_NCTL_STYLE_GLASS       = 1u << 8,
    BK_NCTL_STYLE_PROMINENT   = 1u << 9,
    BK_NCTL_STYLE_DESTRUCTIVE = 1u << 10,
    BK_NCTL_STYLE_SUBTLE      = 1u << 11,
    BK_NCTL_STYLE_CIRCLE      = 1u << 12,
    BK_NCTL_STYLE_CAPSULE     = 1u << 13,
    BK_NCTL_STYLE_SMALL       = 1u << 14,
    BK_NCTL_FIT_LEADING       = 1u << 15, // iOS date picker: as big as UIKit makes it, at the leading edge of its place. Menu button: its text starts there
    BK_NCTL_FIT_TRAILING      = 1u << 16, // the same at the trailing edge
    BK_NCTL_EVENT_DRIVEN      = 1u << 17, // declarative bindings consume changes through the event queue
    BK_NCTL_DEFER_VALUE       = 1u << 18, // a later input pass still owns an edit for this control
};

enum {
    BK_NCTL_POLL_ACTIVE   = 1u << 0,
    BK_NCTL_POLL_CHANGED  = 1u << 1,
    BK_NCTL_POLL_TRACKING = 1u << 2,
};

typedef struct {
    uint32_t control_id;
    uint32_t kind;
    uint32_t flags;
    int32_t  z_index;
    float x;
    float y;
    float w;
    float h;
    float clip_x;
    float clip_y;
    float clip_w;
    float clip_h;
    double value;
    double min_val;
    double max_val;
    double step_val;
    float tint_r;
    float tint_g;
    float tint_b;
    float tint_a;
    uint32_t label_off;
    uint32_t label_len;
    uint32_t items_off;
    uint32_t items_len;
    uint32_t occ_off;
    uint32_t occ_count;
} BkNativeControl;
_Static_assert(sizeof(BkNativeControl) == 120, "BkNativeControl must be 120 bytes");

void     bk_native_controls_sync(uint64_t handle,
                                 const BkNativeControl *controls, size_t control_count,
                                 const BkTextOccluder *occluders, size_t occluder_count,
                                 const uint8_t *strings, size_t strings_len);
uint32_t bk_native_control_poll(uint64_t handle, uint32_t control_id, double *out_value);

// Multi-Surface iOS (per-page UINavigationController canvases + native UISheetPresentationController canvases)
enum {
    BK_SURFACE_VISIBLE    = 1u << 0,
    BK_SURFACE_DISMISSED  = 1u << 1,
    BK_SURFACE_NEEDS_DRAW = 1u << 2,
    BK_SURFACE_SYNC_TX    = 1u << 3,
    BK_SURFACE_CONFIRMED  = 1u << 4, // Mac sheet: its confirm button was pressed
    BK_SURFACE_CANCELLED  = 1u << 5, // Mac sheet: its Cancel button was clicked
    BK_SURFACE_DISMISS_ATTEMPT = 1u << 6, // Mac sheet: Escape or Cmd+.
    BK_SURFACE_TOP_FLUSH  = 1u << 7, // iOS: a list starts at the bar's edge, not 35 pt below it: its title is large, or its controls are at the side
    BK_SURFACE_ROW_PRESS  = 1u << 8, // iOS: the host shows the grey of the pressed row, so the page draws none
    BK_SURFACE_SPINNER    = 1u << 9, // iOS: the spinner of a pulled page turns, and the insets may count its room
    BK_SURFACE_CLEAR      = 1u << 10, // iOS: a sheet on UIKit's glass, which shows wherever nothing is drawn
};

enum {
    BK_SHEET_DETENT_MEDIUM    = 1u << 0,
    BK_SHEET_DETENT_LARGE     = 1u << 1,
    BK_SHEET_GRABBER          = 1u << 2,
    BK_SHEET_DISMISS_DISABLED = 1u << 3,
    BK_SHEET_SCROLL_EXPANDS   = 1u << 4,
    BK_SHEET_UNDIMMED_MEDIUM  = 1u << 5,
    BK_SHEET_LIGHT_MODE       = 1u << 6,
    BK_SHEET_FORCE_DETENT     = 1u << 7,
    BK_SHEET_FULL_SCREEN      = 1u << 8,
    BK_SHEET_ZOOM             = 1u << 9,
    BK_SHEET_ZOOM_DIM_BLUR    = 1u << 10,
    BK_SHEET_ZOOM_ALIGN       = 1u << 11,
    BK_SHEET_ZOOM_FROM_ACCESSORY = 1u << 12,
    BK_SHEET_NOW_PLAYING         = 1u << 13, // a full-screen cover that bk_now_playing_sync fills, and that opens and closes itself
};

typedef struct {
    uint32_t flags;             // BK_SHEET_*
    uint32_t selected_detent;   // 0=auto, 1=medium, 2=large
    float    corner_radius_pt;  // <= 0 = system default
    uint32_t zoom_source_id;    // fnv1a(source_id), 0 = auto from sheet_id
    float    zoom_x;            // source rect in presenting surface points
    float    zoom_y;
    float    zoom_w;
    float    zoom_h;
    float    zoom_corner_radius;
    float    align_x;           // optional hero alignment rect in sheet/cover points
    float    align_y;
    float    align_w;
    float    align_h;
    float    dimming_alpha;     // < 0 = system default
} BkHostedSheetConfig;
_Static_assert(sizeof(BkHostedSheetConfig) == 56, "BkHostedSheetConfig must be 56 bytes");

typedef struct {
    uint32_t surface_id;
    uint32_t flags;             // BK_SURFACE_*
    float    width_pt;
    float    height_pt;
    float    backing_scale;
    float    safe_top;
    float    safe_left;
    float    safe_bottom;
    float    safe_right;
    float    keyboard_height_pt;
    uint32_t selected_detent;   // 1=medium, 2=large (sheets)
    uint32_t pad;
} BkSurfaceInfo;
_Static_assert(sizeof(BkSurfaceInfo) == 48, "BkSurfaceInfo must be 48 bytes");

void     bk_surface_bind(uint64_t handle, uint32_t surface_id);
enum { BK_DETENT_MEDIUM, BK_DETENT_LARGE, BK_DETENT_FRACTION, BK_DETENT_HEIGHT, BK_DETENT_FIT };
typedef struct { uint32_t kind, id_hash; float value, reserved; } BkSheetDetent;
typedef struct {
    uint32_t version, count, selected, undimmed_through, flags;
    float fit_height_pt, corner_radius_pt, reserved;
    BkSheetDetent detents[4]; // increasing height, one-based selection
} BkSheetOptions;
_Static_assert(sizeof(BkSheetOptions) == 96, "BkSheetOptions");
uint32_t bk_surface_sheet_sync_detents(uint64_t handle, uint32_t sheet_id, uint32_t open,
    const BkHostedSheetConfig *cfg, const BkSheetOptions *options, BkSurfaceInfo *out_info);
uint32_t bk_surface_sheet_selected_detent(uint64_t handle, uint32_t sheet_id);

uint32_t bk_surface_page_info(uint64_t handle, uint32_t nav_level, BkSurfaceInfo *out_info);
uint32_t bk_surface_sheet_sync(uint64_t handle, uint32_t sheet_id, uint32_t open,
                               const BkHostedSheetConfig *cfg, BkSurfaceInfo *out_info);
// The AppKit headless host also links the UIKit renderer for cross-platform
// tests. Keep the extensions inert there and reuse its existing mock sheet.
// Internal Objective-C units share this header, so coalesce their fallbacks.
#if defined(BLOODKIT_INTERNAL_H) && !TARGET_OS_IPHONE
__attribute__((weak)) void bk_ios_commands_sync(uint64_t h, const BkIOSCommand *c, size_t n, const uint8_t *s, size_t len) {
    (void)h; (void)c; (void)n; (void)s; (void)len;
}
__attribute__((weak)) void bk_ios_drag_sync(uint64_t h, const BkIOSDragRegion *r, size_t n, const uint8_t *s, size_t len) {
    (void)h; (void)r; (void)n; (void)s; (void)len;
}
__attribute__((weak)) void bk_edit_menu_regions_sync(uint64_t h, const BkEditMenuRegion *r, size_t n,
    const BkContextMenuItem *items, size_t count, const uint8_t *s, size_t len) {
    (void)h; (void)r; (void)n; (void)items; (void)count; (void)s; (void)len;
}
__attribute__((weak)) uint32_t bk_edit_menu_presented_id(uint64_t h) { (void)h; return 0; }
__attribute__((weak)) uint32_t bk_surface_sheet_selected_detent(uint64_t h, uint32_t id) { (void)h; (void)id; return 0; }
__attribute__((weak)) uint32_t bk_surface_sheet_sync_detents(uint64_t handle, uint32_t sheet_id, uint32_t open,
    const BkHostedSheetConfig *cfg, const BkSheetOptions *opts, BkSurfaceInfo *info) {
    (void)handle; (void)sheet_id; (void)open; (void)cfg; (void)opts; (void)info;
    return 0;
}
#endif
// A sheet whose presenter is changing must wait for an interactive dismissal to finish or cancel.
uint32_t bk_surface_sheet_dismissing(uint64_t handle, uint32_t sheet_id);
uint32_t bk_surface_sheet_header_sync(uint64_t handle, uint32_t surface_id,
                                      const uint8_t *title, size_t title_len,
                                      uint32_t close_ax_id, uint32_t confirm_ax_id,
                                      const uint8_t *confirm_symbol, size_t confirm_symbol_len,
                                      const uint8_t *confirm_title, size_t confirm_title_len,
                                      uint32_t confirm_enabled, uint32_t tint_argb);
uint32_t bk_zoom_active_source_id(uint64_t handle);
void     bk_zoom_update_source_rect(uint64_t handle, uint32_t source_id,
                                    float x, float y, float w, float h,
                                    float corner_radius, uint32_t visible);
void     bk_zoom_set_alignment_rect(uint64_t handle, float x, float y, float w, float h);

// Hosted Native macOS NSPopover (authentic macOS 27 Liquid Glass popover + arrow hosting a Metal sub-surface)
// preferred_edge: 0=minX (left), 1=minY (top), 2=maxX (right), 3=maxY (bottom)
// flags: bit0=light_mode, bit1=semitransient (default transient)
uint32_t bk_mac_popover_sync(uint64_t handle, uint32_t popover_id, uint32_t open,
                             float anchor_x, float anchor_y, float anchor_w, float anchor_h,
                             float content_w, float content_h,
                             uint32_t preferred_edge, uint32_t flags,
                             BkSurfaceInfo *out_info);

// A real AppKit sheet on the window: its title, a Metal sub-surface for a form of form_h points (it scrolls when the
// window is too low for it), and Cancel (with BK_SHEET_HAS_CANCEL) and the confirm button in the bottom right corner. No
// confirm button without a confirm title. out_info->flags says once which button was pressed.
enum {
    BK_SHEET_CONFIRM_ENABLED = 1u << 0,
    BK_SHEET_HAS_CANCEL      = 1u << 1,
    BK_SHEET_QUEUE_ACTIONS   = 1u << 2, // queue BK_EV_SHEET_ACTION instead of returning flags at sync
    BK_SHEET_DESTRUCTIVE     = 1u << 14, // the confirm button destroys something. The same bit in the flags of both platforms
};
uint32_t bk_mac_sheet_sync(uint64_t handle, uint32_t sheet_id, uint32_t open, float form_h,
                           const uint8_t *title, size_t title_len,
                           const uint8_t *confirm, size_t confirm_len, uint32_t flags,
                           BkSurfaceInfo *out_info);

// Hosted Native macOS NSToolbar (real macOS 26/27 NSToolbar, NSToolbarPlatterView,
// NSSearchToolbarItem, NSMenuToolbarItem, ExtraLarge NSSegmentedControl, overflow menu,
// inactive window dimming, window title & subtitle, and scroll-edge integration)
enum {
    BK_MTB_ENABLED     = 1u << 0,
    BK_MTB_COMPACT     = 1u << 1, // NSWindowToolbarStyleUnifiedCompact (default: Unified)
    BK_MTB_SHOW_TITLE  = 1u << 2, // NSWindowTitleVisible (shows window.title + window.subtitle)
    BK_MTB_LIGHT_MODE  = 1u << 3,
    BK_MTB_SHOW_LABELS = 1u << 4, // NSToolbarDisplayModeIconAndLabel (default: IconOnly)
    BK_MTB_CUSTOMIZABLE   = 1u << 5, // allowsUserCustomization
    BK_MTB_AUTOSAVE       = 1u << 6, // autosavesConfiguration
    BK_MTB_STYLE_EXPANDED = 1u << 7, // NSWindowToolbarStyleExpanded
};

enum {
    BK_MTB_SEP_AUTO   = 0,
    BK_MTB_SEP_NONE   = 1,
    BK_MTB_SEP_LINE   = 2,
    BK_MTB_SEP_SHADOW = 3,
};

enum {
    BK_MTB_ITEM_BUTTON          = 1,
    BK_MTB_ITEM_SEGMENTED       = 2,
    BK_MTB_ITEM_SEARCH          = 3,
    BK_MTB_ITEM_FLEX_SPACE      = 4,
    BK_MTB_ITEM_SPACE           = 5,
    BK_MTB_ITEM_SIDEBAR_TRACK   = 6,
    BK_MTB_ITEM_INSPECTOR_TRACK = 7,
    BK_MTB_ITEM_MENU            = 8,
    BK_MTB_ITEM_SLIDER          = 9,
    BK_MTB_ITEM_GROUP           = 10,
    BK_MTB_ITEM_TOGGLE_SIDEBAR  = 11,
    BK_MTB_ITEM_TOGGLE_INSPECTOR = 12,
};

enum {
    BK_MTB_IFLAG_DISABLED      = 1u << 0,
    BK_MTB_IFLAG_PROMINENT     = 1u << 1,
    BK_MTB_IFLAG_NAVIGATIONAL  = 1u << 2,
    BK_MTB_IFLAG_CENTERED      = 1u << 3,
    BK_MTB_IFLAG_FORCE_VALUE   = 1u << 4,
    BK_MTB_IFLAG_HAS_TINT      = 1u << 5,
    BK_MTB_IFLAG_HIGH_PRIORITY = 1u << 6, // NSToolbarItemVisibilityPriorityHigh
    BK_MTB_IFLAG_NO_INDICATOR  = 1u << 7, // NSMenuToolbarItem.showsIndicator = NO
    BK_MTB_IFLAG_UNBORDERED    = 1u << 8, // item.bordered = NO (default: YES -> NSToolbarPlatterView)
    BK_MTB_IFLAG_OVER_INSPECTOR = 1u << 9, // stands over the inspector and comes and goes with its edge
    BK_MTB_IFLAG_DESTRUCTIVE   = 1u << 10, // the button destroys something
};

enum {
    BK_MTB_POLL_ACTIVE    = 1u << 0,
    BK_MTB_POLL_CLICKED   = 1u << 1,
    BK_MTB_POLL_CHANGED   = 1u << 2,
    BK_MTB_POLL_SUBMITTED = 1u << 3,
    BK_MTB_POLL_FOCUSED   = 1u << 4,
};

typedef struct {
    uint32_t flags;           // BK_MTB_*
    uint32_t separator_style; // BK_MTB_SEP_*
    uint32_t title_off;
    uint32_t title_len;
    uint32_t subtitle_off;
    uint32_t subtitle_len;
} BkMacToolbarConfig;
_Static_assert(sizeof(BkMacToolbarConfig) == 24, "BkMacToolbarConfig must be 24 bytes");

typedef struct {
    uint32_t item_id;         // fnv1a(id)
    uint32_t kind;            // BK_MTB_ITEM_*
    uint32_t flags;           // BK_MTB_IFLAG_*
    uint32_t menu_off;        // slice into BkContextMenuItem array (for BK_MTB_ITEM_MENU)
    uint32_t menu_count;
    uint32_t label_off;       // accessible label / overflow menu title
    uint32_t label_len;
    uint32_t title_off;       // visible button title (empty for icon-only button)
    uint32_t title_len;
    uint32_t symbol_off;      // SF Symbol name
    uint32_t symbol_len;
    uint32_t tooltip_off;     // tooltip string
    uint32_t tooltip_len;
    uint32_t items_off;       // '\t'-joined segment labels OR "placeholder\ttext" for SEARCH OR "sym\tlbl\t..." for GROUP
    uint32_t items_len;
    float    preferred_w;     // preferred width (pt) for SEARCH, SEGMENTED, or SLIDER (<= 0 = AppKit auto)
    double   value;           // selected segment index (SEGMENTED) or live slider value (SLIDER)
    double   min_val;         // SLIDER min value
    double   max_val;         // SLIDER max value
    float    tint_r;
    float    tint_g;
    float    tint_b;
    float    tint_a;
    uint32_t edit_rev;        // SEARCH: latest native edit revision observed by app (0 = none/legacy)
    uint32_t _rev_pad;
} BkMacToolbarItem;
_Static_assert(sizeof(BkMacToolbarItem) == 112, "BkMacToolbarItem must be 112 bytes");

typedef struct {
    uint32_t active;
    float    height_pt;       // live toolbar / titlebar height (e.g. 52.0 pt on macOS 27 Unified)
    float    content_top_y;   // Y where content below toolbar begins (= height_pt when fullSizeContentView)
    uint32_t pad;
} BkMacToolbarLayout;
_Static_assert(sizeof(BkMacToolbarLayout) == 16, "BkMacToolbarLayout must be 16 bytes");

void     bk_mac_toolbar_sync(uint64_t handle,
                             const BkMacToolbarConfig *cfg,
                             const BkMacToolbarItem *items, size_t item_count,
                             const BkContextMenuItem *menu_items, size_t menu_item_count,
                             const uint8_t *strings, size_t strings_len);
void     bk_mac_toolbar_layout(uint64_t handle, BkMacToolbarLayout *out_layout);
uint32_t bk_mac_toolbar_poll_item(uint64_t handle, uint32_t item_id, double *out_value);
uint32_t bk_mac_toolbar_poll_search(uint64_t handle, uint32_t item_id,
                                    uint32_t *out_flags, uint8_t *out_buf, size_t cap);
void     bk_mac_toolbar_set_search_focus(uint64_t handle, uint32_t item_id, uint32_t focused);

// The panes of a Settings window as a preference-style NSToolbar (no-op on iOS). A click queues BK_EV_SETTINGS_PANE.
typedef struct BkSettingsPaneItem {
    uint32_t id_off, id_len;
    uint32_t title_off, title_len;
    uint32_t symbol_off, symbol_len;
} BkSettingsPaneItem;
_Static_assert(sizeof(BkSettingsPaneItem) == 24, "BkSettingsPaneItem must be 24 bytes");
void     bk_settings_toolbar_sync(uint64_t handle, const BkSettingsPaneItem *items, size_t count, uint32_t selected,
                                  const uint8_t *strings, size_t strings_len);

// Hosted Native macOS NSSplitViewController (3-pane Sidebar + Content + Inspector,
// real AppKit sliding collapse/expand animations, native dividers & resize cursor,
// NSTrackingSeparatorToolbarItem alignment, autosaveName, inspector allowsFullHeightLayout,
// clear Metal canvas over sidebar/inspector, and presentsWithTransaction lockstep during motion)
enum {
    BK_MSPLIT_ENABLED               = 1u << 0,
    BK_MSPLIT_HAS_SIDEBAR           = 1u << 1,
    BK_MSPLIT_HAS_INSPECTOR         = 1u << 2,
    BK_MSPLIT_SIDEBAR_OPEN          = 1u << 3,
    BK_MSPLIT_INSPECTOR_OPEN        = 1u << 4,
    BK_MSPLIT_INSPECTOR_FULL_HEIGHT = 1u << 5,
    BK_MSPLIT_COVERED               = 1u << 6,  // the canvas covers the panes and takes every click
};

typedef struct {
    uint32_t flags;             // BK_MSPLIT_*
    float    sidebar_init_w;    // initial width when no autosaved width exists (default 220)
    float    sidebar_min_w;     // default 180
    float    sidebar_max_w;     // default 320
    float    content_min_w;     // default 280
    float    inspector_init_w;  // initial width when no autosaved width exists (default 290)
    float    inspector_min_w;   // default 240
    float    inspector_max_w;   // default 400
    uint32_t autosave_off;      // optional autosaveName string slice
    uint32_t autosave_len;
} BkMacSplitConfig;
_Static_assert(sizeof(BkMacSplitConfig) == 40, "BkMacSplitConfig must be 40 bytes");

typedef struct {
    uint32_t active;
    uint32_t sidebar_visible;
    uint32_t inspector_visible;
    uint32_t sidebar_collapsed;
    uint32_t inspector_collapsed;
    uint32_t animating;         // 1 while AppKit slides a pane open or shut, or one waits for that to add or remove another
    float    sidebar_x;
    float    sidebar_y;
    float    sidebar_w;
    float    sidebar_h;
    float    content_x;
    float    content_y;
    float    content_w;
    float    content_h;
    float    inspector_x;
    float    inspector_y;
    float    inspector_w;
    float    inspector_h;
    float    sidebar_safe_top;
    float    content_safe_top;
    float    inspector_safe_top;
    float    pad;
} BkMacSplitLayout;
_Static_assert(sizeof(BkMacSplitLayout) == 88, "BkMacSplitLayout must be 88 bytes");

void bk_mac_split_sync(uint64_t handle, const BkMacSplitConfig *cfg,
                       const uint8_t *strings, size_t strings_len);
void bk_mac_split_layout(uint64_t handle, BkMacSplitLayout *out_layout);
void bk_mac_split_toggle_sidebar(uint64_t handle);
void bk_mac_split_toggle_inspector(uint64_t handle);
void bk_mac_split_set_open(uint64_t handle, int32_t sidebar_open, int32_t inspector_open, uint32_t animated);

void     bk_surface_layout_margins(uint64_t handle, float *out_leading, float *out_trailing);

// Live OS System Colors (resolved from UIColor.system* / NSColor.system* for mode + Increase Contrast)
// Packed 0xAARRGGBB in sRGB.
typedef struct {
    uint32_t blue;
    uint32_t red;
    uint32_t orange;
    uint32_t yellow;
    uint32_t green;
    uint32_t mint;
    uint32_t teal;
    uint32_t cyan;
    uint32_t indigo;
    uint32_t purple;
    uint32_t pink;
    uint32_t brown;
    uint32_t gray;
    uint32_t gray2;
    uint32_t gray3;
    uint32_t gray4;
    uint32_t gray5;
    uint32_t gray6;
    uint32_t label;
    uint32_t secondary_label;
    uint32_t tertiary_label;
    uint32_t bg;
    uint32_t secondary_bg;
    uint32_t grouped_bg;
    uint32_t secondary_grouped_bg;
    uint32_t separator;
    uint32_t selected_content_bg;
    uint32_t unemphasized_selected_bg;
    uint32_t alternating_row_bg;
    uint32_t selected_control_text;
    uint32_t alternate_selected_control_text;
    uint32_t quinary_label;
} BkSystemColors;
_Static_assert(sizeof(BkSystemColors) == 128, "BkSystemColors must be 128 bytes");

void     bk_get_system_colors(uint64_t handle, uint32_t is_light, uint32_t high_contrast, BkSystemColors *out_colors);

// Live OS Dynamic Type Text Style Point Sizes (UIFont.preferredFontForTextStyle: on iOS, system sizes on macOS)
enum {
    BK_TEXT_STYLE_BODY        = 0,
    BK_TEXT_STYLE_HEADLINE    = 1,
    BK_TEXT_STYLE_SUBHEADLINE = 2,
    BK_TEXT_STYLE_CALLOUT     = 3,
    BK_TEXT_STYLE_FOOTNOTE    = 4,
    BK_TEXT_STYLE_CAPTION1    = 5,
    BK_TEXT_STYLE_CAPTION2    = 6,
    BK_TEXT_STYLE_TITLE1      = 7,
    BK_TEXT_STYLE_TITLE2      = 8,
    BK_TEXT_STYLE_TITLE3      = 9,
    BK_TEXT_STYLE_LARGE_TITLE = 10,
};
float    bk_text_style_size(uint32_t style);

// Hosted Native iOS Context Menu Regions (UIContextMenuInteraction with Lifted Metal Preview)
enum {
    BK_CTXMENU_MASK_UNDERNEATH = 1u << 0, // cover underlying Metal row with mask_rgba while lifted
    BK_CTXMENU_LIGHT_MODE      = 1u << 1, // light UI appearance
    BK_CTXMENU_OCCLUDED        = 1u << 2, // occluded by higher-z modal/chrome
    BK_CTXMENU_PLATTER         = 1u << 3, // lift it on a plate of mask_rgba with a margin, for a picture with text below it
};

typedef struct {
    uint32_t region_id;         // stable fnv1a(id)
    uint32_t flags;             // BK_CTXMENU_*
    float    x;                 // region rect in surface points
    float    y;
    float    w;
    float    h;
    float    corner_radius;     // lifted preview corner radius (pt)
    int32_t  z_index;           // hit priority (higher wins)
    uint32_t item_off;          // slice into BkContextMenuItem array
    uint32_t item_count;
    uint32_t primary_action_id; // non-zero: tapping lifted preview emits BK_EV_MENU_ACTION (a=action_id, b=region_id, c=1)
    uint32_t mask_rgba;         // packed 0xAARRGGBB cover color when BK_CTXMENU_MASK_UNDERNEATH
    float    clip_x;            // optional clip rect (clip_w <= 0 => full surface)
    float    clip_y;
    float    clip_w;
    float    clip_h;
} BkContextMenuRegion;
_Static_assert(sizeof(BkContextMenuRegion) == 64, "BkContextMenuRegion must be 64 bytes");

void     bk_context_menu_regions_sync(uint64_t handle,
                                      const BkContextMenuRegion *regions, size_t region_count,
                                      const BkContextMenuItem *items, size_t item_count,
                                      const uint8_t *strings, size_t strings_len);
uint32_t bk_context_menu_lifted_id(uint64_t handle);

// Locale-Aware Natural Text Comparison & High-Speed Cached Sorting (localizedStandardCompare order)
int32_t  bk_locale_compare(const uint8_t *a, size_t a_len, const uint8_t *b, size_t b_len);
uint64_t bk_locale_sort_cache_create(const uint8_t *arena, size_t arena_len,
                                     const uint32_t *offs, const uint32_t *lens, size_t count);
void     bk_locale_sort_cache_destroy(uint64_t cache_handle);
void     bk_locale_sort_cache_sort(uint64_t cache_handle, uint32_t ascending,
                                   uint32_t *out_indices, size_t count);
void     bk_locale_sort_cache_sort_subset(uint64_t cache_handle, uint32_t ascending,
                                          uint32_t *inout_indices, size_t count);

// Global System Reduce Motion Query & Test Override (macOS & iOS)
// Synced automatically from NSWorkspace / UIAccessibility so springs, sheets, nav stacks & chrome
// honor Reduce Motion by default without apps calling *_reduced.
uint32_t bk_reduce_motion_enabled(void);
void     bk_reduce_motion_set_system(uint32_t enabled);
void     bk_reduce_motion_set_override(int32_t mode); // -1=follow system, 0=force off, 1=force on

// Hosted Native macOS Sidebar Source List (view-based NSOutlineView, NSTableViewStyleSourceList)
// Hosted directly inside NSSplitViewController's sidebar item so rows stay locked during slides,
// inherit macOS 27 Liquid Glass vibrancy, inactive window dimming, hover-only section chevrons,
// Sidebar Icon Size (Small/Medium/Large), arrow keys, type-select, VoiceOver & context menus.
enum {
    BK_MSBL_ENABLED         = 1u << 0,
    BK_MSBL_LIGHT_MODE      = 1u << 1,
    BK_MSBL_HAS_SELECTION   = 1u << 2,
    BK_MSBL_FORCE_SELECTION = 1u << 3,
    BK_MSBL_KEEP_FOCUS      = 1u << 4,  // clicks on rows leave the keyboard with the canvas
    BK_MSBL_CARDS           = 1u << 5,  // pinned rows are cards in two columns above the list
    BK_MSBL_MOVES           = 1u << 6,  // rows with BK_MSBL_IFLAG_DRAGGABLE can be dragged
};

enum {
    BK_MSBL_ITEM_SECTION = 1,
    BK_MSBL_ITEM_ROW     = 2,
    BK_MSBL_ITEM_TAG     = 3,
};

enum {
    BK_MSBL_IFLAG_EXPANDED    = 1u << 0,
    BK_MSBL_IFLAG_COLLAPSIBLE = 1u << 1,
    BK_MSBL_IFLAG_HAS_TINT    = 1u << 2,
    BK_MSBL_IFLAG_DISABLED    = 1u << 3,
    BK_MSBL_IFLAG_HAS_BADGE   = 1u << 4,
    BK_MSBL_IFLAG_PINNED      = 1u << 5,  // a pinned row, or the section of the pinned rows
    BK_MSBL_IFLAG_DRAGGABLE   = 1u << 6,
    BK_MSBL_IFLAG_NESTS       = 1u << 7,  // other rows can be dropped on it
    BK_MSBL_IFLAG_FOLDER      = 1u << 8,  // a row that holds the rows with its id as their parent
    BK_MSBL_IFLAG_COUNTS      = 1u << 9,  // it has a count, also when that is 0 and no badge says so. A card shows the 0
};

enum {
    BK_MSBL_POLL_ACTIVE   = 1u << 0,
    BK_MSBL_POLL_SELECTED = 1u << 1,
    BK_MSBL_POLL_TOGGLED  = 1u << 2,
    BK_MSBL_POLL_MENU     = 1u << 3,
    BK_MSBL_POLL_MOVED    = 1u << 4,
    BK_MSBL_POLL_FOOTER   = 1u << 5,
};

// Where a dragged row was dropped
enum {
    BK_MSBL_MOVE_NONE   = 0,
    BK_MSBL_MOVE_BEFORE = 1,  // beside move_target_id
    BK_MSBL_MOVE_AFTER  = 2,
    BK_MSBL_MOVE_INTO   = 3,  // on move_target_id
    BK_MSBL_MOVE_PIN    = 4,  // at move_index of the pinned rows
    BK_MSBL_MOVE_UNPIN  = 5,  // at move_index of the rows that are not pinned
};

typedef struct {
    uint32_t flags;             // BK_MSBL_*
    uint32_t selected_id;       // fnv1a(selected row id), 0 = none
    float    bottom_inset;      // reserved bottom height in pt (e.g. footer meter / mini-player)
    uint32_t footer_id;         // fnv1a(id of the button at the bottom), 0 = none
    uint32_t pin_title_off;     // heading above the cards, in strings arena
    uint32_t pin_title_len;
    uint32_t unpin_off;         // caption of the place that unpins a card
    uint32_t unpin_len;
    uint32_t footer_label_off;
    uint32_t footer_label_len;
    uint32_t footer_symbol_off;
    uint32_t footer_symbol_len;
} BkMacSidebarConfig;
_Static_assert(sizeof(BkMacSidebarConfig) == 48, "BkMacSidebarConfig must be 48 bytes");

typedef struct {
    uint32_t item_id;           // stable fnv1a(id)
    uint32_t parent_id;         // 0 for top-level section or root row; item_id of the section or folder for a child row
    uint32_t kind;              // BK_MSBL_ITEM_*
    uint32_t flags;             // BK_MSBL_IFLAG_*
    uint32_t label_off;         // UTF-8 label in strings arena
    uint32_t label_len;
    uint32_t symbol_off;        // SF Symbol name in strings arena
    uint32_t symbol_len;
    uint32_t badge_off;         // optional badge text (e.g. "42") in strings arena
    uint32_t badge_len;
    uint32_t menu_off;          // slice into BkContextMenuItem array
    uint32_t menu_count;
    float    tint_r;            // sRGB tint when BK_MSBL_IFLAG_HAS_TINT
    float    tint_g;
    float    tint_b;
    float    tint_a;
    uint32_t image_tex;         // optional texture shown as a small rounded picture instead of the symbol
    uint32_t pad;
} BkMacSidebarItem;
_Static_assert(sizeof(BkMacSidebarItem) == 72, "BkMacSidebarItem must be 72 bytes");

typedef struct {
    uint32_t flags;             // BK_MSBL_POLL_*
    uint32_t selected_id;       // newly selected row item_id (when POLL_SELECTED)
    uint32_t toggled_id;        // section item_id collapsed/expanded (when POLL_TOGGLED)
    uint32_t toggled_expanded;  // 1 = expanded, 0 = collapsed
    uint32_t menu_item_id;      // chosen menu item id (when POLL_MENU)
    uint32_t menu_row_id;       // row item_id right-clicked (when POLL_MENU)
    uint32_t moved_id;          // row item_id that was dragged (when POLL_MOVED)
    uint32_t move_kind;         // BK_MSBL_MOVE_*
    uint32_t move_target_id;
    uint32_t move_index;
} BkMacSidebarPoll;
_Static_assert(sizeof(BkMacSidebarPoll) == 40, "BkMacSidebarPoll must be 40 bytes");

// The iPad's sidebar takes the same rows and answers the same polls.

void bk_mac_sidebar_sync(uint64_t handle,
                         const BkMacSidebarConfig *cfg,
                         const BkMacSidebarItem *items, size_t item_count,
                         const BkContextMenuItem *menu_items, size_t menu_item_count,
                         const uint8_t *strings, size_t strings_len);
void bk_mac_sidebar_poll(uint64_t handle, BkMacSidebarPoll *out_poll);

// Who has the keyboard (macOS). The page is one view, so its lists are told apart by the page itself.
// Once an app has called `bk_mac_page_keys`, a click no longer gives the page the keyboard by itself: the page asks for it
// with `bk_mac_keys_move` when the click hits something that takes keys, and a click on a label leaves the keyboard alone.
enum {
    BK_KEYS_TO_PAGE   = 1, // the page takes the keyboard
    BK_KEYS_NEXT      = 2, // on to what follows the page (Tab)
    BK_KEYS_PREVIOUS  = 3, // back to what comes before it (Shift+Tab)
};
// `scroll_id`: the list that Page Up, Page Down, Home and End scroll (0: the one under the pointer).
void bk_mac_page_keys(uint64_t handle, uint32_t scroll_id);
void bk_mac_keys_move(uint64_t handle, uint32_t to);

// Hosted Native iOS Two-Column UISplitViewController (Open iPhone Duo / iPad)
// Hosts two independent UINavigationController stacks (Primary & Secondary), each with its own
// UINavigationBar and BKIOSCanvasView Metal surface, automatically collapsing to a single
// compact navigation stack when folded and expanding side-by-side when unfolded.
enum {
    BK_ISPLIT_ENABLED              = 1u << 0,
    BK_ISPLIT_LIGHT_MODE           = 1u << 1,
    BK_ISPLIT_HAS_TINT             = 1u << 2,
    BK_ISPLIT_HIDE_DISPLAY_BTN     = 1u << 3,
    BK_ISPLIT_SHOW_SECONDARY       = 1u << 4,
    BK_ISPLIT_PRIMARY_PREF_LARGE   = 1u << 5,
    BK_ISPLIT_SECONDARY_PREF_LARGE = 1u << 6,
    BK_ISPLIT_PRIMARY_SEARCH       = 1u << 7,
    BK_ISPLIT_SEARCH_HIDES_SCROLL  = 1u << 8,
    BK_ISPLIT_SEARCH_FORCE_TEXT    = 1u << 9,
    BK_ISPLIT_REVEAL_SECONDARY     = 1u << 10,  // once: hide a primary column over it, go back to it when collapsed
    BK_ISPLIT_TOGGLE_PRIMARY       = 1u << 11,  // once: bring a primary column that is away over the secondary, or take it away
};

enum {
    BK_ISPLIT_COL_PRIMARY   = 0,
    BK_ISPLIT_COL_SECONDARY = 1,
};

typedef struct {
    uint32_t flags;             // BK_ISPLIT_*
    float    primary_fraction;  // preferredPrimaryColumnWidthFraction (0 => 0.38 default)
    float    primary_min_w;     // minimumPrimaryColumnWidth (0 => 300 default)
    float    primary_max_w;     // maximumPrimaryColumnWidth (0 => 420 default)
    float    tint_r;
    float    tint_g;
    float    tint_b;
    float    tint_a;
    uint32_t search_ph_off;
    uint32_t search_ph_len;
    uint32_t search_text_off;
    uint32_t search_text_len;
    uint32_t search_rev;      // latest native search edit revision observed by app (0 = none/legacy)
    uint32_t secondary_page;  // fnv1a of what the second column shows (0 = not said): another one is a new page
} BkIOSSplitConfig;
_Static_assert(sizeof(BkIOSSplitConfig) == 56, "BkIOSSplitConfig must be 56 bytes");

typedef struct {
    uint32_t active;            // 1 when hosted UISplitViewController is attached
    uint32_t collapsed;         // 1 when compact (single column), 0 when two columns side-by-side
    uint32_t primary_visible;   // 1 when primary column is visible
    uint32_t secondary_visible; // 1 when secondary column is visible
    float    primary_w;         // live primary column width in pt
    float    secondary_w;       // live secondary column width in pt
} BkIOSSplitLayout;
_Static_assert(sizeof(BkIOSSplitLayout) == 24, "BkIOSSplitLayout must be 24 bytes");

void     bk_ios_split_sync(uint64_t handle,
                           const BkIOSSplitConfig *cfg,
                           const BkHostedNavLevel *primary_levels, size_t primary_count,
                           const BkHostedNavLevel *secondary_levels, size_t secondary_count,
                           const BkHostedBarButton *buttons, size_t button_count,
                           const BkContextMenuItem *menu_items, size_t menu_item_count,
                           const uint8_t *strings, size_t strings_len);
void     bk_ios_split_layout(uint64_t handle, BkIOSSplitLayout *out_layout);
// Where the detail column's next push zooms out of, in points of the window (no-op on macOS). An empty source clears it.
void     bk_ios_split_set_secondary_zoom(uint64_t handle, const uint8_t *source_id, size_t source_len,
                                         float x, float y, float w, float h, float corner_radius);
uint32_t bk_ios_split_page_info(uint64_t handle, uint32_t column, uint32_t nav_level, BkSurfaceInfo *out_info);

// Hosted Native iOS Swipeable List Rows (clear insetGrouped UICollectionView inside BKIOSHostedScrollView)
enum {
    BK_SWIPE_ACT_DESTRUCTIVE = 1u << 0,
    BK_SWIPE_ACT_LEADING     = 1u << 1,
    BK_SWIPE_ACT_HAS_COLOR   = 1u << 2,
};

enum {
    BK_SWIPE_ROW_LIGHT_MODE    = 1u << 0,
    BK_SWIPE_ROW_OCCLUDED      = 1u << 1,
    BK_SWIPE_ROW_FULL_LEADING  = 1u << 2,
    BK_SWIPE_ROW_FULL_TRAILING = 1u << 3,
};

typedef struct {
    uint32_t action_id;     // fnv1a(act.id)
    uint32_t flags;         // BK_SWIPE_ACT_*
    uint32_t title_off;
    uint32_t title_len;
    uint32_t symbol_off;
    uint32_t symbol_len;
    uint32_t id_str_off;    // raw act.id string for EV_SWIPE_ACTION text
    uint32_t id_str_len;
    float    r;
    float    g;
    float    b;
    float    a;
} BkNativeSwipeAction;
_Static_assert(sizeof(BkNativeSwipeAction) == 48, "BkNativeSwipeAction must be 48 bytes");

typedef struct {
    uint32_t row_id;        // fnv1a(row_id)
    uint32_t flags;         // BK_SWIPE_ROW_*
    int32_t  z_index;
    uint32_t action_off;
    uint32_t action_count;
    uint32_t id_str_off;    // raw row_id string for EV_SWIPE_ACTION text
    uint32_t id_str_len;
    uint32_t pad;
    float    x;
    float    y;
    float    w;
    float    h;
    float    clip_x;
    float    clip_y;
    float    clip_w;
    float    clip_h;
} BkNativeSwipeRow;
_Static_assert(sizeof(BkNativeSwipeRow) == 64, "BkNativeSwipeRow must be 64 bytes");

void     bk_native_swipe_rows_sync(uint64_t handle,
                                   const BkNativeSwipeRow *rows, size_t row_count,
                                   const BkNativeSwipeAction *actions, size_t action_count,
                                   const uint8_t *strings, size_t strings_len);
uint32_t bk_native_swipe_poll(uint64_t handle, uint32_t row_id);
uint32_t bk_native_swipe_is_held(uint64_t handle, uint32_t row_id);

// Hosted Native Drag-to-Reorder Rows:
// - iOS/Duo: UICollectionViewDragDelegate + UICollectionViewDropDelegate (hold anywhere to lift,
//   neighboring rows slide apart to open gap, edit-mode UICellAccessoryReorder grabber, hold-menu coexistence)
//   + UIAccessibilityCustomAction ("Move Up" / "Move Down").
// - macOS: an NSDraggingSession with an item for each row, NSTableView's line where they would land, and
//   NSAccessibilityCustomAction ("Move Up" / "Move Down").
// BK_EV_ROW_REORDERED: a = list, b = from, c = to, text_off = section, text_len = row, all but b and c as hashes of
// their ids. mods 1 is a single row's move (always so on iOS); mods 0 is a drop of the rows a Mac drag picked up, and
// then c is a slot between rows, and b and c are UINT32_MAX when it was called off.
enum {
    BK_REORDER_ROW_LIGHT_MODE = 1u << 0,
    BK_REORDER_ROW_OCCLUDED   = 1u << 1,
    BK_REORDER_ROW_EDIT_MODE  = 1u << 2, // iOS: show UICellAccessoryReorder grabber
    BK_REORDER_ROW_VARIED     = 1u << 3, // the rows of its section differ in height
};

typedef struct {
    uint32_t row_id;        // fnv1a(row.full_id)
    uint32_t col_id_hash;   // fnv1a(col.id)
    uint32_t row_index;     // 0-based index in section/list
    uint32_t total_rows;    // total rows in section/list
    uint32_t flags;         // BK_REORDER_ROW_*
    int32_t  z_index;
    float    x;
    float    y;
    float    w;
    float    h;
    float    clip_x;
    float    clip_y;
    float    clip_w;
    float    clip_h;
    uint32_t section_hash;  // fnv1a(section.id)
    uint32_t pad1;
} BkNativeReorderRow;
_Static_assert(sizeof(BkNativeReorderRow) == 64, "BkNativeReorderRow must be 64 bytes");

void     bk_native_reorder_sync(uint64_t handle, const BkNativeReorderRow *rows, size_t count);
// Where the rows of the section being dragged may land. Heights are points from the top of what `scroll_id` scrolls.
typedef struct {
    double   top;
    double   rows_y;
    double   bottom;
    double   row_h;      // from one row to the next
    float    view_x;     // the part of the window the list shows in
    float    view_y;
    float    view_w;
    float    view_h;
    uint32_t scroll_id;
    uint32_t count;      // rows in the section
} BkReorderArea;
_Static_assert(sizeof(BkReorderArea) == 56, "BkReorderArea must be 56 bytes");

typedef struct {
    float    x;          // the row in the window
    float    y;
    float    w;
    float    h;
    float    picture_y;  // how far down the picture it is
    uint32_t pressed;    // the one under the mouse
} BkReorderDragRow;
_Static_assert(sizeof(BkReorderDragRow) == 24, "BkReorderDragRow must be 24 bytes");

// Begins the drag of `lifted_count` rows, with a picture of those on screen drawn from the instances
uint32_t bk_mac_begin_row_reorder_drag(uint64_t handle, uint32_t col_id_hash, uint32_t from_index, uint32_t lifted_count,
                                       const BkReorderArea *area, size_t area_count,
                                       const BkReorderDragRow *rows, size_t row_count,
                                       const BkFrameHeader *hdr,
                                       const BkUIInstance *ui, size_t ui_count,
                                       const BkCardInstance *cards, size_t card_count,
                                       const BkGlyphInstance *glyphs, size_t glyph_count);
// Every frame while it lasts: where the section is now, or no area when it isn't on the page
void     bk_mac_track_row_reorder_drag(uint64_t handle, const BkReorderArea *area, size_t area_count);
// Before either of the two, for a section whose rows differ in height: where the row `first` begins, where each one built
// after it does, and where the last one ends, as heights like those in BkReorderArea. None if all are `row_h` high.
void     bk_mac_set_reorder_edges(uint64_t handle, uint32_t first, const double *edges, size_t count);

// Native Audio Playback (AVAudioPlayer), System Now Playing (MPNowPlayingInfoCenter) & Media Keys (MPRemoteCommandCenter)
enum {
    BK_AUDIO_STATUS_PLAYING  = 1u << 0,
    BK_AUDIO_STATUS_FINISHED = 1u << 1,
    BK_AUDIO_STATUS_VALID    = 1u << 2,
};

enum {
    BK_MEDIA_CMD_PLAY   = 1u << 0,
    BK_MEDIA_CMD_PAUSE  = 1u << 1,
    BK_MEDIA_CMD_TOGGLE = 1u << 2,
    BK_MEDIA_CMD_NEXT   = 1u << 3,
    BK_MEDIA_CMD_PREV   = 1u << 4,
    BK_MEDIA_CMD_SEEK   = 1u << 5,
    BK_MEDIA_CMD_ALL    = 0x3Fu,
    // Not in ALL: the lock screen shows these in place of next and previous. Set by bk_media_commands_enable_skip.
    BK_MEDIA_CMD_SKIP_FORWARD  = 1u << 6,
    BK_MEDIA_CMD_SKIP_BACKWARD = 1u << 7,
};

enum {
    BK_MEDIA_EV_PLAY               = 1,
    BK_MEDIA_EV_PAUSE              = 2,
    BK_MEDIA_EV_TOGGLE_PLAY_PAUSE  = 3,
    BK_MEDIA_EV_NEXT               = 4,
    BK_MEDIA_EV_PREV               = 5,
    BK_MEDIA_EV_SEEK               = 6, // ev.x = target position in seconds
    BK_MEDIA_EV_INTERRUPTION_BEGAN = 7, // iOS audio interruption (e.g. phone call)
    BK_MEDIA_EV_INTERRUPTION_ENDED = 8, // iOS audio interruption ended, ev.x = 1 if the system says to resume
    BK_MEDIA_EV_ROUTE_UNPLUGGED    = 9, // iOS headphones / AirPods disconnected
    BK_MEDIA_EV_SKIP_FORWARD       = 10, // ev.x = seconds
    BK_MEDIA_EV_SKIP_BACKWARD      = 11, // ev.x = seconds
    BK_MEDIA_EV_SESSION_LOST       = 12, // iOS refused bk_audio_session_set, or its media services restarted
};

enum {
    BK_AUDIO_SESSION_INACTIVE     = 0,
    BK_AUDIO_SESSION_PLAYBACK     = 1,
    BK_AUDIO_SESSION_SPOKEN_AUDIO = 2,
    BK_AUDIO_SESSION_AMBIENT      = 3,
};

uint32_t bk_audio_open_file(const uint8_t *path, size_t path_len);
void     bk_audio_play(uint32_t player_id);
void     bk_audio_pause(uint32_t player_id);
void     bk_audio_stop(uint32_t player_id);
void     bk_audio_close(uint32_t player_id);
void     bk_audio_seek(uint32_t player_id, double time_s);
void     bk_audio_set_volume(uint32_t player_id, float volume_01);
void     bk_audio_set_rate(uint32_t player_id, float rate);
void     bk_audio_set_loops(uint32_t player_id, int32_t loops);
uint32_t bk_audio_status(uint32_t player_id, double *out_elapsed, double *out_duration);
// iOS: sets up and activates the app's AVAudioSession, or gives it up with INACTIVE. Any thread; calls take turns, and INACTIVE
// wins over an activation that began before it, which then returns 0. Returns 1 on success, and always 1 on macOS, which has no
// audio session. A failure leaves the mode as it was.
uint32_t bk_audio_session_set(uint32_t mode);
// Main thread. The same without waiting for iOS, which can take long. If it refuses to activate, or the mode is unknown, the
// window gets BK_MEDIA_EV_SESSION_LOST. An activation that a later INACTIVE overtook tells nothing.
void     bk_audio_session_request(uint64_t handle, uint32_t mode);

// `artwork` is a file path or an http(s) address of up to 20 MiB. It loads in the background, at most 1024 pixels wide and high,
// and joins the metadata when it is there.
void     bk_now_playing_set(const uint8_t *title, size_t title_len,
                            const uint8_t *artist, size_t artist_len,
                            const uint8_t *album, size_t album_len,
                            const uint8_t *artwork, size_t artwork_len,
                            double duration_s, double elapsed_s,
                            float rate, uint32_t is_playing);
void     bk_now_playing_clear(void);
void     bk_media_commands_enable(uint64_t handle, uint32_t mask);
// The same, with buttons that skip by seconds. 0 leaves that button out.
void     bk_media_commands_enable_skip(uint64_t handle, uint32_t mask, double forward_s, double backward_s);
// Main thread: what a remote control or the audio session sends to a window, as BK_EV_MEDIA_COMMAND
void     bk_host_push_media_event(uint64_t handle, uint32_t cmd, float value);

// Atomic App Data File Storage (iOS: Documents/, macOS: Application Support/<BundleID>/)
// Works inside @export("bk_ios_app_*") and @export("bk_macos_live_tick") via BkHost with no size limit.
// bk_app_data_read returns the full byte length (copying min(len, cap) into out_buf), or 0 if absent.
uint32_t bk_app_data_write(const uint8_t *name, size_t name_len, const uint8_t *data, size_t data_len);
// Publish a new file without replacing any entry. Returns the chosen UTF-8 path without a terminator.
uint32_t bk_app_data_export_unique(const uint8_t *name, size_t name_len, const uint8_t *data, size_t data_len,
                                   uint8_t *out_path, size_t out_cap, uint32_t *out_path_len);
uint32_t bk_app_data_read(const uint8_t *name, size_t name_len, uint8_t *out_buf, size_t cap);

enum {
    BK_DATA_OK = 1,
    BK_DATA_MISSING = 2,
    BK_DATA_EMPTY = 3,
    BK_DATA_ERROR = 4,
    BK_DATA_INVALID_NAME = 5,
};

// Error lengths count UTF-8 bytes copied, without a terminator.
// Only OK returns a nonzero token and exact byte length. Finish every such token once.
uint64_t bk_app_data_read_begin(const uint8_t *name, size_t name_len, uint32_t *out_status, uint32_t *out_len,
                                uint8_t *err_buf, size_t err_cap, uint32_t *out_err_len);
// Consumes the snapshot even for a short or NULL buffer. Returns bytes copied.
uint32_t bk_app_data_read_finish(uint64_t token, uint8_t *out_buf, size_t cap);
uint32_t bk_app_data_write_ex(const uint8_t *name, size_t name_len, const uint8_t *data, size_t data_len,
                              uint8_t *err_buf, size_t err_cap, uint32_t *out_err_len);

// Native Apple Networking (NSURLSession + persistent on-disk NSURLCache, macOS & iOS)
enum {
    BK_NET_INVALID   = 0,
    BK_NET_RUNNING   = 1,
    BK_NET_DONE      = 2,
    BK_NET_FAILED    = 3,
    BK_NET_CANCELLED = 4,
};

enum {
    BK_NET_CACHE_DEFAULT   = 0, // NSURLRequestUseProtocolCachePolicy
    BK_NET_CACHE_RELOAD    = 1, // NSURLRequestReloadIgnoringLocalCacheData
    BK_NET_CACHE_ELSE_LOAD = 2, // NSURLRequestReturnCacheDataElseLoad (works offline)
    BK_NET_CACHE_ONLY      = 3, // NSURLRequestReturnCacheDataDontLoad (strict offline)
};

typedef struct {
    uint32_t state;
    uint32_t status_code;
    int64_t  bytes_received;
    int64_t  bytes_expected;
    uint32_t body_len;
    uint32_t headers_len;
    uint32_t error_len;
    uint32_t from_cache;
} BkNetStatus;
_Static_assert(sizeof(BkNetStatus) == 40, "BkNetStatus must be 40 bytes");

void     bk_net_cache_configure(uint32_t mem_mb, uint32_t disk_mb);
void     bk_net_cache_clear(void);
uint32_t bk_net_start(uint64_t win_handle,
                      const uint8_t *method, size_t method_len,
                      const uint8_t *url, size_t url_len,
                      const uint8_t *headers, size_t headers_len,
                      const uint8_t *body, size_t body_len,
                      const uint8_t *out_file, size_t out_file_len,
                      uint32_t cache_policy,
                      float timeout_s);
uint32_t bk_net_status(uint32_t req_id, BkNetStatus *out_status);
uint32_t bk_net_read_body(uint32_t req_id, uint8_t *out_buf, size_t cap);
uint32_t bk_net_read_headers(uint32_t req_id, uint8_t *out_buf, size_t cap);
uint32_t bk_net_read_error(uint32_t req_id, uint8_t *out_buf, size_t cap);
void     bk_net_cancel(uint32_t req_id);
void     bk_net_release(uint32_t req_id);
void     bk_net_abandon(uint32_t req_id);

// Native Apple Undo / Redo (NSUndoManager on macOS Edit menu + Cmd+Z, iOS Shake + 3-finger swipe + iPadOS Cmd+Z)
void     bk_undo_register(uint64_t handle, uint32_t action_id, const uint8_t *name, size_t name_len);
// Declarative actions use nonzero IDs. Register returns 0 on rejection. After processing
// each poll, take IDs until 0. An ID with unread undo events stays pending.
uint32_t bk_undo_register_tracked(uint64_t handle, uint32_t action_id, const uint8_t *name, size_t name_len);
uint32_t bk_undo_take_retired(uint64_t handle);
void     bk_undo_perform(uint64_t handle);
void     bk_redo_perform(uint64_t handle);
void     bk_undo_clear(uint64_t handle);
uint32_t bk_undo_can_undo(uint64_t handle);
uint32_t bk_undo_can_redo(uint64_t handle);
uint32_t bk_undo_action_name(uint64_t handle, uint32_t is_redo, uint32_t menu_title, uint8_t *out_buf, size_t cap);
void     bk_undo_set_levels_limit(uint64_t handle, uint32_t limit);

// Window Accent / Tint Color (iOS UIWindow.tintColor for UIDatePicker, UIColorPicker, UIAlertController, bars)
void     bk_window_set_tint_color(uint64_t handle, float r, float g, float b, float a);

// Local Calendar Day & Localized Date/Time Formatting (NSCalendar + NSDateFormatter, macOS & iOS)
typedef struct {
    int32_t year;
    int32_t month;         // 1..12
    int32_t day;           // 1..31
    int32_t weekday;       // 1=Sunday .. 7=Saturday (NSCalendar)
    int32_t hour;          // 0..23
    int32_t minute;        // 0..59
    int32_t second;        // 0..59
    int32_t tz_offset_min; // minutes from UTC (e.g. -360 for CST)
} BkLocalDateParts;
_Static_assert(sizeof(BkLocalDateParts) == 32, "BkLocalDateParts must be 32 bytes");

enum {
    BK_DATE_FMT_NONE     = 0,
    BK_DATE_FMT_SHORT    = 1,
    BK_DATE_FMT_MEDIUM   = 2,
    BK_DATE_FMT_LONG     = 3,
    BK_DATE_FMT_FULL     = 4,
    BK_DATE_FMT_RELATIVE = 5, // NSDateFormatterMediumStyle with doesRelativeDateFormatting = YES ("Today", "Tomorrow", ...)
};

uint32_t bk_local_date_parts(double unix_s, BkLocalDateParts *out_parts);
uint32_t bk_format_date(double unix_s, uint32_t date_style, uint32_t time_style, uint8_t *out_buf, size_t cap);

// Locale-Aware Number Formatting (NSNumberFormatter, macOS & iOS)
enum {
    BK_NUM_FMT_DECIMAL  = 0,
    BK_NUM_FMT_INTEGER  = 1,
    BK_NUM_FMT_PERCENT  = 2,
    BK_NUM_FMT_CURRENCY = 3,
};
// For mistakes of the app's author: says `text` on stderr, each one once. Does nothing and returns 0 in a release build.
// With no text it only tells which build this is.
uint32_t bk_dev_warn(const uint8_t *text, size_t len);
uint32_t bk_format_number(double value, uint32_t decimals, uint32_t style, uint8_t *out_buf, size_t cap);

// iOS Scroll Diagnostics / Frame Log (off by default; enabled via Info.plist BKScrollLog=YES,
// launch arg --bk-scroll-log, env BK_SCROLL_LOG=1, or bk_scroll_log_set_enabled(1)).
void     bk_scroll_log_set_enabled(uint32_t enabled);
uint32_t bk_scroll_log_last_summary(uint8_t *out_buf, size_t cap);

// Tiled Scroll Surfaces (IOSurface-backed CALayer strip tiles mounted directly inside UIScrollView / NSScrollView)
// Opt-in behind BK_TILED_SCROLL=1 / --bk-tiled-scroll / Info.plist BKTiledScroll=YES / bk_tiled_scroll_set_enabled(1).
enum {
    BK_TILE_REQ_VISIBLE  = 1u << 0,
    BK_TILE_REQ_PREFETCH = 1u << 1,
};

enum {
    BK_TILE_BEGIN_LIGHT_MODE = 1u << 0,
    BK_TILE_BEGIN_OPAQUE_BG  = 1u << 1,
};

typedef struct {
    int32_t  tile_x;
    int32_t  tile_y;
    float    origin_x_pt;
    float    origin_y_pt;
    float    width_pt;
    float    height_pt;
    uint32_t flags;         // BK_TILE_REQ_*
    uint32_t pad;
} BkScrollTileRequest;
_Static_assert(sizeof(BkScrollTileRequest) == 32, "BkScrollTileRequest must be 32 bytes");

uint32_t bk_tiled_scroll_is_enabled(void);
void     bk_tiled_scroll_set_enabled(uint32_t enabled);
uint32_t bk_scroll_tiles_begin(uint64_t handle,
                               uint32_t scroll_id,
                               uint64_t content_gen,
                               float tile_w_pt,
                               float tile_h_pt,
                               uint32_t flags,
                               BkScrollTileRequest *out_reqs,
                               uint32_t max_reqs);
uint32_t bk_scroll_tile_commit(uint64_t handle,
                               uint32_t scroll_id,
                               int32_t tile_x,
                               int32_t tile_y,
                               uint64_t content_gen,
                               const BkFrameHeader *hdr,
                               const BkUIInstance *ui, size_t ui_count,
                               const BkCardInstance *cards, size_t card_count,
                               const BkGlyphInstance *glyphs, size_t glyph_count,
                               const BkCutoutUniforms *cutouts, size_t cutout_count);
void     bk_scroll_tiles_invalidate_range(uint64_t handle, uint32_t scroll_id, float y0_pt, float y1_pt);
void     bk_scroll_tiles_end(uint64_t handle, uint32_t scroll_id);
void     bk_ios_surface_set_tiled_bg(uint64_t handle, uint32_t scroll_id, uint32_t active,
                                     float r, float g, float b, float a);

// iOS Blood App Entrypoints (exported by Blood iOS apps via @export, invoked by bloodkit_uikit.m)
// Return bits from bk_ios_app_tick: bit0 = wants_next_frame (120Hz/60Hz), bit1 = wants_keyboard
enum {
    BK_IOS_REQ_WANTS_FRAME    = 1u << 0,
    BK_IOS_REQ_WANTS_KEYBOARD = 1u << 1,
};

#ifdef __cplusplus
}
#endif

#endif // BLOODKIT_ABI_H
