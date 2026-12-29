
// ----------------------------------------------------------------------------
// Atomic App Data Storage (Application Support)
// ----------------------------------------------------------------------------

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

static NSURL *bk_app_data_url_for_name(const uint8_t *name, size_t name_len) {
    if (!name || name_len == 0 || memchr(name, 0, name_len)) return nil;
    NSString *raw = [[NSString alloc] initWithBytes:name length:name_len encoding:NSUTF8StringEncoding];
    if (!raw || raw.length == 0) return nil;
    if ([raw hasPrefix:@"/"]) return [NSURL fileURLWithPath:raw];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *clean = [raw lastPathComponent];
    if (!clean || clean.length == 0 || [clean isEqualToString:@"."] || [clean isEqualToString:@".."]) return nil;
    NSURL *appSup = [[fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask] firstObject];
    NSString *sub = [[NSBundle mainBundle] bundleIdentifier];
    if (!sub || sub.length == 0) sub = [[NSProcessInfo processInfo] processName];
    if (!sub || sub.length == 0) sub = @"BloodKitApp";
    NSURL *base = appSup ? [appSup URLByAppendingPathComponent:sub isDirectory:YES] : nil;
    if (!base) return nil;
    return [base URLByAppendingPathComponent:clean isDirectory:NO];
}

// Migrate only named private stores. Never relocate an absolute document URL,
// overwrite a newer store, or redirect a failed write back into Files.
static NSURL *bk_data_store_url(const uint8_t *name, size_t len, BOOL reading) {
    (void)reading;
    NSURL *target = bk_app_data_url_for_name(name, len);
#if TARGET_OS_IPHONE
    if (!target || name[0] == '/') return target;
    NSFileManager *fm = NSFileManager.defaultManager;
    struct stat st;
    if (lstat(target.fileSystemRepresentation, &st) == 0 || errno != ENOENT) return target;
    NSURL *docs = [fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *old = [docs URLByAppendingPathComponent:target.lastPathComponent isDirectory:NO];
    if (!old || lstat(old.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode)) return target;
    // Both directories live in the same app container. RENAME_EXCL makes the move
    // atomic even if another reader migrates the same file at the same time.
    if ([fm createDirectoryAtURL:target.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil] &&
        renameatx_np(AT_FDCWD, old.fileSystemRepresentation, AT_FDCWD, target.fileSystemRepresentation, RENAME_EXCL) == 0) return target;
    if (reading && lstat(target.fileSystemRepresentation, &st) != 0 && errno == ENOENT) return old;
#endif
    return target;
}

uint32_t bk_exclude_from_backup(const uint8_t *path, size_t path_len) {
    @autoreleasepool {
        if (!path || !path_len || memchr(path, 0, path_len)) return 0;
        NSURL *url = bk_app_data_url_for_name(path, path_len);
        if (!url) return 0;
        // Setting the resource value follows a symbolic link, which can lead outside the app's storage.
        struct stat st;
        int result;
        do { result = lstat(url.fileSystemRepresentation, &st); } while (result < 0 && errno == EINTR);
        if (result < 0 || (!S_ISREG(st.st_mode) && !S_ISDIR(st.st_mode))) return 0;
        return [url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil] ? 1u : 0u;
    }
}

uint32_t bk_app_data_write(const uint8_t *name, size_t name_len, const uint8_t *data, size_t data_len) {
    // The legacy API treats a null buffer as an empty file.
    return bk_app_data_write_ex(name, name_len, data, data ? data_len : 0, NULL, 0, NULL) == BK_DATA_OK;
}

uint32_t bk_app_data_read(const uint8_t *name, size_t name_len, uint8_t *out_buf, size_t cap) {
    @autoreleasepool {
        NSURL *url = bk_data_store_url(name, name_len, YES);
        if (!url) return 0u;
        NSData *nsd = [NSData dataWithContentsOfURL:url options:0 error:nil];
        if (!nsd || nsd.length == 0) return 0u;
        size_t fullLen = (size_t)nsd.length;
        if (fullLen > (size_t)UINT32_MAX) fullLen = (size_t)UINT32_MAX;
        if (out_buf && cap > 0) {
            size_t n = fullLen < cap ? fullLen : cap;
            memcpy(out_buf, nsd.bytes, n);
        }
        return (uint32_t)fullLen;
    }
}

static void bk_data_error(NSString *message, uint8_t *buf, size_t cap, uint32_t *out_len) {
    NSUInteger written = 0;
    if (buf && cap) {
        [message getBytes:buf maxLength:MIN(cap, UINT32_MAX) usedLength:&written encoding:NSUTF8StringEncoding
                  options:0 range:NSMakeRange(0, message.length) remainingRange:NULL];
    }
    if (out_len) *out_len = (uint32_t)written;
}

static uint32_t bk_prepare_data_write(const uint8_t *name, size_t name_len, NSURL **target, NSString **message) {
    if (!name || !name_len || memchr(name, 0, name_len)) {
        *message = @"Invalid file name.";
        return BK_DATA_INVALID_NAME;
    }
    // Foundation can discard a trailing slash when constructing the file URL.
    if (name[name_len - 1] == '/') {
        *message = @"Specify a file name without a trailing slash.";
        return BK_DATA_ERROR;
    }
    NSURL *url = bk_data_store_url(name, name_len, NO);
    if (!url) {
        *message = @"Invalid file name.";
        return BK_DATA_INVALID_NAME;
    }

    // An atomic rename replaces the final directory entry, even when reads follow it.
    const char *path = url.fileSystemRepresentation;
    struct stat st;
    int result;
    do { result = lstat(path, &st); } while (result < 0 && errno == EINTR);
    if (result == 0) {
        if (!S_ISREG(st.st_mode)) {
            *message = @"Choose a regular file. Symbolic links and other file types cannot be replaced.";
            return BK_DATA_ERROR;
        }
    } else if (errno != ENOENT) {
        *message = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil].localizedDescription;
        return BK_DATA_ERROR;
    } else {
        NSError *error = nil;
        if (![NSFileManager.defaultManager createDirectoryAtURL:url.URLByDeletingLastPathComponent
                                   withIntermediateDirectories:YES attributes:nil error:&error]) {
            *message = error.localizedDescription ?: @"Cannot create the parent directory.";
            return BK_DATA_ERROR;
        }
    }
    *target = url;
    return BK_DATA_OK;
}

uint32_t bk_app_data_write_ex(const uint8_t *name, size_t name_len, const uint8_t *data, size_t data_len,
                              uint8_t *err_buf, size_t err_cap, uint32_t *out_err_len) {
    @autoreleasepool {
        if (out_err_len) *out_err_len = 0;
        NSURL *url = nil;
        NSString *message = nil;
        uint32_t status = bk_prepare_data_write(name, name_len, &url, &message);
        if (status != BK_DATA_OK) {
            bk_data_error(message, err_buf, err_cap, out_err_len);
            return status;
        }
        if (!data && data_len) {
            bk_data_error(@"Missing file contents.", err_buf, err_cap, out_err_len);
            return BK_DATA_ERROR;
        }
        NSData *bytes = [NSData dataWithBytes:data length:data_len];
        NSError *error = nil;
        if ([bytes writeToURL:url options:NSDataWritingAtomic error:&error]) return BK_DATA_OK;
        bk_data_error(error.localizedDescription ?: @"Cannot write file.", err_buf, err_cap, out_err_len);
        return BK_DATA_ERROR;
    }
}

static bool bk_publish_export(int dirfd, const struct stat *identity, const char *tmp,
                              NSURL *parent, NSString *leaf, uint8_t *out_path, size_t out_cap, uint32_t *out_path_len) {
    NSRange dot = [leaf rangeOfString:@"." options:NSBackwardsSearch];
    NSUInteger split = dot.location > 0 && dot.location < leaf.length - 1 ? dot.location : leaf.length;
    NSString *stem = [leaf substringToIndex:split], *suffix = [leaf substringFromIndex:split];
    for (unsigned i = 1; i <= 1000; ++i) {
        NSString *candidate = i == 1 ? leaf : [NSString stringWithFormat:@"%@ %u%@", stem, i, suffix];
        NSString *path = [parent.path stringByAppendingPathComponent:candidate];
        NSData *bytes = [path dataUsingEncoding:NSUTF8StringEncoding];
        if (!bytes.length || bytes.length > out_cap || bytes.length > UINT32_MAX) return false;

        // A receipt at the original path is meaningful only while it names the picked directory.
        struct stat current;
        if (stat(parent.fileSystemRepresentation, &current) || !S_ISDIR(current.st_mode) ||
            current.st_dev != identity->st_dev || current.st_ino != identity->st_ino) return false;
        if (renameatx_np(dirfd, tmp, dirfd, candidate.fileSystemRepresentation, RENAME_EXCL) == 0) {
            memcpy(out_path, bytes.bytes, bytes.length);
            *out_path_len = (uint32_t)bytes.length;
            return true;
        }
        if (errno != EEXIST) return false;
    }
    return false;
}

// A folder picker grants no permission to replace a file. Stage once, then let
// the filesystem arbitrate each name, including races with other exporters.
uint32_t bk_app_data_export_unique(const uint8_t *name, size_t name_len, const uint8_t *data, size_t data_len,
                                   uint8_t *out_path, size_t out_cap, uint32_t *out_path_len) {
    @autoreleasepool {
        if (out_path_len) *out_path_len = 0;
        if (!out_path || !out_path_len || (!data && data_len) || !name || !name_len ||
            name[name_len - 1] == '/' || memchr(name, 0, name_len)) return 0u;

        NSURL *url = bk_app_data_url_for_name(name, name_len);
        NSString *leaf = url.lastPathComponent;
        if (!leaf.length || [leaf isEqual:@"."] || [leaf isEqual:@".."]) return 0u;
        NSURL *parent = url.URLByDeletingLastPathComponent;
        // Only create the app's own storage directory. A picked folder must still exist.
        if (name[0] != '/' && ![NSFileManager.defaultManager createDirectoryAtURL:parent
                            withIntermediateDirectories:YES attributes:nil error:NULL]) return 0u;

        // Keep the staging file reachable for cleanup even if the folder moves during the write.
        int dirfd;
        do { dirfd = open(parent.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC); }
        while (dirfd < 0 && errno == EINTR);
        if (dirfd < 0) return 0u;
        struct stat identity;
        if (fstat(dirfd, &identity) != 0) {
            close(dirfd);
            return 0u;
        }
        NSString *tempName = [NSString stringWithFormat:@".bk_export_%@.tmp", NSUUID.UUID.UUIDString];
        const char *tmp = tempName.fileSystemRepresentation;
        int fd = openat(dirfd, tmp, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0644);
        if (fd < 0) {
            close(dirfd);
            return 0u;
        }
        size_t offset = 0;
        while (offset < data_len) {
            ssize_t n = write(fd, data + offset, MIN(data_len - offset, (size_t)INT_MAX));
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) break;
            offset += (size_t)n;
        }
        int synced;
        do { synced = fsync(fd); } while (synced < 0 && errno == EINTR);
        bool published = close(fd) == 0 && synced == 0 && offset == data_len &&
            bk_publish_export(dirfd, &identity, tmp, parent, leaf, out_path, out_cap, out_path_len);
        if (!published) {
            while (unlinkat(dirfd, tmp, 0) < 0 && errno == EINTR) {}
        }
        close(dirfd);
        return published ? 1u : 0u;
    }
}

// Size and read the same open file even if an atomic save replaces the path.
static int bk_data_read_fd(int fd, NSData **snapshot) {
    struct stat st;
    while (fstat(fd, &st) < 0) {
        if (errno != EINTR) return errno;
    }
    if (!S_ISREG(st.st_mode)) return S_ISDIR(st.st_mode) ? EISDIR : EINVAL;
    if ((uint64_t)st.st_size > UINT32_MAX) return EFBIG;

    NSMutableData *bytes = [NSMutableData dataWithCapacity:(NSUInteger)st.st_size];
    uint8_t chunk[16384];
    for (;;) {
        ssize_t n = read(fd, chunk, sizeof(chunk));
        if (n < 0) {
            if (errno == EINTR) continue;
            return errno;
        }
        if (!n) break;
        // A writer can grow the file after fstat. Never publish a truncated snapshot.
        if ((NSUInteger)n > UINT32_MAX - bytes.length) return EFBIG;
        [bytes appendBytes:chunk length:(NSUInteger)n];
    }
    *snapshot = bytes;
    return 0;
}

// Only token ownership changes under the lock. File I/O and potentially large copies stay outside.
static os_unfair_lock bk_data_lock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSNumber *, NSData *> *bk_data_snapshots;
static uint64_t bk_data_token;

uint64_t bk_app_data_read_begin(const uint8_t *name, size_t name_len, uint32_t *out_status, uint32_t *out_len,
                                uint8_t *err_buf, size_t err_cap, uint32_t *out_err_len) {
    @autoreleasepool {
        if (out_len) *out_len = 0;
        if (out_err_len) *out_err_len = 0;
        NSURL *url = name && !memchr(name, 0, name_len) ? bk_data_store_url(name, name_len, YES) : nil;
        if (!url) {
            if (out_status) *out_status = BK_DATA_INVALID_NAME;
            bk_data_error(@"Invalid file name.", err_buf, err_cap, out_err_len);
            return 0;
        }
        const char *path = url.fileSystemRepresentation;
        int fd;
        // A FIFO must not wait for a writer before we can check its type.
        do { fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK); } while (fd < 0 && errno == EINTR);
        NSData *bytes = nil;
        int code = fd < 0 ? errno : bk_data_read_fd(fd, &bytes);
        if (fd >= 0) close(fd);
        if (code) {
            if (code == ENOENT) {
                if (out_status) *out_status = BK_DATA_MISSING;
            } else {
                if (out_status) *out_status = BK_DATA_ERROR;
                NSError *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
                bk_data_error(error.localizedDescription, err_buf, err_cap, out_err_len);
            }
            return 0;
        }
        if (!bytes.length) {
            if (out_status) *out_status = BK_DATA_EMPTY;
            return 0;
        }
        os_unfair_lock_lock(&bk_data_lock);
        if (!bk_data_snapshots) bk_data_snapshots = [NSMutableDictionary new];
        do { ++bk_data_token; } while (!bk_data_token || bk_data_snapshots[@(bk_data_token)]);
        uint64_t token = bk_data_token;
        bk_data_snapshots[@(token)] = bytes;
        os_unfair_lock_unlock(&bk_data_lock);
        if (out_status) *out_status = BK_DATA_OK;
        if (out_len) *out_len = (uint32_t)bytes.length;
        return token;
    }
}

uint32_t bk_app_data_read_finish(uint64_t token, uint8_t *out_buf, size_t cap) {
    if (!token) return 0;
    @autoreleasepool {
        os_unfair_lock_lock(&bk_data_lock);
        NSData *bytes = bk_data_snapshots[@(token)];
        [bk_data_snapshots removeObjectForKey:@(token)];
        os_unfair_lock_unlock(&bk_data_lock);
        size_t n = out_buf ? MIN(bytes.length, cap) : 0;
        if (n) memcpy(out_buf, bytes.bytes, n);
        return (uint32_t)n;
    }
}

double bk_wall_clock_seconds(void) {
    return [[NSDate date] timeIntervalSince1970];
}

typedef struct {
    char code[16];
    uint8_t code_len;
    uint16_t data_len;
    uint8_t data[192];
} BkCurrencyCacheEntry;

static os_unfair_lock g_bk_curr_lock = OS_UNFAIR_LOCK_INIT;
static uint32_t g_bk_curr_locale_gen = 1u;
static uint32_t g_bk_curr_cache_gen = 0u;
static uint32_t g_bk_curr_cache_count = 0u;
static uint32_t g_bk_curr_cache_next = 0u;
static BOOL g_bk_curr_observer_added = NO;
static NSString *g_bk_curr_locale_id = nil;
static BkCurrencyCacheEntry g_bk_curr_cache[64];

static void bk_clock_currency_invalidate_locked(void) {
    g_bk_curr_locale_gen++;
    g_bk_curr_cache_count = 0u;
    g_bk_curr_cache_next = 0u;
}

uint32_t bk_clock_text(uint8_t *out_buf, size_t cap) {
    os_unfair_lock_lock(&g_bk_curr_lock);
    bk_clock_currency_invalidate_locked();
    os_unfair_lock_unlock(&g_bk_curr_lock);
    @autoreleasepool {
        NSMutableArray<NSString *> *a = [NSMutableArray array];
        NSDateFormatter *f = [[NSDateFormatter alloc] init];
        BOOL buddhist = [f.calendar.calendarIdentifier isEqualToString:NSCalendarIdentifierBuddhist];
        if (!buddhist) f.calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
        BOOL flexiblePeriod = NO, standaloneWeekday = NO;
        for (NSUInteger d = 0; d < 5; d++) {
            for (NSUInteger t = 0; t < 3; t++) {
                if (d == 0 && t == 0) continue;
                f.dateStyle = (NSDateFormatterStyle)d;
                f.timeStyle = (NSDateFormatterStyle)t;
                [a addObject:f.dateFormat];
                if (d == 0) flexiblePeriod = [f.dateFormat containsString:@"B"];
                if (d == 4) standaloneWeekday = [f.dateFormat containsString:@"cccc"];
            }
        }
        [a addObjectsFromArray:f.shortMonthSymbols];
        [a addObjectsFromArray:f.monthSymbols];
        [a addObjectsFromArray:standaloneWeekday ? f.standaloneWeekdaySymbols : f.weekdaySymbols];
        f.dateFormat = flexiblePeriod ? @"B" : @"a";
        f.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
        for (int h = 0; h < 24; h++) [a addObject:[f stringFromDate:[NSDate dateWithTimeIntervalSince1970:h * 3600.0]]];

        NSNumberFormatter *n = [[NSNumberFormatter alloc] init];
        n.numberStyle = NSNumberFormatterDecimalStyle;
        NSInteger minGroup = 1;
        if (@available(macOS 15.0, iOS 18.0, *)) minGroup = n.minimumGroupingDigits;
        NSMutableString *digits = [NSMutableString string];
        for (int i = 0; i < 10; i++) [digits appendString:[n stringFromNumber:@(i)]];
        [a addObjectsFromArray:@[n.decimalSeparator, n.groupingSeparator, n.minusSign, digits,
                                 @(n.groupingSize).stringValue, @(n.secondaryGroupingSize).stringValue, @(minGroup).stringValue,
                                 buddhist ? @"543" : @"0", f.eraSymbols.lastObject ?: @""]];

        // Plurals follow the last two digits, so -29 to 29 days cover every other count
        NSRelativeDateTimeFormatter *r = [[NSRelativeDateTimeFormatter alloc] init];
        r.dateTimeStyle = NSRelativeDateTimeFormatterStyleNamed;
        r.formattingContext = NSFormattingContextBeginningOfSentence;
        NSDateComponents *dc = [[NSDateComponents alloc] init];
        for (NSInteger d = -29; d <= 29; d++) {
            dc.day = d;
            [a addObject:[r localizedStringFromDateComponents:dc]];
        }

        NSData *utf8 = [[a componentsJoinedByString:@"|"] dataUsingEncoding:NSUTF8StringEncoding];
        if (out_buf && cap > 0) memcpy(out_buf, utf8.bytes, MIN((size_t)utf8.length, cap));
        return (uint32_t)utf8.length;
    }
}

uint32_t bk_clock_currency(const uint8_t *code, size_t code_len,
                           const uint8_t *locale_id, size_t locale_len,
                           uint8_t *out_buf, size_t cap) {
    char ucode[16];
    uint8_t ulen = 0u;
    if (code && code_len > 0) {
        size_t n = code_len < 15u ? code_len : 15u;
        for (size_t i = 0; i < n; i++) {
            uint8_t b = code[i];
            ucode[i] = (char)((b >= 'a' && b <= 'z') ? (b - 32u) : b);
        }
        ulen = (uint8_t)n;
    }
    ucode[ulen] = '\0';

    // Fast path for live current locale: pure C table lookup (~15 ns, zero ObjC/allocs)
    if (!locale_id || locale_len == 0) {
        os_unfair_lock_lock(&g_bk_curr_lock);
        if (g_bk_curr_cache_gen == g_bk_curr_locale_gen) {
            for (uint32_t i = 0; i < g_bk_curr_cache_count; i++) {
                const BkCurrencyCacheEntry *e = &g_bk_curr_cache[i];
                if (e->code_len == ulen && (ulen == 0u || memcmp(e->code, ucode, ulen) == 0)) {
                    uint32_t len = e->data_len;
                    if (out_buf && cap > 0) memcpy(out_buf, e->data, MIN((size_t)len, cap));
                    os_unfair_lock_unlock(&g_bk_curr_lock);
                    return len;
                }
            }
        }
        os_unfair_lock_unlock(&g_bk_curr_lock);
    }

    @autoreleasepool {
        NSLocale *loc = nil;
        BOOL useLiveCache = (!locale_id || locale_len == 0);
        if (useLiveCache) {
            loc = [NSLocale autoupdatingCurrentLocale];
            NSString *curId = loc.localeIdentifier ?: @"";
            os_unfair_lock_lock(&g_bk_curr_lock);
            if (!g_bk_curr_observer_added) {
                g_bk_curr_observer_added = YES;
                [[NSNotificationCenter defaultCenter]
                    addObserverForName:NSCurrentLocaleDidChangeNotification
                                object:nil
                                 queue:nil
                            usingBlock:^(NSNotification * _Nonnull note) {
                    (void)note;
                    os_unfair_lock_lock(&g_bk_curr_lock);
                    bk_clock_currency_invalidate_locked();
                    g_bk_curr_locale_id = nil;
                    os_unfair_lock_unlock(&g_bk_curr_lock);
                }];
            }
            if (!g_bk_curr_locale_id || ![g_bk_curr_locale_id isEqualToString:curId]) {
                bk_clock_currency_invalidate_locked();
                g_bk_curr_locale_id = [curId copy];
            }
            os_unfair_lock_unlock(&g_bk_curr_lock);
        } else {
            NSString *lid = [[NSString alloc] initWithBytes:locale_id length:locale_len encoding:NSUTF8StringEncoding];
            loc = [NSLocale localeWithLocaleIdentifier:lid];
        }

        NSNumberFormatter *cf = [[NSNumberFormatter alloc] init];
        cf.locale = loc;
        cf.numberStyle = NSNumberFormatterCurrencyStyle;
        if (ulen > 0u) {
            cf.currencyCode = [[NSString alloc] initWithBytes:ucode length:ulen encoding:NSASCIIStringEncoding];
        }

        NSNumberFormatter *dn = [[NSNumberFormatter alloc] init];
        dn.locale = loc;
        dn.numberStyle = NSNumberFormatterNoStyle;
        dn.usesGroupingSeparator = NO;
        NSMutableString *digits = [NSMutableString stringWithCapacity:20];
        NSString *d0 = @"0";
        NSString *d1 = @"1";
        for (int i = 0; i < 10; i++) {
            NSString *ds = [dn stringFromNumber:@(i)] ?: [NSString stringWithFormat:@"%d", i];
            if (i == 0) d0 = ds;
            if (i == 1) d1 = ds;
            [digits appendString:ds];
        }

        NSInteger decs = cf.maximumFractionDigits;
        if (decs < 0) decs = 0;
        if (decs > 6) decs = 6;
        NSString *cDecSep = cf.currencyDecimalSeparator.length > 0 ? cf.currencyDecimalSeparator : (cf.decimalSeparator ?: @".");
        NSString *cGrpSep = cf.currencyGroupingSeparator.length > 0 ? cf.currencyGroupingSeparator : (cf.groupingSeparator ?: @",");
        NSInteger minGroup = 1;
        if (@available(macOS 15.0, iOS 18.0, *)) minGroup = cf.minimumGroupingDigits;

        // Extract effective affixes from formatted +1 and -1 so ICU currency spacing (e.g. U+00A0)
        // and sign placement (e.g. fr_CH "CHF\u{00A0}-") match NSNumberFormatter identically.
        NSMutableString *body1 = [NSMutableString stringWithString:d1];
        if (decs > 0) {
            [body1 appendString:cDecSep];
            for (NSInteger i = 0; i < decs; i++) [body1 appendString:d0];
        }
        NSString *sPos = [cf stringFromNumber:@(1.0)] ?: body1;
        NSString *sNeg = [cf stringFromNumber:@(-1.0)] ?: [NSString stringWithFormat:@"-%@", body1];
        NSString *posPre = cf.positivePrefix ?: @"";
        NSString *posSuf = cf.positiveSuffix ?: @"";
        NSRange rPos = [sPos rangeOfString:body1];
        if (rPos.location != NSNotFound) {
            posPre = [sPos substringToIndex:rPos.location];
            posSuf = [sPos substringFromIndex:NSMaxRange(rPos)];
        }
        NSString *negPre = cf.negativePrefix ?: @"-";
        NSString *negSuf = cf.negativeSuffix ?: @"";
        NSRange rNeg = [sNeg rangeOfString:body1];
        if (rNeg.location != NSNotFound) {
            negPre = [sNeg substringToIndex:rNeg.location];
            negSuf = [sNeg substringFromIndex:NSMaxRange(rNeg)];
        }

        NSArray<NSString *> *parts = @[
            posPre, posSuf, negPre, negSuf,
            @(decs).stringValue,
            cDecSep, cGrpSep,
            @(cf.groupingSize).stringValue,
            @(cf.secondaryGroupingSize).stringValue,
            @(minGroup).stringValue,
            digits,
        ];
        NSData *utf8 = [[parts componentsJoinedByString:@"\x1F"] dataUsingEncoding:NSUTF8StringEncoding];
        uint32_t outLen = (uint32_t)utf8.length;

        if (useLiveCache && outLen <= sizeof(g_bk_curr_cache[0].data)) {
            os_unfair_lock_lock(&g_bk_curr_lock);
            if (g_bk_curr_cache_gen != g_bk_curr_locale_gen) {
                g_bk_curr_cache_gen = g_bk_curr_locale_gen;
                g_bk_curr_cache_count = 0u;
                g_bk_curr_cache_next = 0u;
            }
            uint32_t slot = g_bk_curr_cache_count;
            for (uint32_t i = 0; i < g_bk_curr_cache_count; i++) {
                if (g_bk_curr_cache[i].code_len == ulen &&
                    (ulen == 0u || memcmp(g_bk_curr_cache[i].code, ucode, ulen) == 0)) {
                    slot = i;
                    break;
                }
            }
            if (slot == g_bk_curr_cache_count) {
                if (g_bk_curr_cache_count < 64u) {
                    slot = g_bk_curr_cache_count++;
                } else {
                    slot = g_bk_curr_cache_next;
                    g_bk_curr_cache_next = (g_bk_curr_cache_next + 1u) % 64u;
                }
            }
            BkCurrencyCacheEntry *e = &g_bk_curr_cache[slot];
            e->code_len = ulen;
            if (ulen > 0u) memcpy(e->code, ucode, ulen);
            e->data_len = (uint16_t)outLen;
            if (outLen > 0u) memcpy(e->data, utf8.bytes, outLen);
            os_unfair_lock_unlock(&g_bk_curr_lock);
        }

        if (out_buf && cap > 0 && outLen > 0u) {
            memcpy(out_buf, utf8.bytes, MIN((size_t)outLen, cap));
        }
        return outLen;
    }
}

uint32_t bk_clock_zone(int64_t *out_pairs, size_t cap) {
    @autoreleasepool {
        NSTimeZone *z = [NSTimeZone localTimeZone];
        NSDate *at = [NSDate dateWithTimeIntervalSince1970:-2208988800.0]; // 1900
        size_t n = 0;
        while (at && at.timeIntervalSince1970 < 4133980800.0 && n + 2 <= cap) { // 2101
            out_pairs[n++] = (int64_t)at.timeIntervalSince1970;
            out_pairs[n++] = (int64_t)[z secondsFromGMTForDate:at];
            at = [z nextDaylightSavingTimeTransitionAfterDate:at];
        }
        return (uint32_t)n;
    }
}

uint32_t bk_launch_args_copy(uint8_t *out_buf, size_t cap) {
    @autoreleasepool {
        NSArray<NSString *> *args = [[NSProcessInfo processInfo] arguments];
        if (!args || args.count <= 1) return 0u;
        NSMutableData *buf = [NSMutableData data];
        const uint8_t sep = 0x1Fu;
        for (NSUInteger i = 1; i < args.count; i++) {
            if (i > 1) [buf appendBytes:&sep length:1];
            NSData *d = [args[i] dataUsingEncoding:NSUTF8StringEncoding];
            if (d.length > 0) [buf appendData:d];
        }
        size_t fullLen = (size_t)buf.length;
        if (fullLen > (size_t)UINT32_MAX) fullLen = (size_t)UINT32_MAX;
        if (out_buf && cap > 0 && fullLen > 0) {
            size_t n = fullLen < cap ? fullLen : cap;
            memcpy(out_buf, buf.bytes, n);
        }
        return (uint32_t)fullLen;
    }
}

uint32_t bk_local_date_parts(double unix_s, BkLocalDateParts *out_parts) {
    if (!out_parts) return 0u;
    memset(out_parts, 0, sizeof(BkLocalDateParts));
    @autoreleasepool {
        NSDate *date = (unix_s == 0.0) ? [NSDate date] : [NSDate dateWithTimeIntervalSince1970:unix_s];
        NSCalendar *cal = [NSCalendar autoupdatingCurrentCalendar];
        NSTimeZone *tz = cal.timeZone ?: [NSTimeZone localTimeZone];
        NSCalendarUnit units = NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay |
                               NSCalendarUnitWeekday | NSCalendarUnitHour | NSCalendarUnitMinute |
                               NSCalendarUnitSecond;
        NSDateComponents *dc = [cal components:units fromDate:date];
        out_parts->year = (int32_t)dc.year;
        out_parts->month = (int32_t)dc.month;
        out_parts->day = (int32_t)dc.day;
        out_parts->weekday = (int32_t)dc.weekday;
        out_parts->hour = (int32_t)dc.hour;
        out_parts->minute = (int32_t)dc.minute;
        out_parts->second = (int32_t)dc.second;
        out_parts->tz_offset_min = (int32_t)([tz secondsFromGMTForDate:date] / 60);
        return 1u;
    }
}

static NSDateFormatterStyle bk_date_fmt_style(uint32_t s) {
    switch (s) {
        case BK_DATE_FMT_SHORT:    return NSDateFormatterShortStyle;
        case BK_DATE_FMT_MEDIUM:   return NSDateFormatterMediumStyle;
        case BK_DATE_FMT_LONG:     return NSDateFormatterLongStyle;
        case BK_DATE_FMT_FULL:     return NSDateFormatterFullStyle;
        case BK_DATE_FMT_RELATIVE: return NSDateFormatterMediumStyle;
        default:                   return NSDateFormatterNoStyle;
    }
}

uint32_t bk_format_date(double unix_s, uint32_t date_style, uint32_t time_style, uint8_t *out_buf, size_t cap) {
    @autoreleasepool {
        NSDate *date = (unix_s == 0.0) ? [NSDate date] : [NSDate dateWithTimeIntervalSince1970:unix_s];
        NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
        fmt.locale = [NSLocale autoupdatingCurrentLocale];
        fmt.timeZone = [NSTimeZone localTimeZone];
        fmt.dateStyle = bk_date_fmt_style(date_style);
        fmt.timeStyle = bk_date_fmt_style(time_style);
        fmt.doesRelativeDateFormatting = (date_style == BK_DATE_FMT_RELATIVE);
        NSString *s = [fmt stringFromDate:date] ?: @"";
        NSData *utf8 = [s dataUsingEncoding:NSUTF8StringEncoding];
        size_t fullLen = (size_t)utf8.length;
        if (fullLen > (size_t)UINT32_MAX) fullLen = (size_t)UINT32_MAX;
        if (out_buf && cap > 0 && fullLen > 0) {
            size_t n = fullLen < cap ? fullLen : cap;
            memcpy(out_buf, utf8.bytes, n);
        }
        return (uint32_t)fullLen;
    }
}
uint32_t bk_format_number(double value, uint32_t decimals, uint32_t style, uint8_t *out_buf, size_t cap) {
    @autoreleasepool {
        NSNumberFormatter *fmt = [[NSNumberFormatter alloc] init];
        fmt.locale = [NSLocale autoupdatingCurrentLocale];
        switch (style) {
            case BK_NUM_FMT_INTEGER:
                fmt.numberStyle = NSNumberFormatterDecimalStyle;
                fmt.maximumFractionDigits = 0;
                fmt.minimumFractionDigits = 0;
                break;
            case BK_NUM_FMT_PERCENT:
                fmt.numberStyle = NSNumberFormatterPercentStyle;
                fmt.maximumFractionDigits = decimals;
                fmt.minimumFractionDigits = decimals;
                break;
            case BK_NUM_FMT_CURRENCY:
                fmt.numberStyle = NSNumberFormatterCurrencyStyle;
                break;
            default:
                fmt.numberStyle = NSNumberFormatterDecimalStyle;
                fmt.maximumFractionDigits = decimals;
                fmt.minimumFractionDigits = decimals;
                break;
        }
        NSString *s = [fmt stringFromNumber:@(value)] ?: @"";
        NSData *utf8 = [s dataUsingEncoding:NSUTF8StringEncoding];
        size_t fullLen = (size_t)utf8.length;
        if (fullLen > (size_t)UINT32_MAX) fullLen = (size_t)UINT32_MAX;
        if (out_buf && cap > 0 && fullLen > 0) {
            size_t n = fullLen < cap ? fullLen : cap;
            memcpy(out_buf, utf8.bytes, n);
        }
        return (uint32_t)fullLen;
    }
}
