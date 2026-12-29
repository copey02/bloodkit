
// ----------------------------------------------------------------------------
// Pictures whose file comes or changes later
// The kernel tells of a change, so nothing is looked at while nothing changes. A file that is there is watched itself: that
// covers one written over, replaced or removed. For one that is missing the folder it belongs in is watched, or the nearest
// one above it that exists, once for all pictures missing there. A change is told when the file has been left alone for a
// tenth of a second, so a picture isn't read while it is being written.
// ----------------------------------------------------------------------------

typedef struct { uint64_t ino, size; int64_t s, ns; } BkFileMark; // all zero: no file

static BkFileMark bk_file_mark(NSString *path) {
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0 || S_ISDIR(st.st_mode)) return (BkFileMark){0};
    return (BkFileMark){ (uint64_t)st.st_ino, (uint64_t)st.st_size, st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec };
}
static BOOL bk_file_mark_eq(BkFileMark a, BkFileMark b) { return a.ino == b.ino && a.size == b.size && a.s == b.s && a.ns == b.ns; }

@interface BKPictureWatch : NSObject {
@public
    NSString *path;
    NSMutableSet<NSNumber *> *windows; // under g_bk_pic_lock; everything below only on the watch queue
    dispatch_source_t file;
    NSString *folder;                  // the folder watched for it instead
    BkFileMark mark, lastMark;         // when it was last loaded, and at the last look
    BOOL armed, looking, gone;
}
@end
@implementation BKPictureWatch
@end

@interface BKFolderWatch : NSObject {
@public
    dispatch_source_t source;
    NSMutableSet<BKPictureWatch *> *pictures;
}
@end
@implementation BKFolderWatch
@end

static os_unfair_lock g_bk_pic_lock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, BKPictureWatch *> *g_bk_pics = nil;
static NSMutableDictionary<NSString *, BKFolderWatch *> *g_bk_folders = nil; // watch queue only, like the next
static NSMutableOrderedSet<BKPictureWatch *> *g_bk_pic_files = nil;          // those with a file open, the oldest first

static NSMutableOrderedSet<BKPictureWatch *> *g_bk_deferred = nil;
static NSUInteger g_bk_watch_fds; // includes cancelled sources until their cancel handlers close them

static dispatch_queue_t bk_picture_queue(void) {
    static dispatch_queue_t q = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = dispatch_queue_create("com.bloodkit.pictures", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        g_bk_folders = [NSMutableDictionary dictionary];
        g_bk_pic_files = [NSMutableOrderedSet orderedSet];
        g_bk_deferred = [NSMutableOrderedSet orderedSet];
    });
    return q;
}

/// Files and folders together may use a quarter of the process limit, up to 256.
static NSUInteger bk_picture_file_max(void) {
    static NSUInteger n = NSNotFound;
    if (n == NSNotFound) {
        struct rlimit r;
        n = getrlimit(RLIMIT_NOFILE, &r) == 0 && r.rlim_cur < 1024 ? (NSUInteger)r.rlim_cur / 4u : 256u;
    }
    return n;
}

static void bk_picture_drain(void);

static dispatch_source_t bk_watch_open(const char *path, uintptr_t what, dispatch_block_t onChange) {
    if (g_bk_watch_fds >= bk_picture_file_max()) { errno = EMFILE; return nil; }
    int fd = open(path, O_EVTONLY | O_CLOEXEC); // for events only: a disk with this open can still be ejected
    if (fd < 0) return nil;
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)fd, what, bk_picture_queue());
    if (!src) { close(fd); errno = ENOMEM; return nil; }
    ++g_bk_watch_fds;
    dispatch_source_set_cancel_handler(src, ^{
        close(fd);
        --g_bk_watch_fds;
        bk_picture_drain();
    });
    dispatch_source_set_event_handler(src, onChange);
    dispatch_resume(src);
    return src;
}

static void bk_picture_look(BKPictureWatch *w);

static void bk_picture_disarm(BKPictureWatch *w) {
    [g_bk_deferred removeObject:w];
    if (w->file) {
        dispatch_source_cancel(w->file);
        w->file = nil;
        [g_bk_pic_files removeObject:w];
    }
    if (w->folder) {
        BKFolderWatch *f = g_bk_folders[w->folder];
        [f->pictures removeObject:w];
        if (f && f->pictures.count == 0) {
            dispatch_source_cancel(f->source);
            [g_bk_folders removeObjectForKey:w->folder];
        }
        w->folder = nil;
    }
    w->armed = NO;
}

/// The folder a missing file belongs in, or the nearest one above it that exists.
static NSString *bk_nearest_folder(NSString *path) {
    NSString *dir = path.stringByDeletingLastPathComponent;
    while (dir.length > 1 && access(dir.fileSystemRepresentation, F_OK) != 0 && errno == ENOENT) dir = dir.stringByDeletingLastPathComponent;
    return dir;
}

static void bk_picture_join_folder(BKPictureWatch *w, NSString *dir, BKFolderWatch *f) {
    [f->pictures addObject:w];
    w->folder = dir;
    w->armed = YES;
}

// At most one demotion at a time. Once the close pays for the folder,
// the drain can join every sibling and decide whether another close helps.
static void bk_picture_make_room(NSSet<NSString *> *waiting) {
    if (!waiting.count || !g_bk_pic_files.count || g_bk_watch_fds < bk_picture_file_max()) return;
    if (g_bk_pic_files.count + g_bk_folders.count < g_bk_watch_fds) return; // Close already pending.
    NSMutableDictionary<NSString *, BKPictureWatch *> *first = [NSMutableDictionary dictionary];
    BKPictureWatch *a = nil, *b = nil;
    for (BKPictureWatch *old in g_bk_pic_files) {
        NSString *dir = old->path.stringByDeletingLastPathComponent;
        BKFolderWatch *folder = g_bk_folders[dir];
        if (folder) {
            bk_picture_disarm(old);
            bk_picture_join_folder(old, dir, folder);
            bk_picture_look(old); // A write may have raced cancellation of the file source.
            return;
        }
        if (!a && ([waiting containsObject:dir] || first[dir])) {
            a = old;
            b = first[dir];
        }
        first[dir] = old;
    }
    if (!a) return;
    // Restore the displaced watches first. Leave the waiting paths in FIFO order.
    bk_picture_disarm(a);
    [g_bk_deferred insertObject:a atIndex:0];
    if (b) {
        bk_picture_disarm(b);
        [g_bk_deferred insertObject:b atIndex:1];
    }
}

static void bk_picture_watch_folder(BKPictureWatch *w) {
    BOOL full = g_bk_watch_fds >= bk_picture_file_max();
    NSString *parent = full ? bk_nearest_folder(w->path) : w->path.stringByDeletingLastPathComponent;
    for (NSString *dir = parent; dir.length > 0; dir = dir.stringByDeletingLastPathComponent) {
        BKFolderWatch *f = g_bk_folders[dir];
        if (!f) {
            if (full) {
                [g_bk_deferred addObject:w];
                bk_picture_make_room([NSSet setWithObject:dir]);
                return;
            }
            f = [[BKFolderWatch alloc] init];
            f->pictures = [NSMutableSet set];
            __weak BKFolderWatch *weak = f;
            f->source = bk_watch_open(dir.fileSystemRepresentation, DISPATCH_VNODE_WRITE | DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE, ^{
                BKFolderWatch *me = weak;
                if (!me) return;
                NSArray<BKPictureWatch *> *all = me->pictures.allObjects;
                if (dispatch_source_get_data(me->source) & (DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE)) {
                    // The folder itself went away. One that comes in its place is another one.
                    dispatch_source_cancel(me->source);
                    if (g_bk_folders[dir] == me) [g_bk_folders removeObjectForKey:dir];
                    for (BKPictureWatch *p in all) { p->folder = nil; p->armed = NO; }
                }
                for (BKPictureWatch *p in all) bk_picture_look(p);
            });
            if (!f->source) {
                if (errno == EMFILE || errno == ENFILE) { [g_bk_deferred addObject:w]; return; }
                if (errno != ENOENT || [dir isEqualToString:@"/"]) return;
                continue;
            }
            g_bk_folders[dir] = f;
        }
        bk_picture_join_folder(w, dir, f);
        return;
    }
}

/// Watches the file, or the folder it is missing from, and notes what is there now. Not on the main thread: a disk may sleep.
static void bk_picture_arm(BKPictureWatch *w) {
    bk_picture_disarm(w);
    if (w->gone) return;
    for (int tries = 0; tries < 4; tries++) {
        __weak BKPictureWatch *weak = w;
        w->file = bk_watch_open(w->path.fileSystemRepresentation,
                                DISPATCH_VNODE_WRITE | DISPATCH_VNODE_EXTEND | DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE, ^{
            BKPictureWatch *me = weak;
            if (me) bk_picture_look(me);
        });
        if (w->file) {
            [g_bk_pic_files addObject:w];
            w->mark = bk_file_mark(w->path);
            w->armed = YES;
            return;
        }
        BOOL exhausted = errno == EMFILE || errno == ENFILE;
        bk_picture_watch_folder(w);
        BOOL full = g_bk_watch_fds >= bk_picture_file_max();
        w->mark = bk_file_mark(w->path);
        if (!w->folder || exhausted || full || tries == 3) return;
        // If the file or a nearer folder came in between, look once more.
        if (w->mark.ino == 0 && [bk_nearest_folder(w->path) isEqualToString:w->folder]) return;
        bk_picture_disarm(w);
    }
}

static void bk_picture_notify_change(BKPictureWatch *w, BkFileMark was) {
    if (bk_file_mark_eq(w->mark, was) || w->mark.ino == 0) return;
    os_unfair_lock_lock(&g_bk_pic_lock);
    NSArray<NSNumber *> *windows = w->windows.allObjects;
    os_unfair_lock_unlock(&g_bk_pic_lock);
    for (NSNumber *h in windows) bk_async_enqueue_picture(h.unsignedLongLongValue, w->path);
}

static void bk_picture_drain(void) {
    if (!g_bk_deferred.count) return;
    // A sibling anywhere in the queue can share the same source, even if its
    // immediate parent hasn't been created yet. Resolve each path once per pass.
    NSOrderedSet<BKPictureWatch *> *pending = [g_bk_deferred copy];
    NSMutableArray<NSString *> *dirs = [NSMutableArray arrayWithCapacity:pending.count];
    NSCountedSet<NSString *> *waiting = [NSCountedSet set];
    for (BKPictureWatch *w in pending) {
        NSString *dir = bk_nearest_folder(w->path);
        [dirs addObject:dir];
        [waiting addObject:dir];
    }

    BOOL exhausted = NO;
    for (NSUInteger i = 0; i < pending.count; i++) {
        BKPictureWatch *w = pending[i];
        NSString *dir = dirs[i];
        BKFolderWatch *folder = g_bk_folders[dir];
        if (!folder && (exhausted || g_bk_watch_fds >= bk_picture_file_max())) continue;
        [g_bk_deferred removeObject:w];
        [waiting removeObject:dir];
        if (w->gone) continue;
        BkFileMark was = w->mark;
        if (folder || [waiting containsObject:dir]) {
            if (folder) bk_picture_join_folder(w, dir, folder);
            else bk_picture_watch_folder(w);
            w->mark = bk_file_mark(w->path);
        } else {
            bk_picture_arm(w);
        }
        bk_picture_notify_change(w, was);
        if ([g_bk_deferred containsObject:w]) {
            // Process-wide EMFILE. Keep its place and finish the free joins.
            [g_bk_deferred removeObject:w];
            [g_bk_deferred insertObject:w atIndex:0];
            [waiting addObject:dir];
            exhausted = YES;
        }
    }
    bk_picture_make_room(waiting);
}

static void bk_picture_look_again(BKPictureWatch *w) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), bk_picture_queue(), ^{
        if (w->gone) return;
        BkFileMark now = bk_file_mark(w->path);
        if (!bk_file_mark_eq(now, w->lastMark)) { // still being written
            w->lastMark = now;
            bk_picture_look_again(w);
            return;
        }
        w->looking = NO;
        BkFileMark was = w->mark;
        // One whose file was swapped is watched anew, and for a missing one a nearer folder may have come. That notes what is
        // there by then: a file that came since `now` counts too, as nothing else will tell of it.
        if (!bk_file_mark_eq(now, was) || !w->armed || (now.ino == 0 && w->folder && ![bk_nearest_folder(w->path) isEqualToString:w->folder])) bk_picture_arm(w);
        bk_picture_notify_change(w, was);
    });
}

/// Something happened to the file or its folder.
static void bk_picture_look(BKPictureWatch *w) {
    if (w->looking || w->gone) return;
    w->looking = YES;
    w->lastMark = bk_file_mark(w->path);
    bk_picture_look_again(w);
}

/// The loader calls this just before it reads the file, on its own thread: whatever changes from here on is told.
static void bk_picture_will_read(NSString *path) {
    os_unfair_lock_lock(&g_bk_pic_lock);
    BKPictureWatch *w = g_bk_pics[path];
    os_unfair_lock_unlock(&g_bk_pic_lock);
    if (!w) return;
    dispatch_sync(bk_picture_queue(), ^{
        if (!w->armed || !bk_file_mark_eq(w->mark, bk_file_mark(path))) bk_picture_arm(w);
    });
}

static NSString *bk_picture_path(const uint8_t *path, size_t path_len) {
    NSString *s = path && path_len > 0 ? [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding] : nil;
    return [s hasPrefix:@"/"] ? s : nil;
}

void bk_picture_watch(uint64_t handle, const uint8_t *path, size_t path_len) {
    @autoreleasepool {
        NSString *s = bk_picture_path(path, path_len);
        if (!s) return;
        os_unfair_lock_lock(&g_bk_pic_lock);
        if (!g_bk_pics) g_bk_pics = [NSMutableDictionary dictionary];
        BKPictureWatch *w = g_bk_pics[s];
        if (!w) {
            w = [[BKPictureWatch alloc] init];
            w->path = s;
            w->windows = [NSMutableSet set];
            g_bk_pics[s] = w;
        }
        [w->windows addObject:@(handle)];
        os_unfair_lock_unlock(&g_bk_pic_lock);
    }
}

/// Takes a window off a picture, or off all of them. A picture without windows is no longer watched.
static void bk_picture_leave(uint64_t handle, NSString *only) {
    NSMutableArray<BKPictureWatch *> *over = nil;
    os_unfair_lock_lock(&g_bk_pic_lock);
    for (NSString *key in only ? @[only] : g_bk_pics.allKeys) {
        BKPictureWatch *w = g_bk_pics[key];
        if (!w) continue;
        [w->windows removeObject:@(handle)];
        if (w->windows.count > 0) continue;
        [g_bk_pics removeObjectForKey:key];
        if (!over) over = [NSMutableArray array];
        [over addObject:w];
    }
    os_unfair_lock_unlock(&g_bk_pic_lock);
    if (!over) return;
    dispatch_async(bk_picture_queue(), ^{
        for (BKPictureWatch *w in over) {
            w->gone = YES;
            bk_picture_disarm(w);
        }
    });
}

void bk_picture_forget(uint64_t handle, const uint8_t *path, size_t path_len) {
    @autoreleasepool {
        NSString *s = bk_picture_path(path, path_len);
        if (s) bk_picture_leave(handle, s);
    }
}

#if TARGET_OS_IPHONE
#import <os/proc.h>
#endif

static BOOL bk_image_has_headroom(uint64_t bytes) {
#if TARGET_OS_IPHONE
    // The OS estimate is per process. Leave room for the next drawable and UIKit.
    size_t available = os_proc_available_memory();
    // Hosts without a jetsam limit always report zero. Once the process
    // has reported a budget, zero instead means the budget is exhausted.
    static _Atomic bool hasBudget;
    if (!available) return !atomic_load(&hasBudget);
    atomic_store(&hasBudget, true);
    return available > bytes + 16ull * 1024 * 1024;
#else
    (void)bytes;
    return YES;
#endif
}

static _Atomic bool bk_image_throttled;
static NSUInteger bk_image_http_limit(void) {
    return atomic_load(&bk_image_throttled) ? 2 : BK_IMAGE_HTTP_MAX_CONCURRENT;
}

static dispatch_semaphore_t bk_image_decode_limit(void) {
    static dispatch_once_t once;
    static dispatch_semaphore_t reduced;
    dispatch_once(&once, ^{ reduced = dispatch_semaphore_create(2); });
    return atomic_load(&bk_image_throttled) ? reduced : bk_metal_decode_sem();
}

@interface BKImageLoadOp : NSObject {
@public
    _Atomic int32_t cancelled;
}
@property (nonatomic, assign) uint64_t winHandle;
@property (nonatomic, assign) uint32_t reqId;
@property (nonatomic, copy) NSString *source;
@property (nonatomic, strong) NSURL *url;
@property (nonatomic, assign) uint32_t maxPx;
@property (nonatomic, strong) id<MTLDevice> device;
@property (nonatomic, strong) id<MTLCommandQueue> cmdQueue;
@property (nonatomic, copy) void (^completion)(id<MTLTexture> tex, uint32_t w, uint32_t h, uint32_t avg_rgb, uint32_t status_code);
@property (nonatomic, strong) NSURLSessionDataTask *task;
@property (nonatomic, strong) NSMutableData *buffer;
@property (nonatomic, assign) uint32_t failStatus; // 0 = none, 2 = permanent, 3 = transient
@end

@implementation BKImageLoadOp
@end

static uint32_t bk_classify_url_error(NSError *error) {
    if (!error) return 2u;
    if ([error.domain isEqualToString:NSURLErrorDomain]) {
        switch (error.code) {
            case NSURLErrorBadURL:
            case NSURLErrorUnsupportedURL:
            case NSURLErrorHTTPTooManyRedirects:
            case NSURLErrorRedirectToNonExistentLocation:
            case NSURLErrorZeroByteResource:
            case NSURLErrorCannotDecodeRawData:
            case NSURLErrorCannotDecodeContentData:
            case NSURLErrorFileDoesNotExist:
            case NSURLErrorNoPermissionsToReadFile:
                return 2u; // permanent failure
            default:
                return 3u; // transient (timeout, offline, connection refused/reset, DNS)
        }
    }
    return 3u;
}

#if TARGET_OS_IPHONE
// A zero-budget Blood trim still protects the most recently drawn rows. Keep
// their IDs reserved with the engine's transparent fallback while suspended.
// Only reloadable async pictures participate, never app-owned RGBA textures.
@interface BKImageSource : NSObject
@property(nonatomic, copy) NSString *path;
@property(nonatomic) uint32_t maxPx;
@end
@implementation BKImageSource
@end

// Main queue only. Weak keys follow texture and engine lifetimes.
static NSMapTable<id<MTLTexture>, BKImageSource *> *bk_image_sources;
static NSMapTable<id<MTLTexture>, NSMutableDictionary<NSNumber *, BKImageSource *> *> *bk_parked_images;

void bk_image_park_textures(BkMetalEngine *eng) {
    if (!eng || !eng->dummyTex1x1) return;
    // Caller has already waited for every ring slot.
    for (unsigned i = 0; i < BK_RING_SLOTS; i++) [eng->retiredTextures[i] removeAllObjects];
    if (!bk_parked_images) bk_parked_images = [NSMapTable weakToStrongObjectsMapTable];
    NSMutableDictionary *parked = [bk_parked_images objectForKey:eng->dummyTex1x1];
    for (unsigned i = 0; i < BK_MAX_TEXTURES; i++) {
        if (!eng->textures[i]) continue;
        BKImageSource *source = [bk_image_sources objectForKey:eng->textures[i]];
        if (!source) continue;
        if (!parked) {
            parked = [NSMutableDictionary dictionary];
            [bk_parked_images setObject:parked forKey:eng->dummyTex1x1];
        }
        parked[@(i)] = source;
        eng->textures[i] = eng->dummyTex1x1;
        eng->textureBytesTotal -= eng->textureBytes[i];
        eng->textureBytes[i] = 0;
        eng->textureVersion++;
    }
}

static void bk_restore_picture(uint64_t handle, BkMetalEngine *eng, NSMutableDictionary *parked,
                               NSNumber *key, BKImageSource *source, unsigned retry) {
    BkWindowSlot *slot = bk_slot_get(handle);
    if (!slot || slot->metal != eng || parked[key] != source || bk_window_is_suspended(handle)) return;
    bk_metal_texture_load_source_async(handle, 0, eng, source.path, source.maxPx,
        ^(id<MTLTexture> tex, uint32_t w, uint32_t h, uint32_t rgb, uint32_t status) {
            (void)w; (void)h; (void)rgb;
            BkWindowSlot *current = bk_slot_get(handle);
            if (!current || current->metal != eng || parked[key] != source || bk_window_is_suspended(handle)) return;
            unsigned idx = key.unsignedIntValue;
            if (eng->textures[idx] != eng->dummyTex1x1) return;
            if (!tex) {
                if (status == 3 && retry < 3) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (1LL << retry) * NSEC_PER_SEC),
                                   dispatch_get_main_queue(), ^{
                        bk_restore_picture(handle, eng, parked, key, source, retry + 1);
                    });
                }
                return;
            }
            [parked removeObjectForKey:key];
            eng->textures[idx] = tex;
            eng->textureBytes[idx] = bk_metal_texture_byte_size(tex);
            eng->textureBytesTotal += eng->textureBytes[idx];
            eng->textureVersion++;
            eng->sceneCacheValid = NO;
            [current->canvas requestDisplayLinkWake:YES];
        });
}

void bk_image_restore_textures(uint64_t handle, BkMetalEngine *eng) {
    if (!eng) return;
    NSMutableDictionary *parked = [bk_parked_images objectForKey:eng->dummyTex1x1];
    for (NSNumber *key in parked.allKeys) bk_restore_picture(handle, eng, parked, key, parked[key], 0);
}
#endif

@interface BKImageHTTPManager : NSObject <NSURLSessionDataDelegate> {
    NSOperationQueue *_mgrQueue;
    NSURLSession *_session;
    NSMutableArray<BKImageLoadOp *> *_waiting;                 // LIFO stack for queued HTTP requests (#4)
    NSMutableDictionary<NSNumber *, BKImageLoadOp *> *_byTask; // taskIdentifier -> active op
    NSMutableArray<BKImageLoadOp *> *_allOps;                  // all live HTTP + local ops for cancellation (#11)
}
+ (instancetype)shared;
- (void)enqueueOp:(BKImageLoadOp *)op;
- (void)cancelWindow:(uint64_t)winHandle reqId:(uint32_t)reqId;
- (void)cancelAllForWindow:(uint64_t)winHandle;
@end

@implementation BKImageHTTPManager

+ (instancetype)shared {
    static BKImageHTTPManager *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inst = [[BKImageHTTPManager alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _mgrQueue = [[NSOperationQueue alloc] init];
        _mgrQueue.name = @"com.bloodkit.image.http.mgr";
        _mgrQueue.maxConcurrentOperationCount = 1;
        _mgrQueue.qualityOfService = NSQualityOfServiceUserInitiated;

        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.URLCache = bk_shared_image_url_cache();
        cfg.requestCachePolicy = NSURLRequestUseProtocolCachePolicy;
        cfg.HTTPMaximumConnectionsPerHost = (NSInteger)BK_IMAGE_HTTP_MAX_CONCURRENT;
        cfg.timeoutIntervalForRequest = 15.0;
        cfg.timeoutIntervalForResource = 30.0;

        _session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:_mgrQueue];
        _waiting = [NSMutableArray array];
        _byTask = [NSMutableDictionary dictionary];
        _allOps = [NSMutableArray array];
    }
    return self;
}

- (void)finishOp:(BKImageLoadOp *)op
             tex:(id<MTLTexture>)tex
               w:(uint32_t)w
               h:(uint32_t)h
          avgRgb:(uint32_t)avgRgb
      statusCode:(uint32_t)statusCode {
    [_mgrQueue addOperationWithBlock:^{
        [self->_allOps removeObjectIdenticalTo:op];
        // Decode and Metal threads end up here while a cancel may be running, so only this queue touches the completion.
        void (^cb)(id<MTLTexture>, uint32_t, uint32_t, uint32_t, uint32_t) = op.completion;
        op.completion = nil;
        if (!cb || atomic_load(&op->cancelled)) return;
        // Out of _allOps, so no later cancel can reach it.
        dispatch_async(dispatch_get_main_queue(), ^{
#if TARGET_OS_IPHONE
            if (op.winHandle && tex) {
                // Completion may have left the manager queue just before the purge.
                if (bk_window_is_suspended(op.winHandle)) {
                    cb(nil, 0, 0, 0, 3u);
                    return;
                }
                if (!bk_image_sources) bk_image_sources = [NSMapTable weakToStrongObjectsMapTable];
                BKImageSource *source = [BKImageSource new];
                source.path = op.source;
                source.maxPx = op.maxPx;
                [bk_image_sources setObject:source forKey:tex];
            }
#endif
            cb(tex, w, h, avgRgb, statusCode);
        });
    }];
}

- (void)pumpLocked {
    // LIFO dispatch: newest visible requests start first, and timeouts start ONLY on resume (#4)
    while (_byTask.count < bk_image_http_limit() && _waiting.count > 0) {
        BKImageLoadOp *op = _waiting.lastObject;
        [_waiting removeLastObject];
        if (!op || atomic_load(&op->cancelled)) {
            op.completion = nil;
            [_allOps removeObjectIdenticalTo:op];
            continue;
        }
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:op.url
                                                           cachePolicy:NSURLRequestUseProtocolCachePolicy
                                                       timeoutInterval:15.0];
        NSURLSessionDataTask *task = [_session dataTaskWithRequest:req];
        op.task = task;
        _byTask[@(task.taskIdentifier)] = op;
        [task resume];
    }
}

- (void)policyChanged {
    [_mgrQueue addOperationWithBlock:^{ [self pumpLocked]; }];
}

// The serial delegate queue owns all buffers. A barrier also waits for cancellation
// requests submitted by the undrawn Blood tick, without waiting for the network.
- (void)purgeWindow:(uint64_t)handle {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSOperationQueue *queue = _mgrQueue;
    [queue addBarrierBlock:^{
        for (BKImageLoadOp *op in [self->_allOps copy]) {
            if (op.winHandle != handle) continue;
            atomic_store(&op->cancelled, YES);
            [op.task cancel];
            if (op.task) [self->_byTask removeObjectForKey:@(op.task.taskIdentifier)];
            op.task = nil;
            op.buffer = nil;
            // A still-visible request needs a transient result to retry on resume.
            typeof(op.completion) cb = op.completion;
            op.completion = nil;
            if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(nil, 0, 0, 0, 3u); });
            [self->_waiting removeObjectIdenticalTo:op];
            [self->_allOps removeObjectIdenticalTo:op];
        }
        [self pumpLocked];
        dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}

// A waiter may outlive a thermal change. Re-check the selected semaphore
// after admission so a backlog cannot keep decoding at the old rate.
- (dispatch_semaphore_t)beginDecode:(BKImageLoadOp *)op {
    while (!atomic_load(&op->cancelled)) {
        dispatch_semaphore_t sem = bk_image_decode_limit();
        if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC))) continue;
        if (atomic_load(&op->cancelled) || sem != bk_image_decode_limit()) {
            dispatch_semaphore_signal(sem);
            continue;
        }
        uint64_t edge = op.maxPx ? MIN(op.maxPx, 8192u) : 2048u;
        if (bk_image_has_headroom(edge * edge * 12)) return sem;
        dispatch_semaphore_signal(sem);
        [self finishOp:op tex:nil w:0 h:0 avgRgb:0 statusCode:3u];
        return nil;
    }
    return nil;
}

- (void)enqueueOp:(BKImageLoadOp *)op {
    if (!op) return;
    if (op.url) {
        [_mgrQueue addOperationWithBlock:^{
            if (atomic_load(&op->cancelled)) { op.completion = nil; return; }
            [self->_allOps addObject:op];
            [self->_waiting addObject:op];
            [self pumpLocked];
        }];
    } else {
        [_mgrQueue addOperationWithBlock:^{
            if (atomic_load(&op->cancelled)) { op.completion = nil; return; }
            [self->_allOps addObject:op];
        }];
        dispatch_async(bk_metal_decode_queue(), ^{
            dispatch_semaphore_t sem = [self beginDecode:op];
            if (!sem) return;
            bk_picture_will_read(op.source);
            uint32_t w = 0, h = 0, avgRgb = 0;
            id<MTLTexture> tex = bk_metal_decode_file_to_texture(op.device, op.source, op.maxPx, &w, &h, &avgRgb);
            dispatch_semaphore_signal(sem);
            if (atomic_load(&op->cancelled)) {
                [self finishOp:op tex:nil w:0 h:0 avgRgb:0 statusCode:2u];
                return;
            }
            if (tex && tex.mipmapLevelCount > 1) {
                bk_metal_generate_mipmaps(op.cmdQueue, tex, ^{
                    [self finishOp:op tex:tex w:w h:h avgRgb:avgRgb statusCode:1u];
                });
            } else {
                [self finishOp:op tex:tex w:w h:h avgRgb:avgRgb statusCode:(tex ? 1u : 2u)];
            }
        });
    }
}

- (void)cancelWindow:(uint64_t)winHandle reqId:(uint32_t)reqId {
    [_mgrQueue addOperationWithBlock:^{
        NSMutableArray<BKImageLoadOp *> *drop = nil;
        for (BKImageLoadOp *op in self->_allOps) {
            if (op.winHandle == winHandle && op.reqId == reqId) {
                atomic_store(&op->cancelled, YES);
                op.buffer = nil;
                op.completion = nil;
                if (op.task) {
                    [op.task cancel];
                    [self->_byTask removeObjectForKey:@(op.task.taskIdentifier)];
                    op.task = nil;
                }
                if (!drop) drop = [NSMutableArray array];
                [drop addObject:op];
            }
        }
        if (drop) {
            for (BKImageLoadOp *op in drop) {
                [self->_waiting removeObjectIdenticalTo:op];
                [self->_allOps removeObjectIdenticalTo:op];
            }
            [self pumpLocked];
        }
    }];
}

- (void)cancelAllForWindow:(uint64_t)winHandle {
    [_mgrQueue addOperationWithBlock:^{
        NSMutableArray<BKImageLoadOp *> *drop = nil;
        for (BKImageLoadOp *op in self->_allOps) {
            if (op.winHandle == winHandle) {
                atomic_store(&op->cancelled, YES);
                op.buffer = nil;
                op.completion = nil;
                if (op.task) {
                    [op.task cancel];
                    [self->_byTask removeObjectForKey:@(op.task.taskIdentifier)];
                    op.task = nil;
                }
                if (!drop) drop = [NSMutableArray array];
                [drop addObject:op];
            }
        }
        if (drop) {
            for (BKImageLoadOp *op in drop) {
                [self->_waiting removeObjectIdenticalTo:op];
                [self->_allOps removeObjectIdenticalTo:op];
            }
            [self pumpLocked];
        }
    }];
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition disposition))completionHandler {
    (void)session;
    BKImageLoadOp *op = _byTask[@(dataTask.taskIdentifier)];
    if (!op || atomic_load(&op->cancelled)) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        NSInteger code = ((NSHTTPURLResponse *)response).statusCode;
        if (code < 200 || code >= 300) {
            op.failStatus = (code >= 500 || code == 429 || code == 408) ? 3u : 2u;
            completionHandler(NSURLSessionResponseCancel);
            return;
        }
    }
    long long expected = response.expectedContentLength;
    if (expected > (long long)BK_IMAGE_HTTP_MAX_BYTES) {
        // Reject oversized payloads immediately before downloading (#9)
        op.failStatus = 2u;
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    if (!bk_image_has_headroom(expected > 0 ? (uint64_t)expected : 65536u)) {
        op.failStatus = 3u;
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    NSUInteger initCap = (expected > 0 && expected <= (long long)(1024 * 1024))
        ? (NSUInteger)expected
        : (64 * 1024);
    op.buffer = [NSMutableData dataWithCapacity:initCap];
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    (void)session;
    BKImageLoadOp *op = _byTask[@(dataTask.taskIdentifier)];
    if (!op || atomic_load(&op->cancelled)) {
        [dataTask cancel];
        return;
    }
    if (op.failStatus || !bk_image_has_headroom(op.buffer.length + data.length)) {
        if (!op.failStatus) op.failStatus = 3u;
        op.buffer = nil;
        [dataTask cancel];
        return;
    }
    if (!op.buffer) {
        op.buffer = [NSMutableData dataWithCapacity:MIN(data.length, (NSUInteger)(1024 * 1024))];
    }
    if ((uint64_t)op.buffer.length + (uint64_t)data.length > BK_IMAGE_HTTP_MAX_BYTES) {
        // Streaming 20 MB cap: abort immediately & free buffer (#9)
        op.failStatus = 2u;
        op.buffer = nil;
        [dataTask cancel];
        return;
    }
    [op.buffer appendData:data];
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
 willCacheResponse:(NSCachedURLResponse *)proposedResponse
 completionHandler:(void (^)(NSCachedURLResponse *cachedResponse))completionHandler {
    (void)session;
    if (_byTask[@(dataTask.taskIdentifier)] && proposedResponse.data.length <= BK_IMAGE_HTTP_MAX_BYTES) {
        completionHandler(proposedResponse);
    } else {
        completionHandler(nil);
    }
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    (void)session;
    BKImageLoadOp *op = _byTask[@(task.taskIdentifier)];
    [_byTask removeObjectForKey:@(task.taskIdentifier)];
    if (op) op.task = nil;
    [self pumpLocked];

    if (!op || atomic_load(&op->cancelled)) {
        if (op) {
            op.buffer = nil;
            op.completion = nil;
            [_allOps removeObjectIdenticalTo:op];
        }
        return;
    }

    if (op.failStatus != 0u) {
        op.buffer = nil;
        [self finishOp:op tex:nil w:0 h:0 avgRgb:0 statusCode:op.failStatus];
        return;
    }

    if (error) {
        op.buffer = nil;
        uint32_t st = bk_classify_url_error(error);
        [self finishOp:op tex:nil w:0 h:0 avgRgb:0 statusCode:st];
        return;
    }

    NSData *payload = op.buffer;
    op.buffer = nil;
    if (!payload || payload.length < 4) {
        [self finishOp:op tex:nil w:0 h:0 avgRgb:0 statusCode:2u];
        return;
    }

    dispatch_async(bk_metal_decode_queue(), ^{
        dispatch_semaphore_t sem = [self beginDecode:op];
        if (!sem) return;
        uint32_t w = 0, h = 0, avgRgb = 0;
        id<MTLTexture> tex = bk_metal_decode_data_to_texture(op.device, payload, op.maxPx, &w, &h, &avgRgb);
        dispatch_semaphore_signal(sem);
        if (atomic_load(&op->cancelled)) {
            [self finishOp:op tex:nil w:0 h:0 avgRgb:0 statusCode:2u];
            return;
        }
        if (tex && tex.mipmapLevelCount > 1) {
            bk_metal_generate_mipmaps(op.cmdQueue, tex, ^{
                [self finishOp:op tex:tex w:w h:h avgRgb:avgRgb statusCode:1u];
            });
        } else {
            [self finishOp:op tex:tex w:w h:h avgRgb:avgRgb statusCode:(tex ? 1u : 2u)];
        }
    });
}

@end

#if TARGET_OS_IPHONE
void bk_image_http_set_throttled(BOOL throttled) {
    if (atomic_exchange(&bk_image_throttled, !!throttled) && !throttled) {
        [[BKImageHTTPManager shared] policyChanged];
    }
}

// Some embedded hosts leave out the optional networking translation unit.
__attribute__((weak)) void bk_net_cache_clear(void) {}
void bk_image_http_clear_caches_and_waiting(uint64_t handle) {
    [[BKImageHTTPManager shared] purgeWindow:handle];
    for (NSURLCache *cache in @[bk_shared_image_url_cache(), NSURLCache.sharedURLCache]) {
        // Lowering memoryCapacity alone leaves live responses resident.
        if (cache.currentMemoryUsage) [cache removeAllCachedResponses];
    }
    bk_net_cache_clear();
}
#endif

void bk_metal_texture_load_source_async(uint64_t win_handle, uint32_t req_id, BkMetalEngine *eng,
                                        NSString *source, uint32_t max_px,
                                        void (^completion)(id<MTLTexture> tex, uint32_t w, uint32_t h, uint32_t avg_rgb, uint32_t status_code)) {
    if (!completion) return;
    if (!eng || !eng->device || !eng->queue || !source || source.length == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, 0, 0, 0, 2u);
        });
        return;
    }
    BKImageLoadOp *op = [[BKImageLoadOp alloc] init];
    atomic_init(&op->cancelled, 0);
    op.winHandle = win_handle;
    op.reqId = req_id;
    op.source = source;
    op.maxPx = max_px;
    op.device = eng->device;
    op.cmdQueue = eng->queue;
    op.completion = completion;

    NSString *lower = source.lowercaseString;
    if ([lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"]) {
        NSURL *u = [NSURL URLWithString:source];
        if (!u || !u.host || u.host.length == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, 0, 0, 0, 2u);
            });
            return;
        }
        op.url = u;
    }
    [[BKImageHTTPManager shared] enqueueOp:op];
}

void bk_metal_texture_cancel_request(uint64_t win_handle, uint32_t req_id) {
    [[BKImageHTTPManager shared] cancelWindow:win_handle reqId:req_id];
}

void bk_metal_texture_cancel_window(uint64_t win_handle) {
    [[BKImageHTTPManager shared] cancelAllForWindow:win_handle];
    bk_picture_leave(win_handle, nil);
}

void bk_metal_texture_load_file_async(BkMetalEngine *eng, NSString *nsPath, uint32_t max_px,
                                      void (^completion)(id<MTLTexture> tex, uint32_t w, uint32_t h, uint32_t avg_rgb)) {
    if (!completion) return;
    bk_metal_texture_load_source_async(0ULL, 0u, eng, nsPath, max_px,
        ^(id<MTLTexture> tex, uint32_t w, uint32_t h, uint32_t avg_rgb, uint32_t status_code) {
            (void)status_code;
            completion(tex, w, h, avg_rgb);
        });
}

void bk_metal_texture_release(BkMetalEngine *eng, uint32_t tex_id) {
    if (!eng || tex_id < 1u || tex_id > BK_MAX_TEXTURES) return;
    uint32_t idx = tex_id - 1u;
    id<MTLTexture> old = eng->textures[idx];
    if (!old) return;
#if TARGET_OS_IPHONE
    if (old == eng->dummyTex1x1) [[bk_parked_images objectForKey:old] removeObjectForKey:@(idx)];
#endif
    // Defer actual MTLTexture deallocation until the youngest in-flight GPU ring slot completes!
    uint32_t lastSlot = (eng->ringIdx > 0u) ? ((eng->ringIdx - 1u) % BK_RING_SLOTS) : 0u;
    if (eng->slotCmdBuf[lastSlot] && eng->retiredTextures[lastSlot]) {
        [eng->retiredTextures[lastSlot] addObject:old];
    }
    eng->textures[idx] = nil;
    if (eng->textureCount > 0u) eng->textureCount--;
    if (eng->textureBytesTotal >= eng->textureBytes[idx]) {
        eng->textureBytesTotal -= eng->textureBytes[idx];
    } else {
        eng->textureBytesTotal = 0;
    }
    eng->textureBytes[idx] = 0;
    eng->textureVersion++;
    eng->sceneCacheValid = NO;
}

uint32_t bk_metal_texture_version(BkMetalEngine *eng) {
    return eng ? eng->textureVersion : 0u;
}

id<MTLTexture> bk_metal_texture(BkMetalEngine *eng, uint32_t tex_id) {
    return !eng || tex_id < 1u || tex_id > BK_MAX_TEXTURES ? nil : eng->textures[tex_id - 1u];
}

CGImageRef bk_metal_texture_copy_cgimage(BkMetalEngine *eng, uint32_t tex_id, uint32_t max_px) {
    return bk_texture_copy_cgimage(bk_metal_texture(eng, tex_id), max_px);
}

// Any thread: a texture is not written again once it is there.
CGImageRef bk_texture_copy_cgimage(id<MTLTexture> tex, uint32_t max_px) {
    if (!tex) return NULL;
    NSUInteger w = tex.width;
    NSUInteger h = tex.height;
    if (w == 0 || h == 0 || w > 8192 || h > 8192) return NULL;
    if (tex.storageMode == MTLStorageModePrivate) return NULL;

    size_t bpr = w * 4;
    uint8_t *rgba = (uint8_t *)malloc(bpr * h);
    if (!rgba) return NULL;
    [tex getBytes:rgba bytesPerRow:bpr fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!cs) cs = CGColorSpaceCreateDeviceRGB();
    CGBitmapInfo bi = (tex.pixelFormat == MTLPixelFormatBGRA8Unorm || tex.pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB)
        ? (kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst)
        : (kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGContextRef srcCtx = CGBitmapContextCreate(rgba, w, h, 8, bpr, cs, bi);
    if (!srcCtx) {
        CGColorSpaceRelease(cs);
        free(rgba);
        return NULL;
    }
    CGImageRef fullImg = CGBitmapContextCreateImage(srcCtx);
    CGContextRelease(srcCtx);
    free(rgba);
    if (!fullImg) {
        CGColorSpaceRelease(cs);
        return NULL;
    }

    if (max_px > 0u && (w > (NSUInteger)max_px || h > (NSUInteger)max_px)) {
        double scale = (double)max_px / (double)(w > h ? w : h);
        NSUInteger dw = (NSUInteger)fmax(1.0, round((double)w * scale));
        NSUInteger dh = (NSUInteger)fmax(1.0, round((double)h * scale));
        CGContextRef dstCtx = CGBitmapContextCreate(NULL, dw, dh, 8, dw * 4, cs,
                                                    kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(cs);
        if (dstCtx) {
            CGContextSetInterpolationQuality(dstCtx, kCGInterpolationHigh);
            CGContextDrawImage(dstCtx, CGRectMake(0, 0, (CGFloat)dw, (CGFloat)dh), fullImg);
            CGImageRef scaled = CGBitmapContextCreateImage(dstCtx);
            CGContextRelease(dstCtx);
            CGImageRelease(fullImg);
            return scaled;
        }
        return fullImg;
    }
    CGColorSpaceRelease(cs);
    return fullImg;
}

void bk_metal_texture_pool_stats(BkMetalEngine *eng, uint32_t *out_count, uint32_t *out_capacity, uint64_t *out_bytes) {
    if (out_count) *out_count = eng ? eng->textureCount : 0u;
    if (out_capacity) *out_capacity = eng ? (uint32_t)BK_MAX_TEXTURES : 0u;
    if (out_bytes) *out_bytes = eng ? eng->textureBytesTotal : 0ULL;
}
