// BloodKit UIKit host for iOS and iPadOS.
// Compile this file as one translation unit. The fragments share private
// declarations and continue Objective-C implementations in source order.

// Shared state and native views
#include "private/01_imports_scroll_log_and_slots.inc"
#include "private/02_text_inputs_and_controls.inc"
#include "private/02a_secret_text_view.inc"
#include "private/03_hosted_scroll_view.inc"

// BKIOSSwipeRowHost and its collection view
#include "private/04_swipe_cells_and_actions.inc"
#include "private/05_swipe_deletion_and_sync.inc"
#include "private/06_swipe_menus_and_reordering.inc"

// View controllers, canvas declarations and BKIOSHostedBarsManager
#include "private/07_page_controllers_sheets_and_accessory.inc"
#include "private/08_canvas_state_and_navigation_items.inc"
#include "private/09_navigation_and_tab_sync.inc"
#include "private/10_split_view.inc"
#include "private/10a_now_playing.inc"
#include "private/10b_sidebar.inc"

// BKIOSCanvasView begins with the Metal layer and page surfaces
#include "private/11_metal_canvas_and_surfaces.inc"
#include "private/12_zoom_and_sheets.inc"
#include "private/13_canvas_lifecycle_and_layout.inc"
#include "private/14_frame_pacing_notifications_and_glass.inc"

// Canvas input, scrolling and hosted controls
#include "private/15_touch_pinch_and_hover.inc"
#include "private/16_context_menus_and_keyboard.inc"
#include "private/17_scroll_delegates_and_regions.inc"
#include "private/18_scroll_tiles_and_bars.inc"
#include "private/19_text_editing_and_focus.inc"
#include "private/20_control_sync_and_events.inc"
#include "private/21_accessibility_and_swipe_sync.inc"

// Application lifecycle and C exports
#include "private/22_root_controller_and_scene.inc"
#include "private/23_window_events_and_rendering.inc"
#include "private/24_haptics_menus_and_panels.inc"
#include "private/25_timers_alerts_and_sharing.inc"
#include "private/26_notifications_keychain_and_system.inc"
#include "private/27_hosted_ui_exports.inc"
#include "private/28_undo_and_scroll_exports.inc"

#include "bloodkit_notice.inc"
