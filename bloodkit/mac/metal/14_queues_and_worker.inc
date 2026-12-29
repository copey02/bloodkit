
// ----------------------------------------------------------------------------
// Timers, background wakes and panel answers on their way to a window
// Every window has a queue of its own, taken from the front, so one window's flood costs another nothing.
// Queue 0 is for wakes that name no window: they go to the key window, or else the first. Entries own their
// bytes and paths and never pass through the event ring or its text payload store.
// ----------------------------------------------------------------------------

@interface BKAsyncQueueEntry : NSObject
@property (nonatomic, assign) uint64_t handle;
@property (nonatomic, assign) uint64_t seq;
@property (nonatomic, assign) uint32_t kind;
@property (nonatomic, assign) uint32_t a;
@property (nonatomic, assign) uint32_t b;
@property (nonatomic, strong) NSData *payload;
@property (nonatomic, copy) NSArray<NSString *> *paths;
@end

@implementation BKAsyncQueueEntry
@end

@interface BKAsyncWindowQueue : NSObject
@property (nonatomic, strong) NSMutableArray<BKAsyncQueueEntry *> *entries; // NSMutableArray gives up its first element in constant time
@property (nonatomic, assign) NSUInteger timers;
@property (nonatomic, assign) BOOL wakePending;
@end

@implementation BKAsyncWindowQueue
- (instancetype)init {
    if ((self = [super init])) _entries = [NSMutableArray array];
    return self;
}
@end

static os_unfair_lock g_bk_async_lock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSNumber *, BKAsyncWindowQueue *> *g_bk_async_queues = nil;
static uint64_t g_bk_async_seq = 0;
static BKAsyncQueueEntry *g_bk_async_current = nil;

static void bk_async_push_entry(BKAsyncQueueEntry *entry) {
    BOOL shouldWake = NO;
    os_unfair_lock_lock(&g_bk_async_lock);
    if (!g_bk_async_queues) g_bk_async_queues = [NSMutableDictionary dictionary];
    BKAsyncWindowQueue *q = g_bk_async_queues[@(entry.handle)];
    if (!q) {
        q = [[BKAsyncWindowQueue alloc] init];
        g_bk_async_queues[@(entry.handle)] = q;
    }
    entry.seq = ++g_bk_async_seq;
    [q.entries addObject:entry];
    if (entry.kind == BK_ASYNC_TIMER) q.timers++;
    if (!q.wakePending) {
        q.wakePending = YES;
        shouldWake = YES;
    }
    os_unfair_lock_unlock(&g_bk_async_lock);
    if (shouldWake) bk_app_wake_window(entry.handle);
}

void bk_async_enqueue_timer(uint64_t handle, uint32_t timer_id) {
    if (timer_id == 0u) return;
    @autoreleasepool {
        BKAsyncQueueEntry *e = [[BKAsyncQueueEntry alloc] init];
        e.handle = handle;
        e.kind = BK_ASYNC_TIMER;
        e.a = timer_id;
        e.b = 0u;
        bk_async_push_entry(e);
    }
}

void bk_async_enqueue_wake(uint64_t handle, uint32_t tag, uint32_t arg, const uint8_t *payload, size_t payload_len) {
    @autoreleasepool {
        BKAsyncQueueEntry *e = [[BKAsyncQueueEntry alloc] init];
        e.handle = handle;
        e.kind = BK_ASYNC_WAKE;
        e.a = tag;
        e.b = arg;
        if (payload && payload_len > 0) {
            e.payload = [NSData dataWithBytes:payload length:payload_len];
        }
        bk_async_push_entry(e);
    }
}

void bk_async_enqueue_picture(uint64_t handle, NSString *path) {
    @autoreleasepool {
        BKAsyncQueueEntry *e = [[BKAsyncQueueEntry alloc] init];
        e.handle = handle;
        e.kind = BK_ASYNC_PICTURE;
        e.payload = [path dataUsingEncoding:NSUTF8StringEncoding];
        bk_async_push_entry(e);
    }
}

void bk_async_enqueue_panel_paths(uint64_t handle, uint32_t request_id, uint32_t confirmed, NSArray<NSString *> *paths) {
    @autoreleasepool {
        BKAsyncQueueEntry *e = [[BKAsyncQueueEntry alloc] init];
        e.handle = handle;
        e.kind = BK_ASYNC_PANEL;
        e.a = confirmed ? 1u : 0u;
        e.b = request_id;
        e.paths = paths ? [paths copy] : @[];
        bk_async_push_entry(e);
    }
}

void bk_async_cancel_timer(uint64_t handle, uint32_t timer_id) {
    if (timer_id == 0u) return;
    os_unfair_lock_lock(&g_bk_async_lock);
    for (NSNumber *key in g_bk_async_queues) {
        BKAsyncWindowQueue *q = g_bk_async_queues[key];
        if (q.timers == 0 || (handle != 0 && key.unsignedLongLongValue != handle)) continue;
        NSUInteger i = [q.entries indexOfObjectPassingTest:^BOOL(BKAsyncQueueEntry *e, NSUInteger idx, BOOL *stop) {
            (void)idx; (void)stop;
            return e.kind == BK_ASYNC_TIMER && e.a == timer_id;
        }];
        if (i != NSNotFound) {
            [q.entries removeObjectAtIndex:i];
            q.timers--;
        }
    }
    os_unfair_lock_unlock(&g_bk_async_lock);
}

#if TARGET_OS_IPHONE
// Only the queue still owns an unclaimed copy. A pop transfers it to the app.
// Match the picker path by identity so even a file panel naming the same file is left alone.
void bk_async_discard_photo(BkWindowSlot *slot) {
    NSString *path = slot->queued_photo_path;
    slot->queued_photo_path = nil;
    if (!path) return;
    BOOL removed = NO;
    os_unfair_lock_lock(&g_bk_async_lock);
    NSMutableArray<BKAsyncQueueEntry *> *entries = g_bk_async_queues[@(slot->handle)].entries;
    for (NSUInteger i = 0; i < entries.count; i++) {
        BKAsyncQueueEntry *entry = entries[i];
        if (entry.kind == BK_ASYNC_PANEL && entry.b == slot->active_photo_req_id && entry.paths.firstObject == path) {
            [entries removeObjectAtIndex:i];
            removed = YES;
            break;
        }
    }
    os_unfair_lock_unlock(&g_bk_async_lock);
    if (removed) [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
}
#endif

// Standalone hosts can omit the audio object. When linked, bloodkit_audio.m
// supplies the strong definition that detaches the window's players and commands.
__attribute__((weak)) void bk_audio_window_destroyed(uint64_t handle) {
    (void)handle;
}

void bk_async_purge_window(uint64_t handle) {
    if (handle == 0) return;
#if TARGET_OS_IPHONE
    BkWindowSlot *slot = bk_slot_get(handle);
    if (slot) bk_async_discard_photo(slot);
#endif
    os_unfair_lock_lock(&g_bk_async_lock);
    BKAsyncWindowQueue *gone = g_bk_async_queues[@(handle)];
    [g_bk_async_queues removeObjectForKey:@(handle)];
    os_unfair_lock_unlock(&g_bk_async_lock);
    (void)gone; // freed here, outside the lock
}

/// Whether a window takes the wakes that name none.
static BOOL bk_async_is_default(uint64_t handle) {
    uint64_t def = bk_default_window_handle();
    return handle == 0 || def == 0 || def == handle;
}

/// The queue whose first entry is the next for a window, or nil. Call it with the lock held.
static BKAsyncWindowQueue *bk_async_next_queue(uint64_t handle, BOOL isDefault) {
    BKAsyncWindowQueue *best = handle != 0 ? g_bk_async_queues[@(handle)] : nil;
    if (best.entries.count == 0) best = nil;
    if (handle != 0) {
        BKAsyncWindowQueue *any = isDefault ? g_bk_async_queues[@0ULL] : nil;
        if (any.entries.count > 0 && (!best || any.entries.firstObject.seq < best.entries.firstObject.seq)) best = any;
        return best;
    }
    for (BKAsyncWindowQueue *q in g_bk_async_queues.objectEnumerator) {
        if (q.entries.count > 0 && (!best || q.entries.firstObject.seq < best.entries.firstObject.seq)) best = q;
    }
    return best;
}

uint32_t bk_async_pending(uint64_t handle) {
    BOOL isDefault = bk_async_is_default(handle);
    NSUInteger n = 0;
    os_unfair_lock_lock(&g_bk_async_lock);
    if (handle != 0) {
        n = g_bk_async_queues[@(handle)].entries.count + (isDefault ? g_bk_async_queues[@0ULL].entries.count : 0);
    } else {
        for (BKAsyncWindowQueue *q in g_bk_async_queues.objectEnumerator) n += q.entries.count;
    }
    os_unfair_lock_unlock(&g_bk_async_lock);
    return n > UINT32_MAX ? UINT32_MAX : (uint32_t)n;
}

void bk_async_finish(uint64_t handle) {
    // A wake is on its way for as long as a queue holds something, so nothing waits for the next click. Every window
    // looks at queue 0: if another one became the key window since the wake, that one is woken now.
    g_bk_async_current = nil;
    NSMutableArray<NSNumber *> *waiting = nil;
    os_unfair_lock_lock(&g_bk_async_lock);
    for (NSNumber *key in g_bk_async_queues) {
        if (handle != 0 && key.unsignedLongLongValue != handle && key.unsignedLongLongValue != 0) continue;
        BKAsyncWindowQueue *q = g_bk_async_queues[key];
        q.wakePending = q.entries.count > 0;
        if (!q.wakePending) continue;
        if (!waiting) waiting = [NSMutableArray array];
        [waiting addObject:key];
    }
    os_unfair_lock_unlock(&g_bk_async_lock);
    for (NSNumber *key in waiting) bk_app_wake_window(key.unsignedLongLongValue);
}

uint32_t bk_async_pop_next(uint64_t handle, uint32_t *out_kind, uint32_t *out_a, uint32_t *out_b, uint32_t *out_count) {
    BOOL isDefault = bk_async_is_default(handle);
    BKAsyncQueueEntry *found = nil;
    os_unfair_lock_lock(&g_bk_async_lock);
    BKAsyncWindowQueue *q = bk_async_next_queue(handle, isDefault);
    if (q) {
        found = q.entries.firstObject;
        [q.entries removeObjectAtIndex:0];
        if (found.kind == BK_ASYNC_TIMER) q.timers--;
    }
    os_unfair_lock_unlock(&g_bk_async_lock);

    if (!found) {
        bk_async_finish(handle);
        if (out_kind) *out_kind = BK_ASYNC_NONE;
        if (out_a) *out_a = 0u;
        if (out_b) *out_b = 0u;
        if (out_count) *out_count = 0u;
        return 0u;
    }
    g_bk_async_current = found;
    if (out_kind) *out_kind = found.kind;
    if (out_a) *out_a = found.a;
    if (out_b) *out_b = found.b;
    if (out_count) {
        if (found.kind == BK_ASYNC_WAKE || found.kind == BK_ASYNC_PICTURE) *out_count = 1u;
        else if (found.kind == BK_ASYNC_PANEL) *out_count = (uint32_t)found.paths.count;
        else *out_count = 0u;
    }
    return 1u;
}

uint32_t bk_async_current_bytes(uint32_t index, uint8_t *out_buf, size_t cap) {
    BKAsyncQueueEntry *cur = g_bk_async_current;
    if (!cur) return 0u;
    @autoreleasepool {
        NSData *src = nil;
        if (cur.kind == BK_ASYNC_WAKE || cur.kind == BK_ASYNC_PICTURE) {
            if (index != 0u) return 0u;
            src = cur.payload;
        } else if (cur.kind == BK_ASYNC_PANEL) {
            if ((NSUInteger)index >= cur.paths.count) return 0u;
            NSString *s = cur.paths[(NSUInteger)index];
            src = [s dataUsingEncoding:NSUTF8StringEncoding];
        }
        if (!src || src.length == 0) return 0u;
        size_t fullLen = (size_t)src.length;
        if (fullLen > (size_t)UINT32_MAX) fullLen = (size_t)UINT32_MAX;
        if (out_buf && cap > 0) {
            size_t n = fullLen < cap ? fullLen : cap;
            memcpy(out_buf, src.bytes, n);
        }
        return (uint32_t)fullLen;
    }
}

// ----------------------------------------------------------------------------
// The app's own worker thread
// Its messages stay in Blood, in a queue of their own. Only the word that there are some comes past here, and only one
// is ever on its way, however many messages there are.
// ----------------------------------------------------------------------------

__attribute__((weak)) void bk_app_work(uint64_t worker_box) {
    (void)worker_box;
    fprintf(stderr, "[BloodKit] Warning: the app has a worker, but bk_app_work is not exported (add \"bk_app_work\" to symbols in package.blood).\n");
}

static _Atomic uint32_t g_bk_work_news = 0u;
static uint64_t g_bk_work_box = 0; // main thread only
static dispatch_group_t g_bk_work_running = nil;

static void *bk_work_thread(void *arg) {
    pthread_setname_np("app.work");
    bk_app_work((uint64_t)(uintptr_t)arg);
    dispatch_group_leave(g_bk_work_running);
    return NULL;
}

uint32_t bk_work_started(void) { return g_bk_work_running != nil ? 1u : 0u; }

void bk_work_lane(uint64_t worker_box) {
    if (!g_bk_work_running || worker_box == 0) return;
    static uint32_t lanes = 0u; // main thread only
    if (++lanes == 32u) fprintf(stderr, "[BloodKit] Warning: the app has 32 worker lanes. Each keeps a thread until the app quits, so use a few fixed names.\n");
    dispatch_group_enter(g_bk_work_running);
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 8u << 20);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    pthread_attr_set_qos_class_np(&attr, QOS_CLASS_USER_INITIATED, 0);
    pthread_t t;
    if (pthread_create(&t, &attr, bk_work_thread, (void *)(uintptr_t)worker_box) != 0) {
        fprintf(stderr, "[BloodKit] The worker thread could not start.\n");
        dispatch_group_leave(g_bk_work_running);
    }
    pthread_attr_destroy(&attr);
}

void bk_work_start(uint64_t main_box, uint64_t worker_box) {
    if (g_bk_work_running || main_box == 0 || worker_box == 0) return;
    g_bk_work_running = dispatch_group_create();
    g_bk_work_box = main_box;
    bk_work_lane(worker_box);
}

uint64_t bk_work_box(void) { return g_bk_work_box; }

void bk_work_wake(void) {
    if (atomic_exchange(&g_bk_work_news, 1u) == 0u) bk_app_wake_window(0);
}

uint64_t bk_work_news(uint64_t other) {
    if (atomic_load(&g_bk_work_news) == 0u || g_bk_work_box == 0) return 0;
    if (other != 0) {
        bk_app_wake_window(other);
        return 0;
    }
    // Before the queue is read: a message that comes in from here on asks for a turn of its own
    atomic_store(&g_bk_work_news, 0u);
    return g_bk_work_box;
}

uint64_t bk_work_stop(void) {
    uint64_t box = g_bk_work_box;
    g_bk_work_box = 0;
    return box;
}

void bk_work_wait(uint32_t ms) {
    if (g_bk_work_running) dispatch_group_wait(g_bk_work_running, dispatch_time(DISPATCH_TIME_NOW, (int64_t)ms * NSEC_PER_MSEC));
}

void bk_async_test_enqueue_panel(uint64_t handle, uint32_t request_id, uint32_t confirmed,
                                 const uint8_t *nul_sep_paths, size_t total_len) {
    @autoreleasepool {
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        if (nul_sep_paths && total_len > 0) {
            size_t start = 0;
            for (size_t i = 0; i <= total_len; i++) {
                if (i == total_len || nul_sep_paths[i] == 0u) {
                    if (i > start) {
                        NSString *s = [[NSString alloc] initWithBytes:nul_sep_paths + start
                                                               length:(i - start)
                                                             encoding:NSUTF8StringEncoding];
                        if (s) [paths addObject:s];
                    }
                    start = i + 1;
                }
            }
        }
        bk_async_enqueue_panel_paths(handle, request_id, confirmed, paths);
    }
}

// Blood tells C code nothing about the build, but it strips a release executable of its own symbols and leaves them in
// what `blood run` and `blood build --dev` make. The phone scripts only make release builds.
static BOOL bk_is_dev_build(void) {
#if TARGET_OS_OSX
    static BOOL dev = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const struct mach_header_64 *mh = (const struct mach_header_64 *)_dyld_get_image_header(0);
        const struct load_command *lc = (const struct load_command *)(mh + 1);
        for (uint32_t i = 0; mh->magic == MH_MAGIC_64 && i < mh->ncmds; i++) {
            if (lc->cmd == LC_DYSYMTAB) dev = ((const struct dysymtab_command *)lc)->nlocalsym > 0u;
            lc = (const struct load_command *)((const uint8_t *)lc + lc->cmdsize);
        }
    });
    return dev;
#else
    return NO;
#endif
}

uint32_t bk_dev_warn(const uint8_t *text, size_t len) {
    if (!bk_is_dev_build()) return 0u;
    if (!text || len == 0) return 1u;
    @autoreleasepool {
        static NSMutableSet<NSString *> *said;
        if (!said) said = [NSMutableSet set];
        NSString *s = [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding];
        if (s && ![said containsObject:s]) {
            [said addObject:s];
            fprintf(stderr, "[BloodKit] Warning: %s\n", s.UTF8String);
        }
    }
    return 1u;
}
