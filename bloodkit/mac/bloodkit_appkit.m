// BloodKit macOS AppKit Shell, Input, IME, Native Menus, Dialogs,
// Per-Region NSGlassEffectView Pool & Lazy VoiceOver NSAccessibility Bridge.

#import "bloodkit_internal.h"
#import <Security/Security.h>
#import <UserNotifications/UserNotifications.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <CoreImage/CoreImage.h>
#import "bloodkit_secret.h"
#import "bloodkit_typing.h"
#import <string.h>
#import <stdlib.h>

// Keep one translation unit for the package, the native harnesses and offline apps. These private
// sections share file-local state and helper functions. Include the view types before the canvas,
// and the canvas before its delegates and the C entry points that use it.
#include "bloodkit_sidebar_tree.h"
#include "bloodkit_clipboard.h"
#include "appkit/window_state.inc"
#include "appkit/window_views.inc"
#include "appkit/scroll_views.inc"
#include "appkit/hosted_views.inc"
#include "appkit/secret_field.inc"
#include "appkit/canvas_support.inc"

@implementation BKCanvasView

#include "appkit/canvas/lifecycle.inc"
#include "appkit/canvas/pacing.inc"
#include "appkit/canvas/layout_and_glass.inc"
#include "appkit/canvas/scroll.inc"
#include "appkit/canvas/controls.inc"
#include "appkit/canvas/text.inc"
#include "appkit/canvas/popovers_and_sheets.inc"
#include "appkit/canvas/window_chrome.inc"
#include "appkit/canvas/input_and_drag.inc"
#include "appkit/canvas/accessibility_and_overlays.inc"

@end

#include "appkit/windows.inc"
#include "appkit/event_loop.inc"
#include "appkit/rendering.inc"
#include "appkit/media.inc"
#include "appkit/services_and_menus.inc"
#include "appkit/timers_and_dialogs.inc"
#include "appkit/system_services.inc"
#include "appkit/native_controls.inc"

#include "appkit/toolbar.inc"
#include "appkit/settings_toolbar.inc"
#include "appkit/split_view.inc"
#include "appkit/sidebar.inc"

#include "appkit/platform.inc"

#include "bloodkit_notice.inc"
