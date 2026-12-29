#!/usr/bin/env bash
# Exercise the shared storage implementation against real files without opening a window.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d /tmp/bk-storage.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/test.m" <<'EOF'
#import <Foundation/Foundation.h>
#import <os/lock.h>
#include <errno.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include "bloodkit_abi.h"
#include "defaults.inc"

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #test); exit(1); } } while (0)
#define NAME(path) (const uint8_t *)(path), strlen(path)

static void testDefaults(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *key = NSUUID.UUID.UUIDString;
    const char *k = key.UTF8String;
    uint8_t json[4106], out[sizeof(json)], prefix[4096];
    memcpy(json, "[\"", 2);
    memset(json + 2, 'x', 4093);
    const char suffix[] = "€世界\"]";
    memcpy(json + 4095, suffix, sizeof(suffix) - 1);
    CHECK(bk_defaults_read(NAME(k), out, sizeof(out)) == UINT64_MAX);
    bk_defaults_set(NAME(k), json, sizeof(json));
    CHECK(bk_defaults_read(NAME(k), prefix, sizeof(prefix)) == sizeof(json));
    uint32_t partial = bk_defaults_get(NAME(k), prefix, sizeof(prefix));
    uint32_t full = bk_defaults_get(NAME(k), out, sizeof(out));
    bk_defaults_set(NAME(k), NULL, 0);
    CHECK(bk_defaults_read(NAME(k), out, sizeof(out)) == 0);
    uint32_t empty = bk_defaults_get(NAME(k), out, sizeof(out));
    [defaults removeObjectForKey:key];
    CHECK(empty == 0);
    CHECK(partial == sizeof(prefix) && !memcmp(prefix, json, partial));
    CHECK(full == sizeof(json) && !memcmp(out, json, full));

    // Keep the NUL in memory. The preferences daemon can shorten persisted strings.
    [defaults registerDefaults:@{key: @"a\0b"}];
    CHECK([defaults stringForKey:key].length == 3);
    uint32_t n = bk_defaults_get(NAME(k), out, sizeof(out));
    CHECK(n == 3 && !memcmp(out, "a\0b", 3));
}

// Inject an interrupt and short reads without changing the underlying file or descriptor.
static _Thread_local int nextError;
static _Thread_local size_t readLimit = SIZE_MAX;
static ssize_t testRead(int fd, void *buf, size_t count) {
    CHECK(readLimit != 0);
    if (nextError) {
        errno = nextError;
        nextError = 0;
        return -1;
    }
    return read(fd, buf, MIN(count, readLimit));
}
static _Thread_local int writeError;
static _Thread_local size_t writeLimit = SIZE_MAX;
static _Thread_local const char *moveFrom, *moveTo;
static _Thread_local bool replaceFolder;
static ssize_t testWrite(int fd, const void *buf, size_t count) {
    if (moveFrom) {
        CHECK(rename(moveFrom, moveTo) == 0);
        if (replaceFolder) CHECK(mkdir(moveFrom, 0700) == 0);
        moveFrom = NULL;
    }
    if (writeError) {
        errno = writeError;
        writeError = 0;
        return -1;
    }
    return write(fd, buf, MIN(count, writeLimit));
}
#define write testWrite
#define read testRead
#include "metal/13_storage_and_formatting.inc"
#undef read
#undef write

static uint64_t begin(const char *path, uint32_t expected, uint32_t size) {
    uint8_t error[512] = {0};
    uint32_t status = 0, len = 99, errLen = 99;
    uint64_t token = bk_app_data_read_begin(NAME(path), &status, &len, error, sizeof(error), &errLen);
    CHECK(status == expected && len == size);
    CHECK((token != 0) == (expected == BK_DATA_OK));
    if (expected == BK_DATA_ERROR || expected == BK_DATA_INVALID_NAME) {
        CHECK(errLen && errLen <= sizeof(error) && error[0]);
    } else {
        CHECK(errLen == 0);
    }
    return token;
}

static void save(const char *path, const uint8_t *bytes, size_t size, uint32_t expected) {
    uint8_t error[512] = {0};
    uint32_t errLen = 99;
    uint32_t status = bk_app_data_write_ex(NAME(path), bytes, size, error, sizeof(error), &errLen);
    if (status != expected) fprintf(stderr, "Save %s returned %u: %.*s\n", path, status, (int)errLen, error);
    CHECK(status == expected);
    if (expected == BK_DATA_OK) CHECK(errLen == 0);
    else CHECK(errLen && errLen <= sizeof(error) && error[0]);
}

static void invalidName(const uint8_t *name, size_t len) {
    uint8_t error[64] = {0};
    uint32_t errLen = 0;
    CHECK(bk_app_data_write_ex(name, len, NAME("fail"), error, sizeof(error), &errLen) == BK_DATA_INVALID_NAME);
    CHECK(errLen == strlen("Invalid file name.") && !memcmp(error, "Invalid file name.", errLen));
    CHECK(!bk_app_data_write(name, len, NAME("fail")));
}

static const char *child(const char *dir, const char *name) {
    return [NSString stringWithFormat:@"%s/%s", dir, name].fileSystemRepresentation;
}

static struct stat entry(const char *path, mode_t type) {
    struct stat st;
    CHECK(lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == type);
    return st;
}

static void unchanged(const char *path, struct stat before) {
    struct stat after = entry(path, before.st_mode & S_IFMT);
    CHECK(after.st_mode == before.st_mode && after.st_ino == before.st_ino && after.st_dev == before.st_dev);
}

static void checkLink(const char *path, const char *target) {
    char buf[PATH_MAX];
    CHECK(readlink(path, buf, sizeof(buf)) == (ssize_t)strlen(target));
    CHECK(!memcmp(buf, target, strlen(target)));
}

static void writeFile(bool legacy, const char *path, const char *text, bool success) {
    if (legacy) {
        CHECK(bk_app_data_write(NAME(path), NAME(text)) == (success ? 1u : 0u));
    } else {
        save(path, NAME(text), success ? BK_DATA_OK : BK_DATA_ERROR);
    }
}

static void testTargets(bool legacy, const char *path, const char *folder, NSData *original) {
    const char *linkPath = child(folder, "link");
    const char *fifo = child(folder, "fifo");
    const char *dir = child(folder, "dir");
    const char *missing = child(folder, "missing");
    CHECK(mkdir(dir, 0700) == 0 && mkfifo(fifo, 0600) == 0);
    struct stat fileEntry = entry(path, S_IFREG), dirEntry = entry(dir, S_IFDIR);
    struct stat fifoEntry = entry(fifo, S_IFIFO), st;
    NSFileManager *fm = NSFileManager.defaultManager;

    const char *targets[] = {path, missing, dir, fifo};
    for (size_t i = 0; i < sizeof(targets) / sizeof(targets[0]); ++i) {
        CHECK(symlink(targets[i], linkPath) == 0);
        struct stat linkEntry = entry(linkPath, S_IFLNK);
        alarm(3);
        writeFile(legacy, linkPath, "replacement", false);
        alarm(0);
        unchanged(linkPath, linkEntry);
        checkLink(linkPath, targets[i]);
        unchanged(path, fileEntry);
        CHECK([[fm contentsAtPath:@(path)] isEqualToData:original]);
        CHECK(lstat(missing, &st) < 0 && errno == ENOENT);
        unchanged(dir, dirEntry);
        CHECK([[fm contentsOfDirectoryAtPath:@(dir) error:nil] isEqual:@[]]);
        unchanged(fifo, fifoEntry);
        if (targets[i] == path) {
            uint8_t bytes[16384];
            uint64_t token = begin(linkPath, BK_DATA_OK, (uint32_t)original.length);
            CHECK(bk_app_data_read_finish(token, bytes, sizeof(bytes)) == original.length);
            CHECK(!memcmp(bytes, original.bytes, original.length));
            CHECK(bk_app_data_read(NAME(linkPath), bytes, sizeof(bytes)) == original.length);
            CHECK(!memcmp(bytes, original.bytes, original.length));
        }
        CHECK(unlink(linkPath) == 0);
    }
    alarm(3);
    writeFile(legacy, fifo, "replacement", false);
    alarm(0);
    unchanged(fifo, fifoEntry);
    CHECK(unlink(fifo) == 0);

    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    CHECK(strlcpy(addr.sun_path, child(folder, "sock"), sizeof(addr.sun_path)) < sizeof(addr.sun_path));
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    CHECK(fd >= 0 && bind(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0);
    struct stat socketEntry = entry(addr.sun_path, S_IFSOCK);
    writeFile(legacy, addr.sun_path, "replacement", false);
    unchanged(addr.sun_path, socketEntry);
    CHECK(close(fd) == 0 && unlink(addr.sun_path) == 0);

    writeFile(legacy, child(path, ""), "replacement", false);
    unchanged(path, fileEntry);
    CHECK([[fm contentsAtPath:@(path)] isEqualToData:original]);
    writeFile(legacy, child(path, "child"), "replacement", false);
    unchanged(path, fileEntry);
    CHECK([[fm contentsAtPath:@(path)] isEqualToData:original]);
    writeFile(legacy, child(missing, "file/"), "replacement", false);
    CHECK(lstat(missing, &st) < 0 && errno == ENOENT);
    writeFile(legacy, dir, "replacement", false);
    unchanged(dir, dirEntry);
    CHECK([[fm contentsOfDirectoryAtPath:@(dir) error:nil] isEqual:@[]]);
    writeFile(legacy, child(dir, ""), "replacement", false);
    unchanged(dir, dirEntry);
    CHECK([[fm contentsOfDirectoryAtPath:@(dir) error:nil] isEqual:@[]]);
    struct stat root = entry("/", S_IFDIR);
    writeFile(legacy, "/", "replacement", false);
    unchanged("/", root);

    // Only the final component must be regular. An open descriptor keeps the old bytes.
    CHECK(symlink(dir, linkPath) == 0);
    struct stat parentLink = entry(linkPath, S_IFLNK);
    const char *throughLink = child(linkPath, "file"), *real = child(dir, "file");
    writeFile(legacy, throughLink, "old", true);
    fd = open(real, O_RDONLY);
    CHECK(fd >= 0);
    writeFile(legacy, throughLink, "new", true);
    char old[4];
    CHECK(read(fd, old, sizeof(old)) == 3 && !memcmp(old, "old", 3));
    CHECK(close(fd) == 0);
    CHECK([[fm contentsAtPath:@(real)] isEqualToData:[NSData dataWithBytes:"new" length:3]]);
    unchanged(linkPath, parentLink);
    checkLink(linkPath, dir);
    CHECK(unlink(linkPath) == 0 && unlink(real) == 0 && rmdir(dir) == 0);
    writeFile(legacy, child(missing, "file"), "created", true);
    CHECK(unlink(child(missing, "file")) == 0 && rmdir(missing) == 0);
}

static void exportFile(const char *path, const char *expected) {
    const uint8_t payload[] = "Café\0notes";
    uint8_t out[PATH_MAX];
    uint32_t len = 0;
    CHECK(bk_app_data_export_unique(NAME(path), payload, sizeof(payload) - 1, out, sizeof(out), &len) == 1);
    CHECK(len == strlen(expected) && !memcmp(out, expected, len));
    NSData *contents = [NSFileManager.defaultManager contentsAtPath:@(expected)];
    CHECK(contents.length == sizeof(payload) - 1 && !memcmp(contents.bytes, payload, contents.length));
}

// Move the selected folder after staging opens. Also try a different folder at the old path.
static void testMovedFolder(const char *folder, bool replace) {
    const char *picked = child(folder, "picked"), *moved = child(folder, "pickedMoved");
    const char *path = child(picked, "report.txt");
    CHECK(mkdir(picked, 0700) == 0);
    moveFrom = picked;
    moveTo = moved;
    replaceFolder = replace;
    uint8_t out[PATH_MAX];
    uint32_t len = 99;
    CHECK(!bk_app_data_export_unique(NAME(path), NAME("private"), out, sizeof(out), &len));
    CHECK(!moveFrom && len == 0);
    // Neither the staged bytes nor a published file may remain in either folder.
    CHECK([[NSFileManager.defaultManager contentsOfDirectoryAtPath:@(moved) error:NULL] isEqual:@[]]);
    CHECK(rmdir(moved) == 0);
    if (replace) CHECK(rmdir(picked) == 0);
}

static void testExports(const char *folder) {
    const char *path = child(folder, "report.txt");
    const char *copy = child(folder, "report 2.txt");
    const char *linkPath = child(folder, "report 3.txt");
    const char *dir = child(folder, "report 4.txt");
    const char *fifo = child(folder, "report 5.txt");
    uint8_t out[PATH_MAX];
    uint32_t len = 99;
    struct stat st;
    CHECK(!bk_app_data_export_unique(NAME(path), NAME("fail"), out, strlen(path) - 1, &len));
    CHECK(!len && lstat(path, &st) < 0 && errno == ENOENT);
    CHECK(!bk_app_data_export_unique((const uint8_t *)path, strlen(path) + 1, NAME("fail"), out, sizeof(out), &len));
    const char *slash = child(path, "");
    CHECK(!bk_app_data_export_unique(NAME(slash), NAME("fail"), out, sizeof(out), &len));
    CHECK(!bk_app_data_export_unique(NULL, 1, NAME("fail"), out, sizeof(out), &len));
    CHECK(!bk_app_data_export_unique(NAME(""), NAME("fail"), out, sizeof(out), &len));
    writeError = ENOSPC;
    CHECK(!bk_app_data_export_unique(NAME(path), NAME("fail"), out, sizeof(out), &len));
    CHECK(!writeError && lstat(path, &st) < 0 && errno == ENOENT);
    writeError = EINTR;
    writeLimit = 2;
    exportFile(path, path);
    CHECK(!writeError);
    writeLimit = SIZE_MAX;
    struct stat before = entry(path, S_IFREG);
    CHECK(!bk_app_data_export_unique(NAME(path), NAME("fail"), out, strlen(path), &len));
    CHECK(!len && lstat(copy, &st) < 0 && errno == ENOENT);
    exportFile(path, copy);
    CHECK(symlink(path, linkPath) == 0 && mkdir(dir, 0700) == 0 && mkfifo(fifo, 0600) == 0);
    struct stat linkEntry = entry(linkPath, S_IFLNK), dirEntry = entry(dir, S_IFDIR), fifoEntry = entry(fifo, S_IFIFO);
    exportFile(path, child(folder, "report 6.txt"));
    unchanged(path, before);
    unchanged(linkPath, linkEntry);
    checkLink(linkPath, path);
    unchanged(dir, dirEntry);
    unchanged(fifo, fifoEntry);
    const char *blocked = child(path, "child");
    CHECK(!bk_app_data_export_unique(NAME(blocked), NAME("fail"), out, sizeof(out), &len));
    NSString *longName = [@"x" stringByPaddingToLength:300 withString:@"x" startingAtIndex:0];
    const char *tooLong = child(folder, longName.UTF8String);
    CHECK(!bk_app_data_export_unique(NAME(tooLong), NAME("fail"), out, sizeof(out), &len));

    // Concurrent commits must each claim a different name with their own complete payload.
    const char *race = child(folder, "race.txt");
    dispatch_apply(16, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^(size_t i) {
        uint8_t result[PATH_MAX];
        uint32_t n = 0;
        CHECK(bk_app_data_export_unique(NAME(race), (const uint8_t *)&i, sizeof(i), result, sizeof(result), &n));
        NSString *actual = [[NSString alloc] initWithBytes:result length:n encoding:NSUTF8StringEncoding];
        CHECK([[NSFileManager.defaultManager contentsAtPath:actual] isEqual:[NSData dataWithBytes:&i length:sizeof(i)]]);
    });
    NSArray *files = [NSFileManager.defaultManager contentsOfDirectoryAtPath:@(folder) error:NULL];
    NSUInteger races = 0;
    for (NSString *file in files) {
        CHECK(![file hasPrefix:@".bk_export_"]);
        if ([file hasPrefix:@"race"]) ++races;
    }
    CHECK(races == 16);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        CHECK(argc == 3);
        testDefaults();
        const char *path = argv[1], *folder = argv[2];
        uint8_t a[16384], b[16384], out[16384];
        memset(a, 'a', sizeof(a));
        memset(b, 'b', sizeof(b));
        testMovedFolder(folder, false);
        testMovedFolder(folder, true);
        testExports(folder);
        begin(path, BK_DATA_MISSING, 0);
        save(path, NULL, 0, BK_DATA_OK);
        begin(path, BK_DATA_EMPTY, 0);
        // Sparse file one byte beyond the ABI limit. Reject it before reading any contents.
        CHECK(truncate(path, (off_t)UINT32_MAX + 1) == 0);
        readLimit = 0;
        begin(path, BK_DATA_ERROR, 0);
        readLimit = SIZE_MAX;
        CHECK(truncate(path, 0) == 0);
        begin(folder, BK_DATA_ERROR, 0);
        for (NSString *name in @[@"", @".", @".."]) {
            begin(name.UTF8String, BK_DATA_INVALID_NAME, 0);
            invalidName(NAME(name.UTF8String));
        }
        save(path, a, sizeof(a), BK_DATA_OK);
        struct stat originalEntry = entry(path, S_IFREG);
        NSData *original = [NSData dataWithBytes:a length:sizeof(a)];
        invalidName(NULL, 1);
        NSMutableData *embedded = [NSMutableData dataWithBytes:path length:strlen(path) + 1];
        [embedded appendBytes:"suffix" length:6];
        invalidName(embedded.bytes, embedded.length);
        save(path, NULL, 1, BK_DATA_ERROR);
        unchanged(path, originalEntry);
        CHECK([[NSFileManager.defaultManager contentsAtPath:@(path)] isEqualToData:original]);
        // A FIFO without a writer must fail before read(). Bound a blocking open regression.
        const char *fifo = child(folder, "fifo");
        const char *linkPath = child(folder, "link");
        CHECK(mkfifo(fifo, 0600) == 0);
        CHECK(symlink(fifo, linkPath) == 0);
        readLimit = 0;
        alarm(3);
        begin(fifo, BK_DATA_ERROR, 0);
        begin(linkPath, BK_DATA_ERROR, 0);
        alarm(0);
        CHECK(bk_data_snapshots.count == 0);
        readLimit = SIZE_MAX;
        CHECK(unlink(linkPath) == 0 && unlink(fifo) == 0);
        testTargets(false, path, folder, original);
        testTargets(true, path, folder, original);
        begin(child(path, "child"), BK_DATA_ERROR, 0);
        nextError = EIO;
        begin(path, BK_DATA_ERROR, 0);
        nextError = EINTR;
        readLimit = 317;
        uint64_t first = begin(path, BK_DATA_OK, sizeof(a));
        CHECK(nextError == 0);
        readLimit = SIZE_MAX;
        save(path, b, sizeof(b), BK_DATA_OK);
        uint64_t second = begin(path, BK_DATA_OK, sizeof(b));
        CHECK(second != first);
        CHECK(bk_app_data_read_finish(first, out, sizeof(out)) == sizeof(a));
        CHECK(!memcmp(out, a, sizeof(a)));
        CHECK(bk_app_data_read_finish(first, out, sizeof(out)) == 0);
        CHECK(bk_app_data_read_finish(second, out, 17) == 17);
        CHECK(!memcmp(out, b, 17) && out[17] == 'a');
        CHECK(bk_app_data_read_finish(second, out, sizeof(out)) == 0);
        uint64_t discard = begin(path, BK_DATA_OK, sizeof(b));
        CHECK(bk_app_data_read_finish(discard, NULL, sizeof(out)) == 0);
        CHECK(bk_app_data_read_finish(discard, out, sizeof(out)) == 0);
        CHECK(bk_app_data_read_finish(0, out, sizeof(out)) == 0);
        CHECK(bk_app_data_read(NAME(path), out, 1) == sizeof(b) && out[0] == 'b');
        dispatch_apply(64, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^(size_t i) {
            uint8_t byte = 0;
            uint64_t token = begin(path, BK_DATA_OK, 16384);
            CHECK(bk_app_data_read_finish(token, &byte, 1) == 1 && byte == 'b');
            (void)i;
        });
    }
    return 0;
}
EOF

IOS="$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport"
for platform in macOS Catalyst; do
    source_file="$ROOT/bloodkit/mac/appkit/timers_and_dialogs.inc"
    flags=(-framework AppKit)
    if [[ "$platform" == Catalyst ]]; then
        source_file="$ROOT/bloodkit/ios/private/25_timers_alerts_and_sharing.inc"
        flags=(-target "$(uname -m)-apple-ios17.4-macabi" -isystem "$IOS/usr/include"
               -iframework "$IOS/System/Library/Frameworks" -L"$IOS/usr/lib" -framework UIKit)
    fi
    # Compile the host's actual defaults functions without its window and dialog code.
    sed -n '/^void bk_defaults_set(/,/^}/p; /^uint64_t bk_defaults_read(/,/^}/p; /^uint32_t bk_defaults_get(/,/^}/p' "$source_file" > "$TMP/defaults.inc"
    xcrun --sdk macosx clang -std=c23 -fobjc-arc -Wall -Wextra -Werror -I"$ROOT/bloodkit/mac" \
        "${flags[@]}" -framework Foundation "$TMP/test.m" -o "$TMP/test"
    mkdir "$TMP/$platform"
    "$TMP/test" "$TMP/$platform/data" "$TMP/$platform"
    echo "PASS: storage host on $platform"
done
