// The part of notifications both hosts share. Each has its own UNUserNotificationCenterDelegate and queues its own events.
#import <os/lock.h>

static void bk_push_notify_auth_event(uint64_t handle, uint32_t request_id, uint32_t granted);

// A reminder is added only after the system has answered about permission. Until then its key holds a
// ticket, which a cancel or a newer schedule takes away. The lock covers the call to the notification
// center too, so a cancel comes either before the check of the ticket or after the request was added.
static os_unfair_lock bk_notify_lock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSNumber *> *bk_notify_tickets;
static uint64_t bk_notify_last_ticket;

static uint64_t bk_notify_ticket_issue(NSString *key) {
    os_unfair_lock_lock(&bk_notify_lock);
    if (!bk_notify_tickets) bk_notify_tickets = [NSMutableDictionary new];
    uint64_t ticket = ++bk_notify_last_ticket;
    bk_notify_tickets[key] = @(ticket);
    os_unfair_lock_unlock(&bk_notify_lock);
    return ticket;
}

/// Ends an attempt to schedule: adds `request`, or nothing if it is nil because the attempt failed.
/// Does nothing if the attempt was cancelled or a newer one holds the key.
static void bk_notify_ticket_finish(UNUserNotificationCenter *center, NSString *key, uint64_t ticket,
                                    UNNotificationRequest *request) {
    os_unfair_lock_lock(&bk_notify_lock);
    @try {
        if (bk_notify_tickets[key].unsignedLongLongValue == ticket) {
            [bk_notify_tickets removeObjectForKey:key];
            if (request) [center addNotificationRequest:request withCompletionHandler:nil];
        }
    } @finally {
        os_unfair_lock_unlock(&bk_notify_lock);
    }
}

/// Cancels the reminder with this key, or all of them if it is nil. One that has come already leaves Notification Center.
static void bk_notify_ticket_cancel(UNUserNotificationCenter *center, NSString *key) {
    os_unfair_lock_lock(&bk_notify_lock);
    @try {
        if (key) {
            [bk_notify_tickets removeObjectForKey:key];
            [center removePendingNotificationRequestsWithIdentifiers:@[key]];
            if ([center respondsToSelector:@selector(removeDeliveredNotificationsWithIdentifiers:)]) {
                [(id)center removeDeliveredNotificationsWithIdentifiers:@[key]];
            }
        } else {
            [bk_notify_tickets removeAllObjects];
            [center removeAllPendingNotificationRequests];
            if ([center respondsToSelector:@selector(removeAllDeliveredNotifications)]) [(id)center removeAllDeliveredNotifications];
        }
    } @finally {
        os_unfair_lock_unlock(&bk_notify_lock);
    }
}

/// Calls `add` once the system has answered about permission, asking the user if nobody has yet. A refusal ends the ticket.
static void bk_notify_when_allowed(UNUserNotificationCenter *center, NSString *key, uint64_t ticket,
                                   uint64_t handle, uint32_t request_id, dispatch_block_t add) {
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        if (settings.authorizationStatus == UNAuthorizationStatusDenied) {
            bk_notify_ticket_finish(center, key, ticket, nil);
            bk_push_notify_auth_event(handle, request_id, 0u);
        } else if (settings.authorizationStatus == UNAuthorizationStatusAuthorized ||
                   settings.authorizationStatus == UNAuthorizationStatusProvisional) {
            add();
        } else {
            [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                                  completionHandler:^(BOOL granted, NSError *err) {
                (void)err;
                bk_push_notify_auth_event(handle, request_id, granted ? 1u : 0u);
                if (granted) add();
                else bk_notify_ticket_finish(center, key, ticket, nil);
            }];
        }
    }];
}

// ----------------------------------------------------------------------------
// Notifications that open something, with buttons and a reply (bk_notify_open)
// ----------------------------------------------------------------------------

// In the userInfo of a notification, next to its "url". It outlives the app, so all a tap needs is in there.
#define BK_NOTIFY_QUIET @"bk.quiet"
#define BK_NOTIFY_ACTIONS @"bk.actions" // the URL for each button's identifier

/// A category holds buttons without their URLs, so notifications with the same buttons share one. The system knows only the
/// categories last set: those of earlier notifications stay, or their buttons would go.
static void bk_notify_with_category(UNUserNotificationCenter *center, UNNotificationCategory *category, dispatch_block_t then) {
    static NSMutableDictionary<NSString *, UNNotificationCategory *> *ours;
    if (!category) { then(); return; }
    [center getNotificationCategoriesWithCompletionHandler:^(NSSet<UNNotificationCategory *> *known) {
        @synchronized (UNNotificationCategory.class) {
            if (!ours) ours = [NSMutableDictionary dictionary];
            for (UNNotificationCategory *c in known) if (!ours[c.identifier]) ours[c.identifier] = c;
            ours[category.identifier] = category;
            [center setNotificationCategories:[NSSet setWithArray:ours.allValues]];
        }
        then();
    }];
}

static NSString *bk_notify_str(const uint8_t *bytes, size_t len) {
    return (bytes && len ? [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding] : nil) ?: @"";
}

/// The buttons as a category, and in `urls` what each one opens. Nil without buttons.
static UNNotificationCategory *bk_notify_category(const BkNotifyAction *actions, size_t count, const uint8_t *strings, size_t len,
                                                  NSMutableDictionary<NSString *, NSString *> *urls) {
    NSMutableArray<UNNotificationAction *> *buttons = [NSMutableArray array];
    NSMutableString *shape = [NSMutableString string];
    for (size_t i = 0; actions && i < count; i++) {
        BkNotifyAction a = actions[i];
        if ((size_t)a.title_off + a.title_len > len || (size_t)a.url_off + a.url_len > len || (size_t)a.hint_off + a.hint_len > len) continue;
        NSString *title = bk_notify_str(strings + a.title_off, a.title_len), *hint = bk_notify_str(strings + a.hint_off, a.hint_len);
        if (!title.length) continue;
        NSString *identifier = [NSString stringWithFormat:@"bk.%zu", i];
        urls[identifier] = bk_notify_str(strings + a.url_off, a.url_len);
        [shape appendFormat:@"%u\x1f%@\x1f%@\x1e", a.flags, title, hint];
        UNNotificationActionOptions options = 0;
        if (a.flags & BK_NOTIFY_ACTION_DESTRUCTIVE) options |= UNNotificationActionOptionDestructive;
        if (a.flags & BK_NOTIFY_ACTION_OPENS_APP) options |= UNNotificationActionOptionForeground;
        [buttons addObject:a.flags & BK_NOTIFY_ACTION_REPLY
            ? [UNTextInputNotificationAction actionWithIdentifier:identifier title:title options:options textInputButtonTitle:@"Send" textInputPlaceholder:hint]
            : [UNNotificationAction actionWithIdentifier:identifier title:title options:options]];
    }
    if (!buttons.count) return nil;
    uint64_t h = 14695981039346656037ULL; // the same in the next launch, which NSString.hash doesn't promise
    for (const char *c = shape.UTF8String; c && *c; c++) h = (h ^ (uint8_t)*c) * 1099511628211ULL;
    return [UNNotificationCategory categoryWithIdentifier:[NSString stringWithFormat:@"bk.%016llx", h] actions:buttons
                                        intentIdentifiers:@[] options:UNNotificationCategoryOptionNone];
}

uint32_t bk_notify_open(uint64_t handle, uint32_t request_id, const uint8_t *key, size_t key_len,
                        const uint8_t *title, size_t title_len, const uint8_t *body, size_t body_len,
                        const uint8_t *url, size_t url_len, double after_s, uint32_t flags,
                        const BkNotifyAction *actions, size_t action_count, const uint8_t *strings, size_t strings_len) {
    @autoreleasepool {
        if (!NSBundle.mainBundle.bundleIdentifier) {
            bk_push_notify_auth_event(handle, request_id, 0u);
            return 0u;
        }
        NSString *k = bk_notify_str(key, key_len), *link = bk_notify_str(url, url_len);
        if (!k.length) k = NSUUID.UUID.UUIDString;
        UNMutableNotificationContent *c = [[UNMutableNotificationContent alloc] init];
        c.title = bk_notify_str(title, title_len);
        c.body = bk_notify_str(body, body_len);
        c.sound = [UNNotificationSound defaultSound];
        NSMutableDictionary *urls = [NSMutableDictionary dictionary];
        UNNotificationCategory *category = bk_notify_category(actions, action_count, strings, strings_len, urls);
        if (category) c.categoryIdentifier = category.identifier;
        c.userInfo = @{ @"url": link, BK_NOTIFY_QUIET: @((flags & BK_NOTIFY_IS_QUIET) != 0u), BK_NOTIFY_ACTIONS: urls };
        double due = NSDate.date.timeIntervalSince1970 + after_s; // the user can take a while to allow it
        uint64_t ticket = bk_notify_ticket_issue(k);
        UNUserNotificationCenter *center = nil;
        @try {
            center = [UNUserNotificationCenter currentNotificationCenter];
            bk_notify_when_allowed(center, k, ticket, handle, request_id, ^{
                bk_notify_with_category(center, category, ^{
                    UNNotificationTrigger *when = after_s > 0.0
                        ? [UNTimeIntervalNotificationTrigger triggerWithTimeInterval:fmax(1.0, due - NSDate.date.timeIntervalSince1970) repeats:NO] : nil;
                    bk_notify_ticket_finish(center, k, ticket, [UNNotificationRequest requestWithIdentifier:k content:c trigger:when]);
                });
            });
            return 1u;
        } @catch (NSException *ex) {
            (void)ex;
            bk_notify_ticket_finish(center, k, ticket, nil);
            bk_push_notify_auth_event(handle, request_id, 0u);
            return 0u;
        }
    }
}

/// How to show one that comes while the app is in front: not at all if it is quiet.
static UNNotificationPresentationOptions bk_notify_presentation(UNNotification *notification) {
    if ([notification.request.content.userInfo[BK_NOTIFY_QUIET] isEqual:@YES]) return UNNotificationPresentationOptionNone;
    return UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList |
           UNNotificationPresentationOptionSound | UNNotificationPresentationOptionBadge;
}

/// What the user's answer to a notification opens: the URL of the button, or else of the notification. The text of a reply is
/// its last query item, `reply`. Nil if it was closed or has no URL.
static NSURL *bk_notify_response_url(UNNotificationResponse *response) {
    NSString *action = response.actionIdentifier;
    if ([action isEqualToString:UNNotificationDismissActionIdentifier]) return nil;
    UNNotificationRequest *request = response.notification.request;
    NSDictionary *info = request.content.userInfo;
    id urls = info[BK_NOTIFY_ACTIONS];
    NSURL *url = ([urls isKindOfClass:NSDictionary.class] ? bk_inbound_url(urls[action]) : nil)
        ?: bk_inbound_url(info[@"url"]) ?: bk_inbound_url(request.identifier);
    if (!url || ![response respondsToSelector:@selector(userText)]) return url;
    NSMutableCharacterSet *plain = [NSMutableCharacterSet characterSetWithCharactersInString:@"-._~"];
    [plain formUnionWithCharacterSet:[NSCharacterSet characterSetWithRange:NSMakeRange('0', 10)]];
    [plain formUnionWithCharacterSet:[NSCharacterSet characterSetWithRange:NSMakeRange('A', 26)]];
    [plain formUnionWithCharacterSet:[NSCharacterSet characterSetWithRange:NSMakeRange('a', 26)]];
    NSString *text = [((UNTextInputNotificationResponse *)response).userText stringByAddingPercentEncodingWithAllowedCharacters:plain];
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    parts.percentEncodedQueryItems = [parts.percentEncodedQueryItems ?: @[]
        arrayByAddingObject:[NSURLQueryItem queryItemWithName:@"reply" value:text ?: @""]];
    return parts.URL ?: url;
}
