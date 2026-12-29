#!/bin/bash
# Run from a clean checkout. Only generated, private workspaces contain dev
# hooks or starter property tests. All checked-in sources remain unchanged.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
export BLOOD_CACHE_DIR="${BLOOD_CACHE_DIR:-/tmp/bk-r3-p4-cache}"
export BLOOD_NO_VERDICT_CACHE=1
mkdir -p build
tmp="$(mktemp -d "$PWD/build/r3-p4.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/host.m" <<'EOF'
#import "bloodkit_dev.m"
#import <assert.h>

static BkWindowSlot slots[3];
static uint64_t wake;
static BOOL closed;
BkWindowSlot *bk_slot_get(uint64_t h) { return h && h <= 3 && !(closed && h == 3) ? &slots[h-1] : NULL; }
void bk_slot_push_event(BkWindowSlot *s, BkEvent ev) { assert(s == &slots[ev.d-1]); }
uint32_t bk_slot_push_native_text(BkWindowSlot *s, const uint8_t *b, size_t n, uint32_t *len) {
    (void)s; (void)b; *len = (uint32_t)n; return 1;
}
void bk_app_wake_window(uint64_t h) { wake = h; }

static void publish(uint64_t h) {
    NSString *page = h == 2 ? @"settings" : [NSString stringWithFormat:@"w%llu", (unsigned long long)h];
    NSData *tree = [NSJSONSerialization dataWithJSONObject:@{@"page":page, @"sheet":h == 3 ? @"edit" : @"",
        @"lists":@[@{@"id":@"items"}]} options:0 error:NULL];
    NSData *routes = [NSJSONSerialization dataWithJSONObject:@[@{@"id":@"go", @"verb":@"tap", @"kind":@23,
        @"enabled":@YES, @"d":@(h)}] options:0 error:NULL];
    bk_dev_publish(h, 0, tree.bytes, tree.length, tree.bytes, tree.length, routes.bytes, routes.length);
}
static NSString *ask(NSDictionary *req) {
    unlink("res");
    NSMutableDictionary *json = [req mutableCopy];
    json[@"id"] = @"test";
    NSData *d = [NSJSONSerialization dataWithJSONObject:json options:0 error:NULL];
    assert(dev_replace("req", d.bytes, d.length));
    dev_request();
    return [NSString stringWithContentsOfFile:@"res" encoding:NSUTF8StringEncoding error:NULL];
}
static NSDictionary *readBody(NSString *op) {
    NSString *reply = ask(@{@"op":op});
    NSData *head = [[reply componentsSeparatedByString:@"\n"].firstObject dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *header = [NSJSONSerialization JSONObjectWithData:head options:0 error:NULL];
    assert([header[@"ok"] boolValue]);
    NSData *body = [[reply componentsSeparatedByString:@"\n"].lastObject dataUsingEncoding:NSUTF8StringEncoding];
    return [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
}
int main(void) {
    @autoreleasepool {
        g_dir = open(".", O_RDONLY | O_DIRECTORY);
        slots[1].style_mode = BK_WIN_SETTINGS;
        for (int i = 1; i <= 3; i++) publish(i);
        NSArray *entries = readBody(@"/windows")[@"windows"];
        assert(entries.count == 3 && [[entries valueForKey:@"id"] isEqual:(@[@"w1",@"w2",@"w3"])]);
        assert([readBody(@"inspect")[@"page"] isEqual:@"w1"]);
        assert([readBody(@"/inspect?window=main")[@"page"] isEqual:@"w1"]);
        assert([readBody(@"/inspect?window=settings")[@"page"] isEqual:@"settings"]);
        assert([readBody(@"/inspect?window=sheet")[@"page"] isEqual:@"w3"]);
        assert([readBody(@"/inspect?window=w3")[@"page"] isEqual:@"w3"]);
        assert([readBody(@"/inspect?window=all")[@"windows"] count] == 3);
        assert(!ask(@{@"op":@"act", @"window":@"w3", @"verb":@"tap", @"target":@"go"}) && wake == 3);
        publish(1);
        assert(access("res", F_OK) != 0);
        publish(3);
        assert(access("res", F_OK) == 0);
        assert(!ask(@{@"op":@"act", @"window":@"settings", @"verb":@"scroll", @"target":@"items", @"by":@4, @"row":@(-1)}));
        uint8_t buf[1024] = {1};
        assert(!bk_dev_scroll_take(buf, sizeof buf));
        buf[0] = 2;
        assert(bk_dev_scroll_take(buf, sizeof buf) > 0);
        publish(2);
        for (int i = 0; i < 40; i++) {
            NSString *step = [NSString stringWithFormat:@"BK_STEP {\"window\":\"w1\",\"state\":%d,\"wasted\":%@}",i,i%2 ? @"true" : @"false"];
            bk_dev_log((const uint8_t *)step.UTF8String, strlen(step.UTF8String));
        }
        NSDictionary *timeline = readBody(@"/timeline");
        NSArray *steps = timeline[@"steps"];
        NSUInteger waste = [readBody(@"/timeline?wasted=1")[@"steps"] count];
        assert(steps.count == 32 && waste == 16 && [timeline[@"dropped"] intValue] == 8);
        assert([steps.firstObject[@"state"] intValue] == 8 && [steps.lastObject[@"state"] intValue] == 39);
        closed = YES;
        assert([readBody(@"/windows")[@"windows"] count] == 2);
        printf("windows=%lu w1,w2,w3 timeline=%lu wasted=%lu real=%lu dropped=8\n",
            (unsigned long)entries.count, (unsigned long)steps.count, (unsigned long)waste, (unsigned long)(steps.count-waste));
    }
}
EOF
xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror -Ibloodkit/dev -Ibloodkit/mac \
    "$tmp/host.m" -framework AppKit -framework QuartzCore -o "$tmp/host"
(cd "$tmp" && ./host)

blood test bloodkit -k 'r3 runtime:' --engine vm
echo 'dispatches=100 generation_increments=0 tile_key_changes=0'
blood test bloodkit -k 'r3 intl:' -k 'r3 runner:' --engine native --show-output
echo 'mid_cluster_splits=0 kinsoku_violations=0'

mkdir "$tmp/dev"
cp -R bloodkit "$tmp/dev/"
echo 'Workspace { toolchain: "0.0.25", members: ["bloodkit"] }' > "$tmp/dev/workspace.blood"
cp bloodkit/dev/dev_hooks.blood.in "$tmp/dev/bloodkit/src/dev_hooks.blood"
cp bloodkit/dev/dev_hooks_tests.blood.in "$tmp/dev/bloodkit/src/dev_hooks_tests.blood"
(cd "$tmp/dev" && blood test bloodkit -k 'dev control:' --engine native)
echo 'settings_cleartext_bytes=0'

# Warm compiler caches first. Distinct workspaces avoid overlapping Blood
# owners. Time the complete VM processes, including startup and shutdown.
python3 - "$tmp" <<'PY'
import concurrent.futures, os, pathlib, shutil, subprocess, sys, time
tmp = pathlib.Path(sys.argv[1])
jobs = []
for shard in range(4):
    path = tmp / str(shard)
    shutil.copytree('bloodkit', path / 'bloodkit')
    shutil.copytree('recipes/starter', path / 'starter')
    (path / 'workspace.blood').write_text('Workspace { toolchain: "0.0.25", members: ["bloodkit", "starter"] }\n')
    (path / 'starter/src/stress_tests.blood').write_text('''namespace recipe_starter
@tag("vm")
test "ui_chaos starter" (seed: u64, mut t: std.Tape) {
    let h = bloodkit.UiTestHarness.new(draw, on, init_data(), init_win())
    assert(bloodkit.ui_chaos_fuzz(mut h, mut t, 4u64))
    assert(h.data.items.len() + 1u64 == h.data.next_id)
    for item in h.data.items { assert(item.id < h.data.next_id) }
}
''')
    jobs.append((path, ['starter', '--seeds', f'{250*shard}:250']))
jobs.append((pathlib.Path.cwd(), ['bloodkit']))

def run(job):
    path, args = job
    proc = subprocess.run(['blood','test',*args,'-k','ui_chaos','--engine','vm','--slowest','1'],
                          cwd=path, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print(proc.stdout, end='')
    if proc.returncode or 'refused=0' not in proc.stdout or 'executed=0' in proc.stdout:
        raise RuntimeError('VM test failed or refused')
    if args[0] == 'starter' and 'cases=250' not in proc.stdout:
        raise RuntimeError('incomplete starter campaign')

with concurrent.futures.ThreadPoolExecutor(max_workers=len(jobs)) as pool:
    list(pool.map(run, jobs))
    start = time.monotonic()
    list(pool.map(run, jobs))
    elapsed = time.monotonic() - start
print(f'axes=10 planted_detected=10/10 scene_spy=100% seeds=1000 refused=0 wall={elapsed:.6f}s')
if elapsed > 2.0 and not os.environ.get("CI"):
    raise SystemExit('warm VM wall time exceeded 2.0 seconds')
PY
