#!/bin/bash
# Exercise the actual host constructor and timer handler without starting a window.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d /tmp/bk-dev-host.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/test.m" <<'EOF'
#import "bloodkit_dev.m"
#import <assert.h>

// The window of the app, as far as the control plane needs it
static BkWindowSlot g_slot;
static BkEvent g_last;
static int g_wakes;
BkWindowSlot *bk_slot_get(uint64_t h) { return h == 7 ? &g_slot : NULL; }
void bk_slot_push_event(BkWindowSlot *s, BkEvent ev) { (void)s; g_last = ev; }
uint32_t bk_slot_push_native_text(BkWindowSlot *s, const uint8_t *b, size_t n, uint32_t *len) { (void)s; (void)b; *len = (uint32_t)n; return 1; }
void bk_app_wake_window(uint64_t h) { assert(h == 7); g_wakes++; }

static void publish(uint32_t busy, const char *tree, const char *routes) {
    bk_dev_publish(7, busy, (const uint8_t *)tree, strlen(tree), (const uint8_t *)tree, strlen(tree), (const uint8_t *)routes, strlen(routes));
}

/// Puts a request in place in one step, lets the main queue hear of it, and reads the answer.
static NSString *ask(const char *json) {
    unlink("original/res");
    FILE *f = fopen("original/.new", "w");
    fputs(json, f);
    fclose(f);
    assert(rename("original/.new", "original/req") == 0);
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
    return [NSString stringWithContentsOfFile:@"original/res" encoding:NSUTF8StringEncoding error:NULL];
}

static void check_control(void) {
    assert([ask("{\"id\":\"1\",\"op\":\"a11y\"}") containsString:@"drawn nothing"]);
    publish(0, "{\"lists\":[]}", "[{\"ref\":\"n1\",\"id\":\"go\",\"verb\":\"tap\",\"enabled\":true,\"kind\":23,\"a\":5,\"b\":0,\"c\":0,\"d\":7},"
                                  "{\"ref\":\"n2\",\"id\":\"off\",\"verb\":\"tap\",\"enabled\":false,\"kind\":23,\"a\":6,\"b\":0,\"c\":0,\"d\":7}]");
    NSString *res = ask("{\"id\":\"2\",\"op\":\"inspect\"}");
    assert([res containsString:@"\"id\":\"2\""] && [res hasSuffix:@"\n{\"lists\":[]}"]);
    assert(access("original/req", F_OK) != 0 && g_wakes == 0);
    // The answer to a tap waits for the frame at rest
    assert(!ask("{\"id\":\"3\",\"op\":\"act\",\"verb\":\"tap\",\"target\":\"go\"}"));
    assert(g_wakes == 1 && g_last.kind == BK_EV_AX_PRESS && g_last.a == 5 && g_last.d == 7);
    bk_dev_publish(7, 1, NULL, 0, NULL, 0, NULL, 0);
    assert(access("original/res", F_OK) != 0);
    bk_dev_publish(7, 0, NULL, 0, NULL, 0, NULL, 0);
    assert(access("original/res", F_OK) == 0);
    assert([ask("{\"id\":\"4\",\"op\":\"act\",\"verb\":\"tap\",\"target\":\"n2\"}") containsString:@"disabled"]);
    assert([ask("{\"id\":\"5\",\"op\":\"act\",\"verb\":\"type\",\"target\":\"go\"}") containsString:@"doesn't take type"]);
    assert([ask("{\"id\":\"6\",\"op\":\"act\",\"verb\":\"tap\",\"target\":\"gone\"}") containsString:@"nothing on screen"]);
    assert(!ask("not json") && !ask("[1]") && !ask(""));
    // A link is no request, wherever it goes, and the answer takes the place of a link instead of following it
    assert(symlink("../outside", "original/req") == 0);
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
    assert(access("original/res", F_OK) != 0);
    assert(unlink("original/req") == 0 && symlink("../outside", "original/res") == 0);
    dev_answer(@"7", nil, nil);
    struct stat st;
    assert(lstat("original/res", &st) == 0 && S_ISREG(st.st_mode));
    assert(g_wakes == 1);
}

static void check_state(const char *value) {
    uint8_t buf[3];
    assert(bk_dev_state_read(NULL, 0) == sizeof buf);
    assert(bk_dev_state_read(buf, sizeof buf) == sizeof buf);
    assert(memcmp(buf, value, sizeof buf) == 0);
}

int main(void) {
    @autoreleasepool {
        if (getenv("EXPECT_REFUSAL")) {
            assert(!bk_dev_flags());
            const char *dir = getenv("BK_DEV_DIR");
            assert(dev_open_dir(dir) < 0);
            printf("'%s': %s\n", dir, strerror(errno));
            return 0;
        }
        assert(bk_dev_flags());
        if (!getenv("SWAP_FIRST")) {
            bk_dev_state_write((const uint8_t *)"one", 3);
            check_state("one");
            assert(access("dev/ready", F_OK) == 0);
            dev_tick();
            assert([g_error isEqualToString:@"before"]);
        }
        assert(rename("dev", "original") == 0);
        assert(symlink("target", "dev") == 0);
        assert(dev_open_dir(getenv("BK_DEV_DIR")) < 0);
        assert(dev_open_dir("dev/.") < 0);
        bk_dev_state_write((const uint8_t *)"two", 3);
        check_state("two");
        assert(access("original/ready", F_OK) == 0);

        assert(unlink("original/error.txt") == 0);
        dev_tick();
        assert(!g_error.length);
        assert(rename("next", "original/error.txt") == 0);
        dev_tick();
        assert([g_error isEqualToString:@"after"]);

        assert(unlink("original/error.txt") == 0);
        assert(symlink("../outside", "original/error.txt") == 0);
        dev_tick();
        assert(!g_error.length);
        assert(unlink("original/state.json") == 0);
        assert(symlink("../outside", "original/state.json") == 0);
        assert(!bk_dev_state_read(NULL, 0));
        bk_dev_state_write((const uint8_t *)"two", 3);
        check_state("two");
        assert(unlink("original/state.json") == 0);
        assert(mkfifo("original/state.json", 0600) == 0);
        assert(!bk_dev_state_read(NULL, 0));
        check_control();
    }
    return 0;
}
EOF
xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror -Ibloodkit/dev -Ibloodkit/mac \
    "$tmp/test.m" -framework AppKit -framework QuartzCore -o "$tmp/test"
unset BK_DEV_PID SWAP_FIRST EXPECT_REFUSAL

# Make a real rename happen between listdir and stat, without relying on timing.
/usr/bin/python3 -B - "$tmp" <<'END'
import os, sys
from unittest.mock import patch
sys.path.insert(0, "scripts")
import dev_loop

dev_loop.ROOT = os.path.realpath(sys.argv[1])
state = dev_loop.Folder(os.path.join(dev_loop.ROOT, "state"))
os.mkdir(state.path)
with open(os.path.join(state.path, ".bk-temp"), "w") as f:
    f.write("saved")
listdir = os.listdir

def finish_save(fd):
    entries = listdir(fd)
    os.rename(".bk-temp", "state.json", src_dir_fd=fd, dst_dir_fd=fd)
    return entries

with patch.object(os, "listdir", finish_save):
    state.take()
assert state.read("state.json") == "saved"
os.close(state.fd)
END

for mode in late early; do
    mkdir -p "$tmp/$mode/dev" "$tmp/$mode/target"
    cd "$tmp/$mode"
    printf before > dev/error.txt
    printf after > next
    printf untouched > outside
    if [[ "$mode" == early ]]; then export SWAP_FIRST=1; fi
    BK_DEV_DIR="$PWD/dev" "$tmp/test"
    [[ -z "$(ls -A target)" && "$(cat outside)" == untouched ]]
done
# The swap left dev pointing at target. A fresh host must explain the refusal.
EXPECT_REFUSAL=1 BK_DEV_DIR="$PWD/dev" "$tmp/test" >expected 2>diagnostic
grep -Fq -- "$(cat expected)" diagnostic
echo "PASS native dev host directory swaps"
