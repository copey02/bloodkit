// BloodKit Native Apple Networking (Shared macOS + iOS)
// Real NSURLSession + persistent on-disk NSURLCache (ATS, system proxies, VPN, HTTP/2 & HTTP/3,
// offline cache policies, headers, body/file streaming, progress, and cancellation).
// Compiles cleanly with -std=c23 -fobjc-arc -O2 -Wall -Wextra -Werror on macOS, iOS Sim & iOS Device.

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#include <errno.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "bloodkit_abi.h"
#include "bloodkit_internal.h"

extern void bk_app_wake(void);

@interface BKNetEntry : NSObject
@property (nonatomic, assign) uint32_t reqId;
@property (nonatomic, assign) uint64_t winHandle;
@property (nonatomic, strong) NSURLSessionTask *task;
@property (nonatomic, copy) NSString *outFilePath;
@property (nonatomic, assign) uint32_t state;
@property (nonatomic, assign) BOOL downloadCommitting;
@property (nonatomic, assign) uint32_t statusCode;
@property (nonatomic, assign) int64_t bytesReceived;
@property (nonatomic, assign) int64_t bytesExpected;
@property (nonatomic, strong) NSMutableData *bodyData;
@property (nonatomic, strong) NSData *headersData;
@property (nonatomic, strong) NSData *errorData;
@property (nonatomic, assign) uint32_t fromCache;
@property (nonatomic, assign) double lastProgressPush;
@end

@implementation BKNetEntry
@end

@interface BKNetSessionDelegate : NSObject <NSURLSessionDataDelegate, NSURLSessionDownloadDelegate>
@end

static NSObject *g_net_lock = nil;
static NSURLSession *g_net_session = nil;
static BKNetSessionDelegate *g_net_delegate = nil;
static NSURLCache *g_net_cache = nil;
static NSMutableDictionary<NSNumber *, BKNetEntry *> *g_net_by_id = nil;
static NSMutableDictionary<NSNumber *, BKNetEntry *> *g_net_by_task = nil;
static uint32_t g_net_next_id = 1u;
static NSUInteger g_net_cache_mem_bytes = 20u * 1024u * 1024u;
static NSUInteger g_net_cache_disk_bytes = 100u * 1024u * 1024u;

static NSURL *bk_net_cache_dir_url(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *caches = [[fm URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask] firstObject];
    if (!caches) return nil;
    NSURL *dir = [caches URLByAppendingPathComponent:@"BloodKitURLCache" isDirectory:YES];
    [fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static void bk_net_ensure_init(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_net_lock = [[NSObject alloc] init];
        g_net_by_id = [NSMutableDictionary dictionary];
        g_net_by_task = [NSMutableDictionary dictionary];
        g_net_delegate = [[BKNetSessionDelegate alloc] init];
    });
    @synchronized(g_net_lock) {
        if (!g_net_cache) {
            NSURL *dir = bk_net_cache_dir_url();
            g_net_cache = [[NSURLCache alloc] initWithMemoryCapacity:g_net_cache_mem_bytes
                                                        diskCapacity:g_net_cache_disk_bytes
                                                        directoryURL:dir];
        }
        if (!g_net_session) {
            NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
            cfg.URLCache = g_net_cache;
            cfg.requestCachePolicy = NSURLRequestUseProtocolCachePolicy;
            cfg.HTTPShouldSetCookies = YES;
            cfg.waitsForConnectivity = NO;
            NSOperationQueue *q = [[NSOperationQueue alloc] init];
            q.maxConcurrentOperationCount = 1;
            q.name = @"dev.bloodkit.net";
            g_net_session = [NSURLSession sessionWithConfiguration:cfg delegate:g_net_delegate delegateQueue:q];
        }
    }
}

static void bk_net_push_event(uint64_t win_handle, BkEvent ev) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (win_handle != 0) {
            BkWindowSlot *slot = bk_slot_get(win_handle);
            if (slot) {
                bk_slot_push_event(slot, ev);
            }
        }
        bk_app_wake();
    });
}

static NSData *bk_net_format_headers(NSHTTPURLResponse *resp) {
    if (!resp || ![resp isKindOfClass:[NSHTTPURLResponse class]]) return nil;
    NSDictionary *all = resp.allHeaderFields;
    if (!all || all.count == 0) return nil;
    NSArray *keys = [all.allKeys sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)];
    NSMutableString *out = [NSMutableString string];
    for (id k in keys) {
        id v = all[k];
        if (!k || !v) continue;
        [out appendFormat:@"%@: %@\n", k, v];
    }
    return [out dataUsingEncoding:NSUTF8StringEncoding];
}

// Progress can report HTTP metadata, but only a final download response
// decides whether the file may be installed. Data tasks keep their bodies.
static void bk_net_record_response(BKNetEntry *entry, NSURLResponse *response, BOOL final) {
    if (![response isKindOfClass:[NSHTTPURLResponse class]]) return;
    NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
    entry.statusCode = (uint32_t)http.statusCode;
    if (final || !entry.headersData) entry.headersData = bk_net_format_headers(http);
    if (final && entry.outFilePath.length && entry.state == BK_NET_RUNNING &&
        (http.statusCode < 200 || http.statusCode >= 300)) {
        entry.state = BK_NET_FAILED;
        NSString *msg = [NSString stringWithFormat:@"HTTP %ld", (long)http.statusCode];
        entry.errorData = [msg dataUsingEncoding:NSUTF8StringEncoding];
    }
}

static void bk_net_maybe_push_progress(BKNetEntry *entry, BOOL force) {
    if (!entry) return;
    double now = CACurrentMediaTime();
    if (!force && (now - entry.lastProgressPush) < 0.05) return;
    entry.lastProgressPush = now;
    BkEvent ev = {0};
    ev.kind = BK_EV_NET_PROGRESS;
    ev.a = entry.reqId;
    ev.b = entry.statusCode;
    float prog = -1.0f;
    if (entry.bytesExpected > 0) {
        prog = (float)((double)entry.bytesReceived / (double)entry.bytesExpected);
        if (prog < 0.0f) prog = 0.0f;
        if (prog > 1.0f) prog = 1.0f;
    }
    ev.x = prog;
    ev.dx = (float)entry.bytesReceived;
    ev.dy = (float)entry.bytesExpected;
    bk_net_push_event(entry.winHandle, ev);
}

// Inspect the entry rename would replace, without following a final symlink.
static NSString *bk_net_destination_error(NSURL *destination) {
    const char *path = destination.fileSystemRepresentation;
    struct stat st;
    if (!path) return @"Invalid download destination";
    if (lstat(path, &st) != 0) {
        if (errno == ENOENT) return nil;
        return [NSString stringWithFormat:@"Cannot inspect download destination: %s", strerror(errno)];
    }
    if (S_ISLNK(st.st_mode)) return @"Download destination is a symbolic link";
    if (S_ISDIR(st.st_mode)) return @"Download destination is a directory";
    if (!S_ISREG(st.st_mode)) return @"Download destination is not a regular file";
    return nil;
}

static NSString *bk_net_commit_download(NSURL *staged, NSURL *destination) {
    NSString *failure = bk_net_destination_error(destination);
    if (failure) return failure;
    // The kernel refuses to rename a file over a directory (EISDIR). For FIFOs,
    // sockets and symlinks, lstat is best effort if the entry changes before rename.
    if (rename(staged.fileSystemRepresentation, destination.fileSystemRepresentation) == 0) return nil;
    if (errno == EISDIR) return @"Download destination is a directory";
    return [NSString stringWithFormat:@"Cannot install download: %s", strerror(errno)];
}

@implementation BKNetSessionDelegate

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    (void)session;
    @synchronized(g_net_lock) {
        BKNetEntry *entry = g_net_by_task[@(dataTask.taskIdentifier)];
        if (entry) {
            bk_net_record_response(entry, response, NO);
            entry.bytesExpected = response.expectedContentLength;
        }
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    (void)session;
    if (!data || data.length == 0) return;
    @synchronized(g_net_lock) {
        BKNetEntry *entry = g_net_by_task[@(dataTask.taskIdentifier)];
        if (entry && entry.state == BK_NET_RUNNING) {
            if (!entry.bodyData) {
                NSUInteger cap = (entry.bytesExpected > 0 && entry.bytesExpected < (int64_t)(32 * 1024 * 1024))
                    ? (NSUInteger)entry.bytesExpected : 4096u;
                entry.bodyData = [NSMutableData dataWithCapacity:cap];
            }
            [entry.bodyData appendData:data];
            entry.bytesReceived = (int64_t)entry.bodyData.length;
            bk_net_maybe_push_progress(entry, NO);
        }
    }
}

- (void)URLSession:(NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
      didWriteData:(int64_t)bytesWritten
 totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    (void)session; (void)bytesWritten;
    NSNumber *key = @(downloadTask.taskIdentifier);
    NSURLResponse *response = downloadTask.response;
    @synchronized(g_net_lock) {
        BKNetEntry *entry = g_net_by_task[key];
        if (entry && entry.state == BK_NET_RUNNING && !entry.downloadCommitting) {
            bk_net_record_response(entry, response, NO);
            entry.bytesReceived = totalBytesWritten;
            entry.bytesExpected = totalBytesExpectedToWrite;
            bk_net_maybe_push_progress(entry, NO);
        }
    }
}

- (void)URLSession:(NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
didFinishDownloadingToURL:(NSURL *)location {
    (void)session;
    NSNumber *key = @(downloadTask.taskIdentifier);
    NSURLResponse *response = downloadTask.response;
    BKNetEntry *entry;
    NSURL *temporary = location;
    @try {
        @synchronized(g_net_lock) {
            entry = g_net_by_task[key];
            if (!entry || entry.downloadCommitting) return;
            bk_net_record_response(entry, response, YES);
            if (entry.state != BK_NET_RUNNING) return;
        }
        NSString *dstPath = entry.outFilePath;
        if (!dstPath.length || !location) return;
        NSURL *dstUrl = [NSURL fileURLWithPath:dstPath isDirectory:NO];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *failure = [dstPath hasSuffix:@"/"] ? @"Download destination is a directory path" :
            bk_net_destination_error(dstUrl);
        NSURL *parent = [dstUrl URLByDeletingLastPathComponent];
        if (!failure && ![fm fileExistsAtPath:dstPath]) {
            @synchronized(g_net_lock) {
                if (g_net_by_task[key] != entry || entry.state != BK_NET_RUNNING) return;
            }
            // The move below reports a missing or inaccessible parent.
            [fm createDirectoryAtURL:parent withIntermediateDirectories:YES attributes:nil error:nil];
        }

        // Don't start a potentially cross-volume move if cancellation won
        // during the destination lookup or directory creation.
        @synchronized(g_net_lock) {
            if (g_net_by_task[key] != entry || entry.state != BK_NET_RUNNING) return;
        }
        if (!failure) {
            NSString *name = [@".bk-download-" stringByAppendingString:NSUUID.UUID.UUIDString];
            NSURL *staged = [parent URLByAppendingPathComponent:name isDirectory:NO];
            NSError *error = nil;
            if ([fm moveItemAtURL:location toURL:staged error:&error]) {
                temporary = staged;
            } else {
                failure = error.localizedDescription ?: @"Cannot stage download";
            }
        }

        // Cancel or release can win during preparation. Claim only the final
        // rename under the lock and leave filesystem I/O outside it.
        @synchronized(g_net_lock) {
            if (g_net_by_task[key] != entry || entry.state != BK_NET_RUNNING || entry.downloadCommitting) return;
            entry.downloadCommitting = YES;
        }
        if (!failure) {
            failure = bk_net_commit_download(temporary, dstUrl);
            if (!failure) temporary = nil;
        }
        int64_t size = failure ? 0 : (int64_t)[[fm attributesOfItemAtPath:dstPath error:nil] fileSize];
        @synchronized(g_net_lock) {
            if (g_net_by_task[key] != entry || entry.state != BK_NET_RUNNING) return;
            if (failure) {
                entry.errorData = [failure dataUsingEncoding:NSUTF8StringEncoding];
                entry.state = BK_NET_FAILED;
            } else {
                entry.bytesReceived = size;
                if (entry.bytesExpected < 0) entry.bytesExpected = size;
            }
        }
    } @finally {
        if (temporary) unlink(temporary.fileSystemRepresentation);
    }
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)metrics {
    (void)session;
    NSURLSessionTaskTransactionMetrics *last = metrics.transactionMetrics.lastObject;
    if (!last) return;
    BOOL fromCache = (last.resourceFetchType == NSURLSessionTaskMetricsResourceFetchTypeLocalCache);
    @synchronized(g_net_lock) {
        BKNetEntry *entry = g_net_by_task[@(task.taskIdentifier)];
        if (entry && fromCache) {
            entry.fromCache = 1u;
        }
    }
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    (void)session;
    BkEvent doneEv = {0};
    uint64_t winH = 0;
    NSNumber *key = @(task.taskIdentifier);
    NSURLResponse *response = task.response;
    @synchronized(g_net_lock) {
        BKNetEntry *entry = g_net_by_task[key];
        if (!entry) return;
        [g_net_by_task removeObjectForKey:key];

        // A finish callback may already have failed the download. Otherwise
        // handle a final HTTP response even when no file callback arrived.
        if (entry.state == BK_NET_RUNNING && !entry.downloadCommitting &&
            [error.domain isEqualToString:NSURLErrorDomain] && error.code == NSURLErrorCancelled) {
            entry.state = BK_NET_CANCELLED;
        }
        if (entry.state != BK_NET_FAILED && !entry.downloadCommitting) {
            bk_net_record_response(entry, response, YES);
        }
        if (entry.state == BK_NET_RUNNING) {
            if (error) {
                entry.state = BK_NET_FAILED;
                NSString *msg = error.localizedDescription ?: @"Network request failed";
                entry.errorData = [msg dataUsingEncoding:NSUTF8StringEncoding];
            } else {
                entry.state = BK_NET_DONE;
            }
        }
        entry.task = nil;
        winH = entry.winHandle;
        doneEv.kind = BK_EV_NET_DONE;
        doneEv.a = entry.reqId;
        doneEv.b = entry.statusCode;
        doneEv.c = entry.state;
        doneEv.dx = (float)entry.bytesReceived;
        doneEv.dy = (float)entry.bytesExpected;
    }
    bk_net_push_event(winH, doneEv);
}

@end

// ----------------------------------------------------------------------------
// C ABI Entrypoints
// ----------------------------------------------------------------------------

void bk_net_cache_configure(uint32_t mem_mb, uint32_t disk_mb) {
    bk_net_ensure_init();
    @synchronized(g_net_lock) {
        g_net_cache_mem_bytes = (NSUInteger)mem_mb * 1024u * 1024u;
        g_net_cache_disk_bytes = (NSUInteger)disk_mb * 1024u * 1024u;
        if (g_net_cache) {
            g_net_cache.memoryCapacity = g_net_cache_mem_bytes;
            g_net_cache.diskCapacity = g_net_cache_disk_bytes;
        }
    }
}

void bk_net_cache_clear(void) {
    bk_net_ensure_init();
    @synchronized(g_net_lock) {
        if (g_net_cache) {
            [g_net_cache removeAllCachedResponses];
        }
    }
}

static NSURLRequestCachePolicy bk_map_cache_policy(uint32_t p) {
    if (p == BK_NET_CACHE_RELOAD) return NSURLRequestReloadIgnoringLocalCacheData;
    if (p == BK_NET_CACHE_ELSE_LOAD) return NSURLRequestReturnCacheDataElseLoad;
    if (p == BK_NET_CACHE_ONLY) return NSURLRequestReturnCacheDataDontLoad;
    return NSURLRequestUseProtocolCachePolicy;
}

uint32_t bk_net_start(uint64_t win_handle,
                      const uint8_t *method, size_t method_len,
                      const uint8_t *url, size_t url_len,
                      const uint8_t *headers, size_t headers_len,
                      const uint8_t *body, size_t body_len,
                      const uint8_t *out_file, size_t out_file_len,
                      uint32_t cache_policy,
                      float timeout_s) {
    if (!url || url_len == 0) return 0u;
    if (!body && body_len > 0) return 0u;
    @autoreleasepool {
        NSString *outPath = nil;
        if (out_file_len > 0) {
            if (!out_file || memchr(out_file, 0, out_file_len)) return 0u;
            outPath = [[NSString alloc] initWithBytes:out_file length:out_file_len encoding:NSUTF8StringEncoding];
            if (!outPath.length) return 0u;
        }

        NSString *urlStr = [[NSString alloc] initWithBytes:url length:url_len encoding:NSUTF8StringEncoding];
        NSURL *nsUrl = urlStr ? [NSURL URLWithString:urlStr] : nil;
        // Foundation also accepts relative references. A standalone request needs a scheme,
        // and HTTP(S) needs a host. Local schemes such as data: and file: can omit it.
        NSString *scheme = nsUrl.scheme.lowercaseString;
        if (!scheme.length) return 0u;
        if (([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) && !nsUrl.host.length) return 0u;
        bk_net_ensure_init();

        NSString *meth = (method && method_len > 0)
            ? [[NSString alloc] initWithBytes:method length:method_len encoding:NSUTF8StringEncoding]
            : @"GET";
        if (!meth || meth.length == 0) meth = @"GET";

        NSTimeInterval timeout = (timeout_s > 0.1f) ? (NSTimeInterval)timeout_s : 30.0;
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:nsUrl
                                                           cachePolicy:bk_map_cache_policy(cache_policy)
                                                       timeoutInterval:timeout];
        req.HTTPMethod = meth;

        if (headers && headers_len > 0) {
            NSString *hstr = [[NSString alloc] initWithBytes:headers length:headers_len encoding:NSUTF8StringEncoding];
            if (hstr) {
                NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
                for (NSString *line in [hstr componentsSeparatedByString:@"\n"]) {
                    NSRange colon = [line rangeOfString:@":"];
                    if (colon.location == NSNotFound || colon.location == 0) continue;
                    NSString *name = [[line substringToIndex:colon.location] stringByTrimmingCharactersInSet:ws];
                    NSString *val = [[line substringFromIndex:(colon.location + 1)] stringByTrimmingCharactersInSet:ws];
                    if (name.length > 0) {
                        [req setValue:val forHTTPHeaderField:name];
                    }
                }
            }
        }
        if (body_len > 0) {
            req.HTTPBody = [NSData dataWithBytes:body length:body_len];
        }

        BKNetEntry *entry = [[BKNetEntry alloc] init];
        entry.winHandle = win_handle;
        entry.outFilePath = outPath;
        entry.state = BK_NET_RUNNING;
        entry.bytesExpected = -1;

        NSURLSessionTask *task = nil;
        uint32_t reqId = 0u;
        @synchronized(g_net_lock) {
            reqId = g_net_next_id++;
            if (reqId == 0u) reqId = g_net_next_id++;
            entry.reqId = reqId;
            if (out_file_len > 0) {
                task = [g_net_session downloadTaskWithRequest:req];
            } else {
                task = [g_net_session dataTaskWithRequest:req];
            }
            entry.task = task;
            g_net_by_id[@(reqId)] = entry;
            g_net_by_task[@(task.taskIdentifier)] = entry;
        }
        [task resume];
        return reqId;
    }
}

uint32_t bk_net_status(uint32_t req_id, BkNetStatus *out_status) {
    if (!out_status) return 0u;
    memset(out_status, 0, sizeof(BkNetStatus));
    if (req_id == 0u || !g_net_lock) return 0u;
    @synchronized(g_net_lock) {
        BKNetEntry *entry = g_net_by_id[@(req_id)];
        if (!entry) return 0u;
        out_status->state = entry.state;
        out_status->status_code = entry.statusCode;
        out_status->bytes_received = entry.bytesReceived;
        out_status->bytes_expected = entry.bytesExpected;
        // Only buffered bytes are readable through bk_net_read_body.
        out_status->body_len = (uint32_t)MIN(entry.bodyData.length, (NSUInteger)UINT32_MAX);
        out_status->headers_len = entry.headersData ? (uint32_t)entry.headersData.length : 0u;
        out_status->error_len = entry.errorData ? (uint32_t)entry.errorData.length : 0u;
        out_status->from_cache = entry.fromCache;
        return 1u;
    }
}

static uint32_t bk_net_copy_data(NSData *d, uint8_t *out_buf, size_t cap) {
    if (!d || d.length == 0) return 0u;
    size_t full = (size_t)d.length;
    if (full > (size_t)UINT32_MAX) full = (size_t)UINT32_MAX;
    if (out_buf && cap > 0) {
        size_t n = full < cap ? full : cap;
        memcpy(out_buf, d.bytes, n);
    }
    return (uint32_t)full;
}

uint32_t bk_net_read_body(uint32_t req_id, uint8_t *out_buf, size_t cap) {
    if (req_id == 0u || !g_net_lock) return 0u;
    @synchronized(g_net_lock) {
        BKNetEntry *entry = g_net_by_id[@(req_id)];
        return entry ? bk_net_copy_data(entry.bodyData, out_buf, cap) : 0u;
    }
}

uint32_t bk_net_read_headers(uint32_t req_id, uint8_t *out_buf, size_t cap) {
    if (req_id == 0u || !g_net_lock) return 0u;
    @synchronized(g_net_lock) {
        BKNetEntry *entry = g_net_by_id[@(req_id)];
        return entry ? bk_net_copy_data(entry.headersData, out_buf, cap) : 0u;
    }
}

uint32_t bk_net_read_error(uint32_t req_id, uint8_t *out_buf, size_t cap) {
    if (req_id == 0u || !g_net_lock) return 0u;
    @synchronized(g_net_lock) {
        BKNetEntry *entry = g_net_by_id[@(req_id)];
        return entry ? bk_net_copy_data(entry.errorData, out_buf, cap) : 0u;
    }
}

void bk_net_cancel(uint32_t req_id) {
    if (req_id == 0u || !g_net_lock) return;
    NSURLSessionTask *toCancel = nil;
    @synchronized(g_net_lock) {
        BKNetEntry *entry = g_net_by_id[@(req_id)];
        if (entry && entry.state == BK_NET_RUNNING && !entry.downloadCommitting) {
            entry.state = BK_NET_CANCELLED;
            toCancel = entry.task;
        }
    }
    if (toCancel) [toCancel cancel];
}

/// For a window that closes: a running request still finishes (it may be saving something), then nothing of it is kept.
void bk_net_abandon(uint32_t req_id) {
    if (req_id == 0u || !g_net_lock) return;
    @synchronized(g_net_lock) {
        [g_net_by_id removeObjectForKey:@(req_id)]; // g_net_by_task has it until it is done
    }
}

void bk_net_release(uint32_t req_id) {
    if (req_id == 0u || !g_net_lock) return;
    NSURLSessionTask *toCancel = nil;
    @synchronized(g_net_lock) {
        BKNetEntry *entry = g_net_by_id[@(req_id)];
        if (entry) {
            if (entry.state == BK_NET_RUNNING && !entry.downloadCommitting && entry.task) {
                toCancel = entry.task;
            }
            if (entry.task) {
                [g_net_by_task removeObjectForKey:@(entry.task.taskIdentifier)];
            }
            [g_net_by_id removeObjectForKey:@(req_id)];
        }
    }
    if (toCancel) [toCancel cancel];
}
