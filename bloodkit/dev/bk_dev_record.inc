// Part of bloodkit_dev.m, for the Mac: `bk act --record` and `bk look mac --record`.
//
// The app records its own window through ScreenCaptureKit, up to 60 times a second and also behind other windows. From macOS
// 14.4 on that needs no Screen Recording permission, and there is no other process that could be left over. Where the stream
// gives nothing, pictures of the window's backing take its place, and the answer says so (`capture_mode`, `note`). If this Mac
// has a capture broker (`blood-visual`, an app with the permission), its movie is taken then, with the backing beside it: that
// tells when something moved, and whether the movie shows the window at all.
//
// Only a frame that differs from the one before it is kept. They become one PNG with the time under each, and on request a
// movie.
#import <AVFoundation/AVFoundation.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <pwd.h>
#import <sys/stat.h>

// For a host that compiles this file by itself. In an app `package.blood` names them, and Blood's own compiler takes no such asm
#if __has_extension(gnu_asm)
__asm__(".linker_option \"-framework\", \"ScreenCaptureKit\"");
__asm__(".linker_option \"-framework\", \"AVFoundation\"");
__asm__(".linker_option \"-framework\", \"CoreMedia\"");
__asm__(".linker_option \"-framework\", \"CoreVideo\"");
__asm__(".linker_option \"-framework\", \"CoreText\"");
__asm__(".linker_option \"-framework\", \"ImageIO\"");
#endif

enum { DEV_KEEP = 160, DEV_SHOW = 48 };             // frames in memory, and on the sheet
static const double DEV_QUIET = 0.35;               // seconds without a change: it is over
static const double DEV_LONGEST = 5.0;              // what never comes to rest is cut here
static const double DEV_BROKER_WAIT = 6.0;          // for the first frame of the broker: with a new window it takes 3 seconds
static NSString *const DEV_STREAM = @"sck", *const DEV_BROKER = @"broker", *const DEV_BACKING = @"window-backing";

static BOOL dev_same_pixels(CVPixelBufferRef a, CVPixelBufferRef b) {
    size_t w = CVPixelBufferGetWidth(a), h = CVPixelBufferGetHeight(a);
    if (w != CVPixelBufferGetWidth(b) || h != CVPixelBufferGetHeight(b)) return NO;
    CVPixelBufferLockBaseAddress(a, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    const uint8_t *p = CVPixelBufferGetBaseAddress(a), *q = CVPixelBufferGetBaseAddress(b);
    size_t ps = CVPixelBufferGetBytesPerRow(a), qs = CVPixelBufferGetBytesPerRow(b);
    BOOL same = p && q;
    for (size_t y = 0; same && y < h; y++) same = memcmp(p + y * ps, q + y * qs, w * 4) == 0;
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferUnlockBaseAddress(a, kCVPixelBufferLock_ReadOnly);
    return same;
}

/// Two ways to take a picture of the same window give colours that differ a little. Looks at 160 x 120 points, of which `most`
/// percent may differ more.
static BOOL dev_alike(CVPixelBufferRef a, CVPixelBufferRef b, size_t most) {
    size_t aw = CVPixelBufferGetWidth(a), ah = CVPixelBufferGetHeight(a), bw = CVPixelBufferGetWidth(b), bh = CVPixelBufferGetHeight(b);
    CVPixelBufferLockBaseAddress(a, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    const uint8_t *p = CVPixelBufferGetBaseAddress(a), *q = CVPixelBufferGetBaseAddress(b);
    size_t ps = CVPixelBufferGetBytesPerRow(a), qs = CVPixelBufferGetBytesPerRow(b), other = 0;
    for (size_t i = 0; p && q && i < 160 * 120; i++) {
        size_t x = i % 160, y = i / 160;
        const uint8_t *m = p + (y * ah / 120) * ps + (x * aw / 160) * 4, *n = q + (y * bh / 120) * qs + (x * bw / 160) * 4;
        if (abs(m[0] - n[0]) > 48 || abs(m[1] - n[1]) > 48 || abs(m[2] - n[2]) > 48) other++;
    }
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferUnlockBaseAddress(a, kCVPixelBufferLock_ReadOnly);
    return p && q && other < 160 * 120 * most / 100;
}

/// How far apart two pictures of the same window are, at 160 x 120 points.
static uint64_t dev_distance(CVPixelBufferRef a, CVPixelBufferRef b) {
    size_t aw = CVPixelBufferGetWidth(a), ah = CVPixelBufferGetHeight(a), bw = CVPixelBufferGetWidth(b), bh = CVPixelBufferGetHeight(b);
    CVPixelBufferLockBaseAddress(a, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    const uint8_t *p = CVPixelBufferGetBaseAddress(a), *q = CVPixelBufferGetBaseAddress(b);
    size_t ps = CVPixelBufferGetBytesPerRow(a), qs = CVPixelBufferGetBytesPerRow(b);
    uint64_t sum = 0;
    for (size_t i = 0; p && q && i < 160 * 120; i++) {
        size_t x = i % 160, y = i / 160;
        const uint8_t *m = p + (y * ah / 120) * ps + (x * aw / 160) * 4, *n = q + (y * bh / 120) * qs + (x * bw / 160) * 4;
        sum += (uint64_t)(abs(m[0] - n[0]) + abs(m[1] - n[1]) + abs(m[2] - n[2]));
    }
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferUnlockBaseAddress(a, kCVPixelBufferLock_ReadOnly);
    return sum;
}

/// Whether something moved between two frames of a movie: more than compression alone changes. That is a little in some 50 pixels
/// all over the picture once a second, where the movie has a whole frame. The first `sw` x `sh` pixels don't count.
static BOOL dev_moved(CVPixelBufferRef a, CVPixelBufferRef b, size_t sw, size_t sh) {
    size_t w = CVPixelBufferGetWidth(a), h = CVPixelBufferGetHeight(a), other = 0, far = 0;
    if (w != CVPixelBufferGetWidth(b) || h != CVPixelBufferGetHeight(b)) return YES;
    CVPixelBufferLockBaseAddress(a, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    const uint8_t *p = CVPixelBufferGetBaseAddress(a), *q = CVPixelBufferGetBaseAddress(b);
    size_t ps = CVPixelBufferGetBytesPerRow(a), qs = CVPixelBufferGetBytesPerRow(b);
    for (size_t y = 0; p && q && y < h; y += 2) for (size_t x = 0; x < w; x += 2) {
        if (x < sw && y < sh) continue;
        const uint8_t *m = p + y * ps + x * 4, *n = q + y * qs + x * 4;
        int by = abs(m[0] - n[0]) + abs(m[1] - n[1]) + abs(m[2] - n[2]);
        if (by > 60) other++;
        if (by > 120) far++;
    }
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferUnlockBaseAddress(a, kCVPixelBufferLock_ReadOnly);
    return far > 8 || other > 150;
}

/// What macOS may give in place of a window, and without an error: from macOS 27 on one dark grey where the permission is missing,
/// and black while the display sleeps. nil for a picture.
static NSString *dev_blank(CVPixelBufferRef px) {
    size_t w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px), grey = 0, lit = 0;
    const size_t all = 160 * 120;
    CVPixelBufferLockBaseAddress(px, kCVPixelBufferLock_ReadOnly);
    const uint8_t *p = CVPixelBufferGetBaseAddress(px);
    size_t row = CVPixelBufferGetBytesPerRow(px);
    for (size_t i = 0; p && i < all; i++) {
        const uint8_t *c = p + (i / 160 * h / 120) * row + (i % 160 * w / 160) * 4; // blue, green, red
        if (abs(c[0] - 50) <= 3 && abs(c[1] - 45) <= 3 && abs(c[2] - 45) <= 3) grey++;
        if (MAX(c[0], MAX(c[1], c[2])) > 12) lit++;
    }
    CVPixelBufferUnlockBaseAddress(px, kCVPixelBufferLock_ReadOnly);
    if (grey > all * 95 / 100) return @"nothing but the grey that macOS shows without the Screen Recording permission";
    return lit < all / 100 ? @"nothing but black, as when the display sleeps" : nil;
}

/// A picture of its own, at most `most` pixels wide.
static CGImageRef dev_small(CVPixelBufferRef px, size_t most) CF_RETURNS_RETAINED {
    size_t w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px), tw = MIN(w, most), th = MAX(1u, (h * tw + w / 2) / MAX(1u, w));
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    const CGBitmapInfo bgra = kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst;
    CVPixelBufferLockBaseAddress(px, kCVPixelBufferLock_ReadOnly);
    CGContextRef from = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(px), w, h, 8, CVPixelBufferGetBytesPerRow(px), rgb, bgra);
    CGImageRef whole = from ? CGBitmapContextCreateImage(from) : NULL;
    CGContextRef to = CGBitmapContextCreate(NULL, tw, th, 8, 0, rgb, bgra);
    CGImageRef out = NULL;
    if (whole && to) {
        CGContextSetInterpolationQuality(to, kCGInterpolationMedium);
        CGContextDrawImage(to, CGRectMake(0, 0, tw, th), whole);
        out = CGBitmapContextCreateImage(to);
    }
    CGImageRelease(whole);
    CGContextRelease(to);
    CGContextRelease(from);
    CVPixelBufferUnlockBaseAddress(px, kCVPixelBufferLock_ReadOnly);
    CGColorSpaceRelease(rgb);
    return out;
}

static void dev_release_data(void *data, const void *bytes) { (void)bytes; CFRelease((CFDataRef)data); }

typedef CGImageRef (*BKDevTake)(CGRect, CFArrayRef, uint32_t);
/// No longer in the headers, and still there.
static BKDevTake dev_take(void) { return (BKDevTake)dlsym(RTLD_DEFAULT, "CGWindowListCreateImageFromArray"); }

/// What the backing of these windows has in this place, or of all of them with CGRectNull. An app may always ask for its own.
static CVPixelBufferRef dev_backing(NSArray<NSNumber *> *ids, CGRect place) CF_RETURNS_RETAINED {
    BKDevTake take = dev_take();
    if (!take) return NULL;
    CFMutableArrayRef list = CFArrayCreateMutable(NULL, 0, NULL);
    for (NSNumber *n in ids) CFArrayAppendValue(list, (const void *)(uintptr_t)n.unsignedIntValue);
    CGImageRef img = take(place, list, 1u); // without the shadow
    CFRelease(list);
    CFDataRef data = img ? CGDataProviderCopyData(CGImageGetDataProvider(img)) : NULL;
    CVPixelBufferRef px = NULL;
    if (data && CGImageGetBitsPerPixel(img) == 32) {
        CVPixelBufferCreateWithBytes(NULL, CGImageGetWidth(img), CGImageGetHeight(img), kCVPixelFormatType_32BGRA, (void *)CFDataGetBytePtr(data),
                                     CGImageGetBytesPerRow(img), dev_release_data, (void *)data, NULL, &px);
    }
    if (!px && data) CFRelease(data);
    CGImageRelease(img);
    return px;
}

/// The tool of the capture broker, if there is one and it is this person's: its socket takes orders from nobody else. `said` is
/// BK_VISUAL_BROKER: 0 for none, or the path of a tool that takes the same words.
static NSString *dev_broker(NSString *said) {
    if ([said isEqual:@"0"]) return nil;
    if ([said hasPrefix:@"/"]) return access(said.fileSystemRepresentation, X_OK) == 0 ? said : nil;
    struct stat s;
    if (lstat("/tmp/blood-visual.sock", &s) != 0 || !S_ISSOCK(s.st_mode) || s.st_uid != getuid() || (s.st_mode & 077)) return nil;
    struct passwd *me = getpwuid(getuid()); // `bk look` gives the app another home
    NSString *tool = me ? [@(me->pw_dir) stringByAppendingPathComponent:@".local/bin/blood-visual"] : nil;
    return tool && access(tool.fileSystemRepresentation, X_OK) == 0 ? tool : nil;
}

@interface BKDevFrame : NSObject
@property (nonatomic, strong) id picture; // a CGImage
@property (nonatomic, assign) double at;  // seconds since the start
@property (nonatomic, copy) NSString *why; // what was done just before, if that wasn't the first thing
@end
@implementation BKDevFrame
@end

static BOOL dev_locked(void) {
    NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
    return [session[@"CGSSessionScreenIsLocked"] boolValue];
}

@interface BKDevRecorder : NSObject <SCStreamOutput, SCStreamDelegate>
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, copy) NSString *title, *note;
@property (nonatomic, assign) BOOL movie, waits;  // `waits` for the action that is recorded, else the first frame is the start
@property (nonatomic, assign) BOOL acts;          // there was such an action
@property (nonatomic, assign) BOOL launches;      // records the app's start
@property (nonatomic, assign) BOOL several;       // there can be more than one action
@property (nonatomic, copy) NSString *capture, *broker; // BK_RECORD_CAPTURE and BK_VISUAL_BROKER
@property (nonatomic, copy) NSString *failure;    // it can't be recorded in the way that was asked for
@property (nonatomic, copy) void (^started)(void);
@property (nonatomic, readonly) double asked;     // when
@end

static BKDevRecorder *g_recorder;
static BOOL g_launching; // to be recorded as soon as there is a window

@implementation BKDevRecorder {
    dispatch_queue_t _queue; // everything below belongs to it
    SCStream *_stream;
    dispatch_source_t _timer;
    CVPixelBufferRef _last;
    NSMutableArray<BKDevFrame *> *_kept;
    BKDevFrame *_newest;
    double _start, _changed;  // when it started, and when something changed since then; 0 for not yet
    double _firstChange;      // the first time, in seconds since the start
    BOOL _shows;              // there was a frame that isn't blank
    double _acted, _moved;    // when something was done last, and when something changed at all
    NSString *_why;
    BOOL _streams, _backing;  // the stream gave a frame; it won't, or no more, and the backing is all there is
    BOOL _suspended, _joins;  // macOS suspended the stream; the next frame is the backing's first after the stream's last
    NSUInteger _frames, _changes, _stride, _dropped, _blank;
    NSString *_reason;        // why it isn't the stream
    NSTask *_task;            // the broker's
    NSPipe *_said;
    NSString *_folder;        // for its movie
    double _called, _begun; // when it was started, and when it had a frame
    double _wide;             // the window, in points
    CVPixelBufferRef _before; // the window as it was then
    BOOL _brokered;
    AVAssetWriter *_writer;
    AVAssetWriterInput *_track;
    AVAssetWriterInputPixelBufferAdaptor *_adaptor;
    double _wrote;
    BOOL _over;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _queue = dispatch_queue_create("dev.bloodkit.record", DISPATCH_QUEUE_SERIAL);
    _kept = [NSMutableArray array];
    _stride = 1;
    _asked = CACurrentMediaTime();
    return self;
}

- (void)dealloc {
    CVPixelBufferRelease(_last);
    CVPixelBufferRelease(_before);
}

- (void)addNote:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{ self.note = self.note.length ? [NSString stringWithFormat:@"%@ %@", self.note, text] : text; });
}

// --- Where the frames come from ---

- (void)begin {
    if ([self.capture isEqual:@"window"]) return [self useBacking:@"BK_RECORD_CAPTURE=window asks for it"];
    if ([self.capture isEqual:@"broker"]) return [self withoutStream:@"BK_RECORD_CAPTURE=broker asks for it"];
    // The stream's first frame takes a tenth of a second, and by then much of a start is over
    if (self.launches) [self takeBacking];
    __weak BKDevRecorder *me = self;
    void (^found)(SCShareableContent *, NSError *) = ^(SCShareableContent *content, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ [me streamFrom:content error:error]; });
    };
    if (@available(macOS 14.4, *)) {
        [self askFor:found];
    } else if (CGPreflightScreenCaptureAccess()) {
        [SCShareableContent getShareableContentWithCompletionHandler:found];
    } else {
        return [self withoutStream:@"before macOS 14.4 ScreenCaptureKit needs the Screen Recording permission, and this app doesn't have it"];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2000 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [me checkStream:@"it gave no frame in 2 s"]; });
}

/// When several apps ask at a time, macOS 27 leaves some of them without an answer, also when they wait. The next one comes.
- (void)askFor:(void (^)(SCShareableContent *, NSError *))found API_AVAILABLE(macos(14.4)) {
    if (_over || _reason || _stream) return;
    [SCShareableContent getCurrentProcessShareableContentWithCompletionHandler:found];
    __weak BKDevRecorder *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [me askFor:found]; });
}

- (void)streamFrom:(SCShareableContent *)content error:(NSError *)error {
    if (_over || _reason || _stream) return;
    SCWindow *mine = nil;
    for (SCWindow *w in content.windows) if (w.windowID == (CGWindowID)self.window.windowNumber) mine = w;
    if (!mine) return [self withoutStream:error.localizedDescription ?: @"ScreenCaptureKit doesn't list the window"];
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:mine];
    SCStreamConfiguration *config = [SCStreamConfiguration new];
    NSSize size = self.window.frame.size;
    double scale = MIN(self.window.backingScaleFactor ?: 2.0, 3200.0 / MAX(1.0, size.width));
    config.width = (size_t)(size.width * scale) & ~(size_t)1; // a movie needs even sides
    config.height = (size_t)(size.height * scale) & ~(size_t)1;
    config.minimumFrameInterval = CMTimeMake(1, 60);
    config.pixelFormat = kCVPixelFormatType_32BGRA;
    config.colorSpaceName = kCGColorSpaceSRGB;
    config.showsCursor = NO;
    config.queueDepth = 8;
    config.ignoreShadowsSingleWindow = YES;
    if (@available(macOS 14.2, *)) config.includeChildWindows = YES; // sheets and popovers
    _stream = [[SCStream alloc] initWithFilter:filter configuration:config delegate:self];
    NSError *failed = nil;
    __weak BKDevRecorder *me = self;
    if (![_stream addStreamOutput:self type:SCStreamOutputTypeScreen sampleHandlerQueue:_queue error:&failed]) return [self withoutStream:failed.localizedDescription];
    [_stream startCaptureWithCompletionHandler:^(NSError *e) {
        if (e) dispatch_async(dispatch_get_main_queue(), ^{ [me withoutStream:e.localizedDescription]; });
    }];
}

- (void)checkStream:(NSString *)why {
    __block BOOL any = NO;
    dispatch_sync(_queue, ^{ any = self->_streams; });
    if (any) return;
    [self withoutStream:dev_locked() ? [why stringByAppendingString:@" while the screen is locked"] : why];
}

- (void)checkSuspended {
    __block BOOL still = NO;
    dispatch_sync(_queue, ^{ still = self->_suspended; });
    if (still) [self lostStream:@"macOS suspended the stream"];
}

/// It gave frames, and now it gives no more. Those stay, and the backing goes on from there. A broker would come too late.
- (void)lostStream:(NSString *)why {
    if (_over || _reason) return;
    dispatch_sync(_queue, ^{ self->_joins = YES; });
    if ([self.capture isEqual:@"sck"] || ![self takeBacking]) return [self addNote:[NSString stringWithFormat:@"ScreenCaptureKit gave no frames for a part of the recording: %@.", why]];
    _reason = why;
    _backing = YES;
    [_stream stopCaptureWithCompletionHandler:nil];
    _stream = nil;
    [self addNote:[NSString stringWithFormat:@"Recorded from the window's backing from the middle on, not with ScreenCaptureKit: %@. Frames can be missing.", why]];
}

/// ScreenCaptureKit is no use. What comes next is the broker with the backing beside it, or the backing alone.
- (void)withoutStream:(NSString *)why {
    if (_over || _reason) return;
    if ([self.capture isEqual:@"sck"]) return [self fail:[NSString stringWithFormat:@"BK_RECORD_CAPTURE=sck asks for ScreenCaptureKit alone, and it can't record: %@", why]];
    // It takes the broker a moment to begin, and by then the app's start would be over
    NSString *not = self.launches ? @"the broker can't record how an app starts" : [self startBroker];
    if (not && [self.capture isEqual:@"broker"]) return [self fail:[@"BK_RECORD_CAPTURE=broker asks for the capture broker alone, and " stringByAppendingString:not]];
    [self useBacking:why];
}

- (void)fail:(NSString *)why {
    self.failure = why;
    [self cancel];
    [self hasFrame];
}

/// The way of `bk look`: an app may always take pictures of its own windows.
- (void)useBacking:(NSString *)why {
    if (_over || _reason) return;
    _reason = why;
    _backing = YES;
    [_stream stopCaptureWithCompletionHandler:nil];
    _stream = nil;
    __block BOOL already = NO;
    dispatch_sync(_queue, ^{ already = self->_timer != nil; });
    if (!already && ![self takeBacking]) [self fail:[NSString stringWithFormat:@"ScreenCaptureKit can't record (%@), and this macOS has no other way", why]];
    else if (already) [self hasFrame];
}

/// nil if it records now, else what is in the way. It records for a length that has to be named in advance.
- (NSString *)startBroker {
    NSString *tool = dev_broker(self.broker);
    if (!tool) return @"there is none here (/tmp/blood-visual.sock and ~/.local/bin/blood-visual)";
    _folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"bk-record-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSTask *task = [NSTask new];
    NSError *error = nil;
    task.executableURL = [NSURL fileURLWithPath:tool];
    task.arguments = @[ @"record", [NSString stringWithFormat:@"window:%ld", (long)self.window.windowNumber],
                        [_folder stringByAppendingPathComponent:@"movie.mp4"], self.several ? @"10" : @"5" ];
    task.standardInput = task.standardError = NSFileHandle.fileHandleWithNullDevice;
    task.standardOutput = _said = [NSPipe pipe];
    if (![NSFileManager.defaultManager createDirectoryAtPath:_folder withIntermediateDirectories:NO attributes:@{ NSFilePosixPermissions : @0700 } error:&error]
        || ![task launchAndReturnError:&error]) return error.localizedDescription;
    _task = task;
    _called = CACurrentMediaTime();
    _wide = self.window.frame.size.width;
    return nil;
}

- (BOOL)takeBacking {
    if (!dev_take()) return NO;
    __weak BKDevRecorder *me = self;
    dispatch_queue_t queue = _queue;
    __block NSArray<NSNumber *> *ids = nil; // of the queue
    __block CGRect place = CGRectNull;
    // The window and what stands on it, in the window's place. Only the main thread may ask for that
    void (^aim)(void (^)(NSArray *, CGRect)) = ^(void (^then)(NSArray *, CGRect)) {
        NSWindow *win = me.window;
        if (!win) return;
        NSMutableArray<NSNumber *> *all = [NSMutableArray array];
        if (win.attachedSheet) [all addObject:@(win.attachedSheet.windowNumber)];
        for (NSWindow *w in win.childWindows.reverseObjectEnumerator) [all addObject:@(w.windowNumber)];
        [all addObject:@(win.windowNumber)];
        CGRect r = NSRectToCGRect(win.frame);
        r.origin.y = NSMaxY(NSScreen.screens.firstObject.frame) - NSMaxY(win.frame);
        then(all, r);
    };
    aim(^(NSArray *all, CGRect r) { ids = all; place = r; });
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 60, NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_timer, ^{ @autoreleasepool {
        double at = CACurrentMediaTime();
        CVPixelBufferRef px = dev_backing(ids, place);
        dispatch_async(dispatch_get_main_queue(), ^{ aim(^(NSArray *all, CGRect r) { dispatch_async(queue, ^{ ids = all; place = r; }); }); });
        if (px) [me take:px at:at];
        CVPixelBufferRelease(px);
    } });
    dispatch_resume(_timer);
    return YES;
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample ofType:(SCStreamOutputType)type {
    if (type != SCStreamOutputTypeScreen || stream != _stream) return;
    NSDictionary *info = ((__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false)).firstObject;
    CVPixelBufferRef px = CMSampleBufferGetImageBuffer(sample);
    SCFrameStatus status = [info[SCStreamFrameInfoStatus] integerValue];
    _suspended = status == SCFrameStatusSuspended;
    if (_suspended) {
        BOOL streams = _streams;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (streams) [self checkSuspended]; else [self checkStream:@"macOS suspended the stream"];
        });
    }
    if (status != SCFrameStatusComplete || !px) return; // nothing new was drawn
    static mach_timebase_info_data_t base;
    if (!base.denom) mach_timebase_info(&base);
    uint64_t shown = [info[SCStreamFrameInfoDisplayTime] unsignedLongLongValue];
    [self streamed:px at:shown ? (double)shown * base.numer / base.denom / 1e9 : CACurrentMediaTime()];
}

/// Whether the window looks like that, as an app that shows a black page does. Its backing knows.
- (BOOL)isReal:(CVPixelBufferRef)px {
    CVPixelBufferRef own = dev_backing(@[ @(self.window.windowNumber) ], CGRectNull);
    BOOL real = own && dev_alike(own, px, 5);
    CVPixelBufferRelease(own);
    return real;
}

/// On the queue: a frame of the stream.
- (void)streamed:(CVPixelBufferRef)px at:(double)at {
    NSString *blank = dev_blank(px);
    if (blank && ![self isReal:px]) {
        _blank++;
        if (!_streams) dispatch_async(dispatch_get_main_queue(), ^{ [self withoutStream:[@"it shows " stringByAppendingString:blank]]; });
        return;
    }
    if (!_streams && _timer) { // takes over
        dispatch_source_cancel(_timer);
        _timer = nil;
        if (_last && dev_alike(_last, px, 1)) {
            CVPixelBufferRetain(px);
            CVPixelBufferRelease(_last);
            _last = px;
        }
    }
    // With the screen locked that one is often the last, and macOS doesn't always say so
    if (!_streams && dev_locked()) dispatch_async(dispatch_get_main_queue(), ^{ [self lostStream:@"macOS suspends the stream while the screen is locked"]; });
    _streams = YES;
    [self take:px at:at];
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    (void)stream;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_over) return;
        __block BOOL any = NO;
        dispatch_sync(self->_queue, ^{ any = self->_streams; });
        if (any) [self lostStream:error.localizedDescription]; else [self withoutStream:error.localizedDescription];
    });
}

// --- What becomes of them ---

/// On the queue.
- (void)take:(CVPixelBufferRef)px at:(double)at {
    if (_over) return;
    BOOL first = !_last, early = _start > 0.0 && at < _start;
    if (_joins) { // the same window looks a little different in the other way
        _joins = NO;
        if (_last && dev_alike(_last, px, 1)) {
            CVPixelBufferRetain(px);
            CVPixelBufferRelease(_last);
            _last = px;
        }
    }
    if (!_shows && (_streams || !dev_blank(px))) _shows = YES;
    if (!early) _frames++;
    if (!first && dev_same_pixels(_last, px)) return;
    _moved = at;
    CVPixelBufferRetain(px);
    CVPixelBufferRelease(_last);
    _last = px;
    BKDevFrame *f = [BKDevFrame new];
    f.picture = CFBridgingRelease(dev_small(px, 640));
    if (first && !self.waits) _start = at;
    f.at = _start > 0.0 && !early ? at - _start : 0.0;
    _newest = f;
    if (_start <= 0.0 || early || first) { // how the window was before anything happened
        [_kept setArray:@[ f ]];
        if (first && _start > 0.0) [self write:px at:0.0];
        if (first) dispatch_async(dispatch_get_main_queue(), ^{ [self hasFrame]; });
        return;
    }
    if (!_changes++) _firstChange = f.at;
    f.why = _why;
    _why = nil;
    _changed = at;
    if (_changes % _stride == 0) [_kept addObject:f];
    if (_kept.count > DEV_KEEP) {
        // Every other one goes, so that a long recording has frames from all of it
        NSMutableIndexSet *out = [NSMutableIndexSet indexSet];
        for (NSUInteger i = 1; i < _kept.count; i += 2) [out addIndex:i];
        [_kept removeObjectsAtIndexes:out];
        _stride *= 2;
    }
    [self write:px at:f.at];
}

- (NSString *)mode { return _brokered ? DEV_BROKER : _streams && !_backing ? DEV_STREAM : DEV_BACKING; }

/// The broker says nothing when it begins. But its movie is empty until then.
- (BOOL)brokerBegins {
    if (!_task || _begun > 0.0 || self.failure) return YES;
    struct stat s;
    if (stat([_folder stringByAppendingPathComponent:@"movie.mp4"].fileSystemRepresentation, &s) == 0 && s.st_size > 0) {
        _begun = CACurrentMediaTime();
        return YES;
    }
    // One that ended says why at the end
    return !_task.isRunning || CACurrentMediaTime() - _called > DEV_BROKER_WAIT;
}

- (void)hasFrame {
    if (![self brokerBegins]) return dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self hasFrame]; });
    void (^started)(void) = self.started;
    self.started = nil;
    if (started) started();
}

/// An action begins now. What was recorded before the first is only how it looked.
- (void)mark:(NSString *)what {
    BOOL first = self.waits;
    self.waits = NO;
    self.acts = YES;
    dispatch_sync(_queue, ^{
        self->_acted = CACurrentMediaTime();
        if (!first) {
            self->_why = what;
            return;
        }
        self->_start = self->_acted;
        self->_frames = 1;
        self->_changes = 0;
        self->_changed = 0.0;
        self->_newest.at = 0.0;
        if (self->_newest) [self->_kept setArray:@[ self->_newest ]];
        self->_before = CVPixelBufferRetain(self->_last);
        if (self->_last) [self write:self->_last at:0.0];
    });
}

- (void)write:(CVPixelBufferRef)px at:(double)at {
    if (!self.movie) return;
    if (!_writer) {
        NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"bk-record-%@.mp4", NSUUID.UUID.UUIDString]]];
        _writer = [AVAssetWriter assetWriterWithURL:file fileType:AVFileTypeMPEG4 error:NULL];
        _track = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{
            AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @(CVPixelBufferGetWidth(px) & ~(size_t)1), AVVideoHeightKey : @(CVPixelBufferGetHeight(px) & ~(size_t)1) }];
        _track.expectsMediaDataInRealTime = YES;
        _adaptor = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:_track sourcePixelBufferAttributes:nil];
        if (![_writer canAddInput:_track]) return;
        [_writer addInput:_track];
        [_writer startWriting];
        [_writer startSessionAtSourceTime:kCMTimeZero];
        _wrote = -1.0;
    }
    if (_writer.status != AVAssetWriterStatusWriting || at <= _wrote) return;
    for (int i = 0; i < (_brokered ? 1000 : 10) && !_track.readyForMoreMediaData; i++) usleep(1000);
    if (_track.readyForMoreMediaData && [_adaptor appendPixelBuffer:px withPresentationTime:CMTimeMakeWithSeconds(at, 60000)]) _wrote = at; else _dropped++;
}

/// Nothing moved for a while, neither since the last action.
- (BOOL)isCalm {
    __block BOOL calm = NO;
    dispatch_sync(_queue, ^{ calm = self->_last && CACurrentMediaTime() - MAX(MAX(self->_start, self->_acted), self->_moved) >= DEV_QUIET; });
    return calm;
}

/// For how long the last action, or before there was one the recording, has gone on.
- (double)went {
    __block double since = 0.0;
    dispatch_sync(_queue, ^{ since = MAX(self->_asked, MAX(self->_start, self->_acted)); });
    return CACurrentMediaTime() - since;
}

/// Whether it can end: `least` seconds are over, or without them everything came to rest.
- (BOOL)isDoneAfter:(double)least {
    if (self.failure) return YES;
    __block double start = 0.0;
    dispatch_sync(_queue, ^{ start = self->_start; });
    if (least > 0.0) return CACurrentMediaTime() - (start > 0.0 ? start : _asked) >= least;
    if (self.isCalm) return YES;
    if (self.went < DEV_LONGEST) return NO;
    [self addNote:[NSString stringWithFormat:@"It was still moving after %.0f s.", DEV_LONGEST]];
    return YES;
}

- (void)stopTaking {
    _over = YES;
    [_stream stopCaptureWithCompletionHandler:nil];
    if (_timer) dispatch_source_cancel(_timer);
    _stream = nil;
    _timer = nil;
}

- (void)cancel {
    dispatch_sync(_queue, ^{ [self stopTaking]; });
    [self dropMovie];
    [self dropBroker];
}

- (void)dropMovie {
    [_writer cancelWriting];
    if (_writer) [NSFileManager.defaultManager removeItemAtURL:_writer.outputURL error:NULL];
    _writer = nil;
}

/// Without its folder the broker can't leave a movie behind either.
- (void)dropBroker {
    if (_task.isRunning) [_task terminate];
    if (_folder) [NSFileManager.defaultManager removeItemAtPath:_folder error:NULL];
    _task = nil;
}

/// On the queue, at the end: puts the frames of the broker's movie in place of those of the backing. nil if that went well, else
/// what is wrong with them, and then all stays as it was.
- (NSString *)takeBroker:(double)lasted {
    double most = CACurrentMediaTime() + 15.0;
    while (_task.isRunning && CACurrentMediaTime() < most) usleep(10000);
    if (_task.isRunning) return @"it didn't end";
    NSDictionary *said = [NSJSONSerialization JSONObjectWithData:[_said.fileHandleForReading readDataToEndOfFile] options:0 error:NULL];
    if (![said isKindOfClass:NSDictionary.class] || ![said[@"ok"] isEqual:@YES]) {
        id error = [said isKindOfClass:NSDictionary.class] ? said[@"error"] : nil;
        return [error isKindOfClass:NSString.class] ? error : @"it gave no answer";
    }
    if (_begun <= 0.0) return @"it began too late";
    AVURLAsset *asset = [AVURLAsset assetWithURL:[NSURL fileURLWithPath:[_folder stringByAppendingPathComponent:@"movie.mp4"]]];
    __block AVAssetTrack *track = nil;
    dispatch_semaphore_t loaded = dispatch_semaphore_create(0);
    [asset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
        (void)error;
        track = tracks.firstObject;
        dispatch_semaphore_signal(loaded);
    }];
    dispatch_semaphore_wait(loaded, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    AVAssetReader *reader = track ? [AVAssetReader assetReaderWithAsset:asset error:NULL] : nil;
    AVAssetReaderTrackOutput *output = track ? [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:@{ (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA) }] : nil;
    if (!reader || ![reader canAddOutput:output]) return @"its movie can't be read";
    [reader addOutput:output];
    if (![reader startReading]) return @"its movie can't be read";

    // The window stands at the top left of the movie, as large as it fits
    CVPixelBufferRef before = _before ?: _last;
    if (!before) return @"there is nothing to compare its movie with";
    double w = (double)CVPixelBufferGetWidth(before), h = (double)CVPixelBufferGetHeight(before), shift = 0.0, at = 0.0;
    NSMutableArray<BKDevFrame *> *kept = [NSMutableArray array];
    NSMutableArray<NSNumber *> *times = [NSMutableArray array];
    NSUInteger frames = 0, changes = 0;
    CVPixelBufferRef last = NULL;
    NSString *wrong = nil;
    AVAssetWriter *writer = _writer;
    AVAssetWriterInput *into = _track;
    AVAssetWriterInputPixelBufferAdaptor *adaptor = _adaptor;
    NSUInteger dropped = _dropped;
    _writer = nil;
    _brokered = YES;
    CMSampleBufferRef sample = NULL;
    while (!wrong && (sample = [output copyNextSampleBuffer])) { @autoreleasepool {
        CVPixelBufferRef whole = CMSampleBufferGetImageBuffer(sample), px = NULL;
        at = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample));
        if (whole) {
            double k = MIN((double)CVPixelBufferGetWidth(whole) / w, (double)CVPixelBufferGetHeight(whole) / h);
            size_t cw = (size_t)(w * k) & ~(size_t)1, ch = (size_t)(h * k) & ~(size_t)1, row = CVPixelBufferGetBytesPerRow(whole);
            CVPixelBufferLockBaseAddress(whole, kCVPixelBufferLock_ReadOnly);
            CFDataRef data = CFDataCreate(NULL, CVPixelBufferGetBaseAddress(whole), (CFIndex)(row * ch));
            CVPixelBufferUnlockBaseAddress(whole, kCVPixelBufferLock_ReadOnly);
            CVPixelBufferCreateWithBytes(NULL, cw, ch, kCVPixelFormatType_32BGRA, (void *)CFDataGetBytePtr(data), row, dev_release_data, (void *)data, NULL, &px);
            if (!px) CFRelease(data);
        }
        CFRelease(sample);
        if (!px) continue;
        [times addObject:@(at)];
        if (!last && !dev_alike(before, px, 15)) wrong = [@"it shows " stringByAppendingString:dev_blank(px) ?: @"something else than the window"];
        else if (!last && dev_distance(px, _last) < dev_distance(px, before)) wrong = @"it begins when all is over";
        // macOS has a sign that a window is recorded in the place of its three buttons, and shows it some time after the first frame
        double points = (double)CVPixelBufferGetWidth(px) / MAX(1.0, _wide);
        if (!wrong && (!last || dev_moved(last, px, (size_t)(100.0 * points), (size_t)(44.0 * points)))) {
            BKDevFrame *f = [BKDevFrame new];
            f.picture = CFBridgingRelease(dev_small(px, 640));
            // Nobody says when a movie began. But the first thing that moves in it is the first that moved in the backing
            if (last && !changes) shift = _firstChange - at;
            f.at = last ? MAX(0.0, at + shift) : 0.0;
            if (f.at > lasted) { // it goes on after the recording
                CVPixelBufferRelease(px);
                break;
            }
            if (last) changes++;
            [self write:px at:f.at];
            [kept addObject:f];
            CVPixelBufferRelease(last);
            last = CVPixelBufferRetain(px);
        }
        CVPixelBufferRelease(px);
    } }
    [reader cancelReading];
    double began = _start + shift; // the time of its first frame
    if (!changes) shift = _begun - _start;
    for (NSNumber *t in times) if (t.doubleValue + shift >= 0.0 && t.doubleValue + shift <= lasted) frames++;
    if (!times.count) wrong = @"its movie is empty";
    if (!wrong && !changes != !_changes) wrong = changes ? @"it shows changes that the window didn't have" : @"it shows none of what changed";
    if (!wrong && changes && (began < _called - 0.1 || began > _begun + 0.1)) wrong = @"what moves in it doesn't fit what the window did";
    if (!wrong && changes && at + shift < _changed - _start - 0.1) wrong = @"it ended before the window was at rest";
    if (!wrong && last) [self write:last at:lasted];
    CVPixelBufferRelease(last);
    if (wrong) {
        [self dropMovie];
        _writer = writer;
        _track = into;
        _adaptor = adaptor;
        _dropped = dropped;
        _brokered = NO;
        return wrong;
    }
    [writer cancelWriting];
    if (writer) [NSFileManager.defaultManager removeItemAtURL:writer.outputURL error:NULL];
    [_kept setArray:kept];
    _newest = kept.lastObject;
    _frames = frames;
    _changes = changes;
    _changed = changes ? _start + _newest.at : 0.0;
    return nil;
}

/// Writes record.png, and record.mp4 if there is to be one, into the folder. `done` hears of it on the main thread.
- (void)finish:(void (^)(NSDictionary *summary, NSString *error))done {
    dispatch_async(_queue, ^{
        double end = CACurrentMediaTime();
        if (self->_last && self->_start > 0.0) [self write:self->_last at:end - self->_start]; // the last picture stays until the end
        [self stopTaking];
        double lasted = self->_start > 0.0 ? end - self->_start : 0.0;
        NSString *wrong = self->_task && !self.failure ? [self takeBroker:lasted] : nil;
        if (wrong && [self.capture isEqual:@"broker"]) self.failure = [@"the action was carried out, but the capture broker didn't record it: " stringByAppendingString:wrong];
        [self dropBroker];
        if (self->_newest && self->_kept.lastObject != self->_newest) [self->_kept addObject:self->_newest];
        NSMutableArray<BKDevFrame *> *shown = [NSMutableArray array];
        NSUInteger n = self->_kept.count, most = MIN(n, (NSUInteger)DEV_SHOW);
        for (NSUInteger i = 0; i < most; i++) [shown addObject:self->_kept[most < 2 ? 0 : (i * (n - 1) + (most - 1) / 2) / (most - 1)]];
        if (self->_brokered) {
            [self addNote:[NSString stringWithFormat:@"Recorded by the capture broker, not by the app itself: %@. It takes fewer frames, and a time is right to about one of them.", self->_reason]];
        } else if (self->_reason && !self->_streams) {
            [self addNote:[NSString stringWithFormat:@"Recorded from the window's backing, not with ScreenCaptureKit: %@. Frames can be missing.", self->_reason]];
            if (wrong) [self addNote:[NSString stringWithFormat:@"The capture broker was no help: %@.", wrong]];
        }
        if (self->_blank && !self->_reason) [self addNote:[NSString stringWithFormat:@"%lu frames were left out: they showed nothing but one colour, and the window didn't.", (unsigned long)self->_blank]];
        if (!self->_streams && !self->_backing) [self addNote:@"It was over before ScreenCaptureKit gave a frame, so it is recorded from the window's backing."];
        NSData *png = shown.count ? [self sheetOf:shown lasted:lasted] : nil;
        void (^answer)(NSString *) = ^(NSString *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!error && !self->_changes) [self addNote:@"Nothing in the window changed."];
                if (self->_dropped) [self addNote:[NSString stringWithFormat:@"The movie lacks %lu frames.", (unsigned long)self->_dropped]];
                dispatch_async(dispatch_get_main_queue(), ^{ // after the notes
                    if (error) {
                        [self dropMovie];
                        return done(nil, error);
                    }
                    NSMutableDictionary *out = [@{ @"frames_captured" : @(self->_frames), @"frames_changed" : @(self->_changes), @"frames_shown" : @(shown.count),
                        @"duration_ms" : @(llround(lasted * 1000.0)), @"last_change_ms" : @(llround((self->_changed > 0.0 ? self->_changed - self->_start : 0.0) * 1000.0)),
                        @"capture_mode" : self.mode } mutableCopy];
                    if (self.note) out[@"note"] = self.note;
                    done(out, nil);
                });
            });
        };
        if (self.failure) return answer(self.failure);
        if (!png) return answer(@"no picture of the window could be taken");
        if (!self->_shows) return answer(@"every frame shows nothing but one colour, as when the display sleeps, so there is no picture of it");
        if (!dev_replace("record.png", png.bytes, png.length)) return answer(@"the recording can't be written");
        if (!self->_writer) return answer(self.movie ? @"the movie can't be written" : nil);
        AVAssetWriter *writer = self->_writer;
        if (writer.status == AVAssetWriterStatusWriting) {
            [writer endSessionAtSourceTime:CMTimeMakeWithSeconds(lasted, 60000)];
            [self->_track markAsFinished];
        }
        [writer finishWritingWithCompletionHandler:^{
            NSData *movie = writer.status == AVAssetWriterStatusCompleted ? [NSData dataWithContentsOfURL:writer.outputURL] : nil;
            [NSFileManager.defaultManager removeItemAtURL:writer.outputURL error:NULL];
            if (!movie.length) return answer([NSString stringWithFormat:@"the movie can't be written: %@", writer.error.localizedDescription ?: @"it is empty"]);
            answer(dev_replace("record.mp4", movie.bytes, movie.length) ? nil : @"the movie can't be written");
        }];
    });
}

static void dev_words(CGContextRef c, NSString *text, CGFloat size, BOOL bold, CGFloat grey, CGFloat x, CGFloat y, CGFloat most) {
    CTFontRef font = CTFontCreateUIFontForLanguage(bold ? kCTFontUIFontEmphasizedSystem : kCTFontUIFontSystem, size, NULL);
    CGColorRef ink = CGColorCreateSRGB(grey, grey, grey, 1.0);
    NSDictionary *look = @{ (id)kCTFontAttributeName : (__bridge id)font, (id)kCTForegroundColorAttributeName : (__bridge id)ink };
    CTLineRef whole = CTLineCreateWithAttributedString((CFAttributedStringRef)[[NSAttributedString alloc] initWithString:text attributes:look]);
    CTLineRef dots = CTLineCreateWithAttributedString((CFAttributedStringRef)[[NSAttributedString alloc] initWithString:@"…" attributes:look]);
    CTLineRef line = CTLineCreateTruncatedLine(whole, most, kCTLineTruncationEnd, dots);
    CGContextSetTextPosition(c, x, y);
    if (line) {
        CTLineDraw(line, c);
        CFRelease(line);
    }
    CFRelease(dots);
    CFRelease(whole);
    CGColorRelease(ink);
    CFRelease(font);
}

/// The frames in their order, from the left and down, with the milliseconds since the start under each.
- (NSData *)sheetOf:(NSArray<BKDevFrame *> *)frames lasted:(double)lasted {
    CGFloat pw = 0.0, ph = 0.0;
    for (BKDevFrame *f in frames) {
        pw = MAX(pw, (CGFloat)CGImageGetWidth((__bridge CGImageRef)f.picture));
        ph = MAX(ph, (CGFloat)CGImageGetHeight((__bridge CGImageRef)f.picture));
    }
    if (pw < 1.0 || ph < 1.0) return nil;
    // About as wide as it is high, and no wider than 2000 pixels: that is as much as is seen of it at once
    const CGFloat gap = 20.0, foot = 30.0, head = 64.0, widest = 2000.0;
    NSUInteger n = frames.count, columns = 1;
    while (columns < n && (CGFloat)columns * pw * 0.8 < ceil((CGFloat)n / (CGFloat)columns) * (ph + foot)) columns++;
    CGFloat k = MIN(1.0, (widest - gap) / (CGFloat)columns / (pw + gap));
    CGFloat w = floor(pw * k), h = floor(ph * k), row = h + foot + gap;
    NSUInteger rows = (n + columns - 1) / columns;
    CGFloat all = MAX(560.0, gap + (CGFloat)columns * (w + gap)), high = head + (CGFloat)rows * row + 4.0;
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, (size_t)all, (size_t)high, 8, 0, rgb, kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst);
    CGColorSpaceRelease(rgb);
    if (!c) return nil;
    CGContextSetRGBFillColor(c, 0.93, 0.93, 0.94, 1.0);
    CGContextFillRect(c, CGRectMake(0, 0, all, high));
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    dev_words(c, self.title ?: @"", 19.0, YES, 0.10, gap, high - 28.0, all - 2.0 * gap);
    NSString *many = n > _changes ? [NSString stringWithFormat:@"%lu changed", (unsigned long)_changes] : [NSString stringWithFormat:@"%lu of %lu changed", (unsigned long)(n - 1), (unsigned long)_changes];
    dev_words(c, [NSString stringWithFormat:@"%@ of %lu frames in %lld ms · %@", many, (unsigned long)_frames, llround(lasted * 1000.0), self.mode],
              14.0, NO, 0.38, gap, high - 50.0, all - 2.0 * gap);
    [frames enumerateObjectsUsingBlock:^(BKDevFrame *f, NSUInteger i, BOOL *stop) {
        (void)stop;
        CGImageRef img = (__bridge CGImageRef)f.picture;
        CGFloat iw = floor((CGFloat)CGImageGetWidth(img) * k), ih = floor((CGFloat)CGImageGetHeight(img) * k);
        CGFloat x = gap + (CGFloat)(i % columns) * (w + gap), top = high - head - (CGFloat)(i / columns) * row;
        CGRect r = CGRectMake(x, top - ih, iw, ih);
        CGContextDrawImage(c, r, img);
        CGContextSetRGBStrokeColor(c, 0.0, 0.0, 0.0, 0.18);
        CGContextStrokeRectWithWidth(c, CGRectInset(r, 0.5, 0.5), 1.0);
        NSString *when = [NSString stringWithFormat:@"+%lld ms", llround(f.at * 1000.0)];
        NSString *why = i == 0 && self.acts ? @"before" : f.why;
        dev_words(c, why ? [NSString stringWithFormat:@"%@  %@", when, why] : when, 16.0, YES, 0.16, x, top - h - 20.0, w);
    }];
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    NSMutableData *png = [NSMutableData data];
    CGImageDestinationRef to = CGImageDestinationCreateWithData((CFMutableDataRef)png, CFSTR("public.png"), 1, NULL);
    CGImageDestinationAddImage(to, img, NULL);
    BOOL ok = CGImageDestinationFinalize(to);
    CFRelease(to);
    CGImageRelease(img);
    return ok ? png : nil;
}
@end

/// `bk act` is about to do something.
static void dev_record_mark(NSString *what) { [g_recorder mark:what]; }

static void dev_record_cancel(void) {
    [g_recorder cancel];
    g_recorder = nil;
}

/// What `bk act` was started with counts before what the app was started with.
static NSString *dev_setting(const char *name, NSString *given) {
    if (given.length) return given;
    const char *own = getenv(name);
    return own ? @(own) : @"";
}

static BKDevRecorder *dev_record_new(NSWindow *win, NSString *title, BOOL movie, NSString *capture, NSString *broker) {
    dev_record_cancel();
    BKDevRecorder *r = [BKDevRecorder new];
    r.window = win;
    r.title = title.length ? [NSString stringWithFormat:@"%@ · %@", win.title, title] : win.title;
    r.movie = movie;
    r.capture = dev_setting("BK_RECORD_CAPTURE", capture);
    r.broker = dev_setting("BK_VISUAL_BROKER", broker);
    return g_recorder = r;
}

/// Asks every 20 ms. `then` hears whether it is still this recording.
static void dev_record_when(BOOL (^ready)(BKDevRecorder *r), void (^then)(BOOL same)) {
    BKDevRecorder *r = g_recorder;
    [NSTimer scheduledTimerWithTimeInterval:0.02 repeats:YES block:^(NSTimer *t) {
        if (g_recorder == r && !ready(r)) return;
        [t invalidate];
        then(g_recorder == r);
    }];
}

/// {"op":"record","do":"start"|"settle"|"stop"|"cancel"}.
/// `start` answers with the first frame, or with "settle" once the window is at rest. `settle` answers when what was done has
/// come to rest. `stop` waits for that too, or until "secs" are over, and answers with the summary once the files are there.
static void dev_record_request(NSString *rid, NSDictionary *req, NSWindow *win) {
    NSString *what = dev_text(req, @"do");
    if ([what isEqual:@"cancel"]) {
        dev_record_cancel();
        return dev_answer(rid, nil, nil);
    }
    BOOL (^rests)(BKDevRecorder *) = ^(BKDevRecorder *now) { return (BOOL)(now.isCalm || now.went > DEV_LONGEST); };
    if ([what isEqual:@"start"]) {
        if (!win) return dev_answer(rid, @"the app has no window to record", nil);
        BKDevRecorder *r = dev_record_new(win, dev_text(req, @"title"), [req[@"mp4"] isEqual:@YES], dev_text(req, @"capture"), dev_text(req, @"broker"));
        BOOL settles = [req[@"settle"] isEqual:@YES];
        r.waits = YES;
        r.several = settles;
        r.started = ^{
            if (g_recorder.failure) {
                NSString *why = g_recorder.failure;
                g_recorder = nil;
                return dev_answer(rid, why, nil);
            }
            if (!settles) return dev_answer(rid, nil, nil);
            dev_record_when(rests, ^(BOOL same) { (void)same; dev_answer(rid, nil, nil); });
        };
        [r begin];
        // Whoever asked may be gone, and then nobody ends it
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (g_recorder == r) dev_record_cancel(); });
        return;
    }
    if (g_launching) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ dev_record_request(rid, req, win); });
        return;
    }
    BKDevRecorder *r = g_recorder;
    if (!r) return dev_answer(rid, @"nothing is being recorded", nil);
    if ([what isEqual:@"settle"]) {
        return dev_record_when(rests, ^(BOOL same) { (void)same; dev_answer(rid, nil, nil); });
    }
    double least = [req[@"secs"] isKindOfClass:NSNumber.class] ? [req[@"secs"] doubleValue] : 0.0;
    if (dev_text(req, @"title").length) r.title = dev_text(req, @"title");
    dev_record_when(^(BKDevRecorder *now) { return [now isDoneAfter:least]; }, ^(BOOL same) {
        if (!same) return dev_answer(rid, @"another recording took its place", nil);
        g_recorder = nil;
        [r finish:^(NSDictionary *summary, NSString *error) {
            dev_answer(rid, error, summary ? [NSJSONSerialization dataWithJSONObject:summary options:0 error:NULL] : nil);
        }];
    });
}

/// BK_DEV_RECORD=1 (or mp4) records from the first moment that there is a window: `bk look mac --record`.
static void dev_record_launch(void) {
    const char *how = getenv("BK_DEV_RECORD");
    if (!how || !how[0]) return;
    BOOL movie = !strcmp(how, "mp4");
    double began = CACurrentMediaTime();
    g_launching = YES;
    [NSTimer scheduledTimerWithTimeInterval:0.004 repeats:YES block:^(NSTimer *t) {
        NSWindow *win = nil;
        for (NSWindow *w in NSApp.windows) if (w.isVisible && [w isKindOfClass:NSClassFromString(@"BKWindow")]) { win = w; break; }
        if (!win && CACurrentMediaTime() - began < 20.0) return;
        [t invalidate];
        g_launching = NO;
        if (!win) return;
        BKDevRecorder *r = dev_record_new(win, @"", movie, nil, nil);
        r.launches = YES;
        [r begin];
    }];
}
