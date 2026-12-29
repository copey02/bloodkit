#!/usr/bin/env bash
# Check that a cancelled or replaced reminder never arrives, also while the system has yet to answer about
# permission, and that a click, a button and a reply open the right URL. The notification center is an in-memory fake, so Apple's is never touched.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d /tmp/bk_notify_cancel.XXXXXX)"
trap 'rm -rf "$dir"' EXIT
cp -R bloodkit "$dir/"
cd "$dir"

# Answers come when the test asks for them, in any order, as Apple's come later and on another thread.
cat > bloodkit/mac/fake_notify.h <<'OBJC'
@interface FakeSettings : NSObject
@property UNAuthorizationStatus authorizationStatus;
@end
@implementation FakeSettings
@end

@interface FakeCenter : NSObject
@property(strong) NSMutableArray<void (^)(UNAuthorizationStatus)> *lookups; // of the settings
@property(strong) NSMutableArray<void (^)(BOOL, NSError *)> *prompts;
@property(strong) NSMutableDictionary<NSString *, UNNotificationRequest *> *pending;
@property(copy) dispatch_block_t onLookup, onAdd;
@property(strong) NSSet<UNNotificationCategory *> *categories;
@property(strong) id delegate;
@end
@implementation FakeCenter
+ (instancetype)currentNotificationCenter {
    static FakeCenter *center;
    if (!center) center = [FakeCenter new];
    return center;
}
- (instancetype)init {
    if ((self = [super init])) [self reset];
    return self;
}
- (void)reset {
    _lookups = [NSMutableArray new];
    _prompts = [NSMutableArray new];
    _pending = [NSMutableDictionary new];
    _onLookup = _onAdd = nil;
}
- (void)getNotificationSettingsWithCompletionHandler:(void (^)(UNNotificationSettings *))handler {
    dispatch_block_t hook = _onLookup;
    _onLookup = nil;
    if (hook) hook();
    [_lookups addObject:^(UNAuthorizationStatus status) {
        FakeSettings *settings = [FakeSettings new];
        settings.authorizationStatus = status;
        handler((UNNotificationSettings *)(id)settings);
    }];
}
- (void)requestAuthorizationWithOptions:(UNAuthorizationOptions)options
                      completionHandler:(void (^)(BOOL, NSError *))handler {
    (void)options;
    [_prompts addObject:handler];
}
- (void)addNotificationRequest:(UNNotificationRequest *)request withCompletionHandler:(void (^)(NSError *))handler {
    (void)handler;
    dispatch_block_t hook = _onAdd;
    _onAdd = nil;
    if (hook) hook();
    _pending[request.identifier] = request;
}
- (void)removePendingNotificationRequestsWithIdentifiers:(NSArray<NSString *> *)keys {
    [_pending removeObjectsForKeys:keys];
}
- (void)removeAllPendingNotificationRequests { [_pending removeAllObjects]; }
- (void)removeDeliveredNotificationsWithIdentifiers:(NSArray<NSString *> *)keys { (void)keys; }
- (void)removeAllDeliveredNotifications {}
- (void)getNotificationCategoriesWithCompletionHandler:(void (^)(NSSet<UNNotificationCategory *> *))handler { handler(_categories ?: [NSSet set]); }
- (void)setNotificationCategories:(NSSet<UNNotificationCategory *> *)categories { _categories = categories; }
- (void)setBadgeCount:(NSInteger)count withCompletionHandler:(void (^)(NSError *))handler { (void)count; (void)handler; }
@end
#define UNUserNotificationCenter FakeCenter
OBJC
for file in bloodkit/mac/bloodkit_appkit.m bloodkit/ios/private/01_imports_scroll_log_and_slots.inc; do
    awk '{ print } /^#import <UserNotifications\/UserNotifications.h>/ { print "#include \"fake_notify.h\"" }' "$file" > fake.inc
    mv fake.inc "$file"
done

cat > host.m <<'OBJC'
#import <TargetConditionals.h>
#if TARGET_OS_MACCATALYST
#define HOST "catalyst"
#define BK_IOS_NO_MAIN
#import "ios/bloodkit_uikit.m"
uint64_t bk_ios_app_open(uint64_t) { abort(); }
uint32_t bk_ios_app_tick(uint64_t, uint64_t, double) { abort(); }
void bk_ios_app_close(uint64_t) { abort(); }
#else
#define HOST "mac"
#import "mac/bloodkit_appkit.m"
#endif

static const UNAuthorizationStatus ALLOWED = UNAuthorizationStatusAuthorized, REFUSED = UNAuthorizationStatusDenied,
                                   UNASKED = UNAuthorizationStatusNotDetermined;
static FakeCenter *center;
static uint64_t window;
static int failures;

static uint32_t scheduleBytes(uint32_t request, const void *key, size_t keyLen, const void *title, size_t titleLen) {
    return bk_notify_schedule(window, request, key, keyLen, title, titleLen, (const uint8_t *)"body", 4,
                              NSDate.date.timeIntervalSince1970 + 3600.0, 0, 0, 0);
}
static uint32_t schedule(uint32_t request, const char *title) {
    return scheduleBytes(request, "fern", 4, title, strlen(title));
}
static void cancel(BOOL all) {
    if (all) bk_notify_cancel((const uint8_t *)"", 0);
    else bk_notify_cancel((const uint8_t *)"fern", 4);
}

// Gives the n-th open question about the settings, or the n-th open prompt, its answer.
static void settings(NSUInteger n, UNAuthorizationStatus status) {
    void (^answer)(UNAuthorizationStatus) = center.lookups[n];
    [center.lookups removeObjectAtIndex:n];
    answer(status);
}
static void prompt(NSUInteger n, BOOL granted) {
    void (^answer)(BOOL, NSError *) = center.prompts[n];
    [center.prompts removeObjectAtIndex:n];
    answer(granted, nil);
}

static void check(const char *name, BOOL ok, NSString *seen) {
    printf("%s  %-8s %s: %s\n", ok ? "ok  " : "FAIL", HOST, name, seen.UTF8String);
    failures += !ok;
}

/// Compares the title of every pending reminder, the tickets left and the "request:granted" events, then starts afresh.
static void expect(const char *name, NSString *titles, NSString *events) {
    __block BOOL delivered = NO; // the events are sent through the main queue
    dispatch_async(dispatch_get_main_queue(), ^{ delivered = YES; });
    while (!delivered) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1.0, true);
    NSMutableArray *gotEvents = [NSMutableArray new], *gotTitles = [NSMutableArray new];
    for (BkEvent e; bk_app_drain_events(&e, 1);) {
        if (e.kind == BK_EV_NOTIFY_AUTH) [gotEvents addObject:[NSString stringWithFormat:@"%u:%u", e.b, e.a]];
    }
    for (NSString *key in [center.pending.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [gotTitles addObject:center.pending[key].content.title ?: @"nil"];
    }
    NSString *t = [gotTitles componentsJoinedByString:@" "], *e = [gotEvents componentsJoinedByString:@" "];
    NSUInteger tickets = bk_notify_tickets.count, open = center.lookups.count + center.prompts.count;
    check(name, [t isEqual:titles] && [e isEqual:events] && !tickets && !open,
          [NSString stringWithFormat:@"%lu pending [%@], %lu tickets, events [%@]",
                                     (unsigned long)gotTitles.count, t, (unsigned long)tickets, e]);
    [center reset];
    [bk_notify_tickets removeAllObjects];
}

static void cancelled(BOOL all) {
    schedule(1, "v1");
    cancel(all);
    settings(0, ALLOWED);
    expect(all ? "cancel all before the settings" : "cancel before the settings", @"", @"");

    schedule(1, "v1");
    settings(0, UNASKED);
    cancel(all);
    prompt(0, YES);
    expect(all ? "cancel all during the prompt" : "cancel during the prompt", @"", @"1:1");

    schedule(1, "v1");
    settings(0, ALLOWED);
    cancel(all);
    expect(all ? "cancel all when pending" : "cancel when pending", @"", @"");

    // The cancel comes from another thread just as the request is added. It has to wait, or it would find nothing.
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    center.onAdd = ^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            cancel(all);
            dispatch_semaphore_signal(done);
        });
        if (!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC))) {
            dispatch_semaphore_signal(done);
        }
    };
    schedule(1, "v1");
    settings(0, ALLOWED);
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    expect(all ? "cancel all during the add" : "cancel during the add", @"", @"");
}

static void rescheduled(void) {
    schedule(1, "v1");
    schedule(2, "v2");
    settings(1, ALLOWED);
    settings(0, ALLOWED);
    expect("reschedule, older answer last", @"v2", @"");

    schedule(1, "v1");
    schedule(2, "v2");
    settings(0, ALLOWED);
    settings(0, ALLOWED);
    expect("reschedule, older answer first", @"v2", @"");

    schedule(1, "v1");
    cancel(NO);
    schedule(2, "v2");
    settings(0, ALLOWED);
    check("the older answer after a cancel adds nothing", !center.pending.count,
          [NSString stringWithFormat:@"%lu pending", (unsigned long)center.pending.count]);
    settings(0, ALLOWED);
    expect("cancel, then reschedule", @"v2", @"");

    schedule(1, "fern");
    scheduleBytes(2, "aloe", 4, "aloe", 4);
    cancel(NO);
    settings(0, ALLOWED);
    settings(0, ALLOWED);
    expect("cancel leaves other keys alone", @"aloe", @"");
}

static void refused(void) {
    schedule(1, "v1");
    settings(0, REFUSED);
    expect("refused in the settings", @"", @"1:0");

    schedule(1, "v1");
    settings(0, UNASKED);
    prompt(0, NO);
    expect("refused in the prompt", @"", @"1:0");

    schedule(1, "v1");
    schedule(2, "v2");
    settings(0, REFUSED);
    settings(0, ALLOWED);
    expect("older one refused in the settings", @"v2", @"1:0");

    schedule(1, "v1");
    schedule(2, "v2");
    settings(0, UNASKED);
    settings(0, UNASKED);
    prompt(0, NO);
    prompt(0, YES);
    expect("older one refused in the prompt", @"v2", @"1:0 2:1");
}

static void thrown(void) {
    center.onLookup = ^{ [NSException raise:NSGenericException format:@"test"]; };
    uint32_t result = schedule(1, "v1");
    check("an exception returns 0", !result, @(result).stringValue);
    expect("exception", @"", @"1:0");

    center.onLookup = ^{
        schedule(2, "v2");
        [NSException raise:NSGenericException format:@"test"];
    };
    schedule(1, "v1");
    settings(0, ALLOWED);
    expect("exception in the older one", @"v2", @"1:0");

    // The lock must be free again after the center threw, or this cancel would abort.
    center.onAdd = ^{ [NSException raise:NSGenericException format:@"test"]; };
    schedule(1, "v1");
    @try { settings(0, ALLOWED); } @catch (NSException *) {}
    cancel(NO);
    expect("exception from the add", @"", @"");
}

static void allowed(void) {
    const UNAuthorizationStatus statuses[] = {ALLOWED, UNAuthorizationStatusProvisional, UNASKED};
    for (int i = 0; i < 3; ++i) {
        uint32_t result = schedule(1, "Water");
        settings(0, statuses[i]);
        if (statuses[i] == UNASKED) prompt(0, YES);
        UNNotificationRequest *request = center.pending[@"fern"];
        UNTimeIntervalNotificationTrigger *once = (id)request.trigger;
        check("body and time", result == 1 && [request.content.body isEqual:@"body"] &&
              [once isKindOfClass:UNTimeIntervalNotificationTrigger.class] && !once.repeats &&
              fabs(once.timeInterval - 3600.0) < 30.0, [NSString stringWithFormat:@"%@ %@", request.content.body, once.class]);
        expect("schedule", @"Water", statuses[i] == UNASKED ? @"1:1" : @"");
    }

    bk_notify_schedule(window, 1, (const uint8_t *)"fern", 4, (const uint8_t *)"Daily", 5, NULL, 0, 0.0, 1, 8, 30);
    settings(0, ALLOWED);
    UNCalendarNotificationTrigger *daily = (id)center.pending[@"fern"].trigger;
    check("daily time", [daily isKindOfClass:UNCalendarNotificationTrigger.class] && daily.repeats &&
          daily.dateComponents.hour == 8 && daily.dateComponents.minute == 30, NSStringFromClass(daily.class));
    expect("schedule daily", @"Daily", @"");

    scheduleBytes(1, NULL, 0, "a", 1);
    scheduleBytes(2, NULL, 0, "a", 1);
    settings(0, ALLOWED);
    settings(0, ALLOWED);
    expect("without a key each is its own", @"a a", @"");
}

static void invalidText(void) {
    uint32_t result = scheduleBytes(1, "\xff\xfe", 2, "v1", 2);
    check("a key that is not UTF-8 returns 0", !result, @(result).stringValue);
    if (center.lookups.count) {
        @try { settings(0, ALLOWED); } @catch (NSException *e) { check("no exception", NO, e.reason); }
    }
    expect("key that is not UTF-8", @"", @"1:0");

    schedule(1, "v1");
    bk_notify_cancel((const uint8_t *)"\xff\xfe", 2);
    settings(0, ALLOWED);
    expect("cancel with a key that is not UTF-8", @"v1", @"");

    scheduleBytes(1, "fern", 4, "\xff\xfe", 2);
    @try { settings(0, ALLOWED); } @catch (NSException *e) { check("no exception", NO, e.reason); }
    check("a title that is not UTF-8 is empty", [center.pending[@"fern"].content.title isEqual:@""],
          [NSString stringWithFormat:@"%lu pending", (unsigned long)center.pending.count]);
    expect("title that is not UTF-8", @"", @"");
}

// What the system hands over when the user answers a notification.
@interface FakeNotification : NSObject
@property UNNotificationRequest *request;
@property NSDate *date;
@end
@implementation FakeNotification
@end
@interface FakeResponse : NSObject
@property FakeNotification *notification;
@property NSString *actionIdentifier;
@end
@implementation FakeResponse
@end
@interface FakeReply : FakeResponse
@property NSString *userText;
@end
@implementation FakeReply
@end

static uint32_t openWith(const char *key, const char *url, double after, uint32_t flags, const BkNotifyAction *actions, size_t count, const char *strings) {
    return bk_notify_open(window, 1, (const uint8_t *)key, strlen(key), (const uint8_t *)"Done", 4, (const uint8_t *)"body", 4,
                          (const uint8_t *)url, strlen(url), after, flags, actions, count, (const uint8_t *)strings, strlen(strings));
}
/// The user picks `action`, or types `text`. Returns the URLs the app gets.
static NSString *answer(UNNotificationRequest *request, NSString *action, NSString *text) {
    static double date;
    FakeResponse *r = text ? [FakeReply new] : [FakeResponse new];
    if (text) ((FakeReply *)r).userText = text;
    r.actionIdentifier = action;
    r.notification = [FakeNotification new];
    r.notification.request = request;
    r.notification.date = [NSDate dateWithTimeIntervalSince1970:++date];
#if TARGET_OS_MACCATALYST
    g_primary_handle = window;
    id delegate = [BKIOSNotificationDelegate new];
#else
    id delegate = [BKNotificationDelegate new];
#endif
    __block BOOL done = NO;
    [delegate userNotificationCenter:(id)center didReceiveNotificationResponse:(id)r withCompletionHandler:^{ done = YES; }];
    while (!done) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1.0, true);
    NSMutableArray *urls = [NSMutableArray new];
    for (BkEvent e; bk_app_drain_events(&e, 1);) {
        if (e.kind != BK_EV_OPEN_URL) continue;
        uint8_t text8[1024];
        uint32_t n = bk_event_text_copy(window, e.text_off, e.text_len, text8, sizeof(text8));
        [urls addObject:[[NSString alloc] initWithBytes:text8 length:n encoding:NSUTF8StringEncoding] ?: @"nil"];
    }
    return [urls componentsJoinedByString:@" "];
}
static void opens(const char *name, UNNotificationRequest *request, NSString *action, NSString *text, NSString *want) {
    NSString *got = answer(request, action, text);
    check(name, [got isEqual:want], got);
}
static UNNotificationPresentationOptions shown(UNNotificationRequest *request) {
    FakeNotification *n = [FakeNotification new];
    n.request = request;
    return bk_notify_presentation((UNNotification *)(id)n);
}

static void opened(void) {
    openWith("demo://run/7", "demo://run/7", 0.0, 0, NULL, 0, "");
    openWith("demo://run/7", "demo://run/7", 0.0, BK_NOTIFY_IS_QUIET, NULL, 0, "");
    settings(0, ALLOWED);
    settings(0, ALLOWED);
    check("one URL, one notification", center.pending.count == 1, @(center.pending.count).stringValue);
    UNNotificationRequest *run = center.pending[@"demo://run/7"];
    check("at once, and without buttons", !run.trigger && !run.content.categoryIdentifier.length, run.trigger.description ?: @"no trigger");
    check("a quiet one doesn't show in front", shown(run) == UNNotificationPresentationOptionNone, @(shown(run)).stringValue);
    opens("a click", run, UNNotificationDefaultActionIdentifier, nil, @"demo://run/7");
    opens("closing it", run, UNNotificationDismissActionIdentifier, nil, @"");
    expect("open", @"Done", @"");

    openWith("tea", "demo://tea", 180.0, 0, NULL, 0, "");
    settings(0, UNASKED);
    prompt(0, YES);
    UNNotificationRequest *tea = center.pending[@"tea"];
    double due = ((UNTimeIntervalNotificationTrigger *)tea.trigger).timeInterval;
    check("a scheduled one", due > 170.0 && due <= 180.0 && (shown(tea) & UNNotificationPresentationOptionBanner), @(due).stringValue);
    opens("a click on it", tea, UNNotificationDefaultActionIdentifier, nil, @"demo://tea");
    expect("schedule open", @"Done", @""); // the answer about permission went with the URL

    // Stop | demo://stop, Reply | demo://say?id=7 | Message, Later
    const char *strings = "Stopdemo://stopReplydemo://say?id=7MessageLater";
    BkNotifyAction three[] = {
        {.flags = BK_NOTIFY_ACTION_DESTRUCTIVE | BK_NOTIFY_ACTION_OPENS_APP, .title_len = 4, .url_off = 4, .url_len = 11},
        {.flags = BK_NOTIFY_ACTION_REPLY, .title_off = 15, .title_len = 5, .url_off = 20, .url_len = 15, .hint_off = 35, .hint_len = 7},
        {.title_off = 42, .title_len = 5},
    };
    center.categories = [NSSet setWithObject:[UNNotificationCategory categoryWithIdentifier:@"app's own" actions:@[] intentIdentifiers:@[] options:0]];
    openWith("ask", "demo://ask", 0.0, 0, three, 3, strings);
    openWith("ask 2", "demo://ask/2", 0.0, 0, three, 3, strings);
    openWith("ask 3", "demo://ask/3", 0.0, 0, three + 2, 1, strings);
    for (int i = 0; i < 3; i++) settings(0, ALLOWED);
    UNNotificationRequest *ask = center.pending[@"ask"];
    check("the same buttons share a category, and others stay", center.categories.count == 3 &&
          [ask.content.categoryIdentifier isEqual:center.pending[@"ask 2"].content.categoryIdentifier], @(center.categories.count).stringValue);
    UNNotificationCategory *category = nil;
    for (UNNotificationCategory *c in center.categories) if ([c.identifier isEqual:ask.content.categoryIdentifier]) category = c;
    UNTextInputNotificationAction *reply = (id)category.actions[1];
    check("the buttons", category.actions.count == 3 && [category.actions[0].title isEqual:@"Stop"] &&
          category.actions[0].options == (UNNotificationActionOptionDestructive | UNNotificationActionOptionForeground) &&
          [reply isKindOfClass:UNTextInputNotificationAction.class] && [reply.textInputPlaceholder isEqual:@"Message"] &&
          ![category.actions[2] isKindOfClass:UNTextInputNotificationAction.class], category.actions.description);
    opens("a button", ask, category.actions[0].identifier, nil, @"demo://stop");
    opens("a reply", ask, reply.identifier, @"a&b = c+d #1\nü", @"demo://say?id=7&reply=a%26b%20%3D%20c%2Bd%20%231%0A%C3%BC");
    opens("a button without a URL", ask, category.actions[2].identifier, nil, @"demo://ask");
    expect("buttons", @"Done Done Done", @"");

    openWith("file", "file:///etc/passwd", 0.0, 0, NULL, 0, "");
    settings(0, ALLOWED);
    NSString *got = answer(center.pending[@"file"], UNNotificationDefaultActionIdentifier, nil);
    check("no file is opened", ![got containsString:@"file:"], got);
    expect("file", @"Done", @"");
}

int main(void) {
    @autoreleasepool {
        center = [FakeCenter currentNotificationCenter];
        window = bk_slot_alloc()->handle;
        allowed();
        cancelled(NO);
        cancelled(YES);
        rescheduled();
        refused();
        thrown();
        invalidText();
        opened();
        printf("%s\n", failures ? "NOTIFY_CANCEL_FAIL " HOST : "NOTIFY_CANCEL_PASS " HOST);
        return failures != 0;
    }
}
OBJC
# The hosts schedule nothing without a bundle identifier.
cat > info.plist <<'PLIST'
<?xml version="1.0"?><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.bloodkit.test-notify-cancel</string>
</dict></plist>
PLIST
sdk="$(xcrun --sdk macosx --show-sdk-path)"
flags=(-std=c23 -fobjc-arc -Wall -Wextra -Werror -Wno-c23-extensions -Ibloodkit/mac -Ibloodkit
       host.m bloodkit/mac/bloodkit_{metal,audio}.m -Wl,-sectcreate,__TEXT,__info_plist,info.plist)
for fw in Foundation Metal QuartzCore CoreText CoreGraphics CoreImage IOSurface AVFoundation AVFAudio \
          UniformTypeIdentifiers UserNotifications ImageIO CoreMedia CoreVideo Security LocalAuthentication; do
    flags+=(-framework "$fw")
done

# The arguments are the host's name and what its clang command adds.
test_host() {
    local host="$1"
    shift
    xcrun --sdk macosx clang "${flags[@]}" "$@" -o "$host" || return 1
    # Not even linked, so nothing here can reach the real one.
    nm -u "$host" > "$host.imports" || return 1
    if grep UNUserNotificationCenter "$host.imports"; then
        echo "FAIL $host: would use the real notification center"
        return 1
    fi
    "./$host"
}

test_host mac -framework AppKit > mac.out 2>&1 &
mac_job=$!
test_host catalyst -target "$(uname -m)-apple-ios17.4-macabi" \
    -isystem "$sdk/System/iOSSupport/usr/include" -iframework "$sdk/System/iOSSupport/System/Library/Frameworks" \
    -L"$sdk/System/iOSSupport/usr/lib" -framework UIKit > catalyst.out 2>&1 &
catalyst_job=$!
status=0
wait "$mac_job" || status=1
wait "$catalyst_job" || status=1
cat mac.out catalyst.out
exit "$status"
