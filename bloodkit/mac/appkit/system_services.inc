// ----------------------------------------------------------------------------
// Thread-Safe Wakeup, Dock Badge, Color Panel, Share Sheet, Notifications, Keychain & Fonts
// ----------------------------------------------------------------------------

#import <ImageIO/ImageIO.h>

@interface BKColorPanelTarget : NSObject
@property (nonatomic, assign) uint64_t bkHandle;
- (void)onColorChanged:(NSColorPanel *)panel;
@end

@implementation BKColorPanelTarget
- (void)onColorChanged:(NSColorPanel *)panel {
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot) return;
    NSColor *c = [panel.color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
    if (!c) return;
    BkEvent ev = {0};
    ev.kind = BK_EV_COLOR_CHANGED;
    ev.x = (float)c.redComponent;
    ev.y = (float)c.greenComponent;
    ev.dx = (float)c.blueComponent;
    ev.dy = (float)c.alphaComponent;
    ev.d = (uint32_t)slot->handle;
    bk_slot_push_event(slot, ev);
    if (slot->canvas) [slot->canvas requestDisplayLinkWake:YES];
}
@end

static BKColorPanelTarget *g_color_target = nil;

void bk_app_wake_window(uint64_t handle) {
    dispatch_async(dispatch_get_main_queue(), ^{
        BkWindowSlot *sl = (handle != 0) ? bk_slot_get(handle) : bk_first_active_slot();
        if (!sl) bk_async_purge_window(handle); // the window closed: nobody is left to read what was meant for it
        if (sl && sl->in_use) {
            BkEvent ev = {0};
            ev.kind = BK_EV_WAKE;
            ev.d = (uint32_t)sl->handle;
            bk_slot_push_event(sl, ev);
            if (sl->canvas) [sl->canvas requestDisplayLinkWake:YES];
        } else {
            for (int i = 0; i < BK_MAX_WINDOWS; i++) {
                if (g_slots[i].in_use) {
                    BkEvent ev = {0};
                    ev.kind = BK_EV_WAKE;
                    ev.d = (uint32_t)g_slots[i].handle;
                    bk_slot_push_event(&g_slots[i], ev);
                    if (g_slots[i].canvas) [g_slots[i].canvas requestDisplayLinkWake:YES];
                    break;
                }
            }
        }
        if (g_app_initialized && NSApp) {
            NSEvent *ev = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                             location:NSZeroPoint
                                        modifierFlags:0
                                            timestamp:0
                                         windowNumber:0
                                              context:nil
                                              subtype:0
                                                data1:0
                                                data2:0];
            [NSApp postEvent:ev atStart:NO];
        }
    });
}

void bk_app_wake(void) {
    bk_app_wake_window(0);
}

void bk_dock_set_badge(const uint8_t *label, size_t label_len) {
    @autoreleasepool {
        if (!NSApp) return;
        if (!label || label_len == 0) {
            NSApp.dockTile.badgeLabel = nil;
        } else {
            NSString *s = [[NSString alloc] initWithBytes:label length:label_len encoding:NSUTF8StringEncoding];
            NSApp.dockTile.badgeLabel = s;
        }
    }
}

void bk_color_panel_show(uint64_t handle, float r, float g, float b, float a) {
    @autoreleasepool {
        if (!g_color_target) g_color_target = [[BKColorPanelTarget alloc] init];
        NSColorPanel *panel = [NSColorPanel sharedColorPanel];
        // The panel tells its target of a color that is set, too. So it gets ours first, which stands for no window yet.
        g_color_target.bkHandle = 0;
        [panel setTarget:g_color_target];
        [panel setAction:@selector(onColorChanged:)];
        panel.showsAlpha = YES;
        panel.color = [NSColor colorWithSRGBRed:r green:g blue:b alpha:a];
        g_color_target.bkHandle = handle;
        [panel orderFront:nil];
    }
}

void bk_share_show(uint64_t handle, float x_pt, float y_pt,
                   const uint8_t *text_or_path, size_t len, uint32_t is_file_path) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || !text_or_path || len == 0) return;
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:text_or_path length:len encoding:NSUTF8StringEncoding];
        if (!s) return;
        id item = is_file_path ? [NSURL fileURLWithPath:s] : (id)s;
        NSSharingServicePicker *picker = [[NSSharingServicePicker alloc] initWithItems:@[item]];
        [picker showRelativeToRect:NSMakeRect(x_pt, y_pt, 1.0, 1.0) ofView:slot->canvas preferredEdge:NSRectEdgeMinY];
    }
}

#include "../bloodkit_notify.h"

/// Brings the app forward, with the window it was used in last or a new one.
static void bk_come_forward(void) {
    [NSApp unhide:nil];
    BkWindowSlot *slot = bk_front_slot();
    if (slot->window) bk_window_focus(slot->handle);
    else [g_app_delegate applicationShouldHandleReopen:NSApp hasVisibleWindows:NO];
}

/// Shows a notification also while the app is in front, where macOS by itself only keeps it to itself, and opens what was clicked.
@interface BKNotificationDelegate : NSObject <UNUserNotificationCenterDelegate>
@end

@implementation BKNotificationDelegate
- (void)userNotificationCenter:(UNUserNotificationCenter *)center willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    (void)center;
    completionHandler(bk_notify_presentation(notification));
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))completionHandler {
    (void)center;
    dispatch_async(dispatch_get_main_queue(), ^{
        // A button with BK_NOTIFY_ACTION_OPENS_APP has macOS itself bring the app forward
        if ([response.actionIdentifier isEqualToString:UNNotificationDefaultActionIdentifier]) bk_come_forward();
        bk_slot_push_open_url(bk_front_slot(), bk_notify_response_url(response).absoluteString);
        completionHandler();
    });
}
@end

/// Before the app has launched, so that a reminder from its last run finds it too. An app that set its own keeps it.
static void bk_notify_install_delegate(void) {
    static BKNotificationDelegate *delegate;
    if (delegate || !NSBundle.mainBundle.bundleIdentifier) return;
    @try {
        id center = [UNUserNotificationCenter currentNotificationCenter];
        if (![center respondsToSelector:@selector(delegate)] || [center delegate]) return;
        delegate = [[BKNotificationDelegate alloc] init];
        [center setDelegate:delegate];
    } @catch (NSException *ex) {
        (void)ex; // not run from an app bundle
    }
}

uint32_t bk_notify(const uint8_t *title, size_t title_len, const uint8_t *body, size_t body_len) {
    @autoreleasepool {
        // UNUserNotificationCenter requires an .app bundle identifier; guard cleanly for bare CLI runs
        if (!NSBundle.mainBundle.bundleIdentifier) return 0;
        @try {
            UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
            NSString *t = (title && title_len > 0)
                ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding]
                : @"";
            NSString *b = (body && body_len > 0)
                ? [[NSString alloc] initWithBytes:body length:body_len encoding:NSUTF8StringEncoding]
                : @"";
            [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                                  completionHandler:^(BOOL granted, NSError *err) {
                (void)err;
                if (!granted) return;
                UNMutableNotificationContent *c = [[UNMutableNotificationContent alloc] init];
                c.title = t;
                c.body = b;
                c.sound = [UNNotificationSound defaultSound];
                NSString *reqId = [[NSUUID UUID] UUIDString];
                UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:reqId content:c trigger:nil];
                [center addNotificationRequest:req withCompletionHandler:nil];
            }];
            return 1u;
        } @catch (NSException *ex) {
            (void)ex;
            return 0u;
        }
    }
}

uint32_t bk_open_notification_settings(void) {
    NSString *page = @"x-apple.systempreferences:com.apple.Notifications-Settings.extension", *app = NSBundle.mainBundle.bundleIdentifier;
    if (app) page = [page stringByAppendingFormat:@"?id=%@", app];
    return [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:page]] ? 1u : 0u;
}

static void bk_push_notify_auth_event(uint64_t handle, uint32_t request_id, uint32_t granted) {
    dispatch_async(dispatch_get_main_queue(), ^{
        BkWindowSlot *sl = bk_slot_get(handle);
        if (!sl) {
            for (int i = 0; i < BK_MAX_WINDOWS; i++) {
                if (g_slots[i].in_use && !g_slots[i].is_headless) { sl = &g_slots[i]; break; }
            }
        }
        if (!sl) return;
        BkEvent ev = {0};
        ev.kind = BK_EV_NOTIFY_AUTH;
        ev.a = granted;
        ev.b = request_id;
        ev.d = (uint32_t)sl->handle;
        bk_slot_push_event(sl, ev);
        if (sl->canvas) [sl->canvas requestDisplayLinkWake:YES];
    });
}

uint32_t bk_notify_request_auth(uint64_t handle, uint32_t request_id) {
    @autoreleasepool {
        if (!NSBundle.mainBundle.bundleIdentifier) {
            bk_push_notify_auth_event(handle, request_id, 0u);
            return 0u;
        }
        @try {
            UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
            [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                                  completionHandler:^(BOOL granted, NSError *err) {
                (void)err;
                bk_push_notify_auth_event(handle, request_id, granted ? 1u : 0u);
            }];
            return 1u;
        } @catch (NSException *ex) {
            (void)ex;
            bk_push_notify_auth_event(handle, request_id, 0u);
            return 0u;
        }
    }
}

uint32_t bk_notify_schedule(uint64_t handle, uint32_t request_id,
                            const uint8_t *key, size_t key_len,
                            const uint8_t *title, size_t title_len,
                            const uint8_t *body, size_t body_len,
                            double fire_epoch_s, uint32_t daily_mode,
                            int32_t hour, int32_t minute) {
    @autoreleasepool {
        if (!NSBundle.mainBundle.bundleIdentifier) {
            bk_push_notify_auth_event(handle, request_id, 0u);
            return 0u;
        }
        NSString *kStr = (key && key_len > 0)
            ? [[NSString alloc] initWithBytes:key length:key_len encoding:NSUTF8StringEncoding]
            : [[NSUUID UUID] UUIDString];
        if (!kStr) {
            bk_push_notify_auth_event(handle, request_id, 0u);
            return 0u;
        }
        NSString *tStr = (title && title_len > 0)
            ? [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding]
            : @"";
        NSString *bStr = (body && body_len > 0)
            ? [[NSString alloc] initWithBytes:body length:body_len encoding:NSUTF8StringEncoding]
            : @"";
        uint64_t ticket = bk_notify_ticket_issue(kStr);
        UNUserNotificationCenter *center = nil;
        @try {
            center = [UNUserNotificationCenter currentNotificationCenter];
            void (^enqueue)(void) = ^{
                UNMutableNotificationContent *c = [[UNMutableNotificationContent alloc] init];
                c.title = tStr ?: @"";
                c.body = bStr ?: @"";
                c.sound = [UNNotificationSound defaultSound];
                UNNotificationTrigger *trig = nil;
                if (daily_mode != 0u) {
                    NSDateComponents *dc = [[NSDateComponents alloc] init];
                    dc.hour = (NSInteger)hour;
                    dc.minute = (NSInteger)minute;
                    trig = [UNCalendarNotificationTrigger triggerWithDateMatchingComponents:dc repeats:YES];
                } else {
                    double now = [[NSDate date] timeIntervalSince1970];
                    double delta = fire_epoch_s - now;
                    if (delta < 1.0) delta = 1.0;
                    trig = [UNTimeIntervalNotificationTrigger triggerWithTimeInterval:delta repeats:NO];
                }
                UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:kStr content:c trigger:trig];
                bk_notify_ticket_finish(center, kStr, ticket, req);
            };
            bk_notify_when_allowed(center, kStr, ticket, handle, request_id, enqueue);
            return 1u;
        } @catch (NSException *ex) {
            (void)ex;
            bk_notify_ticket_finish(center, kStr, ticket, nil);
            bk_push_notify_auth_event(handle, request_id, 0u);
            return 0u;
        }
    }
}

void bk_notify_cancel(const uint8_t *key, size_t key_len) {
    @autoreleasepool {
        if (!NSBundle.mainBundle.bundleIdentifier) return;
        @try {
            UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
            if (!key || key_len == 0) {
                bk_notify_ticket_cancel(center, nil);
            } else {
                NSString *kStr = [[NSString alloc] initWithBytes:key length:key_len encoding:NSUTF8StringEncoding];
                if (kStr.length > 0) {
                    bk_notify_ticket_cancel(center, kStr);
                }
            }
        } @catch (NSException *ex) {
            (void)ex;
        }
    }
}

uint32_t bk_keychain_set(const uint8_t *service, size_t service_len,
                         const uint8_t *account, size_t account_len,
                         const uint8_t *secret, size_t secret_len) {
    if (!service || service_len == 0 || !account || account_len == 0) return 0;
    @autoreleasepool {
        NSString *svc = [[NSString alloc] initWithBytes:service length:service_len encoding:NSUTF8StringEncoding];
        NSString *acc = [[NSString alloc] initWithBytes:account length:account_len encoding:NSUTF8StringEncoding];
        NSData *val = (secret && secret_len > 0) ? [NSData dataWithBytes:secret length:secret_len] : [NSData data];
        if (!svc || !acc) return 0;

        NSDictionary *query = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService: svc,
            (__bridge id)kSecAttrAccount: acc,
        };
        NSDictionary *attrs = @{ (__bridge id)kSecValueData: val };
        OSStatus st = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)attrs);
        if (st == errSecItemNotFound) {
            NSMutableDictionary *addDict = [query mutableCopy];
            addDict[(__bridge id)kSecValueData] = val;
            st = SecItemAdd((__bridge CFDictionaryRef)addDict, NULL);
        }
        return (st == errSecSuccess) ? 1u : 0u;
    }
}

uint32_t bk_keychain_get(const uint8_t *service, size_t service_len,
                         const uint8_t *account, size_t account_len,
                         uint8_t *out_buf, size_t cap) {
    if (!service || service_len == 0 || !account || account_len == 0 || !out_buf || cap == 0) return 0;
    @autoreleasepool {
        NSString *svc = [[NSString alloc] initWithBytes:service length:service_len encoding:NSUTF8StringEncoding];
        NSString *acc = [[NSString alloc] initWithBytes:account length:account_len encoding:NSUTF8StringEncoding];
        if (!svc || !acc) return 0;

        NSDictionary *query = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService: svc,
            (__bridge id)kSecAttrAccount: acc,
            (__bridge id)kSecReturnData: @YES,
            (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
        };
        CFTypeRef result = NULL;
        OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
        if (st != errSecSuccess || !result) return 0;
        NSData *data = (__bridge_transfer NSData *)result;
        size_t maxCap = cap < (size_t)UINT32_MAX ? cap : (size_t)UINT32_MAX;
        size_t n = data.length < maxCap ? data.length : maxCap;
        if (n > 0) memcpy(out_buf, data.bytes, n);
        return (uint32_t)n;
    }
}

uint32_t bk_keychain_delete(const uint8_t *service, size_t service_len,
                            const uint8_t *account, size_t account_len) {
    if (!service || service_len == 0 || !account || account_len == 0) return 0;
    @autoreleasepool {
        NSString *svc = [[NSString alloc] initWithBytes:service length:service_len encoding:NSUTF8StringEncoding];
        NSString *acc = [[NSString alloc] initWithBytes:account length:account_len encoding:NSUTF8StringEncoding];
        if (!svc || !acc) return 0;
        NSDictionary *query = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService: svc,
            (__bridge id)kSecAttrAccount: acc,
        };
        OSStatus st = SecItemDelete((__bridge CFDictionaryRef)query);
        return (st == errSecSuccess || st == errSecItemNotFound) ? 1u : 0u;
    }
}

uint32_t bk_font_register_file(const uint8_t *path, size_t path_len) {
    if (!path || path_len == 0) return 0;
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding];
        if (!s) return 0;
        NSURL *url = [NSURL fileURLWithPath:s];
        return CTFontManagerRegisterFontsForURL((__bridge CFURLRef)url, kCTFontManagerScopeProcess, NULL) ? 1u : 0u;
    }
}

uint32_t bk_macos_major_version(void) {
    NSOperatingSystemVersion v = [NSProcessInfo processInfo].operatingSystemVersion;
    return (uint32_t)v.majorVersion;
}

uint32_t bk_os_major_version(void) {
    return bk_macos_major_version();
}

uint32_t bk_platform_kind(void) {
    return BK_PLATFORM_MACOS;
}

void bk_window_get_safe_area(uint64_t handle, BkEdgeInsets *out_insets) {
    if (!out_insets) return;
    BkWindowSlot *slot = bk_slot_get(handle);
    NSWindow *win = slot ? slot->window : nil;
    out_insets->top = win ? (float)(win.contentView.frame.size.height - win.contentLayoutRect.size.height) : 0.0f;  // title bar and toolbar
    out_insets->left = 0.0f;
    out_insets->bottom = 0.0f;
    out_insets->right = 0.0f;
}

void bk_ios_set_keyboard_visible(uint64_t handle, uint32_t visible, uint32_t keyboard_type, uint32_t return_key_type) {
    (void)handle; (void)visible; (void)keyboard_type; (void)return_key_type;
}

void bk_ios_set_status_bar_style(uint64_t handle, uint32_t style) {
    (void)handle; (void)style;
}

void bk_reclaim_memory(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot) {
        if (slot->canvas) [slot->canvas reclaimTiledScrollMemory:NO];
        if (slot->metal) bk_metal_reclaim_memory(slot->metal);
    }
}

float bk_dynamic_type_scale(void) {
    return 1.0f;
}

uint32_t bk_biometric_auth(uint64_t handle, const uint8_t *reason, size_t reason_len) {
    @autoreleasepool {
        LAContext *ctx = [[LAContext alloc] init];
        NSError *err = nil;
        if (![ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:&err]) {
            return 0u;
        }
        NSString *r = (reason && reason_len)
            ? [[NSString alloc] initWithBytes:reason length:reason_len encoding:NSUTF8StringEncoding]
            : @"Authenticate";
        [ctx evaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics
            localizedReason:r ?: @"Authenticate"
                      reply:^(BOOL success, NSError *evalErr) {
            (void)evalErr;
            dispatch_async(dispatch_get_main_queue(), ^{
                BkWindowSlot *slot = bk_slot_get(handle);
                if (!slot) return;
                BkEvent ev = {0};
                ev.kind = BK_EV_BIOMETRIC_RESULT;
                ev.a = success ? 1u : 0u;
                bk_slot_push_event(slot, ev);
                bk_app_wake();
            });
        }];
        return 1u;
    }
}

uint32_t bk_safari_open(uint64_t handle, const uint8_t *url, size_t url_len) {
    (void)handle;
    return bk_open_url(url, url_len);
}

static uint32_t bk_show_photo_picker(uint64_t handle, uint32_t request_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window || !slot->canvas || slot->is_headless) return 0u;
    @autoreleasepool {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.title = @"Choose Photo";
        panel.canChooseFiles = YES;
        panel.canChooseDirectories = NO;
        panel.allowsMultipleSelection = NO;
        panel.allowedContentTypes = @[UTTypeImage];
        [slot->canvas showPanel:^(NSWindow *parent) { [panel beginSheetModalForWindow:parent completionHandler:^(NSModalResponse resp) {
            BkWindowSlot *sl = bk_slot_get(handle);
            if (!sl) return;
            NSString *path = resp == NSModalResponseOK ? panel.URL.path : nil;
            if (request_id) {
                bk_answer_panel(sl, request_id, path.length ? @[path] : @[]);
            } else if (path.length) {
                NSData *utf8 = [path dataUsingEncoding:NSUTF8StringEncoding];
                BkEvent ev = {0};
                ev.kind = BK_EV_FILE_DROP;
                ev.text_off = bk_slot_push_text(sl, (const uint8_t *)utf8.bytes, (uint32_t)utf8.length, &ev.text_len);
                bk_slot_push_event(sl, ev);
                [sl->canvas requestDisplayLinkWake:YES];
            }
        }]; }];
        return 1u;
    }
}

uint32_t bk_photo_picker_async(uint64_t handle, uint32_t request_id) {
    return request_id && bk_show_photo_picker(handle, request_id) ? request_id : 0u;
}

uint32_t bk_photo_picker_show(uint64_t handle) {
    return bk_show_photo_picker(handle, 0u);
}

uint32_t bk_open_panel_multi(uint64_t handle,
                             const uint8_t *title, size_t title_len,
                             uint32_t allow_dirs,
                             uint8_t *out_paths, size_t cap) {
    (void)handle;
    if (!out_paths || cap == 0) return 0;
    @autoreleasepool {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        if (title && title_len) {
            panel.title = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
        }
        panel.canChooseFiles = YES;
        panel.canChooseDirectories = (allow_dirs != 0);
        panel.allowsMultipleSelection = YES;
        if ([panel runModal] != NSModalResponseOK || panel.URLs.count == 0) return 0;
        NSMutableString *joined = [NSMutableString string];
        for (NSUInteger i = 0; i < panel.URLs.count; i++) {
            if (i > 0) [joined appendString:@"\n"];
            [joined appendString:panel.URLs[i].path ?: @""];
        }
        NSData *utf8 = [joined dataUsingEncoding:NSUTF8StringEncoding];
        size_t n = utf8.length < cap ? utf8.length : cap;
        memcpy(out_paths, utf8.bytes, n);
        return (uint32_t)n;
    }
}

/// A tab bar takes its height from the page, and AppKit tells nobody but observers of this.
static void bk_window_follow_tab_bar(NSWindow *win, BOOL on) {
    static char kFollowedKey;
    if ((objc_getAssociatedObject(win, &kFollowedKey) != nil) == on) return;
    NSObject *delegate = (NSObject *)win.delegate;
    if (on) [win addObserver:delegate forKeyPath:@"contentLayoutRect" options:NSKeyValueObservingOptionOld | NSKeyValueObservingOptionNew context:NULL];
    else [win removeObserver:delegate forKeyPath:@"contentLayoutRect"];
    objc_setAssociatedObject(win, &kFollowedKey, on ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

/// Before a window is on screen, as it joins the tabs of the one in front when it gets there. `0` leaves a new window to what
/// the person chose in System Settings, but one that New Tab asked for is a tab.
void bk_window_set_tabbing_mode(uint64_t handle, uint32_t mode) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window) return;
    if (mode == 2u) {
        slot->window.tabbingMode = NSWindowTabbingModeDisallowed;
        bk_window_follow_tab_bar(slot->window, NO);
        return;
    }
    if (!NSWindow.allowsAutomaticWindowTabbing) NSWindow.allowsAutomaticWindowTabbing = YES;
    BOOL newTab = g_new_tab_wanted && slot->awaiting_first_present;
    if (newTab) g_new_tab_wanted = NO;
    slot->window.tabbingIdentifier = [(NSBundle.mainBundle.bundleIdentifier ?: @"BloodKit") stringByAppendingString:@".window"];
    slot->window.tabbingMode = mode == 1u || newTab ? NSWindowTabbingModePreferred : NSWindowTabbingModeAutomatic;
    bk_window_follow_tab_bar(slot->window, YES);
}

void bk_window_merge_all_tabs(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->window) {
        [slot->window mergeAllWindows:nil];
    }
}

@interface BKDragOutSource : NSObject <NSDraggingSource>
@property (nonatomic, assign) uint64_t bkHandle;
@end
@implementation BKDragOutSource
- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)session;
    return (context == NSDraggingContextWithinApplication) ? NSDragOperationEvery : NSDragOperationCopy;
}
- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)screenPoint operation:(NSDragOperation)operation {
    (void)session; (void)operation;
    BkWindowSlot *slot = bk_slot_get(self.bkHandle);
    if (!slot || !slot->canvas || !slot->window) return;
    NSRect winR = [slot->window convertRectFromScreen:NSMakeRect(screenPoint.x, screenPoint.y, 0, 0)];
    NSPoint pt = [slot->canvas convertPoint:winR.origin fromView:nil];
    BkEvent ev = {0};
    ev.kind = BK_EV_MOUSE_UP;
    ev.x = (float)pt.x;
    ev.y = (float)pt.y;
    bk_slot_push_event(slot, ev);
    [slot->canvas requestDisplayLinkWake:YES];
}
@end

static BKDragOutSource *g_drag_source = nil;

/// A file dragged out of the app: a promise that is kept when it is dropped, off the main thread, so that a large file on
/// a slow disk holds up neither the app nor Finder. An app that only wants to know where the file is still gets its URL.
@interface BKFilePromise : NSFilePromiseProvider <NSFilePromiseProviderDelegate>
@property (nonatomic, copy) NSURL *file;
@end
@implementation BKFilePromise
+ (NSOperationQueue *)copies {
    static NSOperationQueue *queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = [[NSOperationQueue alloc] init];
        queue.name = @"bloodkit.file-promises";
        queue.qualityOfService = NSQualityOfServiceUserInitiated;
        queue.maxConcurrentOperationCount = 2;
    });
    return queue;
}
+ (instancetype)promiseOf:(NSURL *)file {
    UTType *type = nil;
    [file getResourceValue:&type forKey:NSURLContentTypeKey error:NULL];
    if (![type conformsToType:UTTypeData] && ![type conformsToType:UTTypeDirectory]) return nil; // it isn't there
    BKFilePromise *p = [[self alloc] init];
    p.fileType = type.identifier;
    p.delegate = p; // held weakly. The pasteboard keeps the promise until it is kept
    p.file = file;
    return p;
}
- (NSArray<NSPasteboardType> *)writableTypesForPasteboard:(NSPasteboard *)pasteboard {
    return [[super writableTypesForPasteboard:pasteboard] arrayByAddingObject:NSPasteboardTypeFileURL];
}
- (NSPasteboardWritingOptions)writingOptionsForType:(NSPasteboardType)type pasteboard:(NSPasteboard *)pasteboard {
    return [type isEqualToString:NSPasteboardTypeFileURL] ? 0 : [super writingOptionsForType:type pasteboard:pasteboard];
}
- (id)pasteboardPropertyListForType:(NSPasteboardType)type {
    return [type isEqualToString:NSPasteboardTypeFileURL] ? [self.file pasteboardPropertyListForType:type] : [super pasteboardPropertyListForType:type];
}
- (NSString *)filePromiseProvider:(NSFilePromiseProvider *)provider fileNameForType:(NSString *)type {
    (void)provider; (void)type;
    return self.file.lastPathComponent;
}
- (NSOperationQueue *)operationQueueForFilePromiseProvider:(NSFilePromiseProvider *)provider { (void)provider; return BKFilePromise.copies; }
- (void)filePromiseProvider:(NSFilePromiseProvider *)provider writePromiseToURL:(NSURL *)url completionHandler:(void (^)(NSError *))done {
    (void)provider;
    NSError *error = nil;
    [NSFileManager.defaultManager copyItemAtURL:self.file toURL:url error:&error]; // a clone where the disk can
    done(error);
}
@end

uint32_t bk_drag_out_file(uint64_t handle, const uint8_t *path, size_t path_len) {
    if (!path || path_len == 0) return 0;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || !slot->canvas.lastMouseDownEvent) return 0;
    @autoreleasepool {
        NSString *p = [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding];
        NSURL *url = p ? [NSURL fileURLWithPath:p] : nil;
        if (!url) return 0;
        if (!g_drag_source) g_drag_source = [[BKDragOutSource alloc] init];
        g_drag_source.bkHandle = handle;
        NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:[BKFilePromise promiseOf:url] ?: url];
        NSImage *icon = [[NSWorkspace sharedWorkspace] iconForFile:p];
        NSPoint loc = [slot->canvas convertPoint:slot->canvas.lastMouseDownEvent.locationInWindow fromView:nil];
        [item setDraggingFrame:NSMakeRect(loc.x - 24, loc.y - 24, 48, 48) contents:icon];
        [slot->canvas beginDraggingSessionWithItems:@[item] event:slot->canvas.lastMouseDownEvent source:g_drag_source];
        return 1u;
    }
}

void bk_native_reorder_sync(uint64_t handle, const BkNativeReorderRow *rows, size_t count) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas) return;
    [slot->canvas syncReorderAxRows:rows count:count];
}

uint32_t bk_mac_begin_row_reorder_drag(uint64_t handle, uint32_t col_id_hash, uint32_t from_index, uint32_t lifted_count,
                                       const BkReorderArea *area, size_t area_count,
                                       const BkReorderDragRow *rows, size_t row_count,
                                       const BkFrameHeader *hdr,
                                       const BkUIInstance *ui, size_t ui_count,
                                       const BkCardInstance *cards, size_t card_count,
                                       const BkGlyphInstance *glyphs, size_t glyph_count) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->canvas || slot->is_headless || !area || area_count == 0) return 0u;
    @autoreleasepool {
        CGImageRef picture = (hdr && slot->metal)
            ? bk_metal_snapshot_rect_cgimage(slot->metal, hdr, ui, ui_count, cards, card_count, glyphs, glyph_count, NULL, 0, CGRectMake(0.0, 0.0, hdr->width_pt, hdr->height_pt))
            : NULL;
        uint32_t ok = [slot->canvas beginRowReorderDragColHash:col_id_hash fromIdx:from_index liftedCount:lifted_count area:area[0] rows:rows count:row_count picture:picture];
        if (picture) CGImageRelease(picture);
        return ok;
    }
}

void bk_mac_track_row_reorder_drag(uint64_t handle, const BkReorderArea *area, size_t area_count) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) [slot->canvas trackRowReorderDragInArea:area_count > 0 ? area : NULL];
}

void bk_mac_set_reorder_edges(uint64_t handle, uint32_t first, const double *edges, size_t count) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) [slot->canvas setReorderEdges:edges count:count first:first];
}

static NSProgressIndicator *g_dock_progress = nil;

void bk_dock_set_progress(float progress_01) {
    @autoreleasepool {
        NSDockTile *tile = [NSApp dockTile];
        if (!tile) return;
        if (progress_01 < 0.0f) {
            tile.contentView = nil;
            g_dock_progress = nil;
            [tile display];
            return;
        }
        if (!g_dock_progress) {
            NSImageView *iv = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 0, tile.size.width, tile.size.height)];
            iv.image = [NSApp applicationIconImage];
            NSProgressIndicator *bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(8, 12, tile.size.width - 16, 14)];
            bar.style = NSProgressIndicatorStyleBar;
            bar.indeterminate = NO;
            bar.minValue = 0.0;
            bar.maxValue = 1.0;
            [iv addSubview:bar];
            tile.contentView = iv;
            g_dock_progress = bar;
        }
        g_dock_progress.doubleValue = (double)fmaxf(0.0f, fminf(1.0f, progress_01));
        [tile display];
    }
}

static NSUserActivity *g_handoff_activity = nil;

void bk_handoff_set_activity(const uint8_t *type, size_t type_len,
                             const uint8_t *title, size_t title_len,
                             const uint8_t *url, size_t url_len) {
    @autoreleasepool {
        if (!type || type_len == 0) {
            [g_handoff_activity invalidate];
            g_handoff_activity = nil;
            return;
        }
        NSString *t = [[NSString alloc] initWithBytes:type length:type_len encoding:NSUTF8StringEncoding];
        if (!t) return;
        NSUserActivity *act = [[NSUserActivity alloc] initWithActivityType:t];
        if (title && title_len) {
            act.title = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
        }
        if (url && url_len) {
            NSString *u = [[NSString alloc] initWithBytes:url length:url_len encoding:NSUTF8StringEncoding];
            NSURL *parsed = u ? [NSURL URLWithString:u] : nil;
            NSString *scheme = parsed.scheme.lowercaseString;
            if (parsed && ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])) {
                act.webpageURL = parsed;
            }
        }
        act.eligibleForHandoff = YES;
        [act becomeCurrent];
        g_handoff_activity = act;
    }
}

void bk_glass_region_set_tint(uint64_t handle, uint32_t region_id,
                              float r, float g, float b, float a, uint32_t interactive) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [slot->canvas setGlassRegionTint:region_id r:r g:g b:b a:a interactive:(interactive != 0u)];
    }
}

uint32_t bk_launch_arg_get(const uint8_t *flag, size_t flag_len, uint8_t *out_buf, size_t cap) {
    if (!flag || flag_len == 0 || !out_buf || cap == 0) return 0;
    @autoreleasepool {
        NSString *needle = [[NSString alloc] initWithBytes:flag length:flag_len encoding:NSUTF8StringEncoding];
        if (!needle) return 0;
        NSArray<NSString *> *args = [[NSProcessInfo processInfo] arguments];
        NSUInteger count = args.count;
        for (NSUInteger i = 1; i < count; i++) {
            if ([args[i] isEqualToString:needle]) {
                NSString *val = (i + 1 < count) ? args[i + 1] : @"1";
                NSData *utf8 = [val dataUsingEncoding:NSUTF8StringEncoding];
                size_t n = utf8.length < cap ? utf8.length : cap;
                if (n > 0) memcpy(out_buf, utf8.bytes, n);
                return (uint32_t)n;
            }
        }
        return 0;
    }
}

uint32_t bk_horizontal_size_class(uint64_t handle) {
    (void)handle;
    return 2u; // macOS is always Regular
}

uint32_t bk_vertical_size_class(uint64_t handle) {
    (void)handle;
    return 2u; // macOS is always Regular
}

uint32_t bk_vertical_bar_edge(uint64_t handle) {
    (void)handle;
    return BK_VERTICAL_BAR_UNSPECIFIED;
}

uint32_t bk_reserved_regions(uint64_t handle, uint32_t kind, BkRect *out_rects, size_t max_rects) {
    (void)handle; (void)kind; (void)out_rects; (void)max_rects;
    return 0u;
}

// ----------------------------------------------------------------------------
// Native macOS Picture Viewer / Lightbox (`bk_lightbox_show`) + dropped-path stubs
// ----------------------------------------------------------------------------

/// Parses the length-prefixed binary path buffer: `[u32 count][u32 byte_len][utf8]...` (little-endian).
static NSArray<NSString *> *bk_lightbox_parse_paths(const uint8_t *buf, size_t len) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    if (!buf || len < 4u) return out;
    NSUInteger pos = 0;
    uint32_t count = (uint32_t)buf[0] | ((uint32_t)buf[1] << 8) | ((uint32_t)buf[2] << 16) | ((uint32_t)buf[3] << 24);
    pos = 4u;
    for (uint32_t i = 0; i < count && pos + 4u <= len; i++) {
        uint32_t n = (uint32_t)buf[pos] | ((uint32_t)buf[pos + 1u] << 8) | ((uint32_t)buf[pos + 2u] << 16) | ((uint32_t)buf[pos + 3u] << 24);
        pos += 4u;
        if ((size_t)n > len - pos) break;
        NSString *p = [[NSString alloc] initWithBytes:buf + pos length:n encoding:NSUTF8StringEncoding];
        if (p) [out addObject:p];
        pos += n;
    }
    return out;
}

@interface BKPassthroughLabel : NSTextField
@end
@implementation BKPassthroughLabel
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
@end

static NSCache<NSString *, NSImage *> *bk_picture_cache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [[NSCache alloc] init]; cache.countLimit = 8; });
    return cache;
}

static CGImageRef bk_picture_decode_cgimage(NSString *path) {
    if (path.length == 0u) return NULL;
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!src) return NULL;
    NSDictionary *opts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @4096,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
    };
    CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    return cg;
}

/// Keeps a picture that is smaller than the window in its middle, also while it is zoomed. A clip view by itself puts it into
/// the corner, wherever its frame says it is.
@interface BKPictureClipView : NSClipView
@end
@implementation BKPictureClipView
- (NSRect)constrainBoundsRect:(NSRect)proposed {
    NSRect r = [super constrainBoundsRect:proposed];
    NSRect doc = self.documentView.frame;
    if (doc.size.width < r.size.width) r.origin.x = NSMidX(doc) - r.size.width * 0.5;
    if (doc.size.height < r.size.height) {
        // 12 pt lower at any zoom, for the counter and the Close button, as far as there is room
        CGFloat zoom = self.frame.size.height / r.size.height;
        CGFloat down = fmin(12.0 / zoom, (r.size.height - doc.size.height) * 0.5);
        r.origin.y = NSMidY(doc) - r.size.height * 0.5 + (self.isFlipped ? -down : down);
    }
    return r;
}
@end

/// Its disk is its layer, so it must have the size that the constraints say: a plain button is 4 pt higher than that.
@interface BKPictureCloseButton : NSButton
@end
@implementation BKPictureCloseButton
- (NSEdgeInsets)alignmentRectInsets { return NSEdgeInsetsZero; }
@end

@interface BKPictureViewer : NSView <NSGestureRecognizerDelegate>
@property (nonatomic, strong) NSArray<NSString *> *paths;
@property (nonatomic, assign) NSInteger index;
@property (nonatomic, assign) uint32_t generation;
@property (nonatomic, assign) BOOL loaded;
@property (nonatomic, strong) NSScrollView *scroll;
@property (nonatomic, strong) NSImageView *imageView;
@property (nonatomic, strong) BKPassthroughLabel *counterLabel;
@property (nonatomic, strong) BKPassthroughLabel *statusLabel;
@property (nonatomic, strong) NSButton *closeButton;
@property (nonatomic, weak) NSResponder *previousResponder;
@property (nonatomic, strong) id keyMonitor;
- (instancetype)initWithPaths:(NSArray<NSString *> *)paths index:(NSInteger)index;
- (void)bkShowIndex:(NSInteger)index;
- (void)bkClose;
- (void)bkStepBy:(NSInteger)delta;
- (void)bkToggleZoomAtPoint:(NSPoint)pt;
@end

@implementation BKPictureViewer {
    BOOL _zoomed;
}
- (instancetype)initWithPaths:(NSArray<NSString *> *)paths index:(NSInteger)index {
    self = [super initWithFrame:NSZeroRect];
    if (!self) return nil;
    _paths = [paths copy];
    _index = 0;
    _generation = 0u;
    _loaded = NO;
    _zoomed = NO;
    self.wantsLayer = YES;
    self.layer.backgroundColor = [NSColor colorWithWhite:0.0 alpha:0.94].CGColor;
    self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.accessibilityElement = YES;
    self.accessibilityRole = NSAccessibilityImageRole;
    self.accessibilityLabel = @"Picture Viewer";

    _scroll = [[NSScrollView alloc] initWithFrame:self.bounds];
    _scroll.drawsBackground = NO;
    _scroll.borderType = NSNoBorder;
    _scroll.hasHorizontalScroller = YES;
    _scroll.hasVerticalScroller = YES;
    _scroll.autohidesScrollers = YES;
    _scroll.allowsMagnification = YES;
    _scroll.minMagnification = 1.0;
    _scroll.maxMagnification = 8.0;
    _scroll.magnification = 1.0;
    _scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self addSubview:_scroll];

    BKPictureClipView *clip = [[BKPictureClipView alloc] initWithFrame:_scroll.bounds];
    clip.drawsBackground = NO;
    _scroll.contentView = clip;

    _imageView = [[NSImageView alloc] initWithFrame:NSZeroRect];
    _imageView.imageScaling = NSImageScaleProportionallyUpOrDown;
    _imageView.imageAlignment = NSImageAlignCenter;
    _imageView.editable = NO;
    _imageView.allowsCutCopyPaste = NO;
    [_scroll setDocumentView:_imageView];

    _counterLabel = [[BKPassthroughLabel alloc] initWithFrame:NSZeroRect];
    _counterLabel.bezeled = NO;
    _counterLabel.drawsBackground = NO;
    _counterLabel.editable = NO;
    _counterLabel.selectable = NO;
    _counterLabel.alignment = NSTextAlignmentCenter;
    _counterLabel.font = [NSFont systemFontOfSize:13.0 weight:NSFontWeightMedium];
    _counterLabel.textColor = [NSColor colorWithWhite:1.0 alpha:0.92];
    _counterLabel.stringValue = @"";
    _counterLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_counterLabel];

    _statusLabel = [[BKPassthroughLabel alloc] initWithFrame:NSZeroRect];
    _statusLabel.bezeled = NO;
    _statusLabel.drawsBackground = NO;
    _statusLabel.editable = NO;
    _statusLabel.selectable = NO;
    _statusLabel.alignment = NSTextAlignmentCenter;
    _statusLabel.font = [NSFont systemFontOfSize:15.0 weight:NSFontWeightRegular];
    _statusLabel.textColor = [NSColor colorWithWhite:1.0 alpha:0.75];
    _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_statusLabel];

    NSImage *cross = [NSImage imageWithSystemSymbolName:@"xmark" accessibilityDescription:@"Close"];
    _closeButton = [BKPictureCloseButton buttonWithImage:[cross imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:13.0 weight:NSFontWeightSemibold]] ?: cross
                                      target:self action:@selector(bkCloseButtonClicked:)];
    // A disk with a rim of its own: a system bezel is black here in a light window, as is what lies behind it
    _closeButton.bordered = NO;
    _closeButton.contentTintColor = [NSColor colorWithWhite:1.0 alpha:0.92];
    _closeButton.wantsLayer = YES;
    _closeButton.layer.backgroundColor = [NSColor colorWithWhite:0.24 alpha:1.0].CGColor;
    _closeButton.layer.cornerRadius = 16.0;
    _closeButton.layer.borderWidth = 1.0;
    _closeButton.layer.borderColor = [NSColor colorWithWhite:1.0 alpha:0.28].CGColor;
    _closeButton.toolTip = @"Close";
    _closeButton.refusesFirstResponder = YES;
    _closeButton.keyEquivalent = @"";
    _closeButton.accessibilityLabel = @"Close";
    _closeButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_closeButton];

    [NSLayoutConstraint activateConstraints:@[
        [_counterLabel.topAnchor constraintEqualToAnchor:self.topAnchor constant:16.0],
        [_counterLabel.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_statusLabel.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_statusLabel.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_closeButton.topAnchor constraintEqualToAnchor:self.topAnchor constant:10.0],
        [_closeButton.widthAnchor constraintEqualToConstant:32.0],
        [_closeButton.heightAnchor constraintEqualToConstant:32.0],
        [_closeButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14.0],
    ]];

    NSClickGestureRecognizer *single = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(onSingleClick:)];
    single.numberOfClicksRequired = 1;
    single.delegate = self;
    [_scroll addGestureRecognizer:single];
    NSClickGestureRecognizer *dbl = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(onDoubleClick:)];
    dbl.numberOfClicksRequired = 2;
    dbl.delegate = self;
    [_imageView addGestureRecognizer:dbl];

    __weak typeof(self) weakSelf = self;
    _keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        BKPictureViewer *s = weakSelf;
        if (!s || !s.window || event.window != s.window) return event;
        NSEventModifierFlags mods = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption);
        if (mods != 0) return event;
        if (event.keyCode == 53u) { [s bkClose]; return nil; }              // Escape
        if (event.keyCode == 49u) { [s bkClose]; return nil; }              // Space
        if (event.keyCode == 123u) { [s bkStepBy:-1]; return nil; }         // Left
        if (event.keyCode == 124u) { [s bkStepBy:1]; return nil; }          // Right
        return event;
    }];
    [self bkShowIndex:index];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { return YES; }
- (void)dealloc {
    if (_keyMonitor) [NSEvent removeMonitor:_keyMonitor];
    _keyMonitor = nil;
}
- (void)layout {
    [super layout];
    if (!_zoomed) [self fitImage];
}
- (void)fitImage {
    NSImage *img = _imageView.image;
    NSRect b = _scroll.bounds;
    if (!img || b.size.width < 4.0 || b.size.height < 4.0) {
        _imageView.frame = NSMakeRect(0.0, 0.0, b.size.width, b.size.height);
        return;
    }
    NSSize isz = img.size;
    if (isz.width < 1.0 || isz.height < 1.0) isz = NSMakeSize(1.0, 1.0);
    CGFloat pad = 24.0;
    CGFloat availW = fmax(1.0, b.size.width - pad * 2.0);
    CGFloat availH = fmax(1.0, b.size.height - pad * 2.0 - 28.0);
    CGFloat k = fmin(availW / isz.width, availH / isz.height);
    if (k > 1.0) k = 1.0;
    CGFloat w = fmax(1.0, isz.width * k);
    CGFloat h = fmax(1.0, isz.height * k);
    _imageView.frame = NSMakeRect(0.0, 0.0, w, h);
    NSClipView *clip = _scroll.contentView;
    [clip scrollToPoint:[clip constrainBoundsRect:clip.bounds].origin];
    [_scroll reflectScrolledClipView:clip];
}
- (void)bkUpdateLabels {
    NSInteger count = (NSInteger)_paths.count;
    NSInteger cur = count > 0 ? _index + 1 : 0;
    NSString *v = [NSString stringWithFormat:@"Image %ld of %ld", (long)cur, (long)count];
    self.accessibilityValue = v;
    _counterLabel.stringValue = v;
    NSString *name = count > 0 ? _paths[(NSUInteger)_index].lastPathComponent : @"";
    self.accessibilityLabel = name.length > 0 ? name : @"Picture Viewer";
}
- (void)bkShowIndex:(NSInteger)index {
    NSInteger count = (NSInteger)_paths.count;
    if (count <= 0) return;
    if (index < 0) index = 0;
    if (index >= count) index = count - 1;
    _index = index;
    _zoomed = NO;
    _scroll.magnification = 1.0;
    _loaded = NO;
    [self bkUpdateLabels];
    NSString *path = _paths[(NSUInteger)_index];
    NSImage *cached = [bk_picture_cache() objectForKey:path];
    if (cached) {
        _imageView.image = cached;
        _loaded = YES;
        _statusLabel.stringValue = @"";
        _statusLabel.hidden = YES;
        [self fitImage];
        return;
    }
    _imageView.image = nil;
    _statusLabel.hidden = NO;
    _statusLabel.stringValue = @"Loading…";
    uint32_t gen = ++_generation;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CGImageRef cg = bk_picture_decode_cgimage(path);
        NSImage *img = cg ? [[NSImage alloc] initWithCGImage:cg size:NSZeroSize] : nil;
        if (cg) CGImageRelease(cg);
        if (img) [bk_picture_cache() setObject:img forKey:path];
        dispatch_async(dispatch_get_main_queue(), ^{
            BKPictureViewer *s = weakSelf;
            if (!s || gen != s.generation) return;
            s->_loaded = img != nil;
            s->_imageView.image = img;
            s->_statusLabel.stringValue = img ? @"" : @"Unable to load image";
            s->_statusLabel.hidden = (img != nil);
            [s fitImage];
        });
    });
}
- (void)bkStepBy:(NSInteger)delta {
    NSInteger count = (NSInteger)_paths.count;
    if (count <= 1) return;
    NSInteger next = _index + delta;
    if (next < 0 || next >= count) return;
    [self bkShowIndex:next];
}
- (void)bkClose {
    if (_keyMonitor) { [NSEvent removeMonitor:_keyMonitor]; _keyMonitor = nil; }
    NSWindow *win = self.window;
    NSResponder *prev = _previousResponder;
    [self removeFromSuperview];
    if (win) {
        if (prev && prev != self && [prev isKindOfClass:[NSView class]] && ((NSView *)prev).window == win && ((NSView *)prev).acceptsFirstResponder) {
            [win makeFirstResponder:prev];
        } else if (win.contentView) {
            [win makeFirstResponder:win.contentView];
        }
    }
}
- (void)bkCloseButtonClicked:(id)sender { (void)sender; [self bkClose]; }
- (void)bkToggleZoomAtPoint:(NSPoint)pt {
    if (!_imageView.image) return;
    pt = [_scroll.contentView convertPoint:pt fromView:_scroll];
    if (_scroll.magnification > 1.05) {
        _zoomed = NO;
        [_scroll setMagnification:1.0 centeredAtPoint:pt];
        [self fitImage]; // the window may have another size by now
    } else {
        _zoomed = YES;
        [_scroll setMagnification:2.5 centeredAtPoint:pt];
    }
}
- (void)onSingleClick:(NSClickGestureRecognizer *)gr {
    NSPoint p = [gr locationInView:self];
    NSRect imgRect = [self convertRect:_imageView.bounds fromView:_imageView];
    if (!NSPointInRect(p, imgRect)) [self bkClose];
}
- (void)onDoubleClick:(NSClickGestureRecognizer *)gr {
    NSPoint p = [gr locationInView:_scroll];
    [self bkToggleZoomAtPoint:p];
}
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(NSGestureRecognizer *)other {
    (void)gestureRecognizer; (void)other;
    return YES;
}
- (void)cancelOperation:(id)sender { (void)sender; [self bkClose]; }
@end

/// The window for something that names none: the key one, else the main one, else the front one. A panel or sheet leads
/// to the window it belongs to.
static BkWindowSlot *bk_front_slot(void) {
    NSMutableArray<NSWindow *> *windows = [NSMutableArray array];
    if (NSApp.keyWindow) [windows addObject:NSApp.keyWindow];
    if (NSApp.mainWindow) [windows addObject:NSApp.mainWindow];
    [windows addObjectsFromArray:NSApp.orderedWindows];
    for (NSWindow *w in windows) {
        NSWindow *top = w;
        while (top.sheetParent ?: top.parentWindow) top = top.sheetParent ?: top.parentWindow;
        for (int i = 0; i < BK_MAX_WINDOWS; i++) {
            if (g_slots[i].in_use && !g_slots[i].is_headless && g_slots[i].window == top && top.visible) return &g_slots[i];
        }
    }
    return bk_app_slot();
}

void bk_lightbox_show(uint64_t handle, const uint8_t *paths_buf, size_t paths_len, uint32_t index) {
    BkWindowSlot *slot = handle ? bk_slot_get(handle) : bk_front_slot();
    if (!slot || !slot->window || slot->is_headless) return;
    @autoreleasepool {
        NSArray<NSString *> *paths = bk_lightbox_parse_paths(paths_buf, paths_len);
        if (paths.count == 0u) return;
        NSWindow *win = slot->window;
        NSView *host = win.contentView.superview ?: win.contentView;
        if (!host) return;
        for (NSView *v in [host.subviews copy]) {
            if ([v isKindOfClass:[BKPictureViewer class]]) [(BKPictureViewer *)v bkClose];
        }
        BKPictureViewer *viewer = [[BKPictureViewer alloc] initWithPaths:paths index:(NSInteger)index];
        viewer.previousResponder = win.firstResponder;
        viewer.frame = host.bounds;
        viewer.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [host addSubview:viewer positioned:NSWindowAbove relativeTo:nil];
        [viewer bkShowIndex:(NSInteger)index];
        [win makeFirstResponder:viewer];
        [viewer setNeedsLayout:YES];
        [viewer layoutSubtreeIfNeeded];
    }
}

#include <dlfcn.h>

/// Keeps the paths of dropped files for the app, all of each: the text of events has room for 4096 bytes. `destination`
/// is the sidebar row they were dropped on, 0 for the window.
static void bk_queue_dropped_paths(BkWindowSlot *slot, NSArray<NSString *> *paths, uint32_t destination) {
    if (!slot || paths.count == 0u) return;
    if (!slot->pending_drops) slot->pending_drops = [NSMutableArray array];
    uint32_t n = 0;
    for (NSString *p in paths) {
        if (p.length == 0) continue;
        [slot->pending_drops addObject:p];
        n++;
    }
    if (n == 0u) return;
    bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_FILE_DROP, .a = destination, .b = n, .d = (uint32_t)slot->handle});
    [slot->canvas requestDisplayLinkWake:YES];
}

/// None as long as the app has yet to hear which page they were dropped on: it goes there first.
uint32_t bk_dropped_paths_count(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || slot->pending_drops.count == 0u || [slot->canvas sidebarHasNewSelection]) return 0u;
    return (uint32_t)slot->pending_drops.count;
}

/// Whole paths, each with a NUL after it. Those that don't fit come with the next call, for which this wakes the app.
uint32_t bk_take_dropped_paths(uint64_t handle, uint8_t *out_buf, size_t cap) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !out_buf || bk_dropped_paths_count(handle) == 0u) return 0u;
    size_t used = 0;
    NSUInteger taken = 0;
    for (NSString *p in slot->pending_drops) {
        const char *path = p.UTF8String;
        size_t n = path ? strlen(path) + 1u : 0u;
        if (n > cap) n = 0u; // no path is that long
        if (used + n > cap) break;
        if (n > 0u) memcpy(out_buf + used, path, n);
        used += n;
        taken++;
    }
    [slot->pending_drops removeObjectsInRange:NSMakeRange(0, taken)];
    if (slot->pending_drops.count > 0u) {
        bk_slot_push_event(slot, (BkEvent){.kind = BK_EV_WAKE});
        [slot->canvas requestDisplayLinkWake:YES];
    }
    return (uint32_t)used;
}

/// Loading it takes longer than drawing a frame, so an app that never shows a file never does.
static Class bk_quick_look_class(BOOL load) {
    static Class panels = Nil;
    if (!panels && load) {
        if (dlopen("/System/Library/Frameworks/QuickLookUI.framework/QuickLookUI", RTLD_LAZY)) panels = NSClassFromString(@"QLPreviewPanel");
    }
    return panels;
}

static id<BKQuickLookPanel> bk_quick_look_open_panel(void) {
    Class<BKQuickLookPanels> panels = (Class<BKQuickLookPanels>)bk_quick_look_class(NO);
    return panels && [panels sharedPreviewPanelExists] ? [panels sharedPreviewPanel] : nil;
}
