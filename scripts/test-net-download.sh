#!/usr/bin/env bash
# Exercise local URLSession requests and synthetic download delegate scenarios.
set -euo pipefail
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
cd "$(dirname "$0")/.."
tmp="$(mktemp -d /tmp/bk_net_download.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT

if [[ $# == 2 && $1 == --ref ]]; then
    git show "$2:bloodkit/mac/bloodkit_net.m" > "$tmp/bloodkit_net.m"
elif [[ $# != 0 ]]; then
    echo "usage: $0 [--ref REV]" >&2
    exit 2
fi

cat > "$tmp/test.m" <<'OBJC'
#import "bloodkit_internal.h"
#include <sys/stat.h>
#include <unistd.h>

static NSData *original;
static BOOL makeDirectory(NSString *path) {
    return mkdir(path.fileSystemRepresentation, 0700) == 0 &&
        [original writeToFile:[path stringByAppendingPathComponent:@"sentinel"] atomically:NO];
}

// Change the file into a non-empty directory after the last type check.
static BOOL swapBeforeRename;
static int __attribute__((unused)) testRename(const char *from, const char *to) {
    if (swapBeforeRename) {
        swapBeforeRename = NO;
        if (unlink(to) || !makeDirectory(@(to))) exit(1);
    }
    return rename(from, to);
}

// Pause the delegate after its destination lookup. A second thread must be
// able to finish cancelling before we let the delegate attempt the write.
static uint32_t cancelOnLookup, cancelAfterMkdir, cancelAfterStage;
static NSString *pipeAfterStage;

static void cancelOnOtherThread(uint32_t req) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        bk_net_cancel(req);
        dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) {
        fprintf(stderr, "FAIL cancellation blocked during destination preparation\n");
        exit(1);
    }
}

@interface TestFileManager : NSFileManager
+ (instancetype)defaultManager;
@end
@implementation TestFileManager
+ (instancetype)defaultManager { return [[self alloc] init]; }
- (BOOL)fileExistsAtPath:(NSString *)path {
    BOOL exists = [super fileExistsAtPath:path];
    if (cancelOnLookup) {
        cancelOnOtherThread(cancelOnLookup);
        cancelOnLookup = 0;
    }
    return exists;
}
- (BOOL)createDirectoryAtURL:(NSURL *)url withIntermediateDirectories:(BOOL)intermediate
                  attributes:(NSDictionary *)attrs error:(NSError **)error {
    BOOL created = [super createDirectoryAtURL:url withIntermediateDirectories:intermediate attributes:attrs error:error];
    if (cancelAfterMkdir) {
        cancelOnOtherThread(cancelAfterMkdir);
        cancelAfterMkdir = 0;
    }
    return created;
}
- (BOOL)moveItemAtURL:(NSURL *)src toURL:(NSURL *)dst error:(NSError **)error {
    BOOL moved = [super moveItemAtURL:src toURL:dst error:error];
    if (moved && cancelAfterStage) {
        cancelOnOtherThread(cancelAfterStage);
        cancelAfterStage = 0;
    }
    if (moved && pipeAfterStage) {
        const char *path = pipeAfterStage.fileSystemRepresentation;
        if (unlink(path) || mkfifo(path, 0600)) exit(1);
        pipeAfterStage = nil;
    }
    return moved;
}
@end
#define NSFileManager TestFileManager
#define rename testRename
#import "bloodkit_net.m"
#undef rename
#undef NSFileManager

@interface TestTask : NSObject
@property(nonatomic, strong) NSURLResponse *response;
@end
@implementation TestTask
- (NSUInteger)taskIdentifier { return 42; }
- (void)cancel {}
@end

static BkWindowSlot slot;
static BkEvent completion;
static unsigned completions;
static dispatch_semaphore_t requestDone;
BkWindowSlot *bk_slot_get(uint64_t handle) { return handle == 1 ? &slot : NULL; }
void bk_app_wake(void) {}
void bk_slot_push_event(BkWindowSlot *window, BkEvent ev) {
    if (window == &slot && ev.kind == BK_EV_NET_DONE) {
        completion = ev;
        completions++;
        if (requestDone) dispatch_semaphore_signal(requestDone);
    }
}

static uint32_t start(NSURL *source, const uint8_t *path, size_t pathLen, size_t bodyLen) {
    const char *url = source.absoluteString.UTF8String;
    requestDone = dispatch_semaphore_create(0);
    completions = 0;
    uint32_t req = bk_net_start(1, NULL, 0, (const uint8_t *)url, strlen(url), NULL, 0,
                                NULL, bodyLen, path, pathLen, BK_NET_CACHE_RELOAD, 5);
    if (req && dispatch_semaphore_wait(requestDone, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) {
        fprintf(stderr, "FAIL waiting for request %u\n", req);
        exit(1);
    }
    dispatch_sync(dispatch_get_main_queue(), ^{});
    requestDone = nil;
    return req;
}

static int reject(const char *name, NSURL *source, const uint8_t *path, size_t pathLen, size_t bodyLen) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSSet *before = [NSSet setWithArray:[fm contentsOfDirectoryAtPath:@"." error:nil]];
    uint32_t next = g_net_next_id;
    uint32_t req = start(source, path, pathLen, bodyLen);
    BkNetStatus st;
    bk_net_status(req, &st);
    BOOL ok = !req && !completions && next == g_net_next_id && !g_net_by_id.count && !g_net_by_task.count &&
        [before isEqualToSet:[NSSet setWithArray:[fm contentsOfDirectoryAtPath:@"." error:nil]]];
    printf("%s %-28s req=%u completions=%u state=%u body=%u\n",
           ok ? "PASS" : "FAIL", name, req, completions, st.state, st.body_len);
    bk_net_release(req);
    return !ok;
}

static int checkLocal(NSURL *source, NSData *payload, BOOL download) {
    const uint8_t *path = download ? (const uint8_t *)"out" : NULL;
    uint32_t req = start(source, path, download ? 3 : 0, 0);
    BkNetStatus st;
    BOOL found = bk_net_status(req, &st);
    uint32_t readable = bk_net_read_body(req, NULL, 0);
    BOOL ok = found && completions == 1 && completion.a == req && completion.c == BK_NET_DONE &&
        st.state == BK_NET_DONE && st.bytes_received == (int64_t)payload.length && st.body_len == readable;
    if (download) {
        ok &= st.body_len == 0 && [[NSData dataWithContentsOfFile:@"out"] isEqual:payload];
    } else {
        NSMutableData *copy = [NSMutableData dataWithLength:payload.length];
        ok &= st.body_len == payload.length && bk_net_read_body(req, copy.mutableBytes, copy.length) == payload.length &&
            [copy isEqual:payload];
    }
    printf("%s %-28s bytes=%lld body=%u readable=%u\n", ok ? "PASS" : "FAIL",
           download ? "file download" : "in-memory GET", (long long)st.bytes_received, st.body_len, readable);
    bk_net_release(req);
    return !ok;
}

static int checkLargeDownload(void) {
    const int64_t size = (int64_t)5 * 1024 * 1024 * 1024;
    BKNetEntry *entry = [BKNetEntry new];
    entry.reqId = 7;
    entry.state = BK_NET_RUNNING;
    entry.outFilePath = @"large";
    entry.bytesReceived = size;
    g_net_by_id[@(entry.reqId)] = entry;
    BkNetStatus st;
    uint32_t readable = bk_net_read_body(entry.reqId, NULL, 0);
    BOOL ok = bk_net_status(entry.reqId, &st) && st.bytes_received == size && !st.body_len && !readable;
    printf("%s %-28s bytes=%lld body=%u readable=%u\n", ok ? "PASS" : "FAIL", "5 GiB download progress",
           (long long)st.bytes_received, st.body_len, readable);
    bk_net_release(entry.reqId);
    return !ok;
}

typedef enum { Finish, CancelBefore, CancelLate, CancelAfterMkdir, CancelAfterStage, CancelAfter, NoFinish,
               CancelError, Directory, DirectorySlash, MissingSlash, Pipe, DirectoryLink, PipeLink, FileLink,
               SwapPipe, SwapDirectory } Scenario;

static int check(NSString *name, NSInteger status, BOOL existing, Scenario scenario, uint32_t expected) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dst = [name stringByAppendingPathComponent:@"out"];
    NSURL *src = [NSURL fileURLWithPath:[name stringByAppendingString:@".tmp"]];
    BOOL directory = scenario == Directory || scenario == DirectorySlash || scenario == DirectoryLink;
    BOOL pipe = scenario == Pipe || scenario == PipeLink || scenario == SwapPipe;
    BOOL link = scenario == DirectoryLink || scenario == PipeLink || scenario == FileLink;
    BOOL slash = scenario == DirectorySlash || scenario == MissingSlash;
    NSString *target = link ? [name stringByAppendingPathComponent:@"target"] : dst;
    NSData *body = [@"download body" dataUsingEncoding:NSUTF8StringEncoding];
    BOOL ready = [body writeToURL:src atomically:NO];
    if (existing) {
        ready &= mkdir(name.fileSystemRepresentation, 0700) == 0;
        if (directory) ready &= makeDirectory(target);
        else if (pipe && scenario != SwapPipe) ready &= mkfifo(target.fileSystemRepresentation, 0600) == 0;
        else ready &= [original writeToFile:target atomically:NO];
        if (link) ready &= symlink("target", dst.fileSystemRepresentation) == 0;
    }
    if (!ready) {
        fprintf(stderr, "FAIL creating fixture for %s\n", name.UTF8String);
        exit(1);
    }

    TestTask *task = [TestTask new];
    if (status) {
        task.response = [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://example.invalid"]
                    statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:@{@"X-Test": @"download"}];
    } else {
        task.response = [[NSURLResponse alloc] initWithURL:[NSURL URLWithString:@"data:,download"]
                    MIMEType:@"text/plain" expectedContentLength:body.length textEncodingName:nil];
    }
    BKNetEntry *entry = [BKNetEntry new];
    entry.reqId = 7;
    entry.winHandle = 1;
    entry.task = (id)task;
    entry.state = BK_NET_RUNNING;
    entry.bytesExpected = -1;
    entry.outFilePath = slash ? [dst stringByAppendingString:@"/"] : dst;
    g_net_by_id[@(entry.reqId)] = entry;
    g_net_by_task[@(task.taskIdentifier)] = entry;
    completions = 0;
    swapBeforeRename = scenario == SwapDirectory;

    if (scenario == CancelBefore) bk_net_cancel(entry.reqId);
    if (scenario == CancelLate) cancelOnLookup = entry.reqId;
    if (scenario == CancelAfterMkdir) cancelAfterMkdir = entry.reqId;
    if (scenario == CancelAfterStage) cancelAfterStage = entry.reqId;
    if (scenario == SwapPipe) pipeAfterStage = dst;
    if (scenario == NoFinish || scenario == CancelBefore) {
        [g_net_delegate URLSession:g_net_session downloadTask:(id)task didWriteData:5
                 totalBytesWritten:5 totalBytesExpectedToWrite:(int64_t)body.length];
    }
    if (scenario != NoFinish) {
        [g_net_delegate URLSession:g_net_session downloadTask:(id)task didFinishDownloadingToURL:src];
    }
    // Completion must preserve the result even if the response is no longer available.
    NSData *headers = status ? bk_net_format_headers((id)task.response) : nil;
    BOOL finishOK = scenario == NoFinish ||
        ((expected == BK_NET_DONE || entry.state == expected) && entry.statusCode == status &&
         (!status || [entry.headersData isEqual:headers]));
    if (scenario == CancelError) task.response = nil;
    if (scenario == CancelAfter) bk_net_cancel(entry.reqId);
    NSError *error = scenario == CancelError ?
        [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil] : nil;
    [g_net_delegate URLSession:g_net_session task:(id)task didCompleteWithError:error];
    [g_net_delegate URLSession:g_net_session task:(id)task didCompleteWithError:nil];
    dispatch_sync(dispatch_get_main_queue(), ^{}); // drain queued events, including any duplicates

    BkNetStatus st;
    BOOL found = bk_net_status(entry.reqId, &st);
    BOOL saved = expected == BK_NET_DONE;
    BOOL diskOK;
    struct stat info;
    if (directory || scenario == SwapDirectory) {
        diskOK = lstat(target.fileSystemRepresentation, &info) == 0 && S_ISDIR(info.st_mode) &&
            [[NSData dataWithContentsOfFile:[target stringByAppendingPathComponent:@"sentinel"]] isEqual:original];
    } else if (pipe) {
        diskOK = lstat(target.fileSystemRepresentation, &info) == 0 && S_ISFIFO(info.st_mode);
    } else if (saved || existing) {
        diskOK = lstat(target.fileSystemRepresentation, &info) == 0 && S_ISREG(info.st_mode) &&
            [[NSData dataWithContentsOfFile:target] isEqual:saved ? body : original];
    } else {
        diskOK = ![fm fileExistsAtPath:scenario == CancelAfterMkdir ? dst : name];
    }
    if (link) {
        diskOK &= lstat(dst.fileSystemRepresentation, &info) == 0 && S_ISLNK(info.st_mode) &&
            [[fm destinationOfSymbolicLinkAtPath:dst error:nil] isEqual:@"target"];
    }
    if (scenario != NoFinish) diskOK &= ![fm fileExistsAtPath:src.path];
    NSUInteger count = link ? 2u : (existing || saved) ? 1u : 0u;
    diskOK &= [fm contentsOfDirectoryAtPath:name error:nil].count == count;
    NSString *message = entry.errorData ? [[NSString alloc] initWithData:entry.errorData encoding:NSUTF8StringEncoding] : nil;
    NSString *reason = @(status).stringValue;
    if (link) reason = @"symbolic link";
    else if (pipe) reason = @"regular file";
    else if (directory || slash || scenario == SwapDirectory) reason = @"directory";
    BOOL ok = found && st.body_len == bk_net_read_body(entry.reqId, NULL, 0) && st.body_len == 0 &&
        finishOK && diskOK && !cancelOnLookup && !cancelAfterMkdir &&
        !cancelAfterStage && !pipeAfterStage && !swapBeforeRename &&
        (scenario != CancelBefore || st.bytes_received == 0) && st.state == expected && st.status_code == status &&
        (!status || [entry.headersData isEqual:headers]) &&
        (!saved || st.bytes_received == (int64_t)body.length) &&
        (expected != BK_NET_FAILED || (st.error_len && [message containsString:reason])) &&
        completions == 1 && completion.a == entry.reqId && completion.b == status && completion.c == expected;
    printf("%s %-28s disk=%s state=%u status=%u bytes=%lld completions=%u\n",
           ok ? "PASS" : "FAIL", name.UTF8String, diskOK ? "ok" : "wrong", st.state,
           st.status_code, (long long)st.bytes_received, completions);
    bk_net_release(entry.reqId);
    return !ok;
}

int main(void) {
    alarm(15); // A FIFO with no writer must never block the delegate.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        @autoreleasepool {
            original = [@"original" dataUsingEncoding:NSUTF8StringEncoding];
            NSURL *source = [NSURL fileURLWithPath:@"source"];
            if (![original writeToURL:source atomically:NO]) exit(1);
            int failed = 0;
            const uint8_t invalid[] = {0xff, 0xfe};
            const uint8_t embedded[] = {'a', 0, 'b'};
            failed += reject("invalid UTF-8 path", source, invalid, sizeof invalid, 0);
            failed += reject("embedded NUL path", source, embedded, sizeof embedded, 0);
            failed += reject("missing path", source, NULL, 1, 0);
            failed += reject("missing request body", source, NULL, 0, 1);
            failed += checkLocal(source, original, NO);

            NSMutableData *payload = [NSMutableData dataWithLength:16 * 1024 * 1024];
            arc4random_buf(payload.mutableBytes, payload.length);
            if (![payload writeToURL:source atomically:NO]) exit(1);
            failed += checkLocal(source, payload, YES);
            failed += checkLargeDownload();
            failed += check(@"HTTP 200 replacement", 200, YES, Finish, BK_NET_DONE);
            failed += check(@"HTTP 200 creation", 200, NO, Finish, BK_NET_DONE);
            failed += check(@"directory", 200, YES, Directory, BK_NET_FAILED);
            failed += check(@"directory with slash", 200, YES, DirectorySlash, BK_NET_FAILED);
            failed += check(@"absent with slash", 200, NO, MissingSlash, BK_NET_FAILED);
            failed += check(@"FIFO", 200, YES, Pipe, BK_NET_FAILED);
            failed += check(@"directory symlink", 200, YES, DirectoryLink, BK_NET_FAILED);
            failed += check(@"FIFO symlink", 200, YES, PipeLink, BK_NET_FAILED);
            failed += check(@"regular file symlink", 200, YES, FileLink, BK_NET_FAILED);
            failed += check(@"FIFO after staging", 200, YES, SwapPipe, BK_NET_FAILED);
            failed += check(@"directory at rename", 200, YES, SwapDirectory, BK_NET_FAILED);
            failed += check(@"non-HTTP download", 0, NO, Finish, BK_NET_DONE);
            failed += check(@"HTTP 404 existing", 404, YES, Finish, BK_NET_FAILED);
            failed += check(@"HTTP 503 absent", 503, NO, Finish, BK_NET_FAILED);
            failed += check(@"cancelled existing", 200, YES, CancelBefore, BK_NET_CANCELLED);
            failed += check(@"cancelled absent", 200, NO, CancelBefore, BK_NET_CANCELLED);
            failed += check(@"cancel during lookup", 200, YES, CancelLate, BK_NET_CANCELLED);
            failed += check(@"cancel during lookup absent", 200, NO, CancelLate, BK_NET_CANCELLED);
            failed += check(@"cancel after mkdir", 200, NO, CancelAfterMkdir, BK_NET_CANCELLED);
            failed += check(@"cancel after staging", 200, YES, CancelAfterStage, BK_NET_CANCELLED);
            failed += check(@"cancel after commit", 200, YES, CancelAfter, BK_NET_DONE);
            failed += check(@"cancelled HTTP 404", 404, NO, CancelBefore, BK_NET_CANCELLED);
            failed += check(@"HTTP 503 then cancel error", 503, NO, CancelError, BK_NET_FAILED);
            failed += check(@"HTTP 404 without finish", 404, NO, NoFinish, BK_NET_FAILED);
            failed += check(@"HTTP 199", 199, NO, Finish, BK_NET_FAILED);
            failed += check(@"HTTP 299", 299, NO, Finish, BK_NET_DONE);
            failed += check(@"HTTP 300", 300, NO, Finish, BK_NET_FAILED);
            exit(failed != 0);
        }
    });
    dispatch_main();
}
OBJC

ios="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
status=0
for platform in macOS Catalyst; do
    flags=(-framework AppKit)
    if [[ "$platform" == Catalyst ]]; then
        flags=(-target "$(uname -m)-apple-ios17.0-macabi" -isystem "$ios/usr/include"
               -iframework "$ios/System/Library/Frameworks" -L"$ios/usr/lib" -framework UIKit)
    fi
    mkdir "$tmp/$platform"
    xcrun --sdk macosx clang -std=c23 -fobjc-arc -O2 -Wall -Wextra -Werror -Wno-c23-extensions \
        -Ibloodkit/mac "$tmp/test.m" "${flags[@]}" -framework Foundation -framework QuartzCore -o "$tmp/$platform/test"
    echo "Testing downloads on $platform"
    (cd "$tmp/$platform" && ./test) || status=1
done
exit "$status"
