// Included by each host before bk_notify_schedule() and bk_notify_cancel().
#import <os/lock.h>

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
