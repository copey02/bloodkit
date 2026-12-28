#!/bin/bash
# Exercise the actual host constructor and timer handler without starting a window.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d /tmp/bk-dev-host.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/test.m" <<'EOF'
#import "bloodkit_dev.m"
#import <assert.h>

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
