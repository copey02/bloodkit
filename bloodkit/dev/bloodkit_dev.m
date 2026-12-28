// The native half of the dev loop, for the Mac and the iPhone simulator. scripts/dev.sh compiles it in the place
// of the empty mac/bloodkit_dev.m, in its own copy of the code. It wakes up only when dev.sh started the app.
//
// Everything goes through one folder, BK_DEV_DIR:
//   state.json   what the app keeps over a reload (see dev_hooks.blood.in)
//   ready        written once the first whole frame is on screen
//   error.txt    a failed build; while it is there every window shows it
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
#import "bloodkit_abi.h"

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

void bk_dev_log(const uint8_t *line, size_t len) {
    fprintf(stderr, "%.*s\n", (int)len, (const char *)line);
}

// --- The build error on top of the windows ---

#if TARGET_OS_IPHONE
typedef UIView BKDevView;
typedef UIWindow BKDevWindow;
#define DEV_COLOR(r, g, b, a) [UIColor colorWithRed:(r) green:(g) blue:(b) alpha:(a)]
#define DEV_FONT UIFont
#else
typedef NSView BKDevView;
typedef NSWindow BKDevWindow;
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

static NSArray<BKDevWindow *> *dev_windows(void) {
    NSMutableArray<BKDevWindow *> *out = [NSMutableArray array];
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

static BKDevView *dev_root(BKDevWindow *win) {
#if TARGET_OS_IPHONE
    return win;
#else
    return win.contentView;
#endif
}

/// Puts the error on every window or takes it off. Called on each tick, so new windows and views put in front get it too.
static void dev_show_error(void) {
    BOOL want = g_error.length > 0 && !g_dismissed;
    for (BKDevWindow *win in dev_windows()) {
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
    static dispatch_source_t timer;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), 150 * NSEC_PER_MSEC, 30 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{ @autoreleasepool { dev_tick(); } });
    dispatch_resume(timer);
}
