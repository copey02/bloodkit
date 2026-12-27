#!/usr/bin/env bash
# Run the real vnode watchers and atomic saves in a child with a small descriptor limit.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d /tmp/bk-picture-watch.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

# Leave out the HTTP manager and Metal texture loader that follow the watchers.
sed '/^@interface BKImageLoadOp/,$d' "$ROOT/bloodkit/mac/metal/10_image_watches_and_http.inc" > "$TMP/watch.inc"
cat > "$TMP/test.m" <<'EOF'
#import <Foundation/Foundation.h>
#import <os/lock.h>
#include <sys/resource.h>
#include "bloodkit_abi.h"
#include "metal/13_storage_and_formatting.inc"

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #test); exit(1); } } while (0)
enum { Limit = 256, Budget = 64 };
static int baseline, attempts, opens, closes;
static NSString *root;
static NSCountedSet<NSString *> *notifications;

static int descriptors(void) {
    int count = 0;
    for (int i = 0; i < Limit; i++) if (fcntl(i, F_GETFD) != -1) count++;
    return count;
}

// Check at the instant of every successful watch open, even within one queue turn.
static int watchOpen(const char *path, int flags) {
    ++attempts;
    int fd = open(path, flags);
    if (fd >= 0) {
        ++opens;
        CHECK(descriptors() <= baseline + Budget);
    }
    return fd;
}
static int watchClose(int fd) {
    ++closes;
    return close(fd);
}
static void bk_async_enqueue_picture(uint64_t handle, NSString *path) {
    CHECK(handle == 1);
    [notifications addObject:path];
}
#define open watchOpen
#define close watchClose
#include "watch.inc"
#undef open
#undef close

static void save(void) {
    const char *name = [root stringByAppendingPathComponent:@"state.json"].fileSystemRepresentation;
    CHECK(bk_app_data_write_ex((const uint8_t *)name, strlen(name), (const uint8_t *)"{}", 2, NULL, 0, NULL) == BK_DATA_OK);
}

static NSString *cover(int i) {
    return [root stringByAppendingFormat:@"/album-%d/cover.jpg", i];
}
static void create(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_CREAT | O_WRONLY | O_EXCL, 0600);
    CHECK(fd >= 0 && close(fd) == 0);
}
static BKPictureWatch *registerPicture(NSString *path) {
    bk_picture_watch(1, (const uint8_t *)path.UTF8String, strlen(path.UTF8String));
    return g_bk_pics[path];
}
static BKPictureWatch *watch(NSString *path) {
    BKPictureWatch *w = registerPicture(path);
    bk_picture_will_read(path);
    return w;
}

#define waitFor(condition) waitUntil(condition, __LINE__)
static void waitUntil(BOOL (^ready)(void), int line) {
    for (int i = 0; i < 500; i++) {
        __block BOOL done;
        dispatch_sync(bk_picture_queue(), ^{ done = ready(); });
        if (done) return;
        usleep(10000);
    }
    fprintf(stderr, "FAIL timeout waiting at line %d\n", line);
    exit(1);
}

static void checkCount(int count) {
    CHECK((int)g_bk_watch_fds == count && opens - closes == count);
    CHECK(descriptors() == baseline + count);
}
static void settled(int count) {
    __block int before;
    dispatch_sync(bk_picture_queue(), ^{
        checkCount(count);
        before = attempts;
    });
    save();
    usleep(200000);
    dispatch_sync(bk_picture_queue(), ^{
        checkCount(count);
        CHECK(attempts == before);
    });
    save();
}
static void cleanup(void) {
    bk_picture_leave(1, nil);
    waitFor(^BOOL{ return g_bk_watch_fds == 0; });
    dispatch_sync(bk_picture_queue(), ^{
        checkCount(0);
        CHECK(!g_bk_deferred.count && !g_bk_pic_files.count && !g_bk_folders.count);
        [notifications removeAllObjects];
    });
    save();
}

static void distinct(BOOL present) {
    for (int i = 0; i < Limit; i++) {
        if (present) create(cover(i));
        watch(cover(i));
    }
    settled(Budget);
    dispatch_sync(bk_picture_queue(), ^{
        CHECK(g_bk_deferred.count == Limit - Budget);
        CHECK((present ? g_bk_pic_files.count : g_bk_folders.count) == Budget);
    });
    cleanup();
}

static void shared(void) {
    NSString *dir = cover(0).stringByDeletingLastPathComponent;
    for (int i = 0; i < Limit; i++) watch([dir stringByAppendingFormat:@"/%d.jpg", i]);
    settled(1);
    for (int i = 1; i < Budget; i++) watch(cover(i));
    BKPictureWatch *joined = watch(cover(0));
    dispatch_sync(bk_picture_queue(), ^{
        checkCount(Budget);
        CHECK(joined->armed && [joined->folder isEqualToString:dir]);
    });
    create(joined->path);
    waitFor(^BOOL{ return [notifications countForObject:joined->path] == 1; });
    settled(Budget);
    cleanup();
    CHECK(unlink(joined->path.fileSystemRepresentation) == 0);
}

static void overflow(void) {
    for (int i = 0; i < Budget; i++) watch(cover(i));
    BKPictureWatch *first = watch(cover(64));
    BKPictureWatch *forgotten = watch(cover(65));
    BKPictureWatch *second = watch(cover(66));
    dispatch_sync(bk_picture_queue(), ^{
        checkCount(Budget);
        CHECK(g_bk_deferred.count == 3 && !first->armed && !forgotten->armed && !second->armed);
    });
    bk_picture_leave(1, forgotten->path);
    bk_picture_leave(1, cover(0));
    waitFor(^BOOL{ return first->armed && first->folder != nil; });
    dispatch_sync(bk_picture_queue(), ^{
        CHECK(forgotten->gone && !forgotten->armed && ![g_bk_deferred containsObject:forgotten]);
        CHECK(!second->armed && ![notifications countForObject:second->path]);
    });
    create(second->path);
    bk_picture_leave(1, cover(1));
    waitFor(^BOOL{ return second->armed && [notifications countForObject:second->path] == 1; });
    create(first->path);
    waitFor(^BOOL{ return [notifications countForObject:first->path] == 1; });
    settled(Budget);
    dispatch_sync(bk_picture_queue(), ^{
        CHECK([notifications countForObject:second->path] == 1 && !forgotten->armed && !g_bk_deferred.count);
    });
    cleanup();
    CHECK(unlink(first->path.fileSystemRepresentation) == 0 && unlink(second->path.fileSystemRepresentation) == 0);
}

static void deferredSiblings(BOOL appeared) {
    for (int i = 0; i < Budget; i++) watch(cover(i));
    NSString *dir = cover(64).stringByDeletingLastPathComponent;
    BKPictureWatch *first = watch([dir stringByAppendingPathComponent:@"first.jpg"]);
    BKPictureWatch *other = watch(cover(65));
    BKPictureWatch *second = watch([dir stringByAppendingPathComponent:@"second.jpg"]);
    if (appeared) {
        create(first->path);
        create(second->path);
    }
    bk_picture_leave(1, cover(0));
    waitFor(^BOOL{ return first->armed && second->armed; });
    dispatch_sync(bk_picture_queue(), ^{
        CHECK([first->folder isEqualToString:dir] && [second->folder isEqualToString:dir]);
        CHECK(!other->armed && g_bk_deferred.count == 1 && g_bk_deferred.firstObject == other);
    });
    if (!appeared) {
        create(first->path);
        create(second->path);
    }
    waitFor(^BOOL{ return [notifications countForObject:first->path] && [notifications countForObject:second->path]; });
    settled(Budget);
    dispatch_sync(bk_picture_queue(), ^{
        CHECK([notifications countForObject:first->path] == 1 && [notifications countForObject:second->path] == 1);
    });
    cleanup();
    CHECK(!unlink(first->path.fileSystemRepresentation) && !unlink(second->path.fileSystemRepresentation));
}

static void missingSibling(BOOL nested) {
    for (int i = 0; i < Budget; i++) watch(cover(i));
    NSString *dir = cover(0).stringByDeletingLastPathComponent;
    NSString *parent = nested ? [dir stringByAppendingPathComponent:@"art"] : dir;
    BKPictureWatch *later = watch([parent stringByAppendingPathComponent:@"later.jpg"]);
    waitFor(^BOOL{ return later->armed && [later->folder isEqualToString:dir]; });
    if (nested) CHECK(!mkdir(parent.fileSystemRepresentation, 0700));
    create(later->path);
    waitFor(^BOOL{ return [notifications countForObject:later->path] == 1; });
    settled(Budget);
    dispatch_sync(bk_picture_queue(), ^{
        CHECK([notifications countForObject:later->path] == 1);
    });
    cleanup();
}

static void burstSiblings(void) {
    for (int i = 0; i < Budget; i++) watch(cover(i));
    NSString *a = [cover(0).stringByDeletingLastPathComponent stringByAppendingPathComponent:@"s.jpg"];
    NSString *b = [cover(1).stringByDeletingLastPathComponent stringByAppendingPathComponent:@"s.jpg"];
    create(a);
    create(b);
    BKPictureWatch *first = registerPicture(a);
    BKPictureWatch *second = registerPicture(b);
    dispatch_sync(bk_picture_queue(), ^{
        bk_picture_arm(first);
        bk_picture_arm(second); // The first cancellation is still in flight.
    });
    waitFor(^BOOL{ return first->armed && second->armed; });
    for (NSString *path in @[a, b]) {
        NSString *replacement = [path stringByAppendingString:@".new"];
        create(replacement);
        CHECK(!rename(replacement.fileSystemRepresentation, path.fileSystemRepresentation));
    }
    waitFor(^BOOL{ return [notifications countForObject:a] && [notifications countForObject:b]; });
    settled(Budget);
    dispatch_sync(bk_picture_queue(), ^{
        CHECK([notifications countForObject:a] == 1 && [notifications countForObject:b] == 1);
        CHECK(g_bk_pic_files.count == Budget - 2 && g_bk_folders.count == 2 && !g_bk_deferred.count);
    });
    cleanup();
}

static void demotion(void) {
    NSString *dir = cover(0).stringByDeletingLastPathComponent;
    NSString *sibling = [dir stringByAppendingPathComponent:@"other.jpg"];
    create(sibling);
    NSString *third = [dir stringByAppendingPathComponent:@"third.jpg"];
    create(third);
    for (int shared = 0; shared <= 1; shared++) {
        // With an existing folder only one file must move. Otherwise two
        // file sources must close to make room for the folder and the new file.
        BKPictureWatch *old = watch(cover(0));
        BKPictureWatch *other = watch(shared ? [dir stringByAppendingPathComponent:@"missing.jpg"] : sibling);
        for (int i = 1; i < Budget - 1; i++) watch(cover(i));
        BKPictureWatch *added = watch(cover(Budget));
        waitFor(^BOOL{ return added->file != nil; });
        dispatch_sync(bk_picture_queue(), ^{
            CHECK([old->folder isEqualToString:dir] && [other->folder isEqualToString:dir]);
            CHECK(old->armed && other->armed && !g_bk_deferred.count);
        });
        BKPictureWatch *joined = watch(third);
        dispatch_sync(bk_picture_queue(), ^{
            CHECK([joined->folder isEqualToString:dir] && joined->armed);
        });
        settled(Budget);
        cleanup();
    }
}

static void transientLimit(void) {
    int fds[Limit], n = 0;
    while (n < Limit && (fds[n] = open("/dev/null", O_RDONLY)) >= 0) n++;
    CHECK(n && errno == EMFILE);
    BKPictureWatch *w = watch(cover(0));
    dispatch_sync(bk_picture_queue(), ^{
        CHECK(!w->armed && [g_bk_deferred containsObject:w]);
    });
    while (n) CHECK(close(fds[--n]) == 0);
    bk_picture_will_read(w->path);
    dispatch_sync(bk_picture_queue(), ^{
        CHECK(w->armed && w->file && !g_bk_deferred.count);
    });
    cleanup();
}

static void churn(void) {
    for (int i = 0; i < Budget; i++) watch(cover(i));
    for (int cycle = 0; cycle < 8; cycle++) {
        dispatch_sync(bk_picture_queue(), ^{
            // Cancel all 64 and retry before even one handler can run.
            for (int i = 0; i < Budget; i++) bk_picture_arm(g_bk_pics[cover(i)]);
            checkCount(Budget);
            CHECK(!g_bk_pic_files.count && g_bk_deferred.count == Budget);
        });
        waitFor(^BOOL{ return g_bk_pic_files.count == Budget; });
    }
    settled(Budget);
    cleanup();
}

int main(int argc, char **argv) {
    @autoreleasepool {
        CHECK(argc == 2);
        root = @(argv[1]);
        notifications = [NSCountedSet set];
        struct rlimit r;
        CHECK(getrlimit(RLIMIT_NOFILE, &r) == 0);
        r.rlim_cur = Limit;
        CHECK(setrlimit(RLIMIT_NOFILE, &r) == 0);
        for (int i = 0; i < Limit; i++) CHECK(mkdir(cover(i).stringByDeletingLastPathComponent.fileSystemRepresentation, 0700) == 0);
        save();
        dispatch_sync(bk_picture_queue(), ^{
            CHECK(bk_picture_file_max() == Budget);
            baseline = descriptors();
        });
        distinct(NO);
        shared();
        overflow();
        deferredSiblings(NO);
        deferredSiblings(YES);
        distinct(YES);
        missingSibling(NO);
        missingSibling(YES);
        burstSiblings();
        demotion();
        transientLimit();
        churn();
    }
    return 0;
}
EOF
IOS="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
for platform in macOS Catalyst; do
    flags=(-framework AppKit)
    if [[ "$platform" == Catalyst ]]; then
        flags=(-target "$(uname -m)-apple-ios17.0-macabi" -isystem "$IOS/usr/include"
               -iframework "$IOS/System/Library/Frameworks" -L"$IOS/usr/lib" -framework UIKit)
    fi
    xcrun --sdk macosx clang -std=c23 -fobjc-arc -Wall -Wextra -Werror -I"$ROOT/bloodkit/mac" \
        "${flags[@]}" -framework Foundation "$TMP/test.m" -o "$TMP/test"
    mkdir "$TMP/$platform"
    "$TMP/test" "$TMP/$platform"
    echo "PASS: picture watch budget on $platform"
done
