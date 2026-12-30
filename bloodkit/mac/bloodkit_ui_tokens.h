// The radii, gaps and widths that the native chrome of the Mac and iOS hosts shares. Points throughout.
// They say the same as the design tokens on the Blood side: a value that changes there changes here.
#ifndef BLOODKIT_UI_TOKENS_H
#define BLOODKIT_UI_TOKENS_H

#include <CoreGraphics/CoreGraphics.h>

// Gaps
#define BK_SPACE_XS   4.0
#define BK_SPACE_SM   8.0
#define BK_SPACE_MD  12.0
#define BK_SPACE_LG  16.0
#define BK_SPACE_XL  20.0
#define BK_SPACE_2XL 24.0
#define BK_SPACE_3XL 32.0

// Corner radii, all of them continuous curves
#define BK_RADIUS_XS           4.0
#define BK_RADIUS_SM           6.0
#define BK_RADIUS_CTRL         8.0
#define BK_RADIUS_FIELD       10.0
#define BK_RADIUS_CARD_MAC    12.0
#define BK_RADIUS_PANE        16.0
#define BK_RADIUS_IOS_CARD    26.0
#define BK_RADIUS_SHEET_GLASS 30.0
#define BK_RADIUS_SHEET_SOLID 36.0

// The Mac's sidebar. Its glass has corners of about 21 pt, and cards lie 10 pt inside them.
#define BK_RADIUS_SIDEBAR_CARD  11.0
#define BK_RADIUS_SIDEBAR_INNER  8.0 // what is drawn on or around one row of the list, as AppKit's own selection has it
#define BK_SIDEBAR_MIN     225.0
#define BK_SIDEBAR_DEFAULT 240.0
#define BK_SIDEBAR_MAX     350.0

// The Mac's inspector
#define BK_INSPECTOR_MIN     240.0
#define BK_INSPECTOR_DEFAULT 290.0
#define BK_INSPECTOR_MAX     400.0
#define BK_INSPECTOR_FALLBACK_MAX 380.0 // for an app that names no limit

// The hairline around artwork: neutral, whatever the app's tint is
#define BK_ARTWORK_RIM_W           0.5
#define BK_ARTWORK_RIM_ALPHA_LIGHT 0.08 // of black
#define BK_ARTWORK_RIM_ALPHA_DARK  0.12 // of white

// A pointer or a finger has to pass an edge between two targets by this much before the other one takes over
#define BK_DRAG_HYSTERESIS 6.0

/// The radius of a corner that lies `inset` inside one of `outer`, so that both have the same middle.
static inline CGFloat bk_radius_concentric(CGFloat outer, CGFloat inset) { return outer > inset ? outer - inset : 0.0; }

#endif
