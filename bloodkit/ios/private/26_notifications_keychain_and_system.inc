
@interface BKIOSNotificationDelegate : NSObject <UNUserNotificationCenterDelegate>
@end

// UIKit can report the same cold tap through both connection options and
// the notification delegate. Only consume each response once, on the main queue.
static NSMutableArray<UNNotificationResponse *> *bk_pending_responses;
static NSMutableOrderedSet<NSArray *> *bk_recent_responses;

static void bk_ios_flush_notifications(BkWindowSlot *slot, UNNotificationResponse *response) {
    if (response) {
        if (!bk_pending_responses) bk_pending_responses = [NSMutableArray array];
        [bk_pending_responses addObject:response];
    }
    if (!slot || !bk_pending_responses.count) return;
    if (!bk_recent_responses) bk_recent_responses = [NSMutableOrderedSet orderedSet];
    for (UNNotificationResponse *tap in bk_pending_responses) {
        UNNotificationRequest *request = tap.notification.request;
        NSArray *key = @[request.identifier, tap.notification.date, tap.actionIdentifier];
        if ([bk_recent_responses containsObject:key]) continue;
        [bk_recent_responses addObject:key];
        if (bk_recent_responses.count > 32) [bk_recent_responses removeObjectAtIndex:0];
        if ([tap.actionIdentifier isEqualToString:UNNotificationDismissActionIdentifier]) continue;
        NSURL *url = bk_inbound_url(request.content.userInfo[@"url"]) ?: bk_inbound_url(request.identifier);
        if (!url) {
            NSURLComponents *parts = [NSURLComponents componentsWithString:@"bloodkit://notification"];
            parts.queryItems = @[[NSURLQueryItem queryItemWithName:@"id" value:request.identifier],
                                 [NSURLQueryItem queryItemWithName:@"action" value:tap.actionIdentifier]];
            url = parts.URL;
        }
        bk_deliver_url(slot, url);
    }
    [bk_pending_responses removeAllObjects];
}

@implementation BKIOSNotificationDelegate
- (void)userNotificationCenter:(UNUserNotificationCenter *)center willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completion {
    completion(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList |
               UNNotificationPresentationOptionSound | UNNotificationPresentationOptionBadge);
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))completion {
    dispatch_async(dispatch_get_main_queue(), ^{
        bk_ios_flush_notifications(bk_slot_get(g_primary_handle), response);
        completion();
    });
}
@end

static void bk_ios_install_notifications(void) {
    static BKIOSNotificationDelegate *delegate;
    if (!NSBundle.mainBundle.bundleIdentifier) return;
    delegate = [BKIOSNotificationDelegate new];
    UNUserNotificationCenter.currentNotificationCenter.delegate = delegate;
}

uint32_t bk_notify(const uint8_t *title, size_t title_len, const uint8_t *body, size_t body_len) {
    if (!title || title_len == 0) return 0;
    @autoreleasepool {
        if (![NSBundle mainBundle].bundleIdentifier) return 0;
        NSString *t = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
        NSString *b = (body && body_len) ? [[NSString alloc] initWithBytes:body length:body_len encoding:NSUTF8StringEncoding] : @"";
        @try {
            UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
            [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                                  completionHandler:^(BOOL granted, NSError *err) {
                (void)err;
                if (!granted) return;
                UNMutableNotificationContent *c = [[UNMutableNotificationContent alloc] init];
                c.title = t ?: @"";
                c.body = b ?: @"";
                UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:[NSUUID UUID].UUIDString content:c trigger:nil];
                [center addNotificationRequest:req withCompletionHandler:nil];
            }];
            return 1u;
        } @catch (NSException *ex) {
            (void)ex;
            return 0u;
        }
    }
}

static void bk_ios_push_notify_auth_event(uint64_t handle, uint32_t request_id, uint32_t granted) {
    dispatch_async(dispatch_get_main_queue(), ^{
        BkWindowSlot *sl = bk_slot_get(handle);
        if (!sl) {
            for (int i = 0; i < BK_MAX_WINDOWS; i++) {
                if (g_slots[i].in_use) { sl = &g_slots[i]; break; }
            }
        }
        if (!sl) return;
        BkEvent ev = {0};
        ev.kind = BK_EV_NOTIFY_AUTH;
        ev.a = granted;
        ev.b = request_id;
        bk_slot_push_event(sl, ev);
        if (sl->canvas) [sl->canvas requestDisplayLinkWake:YES];
    });
}

uint32_t bk_notify_request_auth(uint64_t handle, uint32_t request_id) {
    @autoreleasepool {
        if (![NSBundle mainBundle].bundleIdentifier) {
            bk_ios_push_notify_auth_event(handle, request_id, 0u);
            return 0u;
        }
        @try {
            UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
            [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                                  completionHandler:^(BOOL granted, NSError *err) {
                (void)err;
                bk_ios_push_notify_auth_event(handle, request_id, granted ? 1u : 0u);
            }];
            return 1u;
        } @catch (NSException *ex) {
            (void)ex;
            bk_ios_push_notify_auth_event(handle, request_id, 0u);
            return 0u;
        }
    }
}

#include "../../mac/bloodkit_notify.h"

uint32_t bk_notify_schedule(uint64_t handle, uint32_t request_id,
                            const uint8_t *key, size_t key_len,
                            const uint8_t *title, size_t title_len,
                            const uint8_t *body, size_t body_len,
                            double fire_epoch_s, uint32_t daily_mode,
                            int32_t hour, int32_t minute) {
    @autoreleasepool {
        if (![NSBundle mainBundle].bundleIdentifier) {
            bk_ios_push_notify_auth_event(handle, request_id, 0u);
            return 0u;
        }
        NSString *kStr = (key && key_len > 0)
            ? [[NSString alloc] initWithBytes:key length:key_len encoding:NSUTF8StringEncoding]
            : [NSUUID UUID].UUIDString;
        if (!kStr) {
            bk_ios_push_notify_auth_event(handle, request_id, 0u);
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
                    bk_ios_push_notify_auth_event(handle, request_id, 0u);
                } else if (settings.authorizationStatus == UNAuthorizationStatusAuthorized ||
                           settings.authorizationStatus == UNAuthorizationStatusProvisional) {
                    enqueue();
                } else {
                    [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                                          completionHandler:^(BOOL granted, NSError *err) {
                        (void)err;
                        bk_ios_push_notify_auth_event(handle, request_id, granted ? 1u : 0u);
                        if (granted) enqueue();
                        else bk_notify_ticket_finish(center, kStr, ticket, nil);
                    }];
                }
            }];
            return 1u;
        } @catch (NSException *ex) {
            (void)ex;
            bk_notify_ticket_finish(center, kStr, ticket, nil);
            bk_ios_push_notify_auth_event(handle, request_id, 0u);
            return 0u;
        }
    }
}

void bk_notify_cancel(const uint8_t *key, size_t key_len) {
    @autoreleasepool {
        if (![NSBundle mainBundle].bundleIdentifier) return;
        @try {
            UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
            if (!key || key_len == 0) {
                bk_notify_ticket_cancel(center, nil);
                [center removeAllDeliveredNotifications];
            } else {
                NSString *kStr = [[NSString alloc] initWithBytes:key length:key_len encoding:NSUTF8StringEncoding];
                if (kStr.length > 0) {
                    bk_notify_ticket_cancel(center, kStr);
                    [center removeDeliveredNotificationsWithIdentifiers:@[kStr]];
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
    if (!service || !service_len || !account || !account_len || !secret) return 0;
    @autoreleasepool {
        NSString *svc = [[NSString alloc] initWithBytes:service length:service_len encoding:NSUTF8StringEncoding];
        NSString *acc = [[NSString alloc] initWithBytes:account length:account_len encoding:NSUTF8StringEncoding];
        NSData *val = [NSData dataWithBytes:secret length:secret_len];
        if (!svc || !acc) return 0;
        NSDictionary *query = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService: svc,
            (__bridge id)kSecAttrAccount: acc,
        };
        NSDictionary *attrs = @{ (__bridge id)kSecValueData: val };
        OSStatus st = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)attrs);
        if (st == errSecItemNotFound) {
            NSMutableDictionary *add = [query mutableCopy];
            add[(__bridge id)kSecValueData] = val;
            st = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
        }
        return st == errSecSuccess ? 1u : 0u;
    }
}

uint32_t bk_keychain_get(const uint8_t *service, size_t service_len,
                         const uint8_t *account, size_t account_len,
                         uint8_t *out_buf, size_t cap) {
    if (!service || !service_len || !account || !account_len || !out_buf || cap == 0) return 0;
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
        CFTypeRef outRef = NULL;
        if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &outRef) != errSecSuccess || !outRef) return 0;
        NSData *d = (__bridge_transfer NSData *)outRef;
        size_t maxCap = cap < (size_t)UINT32_MAX ? cap : (size_t)UINT32_MAX;
        size_t n = d.length < maxCap ? d.length : maxCap;
        if (n > 0) memcpy(out_buf, d.bytes, n);
        return (uint32_t)n;
    }
}

uint32_t bk_keychain_delete(const uint8_t *service, size_t service_len,
                            const uint8_t *account, size_t account_len) {
    if (!service || !service_len || !account || !account_len) return 0;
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
    return bk_os_major_version();
}

uint32_t bk_os_major_version(void) {
    NSOperatingSystemVersion v = [NSProcessInfo processInfo].operatingSystemVersion;
    return (uint32_t)v.majorVersion;
}

uint32_t bk_platform_kind(void) {
    return ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad)
        ? BK_PLATFORM_IPADOS
        : BK_PLATFORM_IOS;
}

void bk_window_get_safe_area(uint64_t handle, BkEdgeInsets *out_insets) {
    if (!out_insets) return;
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) {
        memset(out_insets, 0, sizeof(BkEdgeInsets));
        return;
    }
    *out_insets = slot->safe_area;
}

void bk_ios_set_keyboard_visible(uint64_t handle, uint32_t visible, uint32_t keyboard_type, uint32_t return_key_type) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        [slot->canvas setKeyboardVisible:(visible != 0) keyboardType:keyboard_type returnKeyType:return_key_type];
    }
}

void bk_ios_set_status_bar_style(uint64_t handle, uint32_t style) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot) return;
    slot->status_bar_style = style;
    UIViewController *root = slot->window ? slot->window.rootViewController : (slot->canvas ? slot->canvas.bkRootViewController : nil);
    if (root) [root setNeedsStatusBarAppearanceUpdate];
    UIViewController *vc = bk_top_view_controller(slot);
    if (vc && vc != root) [vc setNeedsStatusBarAppearanceUpdate];
}

void bk_reclaim_memory(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot) {
        if (slot->canvas) [slot->canvas reclaimTiledScrollMemory];
        if (slot->metal) bk_metal_reclaim_memory(slot->metal);
    }
}

float bk_dynamic_type_scale(void) {
    @autoreleasepool {
        // Use preferredFontForTextStyle:UIFontTextStyleBody (NOT UIFontMetrics.defaultMetrics) so
        // Accessibility Large / XL / XXL match SwiftUI .body exactly (33/40/47pt instead of 31/37/43.3pt)!
        CGFloat bodyPt = [UIFont preferredFontForTextStyle:UIFontTextStyleBody].pointSize;
        if (bodyPt < 10.0) return 1.0f;
        return (float)(bodyPt / 17.0);
    }
}

float bk_text_style_size(uint32_t style) {
    @autoreleasepool {
        UIFontTextStyle ts = UIFontTextStyleBody;
        switch (style) {
            case BK_TEXT_STYLE_BODY:        ts = UIFontTextStyleBody; break;
            case BK_TEXT_STYLE_HEADLINE:    ts = UIFontTextStyleHeadline; break;
            case BK_TEXT_STYLE_SUBHEADLINE: ts = UIFontTextStyleSubheadline; break;
            case BK_TEXT_STYLE_CALLOUT:     ts = UIFontTextStyleCallout; break;
            case BK_TEXT_STYLE_FOOTNOTE:    ts = UIFontTextStyleFootnote; break;
            case BK_TEXT_STYLE_CAPTION1:    ts = UIFontTextStyleCaption1; break;
            case BK_TEXT_STYLE_CAPTION2:    ts = UIFontTextStyleCaption2; break;
            case BK_TEXT_STYLE_TITLE1:      ts = UIFontTextStyleTitle1; break;
            case BK_TEXT_STYLE_TITLE2:      ts = UIFontTextStyleTitle2; break;
            case BK_TEXT_STYLE_TITLE3:      ts = UIFontTextStyleTitle3; break;
            case BK_TEXT_STYLE_LARGE_TITLE: ts = UIFontTextStyleLargeTitle; break;
            default:                        ts = UIFontTextStyleBody; break;
        }
        CGFloat pt = [UIFont preferredFontForTextStyle:ts].pointSize;
        return (pt > 6.0) ? (float)pt : 17.0f;
    }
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
                [slot->canvas requestDisplayLinkWake:YES];
            });
        }];
        return 1u;
    }
}

uint32_t bk_safari_open(uint64_t handle, const uint8_t *url, size_t url_len) {
    if (!url || url_len == 0) return 0;
    BkWindowSlot *slot = bk_slot_get(handle);
    UIViewController *vc = bk_top_view_controller(slot);
    if (!vc) return 0;
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:url length:url_len encoding:NSUTF8StringEncoding];
        NSURL *u = s ? [NSURL URLWithString:s] : nil;
        NSString *scheme = u.scheme.lowercaseString;
        if (!u || (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"])) return 0;
        Class sfCls = bk_lazy_safari_vc_class();
        if (!sfCls) return 0;
        UIViewController<BKSafariVCProto> *sf = [(UIViewController<BKSafariVCProto> *)[sfCls alloc] initWithURL:u];
        if (!sf) return 0;
        UIViewController *root = (slot && slot->canvas) ? slot->canvas.bkRootViewController : nil;
        if ([root isKindOfClass:[BKIOSViewController class]]) {
            sf.delegate = root;
        } else if ([vc isKindOfClass:[BKIOSViewController class]]) {
            sf.delegate = vc;
        }
        sf.modalPresentationStyle = UIModalPresentationPageSheet;
        [vc presentViewController:sf animated:YES completion:nil];
        return 1u;
    }
}

static void bk_accept_photo_picker(BkWindowSlot *slot, UIViewController *picker, uint32_t request_id) {
    if (!request_id) return; // Raw picks never replace a declarative request.
    bk_async_discard_photo(slot);
    slot->active_photo_req_id = request_id;
    objc_setAssociatedObject(picker, @selector(picker:didFinishPicking:), @(request_id), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static uint32_t bk_show_photo_picker(uint64_t handle, uint32_t request_id) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (request_id && (!slot || slot->is_headless || !slot->window)) return 0;
    UIViewController *vc = bk_top_view_controller(slot);
    if (!vc.view.window || vc.isBeingDismissed || vc.presentedViewController) return 0;
    @autoreleasepool {
        bk_lazy_photos_ui_load();
        Class cfgCls = NSClassFromString(@"PHPickerConfiguration");
        Class filterCls = NSClassFromString(@"PHPickerFilter");
        Class pickerCls = NSClassFromString(@"PHPickerViewController");
        if (!cfgCls || !filterCls || !pickerCls) return 0;
        id<BKPHPickerConfigProto> cfg = [[cfgCls alloc] init];
        cfg.selectionLimit = 1;
        cfg.filter = [(Class<BKPHPickerFilterProto>)filterCls imagesFilter];
        UIViewController<BKPHPickerVCProto> *picker = [(UIViewController<BKPHPickerVCProto> *)[pickerCls alloc] initWithConfiguration:cfg];
        if (!picker) return 0;
        UIViewController *root = slot ? slot->canvas.bkRootViewController : nil;
        if ([root isKindOfClass:[BKIOSViewController class]]) {
            picker.delegate = root;
        } else if ([vc isKindOfClass:[BKIOSViewController class]]) {
            picker.delegate = vc;
        } else {
            return 0;
        }
        bk_accept_photo_picker(slot, picker, request_id);
        [vc presentViewController:picker animated:YES completion:nil];
        return 1u;
    }
}

uint32_t bk_photo_picker_async(uint64_t handle, uint32_t request_id) {
    return request_id && bk_show_photo_picker(handle, request_id) ? request_id : 0u;
}

uint32_t bk_photo_picker_show(uint64_t handle) {
    return bk_show_photo_picker(handle, 0u);
}

uint32_t bk_open_panel_multi(uint64_t handle, const uint8_t *title, size_t title_len, uint32_t allow_dirs, uint8_t *out_paths, size_t cap) {
    (void)title; (void)title_len; (void)out_paths; (void)cap;
    BkWindowSlot *slot = bk_slot_get(handle);
    UIViewController *vc = bk_top_view_controller(slot);
    if (!vc) return 0;
    @autoreleasepool {
        NSArray<UTType *> *types = allow_dirs ? @[UTTypeFolder, UTTypeItem] : @[UTTypeItem];
        UIDocumentPickerViewController *dp = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
        dp.allowsMultipleSelection = YES;
        UIViewController *root = (slot && slot->canvas) ? slot->canvas.bkRootViewController : nil;
        if ([root isKindOfClass:[BKIOSViewController class]]) {
            dp.delegate = (BKIOSViewController *)root;
        } else if ([vc isKindOfClass:[BKIOSViewController class]]) {
            dp.delegate = (BKIOSViewController *)vc;
        }
        [vc presentViewController:dp animated:YES completion:nil];
        // Asynchronous on iOS: picked file paths arrive via BK_EV_FILE_DROP; return 0 bytes written to out_paths
        return 0u;
    }
}

void bk_window_set_tabbing_mode(uint64_t handle, uint32_t mode) { (void)handle; (void)mode; }
void bk_window_merge_all_tabs(uint64_t handle) { (void)handle; }
uint32_t bk_drag_out_file(uint64_t handle, const uint8_t *path, size_t path_len) { (void)handle; (void)path; (void)path_len; return 0; }
void bk_dock_set_progress(float progress_01) { (void)progress_01; }

static NSUserActivity *g_ios_handoff_activity = nil;

void bk_handoff_set_activity(const uint8_t *type, size_t type_len,
                             const uint8_t *title, size_t title_len,
                             const uint8_t *url, size_t url_len) {
    @autoreleasepool {
        if (!type || type_len == 0) {
            [g_ios_handoff_activity invalidate];
            g_ios_handoff_activity = nil;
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
            if (parsed.scheme.length) {
                act.userInfo = @{@"url": u};
                act.requiredUserInfoKeys = [NSSet setWithObject:@"url"];
            }
            NSString *scheme = parsed.scheme.lowercaseString;
            if (parsed && ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])) {
                act.webpageURL = parsed;
            }
        }
        act.eligibleForHandoff = YES;
        [g_ios_handoff_activity invalidate];
        [act becomeCurrent];
        g_ios_handoff_activity = act;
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
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        UIUserInterfaceSizeClass sc = slot->canvas.windowLayoutView.traitCollection.horizontalSizeClass;
        if (sc == UIUserInterfaceSizeClassRegular) return 2u;
        if (sc == UIUserInterfaceSizeClassCompact) return 1u;
    }
    if (slot && slot->width_pt >= 660.0f && slot->height_pt >= 500.0f) return 2u;
    return 1u;
}

uint32_t bk_vertical_size_class(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        UIUserInterfaceSizeClass sc = slot->canvas.windowLayoutView.traitCollection.verticalSizeClass;
        if (sc == UIUserInterfaceSizeClassRegular) return 2u;
        if (sc == UIUserInterfaceSizeClassCompact) return 1u;
    }
    if (slot && slot->height_pt > 1.0f && slot->height_pt < 500.0f) return 1u;
    return 2u;
}

uint32_t bk_vertical_bar_edge(uint64_t handle) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        return [slot->canvas currentVerticalBarEdge];
    }
    return BK_VERTICAL_BAR_UNSPECIFIED;
}

uint32_t bk_reserved_regions(uint64_t handle, uint32_t kind, BkRect *out_rects, size_t max_rects) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot && slot->canvas) {
        return [slot->canvas copyReservedRegionsOfKind:kind outRects:out_rects maxRects:max_rects];
    }
    return 0u;
}
