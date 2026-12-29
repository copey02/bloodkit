// The native half of the dev loop, for the Mac and the iPhone simulator. scripts/dev.sh compiles it in the place
// of the empty mac/bloodkit_dev.m, in its own copy of the code. It wakes up only when dev.sh started the app.
//
// Everything goes through one folder, BK_DEV_DIR:
//   state.json   what the app keeps over a reload (see dev_hooks.blood.in)
//   ready        written once the first whole frame is on screen
//   error.txt    a failed build; while it is there every window shows it
//   req, res     a question of bk_dev_ctl.py and its answer (`bk inspect`, `bk a11y`, `bk act`)
#import <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#else
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#endif
#import <errno.h>
#import <fcntl.h>
#import <signal.h>
#import <sys/stat.h>
#import <unistd.h>
#import "bloodkit_internal.h"

// The build scripts look for this in a finished app and refuse to ship one that has it.
const char bk_dev_marker[] __attribute__((used)) = "__bk_dev_build__";

// Keep the original directory open for the process lifetime, even if its path is replaced.
static int g_dir = -1;

static int dev_open_dir(const char *path) {
    // Darwin's temporary directories can start with the system aliases /tmp and /var.
    char physical[PATH_MAX];
    if (strncmp(path, "/tmp/", 5) == 0 || strncmp(path, "/var/", 5) == 0) {
        if (snprintf(physical, sizeof physical, "/private%s", path) >= (int)sizeof physical) {
            errno = ENAMETOOLONG;
            return -1;
        }
        path = physical;
    }
    // O_NOFOLLOW_ANY covers every component and Darwin rejects combining it with O_NOFOLLOW.
    return open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY);
}

static int dev_open_file(const char *name, int flags, struct stat *st) {
    if (g_dir < 0) return -1;
    int fd = openat(g_dir, name, flags | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0600);
    if (fd < 0) return -1;
    if (fstat(fd, st) == 0 && S_ISREG(st->st_mode)) return fd;
    close(fd);
    if (flags & O_EXCL) unlinkat(g_dir, name, 0);
    return -1;
}

static NSData *dev_read(int fd, off_t size) {
    if (size <= 0 || size > (16u << 20)) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:(size_t)size];
    uint8_t *bytes = data.mutableBytes;
    size_t left = data.length;
    while (left) {
        ssize_t n = read(fd, bytes, left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return nil;
        bytes += n;
        left -= n;
    }
    return data;
}

static BOOL dev_replace(const char *name, const uint8_t *bytes, size_t left) {
    char tmp[32];
    snprintf(tmp, sizeof tmp, ".bk-%08x%08x", arc4random(), arc4random());
    struct stat st;
    int fd = dev_open_file(tmp, O_WRONLY | O_CREAT | O_EXCL, &st);
    if (fd < 0) return NO;
    while (left) {
        ssize_t n = write(fd, bytes, left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        bytes += n;
        left -= n;
    }
    if (close(fd) == 0 && !left && renameat(g_dir, tmp, g_dir, name) == 0) return YES;
    unlinkat(g_dir, tmp, 0);
    return NO;
}

// --- What the Blood side asks ---

uint32_t bk_dev_flags(void) {
    if (g_dir < 0) return 0u;
    const char *warn = getenv("BK_DEV_WARN");
    return 1u | ((warn && strcmp(warn, "0") == 0) ? 0u : 2u);
}

uint32_t bk_dev_state_read(uint8_t *out, size_t cap) {
    struct stat st;
    int fd = dev_open_file("state.json", O_RDONLY, &st);
    if (fd < 0) return 0u;
    NSData *d = dev_read(fd, st.st_size);
    close(fd);
    if (!d.length) return 0u;
    if (out && cap > 0) memcpy(out, d.bytes, MIN(cap, d.length));
    return (uint32_t)d.length;
}

void bk_dev_state_write(const uint8_t *json, size_t len) {
    dev_replace("state.json", json, len);
    static BOOL ready = NO;
    if (!ready) ready = dev_replace("ready", NULL, 0);
}

// All calls run on the UI thread. The host owns the bytes until the next
// publish for the same handle, including while a different window is busy.
typedef struct {
    uint64_t handle, sequence;
    NSData *tree, *outline, *routes, *scroll;
    NSString *act;
    BOOL act_shows, busy;
    int act_frames;
    double act_began;
} BKDevWindow;
static BKDevWindow g_windows[32];
static uint64_t g_sequence;
static NSData *g_steps[32];
static uint64_t g_next_step;

static NSString *dev_id(BKDevWindow *w) {
    return [NSString stringWithFormat:@"w%llu", (unsigned long long)w->handle];
}

void bk_dev_log(const uint8_t *line, size_t len) {
    if (len > 8 && !memcmp(line, "BK_STEP ", 8)) {
        g_steps[g_next_step++ % 32] = [NSData dataWithBytes:line + 8 length:len - 8];
        return;
    }
    fprintf(stderr, "%.*s\n", (int)len, (const char *)line);
}

static NSData *dev_timeline(NSString *window, BOOL wasted) {
    uint64_t first = g_next_step > 32 ? g_next_step - 32 : 0;
    NSString *start = [NSString stringWithFormat:@"{\"capacity\":32,\"dropped\":%llu,\"steps\":[", (unsigned long long)first];
    NSMutableData *out = [[start dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    BOOL comma = NO;
    for (uint64_t i = first; i < g_next_step; i++) {
        NSData *bytes = g_steps[i % 32];
        if (window || wasted) {
            NSDictionary *step = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:NULL];
            if (window && ![step[@"window"] isEqual:window]) continue;
            if (wasted && ![step[@"wasted"] boolValue]) continue;
        }
        if (comma) [out appendBytes:"," length:1];
        [out appendData:bytes];
        comma = YES;
    }
    [out appendBytes:"]}" length:2];
    return out;
}

/// `res` is one line of JSON and then what was asked for, as it is.
static void dev_reply(BKDevWindow *w, NSString *rid, NSString *error, NSData *body) {
#if TARGET_OS_IPHONE
    BOOL active = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
#else
    BOOL active = NSApp.isActive || NSApp.keyWindow != nil; // must never come from `bk act`
#endif
    NSMutableDictionary *head = [@{ @"id" : rid, @"ok" : @(!error), @"active" : @(active), @"frames" : @(w ? w->act_frames : 0) } mutableCopy];
    if (w) head[@"window"] = dev_id(w);
    if (error) head[@"error"] = error;
    NSMutableData *out = [[NSJSONSerialization dataWithJSONObject:head options:0 error:NULL] mutableCopy];
    [out appendBytes:"\n" length:1];
    if (body) [out appendData:body];
    dev_replace("res", out.bytes, out.length);
}

static void dev_answer(NSString *rid, NSString *error, NSData *body) {
    dev_reply(NULL, rid, error, body);
}

static void dev_prune(void) {
    for (unsigned i = 0; i < 32; i++) {
        BKDevWindow *w = &g_windows[i];
        if (!w->handle || bk_slot_get(w->handle)) continue;
        if (w->act) dev_reply(w, w->act, @"window closed before the next frame", nil);
        *w = (BKDevWindow){0};
    }
}

static BKDevWindow *dev_window(uint64_t handle, BOOL create) {
    BKDevWindow *empty = NULL;
    if (!handle) return NULL;
    for (unsigned i = 0; i < 32; i++) {
        BKDevWindow *w = &g_windows[i];
        if (w->handle == handle) return w;
        if (!w->handle && !empty) empty = w;
    }
    if (!create || !empty) return NULL;
    empty->handle = handle;
    empty->sequence = ++g_sequence;
    return empty;
}

void bk_dev_publish(uint64_t handle, uint32_t busy, const uint8_t *tree, size_t tree_len, const uint8_t *outline, size_t outline_len,
                    const uint8_t *routes, size_t routes_len) {
    BKDevWindow *w = dev_window(handle, NO);
    if (!w) {
        dev_prune();
        w = dev_window(handle, YES);
        if (!w) return;
    }
    w->busy = busy != 0;
    if (tree_len) { // else it is as before
        w->tree = [NSData dataWithBytes:tree length:tree_len];
        w->outline = [NSData dataWithBytes:outline length:outline_len];
        w->routes = [NSData dataWithBytes:routes length:routes_len];
    }
    // An app that never rests must not keep the answer for ever.
    if (!w->act || (++w->act_frames < 10 && busy)) return;
    dev_reply(w, w->act, nil, w->act_shows ? w->outline : nil);
    w->act = nil;
}

uint32_t bk_dev_scroll_take(uint8_t *out, size_t cap) {
    uint64_t handle;
    if (cap < sizeof handle) return 0;
    memcpy(&handle, out, sizeof handle);
    BKDevWindow *w = dev_window(handle, NO);
    if (!w) return 0;
    NSData *d = w->scroll;
    w->scroll = nil;
    if (!d || d.length > cap) return 0u;
    memcpy(out, d.bytes, d.length);
    return (uint32_t)d.length;
}

static NSString *dev_text(NSDictionary *from, NSString *key) {
    NSString *s = from[key];
    return [s isKindOfClass:NSString.class] ? s : @"";
}

/// Finds what `target` names, by its ref or by the app's id. Returns what is wrong, or nil.
static NSString *dev_find(BKDevWindow *w, NSString *target, NSString *verb, NSDictionary **found) {
    NSArray<NSDictionary *> *routes = w->routes ? [NSJSONSerialization JSONObjectWithData:w->routes options:0 error:NULL] : nil;
    NSMutableArray<NSDictionary *> *hits = [NSMutableArray array];
    NSDictionary *other = nil;
    for (NSDictionary *r in routes) {
        if ([r[@"ref"] isEqual:target]) { // no two have the same
            hits = [@[ r ] mutableCopy];
            break;
        }
        if (![r[@"id"] isEqual:target]) continue;
        if ([r[@"verb"] isEqual:verb]) [hits addObject:r]; else other = r;
    }
    if (hits.count > 1) {
        return [NSString stringWithFormat:@"\"%@\" is the id of several controls. Use a ref: %@", target,
                                          [[hits valueForKey:@"ref"] componentsJoinedByString:@", "]];
    }
    NSDictionary *hit = hits.firstObject ?: other;
    if (!hit) return [NSString stringWithFormat:@"nothing on screen that takes input has the id or ref \"%@\". See bk a11y", target];
    if (![hit[@"verb"] isEqual:verb]) return [NSString stringWithFormat:@"\"%@\" doesn't take %@", target, verb];
    if (![hit[@"enabled"] boolValue]) return [NSString stringWithFormat:@"\"%@\" is disabled", target];
    *found = hit;
    return nil;
}

/// Puts the input among the events of the window, where VoiceOver's and the keyboard's go too. Nothing becomes active or key.
static NSString *dev_act(BKDevWindow *w, NSString *rid, NSDictionary *req) {
    if (w->act && CACurrentMediaTime() - w->act_began < 2.0) return @"the app still works on another bk act";
    BkWindowSlot *slot = bk_slot_get(w->handle);
    if (!slot) return @"the app has no window";
    NSString *verb = dev_text(req, @"verb"), *target = dev_text(req, @"target");
    if ([verb isEqual:@"scroll"]) {
        NSArray *lists = [[NSJSONSerialization JSONObjectWithData:w->tree options:0 error:NULL] valueForKeyPath:@"lists.id"];
        if (![lists containsObject:target]) return [NSString stringWithFormat:@"no list on screen has the id \"%@\"", target];
        NSNumber *row = req[@"row"], *by = req[@"by"];
        if (![row isKindOfClass:NSNumber.class] || ![by isKindOfClass:NSNumber.class]) return @"scroll needs a row or a distance";
        w->scroll = [NSJSONSerialization dataWithJSONObject:@{ @"id" : target, @"row" : @(row.longLongValue), @"by" : by } options:0 error:NULL];
    } else {
        NSDictionary *r = nil;
        NSString *error = dev_find(w, target, verb, &r);
        if (error) return error;
        BkEvent ev = {0};
        ev.kind = [r[@"kind"] unsignedIntValue];
        ev.a = [r[@"a"] unsignedIntValue];
        ev.b = [r[@"b"] unsignedIntValue];
        ev.c = [r[@"c"] unsignedIntValue];
        ev.d = [r[@"d"] unsignedIntValue];
        ev.x = (float)ev.c;
        ev.timestamp_s = CACurrentMediaTime();
        if ([verb isEqual:@"type"]) {
            NSData *text = [dev_text(req, @"text") dataUsingEncoding:NSUTF8StringEncoding];
            if (text.length) {
                ev.text_off = bk_slot_push_native_text(slot, text.bytes, text.length, &ev.text_len);
                if (!ev.text_off) return @"the text is too long";
            }
            if ([req[@"submit"] isEqual:@YES]) {
                ev.kind = ev.kind == BK_EV_NATIVE_TEXT_CHANGED ? BK_EV_NATIVE_TEXT_SUBMITTED : BK_EV_HOSTED_SEARCH_SUBMITTED;
            }
        }
        bk_slot_push_event(slot, ev);
    }
    w->act = rid;
    w->act_shows = [req[@"show"] isEqual:@YES];
    w->act_frames = 0;
    w->act_began = CACurrentMediaTime();
    bk_app_wake_window(w->handle);
    return nil;
}

/// Runs when anything in the folder changed, also for the files written here.
static void dev_request(void) {
    struct stat st;
    int fd = dev_open_file("req", O_RDONLY, &st);
    if (fd < 0) return;
    NSData *data = dev_read(fd, st.st_size);
    close(fd);
    unlinkat(g_dir, "req", 0);
    NSDictionary *req = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![req isKindOfClass:NSDictionary.class]) return;
    NSString *rid = dev_text(req, @"id"), *op = dev_text(req, @"op"), *error = nil;
    dev_prune();
    // The file protocol accepts both JSON fields and /op?window=... paths.
    NSURLComponents *url = [NSURLComponents componentsWithString:op];
    NSMutableDictionary *args = [req mutableCopy];
    for (NSURLQueryItem *item in url.queryItems) if (item.value) args[item.name] = item.value;
    op = [url.path hasPrefix:@"/"] ? [url.path substringFromIndex:1] : url.path;
    NSString *selector = dev_text(args, @"window");
    BOOL all = [selector isEqual:@"all"];
    BOOL listing = [op isEqual:@"windows"];
    BOOL timeline = [op isEqual:@"timeline"];
    BOOL inspect = [op isEqual:@"inspect"], outline = [op isEqual:@"a11y"];
    if (all && [op isEqual:@"act"]) return dev_answer(rid, @"act requires one window", nil);
    NSMutableArray *entries = [NSMutableArray array];
    BKDevWindow *chosen = NULL;
    int best = -1;
    for (unsigned i = 0; i < 32; i++) {
        BKDevWindow *w = &g_windows[i];
        if (!w->tree) continue;
        BkWindowSlot *slot = bk_slot_get(w->handle);
        if (!slot || slot->style_mode == BK_WIN_HEADLESS) continue;
        BOOL settings = slot->style_mode == BK_WIN_SETTINGS;
        BOOL panel = slot->style_mode == BK_WIN_FLOATING_PANEL || slot->style_mode == BK_WIN_OVERLAY_HUD;
        BOOL key = slot->window.isKeyWindow;
#if TARGET_OS_IPHONE
        BOOL main = key;
#else
        BOOL main = slot->window.isMainWindow;
#endif
        NSDictionary *tree = [NSJSONSerialization JSONObjectWithData:w->tree options:0 error:NULL];
        BOOL sheet = dev_text(tree, @"sheet").length > 0;
        if (listing || all) {
            NSMutableDictionary *info = [@{@"id":dev_id(w), @"key":@(key), @"main":@(main), @"busy":@(w->busy),
                @"kind":settings ? @"settings" : panel ? @"panel" : @"document",
                @"page":dev_text(tree, @"page"), @"sheet":dev_text(tree, @"sheet")} mutableCopy];
            if (inspect && tree) info[@"tree"] = tree;
            if (outline) info[@"outline"] = [[NSString alloc] initWithData:w->outline encoding:NSUTF8StringEncoding] ?: @"";
            [entries addObject:info];
            continue;
        }
        if (selector.length && ![selector isEqual:dev_id(w)] &&
            !([selector isEqual:@"main"] && !settings && !panel) &&
            !([selector isEqual:@"settings"] && settings) && !([selector isEqual:@"sheet"] && sheet)) continue;
        int score = key ? 4 : main ? 3 : (!settings && !panel) ? 2 : 1;
        if (score > best || (score == best && w->sequence < chosen->sequence)) { chosen = w; best = score; }
    }
    if (listing || (all && (inspect || outline)))
        return dev_answer(rid, nil, [NSJSONSerialization dataWithJSONObject:@{@"windows":entries} options:0 error:NULL]);
    if (timeline && (chosen || all || !selector.length))
        return dev_answer(rid, nil, dev_timeline(chosen ? dev_id(chosen) : nil, [args[@"wasted"] boolValue]));
    if (!chosen) error = selector.length ? @"no such window" : @"the app has drawn nothing yet";
    else if (inspect) return dev_reply(chosen, rid, nil, chosen->tree);
    else if (outline) return dev_reply(chosen, rid, nil, chosen->outline);
    else if ([op isEqual:@"act"]) error = dev_act(chosen, rid, req);
    else error = @"this app doesn't know that request. Restart bk dev";
    if (error) dev_reply(chosen, rid, error, nil);
}

// --- The build error on top of the windows ---

#if TARGET_OS_IPHONE
typedef UIView BKDevView;
typedef UIWindow BKDevNativeWindow;
#define DEV_COLOR(r, g, b, a) [UIColor colorWithRed:(r) green:(g) blue:(b) alpha:(a)]
#define DEV_FONT UIFont
#else
typedef NSView BKDevView;
typedef NSWindow BKDevNativeWindow;
#define DEV_COLOR(r, g, b, a) [NSColor colorWithSRGBRed:(r) green:(g) blue:(b) alpha:(a)]
#define DEV_FONT NSFont
#endif

static NSString *g_error = @"";
static BOOL g_dismissed = NO;
static void dev_show_error(void);

static NSAttributedString *dev_error_text(void) {
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    NSArray<NSString *> *lines = [g_error componentsSeparatedByString:@"\n"];
    [lines enumerateObjectsUsingBlock:^(NSString *line, NSUInteger i, BOOL *stop) {
        (void)stop;
        id color = i == 0 ? DEV_COLOR(1.0, 0.74, 0.46, 1.0) : (i == 1 ? DEV_COLOR(1.0, 0.48, 0.46, 1.0) : DEV_COLOR(0.93, 0.94, 0.97, 0.95));
        id font = [DEV_FONT monospacedSystemFontOfSize:12.0 weight:i <= 1 ? 0.3 : 0.0];
        NSString *piece = i + 1 < lines.count ? [line stringByAppendingString:@"\n"] : line;
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:piece attributes:@{
            NSFontAttributeName : font, NSForegroundColorAttributeName : color }]];
    }];
    return out;
}

static void dev_style_box(CALayer *layer, CGColorRef fill, CGColorRef line, CGFloat radius, CGFloat width) {
    layer.backgroundColor = fill;
    layer.borderColor = line;
    layer.cornerRadius = radius;
    layer.borderWidth = width;
}

@interface BKDevErrorView : BKDevView
@property (nonatomic, copy) NSString *shown;
@end

@implementation BKDevErrorView {
    BKDevView *_card;
#if TARGET_OS_IPHONE
    UILabel *_title, *_hint;
    UIButton *_dismiss;
    UITextView *_text;
#else
    NSTextField *_title, *_hint;
    NSButton *_dismiss;
    NSScrollView *_scroll;
    NSTextView *_text;
#endif
}

- (void)dismiss {
    g_dismissed = YES;
    dev_show_error();
}

#if TARGET_OS_IPHONE

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.layer.zPosition = 100000.0;
    _card = [[UIView alloc] initWithFrame:CGRectZero];
    _title = [[UILabel alloc] initWithFrame:CGRectZero];
    _title.text = @"BUILD ERROR";
    _hint = [[UILabel alloc] initWithFrame:CGRectZero];
    _hint.text = @"Fix it and save. The app below still works.";
    _dismiss = [UIButton buttonWithType:UIButtonTypeSystem];
    [_dismiss setTitle:@"Dismiss" forState:UIControlStateNormal];
    [_dismiss setTitleColor:DEV_COLOR(0.95, 0.95, 0.95, 1.0) forState:UIControlStateNormal];
    _dismiss.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    _dismiss.backgroundColor = DEV_COLOR(1.0, 1.0, 1.0, 0.12);
    _dismiss.layer.cornerRadius = 7.0;
    _dismiss.accessibilityLabel = @"Dismiss Build Error";
    [_dismiss addTarget:self action:@selector(dismiss) forControlEvents:UIControlEventTouchUpInside];
    _text = [[UITextView alloc] initWithFrame:CGRectZero];
    _text.editable = NO;
    _text.textContainerInset = UIEdgeInsetsMake(10.0, 8.0, 10.0, 8.0);
    dev_style_box(_text.layer, DEV_COLOR(0.06, 0.05, 0.06, 0.94).CGColor, DEV_COLOR(1.0, 1.0, 1.0, 0.09).CGColor, 9.0, 1.0);
    [self addSubview:_card];
    for (UIView *v in @[ _title, _dismiss, _text, _hint ]) [_card addSubview:v];
    [self styleCard];
    return self;
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    return CGRectContainsPoint(_card.frame, point); // the app below still gets every other touch
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UIEdgeInsets sa = self.safeAreaInsets;
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat top = MAX(54.0, sa.top + 8.0);
    CGFloat cw = MIN(680.0, MAX(260.0, w - 2.0 * MAX(14.0, MAX(sa.left, sa.right) + 8.0)));
    CGFloat ch = MIN(360.0, MAX(180.0, h - top - sa.bottom - 24.0));
    _card.frame = CGRectMake(floor((w - cw) * 0.5), top, cw, ch);
    _title.frame = CGRectMake(14.0, 12.0, 120.0, 24.0);
    _dismiss.frame = CGRectMake(cw - 90.0, 11.0, 76.0, 26.0);
    _text.frame = CGRectMake(14.0, 44.0, cw - 28.0, ch - 80.0);
    _hint.frame = CGRectMake(14.0, ch - 26.0, cw - 28.0, 18.0);
}

#else

- (BOOL)isFlipped { return YES; }

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.wantsLayer = YES;
    self.layer.zPosition = 100000.0;
    _card = [[NSView alloc] initWithFrame:NSZeroRect];
    _card.wantsLayer = YES;
    _card.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    _title = [NSTextField labelWithString:@"BUILD ERROR"];
    _hint = [NSTextField labelWithString:@"Fix it and save. The app below still works."];
    _dismiss = [NSButton buttonWithTitle:@"Dismiss" target:self action:@selector(dismiss)];
    _dismiss.controlSize = NSControlSizeSmall;
    _dismiss.accessibilityLabel = @"Dismiss Build Error";
    _scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    _scroll.hasVerticalScroller = YES;
    _scroll.drawsBackground = NO;
    _scroll.wantsLayer = YES;
    dev_style_box(_scroll.layer, DEV_COLOR(0.06, 0.05, 0.06, 0.94).CGColor, DEV_COLOR(1.0, 1.0, 1.0, 0.09).CGColor, 9.0, 1.0);
    _text = [[NSTextView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 600.0, 300.0)];
    _text.editable = NO;
    _text.drawsBackground = NO;
    _text.textContainerInset = NSMakeSize(10.0, 10.0);
    _text.verticallyResizable = YES;
    _text.autoresizingMask = NSViewWidthSizable;
    _text.textContainer.widthTracksTextView = YES;
    _scroll.documentView = _text;
    [self addSubview:_card];
    for (NSView *v in @[ _title, _dismiss, _scroll, _hint ]) [_card addSubview:v];
    [self styleCard];
    return self;
}

- (NSView *)hitTest:(NSPoint)point {
    NSPoint p = [self convertPoint:point fromView:self.superview];
    return NSPointInRect(p, _card.frame) ? [super hitTest:point] : nil; // the app below still gets every other click
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat cw = MIN(760.0, MAX(300.0, w - 72.0));
    // A sheet can be lower than the card would like to be. All of it has to show, Dismiss and the hint too.
    CGFloat ch = MIN(420.0, MAX(MIN(180.0, h - 16.0), h - 80.0));
    _card.frame = NSMakeRect(floor((w - cw) * 0.5), MIN(44.0, floor((h - ch) * 0.5)), cw, ch);
    // The card counts from its bottom edge.
    _title.frame = NSMakeRect(16.0, ch - 35.0, 120.0, 18.0);
    _dismiss.frame = NSMakeRect(cw - 92.0, ch - 38.0, 76.0, 26.0);
    _scroll.frame = NSMakeRect(16.0, 36.0, cw - 32.0, ch - 84.0);
    _text.frame = NSMakeRect(0.0, 0.0, _scroll.contentSize.width, MAX(_text.frame.size.height, _scroll.contentSize.height));
    _hint.frame = NSMakeRect(16.0, 10.0, cw - 32.0, 18.0);
}

#endif

- (void)styleCard {
    dev_style_box(_card.layer, DEV_COLOR(0.11, 0.09, 0.10, 0.97).CGColor, DEV_COLOR(0.95, 0.26, 0.24, 1.0).CGColor, 14.0, 1.5);
    _title.font = [DEV_FONT monospacedSystemFontOfSize:12.0 weight:0.4];
    _title.textColor = DEV_COLOR(1.0, 0.42, 0.40, 1.0);
    _hint.font = [DEV_FONT systemFontOfSize:11.5 weight:0.23];
    _hint.textColor = DEV_COLOR(0.84, 0.84, 0.84, 0.9);
}

- (void)showError {
    if ([_shown isEqualToString:g_error]) return;
    _shown = g_error;
#if TARGET_OS_IPHONE
    _text.attributedText = dev_error_text();
    [self setNeedsLayout];
#else
    [_text.textStorage setAttributedString:dev_error_text()];
    self.needsLayout = YES;
#endif
}
@end

static NSArray<BKDevNativeWindow *> *dev_windows(void) {
    NSMutableArray<BKDevNativeWindow *> *out = [NSMutableArray array];
#if TARGET_OS_IPHONE
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        UIWindow *win = ws.keyWindow ?: ws.windows.firstObject;
        if (win) [out addObject:win];
    }
#else
    if (!NSApp) return out;
    for (NSWindow *win in NSApp.windows) {
        if (win.isVisible && win.contentView && (win.styleMask & NSWindowStyleMaskTitled) && ![win isKindOfClass:NSPanel.class]) [out addObject:win];
    }
#endif
    return out;
}

static BKDevView *dev_root(BKDevNativeWindow *win) {
#if TARGET_OS_IPHONE
    return win;
#else
    return win.contentView;
#endif
}

/// Puts the error on every window or takes it off. Called on each tick, so new windows and views put in front get it too.
static void dev_show_error(void) {
    BOOL want = g_error.length > 0 && !g_dismissed;
    for (BKDevNativeWindow *win in dev_windows()) {
        BKDevView *root = dev_root(win);
        BKDevErrorView *view = nil;
        for (BKDevView *v in root.subviews) if ([v isKindOfClass:BKDevErrorView.class]) view = (BKDevErrorView *)v;
        if (!want) {
            [view removeFromSuperview];
            continue;
        }
        if (!view) view = [[BKDevErrorView alloc] initWithFrame:root.bounds];
        if (root.subviews.lastObject != view) {
            view.frame = root.bounds;
            [root addSubview:view]; // also brings it to the front
        }
        [view showError];
    }
}

// --- The clock ---

static void dev_tick(void) {
    dev_prune();
    // dev.sh is gone, even if it could not say goodbye: a dev build has nothing to do without it.
    const char *loop = getenv("BK_DEV_PID");
    if (loop && atoi(loop) > 1 && kill((pid_t)atoi(loop), 0) != 0 && errno == ESRCH) _exit(0);

    static struct timespec seen;
    struct stat st;
    int fd = dev_open_file("error.txt", O_RDONLY, &st);
    if (fd < 0) st.st_mtimespec = (struct timespec){0, 0};
    if (st.st_mtimespec.tv_sec != seen.tv_sec || st.st_mtimespec.tv_nsec != seen.tv_nsec) {
        seen = st.st_mtimespec;
        NSData *data = fd >= 0 ? dev_read(fd, st.st_size) : nil;
        g_error = data ? ([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"") : @"";
        g_dismissed = NO;
    }
    if (fd >= 0) close(fd);
    dev_show_error();
}

__attribute__((constructor)) static void dev_start(void) {
    const char *dir = getenv("BK_DEV_DIR");
    if (!dir || !dir[0]) return;
    g_dir = dev_open_dir(dir);
    if (g_dir < 0) {
        fprintf(stderr, "BloodKit: cannot open BK_DEV_DIR '%s': %s\n", dir, strerror(errno));
        return;
    }
    unlinkat(g_dir, "req", 0); // it was for the app before this one
    static dispatch_source_t watch, timer;
    watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)g_dir, DISPATCH_VNODE_WRITE, dispatch_get_main_queue());
    dispatch_source_set_event_handler(watch, ^{ @autoreleasepool { dev_request(); } });
    dispatch_resume(watch);
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), 150 * NSEC_PER_MSEC, 30 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{ @autoreleasepool { dev_tick(); } });
    dispatch_resume(timer);
}
