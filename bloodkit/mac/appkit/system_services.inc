// ----------------------------------------------------------------------------
// Thread-Safe Wakeup, Dock Badge, Color Panel, Share Sheet, Notifications, Keychain & Fonts
// ----------------------------------------------------------------------------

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
    // Thread-safe wakeup for background worker threads -> wakes NSApp nextEventMatchingMask immediately
    dispatch_async(dispatch_get_main_queue(), ^{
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
            if (ev) [NSApp postEvent:ev atStart:NO];
        }
    });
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
        g_color_target.bkHandle = handle;
        NSColorPanel *panel = [NSColorPanel sharedColorPanel];
        panel.showsAlpha = YES;
        panel.color = [NSColor colorWithSRGBRed:r green:g blue:b alpha:a];
        [panel setTarget:g_color_target];
        [panel setAction:@selector(onColorChanged:)];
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
            [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound)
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

#include "../bloodkit_notify.h"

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
            [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
                if (settings.authorizationStatus == UNAuthorizationStatusDenied) {
                    bk_notify_ticket_finish(center, kStr, ticket, nil);
                    bk_push_notify_auth_event(handle, request_id, 0u);
                } else if (settings.authorizationStatus == UNAuthorizationStatusAuthorized ||
                           settings.authorizationStatus == UNAuthorizationStatusProvisional) {
                    enqueue();
                } else {
                    [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                                          completionHandler:^(BOOL granted, NSError *err) {
                        (void)err;
                        bk_push_notify_auth_event(handle, request_id, granted ? 1u : 0u);
                        if (granted) enqueue();
                        else bk_notify_ticket_finish(center, kStr, ticket, nil);
                    }];
                }
            }];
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

void bk_window_set_tabbing_mode(uint64_t handle, uint32_t mode) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || !slot->window) return;
    if (mode == 1u) slot->window.tabbingMode = NSWindowTabbingModePreferred;
    else if (mode == 2u) slot->window.tabbingMode = NSWindowTabbingModeDisallowed;
    else slot->window.tabbingMode = NSWindowTabbingModeAutomatic;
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
        NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:url];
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
